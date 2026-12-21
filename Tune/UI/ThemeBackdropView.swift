import AVFoundation
import CoreImage
import CoreMotion
import SwiftUI
import UIKit

@MainActor
final class ThemeParallaxMotion {
    static let shared = ThemeParallaxMotion()

    private let manager = CMMotionManager()
    private var observers: [UUID: (CGFloat, CGFloat) -> Void] = [:]
    private var hasBaseline = false
    private var basePitch: Double = 0
    private var baseRoll: Double = 0
    private var smoothX: CGFloat = 0
    private var smoothY: CGFloat = 0

    private init() {}

    func subscribe(_ callback: @escaping (CGFloat, CGFloat) -> Void) -> UUID {
        let token = UUID()
        observers[token] = callback
        callback(smoothX, smoothY)
        startIfNeeded()
        return token
    }

    func unsubscribe(_ token: UUID) {
        observers.removeValue(forKey: token)
        if observers.isEmpty {
            stop()
        }
    }

    private func startIfNeeded() {
        guard !observers.isEmpty,
              !manager.isDeviceMotionActive,
              manager.isDeviceMotionAvailable,
              !UIAccessibility.isReduceMotionEnabled,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        hasBaseline = false
        manager.deviceMotionUpdateInterval = 1.0 / 60.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let attitude = motion?.attitude else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.hasBaseline {
                    self.basePitch = attitude.pitch
                    self.baseRoll = attitude.roll
                    self.hasBaseline = true
                } else {
                    self.basePitch += (attitude.pitch - self.basePitch) * 0.015
                    self.baseRoll += (attitude.roll - self.baseRoll) * 0.015
                }
                let targetX = CGFloat(min(max((attitude.roll - self.baseRoll) * 2.4, -1), 1))
                let targetY = CGFloat(min(max((attitude.pitch - self.basePitch) * 2.4, -1), 1))
                self.smoothX += (targetX - self.smoothX) * 0.14
                self.smoothY += (targetY - self.smoothY) * 0.14
                for observer in self.observers.values {
                    observer(self.smoothX, self.smoothY)
                }
            }
        }
    }

    private func stop() {
        if manager.isDeviceMotionActive {
            manager.stopDeviceMotionUpdates()
        }
    }
}

private final class ThemeImageCache {
    static let shared = ThemeImageCache()
    private let cache = NSCache<NSString, UIImage>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private init() {
        cache.countLimit = 24
    }

    func image(named name: String, blurBucket: Int, saturation: CGFloat, contrast: CGFloat) -> UIImage? {
        let key = "\(name)|\(blurBucket)|\(Int(saturation * 100))|\(Int(contrast * 100))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let source = UIImage(named: name) else { return nil }
        guard blurBucket > 0 || abs(saturation - 1) > 0.01 || abs(contrast - 1) > 0.01,
              let ciInput = CIImage(image: source) else {
            cache.setObject(source, forKey: key)
            return source
        }
        var current = ciInput
        if let colorControls = CIFilter(name: "CIColorControls") {
            colorControls.setValue(current, forKey: kCIInputImageKey)
            colorControls.setValue(saturation, forKey: kCIInputSaturationKey)
            colorControls.setValue(contrast, forKey: kCIInputContrastKey)
            if let out = colorControls.outputImage { current = out }
        }
        if blurBucket > 0, let blur = CIFilter(name: "CIGaussianBlur") {
            let clamped = current.clampedToExtent()
            blur.setValue(clamped, forKey: kCIInputImageKey)
            blur.setValue(Double(blurBucket) * 4.5, forKey: kCIInputRadiusKey)
            if let out = blur.outputImage?.cropped(to: ciInput.extent) { current = out }
        }
        guard let cgImage = ciContext.createCGImage(current, from: ciInput.extent) else {
            return source
        }
        let result = UIImage(cgImage: cgImage, scale: source.scale, orientation: source.imageOrientation)
        cache.setObject(result, forKey: key)
        return result
    }
}

struct ThemeBackdropView: View {
    let page: ThemePage
    var extraDim: Double = 0
    var isPlaying: Bool = false

