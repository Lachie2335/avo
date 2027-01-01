import SwiftUI
import AVFoundation
import AvoInput

struct ScreenGeometry {
    let pixels: CGSize
    let bounds: CGRect
    var image: CGRect { AVMakeRect(aspectRatio: pixels, insideRect: bounds) }
    func convert(_ point: CGPoint) -> CGPoint {
        let area = image
        guard area.width > 0, area.height > 0 else { return .zero }
        return CGPoint(x: min(max(0, (point.x - area.minX) / area.width), 1) * (pixels.width - 1),
                       y: min(max(0, (point.y - area.minY) / area.height), 1) * (pixels.height - 1))
    }
}

struct Screen: UIViewRepresentable {
    let session: Session
    func makeUIView(context: Context) -> TouchSurface { TouchSurface(session) }
    func updateUIView(_ view: TouchSurface, context: Context) {
        view.pixels = session.dimensions
        let requested = session.keyboard
        guard requested != view.isFirstResponder else { return }
        // UIKit keyboard changes invalidate SwiftUI's safe area. Finish this update first.
        Task { @MainActor [weak view] in
            guard let view, view.window != nil, view.session.keyboard == requested else { return }
            if requested { view.becomeFirstResponder() } else { view.resignFirstResponder() }
        }
    }
    static func dismantleUIView(_ view: TouchSurface, coordinator: ()) { view.cancelTouches() }
}

final class TouchSurface: UIView, UIKeyInput {
    let session: Session
    var pixels = CGSize.zero { didSet { if pixels != oldValue { cancelTouches() } } }
    private var contacts: [UITouch: UInt32] = [:]
    init(_ session: Session) {
        self.session = session
        super.init(frame: .zero)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        layer.addSublayer(session.display)
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        session.display.frame = bounds
        CATransaction.commit()
    }
    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    func insertText(_ text: String) { session.text(text) }
    func deleteBackward() { session.key(67) }
    override var inputAccessoryView: UIView? {
        let bar = UIToolbar()
        bar.items = [.flexibleSpace(), UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.session.keyboard = false
        })]
        bar.sizeToFit()
        return bar
    }
    private var mapping: ScreenGeometry { ScreenGeometry(pixels: pixels, bounds: bounds) }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where mapping.image.contains(touch.location(in: self)) {
            if let slot = (0..<UInt32(10)).first(where: { !contacts.values.contains($0) }) { contacts[touch] = slot }
        }
        report()
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { report() }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { contacts[touch] = nil }
        report()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancelTouches() }
    func cancelTouches() {
        guard !contacts.isEmpty else { return }
        contacts.removeAll()
        report()
    }
    private func report() {
        let pointers = contacts.map { touch, id in
            let point = mapping.convert(touch.location(in: self))
            return TouchPointer(id: id, x: Float(point.x), y: Float(point.y))
        }
        session.input(.touch(TouchEvent(displayID: 0, action: pointers.isEmpty ? .cancel : .move, pointers: pointers.isEmpty ? [TouchPointer(id: 0, x: 0, y: 0)] : pointers)))
    }
}

struct FloatingControls: View {
    let open: () -> Void
    @State private var anchor = UnitPoint(x: 1, y: 0.76)
    @GestureState private var drag = CGSize.zero
    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 66)
            let height = max(1, proxy.size.height - 66)
            Button(action: open) {
                Image(systemName: "ellipsis").font(.title2.bold())
                    .frame(width: 48, height: 48)
                    .foregroundStyle(.white).background(Color.accentColor.gradient, in: Circle())
                    .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
            }
            .accessibilityLabel("Open Avo controls")
            .highPriorityGesture(DragGesture(minimumDistance: 6)
                .updating($drag) { value, shift, _ in shift = value.translation }
                .onEnded { value in
                    anchor = UnitPoint(x: min(1, max(0, anchor.x + value.translation.width / width)),
                                       y: min(1, max(0, anchor.y + value.translation.height / height)))
                })
            .position(x: 33 + min(width, max(0, width * anchor.x + drag.width)),
                      y: 33 + min(height, max(0, height * anchor.y + drag.height)))
        }
    }
}
