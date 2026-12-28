import Foundation
import Testing
@testable import Sjel

struct MacBuildArtifactTests {
    @Test static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString + " ' checkout")
        defer { try? fm.removeItem(at: root) }
        let build = root.appending(path: ".build")
        let receipt = build.appending(path: "built-app")
        let product = build.appending(path: "Sjel.app")
        let contents = product.appending(path: "Contents")
        let bundleID = "test.sjel.mac"
        let generation = UUID()
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)

        func writeInfo(id: UUID, release: String = "v2026.01.02") throws {
            let info: [String: Any] = ["CFBundleIdentifier": bundleID, "SjelBuildID": id.uuidString,
                                       "SjelBuildTimestamp": 42.5, "SjelRelease": release, "SjelCommit": "abc123"]
            let bytes = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            try bytes.write(to: contents.appending(path: "Info.plist"), options: .atomic)
        }
        func publish(id: UUID) throws {
            try "\(id.uuidString)\n\(product.path)\n".write(to: receipt, atomically: true, encoding: .utf8)
        }

        try writeInfo(id: generation)
        #expect(MacBuildArtifact.read(in: root, bundleID: bundleID) == nil, "An unpublished app is not ready")
        try publish(id: generation)
        #expect(MacBuildArtifact.read(in: root, bundleID: "test.other") == nil)
        guard let selected = MacBuildArtifact.read(in: root, bundleID: bundleID) else {
            preconditionFailure("A published build with valid metadata should be ready")
        }
        #expect(selected.builtAt == 42.5)
        #expect(selected.commit == "abc123")
        #expect(selected.release == "v2026.01.02")
        let otherBuild = UUID()
        try writeInfo(id: otherBuild)
        #expect(MacBuildArtifact.read(in: root, bundleID: bundleID) == nil, "A replaced app must match its receipt")
        try publish(id: otherBuild)
        #expect(MacBuildArtifact.read(in: root, bundleID: bundleID)?.id == otherBuild)
        #expect(selected.relaunchArguments(after: 123) == ["build.sh", "--relaunch-built", product.path, generation.uuidString, "123"],
                     "The app must pass the exact selected generation, even if a build replaces it on disk")
        try writeInfo(id: otherBuild, release: "")
        #expect(MacBuildArtifact.read(in: root, bundleID: bundleID) == nil, "A build without a release tag is not offered")
    }
}