    @ObservedObject private var manager = ThemeManager.shared
    @ObservedObject private var activity = AppActivity.shared

    var body: some View {
        let resolved = manager.resolve(page)
        ZStack {
            Color(resolved.active ? resolved.spec.dimColor : UIColor(Theme.background))
            if resolved.active {
                ParallaxThemeRepresentable(
                    resolved: resolved,
                    extraDim: extraDim,
                    isPlaying: isPlaying,
                    active: activity.active,
                    aquariumVideoReady: manager.aquariumVideoState == .ready,
                    aquariumVideoURL: manager.aquariumVideoFile
                )
                .opacity(resolved.config.intensity)
            }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}

private struct ParallaxThemeRepresentable: UIViewRepresentable {
    let resolved: ResolvedPageTheme
    let extraDim: Double
    let isPlaying: Bool
    let active: Bool
    let aquariumVideoReady: Bool
    let aquariumVideoURL: URL

    func makeUIView(context: Context) -> ParallaxThemeHostView {
        let view = ParallaxThemeHostView()
        view.update(
            resolved: resolved,
            extraDim: extraDim,
            isPlaying: isPlaying,
            active: active,
            aquariumVideoReady: aquariumVideoReady,
            aquariumVideoURL: aquariumVideoURL
        )
        return view
    }

    func updateUIView(_ uiView: ParallaxThemeHostView, context: Context) {
        uiView.update(
            resolved: resolved,
            extraDim: extraDim,
            isPlaying: isPlaying,
            active: active,
            aquariumVideoReady: aquariumVideoReady,
            aquariumVideoURL: aquariumVideoURL
        )
    }

    static func dismantleUIView(_ uiView: ParallaxThemeHostView, coordinator: ()) {
        uiView.teardown()
    }
}

private final class ParallaxThemeHostView: UIView {
    private var resolved: ResolvedPageTheme?
    private var extraDim: Double = 0
    private var isPlaying = false
    private var appActive = true
    private var aquariumReady = false
    private var aquariumURL: URL?

    private var tiltX: CGFloat = 0
    private var tiltY: CGFloat = 0
    private var motionToken: UUID?
    private var displayLink: CADisplayLink?
    private var loadedAssetKey = ""

    private let mediaContainer = UIView()
    private let posterImageView = UIImageView()
    private let eyesImageView = UIImageView()
    private let eyeGlowView = ThemeEyeGlowView()
    private let videoLayer = AVPlayerLayer()
    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var currentVideoPath: String?

    private let atmosphereView = ThemeAtmosphereView()
    private let vignetteLayer = CAGradientLayer()
    private let dimView = UIView()
    private let particleView = ThemeParticleView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true

        posterImageView.contentMode = .scaleAspectFill
        posterImageView.clipsToBounds = true

        eyesImageView.contentMode = .scaleAspectFill
        eyesImageView.clipsToBounds = true
        eyesImageView.layer.compositingFilter = "screenBlendMode"

        videoLayer.videoGravity = .resizeAspectFill
        videoLayer.isHidden = true

        mediaContainer.addSubview(posterImageView)
        mediaContainer.layer.addSublayer(videoLayer)
        mediaContainer.addSubview(eyesImageView)
        mediaContainer.addSubview(eyeGlowView)
        addSubview(mediaContainer)

        addSubview(atmosphereView)

        vignetteLayer.type = .radial
        layer.addSublayer(vignetteLayer)

        addSubview(dimView)
        addSubview(particleView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopEffects()
        } else {
            syncEffects()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        mediaContainer.frame = bounds
        posterImageView.frame = bounds
        videoLayer.frame = bounds
        eyesImageView.frame = bounds
        eyeGlowView.frame = bounds
        atmosphereView.frame = bounds
        vignetteLayer.frame = bounds
        dimView.frame = bounds
        particleView.frame = bounds
        applyParallaxTransforms()
    }

    func update(
        resolved: ResolvedPageTheme,
        extraDim: Double,
        isPlaying: Bool,
        active: Bool,
        aquariumVideoReady: Bool,
        aquariumVideoURL: URL
    ) {
        let dimChanged = abs(self.extraDim - extraDim) > 0.002 || self.resolved?.config.dim != resolved.config.dim || self.resolved?.skin != resolved.skin
        self.resolved = resolved
        self.extraDim = extraDim
        self.isPlaying = isPlaying
        self.appActive = active
        self.aquariumReady = aquariumVideoReady
        self.aquariumURL = aquariumVideoURL

        let spec = resolved.spec
        let blurBucket = min(max(Int((resolved.config.blur * 8).rounded()), 0), 8)
        let assetKey = "\(resolved.skin.rawValue)|\(blurBucket)"
        if loadedAssetKey != assetKey {
            loadedAssetKey = assetKey
            if let name = spec.posterAsset {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let img = ThemeImageCache.shared.image(
                        named: name,
                        blurBucket: blurBucket,
                        saturation: spec.saturation,
                        contrast: spec.contrast
                    )
                    let eyes = spec.eyesMaskAsset.flatMap { UIImage(named: $0) }
                    Task { @MainActor [weak self] in
                        guard let self, self.loadedAssetKey == assetKey else { return }
                        self.posterImageView.image = img
                        self.eyesImageView.image = eyes
                        self.eyesImageView.isHidden = !spec.eyesReactive
                        self.eyeGlowView.isHidden = !spec.eyesReactive
                    }
                }
            } else {
                posterImageView.image = nil
                eyesImageView.image = nil
                eyesImageView.isHidden = true
                eyeGlowView.isHidden = true
            }
        }

        eyesImageView.isHidden = !(spec.eyesReactive && resolved.config.reactive)
        eyeGlowView.isHidden = !(spec.eyesReactive && resolved.config.reactive)
        eyeGlowView.playing = isPlaying
        atmosphereView.skin = resolved.skin
        particleView.spec = spec
        particleView.enabled = resolved.config.particles
        particleView.parallax = CGFloat(resolved.config.parallax)

        vignetteLayer.startPoint = CGPoint(x: spec.vignetteCenterX, y: spec.vignetteCenterY)
        vignetteLayer.endPoint = CGPoint(x: min(spec.vignetteCenterX + 0.65, 1), y: min(spec.vignetteCenterY + 0.65, 1))
        vignetteLayer.colors = [
            UIColor.clear.cgColor,
            spec.dimColor.withAlphaComponent(spec.vignetteEdge * 0.9).cgColor,
        ]
        vignetteLayer.isHidden = spec.vignetteEdge <= 0.01

        let targetDimAlpha = min(max(resolved.config.dim + extraDim, 0), 0.94)
        if dimChanged {
            UIView.animate(withDuration: 0.28, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.dimView.backgroundColor = spec.dimColor.withAlphaComponent(targetDimAlpha)
            }
        } else {
            dimView.backgroundColor = spec.dimColor.withAlphaComponent(targetDimAlpha)
        }

        applyParallaxTransforms()
        syncVideo()
        syncEffects()
    }

    private func applyParallaxTransforms() {
        guard let resolved else { return }
        let strength = CGFloat(resolved.config.parallax)
        let side = min(bounds.width, bounds.height)
        let overscan = 1 + 0.14 * strength
        let baseShift = side * 0.042 * strength
        let dx = tiltX * baseShift * 0.55
        let dy = tiltY * baseShift * 0.55
        mediaContainer.transform = CGAffineTransform(translationX: dx, y: dy).scaledBy(x: overscan, y: overscan)

        let midShift = side * 0.068 * strength
        atmosphereView.transform = CGAffineTransform(translationX: tiltX * midShift * 0.85, y: tiltY * midShift * 0.85)
            .scaledBy(x: 1 + 0.08 * strength, y: 1 + 0.08 * strength)

        particleView.tiltX = tiltX
        particleView.tiltY = tiltY
    }

    private func syncEffects() {
        guard let resolved, resolved.active, appActive, window != nil else {
            stopEffects()
            return
        }
        if resolved.config.parallax > 0.01 && motionToken == nil {
            motionToken = ThemeParallaxMotion.shared.subscribe { [weak self] x, y in
                guard let self else { return }
                self.tiltX = x
                self.tiltY = y
                self.applyParallaxTransforms()
            }
        } else if resolved.config.parallax <= 0.01, let token = motionToken {
            ThemeParallaxMotion.shared.unsubscribe(token)
            motionToken = nil
            tiltX = 0
            tiltY = 0
            applyParallaxTransforms()
        }

        let needsLoop = !UIAccessibility.isReduceMotionEnabled &&
            (resolved.config.particles || resolved.spec.eyesReactive || resolved.skin == .aquarium)
        if needsLoop && displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFramesPerSecond = 30
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else if !needsLoop {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    @objc private func tick() {
        guard let resolved, resolved.active else { return }
        if resolved.config.particles {
            particleView.setNeedsDisplay()
        }
        if resolved.spec.eyesReactive && resolved.config.reactive {
            let t = CACurrentMediaTime()
            let pulse: CGFloat = isPlaying ? CGFloat(0.55 + 0.45 * sin(t * 6.2) * sin(t * 2.1)) : CGFloat(0.26 + 0.10 * sin(t * 1.15))
            eyesImageView.alpha = min(max(pulse, 0.2), 1.0)
            eyeGlowView.pulse = pulse
            eyeGlowView.setNeedsDisplay()
        }
        if resolved.skin == .aquarium {
            atmosphereView.setNeedsDisplay()
        }
    }

    private func syncVideo() {
        guard let resolved,
              resolved.active,
              resolved.spec.hasLiveVideo,
              resolved.config.liveVideo,
              appActive,
              window != nil,
              aquariumReady,
              let url = aquariumURL else {
            queuePlayer?.pause()
            videoLayer.isHidden = true
            return
        }
        if currentVideoPath != url.path || queuePlayer == nil {
            releaseVideo()
            currentVideoPath = url.path
            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.isMuted = true
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            let loop = AVPlayerLooper(player: player, templateItem: item)
            queuePlayer = player
            looper = loop
            videoLayer.player = player
        }
        videoLayer.isHidden = false
        queuePlayer?.play()
    }

    private func stopEffects() {
        if let token = motionToken {
            ThemeParallaxMotion.shared.unsubscribe(token)
            motionToken = nil
        }
        displayLink?.invalidate()
        displayLink = nil
        queuePlayer?.pause()
    }

    private func releaseVideo() {
        queuePlayer?.pause()
        looper?.disableLooping()
        looper = nil
        queuePlayer = nil
        videoLayer.player = nil
        currentVideoPath = nil
        videoLayer.isHidden = true
    }

    func teardown() {
        stopEffects()
        releaseVideo()
    }
}

private final class ThemeEyeGlowView: UIView {
    var playing = false
    var pulse: CGFloat = 0.3

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setBlendMode(.screen)
        let w = rect.width
        let h = rect.height
        let side = min(w, h)
        let moon = CGPoint(x: w * 0.82, y: h * 0.17)
        drawGlow(ctx: ctx, center: moon, radius: side * 0.25, inner: UIColor(red: 0.85, green: 0.92, blue: 1, alpha: 0.22 * pulse))
        let er = side * (0.045 + pulse * 0.025)
        drawGlow(ctx: ctx, center: CGPoint(x: w * 0.7197, y: h * 0.2437), radius: er, inner: UIColor(red: 1, green: 0.22, blue: 0.38, alpha: 0.65 * pulse))
        drawGlow(ctx: ctx, center: CGPoint(x: w * 0.7783, y: h * 0.3162), radius: er * 0.82, inner: UIColor(red: 1, green: 0.22, blue: 0.38, alpha: 0.55 * pulse))
    }

    private func drawGlow(ctx: CGContext, center: CGPoint, radius: CGFloat, inner: UIColor) {
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [inner.cgColor, UIColor.clear.cgColor] as CFArray,
            locations: [0, 1]
        ) else { return }
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
}

private final class ThemeAtmosphereView: UIView {
    var skin: TuneSkin = .classic {
        didSet { if oldValue != skin { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let w = rect.width
        let h = rect.height
        guard w > 0, h > 0 else { return }
        let t = CACurrentMediaTime()

        switch skin {
        case .aquarium:
            for i in 0..<3 {
                let sway = CGFloat(sin(t * (0.26 + Double(i) * 0.06) + Double(i) * 1.9)) * w * 0.05
                let bx = w * (0.18 + CGFloat(i) * 0.31) + sway
                let bw = w * (0.14 + CGFloat(i % 2) * 0.06)
                let path = UIBezierPath()
                path.move(to: CGPoint(x: bx - bw * 0.4, y: -h * 0.06))
                path.addLine(to: CGPoint(x: bx + bw * 0.4, y: -h * 0.06))
                path.addLine(to: CGPoint(x: bx + bw * 1.1, y: h * 0.88))
                path.addLine(to: CGPoint(x: bx - bw * 0.1, y: h * 0.88))
                path.close()
                ctx.saveGState()
                path.addClip()
                if let grad = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [
                        UIColor(red: 0.5, green: 1, blue: 0.94, alpha: 0.14).cgColor,
                        UIColor.clear.cgColor,
                    ] as CFArray,
                    locations: [0, 1]
                ) {
                    ctx.drawLinearGradient(grad, start: CGPoint(x: bx, y: 0), end: CGPoint(x: bx, y: h * 0.85), options: [])
                }
                ctx.restoreGState()
            }
        case .frutigerAero:
            if let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    UIColor(red: 0.82, green: 0.96, blue: 1, alpha: 0.28).cgColor,
                    UIColor(red: 0.24, green: 0.68, blue: 1, alpha: 0.10).cgColor,
                    UIColor.clear.cgColor,
                ] as CFArray,
                locations: [0, 0.45, 1]
            ) {
                let c = CGPoint(x: w * 0.72, y: h * 0.16)
                ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: max(w, h) * 0.58, options: [])
            }
        case .kokouNoSousei:
            if let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    UIColor(red: 0.78, green: 0.86, blue: 0.94, alpha: 0.16).cgColor,
                    UIColor.clear.cgColor,
                ] as CFArray,
                locations: [0, 1]
            ) {
                let c = CGPoint(x: w * 0.48, y: h * 0.34)
                ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: max(w, h) * 0.62, options: [])
            }
        case .everythingWillFreeze:
            if let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    UIColor(white: 1, alpha: 0.10).cgColor,
                    UIColor.clear.cgColor,
                ] as CFArray,
                locations: [0, 1]
            ) {
                let c = CGPoint(x: w * 0.5, y: h * 0.38)
                ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: max(w, h) * 0.55, options: [])
            }
        case .nightOfKnights:
            if let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    UIColor(red: 1, green: 0.19, blue: 0.34, alpha: 0.19).cgColor,
                    UIColor(red: 0.47, green: 0.57, blue: 1, alpha: 0.08).cgColor,
                    UIColor.clear.cgColor,
                ] as CFArray,
                locations: [0, 0.45, 1]
            ) {
                let c = CGPoint(x: w * 0.78, y: h * 0.22)
                ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: max(w, h) * 0.58, options: [])
            }
        case .classic:
            break
        }
    }
}

