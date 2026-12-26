import Foundation
import Testing
@testable import HomelabKit

@MainActor @Suite struct HomelabTests {
    /// A status file as node-a wrote it on 2026-12-17, with one alert and one service added.
    static let sample = Data("""
    {"schema":1,"node":"node-a","description":"Made-up laptop","generated":1797547174,
     "uptime_s":971,"health_at":1797547169,
     "battery":{"charge":100,"status":"Full","ac":true,"temp_c":28},
     "cpu":{"temp_c":41,"package_watts":0.94,"use_percent":3,"load1":0.19,"power_limit_watts":10},
     "gpu":{"watts":0.31,"mhz":0,"max_mhz":1050},"memory":{"used_mb":828,"total_mb":15799},
     "disk":{"used_mb":12544,"total_mb":389307},
     "system_watts":null,"services":[{"name":"minecraft-server","state":"inactive"}],
     "failed_units":[],"alerts":[{"level":"warning","text":"minecraft-server is inactive."}]}
    """.utf8)
    static let node = HomelabNode(name: "node-a", statusURL: URL(string: "https://node.invalid/status.json")!)
    static let generated = Date(timeIntervalSince1970: 1_797_547_174)

    @Test func decodesTheNodeFile() throws {
        let status = try NodeStatus.decode(Self.sample)
        #expect(status.node == "node-a")
        #expect(status.battery?.ac == true)
        #expect(status.cpu?.powerLimitWatts == 10)
        #expect(status.systemWatts == nil)
        #expect(status.cpu?.usePercent == 3)
        #expect(status.gpu?.maxMhz == 1050)
        #expect(status.memory?.usedMb == 828)
        #expect(status.disk?.totalMb == 389_307)
        #expect(status.services.first?.isActive == false)
        #expect(status.alerts == [NodeStatus.Alert(level: .warning, text: "minecraft-server is inactive.")])
    }

