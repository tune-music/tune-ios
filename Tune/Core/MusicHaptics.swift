import AVFoundation
import CoreHaptics

enum HapticMode: Int, CaseIterable, Identifiable {
    case combo = 0
    case beats = 1
    case bass = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .combo: return "Ритм и бас"
        case .beats: return "Только биты"
        case .bass: return "Глубокий бас"
        }
    }

    var description: String {
        switch self {
        case .combo: return "Чёткие акценты на ударах бочки и мягкий отклик в такт глубокому басу."
        case .beats: return "Короткие точные импульсы на ритмических акцентах и ударах."
        case .bass: return "Плавная тактильная волна, повторяющая насыщенность низких частот."
        }
    }
}

struct HapticFrame {
    let beatStrength: Float
    let beatSharpness: Float
    let bassLevel: Float
}

/// Анализатор ритма и баса без аллокаций памяти для аудиопотока CoreAudio.
struct HapticBeatAnalyzer {
    private static let stride = 2

    private let bassAlpha: Float
    private let midAlpha: Float
    private let fastBassAttack: Float
    private let fastBassRelease: Float
    private let slowBassAlpha: Float
    private let fastPunchAttack: Float
    private let fastPunchRelease: Float
    private let slowPunchAlpha: Float
    private let peakDecay: Float
    private let minBeatGap: Int

    private var lp1: Float = 0
    private var lp2: Float = 0
    private var midLp: Float = 0
    private var fastBass: Float = 0
    private var slowBass: Float = 0.015
    private var fastPunch: Float = 0
    private var slowPunch: Float = 0.015
    private var bassPeak: Float = 0.14
    private var beatCooldown = 0

    init(rate: Float) {
        let effectiveRate = max(8_000, rate) / Float(Self.stride)
        bassAlpha = min(0.5, 2 * Float.pi * 120 / effectiveRate)
        midAlpha = min(0.5, 2 * Float.pi * 260 / effectiveRate)
        fastBassAttack = 1 - expf(-1 / (effectiveRate * 0.003))
        fastBassRelease = 1 - expf(-1 / (effectiveRate * 0.042))
        slowBassAlpha = 1 - expf(-1 / (effectiveRate * 0.36))
        fastPunchAttack = 1 - expf(-1 / (effectiveRate * 0.003))
        fastPunchRelease = 1 - expf(-1 / (effectiveRate * 0.035))
        slowPunchAlpha = 1 - expf(-1 / (effectiveRate * 0.32))
        peakDecay = expf(-1 / (effectiveRate * 2.5))
        minBeatGap = max(1, Int(effectiveRate * 0.145))
    }

    mutating func reset() {
        lp1 = 0
        lp2 = 0
        midLp = 0
        fastBass = 0
        slowBass = 0.015
        fastPunch = 0
        slowPunch = 0.015
        bassPeak = 0.14
        beatCooldown = 0
    }

