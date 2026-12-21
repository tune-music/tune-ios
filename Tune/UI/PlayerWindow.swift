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

/// Общее состояние жестов плеера: один нативный `UIPanGestureRecognizer` в окне
/// обрабатывает и свайп вниз (включая по обложке), и свайп влево/вправо по трекам.
@MainActor
final class PlayerGestureState: ObservableObject {
    var lyricsOpen = false
    let swipe = TrackDrag()
    var onHorizontalDragChanged: ((Bool) -> Void)?
}

/// Контейнер окна плеера. Двигается только вложенный `panelView` в неподвижной
/// системе координат окна с помощью единственного нативного `UIPanGestureRecognizer`.
private final class PlayerContainerViewController: UIViewController, UIGestureRecognizerDelegate {
    let dimmingView = UIView()
    let panelHost: UIHostingController<AnyView>
    let safeInsets: PlayerSafeInsets
    let gestureState: PlayerGestureState

    private enum ActiveAxis { case none, vertical, horizontal }

    private var animator: UIViewPropertyAnimator?
    private var activeAxis: ActiveAxis = .none
    private var dragStartOffset: CGFloat = 0
    private var lastBounds: CGRect = .zero
    private(set) var closing = false
    private let onDismissed: () -> Void

    init(
        rootView: AnyView,
        safeInsets: PlayerSafeInsets,
        gestureState: PlayerGestureState,
        onDismissed: @escaping () -> Void
    ) {
        self.panelHost = UIHostingController(rootView: rootView)
        self.safeInsets = safeInsets
        self.gestureState = gestureState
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
        max(0, panelHost.view.layer.presentation()?.affineTransform().ty ?? panelHost.view.transform.ty)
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
            // Критическое демпфирование (dampingRatio: 1.0): никакого перелёта и обрезки снизу.
            let timing = UISpringTimingParameters(dampingRatio: 1.0, initialVelocity: .zero)
            let anim = UIViewPropertyAnimator(duration: 0.42, timingParameters: timing)
            anim.addAnimations {
                self.panelHost.view.transform = .identity
                self.dimmingView.alpha = 0.48
            }
            anim.addCompletion { _ in
                if !self.closing {
                    self.panelHost.view.layer.cornerRadius = 0
                }
            }
            anim.startAnimation()
            animator = anim
        } else {
            panelHost.view.transform = .identity
            panelHost.view.layer.cornerRadius = 0
            dimmingView.alpha = 0.48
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
        panelHost.view.layer.cornerRadius = 38

        let remaining = max(dismissHeight - startY, 1)
        let anim: UIViewPropertyAnimator
        if velocity > 40 {
            let normVelocity = min(max(velocity / remaining, 0), 3.8)
            let duration = min(max(remaining / max(velocity, 900), 0.24), 0.36)
            let timing = UISpringTimingParameters(dampingRatio: 1.0, initialVelocity: CGVector(dx: 0, dy: normVelocity))
            anim = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        } else {
            // Плавная системная кривая для закрытия по кнопке «вниз».
            anim = UIViewPropertyAnimator(
                duration: 0.38,
                controlPoint1: CGPoint(x: 0.32, y: 0.72),
                controlPoint2: CGPoint(x: 0.0, y: 1.0)
            )
        }
        anim.addAnimations {
            self.panelHost.view.transform = CGAffineTransform(translationX: 0, y: self.dismissHeight)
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
        let translation = pan.translation(in: view)
        let velocity = pan.velocity(in: view)

        switch pan.state {
        case .began:
            if abs(velocity.x) > abs(velocity.y) && !gestureState.lyricsOpen {
                activeAxis = .horizontal
                gestureState.onHorizontalDragChanged?(true)
            } else {
                activeAxis = .vertical
                let shown = currentOffset()
                animator?.stopAnimation(true)
                animator = nil
                panelHost.view.layer.removeAllAnimations()
                dimmingView.layer.removeAllAnimations()
                dragStartOffset = shown
                panelHost.view.layer.cornerRadius = 38
            }
            pan.setTranslation(.zero, in: view)

        case .changed:
            switch activeAxis {
            case .horizontal:
                gestureState.swipe.move(translation.x)
            case .vertical:
                // Строго не ниже 0: нижний край плеера никогда не отрывается от низа экрана.
                let offset = max(0, dragStartOffset + translation.y)
                panelHost.view.transform = CGAffineTransform(translationX: 0, y: offset)
                let dimProgress = 1 - min(max(offset / height, 0), 1)
                dimmingView.alpha = 0.48 * dimProgress
            case .none:
                break
            }

        case .ended, .cancelled:
            let axis = activeAxis
            activeAxis = .none
            switch axis {
            case .horizontal:
                gestureState.onHorizontalDragChanged?(false)
                let far = pan.state == .ended && (abs(translation.x) > 70 || abs(velocity.x) > 550)
                let ahead = translation.x < 0
                gestureState.swipe.release(velocity: velocity.x) {
                    guard far else { return }
                    if ahead { Player.shared.next() } else { Player.shared.previous() }
                }
            case .vertical:
                let offset = currentOffset()
                if pan.state == .ended && (offset > 130 || offset + velocity.y * 0.22 > 340) {
                    dismissPanel(velocity: max(velocity.y, 0))
                    return
                }
                // Критическое демпфирование: плеер возвращается ровно на место без перелёта и обрезки.
                let timing = UISpringTimingParameters(dampingRatio: 1.0, initialVelocity: .zero)
                let anim = UIViewPropertyAnimator(duration: 0.34, timingParameters: timing)
                anim.addAnimations {
                    self.panelHost.view.transform = .identity
                    self.dimmingView.alpha = 0.48
                }
                anim.addCompletion { _ in
                    if !self.closing && self.currentOffset() < 0.5 {
                        self.panelHost.view.layer.cornerRadius = 0
                    }
                }
                anim.startAnimation()
                animator = anim
            case .none:
                break
            }

        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !closing, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let point = pan.location(in: view)
        if isInsideSeekControl(at: point) {
            return false
        }
        let velocity = pan.velocity(in: view)
        let horizontal = abs(velocity.x) > abs(velocity.y)
        if horizontal {
            return !gestureState.lyricsOpen
        }
        // Вертикально разрешаем тянуть вниз откуда угодно (включая обложку),
        // кроме середины прокрученного списка текста песни.
        guard velocity.y > 0 else { return false }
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
        let gestureState = PlayerGestureState()

        let root = AnyView(
            PlayerScreen()
                .environmentObject(Session.shared)
                .environmentObject(Player.shared)
                .environmentObject(Downloads.shared)
                .environmentObject(Router.shared)
                .environmentObject(safeInsets)
                .environmentObject(gestureState)
                .environment(\.closePlayer, { PlayerWindow.shared.hide() })
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .preferredColorScheme(.dark)
                .tint(.white)
                .ignoresSafeArea(.all)
        )

        let container = PlayerContainerViewController(
            rootView: root,
            safeInsets: safeInsets,
            gestureState: gestureState
        ) { [weak self] in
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
