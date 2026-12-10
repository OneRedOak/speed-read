import AppKit
import Foundation
import SRCore
import Testing
@testable import sr

// MARK: - Selection capture order

@Suite struct SelectionCaptureOrderTests {
    private final class Calls {
        var accessibility = 0
        var copy = 0
    }

    private func text(_ result: SelectionCapture.CaptureResult) -> (String, SelectionCapture.Method)? {
        if case .text(let text, let method, _) = result { return (text, method) }
        return nil
    }

    @Test func anAccessibilitySelectionNeverTouchesTheClipboard() {
        let calls = Calls()
        let result = SelectionCapture.resolve(
            readAccessibility: { calls.accessibility += 1; return .text("Hello.", sourceBundleID: "a") },
            copy: { calls.copy += 1; return .empty })
        #expect(text(result)?.0 == "Hello.")
        #expect(text(result)?.1 == .accessibility)
        #expect(calls.accessibility == 1)
        #expect(calls.copy == 0)
    }

    @Test func copyIsUsedWhenAccessibilityHasNothing() {
        let calls = Calls()
        let result = SelectionCapture.resolve(
            readAccessibility: { calls.accessibility += 1; return .none },
            copy: { calls.copy += 1; return .text("Copied.", method: .copyFallback, sourceBundleID: nil) })
        #expect(text(result)?.0 == "Copied.")
        #expect(text(result)?.1 == .copyFallback)
        #expect(calls.accessibility == 1)
    }

    /// The reported pattern: a press finds nothing, the same press a moment
    /// later works. Accessibility is asked once more before giving up.
    @Test func accessibilityIsAskedAgainAfterCopyFindsNothing() {
        let calls = Calls()
        let result = SelectionCapture.resolve(
            readAccessibility: {
                calls.accessibility += 1
                return calls.accessibility == 1 ? .none : .text("Now readable.", sourceBundleID: "a")
            },
            copy: { calls.copy += 1; return .empty })
        #expect(text(result)?.0 == "Now readable.")
        #expect(text(result)?.1 == .accessibility)
        #expect(calls.accessibility == 2)
        #expect(calls.copy == 1)
    }

    @Test func nothingAnywhereIsEmptyAfterExactlyOneRetry() {
        let calls = Calls()
        let result = SelectionCapture.resolve(
            readAccessibility: { calls.accessibility += 1; return .text("  \n", sourceBundleID: nil) },
            copy: { calls.copy += 1; return .empty })
        guard case .empty = result else {
            Issue.record("expected .empty")
            return
        }
        #expect(calls.accessibility == 2)
        #expect(calls.copy == 1)
    }

    /// Protected content stays refused however it is reached.
    @Test func concealedContentIsRefusedOnTheRetryToo() {
        let calls = Calls()
        let result = SelectionCapture.resolve(
            readAccessibility: {
                calls.accessibility += 1
                return calls.accessibility == 1 ? .none : .concealed
            },
            copy: { .empty })
        guard case .concealed = result else {
            Issue.record("expected .concealed")
            return
        }
    }

    @Test func aConcealedClipboardEndsTheAttempt() {
        let calls = Calls()
        let result = SelectionCapture.resolve(
            readAccessibility: { calls.accessibility += 1; return .none },
            copy: { .concealed })
        guard case .concealed = result else {
            Issue.record("expected .concealed")
            return
        }
        #expect(calls.accessibility == 1)
    }
}

// MARK: - Hold-to-repeat

@Suite struct KeyHoldTrackerTests {
    @Test func aPressIsHeldUntilItIsReleased() {
        let holds = KeyHoldTracker()
        let press = holds.press()
        #expect(holds.isHeld(press))
        holds.release()
        #expect(!holds.isHeld(press))
    }

    /// A quick tap: the release is recorded before the main actor gets to
    /// the press. The press must already read as released — no repeat starts.
    @Test func aReleaseRecordedBeforeThePressIsHandledStillCounts() {
        let holds = KeyHoldTracker()
        let press = holds.press()
        holds.release()
        #expect(!holds.isHeld(press))
        // …and a release never reaches forward to a later press.
        let next = holds.press()
        #expect(holds.isHeld(next))
    }

    @Test func aNewPressSupersedesAnEarlierOne() {
        let holds = KeyHoldTracker()
        let first = holds.press()
        let second = holds.press()
        #expect(!holds.isHeld(first))
        #expect(holds.isHeld(second))
        holds.release()
        #expect(!holds.isHeld(second))
    }