    mutating func analyze(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int,
                          mode: HapticMode, sensitivity: Float) -> HapticFrame {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard let first = buffers.first, first.mNumberChannels > 0, let raw = first.mData else {
            return HapticFrame(beatStrength: 0, beatSharpness: 0, bassLevel: 0)
        }
        let count = Int(first.mNumberChannels)
        let samples = raw.assumingMemoryBound(to: Float.self)
        let availableFirst = Int(first.mDataByteSize) / (count * MemoryLayout<Float>.stride)

        let secondSamples: UnsafeMutablePointer<Float>?
        let available: Int
        if count == 1, buffers.count >= 2, buffers[1].mNumberChannels >= 1, let rawSecond = buffers[1].mData {
            secondSamples = rawSecond.assumingMemoryBound(to: Float.self)
            let availableSecond = Int(buffers[1].mDataByteSize) / (Int(buffers[1].mNumberChannels) * MemoryLayout<Float>.stride)
            available = min(frames, min(availableFirst, availableSecond))
        } else {
            secondSamples = nil
            available = min(frames, availableFirst)
        }

        guard available > 0 else {
            return HapticFrame(beatStrength: 0, beatSharpness: 0, bassLevel: 0)
        }

        let sens = min(1, max(0.1, sensitivity))
        let bassThreshold = 1.85 - sens * 0.60
        let punchThreshold = 2.05 - sens * 0.65

        var peakBeatStrength: Float = 0
        var peakBeatSharpness: Float = 0
        var bassSq: Float = 0
        var counted = 0
        var frame = 0

        while frame < available {
            let mono: Float
            if count >= 2 {
                let base = frame * count
                mono = (samples[base] + samples[base + 1]) * 0.5
            } else if let secondSamples {
                mono = (samples[frame] + secondSamples[frame]) * 0.5
            } else {
                mono = samples[frame]
            }

            lp1 += (mono - lp1) * bassAlpha
            lp2 += (lp1 - lp2) * bassAlpha
            midLp += (mono - midLp) * midAlpha

            let subBass = abs(lp2)
            let punch = abs(midLp - lp2)

            fastBass += (subBass - fastBass) * (subBass > fastBass ? fastBassAttack : fastBassRelease)
            slowBass += (subBass - slowBass) * slowBassAlpha
            fastPunch += (punch - fastPunch) * (punch > fastPunch ? fastPunchAttack : fastPunchRelease)
            slowPunch += (punch - slowPunch) * slowPunchAlpha

            bassPeak = max(0.14, max(subBass, bassPeak * peakDecay))
            bassSq += lp2 * lp2
            counted += 1

            if beatCooldown > 0 {
                beatCooldown -= 1
            } else if mode != .bass {
                if fastBass > 0.022, fastBass > slowBass * bassThreshold {
                    let ratio = fastBass / max(0.010, slowBass)
                    let gate = min(1, max(0.25, fastBass * 5.5))
                    let strength = min(1, max(0.2, (ratio - bassThreshold) * 1.35 + 0.35)) * gate
                    if strength > peakBeatStrength {
                        peakBeatStrength = strength
                        peakBeatSharpness = 0.22 + 0.12 * strength
                    }
                    beatCooldown = minBeatGap
                } else if fastPunch > 0.028, fastPunch > slowPunch * punchThreshold {
                    let punchRatio = fastPunch / max(0.010, slowPunch)
                    let gate = min(1, max(0.25, fastPunch * 4.5))
                    let strength = min(0.85, max(0.18, (punchRatio - punchThreshold) * 1.15 + 0.25)) * gate
                    if strength > peakBeatStrength {
                        peakBeatStrength = strength
                        peakBeatSharpness = 0.72
                    }
                    beatCooldown = minBeatGap
                }
            }
            frame += Self.stride
        }

        guard counted > 0 else {
            return HapticFrame(beatStrength: 0, beatSharpness: 0, bassLevel: 0)
        }
        let bassRms = sqrtf(bassSq / Float(counted))
        let normalized = min(1, max(0, (bassRms - 0.022) / max(0.08, bassPeak * 0.65)))
        let bassLevel = min(1, max(0, powf(normalized, 1.35) * (0.75 + 0.35 * sens)))

        return HapticFrame(
            beatStrength: mode == .bass ? 0 : peakBeatStrength,
            beatSharpness: peakBeatSharpness,
            bassLevel: mode == .beats ? 0 : bassLevel
        )
    }
}

final class MusicHaptics {
    static var isSupported: Bool {
        CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    private let queue = DispatchQueue(label: "tune.haptics", qos: .userInteractive)
    private let stateLock = NSLock()
    private var pendingBeatSeq: UInt64 = 0
    private var consumedBeatSeq: UInt64 = 0
    private var pendingBeatStrength: Float = 0
    private var pendingBeatSharpness: Float = 0
    private var latestBassLevel: Float = 0
    private var latestUpdatedAt: CFAbsoluteTime = 0

    private var enabled = false
    private var mode: HapticMode = .combo
    private var intensity: Float = 0.65
    private var playing = false
    private var foreground = true

    private var engine: CHHapticEngine?
    private var engineRunning = false
    private var continuousPlayer: CHHapticAdvancedPatternPlayer?
    private var continuousStarted = false
    private var timer: DispatchSourceTimer?

    func publishFromAudioThread(_ frame: HapticFrame) {
        guard stateLock.try() else { return }
        latestBassLevel = frame.bassLevel
        latestUpdatedAt = CFAbsoluteTimeGetCurrent()
        if frame.beatStrength > 0 {
            pendingBeatSeq &+= 1
            pendingBeatStrength = frame.beatStrength
            pendingBeatSharpness = frame.beatSharpness
        }
        stateLock.unlock()
    }

    func update(enabled: Bool, mode: HapticMode, intensity: Float) {
        let clampedIntensity = min(1, max(0.1, intensity))
        queue.async { [weak self] in
            guard let self else { return }
            self.enabled = enabled && Self.isSupported
            self.mode = mode
            self.intensity = clampedIntensity
            self.syncLifecycle()
        }
    }

    func setPlaying(_ active: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.playing = active
            self.syncLifecycle()
        }
    }

