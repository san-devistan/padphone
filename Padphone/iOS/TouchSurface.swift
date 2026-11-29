import PadphoneCore
import SwiftUI
import UIKit

/// A full-screen UIKit view that forwards every touch, several at once, to the model, and reports the screen's size,
/// safe area and orientation. SwiftUI's gestures cannot track independent simultaneous touches reliably.
struct TouchSurface: UIViewRepresentable {
    let model: PadModel

    func makeUIView(context: Context) -> TouchSurfaceView {
        let view = TouchSurfaceView()
        view.model = model
        return view
    }

    func updateUIView(_ view: TouchSurfaceView, context: Context) {
        view.model = model
    }
}

final class TouchSurfaceView: UIView {
    weak var model: PadModel?
    private var ids: [ObjectIdentifier: Int] = [:]
    private var nextID = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(self, selector: #selector(orientationChanged), name: UIDevice.orientationDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        reportScreen()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        reportScreen()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reportScreen()
    }

    /// A half turn between the two landscapes keeps the size: only the orientation tells, once the scene has turned
    /// (during the rotation's animation, so it is read again after it).
    @objc private func orientationChanged() {
        DispatchQueue.main.async { self.reportScreen() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.reportScreen() }
    }

    private func reportScreen() {
        guard let scene = window?.windowScene else { return }
        let insets = safeAreaInsets
        let orientation: PhoneMotion.Orientation = scene.effectiveGeometry.interfaceOrientation == .landscapeLeft ? .landscapeLeft : .landscapeRight
        model?.screenChanged(size: [bounds.width, bounds.height],
                             insets: .init(top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right),
                             orientation: orientation)
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let began = touches.map { touch in
            let id = nextID
            nextID += 1
            ids[ObjectIdentifier(touch)] = id
            return (id: id, point: point(touch))
        }
        model?.touchesBegan(began, time: touches.first?.timestamp ?? 0)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let moved = touches.compactMap { touch in ids[ObjectIdentifier(touch)].map { (id: $0, point: point(touch)) } }
        model?.touchesMoved(moved)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        end(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        end(touches)
    }

    private func end(_ touches: Set<UITouch>) {
        let ended = touches.compactMap { ids.removeValue(forKey: ObjectIdentifier($0)) }
        model?.touchesEnded(ended, time: touches.first?.timestamp ?? 0)
    }

    private func point(_ touch: UITouch) -> SIMD2<Double> {
        let p = touch.location(in: self)
        return [p.x, p.y]
    }
}
