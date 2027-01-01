import AppKit
import Carbon.HIToolbox

private final class QuickPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class QuickTerminal: NSObject, NSWindowDelegate {
    private(set) var session: Session?
    private var panel: NSPanel?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var hiding = false
    var isKey: Bool { panel?.isKeyWindow == true }

    func register() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        guard Preferences.quickTerminal else { return }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
                MainActor.assumeIsolated {
                    Unmanaged<QuickTerminal>.fromOpaque(context!).takeUnretainedValue().toggle()
                }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_Grave), UInt32(controlKey), EventHotKeyID(signature: 0x54524D59, id: 1),
                                         GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { NSLog("Termy: the quick terminal shortcut is in use by another app") }
    }

    func toggle() {
        if let panel, panel.isVisible, !hiding { hide() } else { show() }
    }

    func style() {
        session?.style()
        panel?.contentView?.layer?.backgroundColor = NSColor.terminalBackground.cgColor
    }

    private func show() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }
        let area = screen.visibleFrame
        let frame = NSRect(x: area.minX, y: area.maxY - floor(area.height * 0.45), width: area.width, height: floor(area.height * 0.45))
        let panel = panel ?? makePanel()
        self.panel = panel
        hiding = false
        panel.setFrame(frame, display: false)
        if session == nil { start(in: panel) }
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(session?.terminal)
        fade(panel, to: 1) {}
    }

    private func makePanel() -> NSPanel {
        let panel = QuickPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = Surface(.terminalBackground)
        panel.delegate = self
        return panel
    }

    private func start(in panel: NSPanel) {
        guard let content = panel.contentView else { return }
        let session = Session(destination: .local, frame: content.bounds.insetBy(dx: 14, dy: 12))
        session.terminal.autoresizingMask = [.width, .height]
        session.onExit = { [weak self] in
            DispatchQueue.main.async { self?.close() }
        }
        content.addSubview(session.terminal)
        self.session = session
        session.start()
    }

    func close() {
        session?.finish()
        session?.terminal.terminate()
        session?.terminal.removeFromSuperview()
        session = nil
        hide()
    }

    func hide() {
        guard let panel, panel.isVisible, !hiding else { return }
        hiding = true
        fade(panel, to: 0) { [weak self] in
            guard let self, hiding else { return }
            hiding = false
            panel.orderOut(nil)
        }
    }

    private func fade(_ panel: NSPanel, to alpha: CGFloat, done: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.14
            panel.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { done() }
        }
    }

    func windowDidResignKey(_ notification: Notification) { hide() }
}