    @Test func aStrayReleaseIsHarmless() {
        let holds = KeyHoldTracker()
        holds.release()
        let press = holds.press()
        #expect(holds.isHeld(press))
    }

    @Test func repeatsFromOneHoldAreBounded() {
        // 30 repeats at 200 ms: a key-up that never arrives cannot rewind
        // for more than a few seconds.
        #expect(AppState.maxSeekRepeats <= 40)
        #expect(AppState.seekStepSeconds == 5)
    }
}

// MARK: - Floating notice

@Suite @MainActor struct StatusHUDTests {
    private let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
    private let size = NSSize(width: 220, height: 38)

    @Test func theNoticeSitsCentredJustBelowThePointer() {
        let frame = StatusHUD.frame(size: size, pointer: NSPoint(x: 700, y: 500), visible: visible)
        #expect(frame.midX == 700)
        #expect(frame.maxY < 500)
        #expect(500 - frame.maxY < 40)
        #expect(frame.size == size)
    }

    @Test func itMovesAboveThePointerNearTheBottomEdge() {
        let frame = StatusHUD.frame(size: size, pointer: NSPoint(x: 700, y: 20), visible: visible)
        #expect(frame.minY > 20)
        #expect(visible.contains(frame))
    }

    @Test(arguments: [
        NSPoint(x: 2, y: 870), NSPoint(x: 1438, y: 3), NSPoint(x: -50, y: 2_000), NSPoint(x: 5_000, y: -40),
    ])
    func itAlwaysStaysInsideTheScreen(pointer: NSPoint) {
        let frame = StatusHUD.frame(size: size, pointer: pointer, visible: visible)
        #expect(visible.contains(frame))
    }

    @Test func messagesStayUpLongEnoughToReadButNeverLinger() {
        #expect(StatusHUD.displaySeconds(for: "No selection found") >= 2.2)
        #expect(StatusHUD.displaySeconds(for: String(repeating: "long message ", count: 40)) == 5.0)
    }

    /// Opt-in (`SR_HUD_TESTS=1`): puts a real window on screen. The point is
    /// what must NOT happen — the frontmost app and keyboard focus stay
    /// exactly where they were, or the next hotkey press would read the
    /// wrong app.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SR_HUD_TESTS"] == "1"))
    func showingTheNoticeNeverTakesFocus() async throws {
        _ = NSApplication.shared
        let frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let hud = StatusHUD()
        hud.show("No selection found")
        try await Task.sleep(for: .milliseconds(500))

        let frame = try #require(hud.visibleFrame)
        #expect(!hud.canTakeFocus)
        #expect(!NSApp.isActive)
        #expect(NSApp.keyWindow == nil)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == frontBefore)

        // The window server's view: on screen, where it was put, at the
        // overlay level — while this process is not the active app (panels
        // hide on deactivate unless told otherwise).
        let pid = ProcessInfo.processInfo.processIdentifier
        let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]]) ?? []
        let mine = onScreen.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }
        let window = try #require(mine.first, "the notice is not on screen")
        #expect(window[kCGWindowLayer as String] as? Int == StatusHUD.windowLevel.rawValue)
        let bounds = try #require(
            (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) })
        #expect(abs(bounds.width - frame.width) <= 1)
        #expect(abs(bounds.height - frame.height) <= 1)
        #expect(abs(bounds.minX - frame.minX) <= 1)
        let screen = try #require(NSScreen.screens.first { $0.frame.intersects(frame) })
        #expect(screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(frame))

        // Optional picture for a human to look at.
        if let directory = ProcessInfo.processInfo.environment["SR_UI_OUTPUT"],
           let number = window[kCGWindowNumber as String] as? Int {
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(number), directory + "/status-hud.png"]
            try? capture.run()
            capture.waitUntilExit()
            print("HUD frame \(frame) window \(number) size \(bounds.size)")
        }

        // A second message replaces the first in the same window.
        hud.show("Skipped 2 fragments the voice couldn't read", isProblem: false)
        try await Task.sleep(for: .milliseconds(200))
        let wider = try #require(hud.visibleFrame)
        #expect(wider.width > frame.width)

        hud.hide()
        #expect(hud.visibleFrame == nil)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == frontBefore)
    }
}
