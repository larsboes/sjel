import SjelKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Sjel in the share sheet. It keeps the item on the iPhone first, then sends it to the web app.
/// What did not arrive goes out when the app opens (`AppLifecycle`).
final class ShareViewController: UIViewController {
    /// iOS shows the sheet over another app, so an answer that takes longer is left to the app.
    private static let patience = Duration.seconds(6), picturePatience = Duration.seconds(12)

    override func viewDidLoad() {
        super.viewDidLoad()
        Task { [weak self] in
            guard let (text, link, pictures) = await self?.shared() else { return }
            self?.show(SharedItemSheet(text: text, link: link, pictures: pictures, hour: Calendar.current.component(.hour, from: .now), save: Self.save) {
                self?.extensionContext?.completeRequest(returningItems: nil)
            })
        }
    }

    private func show(_ sheet: SharedItemSheet) {
        // An extension does not take the accent colour of its asset catalog by itself.
        let host = UIHostingController(rootView: sheet.tint(Color("AccentColor")))
        host.view.tintColor = UIColor(named: "AccentColor")
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    /// The first link and the words that came with it, or the pictures. A link can also come as text.
    private func shared() async -> (String, URL?, [SharedPicture]) {
        let items = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }, parts = items.flatMap { $0.attachments ?? [] }
        var link: URL?, text = items.compactMap { $0.attributedContentText?.string }.first { !$0.isEmpty } ?? ""
        // A shared page can include a preview image. Keep the link in that case.
        for part in parts where link == nil {
            if let url = await load(URL.self, from: part), ["http", "https"].contains(url.scheme?.lowercased()) { link = url }
        }
        if link == nil {
            var pictures: [SharedPicture] = []
            // One after the other, because an extension gets little memory.
            for part in parts { if let picture = await picture(part) { pictures.append(picture) } }
            if !pictures.isEmpty { return ("", nil, pictures) }
        }
        for part in parts where text.isEmpty { text = await load(String.self, from: part) ?? "" }
        if link == nil { link = PlanCapture(text).link }
        if let link { text = text.replacing(link.absoluteString, with: "") }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), link, [])
    }

    /// The file goes when the closure ends, so the copies are made in it.
    private func picture(_ part: NSItemProvider) async -> SharedPicture? {
        guard part.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return nil }
        return await withCheckedContinuation { done in
            _ = part.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { file, _ in done.resume(returning: file.flatMap { SharedPicture($0) }) }
        }
    }

    private func load<Value: _ObjectiveCBridgeable & Sendable>(_ type: Value.Type, from part: NSItemProvider) async -> Value? where Value._ObjectiveCType: NSItemProviderReading {
        guard part.canLoadObject(ofClass: type) else { return nil }
        return await withCheckedContinuation { done in _ = part.loadObject(ofClass: type) { value, _ in done.resume(returning: value) } }
    }

    @Sendable private static func save(_ item: SharedItem, picture: SharedPicture?) async throws -> SharedItemQueue.Outcome {
        let queue = SharedItemQueue()
        try queue.keep(item, picture: picture)
        guard let address = Bundle.main.object(forInfoDictionaryKey: "SjelWebURL") as? String, let server = URL(string: address), server.host() != nil else { return .waiting }
        // This store lives as long as the sheet. The app has the lasting one.
        let folder = URL.temporaryDirectory.appending(path: "records-\(item.id.uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RecordStore(server: server, folder: folder)
        return await withTaskGroup(of: SharedItemQueue.Outcome.self) { group in
            // The item is safe on the iPhone, so the app tells the owner about a refusal.
            group.addTask { (try? await queue.send(item, to: store, keepsOutbox: false)) ?? .waiting }
            group.addTask { try? await Task.sleep(for: picture == nil ? patience : picturePatience); return .waiting }
            defer { group.cancelAll() }
            return await group.next() ?? .waiting
        }
    }
}
