import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

struct GoogleOAuthError: LocalizedError {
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

func googleHTTPS(_ request: URLRequest) async throws -> (Data, Int) {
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
        guard let http = response as? HTTPURLResponse else { throw GoogleOAuthError("Invalid response from Google.") }
        return (data, http.statusCode)
    } catch {
        // URLSession errors may include the request URL. Don't echo calendar IDs or private queries.
        throw GoogleOAuthError("Could not reach Google or read its response. Check your connection and try again.")
    }
}

enum GoogleDesktopOAuth {
    static func isClientID(_ value: String) -> Bool {
        !value.uppercased().hasPrefix("YOUR_CLIENT_ID.") &&
            value.range(of: #"^[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil
    }

    @MainActor static func authorize(clientID: String, scopes: Set<String>, returnTo: String,
                                     open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) async throws -> [String: String] {
        let listener = try GoogleLoopback(returnTo: returnTo)
        let state = try random()
        let verifier = try random()
        let redirect = "http://127.0.0.1:\(listener.port)"
        var auth = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        auth.queryItems = ["client_id": clientID, "redirect_uri": redirect, "response_type": "code",
                           "scope": scopes.sorted().joined(separator: " "), "state": state,
                           "code_challenge": base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
                           "code_challenge_method": "S256", "access_type": "offline", "prompt": "consent select_account"]
            .sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard open(auth.url!) else { throw GoogleOAuthError("Could not open the Google consent page.") }
        let wait = Task.detached { try listener.authorizationCode(state: state) }
        let code = try await withTaskCancellationHandler { try await wait.value } onCancel: { wait.cancel() }
        try Task.checkCancellation()
        return ["client_id": clientID, "code": code, "redirect_uri": redirect,
                      "code_verifier": verifier, "grant_type": "authorization_code"]
    }

    static func form(_ endpoint: String, _ values: [String: String]) -> URLRequest {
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
            throw GoogleOAuthError("Couldn't generate OAuth nonce.")
        }
        return base64URL(Data(bytes))
    }
}

/// One-shot IPv4 loopback listener for the system browser's OAuth redirect. Never logs request data.
final class GoogleLoopback: Sendable {
    private let socketFD: Int32
    let port: Int

    private let returnTo: String

    init(returnTo: String = "Terminal") throws {
        self.returnTo = returnTo
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw GoogleOAuthError("Couldn't open an OAuth loopback socket.") }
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
            throw GoogleOAuthError("Couldn't listen for the Google consent callback.")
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
            try Task.checkCancellation()
            let status = poll(&readReady, 1, min(500, Int32((deadline - current) / 1_000_000)))
            if status == 0 { continue }
            if status == -1 && errno == EINTR { continue }
            guard status > 0 else { break }
            let connection = accept(socketFD, nil, nil)
            guard connection >= 0 else { continue }
            let result = handle(connection, state: state)
            close(connection)
            if let result {
                if result.denied { throw GoogleOAuthError("Google access was not granted.") }
                if let code = result.code { return code }
            }
        }
        throw GoogleOAuthError("Google authorization timed out. Try signing in again.")
    }

    private func handle(_ conn: Int32, state: String) -> (code: String?, denied: Bool)? {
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
        let parsed = bytes.range(of: terminator).flatMap { _ in String(data: bytes, encoding: .utf8) }.flatMap { Self.callback($0, state: state) }
        let status = parsed == nil ? "400 Bad Request" : "200 OK"
        let body = parsed?.code != nil ? "Callback received. Return to \(returnTo) to see whether Sjel connected."
            : "No authorization code accepted. Check \(returnTo)."
        let response = Data("HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
        _ = response.withUnsafeBytes { send(conn, $0.baseAddress, $0.count, 0) }
        return parsed
    }
}