    func setForeground(_ active: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.foreground = active
            self.syncLifecycle()
        }
    }

    func flush() {
        stateLock.lock()
        pendingBeatStrength = 0
        pendingBeatSharpness = 0
        consumedBeatSeq = pendingBeatSeq
        latestBassLevel = 0
        latestUpdatedAt = 0
        stateLock.unlock()
        queue.async { [weak self] in
            self?.silenceContinuous()
        }
    }

    private func syncLifecycle() {
        let active = enabled && playing && foreground && Self.isSupported
        if active {
            ensureEngine()
            startTimer()
        } else {
            stopTimer()
            silenceContinuous()
            stopEngine()
            clearPendingState()
        }
    }

    private func clearPendingState() {
        stateLock.lock()
        pendingBeatStrength = 0
        pendingBeatSharpness = 0
        consumedBeatSeq = pendingBeatSeq
        latestBassLevel = 0
        latestUpdatedAt = 0
        stateLock.unlock()
    }

    private func ensureEngine() {
        guard Self.isSupported else { return }
        if engine == nil {
            do {
                let created = try CHHapticEngine()
                created.playsHapticsOnly = true
                created.isAutoShutdownEnabled = false
                created.stoppedHandler = { [weak self] _ in
                    self?.queue.async {
                        self?.engineRunning = false
                        self?.continuousStarted = false
                    }
                }
                created.resetHandler = { [weak self] in
                    self?.queue.async {
                        self?.engineRunning = false
                        self?.continuousPlayer = nil
                        self?.continuousStarted = false
                    }
                }
                engine = created
            } catch {
                return
            }
        }
        guard let engine, !engineRunning else { return }
        do {
            try engine.start()
            engineRunning = true
        } catch {
            engineRunning = false
        }
    }

    private func stopEngine() {
        guard let engine, engineRunning else { return }
        engineRunning = false
        continuousStarted = false
        engine.stop(completionHandler: nil)
    }

    private func startTimer() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .milliseconds(25), leeway: .milliseconds(4))
        source.setEventHandler { [weak self] in
            self?.step()
        }
        timer = source
        source.resume()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func step() {
        guard enabled, playing, foreground, Self.isSupported else { return }
        ensureEngine()
        guard let engine, engineRunning else { return }

        var beatStrength: Float = 0
        var beatSharpness: Float = 0
        let bassLevel: Float
        let updatedAt: CFAbsoluteTime

        stateLock.lock()
        if pendingBeatSeq != consumedBeatSeq {
            consumedBeatSeq = pendingBeatSeq
            beatStrength = pendingBeatStrength
            beatSharpness = pendingBeatSharpness
            pendingBeatStrength = 0
        }
        bassLevel = latestBassLevel
        updatedAt = latestUpdatedAt
        stateLock.unlock()

        let delay = min(0.30, max(0.0, AVAudioSession.sharedInstance().outputLatency))
        let targetTime = delay > 0.01 ? engine.currentTime + delay : CHHapticTimeImmediate

        if beatStrength > 0, mode != .bass {
            playBeat(engine: engine, strength: beatStrength, sharpness: beatSharpness, atTime: targetTime)
        }

        if mode == .beats {
            silenceContinuous()
            return
        }

        let recent = (CFAbsoluteTimeGetCurrent() - updatedAt) < 0.25
        if recent, bassLevel > 0.12 {
            updateContinuous(engine: engine, bassLevel: bassLevel, atTime: targetTime)
        } else {
            silenceContinuous()
        }
    }

    private func playBeat(engine: CHHapticEngine, strength: Float, sharpness: Float, atTime: TimeInterval) {
        let scaled = min(1, max(0.1, strength * intensity))
        var events = [
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: scaled),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: min(1, max(0, sharpness))),
                ],
                relativeTime: 0
            )
        ]
        if sharpness < 0.45, strength > 0.42 {
            events.append(
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, scaled * 0.65)),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.12),
                    ],
                    relativeTime: 0,
                    duration: 0.055
                )
            )
        }
        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: atTime)
        } catch {
            engineRunning = false
        }
    }

    private func updateContinuous(engine: CHHapticEngine, bassLevel: Float, atTime: TimeInterval) {
        if continuousPlayer == nil {
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.22),
                ],
                relativeTime: 0,
                duration: 30
            )
            do {
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                let player = try engine.makeAdvancedPlayer(with: pattern)
                player.loopEnabled = true
                continuousPlayer = player
                continuousStarted = false
            } catch {
                return
            }
        }
        guard let player = continuousPlayer else { return }
        do {
            if !continuousStarted {
                try player.start(atTime: CHHapticTimeImmediate)
                continuousStarted = true
            }
            let scale: Float = mode == .combo ? 0.65 : 0.90
            let controlIntensity = min(1, max(0, bassLevel * intensity * scale))
            let controlSharpness = min(1, max(-1, bassLevel * 0.20 - 0.12))
            try player.sendParameters([
                CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: controlIntensity, relativeTime: 0),
                CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: controlSharpness, relativeTime: 0),
            ], atTime: atTime)
        } catch {
            continuousStarted = false
        }
    }

    private func silenceContinuous() {
        guard let player = continuousPlayer, continuousStarted else { return }
        do {
            if mode == .beats || !enabled || !playing || !foreground {
                try player.stop(atTime: CHHapticTimeImmediate)
                continuousStarted = false
            } else {
                try player.sendParameters([
                    CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: 0, relativeTime: 0),
                ], atTime: CHHapticTimeImmediate)
            }
        } catch {
            continuousStarted = false
        }
    }
}
