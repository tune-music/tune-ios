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
        case .beats: return "Точные акценты в ритм трека — бочка, рабочий барабан и грув без гула."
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

/// 100 Гц детектор ритмических атак, темпа/фазы и глубокого баса без аллокаций памяти.
struct HapticBeatAnalyzer {
    private static let hopRateHz: Float = 100
    private static let historyLen = 320
    private static let minTempoHops = 120
    private static let tempoUpdateHops = 15
    private static let bassEmitHops = 3
    private static let minLag = 34 // ~176 BPM
    private static let maxLag = 92 // ~65 BPM

    private let rate: Float
    private let hopSamples: Int

    private var subLp1 = BiquadFilter()
    private var subLp2 = BiquadFilter()
    private var kickLp = BiquadFilter()
    private var vocalBp = BiquadFilter()
    private var highHp = BiquadFilter()

    private var onsetHistory = [Float](repeating: 0, count: historyLen)
    private var historyIndex = 0
    private var historyFilled = 0
    private var hopCounter = 0

    private var hopCount = 0
    private var sumTotalSq: Double = 0
    private var sumSubSq: Double = 0
    private var sumKickSq: Double = 0
    private var sumVocalSq: Double = 0
    private var sumHighSq: Double = 0

    private var prevLowLog: Float = 0
    private var prevHighLog: Float = 0
    private var prevVocalLog: Float = 0
    private var onsetMean: Float = 0.02
    private var onsetDev: Float = 0.02

    private var beatPeriod: Float = 50
    private var beatPhase: Float = 0
    private var tempoConfidence: Float = 0
    private var recentPeakOnset: Float = 0
    private var recentLowPeak: Float = 0
    private var recentHighPeak: Float = 0
    private var cooldownHops = 0

    private var sustainedSubEnv: Float = 0
    private var subPeak: Float = 0.12
    private var bassEmitCounter = 0

    private let subAttackAlpha: Float
    private let subReleaseAlpha: Float
    private let subPeakDecay: Float
    private let statsAlpha: Float

