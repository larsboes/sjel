import Foundation

/// A made-up homelab for app tests. A run with `--ui-testing`, or a test bundle inside the app, gets these
/// answers instead of the network, so a test never contacts the real nodes, GitHub or Mojang.
public enum HomelabFixture {
    public static let node = HomelabNode(name: "example-node", statusURL: URL(string: "https://example-node.invalid/status.json")!)

    static let config = HomelabConfig(node: node, macURL: URL(string: "https://example-mac.invalid/mac.json"), repository: "example/homelab")

    static let isActive = isActive(ProcessInfo.processInfo)

    static func isActive(_ process: ProcessInfo) -> Bool {
        isActive(arguments: process.arguments, environment: process.environment)
    }

    static func isActive(arguments: [String], environment: [String: String]) -> Bool {
        arguments.contains("--ui-testing") || environment["XCTestConfigurationFilePath"] != nil
    }

    /// Answers the node list, the node status and the laptop reading. Every other request fails as offline.
    static let transport: HTTPTransport = { request in
        guard request.httpMethod == "GET", let url = request.url, let body = body(for: url),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            throw URLError(.notConnectedToInternet)
        }
        return (Data(body.utf8), response)
    }

    private static func body(for url: URL) -> String? {
        let now = Int(Date.now.timeIntervalSince1970)
        return switch url {
        case node.directoryURL:
            #"{"schema":1,"nodes":[{"name":"\#(node.name)","status_url":"\#(node.statusURL)"},{"name":"example-pc","status_url":"https://example-node.invalid/pc/status.json","on_demand":true}]}"#
        case node.statusURL:
            #"""
            {"schema":1,"node":"\#(node.name)","description":"Made-up node","generated":\#(now),"uptime_s":90000,
             "cpu":{"temp_c":41,"use_percent":3,"load1":0.2},"memory":{"used_mb":2048,"total_mb":16384},
             "disk":{"used_mb":20480,"total_mb":409600},"services":[{"name":"example-service","state":"active"}],
             "failed_units":[],"alerts":[]}
            """#
        case let url where url == MacHealth.endpoint:
            #"""
            {"generated":\#(now),"thermal":"nominal","cpu_c":48,"gpu_c":44,"cpu_active_pct":12,"gpu_active_pct":4,
             "chip_w":3.5,"memory_pressure_pct":30,"swap_mib":0,"load1":2.1,"logical_cpus":12,"fan_rpm":[0,0]}
            """#
        default: nil
        }
    }

    /// Kept apart from the app's settings, so the made-up node never enters the real node cache.
    static var defaults: UserDefaults { UserDefaults(suiteName: "io.github.larsboes.sjel.homelab-fixture") ?? .standard }
}
