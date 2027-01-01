import AppKit
import AvoKit
import AvoProtocol
import IOSurface

/// Android's primary scanout, owned by the daemon for the lifetime of a boot.
/// Unlike an app window, its size and lifetime never change Android's display.
@MainActor
public final class PhoneWindow: NSObject, NSWindowDelegate {
    public enum Event: Sendable {
        case input(Data)
        case visibility(open: Bool, visible: Bool)
    }

    private let stream = AsyncStream.makeStream(of: Event.self)
    public var events: AsyncStream<Event> { stream.stream }

    private var window: NSWindow?
    private var display: DisplayView?
    private var pacing: FrameRateHint?
    private var open = false
    private var fps = 60

    public func setCap(_ cap: Int) {
        fps = cap
        pacing?.setCap(cap)
    }

    /// The renderer can receive the first swapchain before Android is ready.
    public func setSurfaces(_ surfaces: [IOSurface]) {
        guard let surface = surfaces.first else { return }
        let size = CGSize(width: surface.width, height: surface.height)
        if display == nil {
            guard let renderer = MetalRenderer() else { return }
            renderer.isOnScreen = false
            let view = DisplayView(renderer: renderer)
            view.unregisterDraggedTypes()
            view.send = { [weak self] record in
                guard let bytes = try? InputWire.encode(record) else { return }
                self?.stream.continuation.yield(.input(Data(bytes)))
            }
            display = view
        }
        display?.setDisplaySize(size)
        display?.renderer.setSurfaces(surfaces)
        if open && window == nil { show() }
    }

    public func present(index: Int, sequence: UInt64) {
        display?.renderer.present(index: index, sequence: sequence)
    }

    public func show() {
        open = true
        guard let display else { return }
        if window == nil {
            let size = display.displaySize
            let available = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 900)
            let scale = min(420 / size.width, (available.height - 80) / size.height, available.width * 0.9 / size.width)
            let phone = PhoneDisplayWindow(contentRect: NSRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale),
                                           styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            phone.title = "Android"
            phone.isReleasedWhenClosed = false
            phone.tabbingMode = .disallowed
            phone.collectionBehavior = .fullScreenPrimary
            phone.contentView = display
            phone.contentMinSize = NSSize(width: 240, height: 240)
            phone.contentAspectRatio = size
            phone.acceptsMouseMovedEvents = true
            phone.center()
            phone.setFrameAutosaveName("AvoPhone")
            phone.delegate = self
            let controls = NSTitlebarAccessoryViewController()
            let buttons = NSStackView(views: [
                button("chevron.left", String(localized: "Back", bundle: .windowHost), code: 4),
                button("circle", String(localized: "Home", bundle: .windowHost), code: 3),
                button("square.on.square", String(localized: "Recent apps", bundle: .windowHost), code: 187),
            ])
            buttons.spacing = 6
            buttons.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 10)
            buttons.setFrameSize(buttons.fittingSize)
            controls.layoutAttribute = .right
            controls.view = buttons
            phone.addTitlebarAccessoryViewController(controls)
            window = phone
            pacing = FrameRateHint(view: display, renderer: display.renderer)
            pacing?.setCap(fps)
        }
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(display)
        updateVisibility()
    }

    private func button(_ symbol: String, _ label: String, code: Int) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: self, action: #selector(navigate))
        button.isBordered = false
        button.toolTip = label
        button.tag = code
        button.refusesFirstResponder = true
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    @objc private func navigate(_ sender: NSButton) {
        let code = UInt32(sender.tag)
        display?.send?(.key(KeyEvent(displayID: 0, action: .down, keyCode: code)))
        display?.send?(.key(KeyEvent(displayID: 0, action: .up, keyCode: code)))
    }

    public func windowDidResignKey(_ notification: Notification) { display?.releaseAll() }
    public func windowDidChangeOcclusionState(_ notification: Notification) { updateVisibility() }

    public func windowWillClose(_ notification: Notification) {
        display?.releaseAll()
        open = false
        updateVisibility()
    }

    private func updateVisibility() {
        let visible = open && window?.occlusionState.contains(.visible) == true
        display?.renderer.isOnScreen = visible
        pacing?.setOnScreen(visible)
        stream.continuation.yield(.visibility(open: open, visible: visible))
    }

    /// The VM stopped. Drop the old swapchain even if its window was hidden.
    public func stop() {
        open = false
        window?.close()
        window = nil
        pacing?.stop()
        pacing = nil
        display = nil
    }
}

/// The daemon is an accessory app, so it has no Window menu to handle these.
private final class PhoneDisplayWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil); return true
            case "m": performMiniaturize(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
