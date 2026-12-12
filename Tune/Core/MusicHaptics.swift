import AVFoundation
import CoreHaptics
import CoreMedia

enum HapticMode: Int, CaseIterable, Identifiable {
    case full = 3
    case combo = 0
    case beats = 1
    case bass = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .full: return "Весь трек"
        case .combo: return "Ритм и бас"
        case .beats: return "Только ритм"
        case .bass: return "Глубокий бас"
        }
    }

    var description: String {
        switch self {
        case .full: return "Полная динамика трека: вокал, инструменты, бас и ударные с передачей тембра и акцентов."
        case .combo: return "Живая тактильная текстура ударных с акцентами и плавная волна глубокого баса."
        case .beats: return "Плавная тактильная текстура барабанов с чёткими акцентами без реакции на вокал и гитары."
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

/// 100 Гц 23-полосный причинный HPSS + Log-SuperFlux детектор ударности с непрерывной текстурой и контуром баса без аллокаций памяти.
struct HapticBeatAnalyzer {
    private static let hopRateHz: Float = 100
    private static let textureEmitHops = 2
    private static let hWin = 13
    private static let fftSize = 1_024
    private static let fftMask = fftSize - 1
    private static let fftHalf = fftSize / 2
    private static let fftLog2 = 10
    private static let onsetHistoryLen = 300
    private static let minTempoHops = 120
    private static let tempoUpdateHops = 25
    private static let minLag = 32
    private static let maxLag = 95
    private static let numBands = 23
    private static let bandEdges: [Float] = [
        40, 75, 110, 145,
        215, 300,
        400, 520, 660, 820, 1_020, 1_250, 1_500,
        1_850, 2_250, 2_750, 3_350, 4_050, 4_900, 5_900, 7_100, 8_500,
        10_000, 11_800,
    ]

    private let rate: Float
    private let hopSamples: Int
    private let fftCenterOffsetSec: Double

    private var subLp1 = BiquadFilter()
    private var subLp2 = BiquadFilter()
    private var vocalBp = BiquadFilter()

    private var fftRing = [Float](repeating: 0, count: fftSize)
    private var fftRingPos = 0
    private let hannWindow: [Float]
    private let bitRev: [Int]
    private let cosTable: [Float]
    private let sinTable: [Float]
    private var fftRe = [Float](repeating: 0, count: fftSize)
    private var fftIm = [Float](repeating: 0, count: fftSize)

    private let bandLo: [Int]
    private let bandHi: [Int]
    private let bandSharpTable: [Float]
    private let bandPitchWeight: [Float]
    private var bandRms = [Float](repeating: 0, count: numBands)
    private var bandLog = [Float](repeating: 0, count: numBands)
    private var fullPrevLog = [Float](repeating: 0, count: numBands)
    private var prevBandLog1 = [Float](repeating: 0, count: numBands)
    private var prevBandLog2 = [Float](repeating: 0, count: numBands)
    private var bandHist = [Float](repeating: 0, count: numBands * hWin)
    private var bandMed = [Float](repeating: 0, count: numBands)
    private var medianScratch = [Float](repeating: 0, count: hWin)
    private var bandHistIdx = 0
    private var bandHistFilled = 0
    private var bandFlux = [Float](repeating: 0, count: numBands)

    private var onsetHistory = [Float](repeating: 0, count: onsetHistoryLen)
    private var historyIndex = 0
    private var historyFilled = 0
    private var hopCounter = 0

    private var hopCount = 0
    private var sumTotalSq: Double = 0
    private var sumSubSq: Double = 0
    private var sumVocalSq: Double = 0

    private var kickMean: Float = 0.015
    private var kickDev: Float = 0.015
    private var kickPeakRef: Float = 0.28
    private var snareMean: Float = 0.010
    private var snareDev: Float = 0.010
    private var snarePeakRef: Float = 0.14

    private var beatPeriod: Float = 50
    private var beatPhase: Float = 0
    private var tempoConfidence: Float = 0

    private var pendingKind = 0 // 0 = none, 1 = kick, 2 = snare
    private var pendingScore: Float = 0
    private var pendingStrength: Float = 0
    private var pendingMediaSec: Double = 0
    private var pendingWaitHops = 0
    private var cooldownHops = 0
    private var lastBeatWasKick = true

    private var sustainedSubEnv: Float = 0
    private var subPeak: Float = 0.12
    private var kickTexEnv: Float = 0
    private var snareTexEnv: Float = 0
    private var shimmerTexEnv: Float = 0
    private var recentDrumHops = 0
    private var shimmerGrooveHops = 0
    private var texPeakRef: Float = 0.30
    private var texSharpSmooth: Float = 0.22
    private var fullFastEnv: Float = 0
    private var fullMedEnv: Float = 0
    private var fullLongRms: Float = 0.12
    private var fullPeakRms: Float = 0.18
    private var fullLevelSmooth: Float = 0
    private var fullSharpSmooth: Float = 0.30
    private var fullSharpMean: Float = 0.35
    private var fullSharpDev: Float = 0.10
    private var textureEmitCounter = 0

    private let subAttackAlpha: Float
    private let subReleaseAlpha: Float
    private let subPeakDecay: Float
    private let kickTexDecay: Float
    private let snareTexDecay: Float
    private let shimmerDecay: Float
    private let texPeakDecay: Float
    private let texSharpAlpha: Float
    private let fullFastAttack: Float
    private let fullFastRelease: Float
    private let fullMedAlpha: Float
    private let fullLongAlpha: Float
    private let fullPeakDecay: Float
    private let fullOutAttack: Float
    private let fullOutRelease: Float
    private let fullSharpAlpha: Float
    private let fullSharpStatsAlpha: Float
    private let statsAlpha: Float
    private let peakRefDecay: Float

    init(rate: Float) {
        let clamped = max(8_000, rate)
        self.rate = clamped
        self.hopSamples = max(80, Int(clamped / Self.hopRateHz))
        self.fftCenterOffsetSec = Double(Self.fftSize / 2) / Double(clamped)

        subAttackAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.095))
        subReleaseAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.110))
        subPeakDecay = expf(-1 / (Self.hopRateHz * 2.5))
        kickTexDecay = expf(-1 / (Self.hopRateHz * 0.080))
        snareTexDecay = expf(-1 / (Self.hopRateHz * 0.055))
        shimmerDecay = expf(-1 / (Self.hopRateHz * 0.032))
        texPeakDecay = expf(-1 / (Self.hopRateHz * 2.4))
        texSharpAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.024))
        fullFastAttack = 1 - expf(-1 / (Self.hopRateHz * 0.015))
        fullFastRelease = 1 - expf(-1 / (Self.hopRateHz * 0.065))
        fullMedAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.35))
        fullLongAlpha = 1 - expf(-1 / (Self.hopRateHz * 3.5))
        fullPeakDecay = expf(-1 / (Self.hopRateHz * 4.0))
        fullOutAttack = 1 - expf(-1 / (Self.hopRateHz * 0.016))
        fullOutRelease = 1 - expf(-1 / (Self.hopRateHz * 0.065))
        fullSharpAlpha = 1 - expf(-1 / (Self.hopRateHz * 0.014))
        fullSharpStatsAlpha = 1 - expf(-1 / (Self.hopRateHz * 3.0))
        statsAlpha = 1 - expf(-1 / (Self.hopRateHz * 1.5))
        peakRefDecay = expf(-1 / (Self.hopRateHz * 2.6))

        var hann = [Float](repeating: 0, count: Self.fftSize)
        var rev = [Int](repeating: 0, count: Self.fftSize)
        for i in 0..<Self.fftSize {
            hann[i] = Float(0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / Double(Self.fftSize))))
            var r = 0
            var x = i
            for _ in 0..<Self.fftLog2 {
                r = (r << 1) | (x & 1)
                x >>= 1
            }
            rev[i] = r
        }
        self.hannWindow = hann
        self.bitRev = rev

        var cosT = [Float](repeating: 0, count: Self.fftHalf)
        var sinT = [Float](repeating: 0, count: Self.fftHalf)
        for k in 0..<Self.fftHalf {
            let angle = -2.0 * Double.pi * Double(k) / Double(Self.fftSize)
            cosT[k] = Float(cos(angle))
            sinT[k] = Float(sin(angle))
        }
        self.cosTable = cosT
        self.sinTable = sinT

        let binHz = clamped / Float(Self.fftSize)
        var loArr = [Int](repeating: 1, count: Self.numBands)
        var hiArr = [Int](repeating: 1, count: Self.numBands)
        var sharpArr = [Float](repeating: 0.3, count: Self.numBands)
        var weightArr = [Float](repeating: 1, count: Self.numBands)
        for b in 0..<Self.numBands {
            let lo = (Self.fftHalf - 1) > 1 ? min(Self.fftHalf - 1, max(1, Int((Self.bandEdges[b] / binHz).rounded()))) : 1
            let hi = max(lo, min(Self.fftHalf - 1, max(1, Int((Self.bandEdges[b + 1] / binHz).rounded()) - 1)))
            loArr[b] = lo
            hiArr[b] = hi
            let u = Float(b) / Float(Self.numBands - 1)
            sharpArr[b] = 0.02 + 0.96 * powf(u, 0.82)
            // Компенсируем спад спектра 1/f, чтобы вокал и мелодия не тонули в басу, не отдавая приоритет шипению ВЧ.
            weightArr[b] = b <= 20 ? (0.55 + 1.15 * powf(u, 0.65)) : 0.75
        }
        self.bandLo = loArr
        self.bandHi = hiArr
        self.bandSharpTable = sharpArr
        self.bandPitchWeight = weightArr

        subLp1.configureLowPass(sampleRate: clamped, freqHz: 85, q: 0.7071)
        subLp2.configureLowPass(sampleRate: clamped, freqHz: 85, q: 0.7071)
        vocalBp.configureBandPass(sampleRate: clamped, freqHz: 850, q: 0.70)
    }

    mutating func reset() {
        subLp1.reset()
        subLp2.reset()
        vocalBp.reset()
        for i in fftRing.indices { fftRing[i] = 0 }
        fftRingPos = 0
        for i in 0..<Self.numBands {
            prevBandLog1[i] = 0
            prevBandLog2[i] = 0
            bandMed[i] = 0
            fullPrevLog[i] = 0
        }
        for i in bandHist.indices { bandHist[i] = 0 }
        for i in medianScratch.indices { medianScratch[i] = 0 }
        bandHistIdx = 0
        bandHistFilled = 0
        for i in onsetHistory.indices { onsetHistory[i] = 0 }
        historyIndex = 0
        historyFilled = 0
        hopCounter = 0
        hopCount = 0
        sumTotalSq = 0
        sumSubSq = 0
        sumVocalSq = 0
        kickMean = 0.015
        kickDev = 0.015
        kickPeakRef = 0.28
        snareMean = 0.010
        snareDev = 0.010
        snarePeakRef = 0.14
        beatPeriod = 50
        beatPhase = 0
        tempoConfidence = 0
        pendingKind = 0
        pendingScore = 0
        pendingStrength = 0
        pendingMediaSec = 0
        pendingWaitHops = 0
        cooldownHops = 0
        lastBeatWasKick = true
        sustainedSubEnv = 0
        subPeak = 0.12
        kickTexEnv = 0
        snareTexEnv = 0
        shimmerTexEnv = 0
        recentDrumHops = 0
        shimmerGrooveHops = 0
        texPeakRef = 0.30
        texSharpSmooth = 0.22
        fullFastEnv = 0
        fullMedEnv = 0
        fullLongRms = 0.12
        fullPeakRms = 0.18
        fullLevelSmooth = 0
        fullSharpSmooth = 0.30
        fullSharpMean = 0.35
        fullSharpDev = 0.10
        textureEmitCounter = 0
    }

    mutating func analyze(
        _ list: UnsafeMutablePointer<AudioBufferList>,
        frames: Int,
        bufferStartSec: Double,
        mode: HapticMode,
        sensitivity: Float,
        onBeat: (Double, Float, Float, Bool) -> Void,
        onTexture: (Double, Float, Float) -> Void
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

            fftRing[fftRingPos] = mono
            fftRingPos = (fftRingPos + 1) & Self.fftMask

            let sub = subLp2.process(subLp1.process(mono))
            let vocal = vocalBp.process(mono)

            sumTotalSq += Double(mono * mono)
            sumSubSq += Double(sub * sub)
            sumVocalSq += Double(vocal * vocal)
            hopCount += 1

            if hopCount >= hopSamples {
                let hopMediaSec = bufferStartSec + Double(frameIndex) / Double(rate)
                processHop(mediaSec: hopMediaSec, mode: mode, sens: sens, onBeat: onBeat, onTexture: onTexture)
                sumTotalSq = 0
                sumSubSq = 0
                sumVocalSq = 0
                hopCount = 0
            }
        }
    }

    private mutating func computeFft() {
        for i in 0..<Self.fftSize {
            let srcIdx = (fftRingPos + i) & Self.fftMask
            let rev = bitRev[i]
            fftRe[rev] = fftRing[srcIdx] * hannWindow[i]
            fftIm[rev] = 0
        }
        var size = 2
        while size <= Self.fftSize {
            let half = size >> 1
            let step = Self.fftSize / size
            var start = 0
            while start < Self.fftSize {
                for k in 0..<half {
                    let twIdx = k * step
                    let wr = cosTable[twIdx]
                    let wi = sinTable[twIdx]
                    let idx1 = start + k
                    let idx2 = idx1 + half
                    let ur = fftRe[idx1]
                    let ui = fftIm[idx1]
                    let vr = fftRe[idx2]
                    let vi = fftIm[idx2]
                    let tr = wr * vr - wi * vi
                    let ti = wr * vi + wi * vr
                    fftRe[idx1] = ur + tr
                    fftIm[idx1] = ui + ti
                    fftRe[idx2] = ur - tr
                    fftIm[idx2] = ui - ti
                }
                start += size
            }
            size <<= 1
        }
    }

    private mutating func processHop(
        mediaSec: Double,
        mode: HapticMode,
        sens: Float,
        onBeat: (Double, Float, Float, Bool) -> Void,
        onTexture: (Double, Float, Float) -> Void
    ) {
        let invN = 1.0 / Double(hopCount)
        let totalRms = sqrtf(Float(sumTotalSq * invN))
        let subRms = sqrtf(Float(sumSubSq * invN))
        let vocalBpRms = sqrtf(Float(sumVocalSq * invN))
        let fftMediaSec = max(0, mediaSec - fftCenterOffsetSec)

        var kickNovelty: Float = 0
        var snareNovelty: Float = 0
        var shimmerFlux: Float = 0

        if mode != .bass {
            if recentDrumHops > 0 { recentDrumHops -= 1 }
            if shimmerGrooveHops > 0 { shimmerGrooveHops -= 1 }
            computeFft()

            let magScale: Float = 2 / Float(Self.fftSize)
            for b in 0..<Self.numBands {
                var sq: Float = 0
                for k in bandLo[b]...bandHi[b] {
                    let re = fftRe[k]
                    let im = fftIm[k]
                    sq += re * re + im * im
                }
                let r = sqrtf(sq) * magScale
                bandRms[b] = r
                bandLog[b] = logf(1 + 25 * r)
            }

            // Причинный HPSS: временная медиана по 130 мс окну на каждой полосе без аллокаций памяти
            let hCount = min(Self.hWin, bandHistFilled + 1)
            for b in 0..<Self.numBands {
                let base = b * Self.hWin
                bandHist[base + bandHistIdx] = bandLog[b]
                for k in 0..<hCount {
                    let v = bandHist[base + k]
                    var p = k
                    while p > 0 && medianScratch[p - 1] > v {
                        medianScratch[p] = medianScratch[p - 1]
                        p -= 1
                    }
                    medianScratch[p] = v
                }
                bandMed[b] = medianScratch[hCount >> 1]
            }
            bandHistIdx = (bandHistIdx + 1) % Self.hWin
            if bandHistFilled < Self.hWin { bandHistFilled += 1 }

            for b in 0..<Self.numBands {
                let b0 = max(0, b - 1)
                let b1 = min(Self.numBands - 1, b + 1)
                var refShort: Float = 0
                var refHarm: Float = 0
                for nb in b0...b1 {
                    let p1 = prevBandLog1[nb]
                    let p2 = prevBandLog2[nb]
                    let hm = bandMed[nb]
                    if p1 > refShort { refShort = p1 }
                    if p2 > refShort { refShort = p2 }
                    if hm > refHarm { refHarm = hm }
                }
                let cur = bandLog[b]
                let rise = max(0, cur - refShort)
                let lift = max(0, cur - refHarm * 1.03)
                bandFlux[b] = min(rise, lift)
            }

            for b in 0..<Self.numBands {
                prevBandLog2[b] = prevBandLog1[b]
                prevBandLog1[b] = bandLog[b]
            }

            var kickSq: Float = 0
            for b in 0...2 { kickSq += bandRms[b] * bandRms[b] }
            let kickRms = sqrtf(kickSq)

            var snareBodySq: Float = 0
            for b in 3...4 { snareBodySq += bandRms[b] * bandRms[b] }
            let snareBodyRms = sqrtf(snareBodySq)

            var vocalSq: Float = 0
            for b in 5...11 { vocalSq += bandRms[b] * bandRms[b] }
            let vocalRms = sqrtf(vocalSq)

            var snareSq: Float = 0
            for b in 12...20 { snareSq += bandRms[b] * bandRms[b] }
            let snareRms = sqrtf(snareSq)

            var hiHatSq: Float = 0
            for b in 21...22 { hiHatSq += bandRms[b] * bandRms[b] }
            let hiHatRms = sqrtf(hiHatSq)

            let kickFluxMax = max(bandFlux[0], max(bandFlux[1], bandFlux[2]))
            let kickFluxAvg = (bandFlux[0] + bandFlux[1] + bandFlux[2]) / 3
            let kickFlux = kickFluxMax * 0.65 + kickFluxAvg * 0.35

            var vocalFluxSum: Float = 0
            var vocalMaxFlux: Float = 0
            for b in 5...11 {
                let f = bandFlux[b]
                vocalFluxSum += f
                if f > vocalMaxFlux { vocalMaxFlux = f }
            }
            let vocalFlux = vocalFluxSum / 7

            var snareFluxSum: Float = 0
            var snareActive = 0
            var t1: Float = 0
            var t2: Float = 0
            var t3: Float = 0
            for b in 12...20 {
                let f = bandFlux[b]
                snareFluxSum += f
                if f > 0.035 { snareActive += 1 }
                if f > t1 {
                    t3 = t2
                    t2 = t1
                    t1 = f
                } else if f > t2 {
                    t3 = t2
                    t2 = f
                } else if f > t3 {
                    t3 = f
                }
            }
            let snareMeanFlux = snareFluxSum / 9
            let snareTop3 = (t1 + t2 + t3) / 3
            let snareBodyFlux = max(bandFlux[3], bandFlux[4])

            if totalRms < 0.022 ||
                kickRms < 0.035 ||
                kickRms < vocalRms * 0.38 ||
                vocalFlux > kickFlux * 0.70 ||
                (snareActive >= 6 && snareMeanFlux > kickFlux * 0.65 && kickRms < snareRms * 0.90) {
                kickNovelty = 0
            } else {
                kickNovelty = kickFlux
            }

            if totalRms < 0.022 ||
                snareRms < 0.026 ||
                (hiHatRms > snareRms * 1.25 && snareBodyRms < snareRms * 0.50) {
                snareNovelty = 0
            } else if snareActive >= 3 && snareMeanFlux > vocalFlux * 1.35 {
                let spreadFactor = min(1.30, 0.75 + (Float(snareActive) / 9) * 0.55)
                snareNovelty = (snareMeanFlux * 0.70 + snareTop3 * 0.30 + snareBodyFlux * 0.12) * spreadFactor
            } else if snareRms > vocalRms * 1.8 && vocalMaxFlux < snareTop3 * 0.35 && snareTop3 > 0.12 {
                snareNovelty = snareTop3 * 0.55
            } else {
                snareNovelty = 0
            }
            shimmerFlux = (bandFlux[21] + bandFlux[22]) * 0.5 + snareMeanFlux * 0.35

            let combinedOnset = kickNovelty + snareNovelty * 2.2
            onsetHistory[historyIndex] = combinedOnset
            historyIndex = (historyIndex + 1) % Self.onsetHistoryLen
            if historyFilled < Self.onsetHistoryLen { historyFilled += 1 }
            hopCounter += 1

            if hopCounter % Self.tempoUpdateHops == 0, historyFilled >= Self.minTempoHops {
                updateTempoEstimate()
            }

            kickMean += (kickNovelty - kickMean) * statsAlpha
            kickDev += (abs(kickNovelty - kickMean) - kickDev) * statsAlpha
            snareMean += (snareNovelty - snareMean) * statsAlpha
            snareDev += (abs(snareNovelty - snareMean) - snareDev) * statsAlpha
            if hopCounter > 2 {
                kickPeakRef = max(0.28, max(kickNovelty, kickPeakRef * peakRefDecay))
                snarePeakRef = max(0.10, max(snareNovelty, snarePeakRef * peakRefDecay))
            }

            beatPhase += 1 / beatPeriod
            if beatPhase >= 1 { beatPhase -= 1 }
            let phaseDist = min(beatPhase, 1 - beatPhase)
            let tempoMult: Float
            if tempoConfidence >= 0.30 {
                let d = phaseDist / 0.16
                let onBeat = expf(-0.5 * d * d)
                tempoMult = 1 + tempoConfidence * (0.50 - 0.78 * onBeat)
            } else {
                tempoMult = 1
            }

            let kickThresh = max(
                kickMean + kickDev * (2.3 - sens) + 0.15,
                kickPeakRef * (0.50 - sens * 0.22)
            ) * tempoMult
            let snareThresh = max(
                snareMean + snareDev * (2.4 - sens) + 0.048,
                snarePeakRef * (0.50 - sens * 0.22)
            ) * tempoMult

            if cooldownHops > 0 { cooldownHops -= 1 }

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
                let norm = min(1.5, max(0, (snareNovelty - snareMean) / max(0.05, snareThresh)))
                snareStrength = min(0.82, max(0.28, 0.32 + norm * 0.36))
            } else {
                snareStrength = 0
            }

            if pendingKind != 0 {
                if kickHit, canKick, pendingKind == 2 || kickNovelty > pendingScore {
                    pendingKind = 1
                    pendingScore = kickNovelty
                    pendingStrength = kickStrength
                    pendingMediaSec = fftMediaSec
                    pendingWaitHops = 1
                } else if pendingKind == 2, snareHit, canSnare, snareNovelty > pendingScore {
                    pendingScore = snareNovelty
                    pendingStrength = snareStrength
                    pendingMediaSec = fftMediaSec
                    pendingWaitHops = 1
                } else {
                    pendingWaitHops -= 1
                    let currentNovelty = pendingKind == 1 ? kickNovelty : snareNovelty
                    if pendingWaitHops <= 0 || currentNovelty < pendingScore * 0.5 {
                        let isKick = pendingKind == 1
                        let beatSharp: Float = mode == .full ? (isKick ? 0.10 : 0.92) : (isKick ? 0.24 : 0.76)
                        onBeat(pendingMediaSec, pendingStrength, beatSharp, isKick)
                        if recentDrumHops > 0 { shimmerGrooveHops = 140 }
                        recentDrumHops = 120
                        let err = beatPhase < 0.5 ? beatPhase : beatPhase - 1
                        var p = beatPhase - err * 0.35
                        if p < 0 { p += 1 } else if p >= 1 { p -= 1 }
                        beatPhase = p
                        cooldownHops = isKick ? 11 : 10
                        lastBeatWasKick = isKick
                        pendingKind = 0
                    }
                }
            } else {
                if kickHit, canKick {
                    pendingKind = 1
                    pendingScore = kickNovelty
                    pendingStrength = kickStrength
                    pendingMediaSec = fftMediaSec
                    pendingWaitHops = 2
                } else if snareHit, canSnare {
                    pendingKind = 2
                    pendingScore = snareNovelty
                    pendingStrength = snareStrength
                    pendingMediaSec = fftMediaSec
                    pendingWaitHops = 2
                }
            }
        } else {
            pendingKind = 0
            kickTexEnv = 0
            snareTexEnv = 0
            shimmerTexEnv = 0
            recentDrumHops = 0
            shimmerGrooveHops = 0
        }

        var percTexLevel: Float = 0
        if mode != .bass {
            kickTexEnv = max(kickTexEnv * kickTexDecay, kickNovelty * 1.10)
            snareTexEnv = max(snareTexEnv * snareTexDecay, snareNovelty * 2.15)
            let instTex = sqrtf(kickTexEnv * kickTexEnv + snareTexEnv * snareTexEnv)
            texPeakRef = max(0.30, max(instTex, texPeakRef * texPeakDecay))
            let rawNorm = min(1, max(0, instTex / max(0.28, texPeakRef * 0.82)))
            let gate = 0.14 - sens * 0.06
            percTexLevel = rawNorm <= gate ? 0 : powf((rawNorm - gate) / (1 - gate), 0.76)
            if kickTexEnv + snareTexEnv > 0.02 {
                let targetSharp = min(0.88, max(0.10, (0.14 * kickTexEnv + 0.82 * snareTexEnv) / (kickTexEnv + snareTexEnv)))
                texSharpSmooth += (targetSharp - texSharpSmooth) * texSharpAlpha
            }
            let shimmerTarget: Float = shimmerGrooveHops > 0 && totalRms >= 0.025
                ? min(0.24, shimmerFlux * 0.85)
                : 0
            shimmerTexEnv = max(shimmerTexEnv * shimmerDecay, shimmerTarget)

            if mode == .full {
                var wSumSq: Float = 0
                var salSum: Float = 0
                var salSharpNum: Float = 0
                var fluxSum: Float = 0
                var attSum: Float = 0
                var attSharpNum: Float = 0
                for b in 0..<Self.numBands {
                    let bw: Float
                    if b <= 2 { bw = 1.35 }
                    else if b <= 4 { bw = 1.05 }
                    else if b <= 11 { bw = 0.95 }
                    else if b <= 20 { bw = 0.78 }
                    else { bw = 0.45 }
                    let wr = bandRms[b] * bw
                    wSumSq += wr * wr
                    let p = bandRms[b] * bandPitchWeight[b]
                    let sal = p * p
                    salSum += sal
                    salSharpNum += sal * bandSharpTable[b]
                    let curLog = bandLog[b]
                    let d = max(0, curLog - fullPrevLog[b])
                    fullPrevLog[b] = curLog
                    fluxSum += d * bw
                    let attW = d * sqrtf(d) * bandPitchWeight[b]
                    attSum += attW
                    attSharpNum += attW * bandSharpTable[b]
                }
                let bandEnergy = sqrtf(wSumSq)
                let fastAlpha = bandEnergy > fullFastEnv ? fullFastAttack : fullFastRelease
                fullFastEnv += (bandEnergy - fullFastEnv) * fastAlpha
                fullMedEnv += (bandEnergy - fullMedEnv) * fullMedAlpha
                if bandEnergy > 0.015 {
                    fullLongRms += (bandEnergy - fullLongRms) * fullLongAlpha
                }
                fullPeakRms = max(0.10, max(bandEnergy, fullPeakRms * fullPeakDecay))
                let ref = max(0.08, fullPeakRms * 0.65 + fullLongRms * 0.35)
                let targetLevel: Float
                if bandEnergy < 0.012 {
                    targetLevel = 0
                } else {
                    let macro = powf(min(1, max(0, fullFastEnv / ref)), 0.90) * 0.40
                    let dynLift = min(1, max(0, (fullFastEnv - fullMedEnv * 0.94) / max(0.035, ref * 0.38))) * 0.46
                    let micro = min(1, max(0, fluxSum / 5.5)) * 0.56
                    targetLevel = min(1, max(0, (macro + dynLift + micro) * (0.74 + 0.36 * sens)))
                }
                let outAlpha = targetLevel > fullLevelSmooth ? fullOutAttack : fullOutRelease
                fullLevelSmooth += (targetLevel - fullLevelSmooth) * outAlpha
                if salSum > 1e-6 {
                    let bedSharp = salSharpNum / salSum
                    let rawSharp: Float
                    if attSum > 0.18 {
                        let attSharp = attSharpNum / attSum
                        let blend = min(0.62, attSum / 2.6)
                        rawSharp = bedSharp * (1 - blend) + attSharp * blend
                    } else {
                        rawSharp = bedSharp
                    }
                    if bandEnergy > 0.025 {
                        fullSharpMean += (rawSharp - fullSharpMean) * fullSharpStatsAlpha
                        fullSharpDev += (abs(rawSharp - fullSharpMean) - fullSharpDev) * fullSharpStatsAlpha
                    }
                    let delta = rawSharp - fullSharpMean
                    let normDelta = delta / max(0.055, fullSharpDev * 1.15)
                    let expanded = min(0.99, max(0.02, rawSharp + 0.44 * tanhf(normDelta)))
                    fullSharpSmooth += (expanded - fullSharpSmooth) * fullSharpAlpha
                }
            }
        }

        var bassLevel: Float = 0
        if mode != .beats {
            let targetSub: Float = (subRms < 0.028 || subRms < vocalBpRms * 0.22) ? 0 : subRms
            let envAlpha = targetSub > sustainedSubEnv ? subAttackAlpha : subReleaseAlpha
            sustainedSubEnv += (targetSub - sustainedSubEnv) * envAlpha
            subPeak = max(0.12, max(targetSub, subPeak * subPeakDecay))
            let norm = min(1, max(0, (sustainedSubEnv - 0.022) / max(0.08, subPeak * 0.65)))
            bassLevel = min(1, max(0, powf(norm, 1.3) * (0.75 + 0.35 * sens)))
        }

        textureEmitCounter += 1
        if textureEmitCounter >= Self.textureEmitHops {
            textureEmitCounter = 0
            switch mode {
            case .full:
                let lvl = max(fullLevelSmooth, percTexLevel * 0.92)
                onTexture(fftMediaSec, lvl, fullSharpSmooth)
            case .bass:
                let sharp = min(0.22, max(0.08, 0.10 + bassLevel * 0.08))
                onTexture(mediaSec, bassLevel, sharp)
            case .beats:
                let finalLevel = max(percTexLevel, shimmerTexEnv)
                let finalSharp = percTexLevel >= shimmerTexEnv ? texSharpSmooth : max(texSharpSmooth, 0.86)
                onTexture(fftMediaSec, finalLevel, finalSharp)
            case .combo:
                let bassPart = bassLevel * 0.78
                let percPart = max(percTexLevel * 0.95, shimmerTexEnv)
                let percSharp: Float = (percTexLevel * 0.95) >= shimmerTexEnv ? texSharpSmooth : 0.86
                let hi = max(bassPart, percPart)
                let lo = min(bassPart, percPart)
                let combinedLevel = min(1, max(0, hi + lo * 0.25))
                let combinedSharp: Float
                if bassPart + percPart > 0.005 {
                    combinedSharp = min(0.88, max(0.08, (bassPart * 0.10 + percPart * percSharp) / (bassPart + percPart)))
                } else {
                    combinedSharp = 0.12
                }
                onTexture(fftMediaSec, combinedLevel, combinedSharp)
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
        if energy < 0.03 {
            tempoConfidence *= 0.8
            return
        }

        var bestLag = 50
        var bestScore: Float = 0
        var sumScores: Float = 0
        var lagCount = 0

        for lag in Self.minLag...Self.maxLag {
            if lag >= len - 10 { break }
            var ac: Float = 0
            let samples = len - lag
            for i in 0..<samples {
                let idxA = (historyIndex - 1 - i + Self.onsetHistoryLen) % Self.onsetHistoryLen
                let idxB = (historyIndex - 1 - i - lag + Self.onsetHistoryLen) % Self.onsetHistoryLen
                ac += onsetHistory[idxA] * onsetHistory[idxB]
            }
            let diff = (Float(lag) - 52) / 26
            let score = (ac / Float(max(1, samples))) * expf(-0.5 * diff * diff)
            sumScores += score
            lagCount += 1
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }

        guard lagCount > 0, sumScores > 1e-6 else {
            tempoConfidence *= 0.8
            return
        }
        let avgScore = sumScores / Float(lagCount)
        let rawConf = min(1, max(0, (bestScore / max(1e-6, avgScore) - 1.35) / 1.8))
        tempoConfidence += (rawConf - tempoConfidence) * 0.35
        if tempoConfidence > 0.25 {
            beatPeriod += (Float(bestLag) - beatPeriod) * 0.22
            beatPeriod = min(Float(Self.maxLag), max(Float(Self.minLag), beatPeriod))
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

    private var texMediaSec = [Double](repeating: 0, count: ringCapacity)
    private var texLevels = [Float](repeating: 0, count: ringCapacity)
    private var texSharpness = [Float](repeating: 0, count: ringCapacity)
    private var texHead = 0
    private var texCount = 0

    private var activeTimebase: CMTimebase?
    private var currentTexLevel: Float = 0
    private var currentTexSharpness: Float = 0.20
    private var displayedTexLevel: Float = 0
    private var displayedTexSharpness: Float = 0.20
    private var beatDuckUntil: TimeInterval = 0

    private var enabled = false
    private var mode: HapticMode = .full
    private var intensity: Float = 0.65
    private var playing = false
    private var foreground = true
    private var suppressedBySystem = false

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

    func publishTextureFromAudioThread(mediaTime: Double, level: Float, sharpness: Float) {
        guard stateLock.try() else { return }
        let tail: Int
        if texCount < Self.ringCapacity {
            tail = (texHead + texCount) % Self.ringCapacity
            texCount += 1
        } else {
            tail = texHead
            texHead = (texHead + 1) % Self.ringCapacity
        }
        texMediaSec[tail] = mediaTime
        texLevels[tail] = level
        texSharpness[tail] = sharpness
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

    func setSuppressedBySystem(_ suppressed: Bool) {
        queue.async { [weak self] in
            guard let self, self.suppressedBySystem != suppressed else { return }
            self.suppressedBySystem = suppressed
            self.syncLifecycle()
        }
    }

    func flush() {
        clearPendingState()
        queue.async { [weak self] in
            self?.currentTexLevel = 0
            self?.currentTexSharpness = 0.20
            self?.displayedTexLevel = 0
            self?.displayedTexSharpness = 0.20
            self?.beatDuckUntil = 0
            self?.silenceContinuous()
        }
    }

    private func syncLifecycle() {
        let active = enabled && playing && foreground && !suppressedBySystem && Self.isSupported
        if active {
            ensureEngine()
            startTimer()
        } else {
            stopTimer()
            currentTexLevel = 0
            currentTexSharpness = 0.20
            displayedTexLevel = 0
            displayedTexSharpness = 0.20
            beatDuckUntil = 0
            silenceContinuous()
            stopEngine()
            clearPendingState()
        }
    }

    private func clearPendingState() {
        stateLock.lock()
        beatHead = 0
        beatCount = 0
        texHead = 0
        texCount = 0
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
        guard enabled, playing, foreground, !suppressedBySystem, Self.isSupported else { return }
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
                let effectiveTime = leadDelta > 0.003 ? engineNow + leadDelta : engineNow
                beatDuckUntil = max(beatDuckUntil, effectiveTime + 0.038)
                playBeat(engine: engine, strength: strength, sharpness: sharpness, isKick: isKick, atTime: scheduleTime)
                stateLock.lock()
            }
        }

        while texCount > 0 {
            let mediaSec = texMediaSec[texHead]
            if mediaSec > audibleNow + 0.02 { break }
            currentTexLevel = texLevels[texHead]
            currentTexSharpness = texSharpness[texHead]
            texHead = (texHead + 1) % Self.ringCapacity
            texCount -= 1
        }
        stateLock.unlock()

        let minTexLevel: Float
        switch mode {
        case .bass: minTexLevel = 0.18
        case .full: minTexLevel = 0.05
        case .beats, .combo: minTexLevel = 0.06
        }
        let targetLevel = currentTexLevel > minTexLevel ? currentTexLevel : 0
        let levelAlpha: Float = targetLevel > displayedTexLevel ? 0.55 : 0.32
        displayedTexLevel += (targetLevel - displayedTexLevel) * levelAlpha
        if targetLevel > 0.02 {
            let sharpAlpha: Float = mode == .full ? 0.72 : 0.45
            displayedTexSharpness += (currentTexSharpness - displayedTexSharpness) * sharpAlpha
        }
        if displayedTexLevel > 0.03 {
            let duckGain: Float = engineNow < beatDuckUntil ? 0.32 : 1.0
            updateContinuous(engine: engine, level: displayedTexLevel * duckGain, sharpness: displayedTexSharpness)
        } else {
            displayedTexLevel = 0
            silenceContinuous()
        }
    }

    private func playBeat(engine: CHHapticEngine, strength: Float, sharpness: Float, isKick: Bool, atTime: TimeInterval) {
        let baseScale = isKick ? strength : strength * 0.88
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

    private func updateContinuous(engine: CHHapticEngine, level: Float, sharpness: Float) {
        if continuousPlayer == nil {
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0),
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
            let scale: Float
            switch mode {
            case .full: scale = 0.88
            case .bass: scale = 0.85
            case .beats: scale = 0.82
            case .combo: scale = 0.84
            }
            let sharpComp: Float = mode == .full ? (1.0 + max(0, sharpness - 0.55) * 0.24) : 1.0
            let controlIntensity = min(1, max(0, level * intensity * scale * sharpComp))
            let controlSharpness = min(1, max(0, sharpness))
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
            if !enabled || !playing || !foreground || suppressedBySystem {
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
