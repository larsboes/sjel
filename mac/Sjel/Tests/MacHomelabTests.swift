import AppKit
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

@MainActor
struct MacHomelabTests {
    /// The shared job list draws on the Mac, with live jobs and with a saved copy.
    @Test static func drawsTheJobsLiveAndFromTheCopy() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mac-homelab-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let live = SavedAnswerModel(SavedAnswer<HomelabQueue>(server: SampleHomelabServer.address, folder: folder, send: SampleHomelabServer().send))
        await live.refresh()
        #expect(live.answer?.isLive() == true)

        let old = folder.appending(path: "old")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let down = SampleHomelabServer(isDown: true)
        try down.queue(now: .now - 3600).write(to: old.appending(path: HomelabQueue.fileName))
        let saved = SavedAnswerModel(SavedAnswer<HomelabQueue>(server: SampleHomelabServer.address, folder: old, send: down.send))
        await saved.refreshIfOld()
        #expect(saved.problem != nil && saved.answer?.isLive() == false)

        for (name, queue) in [("live", live), ("saved", saved)] {
            for scheme in [ColorScheme.light, .dark] {
                let list = HomelabQueueList(queue: queue, control: nil)
                let renderer = ImageRenderer(content: list.padding().frame(width: 620).background(SjelSurface.canvas).environment(\.colorScheme, scheme))
                renderer.scale = 2
                let image = try #require(renderer.cgImage)
                #expect(image.height > 500)
                if let folder = ProcessInfo.processInfo.environment["SJEL_SNAPSHOT_DIR"] {
                    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                        .write(to: URL(filePath: folder).appending(path: "homelab-\(name)-\(scheme == .dark ? "dark" : "light").png"))
                }
            }
        }
    }

    /// The project map draws on the Mac, wide and narrow, and leads to the pages of the Mac.
    @Test static func drawsTheConnections() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mac-map-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = SavedAnswerModel(SavedAnswer<HomelabMap>(server: SampleHomelabServer.address, folder: folder, send: SampleHomelabServer().send))
        await model.refresh()
        let map = try #require(model.answer), project = try #require(map.mostLinkedProject)
        #expect(project.route == .project(project.name))
        let tool = try #require(map.nodes.first { $0.kind == .technology })
        #expect(tool.route == .technology(tool.name))
        for (size, width) in [("wide", CGFloat(900)), ("narrow", 560)] {
            for scheme in [ColorScheme.light, .dark] {
                let view = MacConnectionsView(model: model, search: "") { _ in }
                let renderer = ImageRenderer(content: view.padding().frame(width: width).background(SjelSurface.canvas).environment(\.colorScheme, scheme))
                renderer.scale = 2
                let image = try #require(renderer.cgImage)
                #expect(image.height > 800)
                if let folder = ProcessInfo.processInfo.environment["SJEL_SNAPSHOT_DIR"] {
                    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                        .write(to: URL(filePath: folder).appending(path: "connections-\(size)-\(scheme == .dark ? "dark" : "light").png"))
                }
            }
        }
    }
}
