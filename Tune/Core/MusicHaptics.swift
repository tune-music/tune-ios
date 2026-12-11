import AVFoundation
import CoreHaptics
import CoreMedia

enum HapticMode: Int, CaseIterable, Identifiable {
    case combo = 0
    case beats = 1
    case bass = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .combo: return "Ритм и бас"
        case .beats: return "Только ритм"
        case .bass: return "Глубокий бас"
        }
    }

    var description: String {
        switch self {
        case .combo: return "Чёткие отстукивания в такт ритму и мягкая волна на глубоком басе."
        case .beats: return "Чёткие удары под бочку и рабочий барабан без реакции на бас и вокал."
        case .bass: return "Плавная тактильная волна только на низких частотах без реакции на вокал."
        }
    }
}

private struct BiquadFilter {
    private var b0: Float = 1
    private var b1: Float = 0
    private var b2: Float = 0
    private var a1: Float = 0
    private var a2: Float = 0
    private var z1: Float = 0
    private var z2: Float = 0

    mutating func configureLowPass(sampleRate: Float, freqHz: Float, q: Float = 0.7071) {
        let w0 = 2 * Float.pi * freqHz / sampleRate
        let cosW = cosf(w0)
        let alpha = sinf(w0) / (2 * q)
        let norm = 1 + alpha
        b0 = ((1 - cosW) * 0.5) / norm
        b1 = (1 - cosW) / norm
        b2 = b0
        a1 = (-2 * cosW) / norm
        a2 = (1 - alpha) / norm
        reset()
    }

    mutating func configureHighPass(sampleRate: Float, freqHz: Float, q: Float = 0.7071) {
        let w0 = 2 * Float.pi * freqHz / sampleRate
        let cosW = cosf(w0)
        let alpha = sinf(w0) / (2 * q)
        let norm = 1 + alpha
        b0 = ((1 + cosW) * 0.5) / norm
        b1 = -(1 + cosW) / norm
        b2 = b0
        a1 = (-2 * cosW) / norm
        a2 = (1 - alpha) / norm
        reset()
    }

