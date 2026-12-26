import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

struct CalendarCLIError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class NoHTTPRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

func calendarHTTPS(_ request: URLRequest) async throws -> (Data, Int) {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 15
    config.timeoutIntervalForResource = 25
    let session = URLSession(configuration: config, delegate: NoHTTPRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    do {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CalendarCLIError("Invalid response from Google.") }
        return (data, http.statusCode)
    } catch {
        // URLSession errors may include the request URL. Don't echo calendar IDs or private queries.
        throw CalendarCLIError("Could not reach Google or read its response. For a write, check the event before retrying.")
    }
}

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

    static func isClientID(_ value: String) -> Bool {
        !value.uppercased().hasPrefix("YOUR_CLIENT_ID.") &&
            value.range(of: #"^[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil
    }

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
        let listener = try CalendarLoopback()
        let state = try random()
        let verifier = try random()
        let redirect = "http://127.0.0.1:\(listener.port)"
        var auth = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        auth.queryItems = ["client_id": clientID, "redirect_uri": redirect, "response_type": "code",
                           "scope": scopes.sorted().joined(separator: " "), "state": state,
                           "code_challenge": base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
                           "code_challenge_method": "S256", "access_type": "offline", "prompt": "consent select_account"]
            .sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard NSWorkspace.shared.open(auth.url!) else { throw CalendarCLIError("Could not open the Google consent page.") }
        let code = try await Task.detached { try listener.authorizationCode(state: state) }.value
        var params = ["client_id": clientID, "code": code, "redirect_uri": redirect,
                      "code_verifier": verifier, "grant_type": "authorization_code"]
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
        let (data, status) = try await calendarHTTPS(form("token", values))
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
        let (data, status) = try await calendarHTTPS(form("revoke", ["token": token]))
        if status == 400 {
            struct Failure: Decodable { let error: String }
            if (try? JSONDecoder().decode(Failure.self, from: data))?.error == "invalid_token" { return }
        }
        guard status == 200 else { throw CalendarCLIError("Couldn't revoke the Google grant (HTTP \(status)). Keychain was not changed.") }
    }

    private static func form(_ endpoint: String, _ values: [String: String]) -> URLRequest {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escape(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed)! }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/\(endpoint)")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(values.sorted(by: { $0.key < $1.key }).map { "\(escape($0.key))=\(escape($0.value))" }
            .joined(separator: "&").utf8)
        return request
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw CalendarCLIError("Couldn't generate OAuth nonce.")
        }
        return base64URL(Data(bytes))
    }
}

/// One-shot IPv4 loopback listener for the system browser's OAuth redirect. Never logs request data.
final class CalendarLoopback: Sendable {
    private let socketFD: Int32
    let port: Int

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CalendarCLIError("Couldn't open an OAuth loopback socket.") }
        var keep = false
        defer { if !keep { close(fd) } }
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) } }
        let named = withUnsafeMutablePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            getsockname(fd, $0, &length)
        } }
        guard bound == 0, named == 0, listen(fd, 4) == 0 else {
            throw CalendarCLIError("Couldn't listen for the Google consent callback.")
        }
        port = Int(UInt16(bigEndian: local.sin_port))
        socketFD = fd
        keep = true
    }

    deinit { close(socketFD) }

    static func callback(_ head: String, state: String) -> (code: String?, denied: Bool)? {
        guard let first = head.components(separatedBy: "\r\n").first else { return nil }
        let fields = first.split(separator: " ")
        guard fields.count == 3, fields[0] == "GET", fields[1].hasPrefix("/?"),
              let query = URLComponents(string: "http://127.0.0.1" + fields[1])?.queryItems,
              query.filter({ $0.name == "state" }).map(\.value) == [state] else { return nil }
        if query.contains(where: { $0.name == "error" }) { return (nil, true) }
        let codes = query.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else { return nil }
        return (code, false)
    }

    func authorizationCode(state: String) throws -> String {
        let deadline = DispatchTime.now().uptimeNanoseconds + 240_000_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let current = DispatchTime.now().uptimeNanoseconds
            guard current < deadline else { break }
            var readReady = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
            let status = poll(&readReady, 1, Int32((deadline - current) / 1_000_000))
            if status == -1 && errno == EINTR { continue }
            guard status > 0 else { break }
            let connection = accept(socketFD, nil, nil)
            guard connection >= 0 else { continue }
            let result = Self.handle(connection, state: state)
            close(connection)
            if let result {
                if result.denied { throw CalendarCLIError("Google Calendar access was not granted.") }
                if let code = result.code { return code }
            }
        }
        throw CalendarCLIError("Google authorization timed out. Run connect again when ready.")
    }

    private static func handle(_ conn: Int32, state: String) -> (code: String?, denied: Bool)? {
        var noSignal: Int32 = 1
        setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(conn, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
        var bytes = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        let terminator = Data("\r\n\r\n".utf8)
        let deadline = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while bytes.count < 16_384, bytes.range(of: terminator) == nil, DispatchTime.now().uptimeNanoseconds < deadline {
            let count = recv(conn, &chunk, chunk.count, 0)
            guard count > 0 else { return nil }
            bytes.append(contentsOf: chunk.prefix(count))
        }
        let parsed = bytes.range(of: terminator).flatMap { _ in String(data: bytes, encoding: .utf8) }.flatMap { callback($0, state: state) }
        let status = parsed == nil ? "400 Bad Request" : "200 OK"
        let body = parsed?.code != nil ? "Callback received. Return to Terminal to see whether Sjel connected."
            : "No authorization code accepted. Check Terminal."
        let response = Data("HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
        _ = response.withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
        return parsed
    }
}
