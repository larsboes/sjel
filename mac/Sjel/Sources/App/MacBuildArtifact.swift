import Foundation

struct MacBuildArtifact: Sendable {
    let url: URL
    let id: UUID
    let builtAt: TimeInterval
    let release: String
    let commit: String?

    private struct BuildInfo: Decodable {
        let CFBundleIdentifier: String
        let SjelBuildID: UUID
        let SjelBuildTimestamp: TimeInterval
        let SjelRelease: String
        let SjelCommit: String?
    }

    /// The build script publishes this receipt only after signing and verifying the bundle.
    /// A build without a release tag is a check, not something to install.
    static func read(in directory: URL, bundleID: String) -> Self? {
        guard let receipt = try? String(contentsOf: directory.appending(path: ".build/built-app"), encoding: .utf8) else {
            return nil
        }
        let fields = receipt.split(whereSeparator: \.isNewline)
        guard fields.count == 2, let id = UUID(uuidString: String(fields[0])), fields[1].hasPrefix("/") else { return nil }
        let path = String(fields[1])
        let url = URL(filePath: path, directoryHint: .isDirectory)
        guard url.pathExtension == "app",
              let data = try? Data(contentsOf: url.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListDecoder().decode(BuildInfo.self, from: data),
              info.CFBundleIdentifier == bundleID, info.SjelBuildID == id,
              !info.SjelRelease.isEmpty else { return nil }
        return Self(url: url, id: id, builtAt: info.SjelBuildTimestamp, release: info.SjelRelease, commit: info.SjelCommit)
    }

    func relaunchArguments(after pid: Int32) -> [String] {
        ["build.sh", "--relaunch-built", url.path, id.uuidString, String(pid)]
    }
}