    mutating func configureBandPass(sampleRate: Float, freqHz: Float, q: Float = 0.65) {
        let w0 = 2 * Float.pi * freqHz / sampleRate
        let cosW = cosf(w0)
        let alpha = sinf(w0) / (2 * q)
        let norm = 1 + alpha
        b0 = alpha / norm
        b1 = 0
        b2 = -alpha / norm
        a1 = (-2 * cosW) / norm
        a2 = (1 - alpha) / norm
        reset()
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// 100 Гц прямой детектор атак бочки/рабочего с точным peak-picking и контур глубокого баса без аллокаций памяти.
struct HapticBeatAnalyzer {
    private static let hopRateHz: Float = 100
    private static let bassEmitHops = 3

    private let rate: Float
    private let hopSamples: Int

    private var subLp1 = BiquadFilter()
    private var subLp2 = BiquadFilter()
    private var kickHp = BiquadFilter()
    private var kickLp = BiquadFilter()
    private var snareBp = BiquadFilter()
    private var vocalBp = BiquadFilter()

    private var hopCount = 0
    private var prevHopCount = 0
    private var sumTotalSq: Double = 0
    private var sumSubSq: Double = 0
    private var sumKickSq: Double = 0
    private var prevSumKickSq: Double = 0
    private var sumSnareSq: Double = 0
    private var sumVocalSq: Double = 0

    private var prevKickLog: Float = 0
    private var prev2KickLog: Float = 0
    private var prevSnareLog: Float = 0
    private var prev2SnareLog: Float = 0
    private var prevVocalLog: Float = 0

    private var kickSlow: Float = 0
    private var snareSlow: Float = 0
    private var kickMean: Float = 0.02
    private var kickDev: Float = 0.02
    private var kickPeakRef: Float = 0.35
    private var snareMean: Float = 0.02
    private var snareDev: Float = 0.02
    private var snarePeakRef: Float = 0.30

    private var pendingKind = 0 // 0 = none, 1 = kick, 2 = snare
    private var pendingNovelty: Float = 0
    private var pendingStrength: Float = 0
    private var pendingMediaSec: Double = 0
    private var pendingWaitHops = 0
    private var cooldownHops = 0
    private var lastBeatWasKick = true

    private var sustainedSubEnv: Float = 0
    private var subPeak: Float = 0.12
    private var bassEmitCounter = 0

    private let subAttackAlpha: Float
    private let subReleaseAlpha: Float
    private let subPeakDecay: Float
    private let kickSlowAlpha: Float
    private let snareSlowAlpha: Float
    private let statsAlpha: Float
    private let peakRefDecay: Float

    init(rate: Float) {
        let clamped = max(8_000, rate)
        self.rate = clamped
        self.hopSamples = max(80, Int(clamped / Self.hopRateHz))
        subAttackAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.095))
        subReleaseAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.110))
        subPeakDecay = expf(-1 / (Self.hopRateHz * 2.5))
        kickSlowAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.11))
        snareSlowAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.09))
        statsAlpha = 1 - expf(-1 / (Self.hopRateHz * 1.5))
        peakRefDecay = expf(-1 / (Self.hopRateHz * 2.2))

        subLp1.configureLowPass(sampleRate: clamped, freqHz: 85, q: 0.7071)
        subLp2.configureLowPass(sampleRate: clamped, freqHz: 85, q: 0.7071)
        kickHp.configureHighPass(sampleRate: clamped, freqHz: 45, q: 0.7071)
        kickLp.configureLowPass(sampleRate: clamped, freqHz: 125, q: 0.7071)
        snareBp.configureBandPass(sampleRate: clamped, freqHz: min(2_300, clamped * 0.35), q: 0.90)
        vocalBp.configureBandPass(sampleRate: clamped, freqHz: 850, q: 0.70)
    }

    mutating func reset() {
        subLp1.reset()
        subLp2.reset()
        kickHp.reset()
        kickLp.reset()
        snareBp.reset()
        vocalBp.reset()
        hopCount = 0
        prevHopCount = 0
        sumTotalSq = 0
        sumSubSq = 0
        sumKickSq = 0
        prevSumKickSq = 0
        sumSnareSq = 0
        sumVocalSq = 0
        prevKickLog = 0
        prev2KickLog = 0
        prevSnareLog = 0
        prev2SnareLog = 0
        prevVocalLog = 0
        kickSlow = 0
        snareSlow = 0
        kickMean = 0.02
        kickDev = 0.02
        kickPeakRef = 0.35
        snareMean = 0.02
        snareDev = 0.02
        snarePeakRef = 0.30
        pendingKind = 0
        pendingNovelty = 0
        pendingStrength = 0
        pendingMediaSec = 0
        pendingWaitHops = 0
        cooldownHops = 0
        lastBeatWasKick = true
        sustainedSubEnv = 0
        subPeak = 0.12
        bassEmitCounter = 0
    }

    mutating func analyze(
        _ list: UnsafeMutablePointer<AudioBufferList>,
        frames: Int,
        bufferStartSec: Double,
        mode: HapticMode,
        sensitivity: Float,
        onBeat: (Double, Float, Float, Bool) -> Void,
        onBass: (Double, Float) -> Void
    ) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard let first = buffers.first, first.mNumberChannels > 0, let raw = first.mData else { return }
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
        guard available > 0 else { return }

        let sens = min(1, max(0.1, sensitivity))
        for frameIndex in 0..<available {
            let mono: Float
            if count >= 2 {
                let base = frameIndex * count
                mono = (samples[base] + samples[base + 1]) * 0.5
            } else if let secondSamples {
                mono = (samples[frameIndex] + secondSamples[frameIndex]) * 0.5
            } else {
                mono = samples[frameIndex]
            }

            let sub = subLp2.process(subLp1.process(mono))
            let kick = kickLp.process(kickHp.process(mono))
            let snare = snareBp.process(mono)
            let vocal = vocalBp.process(mono)

            sumTotalSq += Double(mono * mono)
            sumSubSq += Double(sub * sub)
            sumKickSq += Double(kick * kick)
            sumSnareSq += Double(snare * snare)
            sumVocalSq += Double(vocal * vocal)
            hopCount += 1

            if hopCount >= hopSamples {
                let hopMediaSec = bufferStartSec + Double(frameIndex) / Double(rate)
                processHop(mediaSec: hopMediaSec, mode: mode, sens: sens, onBeat: onBeat, onBass: onBass)
                prevSumKickSq = sumKickSq
                prevHopCount = hopCount
                sumTotalSq = 0
                sumSubSq = 0
                sumKickSq = 0
                sumSnareSq = 0
                sumVocalSq = 0
                hopCount = 0
            }
        }
    }

    private mutating func processHop(
        mediaSec: Double,
        mode: HapticMode,
        sens: Float,
        onBeat: (Double, Float, Float, Bool) -> Void,
        onBass: (Double, Float) -> Void
    ) {
        let invN = 1.0 / Double(hopCount)
        let totalRms = sqrtf(Float(sumTotalSq * invN))
        let subRms = sqrtf(Float(sumSubSq * invN))
        let kickRms = sqrtf(Float((sumKickSq + prevSumKickSq) / Double(hopCount + prevHopCount)))
        let snareRms = sqrtf(Float(sumSnareSq * invN))
        let vocalRms = sqrtf(Float(sumVocalSq * invN))

        let kickLog = logf(1 + 35 * kickRms)
        let snareLog = logf(1 + 35 * snareRms)
        let vocalLog = logf(1 + 30 * vocalRms)

        let kickRise: Float = kickLog > prevKickLog ? kickLog - min(prevKickLog, prev2KickLog) : 0
        let snareRise: Float = snareLog > prevSnareLog ? snareLog - min(prevSnareLog, prev2SnareLog) : 0
        let vocalRise = max(0, vocalLog - prevVocalLog)

        let kickLift = max(0, kickLog - kickSlow)
        let snareLift = max(0, snareLog - snareSlow)

        let kickNoveltyRaw = min(kickRise, kickLift)
        let snareNoveltyRaw = min(snareRise, snareLift)

        prev2KickLog = prevKickLog
        prevKickLog = kickLog
        prev2SnareLog = prevSnareLog
        prevSnareLog = snareLog
        prevVocalLog = vocalLog
        kickSlow += (kickLog - kickSlow) * kickSlowAlpha
        snareSlow += (snareLog - snareSlow) * snareSlowAlpha

        let kickNovelty: Float = (totalRms < 0.022 || kickRms < 0.032 || kickRms < vocalRms * 0.42) ? 0 : kickNoveltyRaw
        let snareNovelty: Float = (
            totalRms < 0.022 ||
                snareRms < 0.022 ||
                vocalRms > snareRms * 2.5 ||
                (vocalRms > snareRms * 1.9 && vocalRise >= snareRise * 0.55)
        ) ? 0 : snareNoveltyRaw

        kickMean += (kickNovelty - kickMean) * statsAlpha
        kickDev += (abs(kickNovelty - kickMean) - kickDev) * statsAlpha
        kickPeakRef = max(0.35, max(kickNovelty, kickPeakRef * peakRefDecay))

        snareMean += (snareNovelty - snareMean) * statsAlpha
        snareDev += (abs(snareNovelty - snareMean) - snareDev) * statsAlpha
        snarePeakRef = max(0.30, max(snareNovelty, snarePeakRef * peakRefDecay))

        let kickStatThresh = kickMean + kickDev * (2.2 - sens * 1.0) + 0.16
        let kickFloorThresh = kickPeakRef * (0.48 - sens * 0.22)
        let kickThresh = max(kickStatThresh, kickFloorThresh)

        let snareStatThresh = snareMean + snareDev * (2.4 - sens * 1.0) + 0.18
        let snareFloorThresh = snarePeakRef * (0.52 - sens * 0.24)
        let snareThresh = max(snareStatThresh, snareFloorThresh)

        if cooldownHops > 0 { cooldownHops -= 1 }

        if mode != .bass {
            let kickHit = kickNovelty > kickThresh
            let snareHit = snareNovelty > snareThresh
            let canKick = cooldownHops == 0 || (!lastBeatWasKick && cooldownHops <= 4)
            let canSnare = cooldownHops == 0

            let kickStrength: Float
            if kickHit {
                let norm = min(1.5, max(0, (kickNovelty - kickMean) / max(0.15, kickThresh)))
                kickStrength = min(1, max(0.38, 0.44 + norm * 0.42))
            } else {
                kickStrength = 0
            }

            let snareStrength: Float
            if snareHit {
                let norm = min(1.5, max(0, (snareNovelty - snareMean) / max(0.15, snareThresh)))
                snareStrength = min(0.82, max(0.28, 0.32 + norm * 0.36))
            } else {
                snareStrength = 0
            }

            if pendingKind != 0 {
                if kickHit, canKick, pendingKind == 2 || kickNovelty > pendingNovelty {
                    pendingKind = 1
                    pendingNovelty = kickNovelty
                    pendingStrength = kickStrength
                    pendingMediaSec = mediaSec
                    pendingWaitHops = 1
                } else if pendingKind == 2, snareHit, canSnare, snareNovelty > pendingNovelty {
                    pendingNovelty = snareNovelty
                    pendingStrength = snareStrength
                    pendingMediaSec = mediaSec
                    pendingWaitHops = 1
                } else {
                    pendingWaitHops -= 1
                    let currentNovelty = pendingKind == 1 ? kickNovelty : snareNovelty
                    if pendingWaitHops <= 0 || currentNovelty < pendingNovelty * 0.5 {
                        let isKick = pendingKind == 1
                        onBeat(pendingMediaSec, pendingStrength, isKick ? 0.24 : 0.76, isKick)
                        cooldownHops = isKick ? 11 : 10
                        lastBeatWasKick = isKick
                        pendingKind = 0
                    }
                }
            } else {
                if kickHit, canKick {
                    pendingKind = 1
                    pendingNovelty = kickNovelty
                    pendingStrength = kickStrength
                    pendingMediaSec = mediaSec
                    pendingWaitHops = 2
                } else if snareHit, canSnare {
                    pendingKind = 2
                    pendingNovelty = snareNovelty
                    pendingStrength = snareStrength
                    pendingMediaSec = mediaSec
                    pendingWaitHops = 2
                }
            }
        } else {
            pendingKind = 0
        }

        if mode != .beats {
            let targetSub: Float = (subRms < 0.028 || subRms < vocalRms * 0.22) ? 0 : subRms
            let envAlpha = targetSub > sustainedSubEnv ? subAttackAlpha : subReleaseAlpha
            sustainedSubEnv += (targetSub - sustainedSubEnv) * envAlpha
            subPeak = max(0.12, max(targetSub, subPeak * subPeakDecay))

            bassEmitCounter += 1
            if bassEmitCounter >= Self.bassEmitHops {
                bassEmitCounter = 0
                let norm = min(1, max(0, (sustainedSubEnv - 0.022) / max(0.08, subPeak * 0.65)))
                let bassLevel = min(1, max(0, powf(norm, 1.3) * (0.75 + 0.35 * sens)))
                onBass(mediaSec, bassLevel)
            }
        }
    }
}

