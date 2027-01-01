import Foundation
import Security

typealias CalendarCLIError = GoogleOAuthError

private enum CalendarKeychain: String {
    case clientID = "desktop-client-id"
    case authorization = "desktop-oauth"

    private var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.larsboes.smiverk.google-calendar",
         kSecAttrAccount as String: rawValue]
    }

    func lookup() throws -> Data? {
        var query = key
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw CalendarCLIError("Could not read the Sjel Calendar item from Keychain (\(status)).")
        }
        return data
    }

    func store(_ data: Data) throws {
        var item = key
        item[kSecValueData as String] = data
        var status = SecItemAdd(item as CFDictionary, nil)
        if self == .clientID, status == errSecDuplicateItem {
            status = SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw CalendarCLIError("Could not save the Sjel Calendar item in Keychain (\(status)).") }
    }

    func remove() throws {
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CalendarCLIError("Could not remove the Sjel Calendar item from Keychain (\(status)).")
        }
    }
}

private struct GoogleCredentials: Codable {
    let clientID: String
    let clientSecret: String?
    let refreshToken: String

    static func lookup() throws -> Self? {
        guard let data = try CalendarKeychain.authorization.lookup() else { return nil }
        guard let credentials = try? JSONDecoder().decode(Self.self, from: data) else {
            throw CalendarCLIError("The Google Calendar authorization in Keychain is unreadable.")
        }
        return credentials
    }

    func store() throws {
        try CalendarKeychain.authorization.store(JSONEncoder().encode(self))
    }
}

enum CalendarOAuth {
    static let scopes: Set<String> = [
        "https://www.googleapis.com/auth/calendar.calendarlist.readonly",
        "https://www.googleapis.com/auth/calendar.events.readonly",
        "https://www.googleapis.com/auth/calendar.events.owned",
    ]

    private struct Token: Decodable {
        let access_token: String
        let refresh_token: String?
        let scope: String?
        let token_type: String
    }

    static func isClientID(_ value: String) -> Bool { GoogleDesktopOAuth.isClientID(value) }

    private static let invalidID = CalendarCLIError("Paste the actual Desktop app Client ID from Google Auth Platform → Clients. It ends with .apps.googleusercontent.com.")

    static func configure(clientID: String) throws {
        guard isClientID(clientID) else { throw invalidID }
        if let current = try GoogleCredentials.lookup(), current.clientID != clientID {
            throw CalendarCLIError("Disconnect before changing the OAuth client.")
        }
        try CalendarKeychain.clientID.store(Data(clientID.utf8))
    }

    static func configuredClientID() throws -> String? {
        guard let data = try CalendarKeychain.clientID.lookup() else { return nil }
        let value = String(decoding: data, as: UTF8.self)
        guard isClientID(value) else { throw CalendarCLIError("Saved Client ID is unreadable. Run configure again.") }
        return value
    }

    @MainActor static func connect(clientID argument: String?, promptForSecret: Bool) async throws {
        if let argument, !isClientID(argument) { throw invalidID }
        guard isatty(STDIN_FILENO) == 1, isatty(STDERR_FILENO) == 1 else {
            throw CalendarCLIError("Run connect in your own interactive Terminal to approve Google access.")
        }
        guard try GoogleCredentials.lookup() == nil else { throw CalendarCLIError("Already connected. Disconnect before changing accounts.") }
        let saved = try configuredClientID()
        if let argument, let saved, argument != saved {
            throw CalendarCLIError("The Client ID differs from the saved configuration. Run configure to change it first.")
        }
        let clientID: String
        if let known = argument ?? saved { clientID = known }
        else {
            FileHandle.standardError.write(Data("Google Desktop app Client ID (not the secret): ".utf8))
            guard let input = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines), isClientID(input) else { throw invalidID }
            clientID = input
        }
        let secret: String? = try promptForSecret ? readClientSecret() : nil
        var params = try await GoogleDesktopOAuth.authorize(clientID: clientID, scopes: scopes, returnTo: "Terminal")
        params["client_secret"] = secret
        let token = try await exchange(params)
        guard let refresh = token.refresh_token, !refresh.isEmpty, let scope = token.scope,
              Set(scope.split(separator: " ").map(String.init)) == scopes else {
            if let refresh = token.refresh_token { try? await revoke(refresh) }
            throw CalendarCLIError("Google did not grant exactly the requested Calendar scopes and offline access. No token saved.")
        }
        do { try GoogleCredentials(clientID: clientID, clientSecret: secret, refreshToken: refresh).store() }
        catch { try? await revoke(refresh); throw error }
    }

    static func accessToken() async throws -> String {
        guard let c = try GoogleCredentials.lookup() else {
            throw CalendarCLIError("Google Calendar isn't connected. Run connect from your Terminal first.")
        }
        var params = ["client_id": c.clientID, "grant_type": "refresh_token", "refresh_token": c.refreshToken]
        params["client_secret"] = c.clientSecret
        let token = try await exchange(params)
        if let scope = token.scope, Set(scope.split(separator: " ").map(String.init)) != scopes {
            throw CalendarCLIError("Google returned unexpected Calendar scopes. Disconnect and reconnect.")
        }
        return token.access_token
    }

    static func disconnect() async throws {
        if let c = try GoogleCredentials.lookup() {
            try await revoke(c.refreshToken)
            try CalendarKeychain.authorization.remove()
        }
    }

    static func connected() throws -> Bool { try GoogleCredentials.lookup() != nil }

    private static func readClientSecret() throws -> String {
        var buffer = [CChar](repeating: 0, count: 1024)
        defer { _ = buffer.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        guard readpassphrase("Google Desktop client secret (hidden): ", &buffer, buffer.count, RPP_REQUIRE_TTY) != nil,
              let end = buffer.firstIndex(of: 0), end > 0, end < buffer.count - 1 else {
            throw CalendarCLIError("No client secret read.")
        }
        return String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func exchange(_ values: [String: String]) async throws -> Token {
        let (data, status) = try await googleHTTPS(GoogleDesktopOAuth.form("token", values))
        guard status == 200 else {
            struct Failure: Decodable { let error: String }
            let error = (try? JSONDecoder().decode(Failure.self, from: data))?.error
            if ["invalid_client", "unauthorized_client"].contains(error) {
                throw CalendarCLIError("Google rejected the OAuth client. Verify it's a Desktop app. If Google requires its secret, use connect --with-client-secret.")
            }
            if error == "invalid_grant" { throw CalendarCLIError("Google denied or expired the grant. Reauthorize from your Terminal.") }
            throw CalendarCLIError("Google OAuth failed (HTTP \(status)).")
        }
        guard let token = try? JSONDecoder().decode(Token.self, from: data), !token.access_token.isEmpty,
              token.token_type.caseInsensitiveCompare("Bearer") == .orderedSame else {
            throw CalendarCLIError("Google returned an invalid token response.")
        }
        return token
    }

    private static func revoke(_ token: String) async throws {
        let (data, status) = try await googleHTTPS(GoogleDesktopOAuth.form("revoke", ["token": token]))
        if status == 400 {
            struct Failure: Decodable { let error: String }
            if (try? JSONDecoder().decode(Failure.self, from: data))?.error == "invalid_token" { return }
        }
        guard status == 200 else { throw CalendarCLIError("Couldn't revoke the Google grant (HTTP \(status)). Keychain was not changed.") }
    }
}
