import Foundation

/// Sends the owner's answer to a decision to the homelab. The Mac collects it, checks the finding again and applies it.
public struct DecisionControl: Sendable {
    public enum Problem: LocalizedError, Equatable, Sendable {
        case changed, applied, noAccess, failed, offline
        public var errorDescription: String? {
            switch self {
            case .changed: "This changed in the meantime, so nothing was done."
            case .applied: "The Mac has already applied it."
            case .noAccess: "This device has no access to Sjel’s web app."
            case .failed: "The homelab did not accept the answer."
            case .offline: "No connection. Load the list again to see whether it worked."
            }
        }
    }

    private let address: URL
    private let transport: RecordStore.Send

    public init(server: URL, send: RecordStore.Send? = nil) {
        address = server.appending(path: "api/decisions/answers")
        transport = send ?? HomelabSession.send(timeout: 8)
    }

    /// - Parameter answer: nil takes the answer back, as long as the Mac has not applied it.
    public func send(_ answer: TodayFeed.Answer?, to decision: TodayFeed.Decision) async throws(Problem) {
        guard let evidence = decision.evidence else { throw .changed }
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Sjel")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["id": decision.id, "evidence": evidence, "answer": answer?.id ?? NSNull()] as [String: Any])
        guard let (data, response) = try? await transport(request), let status = (response as? HTTPURLResponse)?.statusCode,
              // A login page is no answer of the app.
              (try? JSONSerialization.jsonObject(with: data)) != nil else { throw .offline }
        switch status {
        case 200: return
        case 403: throw .noAccess
        case 409: throw answer == nil ? .applied : .changed
        default: throw .failed
        }
    }
}