final class MusicHaptics {
    static var isSupported: Bool {
        CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    private static let ringCapacity = 256

    private let queue = DispatchQueue(label: "tune.haptics", qos: .userInteractive)
    private let stateLock = NSLock()

    private var beatMediaSec = [Double](repeating: 0, count: ringCapacity)
    private var beatStrengths = [Float](repeating: 0, count: ringCapacity)
    private var beatSharpness = [Float](repeating: 0, count: ringCapacity)
    private var beatIsKick = [Bool](repeating: true, count: ringCapacity)
    private var beatHead = 0
    private var beatCount = 0

    private var bassMediaSec = [Double](repeating: 0, count: ringCapacity)
    private var bassLevels = [Float](repeating: 0, count: ringCapacity)
    private var bassHead = 0
    private var bassCount = 0

    private var activeTimebase: CMTimebase?
    private var currentBassLevel: Float = 0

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

    func publishBeatFromAudioThread(mediaTime: Double, strength: Float, sharpness: Float, isKick: Bool) {
        guard strength > 0, stateLock.try() else { return }
        let tail: Int
        if beatCount < Self.ringCapacity {
            tail = (beatHead + beatCount) % Self.ringCapacity
            beatCount += 1
        } else {
            tail = beatHead
            beatHead = (beatHead + 1) % Self.ringCapacity
        }
        beatMediaSec[tail] = mediaTime
        beatStrengths[tail] = strength
        beatSharpness[tail] = sharpness
        beatIsKick[tail] = isKick
        stateLock.unlock()
    }

    func publishBassFromAudioThread(mediaTime: Double, bassLevel: Float) {
        guard stateLock.try() else { return }
        let tail: Int
        if bassCount < Self.ringCapacity {
            tail = (bassHead + bassCount) % Self.ringCapacity
            bassCount += 1
        } else {
            tail = bassHead
            bassHead = (bassHead + 1) % Self.ringCapacity
        }
        bassMediaSec[tail] = mediaTime
        bassLevels[tail] = bassLevel
        stateLock.unlock()
    }

    func setTimebase(_ timebase: CMTimebase?) {
        queue.async { [weak self] in
            self?.activeTimebase = timebase
        }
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
        clearPendingState()
        queue.async { [weak self] in
            self?.currentBassLevel = 0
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
            currentBassLevel = 0
            silenceContinuous()
            stopEngine()
            clearPendingState()
        }
    }

    private func clearPendingState() {
        stateLock.lock()
        beatHead = 0
        beatCount = 0
        bassHead = 0
        bassCount = 0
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
        source.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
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
        guard let engine, engineRunning, let timebase = activeTimebase else { return }

        let nowCMTime = CMTimebaseGetTime(timebase)
        let audibleNow = CMTimeGetSeconds(nowCMTime)
        let rate = CMTimebaseGetRate(timebase)
        guard audibleNow.isFinite, rate > 0.01 else {
            silenceContinuous()
            return
        }

        let engineNow = engine.currentTime

        stateLock.lock()
        while beatCount > 0 {
            let mediaSec = beatMediaSec[beatHead]
            let delta = (mediaSec - audibleNow) / rate
            if delta > 0.15 { break }
            let strength = beatStrengths[beatHead]
            let sharpness = beatSharpness[beatHead]
            let isKick = beatIsKick[beatHead]
            beatHead = (beatHead + 1) % Self.ringCapacity
            beatCount -= 1
            if delta >= -0.06, mode != .bass {
                stateLock.unlock()
                let leadDelta = delta - 0.008
                let scheduleTime = leadDelta > 0.003 ? engineNow + leadDelta : CHHapticTimeImmediate
                playBeat(engine: engine, strength: strength, sharpness: sharpness, isKick: isKick, atTime: scheduleTime)
                stateLock.lock()
            }
        }

        while bassCount > 0 {
            let mediaSec = bassMediaSec[bassHead]
            if mediaSec > audibleNow + 0.02 { break }
            currentBassLevel = bassLevels[bassHead]
            bassHead = (bassHead + 1) % Self.ringCapacity
            bassCount -= 1
        }
        stateLock.unlock()

        if mode == .beats {
            silenceContinuous()
            return
        }

        if currentBassLevel > 0.18 {
            updateContinuous(engine: engine, bassLevel: currentBassLevel)
        } else {
            silenceContinuous()
        }
    }

    private func playBeat(engine: CHHapticEngine, strength: Float, sharpness: Float, isKick: Bool, atTime: TimeInterval) {
        let baseScale = isKick ? strength : strength * 0.85
        let scaled = min(1, max(0.1, baseScale * intensity))
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: scaled),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: min(1, max(0, sharpness))),
            ],
            relativeTime: 0
        )
        do {
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: atTime)
        } catch {
            engineRunning = false
        }
    }

    private func updateContinuous(engine: CHHapticEngine, bassLevel: Float) {
        if continuousPlayer == nil {
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.12),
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
            let scale: Float = mode == .combo ? 0.50 : 0.85
            let controlIntensity = min(1, max(0, bassLevel * intensity * scale))
            let controlSharpness = min(1, max(-1, bassLevel * 0.12 - 0.10))
            try player.sendParameters([
                CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: controlIntensity, relativeTime: 0),
                CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: controlSharpness, relativeTime: 0),
            ], atTime: CHHapticTimeImmediate)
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
