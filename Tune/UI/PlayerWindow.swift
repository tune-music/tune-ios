import SwiftUI
import UIKit

/// Зафиксированные отступы безопасной области для плеера: обновляются только от
/// неподвижного контейнера окна, поэтому при свайпе вниз обложка, текст и верхние
/// кнопки не прыгают и не сдвигаются.
@MainActor
final class PlayerSafeInsets: ObservableObject {
    @Published var top: CGFloat = 0
    @Published var bottom: CGFloat = 0

    func update(from insets: UIEdgeInsets) {
        if abs(top - insets.top) > 0.5 { top = insets.top }
        if abs(bottom - insets.bottom) > 0.5 { bottom = insets.bottom }
    }
}

/// Контейнер окна плеера. Двигается только вложенный `panelView` в неподвижной
/// системе координат окна с помощью нативного `UIPanGestureRecognizer` — это даёт
/// плавность 120 Гц без пересчёта SwiftUI-вёрстки на каждом кадре.
private final class PlayerContainerViewController: UIViewController, UIGestureRecognizerDelegate {
    let dimmingView = UIView()
    let panelHost: UIHostingController<AnyView>
    let safeInsets: PlayerSafeInsets

    private var animator: UIViewPropertyAnimator?
    private var dragStartOffset: CGFloat = 0
    private var lastBounds: CGRect = .zero
    private(set) var closing = false
    private let onDismissed: () -> Void

    init(rootView: AnyView, safeInsets: PlayerSafeInsets, onDismissed: @escaping () -> Void) {
        self.panelHost = UIHostingController(rootView: rootView)
        self.safeInsets = safeInsets
        self.onDismissed = onDismissed
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimmingView.backgroundColor = .black
        dimmingView.alpha = 0
        dimmingView.isUserInteractionEnabled = false
        view.addSubview(dimmingView)

        panelHost.view.backgroundColor = .clear
        panelHost.view.insetsLayoutMarginsFromSafeArea = false
        panelHost.overrideUserInterfaceStyle = .dark
        if #available(iOS 16.4, *) {
            panelHost.safeAreaRegions = []
        }
        panelHost.view.layer.cornerCurve = .continuous
        panelHost.view.layer.masksToBounds = true