private final class ThemeParticleView: UIView {
    var spec: SkinSpec = SkinSpec.forSkin(.classic)
    var enabled = false
    var parallax: CGFloat = 0.8
    var tiltX: CGFloat = 0
    var tiltY: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard enabled, spec.particleKind != .none, let ctx = UIGraphicsGetCurrentContext() else { return }
        let w = rect.width
        let h = rect.height
        let side = min(w, h)
        guard side > 0 else { return }
        let sec = CACurrentMediaTime().truncatingRemainder(dividingBy: 600)
        let shiftBase = side * 0.095 * parallax

        for i in 0..<spec.particleCount {
            let n = Double(i)
            let farPlane = i % 2 == 0
            let depth: CGFloat = farPlane ? (0.78 + CGFloat(hash(n + 19)) * 0.30) : (1.28 + CGFloat(hash(n + 23)) * 0.50)
            let depthAlpha: CGFloat = farPlane ? 0.55 : 0.92
            let px = tiltX * shiftBase * depth
            let py = tiltY * shiftBase * depth

            switch spec.particleKind {
            case .bubbles:
                let period = 14 + hash(n) * 14
                let phase = frac(sec / period + hash(n + 7))
                let sway = (hash(n + 3) * 2 - 1) * 0.09 * Double(w)
                let cx = CGFloat(hash(n + 5)) * w + CGFloat(sway * sin(phase * .pi)) + px
                let cy = h * 1.08 - CGFloat(phase * 1.18) * h + py
                let r = side * 0.012 * CGFloat(0.55 + hash(n + 11) * 1.1) * (0.75 + depth * 0.35)
                let ellipse = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                ctx.setFillColor(spec.particleColor.withAlphaComponent(0.14 * depthAlpha).cgColor)
                ctx.fillEllipse(in: ellipse)
                ctx.setStrokeColor(spec.particleColor.withAlphaComponent(0.48 * depthAlpha).cgColor)
                ctx.setLineWidth(max(1, r * 0.16))
                ctx.strokeEllipse(in: ellipse)
                let glintR = max(1, r * 0.23)
                ctx.setFillColor(UIColor.white.withAlphaComponent(0.68 * depthAlpha).cgColor)
                ctx.fillEllipse(in: CGRect(x: cx - r * 0.34 - glintR, y: cy - r * 0.38 - glintR, width: glintR * 2, height: glintR * 2))

            case .petals:
                let period = 10 + hash(n) * 11
                let phase = frac(sec / period + hash(n + 7))
                let sway = (hash(n + 3) * 2 - 1) * 0.10 * Double(w)
                let cx = CGFloat(hash(n + 5)) * w + CGFloat(sway * sin(phase * .pi)) + px
                let cy = CGFloat(phase * 1.20) * h - 0.08 * h + py
                let r = side * 0.0095 * CGFloat(0.6 + hash(n + 11) * 1.15) * (0.75 + depth * 0.35)
                let rot = CGFloat(phase * 9.77 + hash(n + 9) * 6.283)
                ctx.saveGState()
                ctx.translateBy(x: cx, y: cy)
                ctx.rotate(by: rot)
                let petal = CGRect(x: -r, y: -r * 0.54, width: r * 2, height: r * 1.08)
                ctx.setFillColor(UIColor(red: 1, green: 0.29, blue: 0.42, alpha: 0.80 * depthAlpha).cgColor)
                ctx.fillEllipse(in: petal)
                ctx.restoreGState()

            case .mist:
                let period = 18 + hash(n) * 16
                let phase = frac(sec / period + hash(n + 7))
                let cx = CGFloat(frac(hash(n + 5) + phase * 0.25)) * w + px
                let cy = CGFloat(hash(n + 13)) * h + CGFloat(sin(phase * 6.283)) * h * 0.04 + py
                let r = side * 0.012 * CGFloat(0.6 + hash(n + 11) * 1.4) * (0.8 + depth * 0.3)
                if let grad = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [
                        spec.particleColor.withAlphaComponent(0.36 * depthAlpha).cgColor,
                        UIColor.clear.cgColor,
                    ] as CFArray,
                    locations: [0, 1]
                ) {
                    let center = CGPoint(x: cx, y: cy)
                    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: r, options: [])
                }

            case .none:
                break
            }
        }
    }

    private func hash(_ n: Double) -> Double {
        frac(sin(n * 127.1 + 311.7) * 43758.5453)
    }

    private func frac(_ x: Double) -> Double {
        x - floor(x)
    }
}

private struct ThemedScreenBackgroundModifier: ViewModifier {
    let page: ThemePage
    let extraDim: Double
    @ObservedObject private var themes = ThemeManager.shared
    @EnvironmentObject private var player: Player

    func body(content: Content) -> some View {
        let resolved = themes.resolve(page)
        content
            .background {
                ThemeBackdropView(
                    page: page,
                    extraDim: extraDim,
                    isPlaying: player.isPlaying || player.isBuffering
                )
            }
            .environment(\.colorScheme, resolved.active ? .dark : (Appearance.style == .light ? .light : .dark))
    }
}

extension View {
    func themedScreenBackground(_ page: ThemePage, extraDim: Double = 0) -> some View {
        modifier(ThemedScreenBackgroundModifier(page: page, extraDim: extraDim))
    }
}
