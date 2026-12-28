import AVFoundation
import CoreImage
import CoreMotion
import SwiftUI
import UIKit

@MainActor
final class ThemeParallaxMotion {
    static let shared = ThemeParallaxMotion()

    private let manager = CMMotionManager()
    private var retainCount = 0
    private var wakeHandlers: [UUID: () -> Void] = [:]
    private var hasBaseline = false
    private var basePitch: Double = 0
    private var baseRoll: Double = 0
    private var lastWokeX: CGFloat = 0
    private var lastWokeY: CGFloat = 0

    private(set) var targetX: CGFloat = 0
    private(set) var targetY: CGFloat = 0

    private init() {
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if ProcessInfo.processInfo.isLowPowerModeEnabled {
                    self.stop()
                } else {
                    self.startIfNeeded()
                }
            }
        }
    }

    func retain(id: UUID, onWake: @escaping () -> Void) {
        wakeHandlers[id] = onWake
        retainCount += 1
        startIfNeeded()
    }

    func release(id: UUID) {
        wakeHandlers.removeValue(forKey: id)
        retainCount = max(0, retainCount - 1)
        if retainCount == 0 {
            stop()
        }
    }

    private func startIfNeeded() {
        guard retainCount > 0,
              !manager.isDeviceMotionActive,
              manager.isDeviceMotionAvailable,
              !UIAccessibility.isReduceMotionEnabled,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        hasBaseline = false
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let attitude = motion?.attitude else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.hasBaseline {
                    self.basePitch = attitude.pitch
                    self.baseRoll = attitude.roll
                    self.hasBaseline = true
                } else {
                    self.basePitch += (attitude.pitch - self.basePitch) * 0.004
                    self.baseRoll += (attitude.roll - self.baseRoll) * 0.004
                }
                let nextX = CGFloat(min(max((attitude.roll - self.baseRoll) * 2.8, -1), 1))
                let nextY = CGFloat(min(max((attitude.pitch - self.basePitch) * 2.8, -1), 1))
                self.targetX = nextX
                self.targetY = nextY
                if abs(nextX - self.lastWokeX) + abs(nextY - self.lastWokeY) > 0.012 {
                    self.lastWokeX = nextX
                    self.lastWokeY = nextY
                    for handler in self.wakeHandlers.values {
                        handler()
                    }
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
    private var sprites: [String: CGImage] = [:]
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private init() {
        cache.countLimit = 36
    }

    func cachedImage(named name: String, blurBucket: Int, saturation: CGFloat, contrast: CGFloat) -> UIImage? {
        let key = "\(name)|\(blurBucket)|\(Int(saturation * 100))|\(Int(contrast * 100))" as NSString
        return cache.object(forKey: key)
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
        var targetExtent = ciInput.extent
        if blurBucket > 0 {
            let maxSide = max(ciInput.extent.width, ciInput.extent.height)
            if maxSide > 520 {
                let scale = 520.0 / maxSide
                current = current.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                targetExtent = current.extent
            }
        }
        if let colorControls = CIFilter(name: "CIColorControls") {
            colorControls.setValue(current, forKey: kCIInputImageKey)
            colorControls.setValue(saturation, forKey: kCIInputSaturationKey)
            colorControls.setValue(contrast, forKey: kCIInputContrastKey)
            if let out = colorControls.outputImage { current = out }
        }
        if blurBucket > 0, let blur = CIFilter(name: "CIGaussianBlur") {
            let clamped = current.clampedToExtent()
            blur.setValue(clamped, forKey: kCIInputImageKey)
            blur.setValue(Double(blurBucket) * 2.2, forKey: kCIInputRadiusKey)
            if let out = blur.outputImage?.cropped(to: targetExtent) { current = out }
        }
        guard let cgImage = ciContext.createCGImage(current, from: targetExtent) else {
            return source
        }
        let result = UIImage(cgImage: cgImage, scale: source.scale, orientation: source.imageOrientation)
        cache.setObject(result, forKey: key)
        return result
    }

    func sprite(kind: ThemeParticleKind, color: UIColor) -> CGImage? {
        guard kind != .none else { return nil }
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let key = "\(kind.rawValue)|\(Int(r * 255))|\(Int(g * 255))|\(Int(b * 255))"
        if let hit = sprites[key] { return hit }
        let size = CGSize(width: 40, height: 40)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(x: 4, y: 4, width: 32, height: 32)
            switch kind {
            case .bubbles:
                cg.setFillColor(color.withAlphaComponent(0.18).cgColor)
                cg.fillEllipse(in: rect)
                cg.setStrokeColor(color.withAlphaComponent(0.65).cgColor)
                cg.setLineWidth(2.4)
                cg.strokeEllipse(in: rect)
                cg.setFillColor(UIColor.white.withAlphaComponent(0.85).cgColor)
                cg.fillEllipse(in: CGRect(x: 11, y: 10, width: 7, height: 7))
            case .petals:
                cg.setFillColor(UIColor(red: 1, green: 0.28, blue: 0.43, alpha: 0.90).cgColor)
                cg.fillEllipse(in: CGRect(x: 4, y: 11, width: 32, height: 18))
            case .mist:
                if let grad = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [color.withAlphaComponent(0.55).cgColor, UIColor.clear.cgColor] as CFArray,
                    locations: [0, 1]
                ) {
                    let center = CGPoint(x: 20, y: 20)
                    cg.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: 16, options: [])
                }
            case .none:
                break
            }
        }
        guard let cgImage = img.cgImage else { return nil }
        sprites[key] = cgImage
        return cgImage
    }
}