    init(rate: Float) {
        let clamped = max(8_000, rate)
        self.rate = clamped
        self.hopSamples = max(80, Int(clamped / Self.hopRateHz))
        subAttackAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.095))
        subReleaseAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.110))
        subPeakDecay = expf(-1 / (Self.hopRateHz * 2.5))
        statsAlpha = 1 - expf(-1 / (Self.hopRateHz * 1.5))

        subLp1.configureLowPass(sampleRate: clamped, freqHz: 85, q: 0.7071)
        subLp2.configureLowPass(sampleRate: clamped, freqHz: 85, q: 0.7071)
        kickLp.configureLowPass(sampleRate: clamped, freqHz: 110, q: 0.7071)
        vocalBp.configureBandPass(sampleRate: clamped, freqHz: 950, q: 0.65)
        highHp.configureHighPass(sampleRate: clamped, freqHz: min(2_800, clamped * 0.35), q: 0.7071)
    }

    mutating func reset() {
        subLp1.reset()
        subLp2.reset()
        kickLp.reset()
        vocalBp.reset()
        highHp.reset()
        for i in onsetHistory.indices { onsetHistory[i] = 0 }
        historyIndex = 0
        historyFilled = 0
        hopCounter = 0
        hopCount = 0
        sumTotalSq = 0
        sumSubSq = 0
        sumKickSq = 0
        sumVocalSq = 0
        sumHighSq = 0
        prevLowLog = 0
        prevHighLog = 0
        prevVocalLog = 0
        onsetMean = 0.02
        onsetDev = 0.02
        beatPeriod = 50
        beatPhase = 0
        tempoConfidence = 0
        recentPeakOnset = 0
        recentLowPeak = 0
        recentHighPeak = 0
        cooldownHops = 0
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
            let kick = kickLp.process(mono)
            let vocal = vocalBp.process(mono)
            let high = highHp.process(mono)

            sumTotalSq += Double(mono * mono)
            sumSubSq += Double(sub * sub)
            sumKickSq += Double(kick * kick)
            sumVocalSq += Double(vocal * vocal)
            sumHighSq += Double(high * high)
            hopCount += 1

            if hopCount >= hopSamples {
                let hopMediaSec = bufferStartSec + Double(frameIndex) / Double(rate)
                processHop(mediaSec: hopMediaSec, mode: mode, sens: sens, onBeat: onBeat, onBass: onBass)
                sumTotalSq = 0
                sumSubSq = 0
                sumKickSq = 0
                sumVocalSq = 0
                sumHighSq = 0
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
        let kickRms = sqrtf(Float(sumKickSq * invN))
        let vocalRms = sqrtf(Float(sumVocalSq * invN))
        let highRms = sqrtf(Float(sumHighSq * invN))

        let lowLog = logf(1 + 40 * kickRms)
        let highLog = logf(1 + 35 * highRms)
        let vocalLog = logf(1 + 30 * vocalRms)

        let lowFlux = max(0, lowLog - prevLowLog)
        let highFlux = max(0, highLog - prevHighLog)
        let vocalFlux = max(0, vocalLog - prevVocalLog)

        prevLowLog = lowLog
        prevHighLog = highLog
        prevVocalLog = vocalLog

        let vocalDominance = vocalRms / max(0.012, kickRms * 1.4 + highRms * 1.6 + vocalRms)
        var vocalGate = min(1, max(0.15, 1.30 - vocalDominance * 1.15))
        if vocalFlux > lowFlux * 1.1, vocalFlux > highFlux * 1.1, vocalDominance > 0.52 {
            vocalGate *= 0.15
        }

        let percussiveOnset: Float = totalRms < 0.015 ? 0 : (lowFlux * 1.45 + highFlux * 0.95) * vocalGate

        onsetMean += (percussiveOnset - onsetMean) * statsAlpha
        let devSample = abs(percussiveOnset - onsetMean)
        onsetDev += (devSample - onsetDev) * statsAlpha
        let adaptiveThreshold = onsetMean + onsetDev * (1.85 - sens * 0.85) + 0.035

        onsetHistory[historyIndex] = percussiveOnset
        historyIndex = (historyIndex + 1) % Self.historyLen
        if historyFilled < Self.historyLen { historyFilled += 1 }
        hopCounter += 1

        if hopCounter % Self.tempoUpdateHops == 0, historyFilled >= Self.minTempoHops {
            updateTempoEstimate()
        }

        if cooldownHops > 0 { cooldownHops -= 1 }
        if percussiveOnset > recentPeakOnset { recentPeakOnset = percussiveOnset }
        if lowFlux * vocalGate > recentLowPeak { recentLowPeak = lowFlux * vocalGate }
        if highFlux * vocalGate > recentHighPeak { recentHighPeak = highFlux * vocalGate }

        let isPeak = percussiveOnset > adaptiveThreshold && totalRms > 0.022
        beatPhase += 1 / beatPeriod

        if isPeak {
            let nearestBeat = beatPhase.rounded()
            let err = beatPhase - nearestBeat
            if tempoConfidence >= 0.25 {
                if abs(err) < 0.24 {
                    beatPhase -= err * 0.30
                }
            } else {
                beatPhase = 0
            }
        }

        var beatFired = false
        if mode != .bass, totalRms > 0.022 {
            if beatPhase >= 1 {
                beatPhase -= 1
                let shouldFire = tempoConfidence >= 0.25 && (
                    recentPeakOnset > adaptiveThreshold * 0.40 ||
                        (tempoConfidence > 0.52 && (kickRms + highRms) > 0.032 && vocalDominance < 0.72)
                )
                if shouldFire, cooldownHops == 0 {
                    let isKick = recentLowPeak >= recentHighPeak * 1.10
                    let norm = min(1.5, max(0, (recentPeakOnset - onsetMean) / max(0.05, adaptiveThreshold)))
                    let baseStrength = isKick
                        ? min(1, max(0.35, 0.42 + norm * 0.45))
                        : min(0.85, max(0.28, 0.32 + norm * 0.38))
                    onBeat(mediaSec, baseStrength, isKick ? 0.24 : 0.76, isKick)
                    cooldownHops = 12
                    beatFired = true
                }
                recentPeakOnset = 0
                recentLowPeak = 0
                recentHighPeak = 0
            } else if tempoConfidence >= 0.25,
                      cooldownHops == 0,
                      beatPhase >= 0.24, beatPhase <= 0.76,
                      percussiveOnset > adaptiveThreshold * (1.75 - sens * 0.60),
                      vocalDominance < 0.65 {
                let isKick = lowFlux >= highFlux * 1.15
                let norm = min(1.4, max(0, (percussiveOnset - onsetMean) / max(0.05, adaptiveThreshold)))
                let strength = min(0.80, max(0.22, (0.30 + norm * 0.38) * 0.75))
                onBeat(mediaSec, strength, isKick ? 0.26 : 0.78, isKick)
                cooldownHops = 14
                beatFired = true
            } else if tempoConfidence < 0.25,
                      cooldownHops == 0,
                      percussiveOnset > adaptiveThreshold * (1.45 - sens * 0.45),
                      vocalDominance < 0.65 {
                let isKick = lowFlux >= highFlux * 1.10
                let norm = min(1.5, max(0, (percussiveOnset - onsetMean) / max(0.05, adaptiveThreshold)))
                let strength = min(0.95, max(0.28, 0.36 + norm * 0.42))
                onBeat(mediaSec, strength, isKick ? 0.24 : 0.76, isKick)
                cooldownHops = 16
                beatFired = true
                recentPeakOnset = 0
                recentLowPeak = 0
                recentHighPeak = 0
            }
        } else if beatPhase >= 1 {
            beatPhase -= 1
            recentPeakOnset = 0
            recentLowPeak = 0
            recentHighPeak = 0
        }

        if beatFired {
            recentPeakOnset = 0
            recentLowPeak = 0
            recentHighPeak = 0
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

    private mutating func updateTempoEstimate() {
        let len = historyFilled
        guard len >= Self.minTempoHops else { return }
        var energy: Float = 0
        for i in 0..<len {
            let v = onsetHistory[i]
            energy += v * v
        }
        if energy < 0.01 {
            tempoConfidence *= 0.85
            return
        }

        var bestLag = 50
        var bestScore: Float = 0
        var sumScores: Float = 0
        var lagCount = 0

        for lag in Self.minLag...Self.maxLag {
            if lag >= len - 8 { break }
            var ac: Float = 0
            let samples = len - lag
            for i in 0..<samples {
                let idxA = (historyIndex - 1 - i + Self.historyLen) % Self.historyLen
                let idxB = (historyIndex - 1 - i - lag + Self.historyLen) % Self.historyLen
                ac += onsetHistory[idxA] * onsetHistory[idxB]
            }
            let normAc = ac / Float(max(1, samples))
            let diff = (Float(lag) - 52) / 24
            let prior = expf(-0.5 * diff * diff)
            let score = normAc * prior
            sumScores += score
            lagCount += 1
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }

        guard lagCount > 0, sumScores > 1e-6 else {
            tempoConfidence *= 0.85
            return
        }
        let avgScore = sumScores / Float(lagCount)
        let rawConf = min(1, max(0, (bestScore / max(1e-6, avgScore) - 1.25) / 1.6))
        tempoConfidence += (rawConf - tempoConfidence) * 0.35
        if tempoConfidence > 0.25 {
            beatPeriod += (Float(bestLag) - beatPeriod) * 0.18
            beatPeriod = min(Float(Self.maxLag), max(Float(Self.minLag), beatPeriod))
        }
    }
}

final class MusicHaptics {
    static var isSupported: Bool {
        CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    private static let ringCapacity = 32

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
        source.schedule(deadline: .now(), repeating: .milliseconds(15), leeway: .milliseconds(3))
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
            if delta > 0.35 { break }
            let strength = beatStrengths[beatHead]
            let sharpness = beatSharpness[beatHead]
            let isKick = beatIsKick[beatHead]
            beatHead = (beatHead + 1) % Self.ringCapacity
            beatCount -= 1
            if delta >= -0.06, mode != .bass {
                stateLock.unlock()
                let scheduleTime = delta > 0.005 ? engineNow + delta : CHHapticTimeImmediate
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
