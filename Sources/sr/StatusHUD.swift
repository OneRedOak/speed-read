import AppKit
import SwiftUI

/// A small floating notice near the pointer for feedback on hotkey actions.
///
/// The hotkeys are pressed from other apps with the menu panel closed, so a
/// failure used to be nothing but the system alert sound. This says why.
///
/// It must never take focus: selection capture and per-app routing read the
/// frontmost app and its focused element at the next hotkey press. The panel
/// is non-activating, can never become key or main, ignores the mouse, and is
/// only ever ordered front — the app is never activated for it.
@MainActor
final class StatusHUD {
    static let shared = StatusHUD()

    private var panel: HUDPanel?
    private var hosting: NSHostingView<StatusHUDView>?
    private var showGeneration = 0
    private var dismissTask: Task<Void, Never>?

    /// Window level: above ordinary and floating windows, like other
    /// status-bar overlays.
    static let windowLevel = NSWindow.Level.statusBar

    /// How long a message stays up: long enough to read, never lingering.
    nonisolated static func displaySeconds(for message: String) -> Double {
        min(5.0, max(2.2, 1.4 + Double(message.count) * 0.045))
    }

    /// Where the notice goes: centred under the pointer (above it when there
    /// is no room below), kept inside the screen's visible area.
    nonisolated static func frame(size: NSSize, pointer: NSPoint, visible: NSRect) -> NSRect {
        let margin: CGFloat = 8
        let gap: CGFloat = 26
        var y = pointer.y - gap - size.height
        if y < visible.minY + margin { y = pointer.y + gap }
        var x = pointer.x - size.width / 2
        x = max(visible.minX + margin, min(x, visible.maxX - margin - size.width))
        y = max(visible.minY + margin, min(y, visible.maxY - margin - size.height))
        return NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    /// The frame of the notice while it is showing (nil otherwise).
    var visibleFrame: NSRect? {
        guard let panel, panel.isVisible else { return nil }
        return panel.frame
    }

    var canTakeFocus: Bool {
        guard let panel else { return false }
        return panel.canBecomeKey || panel.canBecomeMain || !panel.ignoresMouseEvents
    }

    func show(_ message: String, isProblem: Bool = true) {
        let view = StatusHUDView(
            message: message,
            symbol: isProblem ? "exclamationmark.circle.fill" : "info.circle.fill",
            tint: isProblem ? .orange : .secondary)

        let panel = self.panel ?? makePanel()
        self.panel = panel
        let hosting: NSHostingView<StatusHUDView>
        if let existing = self.hosting {
            existing.rootView = view
            hosting = existing
        } else {
            hosting = NSHostingView(rootView: view)
            hosting.autoresizingMask = [.width, .height]
            panel.contentView?.addSubview(hosting)
            self.hosting = hosting
        }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize

        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
        panel.setFrame(Self.frame(size: size, pointer: pointer, visible: visible), display: true)
        hosting.frame = panel.contentView?.bounds ?? NSRect(origin: .zero, size: size)
        panel.invalidateShadow()

        showGeneration += 1
        let generation = showGeneration
        dismissTask?.cancel()

        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }

        let seconds = Self.displaySeconds(for: message)
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.dismiss(generation: generation)
        }
    }

    /// Hide immediately (used when a new read starts).
    func hide() {
        dismissTask?.cancel()
        dismissTask = nil
        showGeneration += 1
        panel?.orderOut(nil)
    }

    private func dismiss(generation: Int) {
        guard generation == showGeneration, let panel else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                // A newer message may have arrived during the fade.
                guard let self, generation == self.showGeneration else { return }
                self.panel?.orderOut(nil)
            }
        })
    }

    private func makePanel() -> HUDPanel {
        let panel = HUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        // Order matters: `isFloatingPanel` resets the level to `.floating`.
        panel.isFloatingPanel = true
        panel.level = Self.windowLevel
        // Panels hide when their app is inactive by default — and sr is
        // inactive every time this is needed.
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: 12)
        effect.autoresizingMask = [.width, .height]
        panel.contentView = effect
        return panel
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// Never key, never main: showing it cannot move keyboard focus.
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct StatusHUDView: View {
    let message: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 380)
        .accessibilityElement(children: .combine)
    }
}
