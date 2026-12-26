import CoreGraphics
import Observation

struct PreviewWindow: Equatable {
    let visible: [String]
    let ids: [String]

    init(visible: [String], neighbors: [String] = []) {
        self.visible = visible
        var unique = Set(visible)
        ids = visible + neighbors.filter { unique.insert($0).inserted }.prefix(6)
    }
}

extension ReviewComparison {
    func window(index: Int, left: String, right: String?, reviewed: (String) -> Bool) -> PreviewWindow {
        let step = steps[index]
        var neighbors: [String] = []
        if let right {
            neighbors = [1, -1].compactMap { step.adjacentChallenger(from: right, direction: $0, excluding: left) }
        } else if let next = steps.dropFirst(index + 1).first(where: { !reviewed($0.shots[0].id) }) {
            neighbors.append(next.shots[0].id)
        }
        for i in [index + 1, index - 1] where steps.indices.contains(i) {
            neighbors += steps[i].shots.prefix(2).map(\.id)
        }
        return PreviewWindow(visible: [left, right].compactMap { $0 }, neighbors: neighbors)
    }
}

/// One owner's visible images and a bounded lookahead. A prefetched image is
/// available during the first body evaluation, before the new pane's task runs.
@MainActor @Observable final class ComparisonPreviews {
    private(set) var images: [String: CGImage] = [:]
    private(set) var finished: Set<String> = []
    @ObservationIgnored private var jobs: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var networkAllowed = false

    func show(_ window: PreviewWindow, allowDownload: Bool,
              load: @escaping @Sendable (String, Bool) async -> CGImage? = comparisonImage) {
        if networkAllowed != allowDownload {
            stop()
            networkAllowed = allowDownload
        }
        let wanted = Set(window.ids)
        for id in jobs.keys where !wanted.contains(id) {
            jobs.removeValue(forKey: id)?.cancel()
        }
        images = images.filter { wanted.contains($0.key) }
        finished.formIntersection(wanted)
        for id in window.ids where jobs[id] == nil && !finished.contains(id) {
            jobs[id] = Task(priority: window.visible.contains(id) ? .userInitiated : .utility) {
                guard !Task.isCancelled else { return }
                let image = await load(id, allowDownload)
                guard !Task.isCancelled else { return }
                images[id] = image
                finished.insert(id)
                jobs[id] = nil
            }
        }
    }

    func stop() {
        for job in jobs.values { job.cancel() }
        jobs.removeAll()
        images.removeAll()
        finished.removeAll()
    }
}