    /// A node can add a field before Sjel knows it.
    @Test(arguments: ["null", #""0123456789abcdef0123456789abcdef01234567""#])
    func ignoresAnUnknownField(revision: String) throws {
        let text = String(decoding: Self.sample, as: UTF8.self)
            .replacing(#"{"schema":1,"#, with: #"{"schema":1,"revision":\#(revision),"#, maxReplacements: 1)
        #expect(text.contains("revision"))
        #expect(try NodeStatus.decode(Data(text.utf8)) == NodeStatus.decode(Self.sample))
    }

    @Test func laptopOnlyLoadsForOpenView() async throws {
        let data = Data("""
        {"generated":\(Int(Date.now.timeIntervalSince1970)),"thermal":"nominal",
         "cpu_c":52.5,"gpu_c":null,"cpu_active_pct":22.2,"fan_rpm":[0,0],"load1":3.2,"logical_cpus":12}
        """.utf8)
        let macURL = URL(string: "https://mac.invalid/mac.json")!
        let store = HomelabStore(seed: Self.node, macURL: macURL, defaults: Self.freshDefaults()) { url in
            if url == macURL { return data }
            throw URLError(.cannotConnectToHost)
        }
        await store.refreshIfOld()
        #expect(!store.checkedMac)
        await store.refreshView()
        #expect(store.mac?.cpuC == 52.5)
        #expect(store.mac?.cpuActivePct == 22.2)
        #expect(store.mac?.fanRpm == [0, 0])
        #expect(store.mac?.gpuC == nil)
        #expect(throws: URLError.self) { try MacHealth.decode(data, now: .now.addingTimeInterval(180)) }
    }

    @Test func readsTheConfigFile() throws {
        let config = HomelabConfig(from: Data("""
        {"homelab":{"node":{"name":"node-a","status_url":"https://node.invalid/status.json"},
         "mac_url":"https://mac.invalid/mac.json","repository":"example/homelab"},"transit":{"places":[]}}
        """.utf8))
        #expect(config == HomelabConfig(node: Self.node, macURL: URL(string: "https://mac.invalid/mac.json"), repository: "example/homelab"))
        let empty = HomelabConfig(node: nil, macURL: nil, repository: nil)
        #expect(HomelabConfig(from: nil) == empty)
        #expect(HomelabConfig(from: Data("not json".utf8)) == empty)
        #expect(HomelabConfig(from: Data("{}".utf8)) == empty)
    }

    @Test func withoutConfigItAsksNoNode() async {
        let store = HomelabStore(seed: nil, macURL: nil, defaults: Self.freshDefaults()) { url in
            Issue.record("Asked \(url)")
            throw URLError(.badURL)
        }
        await store.refreshView()
        #expect(store.reports.isEmpty && store.attention == nil && store.mac == nil)
        #expect(store.checkedMac && store.loadedAt != nil)
    }

    @Test func sleepingMacIsNotAnAlert() async {
        let store = HomelabStore(seed: Self.node, defaults: Self.freshDefaults()) { _ in
            throw URLError(.timedOut)
        }
        await store.refreshMac()
        #expect(store.checkedMac && !store.checkingMac)
        #expect(store.mac == nil)
        #expect(store.attention == nil)
    }

    @Test func fineNodesNeedNothing() throws {
        var status = try NodeStatus.decode(Self.sample)
        status.alerts = []
        let report = NodeReport(node: Self.node, state: .loaded(status), checkedAt: Self.generated)
        #expect(HomelabAttention(reports: [report]) == nil)
    }

    @Test func staleFileWarns() throws {
        var status = try NodeStatus.decode(Self.sample)
        status.alerts = []
        let late = Self.generated.addingTimeInterval(NodeReport.staleAfter + 60)
        let report = NodeReport(node: Self.node, state: .loaded(status), checkedAt: late)
        #expect(report.worstLevel == .warning)
    }

    @Test func unreachableNodeIsCritical() {
        let report = NodeReport(node: Self.node, state: .unreachable("no answer."), checkedAt: Self.generated)
        #expect(HomelabAttention(reports: [report])?.critical == true)
    }

    /// A machine that runs only when needed is off, not broken. Its own alerts still count while it runs.
    @Test func anOnDemandNodeMayBeOff() async throws {
        let list = Data(#"{"schema":1,"nodes":[{"name":"node-a","status_url":"https://node.invalid/status.json"},{"name":"pc","status_url":"https://node.invalid/pc/status.json","on_demand":true}]}"#.utf8)
        var fine = String(decoding: Self.sample, as: UTF8.self).replacing("1797547174", with: String(Int(Date.now.timeIntervalSince1970)))
        fine = fine.replacing(#"{"level":"warning","text":"minecraft-server is inactive."}"#, with: "")
        let status = Data(fine.utf8), defaults = Self.freshDefaults()
        let store = HomelabStore(seed: Self.node, macURL: nil, defaults: defaults) { url in
            switch url.path() {
            case "/nodes.json": return list
            case "/status.json": return status
            default: throw URLError(.badServerResponse)
            }
        }
        await store.refresh()
        #expect(store.reports.map(\.state).last == .off)
        #expect(store.reports.map(\.summary) == ["All fine · 41 °C", "Off"])
        #expect(store.attention == nil)

        // With the always-on node down too, only that one is a fault, also from the saved list.
        let later = HomelabStore(seed: Self.node, macURL: nil, defaults: defaults) { _ in throw URLError(.timedOut) }
        await later.refresh()
        #expect(later.attention?.nodesNeedingYou == 1)

        let warm = NodeReport(node: HomelabNode(name: "pc", statusURL: Self.node.statusURL, onDemand: true), state: .loaded(try NodeStatus.decode(Self.sample)), checkedAt: Self.generated)
        #expect(!warm.alerts.isEmpty)
    }

    @Test func storeLoadsEachNode() async {
        // A fresh file, so the stale-file warning does not depend on when the test runs.
        let now = String(Int(Date.now.timeIntervalSince1970))
        let sample = Data(String(decoding: Self.sample, as: UTF8.self).replacing("1797547174", with: now).utf8)
        // No nodes.json: the store falls back to the seed alone.
        let store = HomelabStore(seed: Self.node, defaults: Self.freshDefaults()) { url in
            guard url.lastPathComponent == "status.json" else { throw URLError(.badServerResponse) }
            return sample
        }
        await store.refresh()
        #expect(store.reports.count == 1)
        #expect(store.attention?.critical == false)
        #expect(store.attention?.headline == "node-a: minecraft-server is inactive.")
    }

    /// nodes.json as the status-page role writes it.
    static let directory = Data("""
    {"schema":1,"nodes":[
     {"name":"node-a","description":"Laptop","status_url":"https://node.invalid/status.json"},
     {"name":"new-box","description":"","status_url":"https://new-box.invalid/status.json"}]}
    """.utf8)

    /// An absolute-path suite keeps the plist in the temporary folder, not in ~/Library/Preferences.
    static func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: FileManager.default.temporaryDirectory
            .appending(path: "HomelabKitTests-\(UUID().uuidString).defaults").path)!
    }

    @Test func directoryURLSitsNextToTheStatusFile() {
        #expect(Self.node.directoryURL.absoluteString == "https://node.invalid/nodes.json")
    }

    @Test func discoversNodesAndKeepsTheLastList() async {
        let defaults = Self.freshDefaults()
        let (directory, sample) = (Self.directory, Self.sample)
        let store = HomelabStore(seed: Self.node, defaults: defaults) { url in
            switch url.absoluteString {
            case "https://node.invalid/nodes.json": return directory
            case "https://node.invalid/status.json": return sample
            default: throw URLError(.cannotFindHost)
            }
        }
        await store.refresh()
        #expect(store.reports.map(\.node.name) == ["node-a", "new-box"])
        #expect(store.reports.last?.status == nil)

        // The seed is down now: the cached list still shows both nodes, as unreachable.
        let later = HomelabStore(seed: Self.node, defaults: defaults) { _ in throw URLError(.timedOut) }
        await later.refresh()
        #expect(later.reports.map(\.node.name) == ["node-a", "new-box"])
        #expect(later.attention?.critical == true)
    }
}