        addChild(panelHost)
        view.addSubview(panelHost.view)
        panelHost.didMove(toParent: self)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds != lastBounds {
            lastBounds = view.bounds
            dimmingView.frame = view.bounds
            // Выставляем bounds и center, не сбрасывая текущий transform при анимации.
            panelHost.view.bounds = CGRect(origin: .zero, size: view.bounds.size)
            panelHost.view.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        }
        safeInsets.update(from: view.safeAreaInsets)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        safeInsets.update(from: view.safeAreaInsets)
    }

    private var dismissHeight: CGFloat {
        view.bounds.height + 44
    }

    private func currentOffset() -> CGFloat {
        panelHost.view.layer.presentation()?.affineTransform().ty ?? panelHost.view.transform.ty
    }

    func presentPanel(animated: Bool) {
        closing = false
        view.layoutIfNeeded()
        animator?.stopAnimation(true)
        animator = nil
        panelHost.view.layer.removeAllAnimations()
        dimmingView.layer.removeAllAnimations()

        if animated {
            panelHost.view.transform = CGAffineTransform(translationX: 0, y: dismissHeight)
            panelHost.view.layer.cornerRadius = 38
            dimmingView.alpha = 0
            let timing = UISpringTimingParameters(dampingRatio: 0.94, initialVelocity: CGVector(dx: 0, dy: 0))
            let anim = UIViewPropertyAnimator(duration: 0.42, timingParameters: timing)
            anim.addAnimations {
                self.panelHost.view.transform = .identity
                self.panelHost.view.layer.cornerRadius = 0
                self.dimmingView.alpha = 0.45
            }
            anim.startAnimation()
            animator = anim
        } else {
            panelHost.view.transform = .identity
            panelHost.view.layer.cornerRadius = 0
            dimmingView.alpha = 0.45
        }
    }

    func dismissPanel(velocity: CGFloat = 0) {
        guard !closing else { return }
        closing = true
        animator?.stopAnimation(true)
        animator = nil

        let startY = currentOffset()
        panelHost.view.layer.removeAllAnimations()
        dimmingView.layer.removeAllAnimations()
        panelHost.view.transform = CGAffineTransform(translationX: 0, y: startY)

        let remaining = max(dismissHeight - startY, 1)
        let normVelocity = min(max(velocity / remaining, 0), 4.5)
        let timing = UISpringTimingParameters(dampingRatio: 0.96, initialVelocity: CGVector(dx: 0, dy: normVelocity))
        let anim = UIViewPropertyAnimator(duration: 0.30, timingParameters: timing)
        anim.addAnimations {
            self.panelHost.view.transform = CGAffineTransform(translationX: 0, y: self.dismissHeight)
            self.panelHost.view.layer.cornerRadius = 38
            self.dimmingView.alpha = 0
        }
        anim.addCompletion { _ in
            self.onDismissed()
        }
        anim.startAnimation()
        animator = anim
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard !closing else { return }
        let height = max(view.bounds.height, 1)
        switch pan.state {
        case .began:
            let shown = currentOffset()
            animator?.stopAnimation(true)
            animator = nil
            panelHost.view.layer.removeAllAnimations()
            dimmingView.layer.removeAllAnimations()
            dragStartOffset = shown
            pan.setTranslation(.zero, in: view)
        case .changed:
            let raw = dragStartOffset + pan.translation(in: view).y
            let offset = raw < 0 ? raw * 0.12 : raw
            panelHost.view.transform = CGAffineTransform(translationX: 0, y: offset)
            let cornerProgress = min(max(offset / 28, 0), 1)
            panelHost.view.layer.cornerRadius = cornerProgress * 38
            let dimProgress = 1 - min(max(offset / height, 0), 1)
            dimmingView.alpha = 0.45 * dimProgress
        case .ended, .cancelled:
            let offset = max(0, currentOffset())
            let velocityY = pan.velocity(in: view).y
            if pan.state == .ended && (offset > 130 || offset + velocityY * 0.22 > 340) {
                dismissPanel(velocity: max(velocityY, 0))
                return
            }
            let normVelocity = min(max(-velocityY / max(offset, 1), -3.0), 3.0)
            let timing = UISpringTimingParameters(dampingRatio: 0.88, initialVelocity: CGVector(dx: 0, dy: normVelocity))
            let anim = UIViewPropertyAnimator(duration: 0.34, timingParameters: timing)
            anim.addAnimations {
                self.panelHost.view.transform = .identity
                self.panelHost.view.layer.cornerRadius = 0
                self.dimmingView.alpha = 0.45
            }
            anim.startAnimation()
            animator = anim
        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !closing, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: view)
        guard velocity.y > 0, abs(velocity.y) > abs(velocity.x) * 1.1 else { return false }

        let point = pan.location(in: view)
        if isInsideSeekControl(at: point) {
            return false
        }
        if let scrollView = findScrollView(at: point) {
            let topOffset = -scrollView.adjustedContentInset.top
            if scrollView.contentOffset.y > topOffset + 2 {
                return false
            }
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    private func isInsideSeekControl(at point: CGPoint) -> Bool {
        guard let hit = panelHost.view.hitTest(view.convert(point, to: panelHost.view), with: nil) else {
            return false
        }
        var current: UIView? = hit
        while let node = current {
            if node is UISlider || node.accessibilityIdentifier == "PlayerSeekBar" || node is PlayerSeekTouchMarker {
                return true
            }
            current = node.superview
        }
        return false
    }

    private func findScrollView(at point: CGPoint) -> UIScrollView? {
        guard let hit = panelHost.view.hitTest(view.convert(point, to: panelHost.view), with: nil) else {
            return nil
        }
        var current: UIView? = hit
        while let node = current {
            if let scroll = node as? UIScrollView, scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height + 2 {
                return scroll
            }
            current = node.superview
        }
        return nil
    }
}

/// Маркер зоны перемотки, чтобы жест сворачивания плеера не перехватывал ползунок.
final class PlayerSeekTouchMarker: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityIdentifier = "PlayerSeekBar"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Полноэкранный плеер живёт в собственном окне поверх приложения.
@MainActor
final class PlayerWindow: ObservableObject {
    static let shared = PlayerWindow()

    @Published private(set) var visible = false
    private var window: UIWindow?
    private var container: PlayerContainerViewController?

    private init() {}

    func show(animated: Bool = true) {
        guard window == nil, Player.shared.current != nil else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            Log.shared.add("плеер: нет сцены для окна")
            return
        }

        let safeInsets = PlayerSafeInsets()
        if let firstWindow = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
            safeInsets.update(from: firstWindow.safeAreaInsets)
        }

        let root = AnyView(
            PlayerScreen()
                .environmentObject(Session.shared)
                .environmentObject(Player.shared)
                .environmentObject(Downloads.shared)
                .environmentObject(Router.shared)
                .environmentObject(safeInsets)
                .environment(\.closePlayer, { PlayerWindow.shared.hide() })
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .preferredColorScheme(.dark)
                .tint(.white)
                .ignoresSafeArea(.all)
        )

        let container = PlayerContainerViewController(rootView: root, safeInsets: safeInsets) { [weak self] in
            self?.finishHide()
        }

        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.rootViewController = container
        self.window = window
        self.container = container
        visible = true

        window.isHidden = false
        container.presentPanel(animated: animated)
    }

    func hide() {
        guard let container else { return }
        container.dismissPanel()
    }

    private func finishHide() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        container = nil
        visible = false
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