struct ThemeBackdropView: View {
    let page: ThemePage
    var extraDim: Double = 0
    var isPlaying: Bool = false
    var activeOverride: Bool? = nil

    @ObservedObject private var manager = ThemeManager.shared
    @ObservedObject private var activity = AppActivity.shared
    @ObservedObject private var playerWindow = PlayerWindow.shared
    @State private var isVisible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        let resolved = manager.resolve(page)
        let allowed = activeOverride ?? (page == .player || !playerWindow.visible)
        let effectivelyActive = activity.active && isVisible && allowed && !lowPower
        ZStack {
            Color(resolved.active ? resolved.spec.dimColor : UIColor(Theme.background))
            if resolved.active {
                ParallaxThemeRepresentable(
                    resolved: resolved,
                    extraDim: extraDim,
                    isPlaying: isPlaying,
                    active: effectivelyActive,
                    aquariumVideoReady: manager.aquariumVideoState == .ready,
                    aquariumVideoURL: manager.aquariumVideoFile
                )
                .opacity(resolved.config.intensity)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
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

private struct ParticleSeed {
    let seedX: Double
    let period: Double
    let phaseOffset: Double
    let sway: Double
    let depth: CGFloat
    let scale: CGFloat
    let alpha: Float
    let rotOffset: Double
    let baseY: Double
}

private final class ParallaxThemeHostView: UIView {
    private var resolved: ResolvedPageTheme?
    private var extraDim: Double = 0
    private var isPlaying = false
    private var appActive = true
    private var aquariumReady = false
    private var aquariumURL: URL?

    private var displayX: CGFloat = 0
    private var displayY: CGFloat = 0
    private var particleTime: Double = 0
    private var eyeLevel: Double = 0
    private var eyeBass: Double = 0
    private var eyeBeat: Double = 0
    private let motionID = UUID()
    private var motionRetained = false
    private var displayLink: CADisplayLink?
    private var currentFrameRateTier = 0
    private var lastSkin: TuneSkin?
    private var loadedAssetKey = ""
    private var pendingAssetWork: DispatchWorkItem?
    private var loadedParticleKey = ""

    // 100% GPU-composited CALayers — zero per-frame CPU draw(_:)!
    private let bgContainer = CALayer()
    private let bgLayer = CALayer()
    private let videoLayer = AVPlayerLayer()
    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var videoReadyObs: NSKeyValueObservation?
    private var videoFrameReady = false
    private var currentVideoPath: String?

    private let fgContainer = CALayer()
    private let fgLayer = CALayer()
    private let eyesLayer = CALayer()

    private let vignetteLayer = CAGradientLayer()
    private let dimLayer = CALayer()

    private let particleContainer = CALayer()
    private var particleLayers: [CALayer] = []
    private var particleSeeds: [ParticleSeed] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true

        bgLayer.contentsGravity = .resizeAspectFill
        bgLayer.masksToBounds = true
        videoLayer.videoGravity = .resizeAspectFill
        videoLayer.opacity = 0
        videoLayer.isHidden = true

        bgContainer.addSublayer(bgLayer)
        bgContainer.addSublayer(videoLayer)
        layer.addSublayer(bgContainer)

        fgLayer.contentsGravity = .resizeAspectFill
        fgLayer.masksToBounds = true
        eyesLayer.contentsGravity = .resizeAspectFill
        eyesLayer.masksToBounds = true
        eyesLayer.isHidden = true

        fgContainer.addSublayer(fgLayer)
        fgContainer.addSublayer(eyesLayer)
        layer.addSublayer(fgContainer)

        vignetteLayer.type = .radial
        layer.addSublayer(vignetteLayer)
        layer.addSublayer(dimLayer)
        layer.addSublayer(particleContainer)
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
            syncVideo()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgContainer.bounds = bounds
        bgContainer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        bgLayer.frame = bounds
        updateVideoFrame()
        fgContainer.bounds = bounds
        fgContainer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        fgLayer.frame = bounds
        eyesLayer.frame = bounds
        vignetteLayer.frame = bounds
        dimLayer.frame = bounds
        particleContainer.frame = bounds
        applyParallaxTransforms()
        updateParticles(sec: particleTime)
        CATransaction.commit()
    }

    func update(
        resolved: ResolvedPageTheme,
        extraDim: Double,
        isPlaying: Bool,
        active: Bool,
        aquariumVideoReady: Bool,
        aquariumVideoURL: URL
    ) {
        let dimChanged = abs(self.extraDim - extraDim) > 0.002 ||
            self.resolved?.config.dim != resolved.config.dim ||
            self.resolved?.skin != resolved.skin
        self.resolved = resolved
        self.extraDim = extraDim
        self.isPlaying = isPlaying
        self.appActive = active
        self.aquariumReady = aquariumVideoReady
        self.aquariumURL = aquariumVideoURL

        let spec = resolved.spec
        let blurBucket = min(max(Int((resolved.config.blur * 12).rounded()), 0), 12)
        let fgBlurBucket = min(max(Int((Double(blurBucket) * 0.55).rounded()), 0), 12)
        let skinChanged = lastSkin != resolved.skin
        if skinChanged {
            lastSkin = resolved.skin
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            eyesLayer.contents = nil
            CATransaction.commit()
        }
        let assetKey = "\(resolved.skin.rawValue)|\(blurBucket)"
        if loadedAssetKey != assetKey {
            loadedAssetKey = assetKey
            let cachedBg = spec.posterAsset.flatMap {
                ThemeImageCache.shared.cachedImage(named: $0, blurBucket: blurBucket, saturation: spec.saturation, contrast: spec.contrast)
            }
            let cachedFg = spec.foregroundAsset.flatMap {
                ThemeImageCache.shared.cachedImage(named: $0, blurBucket: fgBlurBucket, saturation: spec.saturation, contrast: spec.contrast)
            }
            let cachedEyes = spec.eyesReactive ? spec.eyesMaskAsset.flatMap { UIImage(named: $0) } : nil

            let bgReady = spec.posterAsset == nil || cachedBg != nil
            let fgReady = spec.foregroundAsset == nil || cachedFg != nil
            if bgReady && fgReady {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.bgLayer.contents = cachedBg?.cgImage
                self.fgLayer.contents = cachedFg?.cgImage
                self.eyesLayer.contents = cachedEyes?.cgImage
                CATransaction.commit()
            } else {
                if skinChanged {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.bgLayer.contents = spec.posterAsset.flatMap { UIImage(named: $0)?.cgImage }
                    self.fgLayer.contents = spec.foregroundAsset.flatMap { UIImage(named: $0)?.cgImage }
                    CATransaction.commit()
                }
                pendingAssetWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    let bgImg = spec.posterAsset.flatMap {
                        ThemeImageCache.shared.image(named: $0, blurBucket: blurBucket, saturation: spec.saturation, contrast: spec.contrast)
                    }
                    let fgImg = spec.foregroundAsset.flatMap {
                        ThemeImageCache.shared.image(named: $0, blurBucket: fgBlurBucket, saturation: spec.saturation, contrast: spec.contrast)
                    }
                    let eyesImg = spec.eyesReactive ? spec.eyesMaskAsset.flatMap { UIImage(named: $0) } : nil
                    Task { @MainActor [weak self] in
                        guard let self, self.loadedAssetKey == assetKey else { return }
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        self.bgLayer.contents = bgImg?.cgImage
                        self.fgLayer.contents = fgImg?.cgImage
                        self.eyesLayer.contents = eyesImg?.cgImage
                        CATransaction.commit()
                    }
                }
                pendingAssetWork = work
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.08, execute: work)
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let eyesVisible = spec.eyesReactive && resolved.config.reactive
        if !eyesVisible {
            eyeLevel = 0
            eyeBass = 0
            eyeBeat = 0
        }
        eyesLayer.isHidden = !eyesVisible
        fgContainer.isHidden = videoFrameReady && spec.hasLiveVideo && resolved.config.liveVideo

        vignetteLayer.startPoint = CGPoint(x: spec.vignetteCenterX, y: spec.vignetteCenterY)
        vignetteLayer.endPoint = CGPoint(x: min(spec.vignetteCenterX + 0.65, 1), y: min(spec.vignetteCenterY + 0.65, 1))
        vignetteLayer.colors = [
            UIColor.clear.cgColor,
            spec.dimColor.withAlphaComponent(spec.vignetteEdge * 0.85).cgColor,
        ]
        vignetteLayer.isHidden = spec.vignetteEdge <= 0.01

        let targetDimAlpha = Float(min(max(resolved.config.dim + extraDim, 0), 0.94))
        dimLayer.backgroundColor = spec.dimColor.cgColor
        CATransaction.commit()

        if dimChanged {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.28)
            dimLayer.opacity = targetDimAlpha
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dimLayer.opacity = targetDimAlpha
            CATransaction.commit()
        }

        rebuildParticlesIfNeeded(resolved)
        if spec.hasLiveVideo && resolved.config.liveVideo && !aquariumReady && ThemeManager.shared.aquariumVideoState == .idle {
            ThemeManager.shared.ensureAquariumVideo()
        }
        updateVideoFrame()
        syncVideo()
        syncEffects()
    }

    private func rebuildParticlesIfNeeded(_ resolved: ResolvedPageTheme) {
        let spec = resolved.spec
        let active = resolved.config.particles && spec.particleKind != .none
        let key = "\(resolved.skin.rawValue)|\(active)|\(spec.particleCount)"
        guard loadedParticleKey != key else { return }
        loadedParticleKey = key
        for layer in particleLayers { layer.removeFromSuperlayer() }
        particleLayers.removeAll()
        particleSeeds.removeAll()
        guard active, let sprite = ThemeImageCache.shared.sprite(kind: spec.particleKind, color: spec.particleColor) else { return }

        for i in 0..<spec.particleCount {
            let n = Double(i)
            let farPlane = (i & 1) == 0
            let seed = ParticleSeed(
                seedX: hash(n + 5),
                period: spec.particleKind == .petals ? (10 + hash(n) * 11) : (spec.particleKind == .mist ? (18 + hash(n) * 16) : (14 + hash(n) * 14)),
                phaseOffset: hash(n + 7),
                sway: (hash(n + 3) * 2 - 1) * 0.09,
                depth: farPlane ? CGFloat(0.78 + hash(n + 19) * 0.28) : CGFloat(1.25 + hash(n + 23) * 0.45),
                scale: CGFloat(0.65 + hash(n + 11) * 1.15),
                alpha: farPlane ? 0.55 : 0.90,
                rotOffset: hash(n + 9) * 6.283,
                baseY: hash(n + 13)
            )
            let pLayer = CALayer()
            pLayer.contents = sprite
            pLayer.bounds = CGRect(x: 0, y: 0, width: 22 * seed.scale, height: 22 * seed.scale)
            pLayer.opacity = seed.alpha
            particleContainer.addSublayer(pLayer)
            particleLayers.append(pLayer)
            particleSeeds.append(seed)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateParticles(sec: particleTime)
        CATransaction.commit()
    }

    private func applyParallaxTransforms() {
        guard let resolved else { return }
        let p = CGFloat(resolved.config.parallax)
        let side = min(bounds.width, bounds.height)
        let maxShift = side * 0.048 * p

        // Opposite-sign parallax on the actual BG (-0.65x) and FG (+0.85x) artwork layers!
        let bgScale = 1 + 0.14 * p
        bgContainer.transform = CATransform3DTranslate(
            CATransform3DMakeScale(bgScale, bgScale, 1),
            -displayX * maxShift * 0.65,
            -displayY * maxShift * 0.65,
            0
        )

        let fgScale = 1 + 0.12 * p
        fgContainer.transform = CATransform3DTranslate(
            CATransform3DMakeScale(fgScale, fgScale, 1),
            displayX * maxShift * 0.85,
            displayY * maxShift * 0.85,
            0
        )
    }

    private func applyFrameRate(tier: Int) {
        guard let link = displayLink else { return }
        if tier <= 0 {
            if !link.isPaused { link.isPaused = true }
            currentFrameRateTier = 0
            return
        }
        if currentFrameRateTier != tier {
            currentFrameRateTier = tier
            if #available(iOS 15.0, *) {
                if tier == 1 {
                    link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
                } else {
                    link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                }
            }
        }
        if link.isPaused { link.isPaused = false }
    }

    private func syncEffects() {
        guard let resolved, resolved.active, appActive, window != nil else {
            stopEffects()
            return
        }
        let reduce = UIAccessibility.isReduceMotionEnabled || ProcessInfo.processInfo.isLowPowerModeEnabled
        if resolved.config.parallax > 0.01 && !reduce {
            if !motionRetained {
                motionRetained = true
                ThemeParallaxMotion.shared.retain(id: motionID) { [weak self] in
                    guard let self, let current = self.resolved, current.active, self.appActive, self.window != nil else { return }
                    self.applyFrameRate(tier: 2)
                }
            }
        } else if motionRetained {
            motionRetained = false
            ThemeParallaxMotion.shared.release(id: motionID)
            displayX = 0
            displayY = 0
            applyParallaxTransforms()
        }

        let eyesActive = resolved.spec.eyesReactive && resolved.config.reactive
        let needActiveLoop = (resolved.config.parallax > 0.01) || (eyesActive && (isPlaying || eyeLevel > 0.01 || eyeBass > 0.01 || eyeBeat > 0.01))
        let needParticles = !particleLayers.isEmpty
        let needLoop = !reduce && (needActiveLoop || needParticles)

        if needLoop {
            if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
                currentFrameRateTier = 0
            }
            if eyesActive && isPlaying {
                applyFrameRate(tier: 2)
            } else if needParticles {
                applyFrameRate(tier: 1)
            } else {
                applyFrameRate(tier: 2)
            }
        } else {
            displayLink?.invalidate()
            displayLink = nil
            currentFrameRateTier = 0
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let resolved, resolved.active else { return }
        let dt = max(0.001, min(link.targetTimestamp - link.timestamp, 0.05))

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let parallaxActive = resolved.config.parallax > 0.01
        let targetX = ThemeParallaxMotion.shared.targetX
        let targetY = ThemeParallaxMotion.shared.targetY
        let tiltDelta = abs(targetX - displayX) + abs(targetY - displayY)
        let needMotion = parallaxActive && tiltDelta > 0.0012
        if needMotion {
            let k = CGFloat(1.0 - exp(-dt * 12.0))
            displayX += (targetX - displayX) * k
            displayY += (targetY - displayY) * k
            applyParallaxTransforms()
        } else if parallaxActive && (displayX != targetX || displayY != targetY) {
            displayX = targetX
            displayY = targetY
            applyParallaxTransforms()
        }

        let eyesActive = resolved.spec.eyesReactive && resolved.config.reactive
        let needEyes = eyesActive && (isPlaying || eyeLevel > 0.01 || eyeBass > 0.01 || eyeBeat > 0.01)
        if needEyes {
            let meter = isPlaying ? Player.shared.reactiveAudioMeter() : (level: 0.0, bass: 0.0, beat: 0.0, live: false)
            if isPlaying && meter.live {
                let lRate = meter.level > eyeLevel ? 34.0 : 8.5
                let bRate = meter.bass > eyeBass ? 34.0 : 8.5
                let kRate = meter.beat > eyeBeat ? 42.0 : 9.0
                eyeLevel += (meter.level - eyeLevel) * (1.0 - exp(-dt * lRate))
                eyeBass += (meter.bass - eyeBass) * (1.0 - exp(-dt * bRate))
                eyeBeat += (meter.beat - eyeBeat) * (1.0 - exp(-dt * kRate))
                let op = 0.08 + eyeLevel * 0.38 + eyeBass * 0.24 + eyeBeat * 0.68
                eyesLayer.opacity = Float(min(1.0, max(0.08, op)))
            } else {
                let decay = 1.0 - exp(-dt * 6.0)
                eyeLevel *= (1.0 - decay)
                eyeBass *= (1.0 - decay)
                eyeBeat *= (1.0 - decay)
                let op = 0.14 + eyeLevel * 0.38 + eyeBass * 0.24 + eyeBeat * 0.68
                eyesLayer.opacity = Float(min(1.0, max(0.14, op)))
            }
        }

        let hasParticles = !particleLayers.isEmpty
        if hasParticles {
            particleTime += dt
            updateParticles(sec: particleTime)
        }

        CATransaction.commit()

        if needMotion || needEyes {
            applyFrameRate(tier: 2)
        } else if hasParticles {
            applyFrameRate(tier: 1)
        } else {
            applyFrameRate(tier: 0)
        }
    }

    private func updateParticles(sec: Double) {
        guard let resolved, !particleLayers.isEmpty else { return }
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        let side = min(w, h)
        let shiftBase = side * 0.095 * CGFloat(resolved.config.parallax)
        let kind = resolved.spec.particleKind

        for i in 0..<particleLayers.count {
            let seed = particleSeeds[i]
            let phase = frac(sec / seed.period + seed.phaseOffset)
            let px = displayX * shiftBase * seed.depth
            let py = displayY * shiftBase * seed.depth
            let cx: CGFloat
            let cy: CGFloat
            switch kind {
            case .bubbles:
                cx = CGFloat(seed.seedX) * w + CGFloat(seed.sway * Double(w) * sin(phase * .pi)) + px
                cy = h * 1.08 - CGFloat(phase * 1.18) * h + py
                particleLayers[i].position = CGPoint(x: cx, y: cy)
            case .petals:
                cx = CGFloat(seed.seedX) * w + CGFloat(seed.sway * Double(w) * sin(phase * .pi)) + px
                cy = CGFloat(phase * 1.20) * h - 0.08 * h + py
                let rot = CGFloat(phase * 9.77 + seed.rotOffset)
                particleLayers[i].position = CGPoint(x: cx, y: cy)
                particleLayers[i].transform = CATransform3DMakeRotation(rot, 0, 0, 1)
            case .mist:
                let drift = frac(sec / (seed.period * 4.0) + seed.seedX)
                cx = CGFloat(drift * 1.16 - 0.08) * w + px
                cy = CGFloat(seed.baseY) * h + CGFloat(sin(sec * (6.2831853 / seed.period) + seed.phaseOffset * 6.2831853)) * h * 0.04 + py
                particleLayers[i].position = CGPoint(x: cx, y: cy)
            case .none:
                break
            }
        }
    }

    private func updateVideoFrame() {
        guard let resolved else { return }
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        // Frame 16:9 Aquarium video cleanly around the girl & whale (videoFocusX = 0.40).
        let videoAspect: CGFloat = 16.0 / 9.0
        let viewAspect = w / h
        if videoAspect > viewAspect {
            let fullW = h * videoAspect
            let x = (w - fullW) * resolved.spec.videoFocusX
            videoLayer.frame = CGRect(x: x, y: 0, width: fullW, height: h)
        } else {
            videoLayer.frame = bounds
        }
    }

    private func syncVideo() {
        guard let resolved, resolved.active, resolved.spec.hasLiveVideo, resolved.config.liveVideo else {
            releaseVideo()
            return
        }
        guard appActive, window != nil, !ProcessInfo.processInfo.isLowPowerModeEnabled, aquariumReady, let url = aquariumURL else {
            releaseVideo()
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
            videoReadyObs = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          layer.isReadyForDisplay,
                          self.resolved?.active == true,
                          self.resolved?.spec.hasLiveVideo == true,
                          self.resolved?.config.liveVideo == true,
                          self.appActive,
                          self.window != nil else { return }
                    self.videoFrameReady = true
                    self.videoLayer.isHidden = false
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(0.2)
                    self.videoLayer.opacity = 1
                    CATransaction.commit()
                    self.fgContainer.isHidden = true
                }
            }
        }
        videoLayer.isHidden = false
        queuePlayer?.play()
    }

    private func stopEffects() {
        if motionRetained {
            motionRetained = false
            ThemeParallaxMotion.shared.release(id: motionID)
        }
        displayLink?.invalidate()
        displayLink = nil
        currentFrameRateTier = 0
        queuePlayer?.pause()
    }

    private func releaseVideo() {
        videoReadyObs?.invalidate()
        videoReadyObs = nil
        videoFrameReady = false
        queuePlayer?.pause()
        looper?.disableLooping()
        looper = nil
        queuePlayer = nil
        videoLayer.player = nil
        currentVideoPath = nil
        videoLayer.opacity = 0
        videoLayer.isHidden = true
        fgContainer.isHidden = false
    }

    func teardown() {
        pendingAssetWork?.cancel()
        pendingAssetWork = nil
        stopEffects()
        releaseVideo()
    }

    private func hash(_ n: Double) -> Double { frac(sin(n * 127.1 + 311.7) * 43758.5453) }
    private func frac(_ x: Double) -> Double { x - floor(x) }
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
