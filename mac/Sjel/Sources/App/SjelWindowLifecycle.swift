import SwiftUI

@MainActor
final class SjelAppDelegate: NSObject, NSApplicationDelegate {
    /// Scene IDs of the windows open at the last quit, so a relaunch (an update, a rebuild) reopens them.
    static let openScenesKey = "sjel.openScenesAtQuit"

    private let workspaceWindows = NSMapTable<NSWindow, NSString>.weakToStrongObjects()
    private let setPolicy: (NSApplication.ActivationPolicy) -> Void
    private static let framesKey = "sjel.windowFramesAtQuit"
    private var pendingFrames: [String: String]
    private let defaults: UserDefaults
    private var isTerminating = false
    private var pendingRestore: [String]?

    override convenience init() {
        self.init(setPolicy: { _ = NSApp.setActivationPolicy($0) })
    }

    init(defaults: UserDefaults = .standard, setPolicy: @escaping (NSApplication.ActivationPolicy) -> Void) {
        self.defaults = defaults
        self.setPolicy = setPolicy
        // Read before any window registers and overwrites the saved list.
        self.pendingRestore = defaults.stringArray(forKey: Self.openScenesKey) ?? []
        self.pendingFrames = defaults.dictionary(forKey: Self.framesKey) as? [String: String] ?? [:]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setPolicy(hasOpenWorkspace() ? .regular : .accessory)
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        // SwiftUI reuses a closed scene window when it opens again, without a new registration.
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        HardwareGuard.shared.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Quitting closes every window. Keep the list as it was before that.
        isTerminating = true
        var frames: [String: String] = [:]
        for window in openWindows() where !window.styleMask.contains(.fullScreen) {
            if let id = workspaceWindows.object(forKey: window) {
                frames[id as String] = NSStringFromRect(window.frame)
            }
        }
        defaults.set(frames, forKey: Self.framesKey)
        // A paused process stays stopped without Sjel, so resume it before quitting.
        HardwareGuard.shared.releaseNow()
        return .terminateNow
    }

    /// The scenes to reopen at launch. Returns them once; later calls return an empty list.
    func takeScenesToRestore() -> [String] {
        defer { pendingRestore = nil }
        return pendingRestore ?? []
    }

    func register(_ window: NSWindow, sceneID: String) {
        workspaceWindows.setObject(sceneID as NSString, forKey: window)
        if let frame = pendingFrames.removeValue(forKey: sceneID) {
            // AppKit's saved-frame descriptor rescales onto the current monitor. Use desktop
            // coordinates after SwiftUI places the scene, or leave its placement if the screen is gone.
            DispatchQueue.main.async { [weak window] in
                let rect = NSRectFromString(frame)
                guard let window, !rect.isEmpty,
                      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) })
                else { return }
                window.setFrame(window.constrainFrameRect(rect, to: screen), display: false)
            }
        }
        // The window is not on screen yet when its content view moves in, so count it here.
        saveOpenScenes(adding: window)
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, workspaceWindows.object(forKey: window) != nil,
              !isTerminating else { return }
        saveOpenScenes(adding: window)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, workspaceWindows.object(forKey: window) != nil else { return }
        if !hasOpenWorkspace(excluding: window) { setPolicy(.accessory) }
        guard !isTerminating else { return }
        saveOpenScenes(excluding: window)
    }

    private func openWindows(excluding closing: NSWindow? = nil) -> [NSWindow] {
        (workspaceWindows.keyEnumerator().allObjects as? [NSWindow] ?? [])
            .filter { $0 !== closing && ($0.isVisible || $0.isMiniaturized) }
    }

    private func hasOpenWorkspace(excluding closing: NSWindow? = nil) -> Bool {
        !openWindows(excluding: closing).isEmpty
    }

    private func saveOpenScenes(adding opening: NSWindow? = nil, excluding closing: NSWindow? = nil) {
        let windows = openWindows(excluding: closing) + [opening].compactMap { $0 }
        let ids = Set(windows.compactMap { workspaceWindows.object(forKey: $0) as String? })
        defaults.set(ids.sorted(), forKey: Self.openScenesKey)
    }
}

struct WorkspaceWindowRegistration: NSViewRepresentable {
    let sceneID: String
    let register: (NSWindow, String) -> Void

    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView(sceneID: sceneID, register: register)
    }

    func updateNSView(_ view: RegistrationView, context: Context) {}

    final class RegistrationView: NSView {
        private let sceneID: String
        private let register: (NSWindow, String) -> Void

        init(sceneID: String, register: @escaping (NSWindow, String) -> Void) {
            self.sceneID = sceneID
            self.register = register
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { register(window, sceneID) }
        }
    }
}
