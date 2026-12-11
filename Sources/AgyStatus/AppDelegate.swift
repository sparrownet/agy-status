import AppKit
import SwiftUI
import Combine
import AgyStatusCore

final class FloatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false // SwiftUI draws crisp rounded shadow
        self.isMovableByWindowBackground = true
        self.animationBehavior = .none
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let monitor = SessionMonitor()
    private var panel: FloatingHUDPanel?
    private var hostingView: NSHostingView<HUDView>?
    private var statusItem: NSStatusItem?
    private var cancellables: Set<AnyCancellable> = []

    private let frameOriginKey = "agy_status.windowOrigin"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupMenuBar()
        setupFloatingPanel()

        monitor.onMenuBarNeedsUpdate = { [weak self] in
            self?.resizePanelToFit()
            self?.updateMenuBarTitle()
        }

        monitor.$sessions
            .combineLatest(monitor.$compactMode, monitor.$pinnedSessionId, monitor.$showIdleSessions)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.resizePanelToFit()
                self?.updateMenuBarTitle()
            }
            .store(in: &cancellables)

        monitor.$privacyMode
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.resizePanelToFit()
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        monitor.start()
        resizePanelToFit()
        updateMenuBarTitle()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
    }

    private func setupFloatingPanel() {
        let initialOrigin = savedWindowOrigin() ?? defaultTopRightOrigin(width: 320, height: 110)
        let panel = FloatingHUDPanel(contentRect: NSRect(origin: initialOrigin, size: NSSize(width: 320, height: 110)))
        panel.delegate = self

        let rootView = HUDView(
            monitor: monitor,
            onHide: { [weak self] in self?.toggleHUDVisibility() },
            onRenameRequested: { [weak self] session in self?.promptRename(for: session) }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = hosting
        panel.orderFrontRegardless()

        self.panel = panel
        self.hostingView = hosting
    }

    private func resizePanelToFit() {
        guard let panel, let hosting = hostingView else { return }
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        let width = max(240, ceil(fitting.width))
        let height = max(56, ceil(fitting.height))

        var frame = panel.frame
        if abs(frame.size.width - width) < 1 && abs(frame.size.height - height) < 1 {
            return
        }
        // Anchor top-left so growing/shrinking expands downward naturally
        let topY = frame.origin.y + frame.size.height
        frame.size = NSSize(width: width, height: height)
        frame.origin.y = topY - height
        panel.setFrame(frame, display: true)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel else { return }
        let topY = panel.frame.origin.y + panel.frame.size.height
        UserDefaults.standard.set([panel.frame.origin.x, topY], forKey: frameOriginKey)
    }

    private func savedWindowOrigin() -> NSPoint? {
        guard let arr = UserDefaults.standard.array(forKey: frameOriginKey) as? [Double],
              arr.count == 2 else {
            return nil
        }
        let x = arr[0]
        let topY = arr[1]
        return NSPoint(x: x, y: topY - 110)
    }

    private func defaultTopRightOrigin(width: CGFloat, height: CGFloat) -> NSPoint {
        if let screen = NSScreen.main?.visibleFrame {
            return NSPoint(x: screen.maxX - width - 16, y: screen.maxY - height - 16)
        }
        return NSPoint(x: 900, y: 700)
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        self.statusItem = item
        rebuildMenu()
        updateMenuBarTitle()
    }

    private func updateMenuBarTitle() {
        guard let button = statusItem?.button else { return }
        let input = monitor.needsInputCount
        let done = monitor.doneCount
        let run = monitor.activeCount

        if input > 0 {
            button.title = "🔴 \(input)"
            button.toolTip = "\(input) agy session(s) waiting for your input"
        } else if done > 0 {
            button.title = "🟢 \(done)"
            button.toolTip = "\(done) agy session(s) done"
        } else if run > 0 {
            button.title = "🔵 \(run)"
            button.toolTip = "\(run) agy session(s) running"
        } else {
            button.title = "⚪ agy"
            button.toolTip = "No active agy sessions"
        }
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let isVisible = panel?.isVisible ?? false
        let toggleItem = NSMenuItem(
            title: isVisible ? "Hide Floating HUD" : "Show Floating HUD",
            action: #selector(toggleHUDVisibility),
            keyEquivalent: "h"
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let compactItem = NSMenuItem(
            title: "Compact Mode",
            action: #selector(toggleCompactMode),
            keyEquivalent: ""
        )
        compactItem.target = self
        compactItem.state = monitor.compactMode ? .on : .off
        menu.addItem(compactItem)

        let soundItem = NSMenuItem(
            title: "Chime When Session Finishes",
            action: #selector(toggleSound),
            keyEquivalent: ""
        )
        soundItem.target = self
        soundItem.state = monitor.soundEnabled ? .on : .off
        menu.addItem(soundItem)

        let idleItem = NSMenuItem(
            title: "Show Idle Sessions",
            action: #selector(toggleIdle),
            keyEquivalent: ""
        )
        idleItem.target = self
        idleItem.state = monitor.showIdleSessions ? .on : .off
        menu.addItem(idleItem)

        let privacyItem = NSMenuItem(
            title: "Privacy Mode (Hide Snippets)",
            action: #selector(togglePrivacyMode),
            keyEquivalent: ""
        )
        privacyItem.target = self
        privacyItem.state = monitor.privacyMode ? .on : .off
        menu.addItem(privacyItem)

        menu.addItem(.separator())

        let resetPosItem = NSMenuItem(
            title: "Reset HUD Position",
            action: #selector(resetHUDPosition),
            keyEquivalent: ""
        )
        resetPosItem.target = self
        menu.addItem(resetPosItem)

        if !monitor.dismissedAt.isEmpty {
            let restoreItem = NSMenuItem(
                title: "Restore Dismissed Sessions",
                action: #selector(clearDismissed),
                keyEquivalent: ""
            )
            restoreItem.target = self
            menu.addItem(restoreItem)
        }

        let refreshItem = NSMenuItem(
            title: "Refresh Now",
            action: #selector(refreshNow),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit AgyStatus",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    @objc private func toggleHUDVisibility() {
        guard let panel else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            resizePanelToFit()
            panel.orderFrontRegardless()
        }
        rebuildMenu()
    }

    @objc private func toggleCompactMode() {
        monitor.compactMode.toggle()
    }

    @objc private func toggleSound() {
        monitor.soundEnabled.toggle()
        rebuildMenu()
    }

    @objc private func toggleIdle() {
        monitor.showIdleSessions.toggle()
        rebuildMenu()
    }

    @objc private func togglePrivacyMode() {
        monitor.privacyMode.toggle()
        rebuildMenu()
    }

    @objc private func resetHUDPosition() {
        guard let panel else { return }
        UserDefaults.standard.removeObject(forKey: frameOriginKey)
        let origin = defaultTopRightOrigin(width: panel.frame.width, height: panel.frame.height)
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
    }

    @objc private func clearDismissed() {
        monitor.clearDismissed()
        rebuildMenu()
    }

    @objc private func refreshNow() {
        monitor.refresh()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func promptRename(for session: SessionStatus) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Rename Session Label"
        alert.informativeText = "Give this session a short display name (e.g. my-app). Leave blank to reset."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = monitor.label(for: session)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        if alert.runModal() == .alertFirstButtonReturn {
            monitor.setCustomLabel(field.stringValue, for: session.conversationId)
        }
    }
}
