/// Back and Forward over routes, like a browser. Opening the current route again changes nothing.
public struct NavigationHistory: Equatable, Sendable {
    public private(set) var current: SjelRoute
    private var back: [SjelRoute] = []
    private var forward: [SjelRoute] = []
    /// Back keeps this many steps; older steps drop off.
    public static let limit = 50

    public init(start: SjelRoute = .today) {
        current = start
    }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    public mutating func open(_ route: SjelRoute) {
        guard route != current else { return }
        back.append(current)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        forward.removeAll()
        current = route
    }

    public mutating func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(current)
        current = previous
    }

    public mutating func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(current)
        current = next
    }
}
