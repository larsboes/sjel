import SwiftUI

/// Keeps a scan on screen. A link, a Spotlight result or a Handoff that arrives during a scan waits until the
/// scan screen closes, because leaving that screen deletes its photos. Only the last one opens.
@MainActor @Observable
final class NavigationHold {
    private var holders = Set<UUID>()
    private var waiting: (() -> Void)?

    var isWaiting: Bool { waiting != nil }

    func run(_ navigation: @escaping () -> Void) {
        if holders.isEmpty { navigation() } else { waiting = navigation }
    }

    func begin(_ holder: UUID) { holders.insert(holder) }

    func end(_ holder: UUID) {
        holders.remove(holder)
        guard holders.isEmpty, let navigation = waiting else { return }
        waiting = nil
        navigation()
    }
}

private struct HoldsNavigation: ViewModifier {
    @Environment(NavigationHold.self) private var hold: NavigationHold?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .navigationSubtitle(hold?.isWaiting == true ? "A link opens when you close this scan" : "")
            .onAppear { hold?.begin(id) }
            // After this update, so the scan screen is gone before the page changes.
            .onDisappear { Task { hold?.end(id) } }
    }
}

extension View {
    func holdsNavigation() -> some View { modifier(HoldsNavigation()) }
}
