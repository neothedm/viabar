import AppKit
import Carbon.HIToolbox

/// System-wide hotkeys via Carbon's RegisterEventHotKey: no Accessibility
/// permission needed, and the key press is consumed by ViaBar.
@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: @MainActor () -> Void] = [:]
    private var nextID: UInt32 = 1
    private var handlerInstalled = false
    private let signature: OSType = 0x56424152  // "VBAR"

    private init() {}

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr else { return status }
            let id = hotKeyID.id
            MainActor.assumeIsolated { HotkeyCenter.shared.fire(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }

    private func fire(_ id: UInt32) {
        NSLog("[ViaBar] hotkey %u pressed", id)
        handlers[id]?()
    }

    /// Register a hotkey. Returns a token for `unregister`, or nil if the
    /// combination couldn't be registered (e.g. another app holds it).
    func register(_ hotkey: Hotkey, handler: @escaping @MainActor () -> Void) -> UInt32? {
        installHandler()
        guard let keyCode = hotkey.macKeyCode else { return nil }
        var modifiers: UInt32 = 0
        if hotkey.control { modifiers |= UInt32(controlKey) }
        if hotkey.option { modifiers |= UInt32(optionKey) }
        if hotkey.shift { modifiers |= UInt32(shiftKey) }
        if hotkey.command { modifiers |= UInt32(cmdKey) }

        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), modifiers, EventHotKeyID(signature: signature, id: id),
                                         GetEventDispatcherTarget(), 0, &ref)
        guard status == noErr, let ref else {
            NSLog("[ViaBar] couldn't register %@: %d", hotkey.text, status)
            return nil
        }
        NSLog("[ViaBar] registered %@ as %u", hotkey.text, id)
        refs[id] = ref
        handlers[id] = handler
        return id
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }
}

/// A volume-style overlay near the bottom of the screen. Updates in place and
/// fades 1.3 s after the last update.
@MainActor
final class HUDController {
    static let shared = HUDController()

    private let size = NSSize(width: 200, height: 200)
    private var panel: NSPanel?
    private var titleLabel = NSTextField(labelWithString: "")
    private var bigLabel = NSTextField(labelWithString: "")
    private var smallLabel = NSTextField(labelWithString: "")
    private var hideTask: Task<Void, Never>?

    private init() {}

    func show(title: String, big: String, small: String, isError: Bool = false) {
        let panel = self.panel ?? makePanel()
        titleLabel.stringValue = title
        bigLabel.stringValue = big
        // Shrink long text ("Medium High") until it fits the square.
        var points: CGFloat = 64
        while points > 20 {
            let font = NSFont.monospacedDigitSystemFont(ofSize: points, weight: .semibold)
            if (big as NSString).size(withAttributes: [.font: font]).width <= size.width - 20 { break }
            points -= 2
        }
        bigLabel.font = .monospacedDigitSystemFont(ofSize: points, weight: .semibold)
        bigLabel.textColor = isError ? .systemOrange : .labelColor
        smallLabel.stringValue = small

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let f = screen.frame
            panel.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + f.height * 0.18))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1300))
            guard !Task.isCancelled, let self, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; panel.animator().alphaValue = 0 },
                                                completionHandler: { MainActor.assumeIsolated {
                                                    if panel.alphaValue == 0 { panel.orderOut(nil) }
                                                } })
        }
    }

    /// Show a line of command output: "big|small", or just "big".
    func show(title: String, line: String) {
        let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let big = parts.first, !big.isEmpty else { return }
        show(title: title, big: big, small: parts.count > 1 ? parts[1] : "")
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 22
        bg.layer?.masksToBounds = true
        panel.contentView = bg

        func place(_ label: NSTextField, _ font: NSFont, y: CGFloat, height: CGFloat, color: NSColor) {
            label.font = font
            label.textColor = color
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: 8, y: y, width: size.width - 16, height: height)
            bg.addSubview(label)
        }
        place(titleLabel, .systemFont(ofSize: 17, weight: .medium), y: 148, height: 24, color: .secondaryLabelColor)
        place(bigLabel, .monospacedDigitSystemFont(ofSize: 64, weight: .semibold), y: 62, height: 78, color: .labelColor)
        place(smallLabel, .systemFont(ofSize: 17, weight: .regular), y: 26, height: 24, color: .secondaryLabelColor)
        self.panel = panel
        return panel
    }
}
