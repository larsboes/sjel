#if os(macOS)
import AppKit
import SjelKit
import SwiftUI
import Testing
@testable import HomelabKit

@MainActor @Suite struct MachinesViewTests {
    /// The machines draw closed and open, in light and dark. `SJEL_SNAPSHOT_DIR` keeps the pictures.
    @Test func drawsTheMachines() async throws {
        let store = HomelabStore(seed: HomelabFixture.node, macURL: MacHealth.endpoint, defaults: HomelabFixture.defaults) {
            try await HomelabFixture.transport(URLRequest(url: $0)).0
        }
        await store.refreshView()
        var heights: [String: Int] = [:]
        for (name, open) in [("closed", nil), ("node", HomelabFixture.node.name), ("off", "example-pc")] as [(String, String?)] {
            for scheme in [ColorScheme.light, .dark] {
                let view = MachinesGroup(store: store, open: .constant(open)).padding().frame(width: 390)
                    .background(SjelBackdropView(SjelBackdrop(hour: 10))).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.cgImage)
                heights[name] = image.height
                if let folder = ProcessInfo.processInfo.environment["SJEL_SNAPSHOT_DIR"] {
                    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                        .write(to: URL(filePath: folder).appending(path: "machines-\(name)-\(scheme == .dark ? "dark" : "light").png"))
                }
            }
        }
        #expect(heights["node"]! > heights["off"]! && heights["off"]! > heights["closed"]!)
    }
}
#endif
