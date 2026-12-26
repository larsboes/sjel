import AppKit
import Testing
@testable import Sjel

@MainActor enum SjelWindowLifecycleTests {
    @Test static func main() async {
        _ = NSApplication.shared
        var policies: [NSApplication.ActivationPolicy] = []
        // An absolute-path suite keeps the plist in the temporary folder, not in ~/Library/Preferences.
        let suite = FileManager.default.temporaryDirectory.appending(path: "sjel-window-lifecycle-\(UUID()).defaults").path
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["smiverk"], forKey: SjelAppDelegate.openScenesKey)
        let delegate = SjelAppDelegate(defaults: defaults) { policies.append($0) }
        #expect(delegate.takeScenesToRestore() == ["smiverk"], "Launch should reopen the windows open at the last quit")
        #expect(delegate.takeScenesToRestore().isEmpty, "Restore runs once per launch")
        func saved() -> [String] { defaults.stringArray(forKey: SjelAppDelegate.openScenesKey) ?? [] }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        #expect(policies == [.accessory])
        policies.removeAll()

        let workspace = FixtureWindow()
        workspace.title = "Media"
        let soundscape = FixtureWindow()
        soundscape.title = "Soundscape"
        let transient = FixtureWindow()
        for (window, id) in [(workspace, "smiverk"), (soundscape, "soundscape-popout")] {
            window.contentView?.addSubview(WorkspaceWindowRegistration.RegistrationView(sceneID: id, register: delegate.register))
            window.fixtureVisible = true
        }
        #expect(saved() == ["smiverk", "soundscape-popout"], "A window counts as open from the moment it registers")

        transient.signalClose()
        soundscape.signalClose()
        #expect(policies.isEmpty, "Closing a transient or the popout should not hide the renamed workspace")
        #expect(saved() == ["smiverk"], "A closed popout should not reopen at the next launch")

        workspace.fixtureVisible = false
        workspace.fixtureMinimized = true
        soundscape.fixtureVisible = true
        soundscape.signalClose()
        #expect(policies.isEmpty, "A minimized workspace is still open")

        workspace.signalClose()
        #expect(policies == [.accessory], "Closing the last workspace should leave only the menu-bar app")
        #expect(saved().isEmpty, "With every window closed, the next launch stays in the menu bar")

        workspace.fixtureVisible = true
        workspace.signalClose()
        #expect(policies == [.accessory, .accessory], "Reopening the same window should keep its registration")

        workspace.fixtureVisible = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: workspace)
        #expect(saved() == ["smiverk"], "A reopened window counts as open again")
        let frame = NSRect(origin: NSScreen.screens.last!.visibleFrame.insetBy(dx: 80, dy: 80).origin,
                           size: NSSize(width: 520, height: 360))
        workspace.setFrame(frame, display: false)
        _ = delegate.applicationShouldTerminate(NSApplication.shared)
        workspace.signalClose()
        #expect(saved() == ["smiverk"], "Quitting closes windows but must keep them for the next launch")
        let nextLaunch = SjelAppDelegate(defaults: defaults) { _ in }
        let restored = FixtureWindow()
        nextLaunch.register(restored, sceneID: "smiverk")
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(restored.frame == frame, "Restore the original screen and frame")
        restored.setFrameOrigin(.zero)
        let movedFrame = restored.frame
        nextLaunch.register(restored, sceneID: "smiverk")
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(restored.frame == movedFrame, "A new content view must not undo a manual move")
        print("Passed workspace lifecycle: transient close, renamed and minimized workspace, last-window close and reopen, restore after quit.")
    }

    private final class FixtureWindow: NSWindow {
        var fixtureVisible = false
        var fixtureMinimized = false
        override var isVisible: Bool { fixtureVisible }
        override var isMiniaturized: Bool { fixtureMinimized }

        init() {
            super.init(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        }

        func signalClose() {
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: self)
            fixtureVisible = false
            fixtureMinimized = false
        }
    }
}
