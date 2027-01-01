import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Sjel

/// Send events only to the hidden test window. No app launch, system input or Gmail session.
@MainActor struct MailKeyboardTests {
    @Test(.serialized, arguments: [MailResult.task, .note])
    func draftAndListUseTheSameKeysIndependently(_ kind: MailResult) async throws {
        let made = try MailReviewTests.setup(), review = made.review
        defer { try? FileManager.default.removeItem(at: made.vault) }
        await review.load()
        let mail = try made.mail(kind == .task ? "form for berth 12" : "whitepaper")
        review.selection = mail.id
        let next = try #require(review.order.drop(while: { $0.id != mail.id }).dropFirst().first)
        let page = MailReviewView(review: review, hour: 14, tripPage: { _ in nil }) {}
        let host = NSHostingView(rootView: page)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        // SwiftUI applies focus changes on a later pass through the main run loop.
        func waitForFocus(_ ready: () -> Bool) async throws {
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(10))
                if ready() { return }
            }
            try #require(ready(), "The Mail window did not finish changing focus.")
        }

        func press(_ key: KeyEquivalent, _ code: Int, flags: NSEvent.ModifierFlags = []) throws {
            let text = String(key.character)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text.lowercased(),
                                                     isARepeat: false, keyCode: UInt16(code)))
            window.sendEvent(event)
        }

        func draft() -> String? { kind == .task ? review.forms[mail.id]?.draft?.name : review.forms[mail.id]?.note }
        func fields(_ view: NSView) -> [NSTextField] { view.subviews.compactMap { $0 as? NSTextField } + view.subviews.flatMap(fields) }

        try await waitForFocus { window.firstResponder is NSView }
        let list = try #require(window.firstResponder)
        let field = try #require(fields(host).first { $0.stringValue == mail.subject })
        try #require(window.makeFirstResponder(field))
        field.selectText(nil)
        try await waitForFocus { field.currentEditor() != nil }
        try press("j", kVK_ANSI_J)
        try #require(review.selection == mail.id, "Typing J must keep the same message selected.")
        try press("k", kVK_ANSI_K)
        try press("a", kVK_ANSI_A)
        try press("e", kVK_ANSI_E)
        try press("t", kVK_ANSI_T)
        try press("K", kVK_ANSI_K, flags: .shift)
        try press(.upArrow, kVK_UpArrow, flags: [.function, .numericPad])
        try #require(review.selection == mail.id)
        try press(.downArrow, kVK_DownArrow, flags: [.function, .numericPad])
        try #require(review.selection == mail.id)
        try #require(draft() == "jkaetK")
        try press(.escape, kVK_Escape)
        try await waitForFocus { window.firstResponder === list }
        try press("j", kVK_ANSI_J)
        try #require(review.selection == next.id, "After Escape, J must select the next message.")
        try press("k", kVK_ANSI_K)
        try #require(review.selection == mail.id)
        try press(.downArrow, kVK_DownArrow, flags: [.function, .numericPad])
        try #require(review.selection == next.id)
        try press(.upArrow, kVK_UpArrow, flags: [.function, .numericPad])
        #expect(review.selection == mail.id)
        #expect(draft() == "jkaetK")
        #expect(review.forms[mail.id]?.result == kind)
        #expect(review.saved.isEmpty && review.decisions.isEmpty && review.steps.isEmpty && made.desk.moves.isEmpty)
    }
}
