import AVFoundation
import Combine
import MediaAccessibility
import MediaPlayer
import SwiftUI
import UIKit

/// Позиция трека отдельно от плеера: она меняется дважды в секунду, и перерисовывать
/// из-за неё нужно только полосу перемотки.
@MainActor
final class PlaybackProgress: ObservableObject {
    @Published var position: Double = 0
    @Published var duration: Double = 0
}

enum RepeatMode: String {
    case off, all, one
}

/// Одно прослушивание трека для отчёта plays. Поля те же, что шлёт официальный клиент.
private struct Listen {
    let id = UUID().uuidString.lowercased()
    let track: Track
    let context: PlayContext
    let session: String?
    let uid: String?
    let added: String
    let started = API.now()
    var played: Double = 0
    var seek = false
    var pause = false

    init(track: Track, context: PlayContext, session: String?, uid: String? = nil) {
        self.track = track
        self.context = context
        self.session = session
        self.uid = uid
        added = "\(Int.random(in: 0..<10_000_000_000_000_000))-\(Int(Date().timeIntervalSince1970) + 1)"
    }

    static func normalizedContext(_ context: PlayContext, uid: String?) -> (context: String, item: String?, playlistId: String?) {
        switch context.kind {
        case "radio": return ("radio", context.item, nil)
        case "playlist": return ("playlist", context.item, context.item)
        case "album": return ("album", context.item, nil)
        case "artist": return ("artist", context.item, nil)
        case "search": return ("search", context.item, nil)
        case "various":
            if context.name == "Мне нравится", let uid, !uid.isEmpty {
                let likesId = "\(uid):3"
                return ("playlist", likesId, likesId)
            }
            return ("other", nil, nil)
        default:
            return ("other", nil, nil)
        }
    }

    func report(position: Double, first: Bool) -> [String: Any] {
        let length = track.duration
        // Почти до конца — значит до конца: так же округляет официальный клиент.
        func snap(_ value: Double) -> Double { abs(length - value) < 0.5 ? length : value }
        func round3(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
        let norm = Self.normalizedContext(context, uid: uid)
        var play: [String: Any] = [
            "playId": id,
            "from": "tune-ios",
            "totalPlayedSeconds": first ? 0 : round3(snap(min(played, length))),
            "endPositionSeconds": first ? 0 : round3(snap(position)),
            "trackLengthSeconds": round3(length),
            "timestamp": API.now(),
            "context": norm.context,
            "contextItem": (norm.item as Any?) ?? NSNull(),
            "addTracksToPlayerTime": added,
            "fromCache": false,
            "isRestored": false,
            "audioAuto": "none",
            "audioOutputName": "Динамик",
            "audioOutputType": "Speaker",
            "trackId": track.id,
            "seek": seek,
            "pause": pause,
            "isRepeated": false,
            "isLivePlayableIndex": session != nil,
            "startTimestamp": started,
        ]
        if let playlistId = norm.playlistId { play["playlistId"] = playlistId }
        if let album = track.albumId { play["albumId"] = album }
        if let session {
            play["radioSessionId"] = session
            if let batch = track.batch { play["batchId"] = batch }
        }
        if !first { play["maxPlayerStage"] = "play" }
        return play
    }
}

/// Какой трек играет и играет ли он. Строки списков следят только за этим, а не за всем
/// плеером: буферизация, очередь и прочее их не перерисовывают.
@MainActor
final class NowPlaying: ObservableObject {
    @Published fileprivate(set) var id: String?
    @Published fileprivate(set) var playing = false
    /// Откуда играет очередь: radio, album, playlist, artist или various.
    @Published fileprivate(set) var kind = ""
    /// Что именно: номер альбома или плейлиста, а у волны — её настройки через запятую.
    @Published fileprivate(set) var item: String?
    /// Название источника: «Моя волна», имя плейлиста.
    @Published fileprivate(set) var name = ""
    /// Фирменный hex-цвет активной волны, если он есть.
    @Published fileprivate(set) var color: String? = nil

    /// Играет ли сейчас очередь из этого источника (пусть и на паузе).
    func from(_ kind: String, _ item: String) -> Bool {
        self.kind == kind && self.item == item
    }
}

@MainActor
final class Player: NSObject, ObservableObject {
    static let shared = Player()

    let now = NowPlaying()
    /// Последняя смена трека была назад по очереди: обложка выезжает с другой стороны.
    private(set) var movedBack = false
    private var bag = Set<AnyCancellable>()

    @Published private(set) var queue: [Track] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var shuffle = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var contextName = ""
    @Published var errorText: String?
    /// Таймер сна: когда музыка остановится сама.
    @Published private(set) var sleepAt: Date?
    @Published private(set) var sleepAfterTrack = false
    private var selectedVersion: TrackFiles.Version?
    @Published private(set) var audibleVersion: TrackFiles.Version?
    @Published private(set) var sound = SoundSettings.read()
    @Published private(set) var appleMusicHapticsActive = false
    @Published private(set) var appleMusicHapticsTrackAvailable: Bool? = nil
    @Published private(set) var appleMusicHapticsResolving = false
    @Published private(set) var appleMusicHapticsIsrc: String? = nil
    @Published private(set) var seekRevision: Int = 0
    private let audioEffects = AudioEffects()
    private var effectsTask: Task<Void, Never>?
    private var versionTrackID: String?
    private var versionTask: Task<Void, Never>?
    private var isrcTask: Task<Void, Never>?
    private var hapticsRefreshTask: Task<Void, Never>?
    private var resolvedIsrc: (trackId: String, isrc: String?)?
    private var systemHapticsPlaying = false
    private var systemHapticsPlayingCode: String?
    private var recheckedAvailabilityTrackId: String?
    private var systemHapticsStatusToken: (any NSCopying)?
    let progress = PlaybackProgress()
    private var sleepTask: Task<Void, Never>?

    /// Настройка «Моей волны»: характер, настроение и язык. Хранится между запусками.
    static var waveSettings: [String] {
        get { UserDefaults.standard.stringArray(forKey: "waveSettings") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "waveSettings") }
    }

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var livePosition: Double {
        let raw = av.currentTime().seconds
        return (raw.isFinite && raw >= 0) ? raw : max(0, progress.position)
    }
    var isWave: Bool { wave != nil || offlineWave != nil || context.kind == "radio" }

    private enum EndReason {
        case finished, skipped
    }

    /// Играющий проигрыватель и запасной. В запасном заранее лежит следующий трек: когда
    /// текущий кончается, они меняются местами, и музыка идёт без паузы.
    private var av = AVPlayer()
    private var spare = AVPlayer()
    private var timeObserver: Any?
    private weak var observedPlayer: AVPlayer?
    /// Плавный переход: прежний трек затихает, новый набирает громкость.
    private var fadeTask: Task<Void, Never>?
    private var fading: AVPlayer?
    /// Для этого трека плавный переход уже начат.
    private var fadedFor: String?
    private var context = PlayContext.various("")
    private var wave: String?
    private struct WaveRequest: Equatable {
        let seeds: [String]
        let name: String
        var color: String? = nil
        var id: String { seeds.joined(separator: ",") }
        @MainActor var configuredSeeds: [String] { seeds == ["user:onyourwave"] ? seeds + Player.waveSettings : seeds }
    }
    private var offlineWave: WaveRequest?
    private var startingWave: WaveRequest?
    private var waveRequestTask: Task<Void, Never>?
    /// Семена играющей волны: по ним видно волну-сет, у неё свои точки перехода.
    private var waveSeeds: [String] = []
    private var extendTask: Task<Void, Never>?
    private var advanceTask: Task<Void, Never>?
    /// Волна, что продолжит очередь после последнего трека: её треки дописаны в конец очереди,
    /// а источник сменится на волну, когда до них дойдёт очередь.
    private var continuation: (from: Int, wave: PlayContext, waveId: String, before: PlayContext)?
    private var continueTask: Task<Void, Never>?
    /// Порядок очереди до перемешивания.
    private var original: [Track]?
    /// Растёт с каждой сменой трека: ответ на устаревший запрос отбрасывается.
    private var generation = 0
    private static let tickInterval: Double = 0.15
    private var loadTask: Task<Void, Never>?
    private var preloaded: (id: String, item: AVPlayerItem, version: TrackFiles.Version?, seekedTo: Double)?
    private var preloadTask: Task<Void, Never>?
    private struct NextTrack {
        let track: Track
        let index: Int?
        var moveForward = false
    }
    private var fromPreload = false
    /// Текущий трек играет потоком: если поток не пошёл, он скачивается целиком.
    private var streamed = false
    private var itemObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var pendingSeek: Double?
    /// Счётчик незавершённых перемоток: пока он не ноль, время от плеера не принимается.
    private var seeks = 0
    private var failures = 0
    private var listen: Listen?
    private var recordedListenId: String?
    private var artwork: (id: String, art: MPMediaItemArtwork)?
    private var interrupted = false
    private var lastSave = Date.distantPast
    private var backgroundedAt: Date?
    private var itemLoadedAt: Date?
    private var watchdogTask: Task<Void, Never>?
    private var watchdogRetried = false

    private override init() {
        super.init()
        audioEffects.update(sound)
        av.defaultRate = sound.speed
        spare.defaultRate = sound.speed
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        restore()
        observe()
        remoteCommands()
        $queue.combineLatest($index, $isPlaying)
            .sink { [now] queue, index, playing in
                let id = queue.indices.contains(index) ? queue[index].id : nil
                if now.id != id { now.id = id }
                if now.playing != playing { now.playing = playing }
            }
            .store(in: &bag)
        Connectivity.shared.$online.dropFirst().sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.connectivityChanged() }
        }.store(in: &bag)
    }

    // MARK: - Запуск

    static func canPlay(_ track: Track, offline: Bool, downloaded: Bool? = nil) -> Bool {
        let isDownloaded = downloaded ?? Downloads.shared.has(track.id)
        let hasPinned = ExternalAudio.shared.pinnedFileURL(track.id) != nil
        if offline {
            return isDownloaded || hasPinned || Uncensor.shared.localAudio(track.id) != nil
        }
        return !track.unavailable || track.uncensored || track.isCatalog || isDownloaded || hasPinned ||
            Uncensor.shared.hasAudio(track.id) || (Settings.externalFallback && !track.title.isEmpty && !track.isCatalog)
    }

    /// Играет список с трека start. Недоступные треки в очередь не попадают.
    func play(_ tracks: [Track], at start: Int = 0, context: PlayContext, shuffled: Bool = false) {
        let offline = Connectivity.shared.offline || Settings.offlineMode
        func playable(_ track: Track) -> Bool {
            Self.canPlay(track, offline: offline)
        }
        guard !tracks.isEmpty else { return }
        if !shuffled {
            guard tracks.indices.contains(start) else { return }
            // Нажали на трек, что уже звучит из этого же списка: пауза и продолжение, а не заново.
            if let current, current.id == tracks[start].id, now.kind == context.kind, now.item == context.item,
               context.item != nil || now.name == context.name {
                toggle()
                return
            }
            guard playable(tracks[start]) else {
                errorText = "Этот трек недоступен"
                return
            }
        }
        var list = tracks.filter(playable)
        guard !list.isEmpty else {
            errorText = "Здесь нет доступных треков"
            return
        }
        var first = 0
        if shuffled {
            original = list
            list.shuffle()
        } else {
            original = nil
            first = tracks[..<start].filter(playable).count
        }
        endCurrent(.skipped)
        waveRequestTask?.cancel()
        waveRequestTask = nil
        startingWave = nil
        offlineWave = nil
        wave = nil
        waveSeeds = []
        continuation = nil
        shuffle = shuffled
        self.context = context
        contextName = context.name
        mark(context.kind, context.item, context.name)
        queue = list
        saveQueue()
        load(first, autoplay: true)
    }

    /// Запоминает источник очереди для отметок «играет» на карточках.
    private func mark(_ kind: String, _ item: String?, _ name: String, color: String? = nil) {
        if now.kind != kind { now.kind = kind }
        if now.item != item { now.item = item }
        if now.name != name { now.name = name }
        if now.color != color { now.color = color }
    }

    private var needsAudioTap: Bool {
        sound.needsAudioMix || ThemeManager.shared.needsAudioMeter
    }

    func audioMeter() -> (level: Double, bass: Double, live: Bool) {
        guard isPlaying && av.timeControlStatus == .playing else { return (0, 0, false) }
        return audioEffects.currentMeter()
    }

    func reactiveAudioMeter() -> (level: Double, bass: Double, beat: Double, live: Bool) {
        guard isPlaying && av.timeControlStatus == .playing else { return (0, 0, 0, false) }
        return audioEffects.currentReactiveMeter()
    }

    func refreshAudioTapIfNeeded() {
        guard needsAudioTap else { return }
        prepareEffectsForStream(notify: false)
    }

    func ynisonPlayback() -> YnisonProtocol.Playback {
        let position = progress.position.isFinite ? max(0, progress.position) : 0
        let duration = progress.duration.isFinite ? max(0, progress.duration) : 0
        let type: String
        switch context.kind {
        case "album", "playlist", "artist", "radio": type = context.kind.uppercased()
        default: type = "VARIOUS"
        }
        return YnisonProtocol.Playback(songs: queue.map(YnisonProtocol.Song.init(track:)),
                                       index: current == nil ? nil : index, entityID: context.item ?? "",
                                       entityType: type, paused: !isPlaying,
                                       position: position, duration: duration, speed: Double(sound.speed))
    }

    func applyYnison(tracks: [Track], index target: Int, position: Double, playing: Bool,
                     entity: String, entityID: String) {
        guard tracks.indices.contains(target) else { return }
        if target == index, tracks.map(\.id) == queue.map(\.id) {
            if av.currentItem == nil {
                pendingSeek = position
                progress.position = position
            } else if abs(progress.position - position) > 3 {
                seek(to: position)
            }
            if playing && !isPlaying { resume() }
            if !playing && isPlaying { pause() }
            return
        }
        endCurrent(.skipped)
        waveRequestTask?.cancel()
        waveRequestTask = nil
        startingWave = nil
        offlineWave = nil
        wave = nil
        waveSeeds = []
        continuation = nil
        original = nil
        shuffle = false
        let kind = entity.lowercased()
        let catalogSource = ["radio", "album", "playlist", "artist"].contains(kind) && !entityID.isEmpty
        context = PlayContext(kind: catalogSource ? kind : "various", item: catalogSource ? entityID : nil,
                              name: kind == "radio" && entityID == "user:onyourwave" ? "Моя волна" : "С другого устройства")
        contextName = context.name
        mark(context.kind, context.item, context.name)
        queue = tracks
        load(target, autoplay: playing, resume: position)
        saveQueue()
    }

    /// Нажатие на волну: играющая ставится на паузу и снимается с неё, другая — запускается.
    func tapWave(seeds: [String] = ["user:onyourwave"], name: String = "Моя волна", color: String? = nil) {
        if isWave, now.from("radio", seeds.joined(separator: ",")) {
            toggle()
        } else {
            playWave(seeds: seeds, name: name, color: color)
        }
    }

    func playWave(seeds: [String] = ["user:onyourwave"], name: String = "Моя волна", color: String? = nil) {
        waveRequestTask?.cancel()
        waveRequestTask = nil
        startingWave = nil
        let request = WaveRequest(seeds: seeds, name: name, color: color)
        if Connectivity.shared.offline {
            startOfflineWave(request)
            return
        }
        isBuffering = true
        startingWave = request
        let seeds = request.configuredSeeds
        waveRequestTask = Task { [weak self] in
            do {
                let started = try await API.shared.waveNew(seeds: seeds)
                guard let self, !Task.isCancelled else { return }
                guard !started.tracks.isEmpty else { throw TuneError("Волна не прислала треков") }
                self.waveRequestTask = nil
                self.startingWave = nil
                self.offlineWave = nil
                self.endCurrent(.skipped)
                self.wave = started.session
                self.waveSeeds = seeds
                self.continuation = nil
                WaveMix.shared.started()
                WaveWords.shared.reset()
                self.original = nil
                self.shuffle = false
                self.context = PlayContext(kind: "radio", item: seeds.first, name: name)
                self.contextName = name
                self.mark("radio", request.id, name, color: request.color)
                self.queue = started.tracks
                self.saveQueue()
                let session = started.session
                Task.detached(priority: .utility) {
                    try? await API.shared.waveFeedback(session: session, kind: "radioStarted", track: nil, played: nil)
                }
                self.load(0, autoplay: true)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.waveRequestTask = nil
                self.startingWave = nil
                if Connectivity.shared.offline || (error as? APIError)?.isNetwork == true {
                    self.startOfflineWave(request)
                } else {
                    self.isBuffering = false
                    self.errorText = Self.text(error)
                }
            }
        }
    }

    private func startOfflineWave(_ request: WaveRequest) {
        let tracks = Downloads.shared.tracks.shuffled()
        guard !tracks.isEmpty else {
            isBuffering = false
            errorText = "Скачайте музыку, чтобы включать волну без сети"
            return
        }
        endCurrent(.skipped)
        wave = nil
        waveSeeds = request.seeds
        offlineWave = request
        continuation = nil
        original = nil
        shuffle = false
        context = PlayContext(kind: "radio", item: request.seeds.first, name: request.name)
        contextName = request.name
        mark("radio", request.id, request.name, color: request.color)
        queue = tracks
        load(0, autoplay: true)
        saveQueue()
    }

    private func resumeOnlineWave() {
        guard let request = offlineWave, waveRequestTask == nil, !Connectivity.shared.offline else { return }
        let seeds = request.configuredSeeds
        waveRequestTask = Task { [weak self] in
            let started = try? await API.shared.waveNew(seeds: seeds)
            guard let self, !Task.isCancelled else { return }
            self.waveRequestTask = nil
            guard self.offlineWave == request, !Connectivity.shared.offline, let started else { return }
            let tracks = started.tracks.filter { $0.id != self.current?.id }
            guard !tracks.isEmpty else { return }
            self.offlineWave = nil
            self.wave = started.session
            self.waveSeeds = seeds
            let boundary = self.index + 1
            self.queue = Array(self.queue.prefix(boundary)) + tracks
            self.saveQueue()
            self.preloadNext()
            WaveWords.shared.load(queue: self.queue, from: self.index)
            Task.detached(priority: .utility) {
                try? await API.shared.waveFeedback(session: started.session, kind: "radioStarted", track: nil, played: nil)
            }
        }
    }

    private func load(_ target: Int, autoplay: Bool, resume: Double? = nil, viaFile: Bool = false) {
        guard queue.indices.contains(target) else { return }
        loadTask?.cancel()
        loadTask = nil
        advanceTask?.cancel()
        advanceTask = nil
        effectsTask?.cancel()
        effectsTask = nil
        versionTask?.cancel()
        versionTask = nil
        preloadTask?.cancel()
        preloadTask = nil
        if queue[target].id != versionTrackID {
            versionTrackID = nil
            selectedVersion = nil
        }
        let version = selectedVersion
        movedBack = target < index
        index = target
        // Дошли до дописанной волны — играет уже она; вернулись назад — снова альбом или плейлист.
        if let next = continuation {
            let source = target >= next.from ? next.wave : next.before
            if context.kind != source.kind || context.item != source.item {
                context = source
                contextName = source.name
                mark(source.kind, target >= next.from ? next.waveId : source.item, source.name)
            }
        }
        generation += 1
        let turn = generation
        let track = queue[target]
        watchdogTask?.cancel()
        watchdogTask = nil
        watchdogRetried = false
        audibleVersion = nil
        pendingSeek = nil
        isPlaying = autoplay
        isBuffering = autoplay
        progress.position = resume ?? 0
        progress.duration = track.duration
        itemObservation = nil
        itemLoadedAt = nil
        let plan = pendingFade
        pendingFade = nil
        // Трек мог уже уходить переходом раньше (вернулись к нему кнопкой «назад»): в этот раз
        // он снова перетекает в следующий.
        fadedFor = nil
        endFade()
        UserDefaults.standard.set(target, forKey: "playerIndex")

        // Следующий трек уже лежит в запасном проигрывателе: меняем их местами.
        if version == nil, !viaFile, resume == nil, let ready = preloaded, ready.id == track.id,
           spare.currentItem === ready.item, ready.item.status != .failed, spare.status != .failed,
           !needsAudioTap || ready.item.audioMix != nil {
            preloaded = nil
            audibleVersion = ready.version
            fromPreload = true
            streamed = !((ready.item.asset as? AVURLAsset)?.url.isFileURL ?? true)
            let old = av
            av = spare
            spare = old
            watch()
            let level = Self.level(for: track)
            if autoplay, let plan, old.rate > 0 {
                if plan.inStart >= 0.08 {
                    let currentAt = av.currentTime().seconds
                    if !currentAt.isFinite || abs(currentAt - plan.inStart) > 0.15 {
                        av.seek(to: CMTime(seconds: plan.inStart, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                } else if ready.seekedTo > 0 {
                    av.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                progress.position = plan.inStart
                av.volume = 0
                crossfade(from: old, plan: plan, level: level)
            } else {
                if ready.seekedTo > 0 && !mixWave {
                    av.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                old.pause()
                old.replaceCurrentItem(with: nil)
                av.volume = level
            }
            loadIsrc(for: track)
            refreshNowPlaying()
            loadArtwork(track)
            attach(ready.item, track: track, resume: nil)
            return
        }
        preloaded = nil
        spare.replaceCurrentItem(with: nil)
        av.replaceCurrentItem(with: nil)
        av.volume = Self.level(for: track)
        loadIsrc(for: track)
        refreshNowPlaying()
        loadArtwork(track)

        // Следующий трек часто запускается с заблокированным экраном: просим у системы время на запрос.
        let background = UIApplication.shared.beginBackgroundTask(withName: "tune.load")
        loadTask = Task { [weak self] in
            defer {
                if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            }
            guard let self else { return }
            do {
                let (item, audible) = try await self.makeItem(track, viaFile: viaFile, version: version)
                guard !Task.isCancelled, turn == self.generation else { return }
                self.loadTask = nil
                self.audibleVersion = audible
                self.fromPreload = false
                self.streamed = !viaFile && !((item.asset as? AVURLAsset)?.url.isFileURL ?? true)
                self.attach(item, track: track, resume: resume)
            } catch {
                guard !Task.isCancelled, turn == self.generation else { return }
                self.loadTask = nil
                self.fail(error)
            }
        }
    }

    /// Скачанный файл, кэш или поток. Версия без цензуры и зашифрованный файл сначала
    /// скачиваются целиком.
    private func makeItem(_ track: Track, viaFile: Bool = false, version: TrackFiles.Version? = nil) async throws -> (AVPlayerItem, TrackFiles.Version?) {
        if let version {
            ExternalAudio.shared.clearActive(track.id)
            let file = try await TrackFiles.versionFile(for: track, version: version, quality: Settings.streamQuality)
            return (await localAudioItem(file), version)
        }
        if let file = Uncensor.shared.localAudio(track.id) {
            ExternalAudio.shared.clearActive(track.id)
            return (await localAudioItem(file), .uncensored)
        }
        if let file = ExternalAudio.shared.pinnedFileURL(track.id) {
            if let src = ExternalAudio.shared.pinnedRecord(track.id)?.source ?? ExternalAudio.shared.savedSource(track.id) {
                ExternalAudio.shared.setActive(track.id, source: src)
            } else {
                ExternalAudio.shared.clearActive(track.id)
            }
            return (await localAudioItem(file), nil)
        }
        if ExternalAudio.shared.hasPinnedHit(track.id), !Connectivity.shared.offline, !track.isCatalog {
            if let file = TrackFiles.existing(id: "ext-\(track.id)", in: Storage.stream) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
                ExternalAudio.shared.restoreSource(track.id)
                return (await localAudioItem(file), nil)
            }
            return try await makeExternalItem(track, viaFile: viaFile)
        }
        if let file = Downloads.shared.fileURL(for: track.id) {
            if let extSrc = Downloads.shared.externalSource(for: track.id) {
                ExternalAudio.shared.setActive(track.id, source: extSrc)
            } else {
                ExternalAudio.shared.clearActive(track.id)
            }
            return (await localAudioItem(file), Downloads.shared.version(for: track.id))
        }
        if Uncensor.shared.hasAudio(track.id),
           let file = TrackFiles.existing(id: TrackFiles.Version.uncensored.cacheID(track.id, tag: Uncensor.shared.audioCacheTag(for: track.id)), in: Storage.stream) {
            ExternalAudio.shared.clearActive(track.id)
            return (await localAudioItem(file), .uncensored)
        }
        if (!Uncensor.shared.hasAudio(track.id) || Connectivity.shared.offline),
           let file = TrackFiles.existing(id: track.id, in: Storage.stream) {
            ExternalAudio.shared.clearActive(track.id)
            return (await localAudioItem(file), nil)
        }
        if Settings.externalFallback, !Uncensor.shared.hasAudio(track.id),
           let file = TrackFiles.existing(id: "ext-\(track.id)", in: Storage.stream) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            ExternalAudio.shared.restoreSource(track.id)
            return (await localAudioItem(file), nil)
        }
        guard !Connectivity.shared.offline else { throw APIError.network("") }
        if track.unavailable && !track.uncensored && !track.isCatalog && !Uncensor.shared.hasAudio(track.id) {
            guard Settings.externalFallback && !Settings.offlineMode else { throw APIError.server("Этот трек недоступен") }
            return try await makeExternalItem(track, viaFile: viaFile)
        }
        let source: TrackSource
        do {
            source = try await TrackFiles.source(for: track, quality: Settings.streamQuality)
        } catch let error as APIError {
            if case .needLogin = error { throw error }
            if Settings.externalFallback && !Settings.offlineMode && !track.isCatalog {
                return try await makeExternalItem(track, viaFile: viaFile)
            }
            throw error
        } catch {
            if Settings.externalFallback && !Settings.offlineMode && !track.isCatalog {
                return try await makeExternalItem(track, viaFile: viaFile)
            }
            throw error
        }
        ExternalAudio.shared.clearActive(track.id)
        if !source.needsFile, !viaFile, !needsAudioTap, let url = source.urls.first {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetOutOfBandMIMETypeKey": source.mime])
            let item = AVPlayerItem(asset: asset)
            item.audioTimePitchAlgorithm = sound.pitchAlgorithm
            return (item, source.version)
        }
        let cacheID = source.version == .uncensored ? source.version.cacheID(track.id, tag: Uncensor.shared.audioCacheTag(for: track.id)) : track.id
        let file = try await TrackFiles.download(id: cacheID, from: source, to: Storage.stream)
        Task.detached(priority: .utility) { TrackFiles.trimStreamCache() }
        return (await localAudioItem(file), source.version)
    }

    private func makeExternalItem(_ track: Track, viaFile: Bool) async throws -> (AVPlayerItem, TrackFiles.Version?) {
        let cacheID = "ext-\(track.id)"
        if let existing = TrackFiles.existing(id: cacheID, in: Storage.stream) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: existing.path)
            ExternalAudio.shared.restoreSource(track.id)
            return (await localAudioItem(existing), nil)
        }
        let (_, dest) = try await ExternalAudio.shared.resolveAndDownload(track) { hit in
            if hit.isHls {
                let temp = Storage.stream.appendingPathComponent(".\(UUID().uuidString).part")
                defer { try? FileManager.default.removeItem(at: temp) }
                try await ExternalAudio.shared.downloadHlsAudio(m3u8URL: hit.url, headers: hit.headers, to: temp)
                let ext = TrackFiles.format(of: temp) ?? "m4a"
                TrackFiles.remove(id: cacheID, in: Storage.stream)
                let target = Storage.stream.appendingPathComponent("\(cacheID).\(ext)")
                try FileManager.default.moveItem(at: temp, to: target)
                return target
            } else {
                let source = TrackSource(urls: [hit.url], key: nil, needsFile: true, headers: hit.headers)
                return try await TrackFiles.download(id: cacheID, from: source, to: Storage.stream)
            }
        }
        Task.detached(priority: .utility) { TrackFiles.trimStreamCache() }
        Task { _ = await ImageLoader.shared.saveEmbeddedArtwork(trackId: track.id, from: dest, alsoPinCover: track.cover) }
        return (await localAudioItem(dest), nil)
    }

    private func localAudioItem(_ url: URL) async -> AVPlayerItem {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        if needsAudioTap {
            _ = await audioEffects.install(on: item)
        }
        item.audioTimePitchAlgorithm = sound.pitchAlgorithm
        return item
    }

    /// Обновляет параметры DSP напрямую из ползунка без перерисовки экранов и записи на диск.
    func previewSound(_ settings: SoundSettings) {
        audioEffects.update(settings)
        if settings.needsAudioMix { prepareEffectsForStream() }
    }

    func updateSound(_ settings: SoundSettings) {
        let speedChanged = settings.speed != sound.speed
        let pitchChanged = settings.pitchWithSpeed != sound.pitchWithSpeed
        sound = settings
        sound.save()
        audioEffects.update(sound)
        if pitchChanged {
            av.currentItem?.audioTimePitchAlgorithm = sound.pitchAlgorithm
            spare.currentItem?.audioTimePitchAlgorithm = sound.pitchAlgorithm
        }
        if speedChanged {
            av.defaultRate = sound.speed
            spare.defaultRate = sound.speed
            if av.rate > 0 { av.rate = sound.speed }
            if spare.rate > 0 { spare.rate = sound.speed }
            refreshNowPlaying()
        }
        guard needsAudioTap else {
            effectsTask?.cancel()
            effectsTask = nil
            return
        }
        prepareEffectsForStream()
    }

    private func prepareEffectsForStream(notify: Bool = true) {
        guard effectsTask == nil, streamed, let track = current, let item = av.currentItem,
              item.audioMix == nil, !Settings.offlineMode else { return }
        let turn = generation
        if notify { Session.shared.show("Загружаем трек для эффектов") }
        effectsTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.makeItem(track, viaFile: true)
                guard !Task.isCancelled, turn == self.generation, self.needsAudioTap else { return }
                self.effectsTask = nil
                let position = self.progress.position
                self.endCurrent(.skipped)
                self.load(self.index, autoplay: self.isPlaying, resume: position, viaFile: true)
            } catch {
                guard !Task.isCancelled, turn == self.generation else { return }
                self.effectsTask = nil
                if notify { Session.shared.show("Не удалось загрузить трек для эффектов") }
            }
        }
    }

    func selectVersion(_ version: TrackFiles.Version, for track: Track) {
        guard current?.id == track.id, audibleVersion != version,
              version != .yandex || track.yandexAvailable != false else { return }
        versionTask?.cancel()
        let turn = generation
        Session.shared.show("Готовим: \(version.title)")
        versionTask = Task { [weak self] in
            do {
                _ = try await TrackFiles.versionFile(for: track, version: version, quality: Settings.streamQuality)
                guard let self, !Task.isCancelled, turn == self.generation, self.current?.id == track.id else { return }
                self.versionTask = nil
                self.versionTrackID = track.id
                self.selectedVersion = version
                let position = self.progress.position
                self.endCurrent(.skipped)
                self.load(self.index, autoplay: self.isPlaying, resume: position)
                Task.detached(priority: .utility) { TrackFiles.trimStreamCache() }
                Session.shared.show(version.title)
            } catch {
                guard let self, !Task.isCancelled, turn == self.generation else { return }
                self.versionTask = nil
                Session.shared.show(error.localizedDescription)
            }
        }
    }

    func applyExternalVariant(_ hit: ExternalAudioHit, for track: Track) {
        TrackFiles.remove(id: "ext-\(track.id)", in: Storage.stream)
        ExternalAudio.shared.pinHit(hit, for: track.id)
        if current?.id == track.id {
            endCurrent(.skipped)
            load(index, autoplay: true, resume: 0)
        } else {
            play([track], at: 0, context: .various(track.fullTitle))
        }
    }

    func resetExternalVariant(for track: Track) {
        TrackFiles.remove(id: "ext-\(track.id)", in: Storage.stream)
        ExternalAudio.shared.clearPinnedVariant(track.id)
        if current?.id == track.id {
            endCurrent(.skipped)
            load(index, autoplay: isPlaying, resume: 0)
        }
    }

    private func attach(_ item: AVPlayerItem, track: Track, resume: Double?) {
        if av.status == .failed {
            let savedPlaying = isPlaying
            resetAudioEngine()
            isPlaying = savedPlaying
        }
        itemLoadedAt = Date()
        if item.audioTimePitchAlgorithm != sound.pitchAlgorithm { item.audioTimePitchAlgorithm = sound.pitchAlgorithm }
        itemObservation = item.observe(\.status) { [weak self] item, _ in
            Task { @MainActor [weak self] in self?.itemChanged(item) }
        }
        if av.currentItem !== item {
            audioEffects.setActiveItem(item)
            audioEffects.setActiveTimebase(item.timebase)
            av.replaceCurrentItem(with: item)
        } else {
            audioEffects.setActiveItem(item)
            audioEffects.setActiveTimebase(item.timebase)
            // Заготовленный трек мог сломаться ещё в запасном проигрывателе, до начала наблюдения.
            itemChanged(item)
        }
        if let resume, resume > 1 {
            av.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
        }
        let started = Listen(track: track, context: context, session: wave, uid: Session.shared.profile?.uid)
        listen = started
        if isPlaying {
            activate()
            av.play()
            recordPlayStart(track, listenId: started.id)
        }
        audioEffects.setCurrentTrack(track.id, needsProfile: AudioProfileStore.shared.get(track.id) == nil)
        if #available(iOS 18.0, *), resolvedIsrc?.trackId != track.id, isrcTask == nil {
            loadIsrc(for: track)
        }
        if needsAudioTap { prepareEffectsForStream(notify: sound.needsAudioMix) }
        let report = started.report(position: 0, first: true)
        let session = wave
        Task.detached(priority: .utility) {
            try? await API.shared.plays([report])
            if let session {
                try? await API.shared.waveFeedback(session: session, kind: "trackStarted", track: track, played: nil)
            }
        }
        if wave != nil, !Connectivity.shared.offline, queue.count - index <= 2 {
            Task { [weak self] in await self?.extendWave() }
        }
        learnLoudness(track)
        preloadNext()
        prepareContinuation()
        if wave != nil {
            WaveWords.shared.load(queue: queue, from: index)
            WaveWords.shared.shown(track)
        }
    }

    /// Заиграл последний трек очереди: заранее просим волну по нему и дописываем её в конец.
    /// Музыка не обрывается, даже если телефон заблокирован (после тишины iOS усыпляет
    /// приложение, и запрос в последний момент уже не уйдёт), а прошлые треки остаются в очереди.
    private func prepareContinuation() {
        guard !Connectivity.shared.offline, !isWave, continuation == nil, continueTask == nil, repeatMode != .all, !sleepAfterTrack,
              let last = current, index == queue.count - 1 else { return }
        let seed = "track:\(last.id)"
        let name = "Волна по треку «\(last.title)»"
        let before = context
        continueTask = Task { [weak self] in
            let started = try? await API.shared.waveNew(seeds: [seed])
            guard let self else { return }
            self.continueTask = nil
            guard !Task.isCancelled, let started, self.wave == nil, self.continuation == nil,
                  self.current?.id == last.id, self.index == self.queue.count - 1 else { return }
            let known = Set(self.queue.map(\.id))
            let more = started.tracks.filter { !known.contains($0.id) }
            guard !more.isEmpty else { return }
            self.continuation = (self.queue.count, PlayContext(kind: "radio", item: seed, name: name), seed, before)
            self.wave = started.session
            self.waveSeeds = [seed]
            self.queue.append(contentsOf: more)
            if self.original != nil { self.original?.append(contentsOf: more) }
            self.saveQueue()
            let session = started.session
            Task.detached(priority: .utility) {
                try? await API.shared.waveFeedback(session: session, kind: "radioStarted", track: nil, played: nil)
            }
            self.preloadNext()
        }
    }

    private func itemChanged(_ item: AVPlayerItem) {
        guard item === av.currentItem else { return }
        switch item.status {
        case .failed:
            fail(item.error ?? TuneError("Не удалось сыграть трек"))
        case .readyToPlay:
            failures = 0
            audioEffects.setActiveTimebase(item.timebase)
            let resolvedLength = resolvedItemLength(item)
            if resolvedLength > 0 {
                progress.duration = resolvedLength
            } else if let urlAsset = item.asset as? AVURLAsset, urlAsset.url.isFileURL {
                let trackId = current?.id
                let fileURL = urlAsset.url
                Task { @MainActor [weak self] in
                    guard let self, let ms = await TrackFiles.probeDurationMs(url: fileURL), ms > 0 else { return }
                    guard self.current?.id == trackId, self.progress.duration <= 0 else { return }
                    self.progress.duration = Double(ms) / 1000
                    self.refreshNowPlaying()
                }
            }
            refreshNowPlaying()
        default:
            break
        }
    }

    private func fail(_ error: Error) {
        listen = nil
        if selectedVersion == nil, let track = current, !Downloads.shared.has(track.id),
           Connectivity.shared.offline || (error as? APIError)?.isNetwork == true {
            if isPlaying, let next = nextTrack(localOnly: true) {
                loadNext(next)
            } else {
                errorText = "Этот трек не скачан"
                finishQueue()
            }
            return
        }
        if let version = selectedVersion, let track = current {
            TrackFiles.remove(id: version.cacheID(track.id), in: Storage.stream)
            if version == .uncensored {
                TrackFiles.remove(id: version.cacheID(track.id, tag: Uncensor.shared.audioCacheTag(for: track.id)), in: Storage.stream)
            }
            selectedVersion = nil
            versionTrackID = nil
            Session.shared.show("Выбранная версия не воспроизводится")
            load(index, autoplay: isPlaying, resume: progress.position)
            return
        }
        // Ссылка, заготовленная заранее, могла устареть: берём свежую.
        if fromPreload {
            fromPreload = false
            load(index, autoplay: isPlaying)
            return
        }
        let text = Self.text(error)
        Log.shared.add("плеер: \(queue.indices.contains(index) ? queue[index].id : "?") \(streamed ? "поток" : "файл"): \(text) | \(String(describing: error))")
        // Поток не пошёл — качаем файл целиком и играем его.
        if streamed {
            streamed = false
            load(index, autoplay: isPlaying, viaFile: true)
            return
        }
        failures += 1
        if failures < 3, isPlaying, index + 1 < queue.count {
            errorText = "«\(queue[index].title)»: \(text)"
            load(index + 1, autoplay: true)
        } else {
            errorText = text
            isPlaying = false
            isBuffering = false
            refreshNowPlaying()
        }
    }

    private static func text(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func nextTrack(localOnly: Bool = false) -> NextTrack? {
        if localOnly || Connectivity.shared.offline || offlineWave != nil {
            let downloads = Downloads.shared
            if let next = queue.indices.dropFirst(index + 1).first(where: { downloads.has(queue[$0].id) }) {
                return NextTrack(track: queue[next], index: next, moveForward: next > index + 1)
            }
            if repeatMode == .all, let next = queue.indices.prefix(index).first(where: { downloads.has(queue[$0].id) }) {
                return NextTrack(track: queue[next], index: next)
            }
            // Keep the online queue intact. Only insert the local track when it actually plays.
            let entries = downloads.entries
            guard !entries.isEmpty else { return nil }
            let previous = entries.firstIndex { $0.track.id == current?.id } ?? -1
            let fallback = entries[(previous + 1) % entries.count].track
            return NextTrack(track: fallback, index: nil)
        }
        if queue.indices.contains(index + 1) { return NextTrack(track: queue[index + 1], index: index + 1) }
        if !isWave, repeatMode == .all, let first = queue.first { return NextTrack(track: first, index: 0) }
        return nil
    }

    private func loadNext(_ next: NextTrack) {
        if let target = next.index, !next.moveForward {
            load(target, autoplay: true)
        } else {
            let target = index + 1
            var updated = queue
            if let previous = next.index {
                updated.remove(at: previous)
                if let boundary = continuation?.from, previous < boundary { continuation?.from -= 1 }
            }
            updated.insert(next.track, at: target)
            if let boundary = continuation?.from, target <= boundary { continuation?.from += 1 }
            queue = updated
            load(target, autoplay: true)
            saveQueue()
        }
    }

    private func preloadNext() {
        preloadTask?.cancel()
        preloadTask = nil
        guard let next = nextTrack(), next.track.id != current?.id else {
            preloaded = nil
            return
        }
        let track = next.track
        if #available(iOS 18.0, *), TrackISRC.cached(for: track) == nil {
            Task.detached(priority: .utility) {
                await Self.prefetchVerifiedIsrc(for: track)
            }
        }
        let needsLocal = Connectivity.shared.offline || offlineWave != nil
        if let ready = preloaded, ready.id == track.id,
           !needsLocal || (ready.item.asset as? AVURLAsset)?.url.isFileURL == true { return }
        preloaded = nil
        let turn = generation
        preloadTask = Task { [weak self] in
            guard let self else { return }
            if needsLocal, !Downloads.shared.has(track.id) { return }
            guard let (item, version) = try? await self.makeItem(track), !Task.isCancelled, turn == self.generation else { return }
            // Запасной проигрыватель ещё доигрывает затихающий трек: ждём конца перехода.
            await self.fadeTask?.value
            guard !Task.isCancelled, turn == self.generation, self.nextTrack()?.track.id == track.id else { return }
            self.spare.pause()
            self.spare.volume = 0
            self.spare.replaceCurrentItem(with: item)
            var seekTarget: Double = 0
            if Settings.crossfade != 0, let cur = self.current,
               let plan = self.fadeWindow(from: cur, currentDuration: self.progress.duration, to: track, nextDuration: track.duration),
               plan.inStart >= 0.08 {
                seekTarget = plan.inStart
                self.spare.seek(to: CMTime(seconds: seekTarget, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
            }
            self.preloaded = (track.id, item, version, seekTarget)
        }
    }

    func connectivityChanged() {
        if Connectivity.shared.offline, let request = startingWave {
            waveRequestTask?.cancel()
            waveRequestTask = nil
            startingWave = nil
            startOfflineWave(request)
            return
        }
        guard current != nil else { return }
        if Connectivity.shared.offline {
            continueTask?.cancel()
            extendTask?.cancel()
            if offlineWave != nil {
                waveRequestTask?.cancel()
                waveRequestTask = nil
            }
            recoverOfflineStream()
        } else {
            resumeOnlineWave()
            if wave != nil, queue.count - index <= 2 {
                Task { [weak self] in await self?.extendWave() }
            } else {
                prepareContinuation()
            }
        }
        preloadNext()
    }

    private func recoverOfflineStream() {
        guard isPlaying, let track = current, isBuffering || av.currentItem == nil,
              av.currentItem == nil || streamed else { return }
        if Downloads.shared.has(track.id) {
            endCurrent(.skipped)
            selectedVersion = nil
            versionTrackID = nil
            load(index, autoplay: true, resume: progress.position)
        } else if let next = nextTrack(localOnly: true) {
            endCurrent(.skipped)
            loadNext(next)
        } else {
            endCurrent(.skipped)
            finishQueue()
        }
    }

    // MARK: - Громкость и плавный переход

    /// Окно перехода к следующему треку: задаётся, когда пора начинать сведение.
    private var pendingFade: FadeWindow?

    private var mixWave: Bool {
        wave != nil && waveSeeds.contains { $0.hasPrefix("mix-") }
    }

    /// Множитель громкости, который приводит трек к −14 LUFS по его R128, как в Tune Native:
    /// тихий поднимается не выше, чем позволяет пик (−1 dBTP), громкий — не тише, чем на 12 дБ.
    /// Системный проигрыватель громче 100% не играет, поэтому подъём тихих записей ограничен.
    private static func level(for track: Track) -> Float {
        guard Settings.normalize, let found = Loudness.shared.value(track) else { return 1 }
        var db = -14 - found.i
        if let tp = found.tp { db = min(db, -1 - tp) }
        db = min(max(db, -12), 6)
        return Float(min(1, pow(10, db / 20)))
    }

    /// Настройку выравнивания поменяли: громкость играющего трека пересчитывается сразу.
    func settingsChanged() {
        guard fadeTask == nil, let track = current else { return }
        av.volume = Self.level(for: track)
        learnLoudness(track)
    }

    /// Точки перехода пары треков с учётом режима («Авто», ручная длина или волна-сет).
    private func fadeWindow(from track: Track, currentDuration: Double, to next: Track, nextDuration: Double) -> FadeWindow? {
        CrossfadePlanner.window(
            current: track,
            next: next,
            currentDuration: currentDuration,
            nextDuration: nextDuration,
            setting: Settings.crossfade,
            mix: mixWave,
            ignoreCurrentFade: ExternalAudio.shared.activeSources[track.id] != nil || Uncensor.shared.localAudio(track.id) != nil || ExternalAudio.shared.pinnedFileURL(track.id) != nil,
            ignoreNextFade: ExternalAudio.shared.activeSources[next.id] != nil || Uncensor.shared.localAudio(next.id) != nil || ExternalAudio.shared.pinnedFileURL(next.id) != nil
        )
    }

    /// Доля пути от начала окна до конца, от 0 до 1.
    private static func part(_ position: Double, _ range: (Double, Double)) -> Float {
        if range.1 <= range.0 { return position >= range.0 ? 1 : 0 }
        return Float(min(max((position - range.0) / (range.1 - range.0), 0), 1))
    }

    /// Громкость трека неизвестна (скачан или сохранён до того, как она стала приходить):
    /// узнаём её и плавно подводим звук к нужному уровню.
    private func learnLoudness(_ track: Track) {
        guard Settings.normalize, Loudness.shared.value(track) == nil else { return }
        Task { [weak self] in
            guard await Loudness.shared.resolve(track) != nil, let self else { return }
            guard self.current?.id == track.id, self.fadeTask == nil else { return }
            let player = self.av
            let from = player.volume
            let to = Self.level(for: track)
            for step in 1...30 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard self.current?.id == track.id, self.fadeTask == nil, self.av === player else { return }
                player.volume = from + (to - from) * Float(step) / 30
            }
        }
    }

    /// Переход по месту в каждом треке, а не по таймеру: прежний затихает в своём окне и там
    /// кончается, новый нарастает в своём. Громкость идёт по S-кривой — в начале и в конце
    /// окна меняется медленно, без рывка, а громкости двух треков в сумме дают единицу.
    private func crossfade(from old: AVPlayer, plan: FadeWindow, level: Float) {
        fading = old
        let start = old.volume
        let player = av
        let oldNow = old.currentTime().seconds
        let outStart = oldNow.isFinite ? max(plan.outStart, min(oldNow, plan.outEnd - 0.25)) : plan.outStart
        let out = (outStart, plan.outEnd)
        let rise = (plan.inStart, plan.inEnd)
        let startedAt = Date()
        let maxSpan = max(out.1 - out.0, rise.1 - rise.0)
        fadeTask = Task { [weak self] in
            var gone = false
            while !Task.isCancelled {
                if !gone {
                    let was = old.currentTime().seconds
                    if !was.isFinite || was >= out.1 || old.currentItem == nil || old.timeControlStatus == .paused {
                        gone = true
                        old.pause()
                        old.replaceCurrentItem(with: nil)
                        old.volume = 0
                    } else {
                        old.volume = start * pow(cos(Self.part(was, out) * .pi / 2), 2)
                    }
                }
                let now = player.currentTime().seconds
                if now.isFinite {
                    player.volume = level * pow(sin(Self.part(now, rise) * .pi / 2), 2)
                }
                if gone, !now.isFinite || now >= rise.1 { break }
                if Date().timeIntervalSince(startedAt) > maxSpan + 3.0 { break }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            guard !Task.isCancelled else { return }
            self?.endFade()
        }
    }

    /// Конец перехода, в том числе досрочный: прежний трек замолкает, новый играет в полную силу.
    private func endFade() {
        guard let old = fading else { return }
        fading = nil
        fadeTask?.cancel()
        fadeTask = nil
        old.pause()
        old.replaceCurrentItem(with: nil)
        old.volume = 0
        if let track = current { av.volume = Self.level(for: track) }
    }

    private func detachTimeObserver() {
        if let timeObserver, let observedPlayer {
            observedPlayer.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        observedPlayer = nil
    }

    private func resetAudioEngine() {
        fadeTask?.cancel()
        fadeTask = nil
        fading = nil
        pendingFade = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        preloadTask?.cancel()
        preloadTask = nil
        preloaded = nil
        itemObservation = nil
        statusObservation = nil
        detachTimeObserver()
        av.pause()
        av.replaceCurrentItem(with: nil)
        spare.pause()
        spare.replaceCurrentItem(with: nil)
        av = AVPlayer()
        spare = AVPlayer()
        av.defaultRate = sound.speed
        spare.defaultRate = sound.speed
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        watch()
        itemLoadedAt = nil
        isPlaying = false
        isBuffering = false
        audioEffects.setPlaybackActive(false)
        audioEffects.setActiveItem(nil)
        audioEffects.setActiveTimebase(nil)
        pendingSeek = progress.position
        refreshNowPlaying()
        Log.shared.add("плеер: сброс аудиосессии и пересоздание AVPlayer")
    }

    /// Следит за играющим проигрывателем: время и состояние буфера.
    private func watch() {
        detachTimeObserver()
        let source = av
        observedPlayer = source
        timeObserver = source.addPeriodicTimeObserver(forInterval: CMTime(seconds: Self.tickInterval, preferredTimescale: 600), queue: .main) { [weak self, weak source] time in
            let seconds = time.seconds
            Task { @MainActor [weak self, weak source] in
                guard let self, self.av === source else { return }
                self.tick(seconds)
            }
        }
        statusObservation = source.observe(\.timeControlStatus) { [weak self] player, _ in
            Task { @MainActor [weak self, weak player] in
                guard let self, self.av === player else { return }
                self.statusChanged()
            }
        }
    }

    // MARK: - Управление

    func toggle() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        advanceTask?.cancel()
        advanceTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        isPlaying = false
        isBuffering = false
        audioEffects.setPlaybackActive(false)
        endFade()
        av.pause()
        listen?.pause = true
        refreshNowPlaying()
        savePosition()
    }

    func resume() {
        guard current != nil else { return }
        Connectivity.shared.refresh()
        resumeOnlineWave()
        if av.status == .failed {
            resetAudioEngine()
        }
        let existingItem = av.currentItem
        let age = itemLoadedAt.map { Date().timeIntervalSince($0) } ?? .infinity
        let staleStream = streamed && (age > 20 * 60 || (existingItem?.isPlaybackBufferEmpty == true && age > 5 * 60))
        if existingItem == nil || existingItem?.status == .failed || existingItem?.error != nil || staleStream {
            let pos = progress.position > 1 ? progress.position : pendingSeek
            load(index, autoplay: true, resume: pos)
            return
        }
        isPlaying = true
        activate()
        av.play()
        if let track = current {
            recordPlayStart(track, listenId: listen?.id)
        }
        if #available(iOS 18.0, *) {
            refreshAppleMusicHapticsState()
            if let track = current, resolvedIsrc?.trackId != track.id {
                loadIsrc(for: track)
            }
        }
        refreshNowPlaying()
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self, weak existingItem] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, let existingItem else { return }
            guard self.isPlaying, self.av.currentItem === existingItem,
                  self.av.rate == 0, self.av.timeControlStatus != .playing,
                  !self.watchdogRetried else { return }
            self.watchdogRetried = true
            let pos = self.progress.position > 1 ? self.progress.position : self.pendingSeek
            Log.shared.add("плеер: повторный запуск после долгой паузы")
            self.load(self.index, autoplay: true, resume: pos)
        }
    }

    func next() {
        guard nextTrack() != nil || isWave else { return }
        endCurrent(.skipped)
        advance(auto: false)
    }

    func updateUploadedMetadata(id: String, title: String, artist: String) {
        guard queue.contains(where: { $0.id == id }) else { return }
        queue = queue.map { $0.id == id ? $0.withUploadedMetadata(title: title, artist: artist) : $0 }
        refreshNowPlaying()
        saveQueue()
    }

    func previous() {
        let target = Connectivity.shared.offline ? queue.indices.prefix(index).last(where: { Downloads.shared.has(queue[$0].id) })
            : (index > 0 ? index - 1 : nil)
        if progress.position > 3 || target == nil {
            seek(to: 0)
        } else if let target {
            endCurrent(.skipped)
            load(target, autoplay: true)
        }
    }

    func jump(to target: Int) {
        guard target != index, queue.indices.contains(target) else { return }
        if Connectivity.shared.offline, !Downloads.shared.has(queue[target].id) {
            errorText = "Этот трек не скачан"
            return
        }
        endCurrent(.skipped)
        load(target, autoplay: true)
    }

    func seek(to seconds: Double) {
        progress.position = seconds
        seekRevision &+= 1
        audioEffects.flushHaptics()
        listen?.seek = true
        guard av.currentItem != nil else {
            pendingSeek = seconds
            return
        }
        // Пока перемотка не завершилась, плеер ещё сообщает старое время: его пропускаем,
        // иначе полоска на миг прыгает назад.
        seeks += 1
        let mine = seeks
        av.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.seeks == mine { self.seeks = 0 }
                self.refreshNowPlaying()
            }
        }
    }

    func stop() {
        advanceTask?.cancel()
        advanceTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        watchdogRetried = false
        itemLoadedAt = nil
        loadTask?.cancel()
        loadTask = nil
        preloadTask?.cancel()
        preloadTask = nil
        waveRequestTask?.cancel()
        waveRequestTask = nil
        startingWave = nil
        offlineWave = nil
        effectsTask?.cancel()
        effectsTask = nil
        versionTask?.cancel()
        versionTask = nil
        selectedVersion = nil
        versionTrackID = nil
        isrcTask?.cancel()
        isrcTask = nil
        hapticsRefreshTask?.cancel()
        hapticsRefreshTask = nil
        resolvedIsrc = nil
        systemHapticsPlaying = false
        systemHapticsPlayingCode = nil
        recheckedAvailabilityTrackId = nil
        appleMusicHapticsTrackAvailable = nil
        appleMusicHapticsResolving = false
        appleMusicHapticsIsrc = nil
        syncSystemHapticsSuppression()
        endCurrent(.skipped)
        audibleVersion = nil
        generation += 1
        itemObservation = nil
        endFade()
        av.replaceCurrentItem(with: nil)
        spare.replaceCurrentItem(with: nil)
        queue = []
        index = 0
        wave = nil
        waveSeeds = []
        continuation = nil
        original = nil
        preloaded = nil
        isPlaying = false
        isBuffering = false
        audioEffects.setPlaybackActive(false)
        audioEffects.setActiveItem(nil)
        audioEffects.setActiveTimebase(nil)
        contextName = ""
        mark("", nil, "")
        refreshNowPlaying()
        Storage.remove("player.json")
    }

    func toggleShuffle() {
        guard queue.indices.contains(index) else { return }
        if shuffle {
            shuffle = false
            if let original, let position = original.firstIndex(where: { $0.id == queue[index].id }) {
                queue = original
                index = position
            }
            original = nil
        } else {
            shuffle = true
            original = queue
            let playing = queue[index]
            var rest = queue
            rest.remove(at: index)
            rest.shuffle()
            queue = [playing] + rest
            index = 0
        }
        preloadNext()
        saveQueue()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    func playNext(_ track: Track) {
        guard !queue.isEmpty else {
            play([track], context: .various("Очередь"))
            return
        }
        queue.insert(track, at: index + 1)
        original = nil
        preloadNext()
        saveQueue()
    }

    func addToQueue(_ track: Track) {
        guard !queue.isEmpty else {
            play([track], context: .various("Очередь"))
            return
        }
        queue.append(track)
        original = nil
        if index + 2 == queue.count { preloadNext() }
        saveQueue()
    }

    /// Убирает из очереди всё, что стоит после играющего трека.
    func clearUpcoming() {
        guard index + 1 < queue.count else { return }
        queue = Array(queue[...index])
        original = nil
        preloadNext()
        saveQueue()
    }

    func removeFromQueue(_ offsets: IndexSet) {
        for position in offsets.sorted(by: >) where position != index && queue.indices.contains(position) {
            queue.remove(at: position)
            if position < index { index -= 1 }
        }
        original = nil
        preloadNext()
        saveQueue()
    }

    func moveInQueue(from offsets: IndexSet, to target: Int) {
        var marked = queue.enumerated().map { (current: $0.offset == index, track: $0.element) }
        marked.move(fromOffsets: offsets, toOffset: target)
        queue = marked.map(\.track)
        index = marked.firstIndex { $0.current } ?? 0
        original = nil
        preloadNext()
        saveQueue()
    }

    /// Дизлайк текущему треку: он пропускается и больше не попадётся в волне.
    func dislikeCurrent() {
        guard let track = current else { return }
        if Session.shared.toggleDislike(track) { next() }
    }

    /// Остановить музыку через столько минут; nil — выключить таймер.
    func setSleep(minutes: Int?) {
        sleepTask?.cancel()
        sleepAfterTrack = false
        guard let minutes else {
            sleepAt = nil
            return
        }
        sleepAt = Date().addingTimeInterval(Double(minutes) * 60)
        sleepTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.sleepAt = nil
            self.pause()
        }
    }

    func sleepAfterCurrentTrack() {
        sleepTask?.cancel()
        sleepAt = nil
        sleepAfterTrack = true
    }

    // MARK: - Конец трека и волна

    private func historySourceLabel(for track: Track, context: PlayContext) -> String? {
        if context.kind == "radio" {
            return context.name.isEmpty ? "Моя волна" : context.name
        }
        if Settings.catalog && (TuneCatalogID.isSyntheticTrack(track.id) || Uncensor.shared.isCatalogTrack(track.id) || track.isCatalog) {
            return "Каталог Tune"
        }
        if Uncensor.shared.localAudio(track.id) != nil {
            return (!context.name.isEmpty && context.name != "История") ? context.name : "Локальный трек"
        }
        return (!context.name.isEmpty && context.name != "История") ? context.name : nil
    }

    private func recordPlayStart(_ track: Track, listenId: String? = nil) {
        if let listenId {
            if recordedListenId == listenId { return }
            recordedListenId = listenId
        }
        PlayTimeStore.shared.record(track.id)
        if !TuneCatalogID.isSyntheticTrack(track.id) {
            CatalogLibraryStore.shared.recordRemotePlayTime(track.id)
        }
        recordCatalogHistory(track)
        RecentHistoryStore.shared.record(track, source: historySourceLabel(for: track, context: context))
    }

    private func recordCatalogHistory(_ track: Track) {
        guard !Demo.on, Settings.catalog,
              TuneCatalogID.isSyntheticTrack(track.id) || Uncensor.shared.isCatalogTrack(track.id) || track.isCatalog else {
            return
        }
        CatalogLibraryStore.shared.recordHistory(track.id)
    }

    private func endCurrent(_ reason: EndReason) {
        guard let finished = listen else { return }
        listen = nil
        if finished.played >= 3 {
            recordCatalogHistory(finished.track)
        }
        let restoredInWave = finished.context.kind == "radio" && finished.track.uncensored
            && finished.track.yandexAvailable == false
        Stats.shared.add(finished.track, seconds: finished.played,
                         waveAccount: restoredInWave ? Session.shared.profile?.uid : nil)
        let position = reason == .finished ? finished.track.duration : progress.position
        let report = finished.report(position: position, first: false)
        let kind = reason == .finished ? "trackFinished" : "skip"
        // Реакции в волне и дослушивания обучают умную волну.
        if finished.session != nil || reason == .finished {
            WaveTaste.shared.react(kind, track: finished.track, played: finished.played)
        }
        Task.detached(priority: .utility) {
            try? await API.shared.plays([report])
            if let session = finished.session {
                try? await API.shared.waveFeedback(session: session, kind: kind, track: finished.track, played: finished.played)
            }
        }
    }

    private func trackEnded() {
        endCurrent(.finished)
        if sleepAfterTrack {
            sleepAfterTrack = false
            finishQueue()
            return
        }
        if repeatMode == .one, let track = current {
            pendingFade = nil
            av.seek(to: .zero)
            av.play()
            let repeated = Listen(track: track, context: context, session: wave, uid: Session.shared.profile?.uid)
            listen = repeated
            recordPlayStart(track, listenId: repeated.id)
            return
        }
        advance(auto: true)
    }

    private func advance(auto: Bool) {
        if let next = nextTrack() {
            if offlineWave != nil { resumeOnlineWave() }
            loadNext(next)
            return
        }
        if Connectivity.shared.offline || offlineWave != nil {
            finishQueue()
            return
        }
        if wave == nil, context.kind == "radio", let seeds = context.item, !seeds.isEmpty {
            playWave(seeds: seeds.components(separatedBy: ","), name: context.name, color: now.color)
            return
        }
        if wave != nil {
            isBuffering = true
            let turn = generation
            advanceTask?.cancel()
            advanceTask = Task { [weak self] in
                guard let self else { return }
                await self.extendWave()
                guard !Task.isCancelled, turn == self.generation else { return }
                self.advanceTask = nil
                if let next = self.nextTrack() {
                    self.loadNext(next)
                } else if Connectivity.shared.offline {
                    self.finishQueue()
                } else if self.now.kind == "radio", let seeds = self.now.item, !seeds.isEmpty {
                    // Сессия волны устарела (например, после перезапуска): начинаем её заново.
                    self.playWave(seeds: seeds.components(separatedBy: ","), name: self.now.name, color: self.now.color)
                } else {
                    self.continueAfterQueue()
                }
            }
            return
        }
        if auto { continueAfterQueue() }
    }

    /// Очередь кончилась сама: музыка не обрывается, а продолжается волной по последнему
    /// треку — так же, как в приложении Яндекса.
    private func continueAfterQueue() {
        guard current != nil, !sleepAfterTrack else {
            finishQueue()
            return
        }
        // Обычно волна уже дописана заранее; не успела (не было сети) — просим сейчас.
        prepareContinuation()
        guard let task = continueTask else {
            finishQueue()
            return
        }
        isBuffering = true
        let turn = generation
        advanceTask?.cancel()
        advanceTask = Task { [weak self] in
            await task.value
            guard let self, !Task.isCancelled, turn == self.generation else { return }
            self.advanceTask = nil
            if let next = self.nextTrack() {
                self.loadNext(next)
            } else {
                self.finishQueue()
            }
        }
    }

    private func finishQueue() {
        loadTask?.cancel()
        loadTask = nil
        pendingFade = nil
        isPlaying = false
        isBuffering = false
        audioEffects.setPlaybackActive(false)
        av.pause()
        av.seek(to: .zero)
        progress.position = 0
        refreshNowPlaying()
    }

    /// Следующая пачка волны. Второй вызов ждёт первого, а не шлёт запрос ещё раз.
    private func extendWave() async {
        if let task = extendTask {
            await task.value
            return
        }
        guard !Connectivity.shared.offline, let session = wave else { return }
        let shown = queue.filter { !TuneCatalogID.isSyntheticTrack($0.id) }.map(\.fullId)
        let activeSeeds = waveSeeds
        WaveMix.shared.refill(queue: queue, seeds: activeSeeds)
        let task = Task { [weak self] in
            let more = try? await API.shared.waveMore(session: session, queue: shown)
            guard let self, !Task.isCancelled, let more, self.wave == session else { return }
            let known = Set(self.queue.map(\.id))
            var fresh = more.filter { !known.contains($0.id) }
            // Удалённый, каталожный или загруженный трек — с учётом вкуса и настроения волны.
            if let extra = WaveMix.shared.pick(known: known, count: fresh.count, queue: self.queue, seeds: activeSeeds) {
                fresh.insert(extra, at: 0)
            }
            self.queue.append(contentsOf: fresh)
            self.saveQueue()
            WaveWords.shared.load(queue: self.queue, from: self.index)
        }
        extendTask = task
        await task.value
        extendTask = nil
    }

    // MARK: - Система: звук, экран блокировки, наушники

    private func activate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    private func handleDidBecomeActive() {
        audioEffects.setForeground(true)
        Connectivity.shared.refresh()
        let away = backgroundedAt.map { Date().timeIntervalSince($0) } ?? 0
        backgroundedAt = nil
        if away > 10 * 60 || preloaded?.item.status == .failed {
            preloadTask?.cancel()
            preloadTask = nil
            preloaded = nil
            spare.replaceCurrentItem(with: nil)
        }
        if av.status == .failed || spare.status == .failed {
            resetAudioEngine()
            return
        }
        if #available(iOS 18.0, *) {
            refreshAppleMusicHapticsState()
            hapticsRefreshTask?.cancel()
            hapticsRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                self?.refreshAppleMusicHapticsState()
            }
        }
        if isPlaying && loadTask == nil && av.currentItem != nil && av.timeControlStatus == .paused && av.rate == 0 {
            isPlaying = false
            isBuffering = false
            if let item = av.currentItem, item.status == .failed || item.error != nil || (streamed && away > 10 * 60) {
                itemObservation = nil
                av.replaceCurrentItem(with: nil)
                pendingSeek = progress.position
                itemLoadedAt = nil
            }
            refreshNowPlaying()
        } else if !isPlaying, let item = av.currentItem,
                  item.status == .failed || item.error != nil || (streamed && away > 10 * 60) {
            itemObservation = nil
            av.replaceCurrentItem(with: nil)
            pendingSeek = progress.position
            itemLoadedAt = nil
        }
    }

    private func observe() {
        watch()
        let center = NotificationCenter.default
        center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self, let item, item === self.av.currentItem else { return }
                self.trackEnded()
            }
        }
        center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor [weak self] in
                guard let self, let item, item === self.av.currentItem else { return }
                self.fail(error ?? TuneError("Воспроизведение прервалось"))
            }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.resetAudioEngine() }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            guard let type else { return }
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0) }
            let reasonRaw = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            let wasSuspended = ((note.userInfo?["AVAudioSessionInterruptionWasSuspendedKey"] as? Bool) == true) || reasonRaw == 1
            let shouldResume = options?.contains(.shouldResume) ?? false
            let reasonText = reasonRaw.map(String.init) ?? "-"
            Task { @MainActor [weak self] in
                Log.shared.add("аудиосессия: прерывание \(type == .began ? "began" : "ended") reason=\(reasonText) suspended=\(wasSuspended) resume=\(shouldResume)")
                self?.interruption(began: type == .began, shouldResume: shouldResume, wasSuspended: wasSuspended)
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            guard reason == .oldDeviceUnavailable else { return }
            // Наушники отключили — музыка не должна заиграть из динамика.
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                self.pause()
            }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.audioEffects.setForeground(false)
                self.backgroundedAt = Date()
                self.savePosition()
                if !self.isPlaying {
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                if #available(iOS 18.0, *) {
                    self?.refreshAppleMusicHapticsState()
                }
            }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleDidBecomeActive() }
        }
        if #available(iOS 18.0, *) {
            appleMusicHapticsActive = MAMusicHapticsManager.shared.isActive
            syncSystemHapticsSuppression()
            center.addObserver(forName: MAMusicHapticsManager.activeStatusDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshAppleMusicHapticsState()
                }
            }
            systemHapticsStatusToken = MAMusicHapticsManager.shared.addStatusObserver { [weak self] code, active in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let normalized = TrackISRC.normalize(code) ?? code.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.systemHapticsPlaying = active
                    self.systemHapticsPlayingCode = (active && !normalized.isEmpty) ? normalized : nil
                    if active, self.current != nil {
                        self.appleMusicHapticsTrackAvailable = true
                    }
                    self.syncSystemHapticsSuppression()
                }
            }
        }
    }

    private func tick(_ seconds: Double) {
        guard av.currentItem != nil, seconds.isFinite, seeks == 0 else { return }
        let inBackground = UIApplication.shared.applicationState == .background
        if !inBackground && (av.rate > 0 || abs(progress.position - seconds) > 0.05) {
            progress.position = seconds
        }
        if av.rate > 0 {
            listen?.played += Self.tickInterval
        }
        if av.currentItem?.status == .readyToPlay,
           let item = av.currentItem {
            let liveLength = resolvedItemLength(item)
            if liveLength > 0, abs(liveLength - progress.duration) > 0.5 {
                progress.duration = liveLength
            }
        }
        // Плавный переход: трек дошёл до начала своего окна затухания, и следующий
        // тоже допускает сведение. Повтор одного трека переходом не идёт.
        if Settings.crossfade != 0, av.rate > 0, repeatMode != .one, !sleepAfterTrack, let track = current, fadedFor != track.id,
           let ready = preloaded, let next = nextTrack(), next.track.id == ready.id,
           ready.item.status == .readyToPlay,
           let plan = fadeWindow(from: track, currentDuration: progress.duration, to: next.track, nextDuration: ready.item.duration.seconds) {
            if seconds >= plan.outStart, seconds < plan.outEnd - 0.05 {
                fadedFor = track.id
                pendingFade = plan
                trackEnded()
            }
        }
        if Date().timeIntervalSince(lastSave) > 15 {
            savePosition()
        }
    }

    private func resolvedItemLength(_ item: AVPlayerItem) -> Double {
        let direct = item.duration.seconds
        if direct.isFinite, direct > 0 { return direct }
        if let range = item.seekableTimeRanges.last?.timeRangeValue {
            let end = range.end.seconds
            if end.isFinite, end > 0 { return end }
        }
        return 0
    }

    private func statusChanged() {
        guard av.currentItem != nil else { return }
        if av.timeControlStatus == .playing {
            watchdogRetried = false
            audioEffects.setActiveTimebase(av.currentItem?.timebase)
            if #available(iOS 18.0, *), appleMusicHapticsActive, let track = current,
               let code = currentIsrc(for: track), appleMusicHapticsTrackAvailable == nil,
               !systemHapticsPlaying, isrcTask == nil, recheckedAvailabilityTrackId != track.id {
                recheckedAvailabilityTrackId = track.id
                checkCachedAppleHaptic(for: track, cachedIsrc: code)
            }
        }
        audioEffects.setPlaybackActive(isPlaying && av.timeControlStatus == .playing)
        isBuffering = isPlaying && av.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if Connectivity.shared.offline, isBuffering, streamed {
            recoverOfflineStream()
            return
        }
        refreshNowPlaying()
    }

    private func interruption(began: Bool, shouldResume: Bool, wasSuspended: Bool = false) {
        if began {
            if wasSuspended && UIApplication.shared.applicationState != .background {
                if isPlaying {
                    activate()
                    if av.currentItem != nil && av.rate == 0 {
                        av.play()
                    }
                }
                return
            }
            if isPlaying {
                interrupted = true
                pause()
            }
        } else {
            if interrupted, shouldResume { resume() }
            interrupted = false
        }
    }

    private func remoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.previous() }
            return .success
        }
        center.likeCommand.localizedTitle = "Нравится"
        center.likeCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let track = self?.current else { return }
                Session.shared.toggleLike(track)
            }
            return .success
        }
        center.dislikeCommand.isEnabled = false
        let session = Session.shared
        let likeSetting = NotificationCenter.default.publisher(for: Settings.lockscreenLikeChanged)
            .map { _ in () }
            .prepend(())
        now.$id.combineLatest(session.$likedIds, session.$profile, likeSetting)
            .sink { id, likedIDs, profile, _ in
                let showLike = id != nil && profile != nil && Settings.lockscreenLikeButton
                let liked = id.map { likedIDs.contains($0) } ?? false
                center.likeCommand.isEnabled = showLike
                center.likeCommand.isActive = showLike && liked
                center.dislikeCommand.isEnabled = false
            }
            .store(in: &bag)
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = event.positionTime
            Task { @MainActor [weak self] in self?.seek(to: seconds) }
            return .success
        }
    }

    func refreshPlaybackActivity() {
        if #available(iOS 16.2, *) {
            let time = av.currentTime().seconds
            let elapsed = time.isFinite && av.currentItem != nil ? time : progress.position
            let rate = av.timeControlStatus == .playing ? Double(av.rate) : 0
            PlaybackActivity.shared.refresh(track: current, playing: isPlaying, elapsed: elapsed,
                                            duration: progress.duration, rate: rate)
        }
    }

    private func refreshNowPlaying() {
        refreshPlaybackActivity()
        let center = MPNowPlayingInfoCenter.default()
        guard let track = current else {
            center.playbackState = .stopped
            center.nowPlayingInfo = nil
            return
        }
        var elapsed = progress.position
        if av.currentItem != nil {
            let now = av.currentTime().seconds
            if now.isFinite { elapsed = max(0, now) }
        }
        let activelyPlaying = isPlaying && av.timeControlStatus == .playing
        var resolvedTrackIsrc: String? = nil
        if #available(iOS 18.0, *) {
            resolvedTrackIsrc = currentIsrc(for: track)
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.fullTitle,
            MPMediaItemPropertyArtist: track.artists,
            MPMediaItemPropertyAlbumTitle: track.albumTitle,
            MPMediaItemPropertyPlaybackDuration: progress.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: activelyPlaying ? av.rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: sound.speed,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyExternalContentIdentifier: track.id,
        ]
        if let artwork, artwork.id == track.id {
            info[MPMediaItemPropertyArtwork] = artwork.art
        }
        if #available(iOS 18.0, *), let isrc = resolvedTrackIsrc {
            info[MPNowPlayingInfoPropertyInternationalStandardRecordingCode] = isrc
        }
        center.nowPlayingInfo = info
        center.playbackState = activelyPlaying ? .playing : .paused
    }

    private func currentIsrc(for track: Track) -> String? {
        if let resolved = resolvedIsrc, resolved.trackId == track.id, let code = resolved.isrc { return code }
        return TrackISRC.cached(for: track)
    }

    func refreshAppleMusicHapticsState() {
        guard #available(iOS 18.0, *) else { return }
        let active = MAMusicHapticsManager.shared.isActive
        let changed = active != appleMusicHapticsActive
        appleMusicHapticsActive = active
        if !active {
            isrcTask?.cancel()
            isrcTask = nil
            appleMusicHapticsResolving = false
            systemHapticsPlaying = false
            systemHapticsPlayingCode = nil
            appleMusicHapticsTrackAvailable = nil
            recheckedAvailabilityTrackId = nil
            syncSystemHapticsSuppression()
            return
        }
        if let track = current {
            let code = currentIsrc(for: track)
            if let code, appleMusicHapticsIsrc != code {
                appleMusicHapticsIsrc = code
            }
            if changed {
                systemHapticsPlaying = false
                systemHapticsPlayingCode = nil
                appleMusicHapticsTrackAvailable = nil
                recheckedAvailabilityTrackId = nil
                if let code {
                    resolvedIsrc = (track.id, code)
                    appleMusicHapticsIsrc = code
                    refreshNowPlaying()
                    checkCachedAppleHaptic(for: track, cachedIsrc: code)
                } else {
                    loadIsrc(for: track)
                }
            } else if code == nil && isrcTask == nil {
                loadIsrc(for: track)
            } else if let code, appleMusicHapticsTrackAvailable == nil && !systemHapticsPlaying && isrcTask == nil && recheckedAvailabilityTrackId != track.id {
                recheckedAvailabilityTrackId = track.id
                checkCachedAppleHaptic(for: track, cachedIsrc: code)
            }
        }
        syncSystemHapticsSuppression()
    }

    private func loadIsrc(for track: Track) {
        guard #available(iOS 18.0, *) else { return }
        appleMusicHapticsActive = MAMusicHapticsManager.shared.isActive
        isrcTask?.cancel()
        isrcTask = nil
        systemHapticsPlaying = false
        systemHapticsPlayingCode = nil
        recheckedAvailabilityTrackId = nil
        appleMusicHapticsTrackAvailable = nil
        appleMusicHapticsResolving = false
        if let cached = TrackISRC.cached(for: track) {
            resolvedIsrc = (track.id, cached)
            appleMusicHapticsIsrc = cached
            refreshNowPlaying()
            syncSystemHapticsSuppression()
            if appleMusicHapticsActive {
                checkCachedAppleHaptic(for: track, cachedIsrc: cached)
            }
            return
        }
        resolvedIsrc = (track.id, nil)
        appleMusicHapticsIsrc = nil
        syncSystemHapticsSuppression()
        guard !track.isPrivate, track.mediaType == nil || track.mediaType == "music" else {
            appleMusicHapticsTrackAvailable = false
            syncSystemHapticsSuppression()
            return
        }
        resolveAndPickAppleHapticIsrc(for: track, excludedIsrc: nil)
    }

    @available(iOS 18.0, *)
    private func checkCachedAppleHaptic(for track: Track, cachedIsrc: String) {
        let trackId = track.id
        isrcTask = Task { [weak self] in
            let available = await Self.checkAppleHapticWithTimeout(isrc: cachedIsrc, timeoutSeconds: 5.0)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.current?.id == trackId else { return }
                self.isrcTask = nil
                if available == true {
                    self.appleMusicHapticsTrackAvailable = true
                    self.syncSystemHapticsSuppression()
                } else if available == false {
                    self.resolveAndPickAppleHapticIsrc(for: track, excludedIsrc: cachedIsrc)
                } else {
                    self.appleMusicHapticsResolving = false
                    if self.appleMusicHapticsTrackAvailable != true {
                        self.appleMusicHapticsTrackAvailable = self.systemHapticsPlaying ? true : nil
                    }
                    self.syncSystemHapticsSuppression()
                }
            }
        }
    }

    @available(iOS 18.0, *)
    private func resolveAndPickAppleHapticIsrc(for track: Track, excludedIsrc: String?) {
        appleMusicHapticsResolving = true
        syncSystemHapticsSuppression()
        let background = UIApplication.shared.beginBackgroundTask(withName: "tune.isrc")
        isrcTask = Task { [weak self] in
            defer {
                if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            }
            var yandexIsrc: String?
            if excludedIsrc == nil, track.isrc == nil, !track.isPrivate,
               !TuneCatalogID.isSyntheticTrack(track.id), !Connectivity.shared.offline {
                yandexIsrc = (try? await API.shared.tracks(ids: [track.id]).first?.isrc) ?? nil
            }
            guard !Task.isCancelled else { return }

            let direct = excludedIsrc == nil
                ? (TrackISRC.normalize(track.isrc) ?? TrackISRC.normalize(yandexIsrc))
                : nil

            if let direct {
                TrackISRC.remember(trackId: track.id, isrc: direct)
                let shouldCheckApple = await MainActor.run { () -> Bool in
                    guard let self, self.current?.id == track.id else { return false }
                    self.resolvedIsrc = (track.id, direct)
                    self.appleMusicHapticsIsrc = direct
                    self.refreshNowPlaying()
                    self.syncSystemHapticsSuppression()
                    return self.appleMusicHapticsActive
                }
                guard shouldCheckApple else {
                    await MainActor.run {
                        guard let self, self.current?.id == track.id else { return }
                        self.isrcTask = nil
                        self.appleMusicHapticsResolving = false
                        self.syncSystemHapticsSuppression()
                    }
                    return
                }
                let status = await Self.checkAppleHapticWithTimeout(isrc: direct, timeoutSeconds: 5.0)
                guard !Task.isCancelled else { return }
                if status == true || status == nil {
                    await MainActor.run {
                        guard let self, self.current?.id == track.id else { return }
                        self.isrcTask = nil
                        self.appleMusicHapticsResolving = false
                        if status == true || self.systemHapticsPlaying {
                            self.appleMusicHapticsTrackAvailable = true
                            Log.shared.add("haptics: Apple Music Haptics найден (\(direct))")
                        } else if self.appleMusicHapticsTrackAvailable != true {
                            self.appleMusicHapticsTrackAvailable = nil
                            Log.shared.add("haptics: таймаут проверки Apple Music Haptics (\(direct))")
                        }
                        self.syncSystemHapticsSuppression()
                    }
                    return
                }
            }

            let rawCandidates = await TrackISRC.resolveCandidates(track, extraDirectIsrc: direct)
            guard !Task.isCancelled else { return }
            let candidates = Array(rawCandidates.filter { $0 != excludedIsrc && $0 != direct }.prefix(4))

            if let primary = candidates.first {
                await MainActor.run {
                    guard let self, self.current?.id == track.id else { return }
                    self.resolvedIsrc = (track.id, primary)
                    self.appleMusicHapticsIsrc = primary
                    self.refreshNowPlaying()
                    self.syncSystemHapticsSuppression()
                }
            }
            let publishedCode = candidates.first ?? direct

            var matchedIsrc: String?
            var timedOut = false
            for code in candidates {
                guard !Task.isCancelled else { return }
                let status = await Self.checkAppleHapticWithTimeout(isrc: code, timeoutSeconds: 5.0)
                if status == true {
                    matchedIsrc = code
                    break
                } else if status == nil {
                    timedOut = true
                    break
                }
            }
            guard !Task.isCancelled else { return }

            let finalIsrc = matchedIsrc ?? candidates.first ?? direct ?? excludedIsrc
            if let cachedCode = matchedIsrc ?? candidates.first {
                TrackISRC.remember(trackId: track.id, isrc: cachedCode)
            }
            await MainActor.run {
                guard let self, self.current?.id == track.id else { return }
                self.isrcTask = nil
                self.appleMusicHapticsResolving = false
                self.resolvedIsrc = (track.id, finalIsrc)
                self.appleMusicHapticsIsrc = finalIsrc
                if timedOut && matchedIsrc == nil {
                    if self.appleMusicHapticsTrackAvailable != true {
                        self.appleMusicHapticsTrackAvailable = self.systemHapticsPlaying ? true : nil
                    }
                    Log.shared.add("haptics: таймаут проверки Apple Music Haptics (\(finalIsrc ?? "нет"))")
                } else {
                    let available = matchedIsrc != nil || self.systemHapticsPlaying
                    if self.appleMusicHapticsTrackAvailable != true || available {
                        self.appleMusicHapticsTrackAvailable = available
                    }
                    if let matchedIsrc {
                        Log.shared.add("haptics: Apple Music Haptics найден (\(matchedIsrc))")
                    } else {
                        Log.shared.add("haptics: нет дорожки Apple Music Haptics (кандидатов: \(candidates.count))")
                    }
                }
                self.syncSystemHapticsSuppression()
                if finalIsrc != publishedCode {
                    self.refreshNowPlaying()
                }
            }
        }
    }

    @available(iOS 18.0, *)
    private nonisolated static func prefetchVerifiedIsrc(for track: Track) async {
        guard !track.isPrivate, track.mediaType == nil || track.mediaType == "music" else { return }
        var yandexIsrc: String?
        if track.isrc == nil, !TuneCatalogID.isSyntheticTrack(track.id) {
            yandexIsrc = (try? await API.shared.tracks(ids: [track.id]).first?.isrc) ?? nil
        }
        let direct = TrackISRC.normalize(track.isrc) ?? TrackISRC.normalize(yandexIsrc)
        if let direct {
            TrackISRC.remember(trackId: track.id, isrc: direct)
            let status = await checkAppleHapticWithTimeout(isrc: direct, timeoutSeconds: 5.0)
            if status == true || status == nil { return }
        }
        let candidates = await TrackISRC.resolveCandidates(track, extraDirectIsrc: direct)
        for code in candidates.filter({ $0 != direct }).prefix(4) {
            let status = await checkAppleHapticWithTimeout(isrc: code, timeoutSeconds: 5.0)
            if status == true {
                TrackISRC.remember(trackId: track.id, isrc: code)
                return
            } else if status == nil {
                break
            }
        }
        if direct == nil, let fallback = candidates.first {
            TrackISRC.remember(trackId: track.id, isrc: fallback)
        }
    }

    @available(iOS 18.0, *)
    private nonisolated static func checkAppleHapticWithTimeout(isrc: String, timeoutSeconds: Double = 5.0) async -> Bool? {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false
            func complete(_ value: Bool?) {
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    return
                }
                finished = true
                lock.unlock()
                continuation.resume(returning: value)
            }
            MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: isrc) { available in
                complete(available)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                complete(nil)
            }
        }
    }

    private func syncSystemHapticsSuppression() {
        let currentCode = current.flatMap(currentIsrc(for:))
        let systemHandling = appleMusicHapticsActive && (
            systemHapticsPlaying ||
            appleMusicHapticsResolving ||
            appleMusicHapticsTrackAvailable == true ||
            (appleMusicHapticsTrackAvailable == nil && currentCode != nil)
        )
        audioEffects.setSuppressedBySystem(systemHandling)
    }

    private func loadArtwork(_ track: Track) {
        if artwork?.id == track.id { return }
        Task { [weak self] in
            guard let image = await ImageLoader.shared.load(cover: track.cover, trackId: track.id, side: 800) else { return }
            guard let self, self.current?.id == track.id else { return }
            self.artwork = (track.id, Self.makeArtwork(image))
            self.refreshNowPlaying()
        }
    }

    /// Система зовёт обработчик обложки из своего потока, поэтому он создаётся вне главного актора.
    private nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// Очередь для снимков экрана: ничего не играет и не грузится.
    func showDemo(_ tracks: [Track], name: String) {
        guard tracks.count > 2 else { return }
        queue = tracks
        index = 2
        contextName = name
        mark("various", nil, name)
        // На снимке главной играет волна по настроению, на полке — альбом.
        if Demo.screen == "home", let wave = Demo.data.waves.first {
            contextName = wave.title
            mark("radio", wave.id, wave.title, color: wave.color)
        } else if Demo.screen == "shelf", let album = Demo.data.releases.first {
            contextName = album.title
            mark("album", album.id, album.title)
        }
        isPlaying = true
        progress.duration = tracks[2].duration
        progress.position = tracks[2].duration * 0.37
        loadArtwork(tracks[2])
    }

    // MARK: - Сохранение очереди между запусками

    private struct Saved: Codable {
        var queue: [Track]
        var name: String
        /// Откуда играла очередь: после перезапуска на главной и в списках видно, что играет.
        var kind: String?
        var item: String?
        var color: String? = nil
        /// Волна: её сессия и затравки, чтобы она продолжилась и после перезапуска.
        var session: String?
        var seeds: [String]?
    }

    private func saveQueue() {
        if Demo.on { return }
        let saved = Saved(queue: queue, name: contextName, kind: now.kind, item: now.item, color: now.color, session: wave, seeds: waveSeeds)
        Task.detached(priority: .utility) { Storage.save(saved, "player.json") }
        savePosition()
    }

    private func savePosition() {
        lastSave = Date()
        UserDefaults.standard.set(index, forKey: "playerIndex")
        UserDefaults.standard.set(progress.position, forKey: "playerPosition")
    }

    private func restore() {
        if Demo.on { return }
        guard let saved: Saved = Storage.load("player.json"), !saved.queue.isEmpty else { return }
        queue = saved.queue
        contextName = saved.name
        let kind = saved.kind.flatMap { $0.isEmpty ? nil : $0 } ?? "various"
        context = PlayContext(kind: kind, item: saved.item, name: saved.name)
        mark(kind, saved.item, saved.name, color: saved.color)
        if kind == "radio" {
            wave = saved.session
            waveSeeds = saved.seeds ?? []
            if wave == nil, !waveSeeds.isEmpty { offlineWave = WaveRequest(seeds: waveSeeds, name: saved.name, color: saved.color) }
        }
        index = min(max(UserDefaults.standard.integer(forKey: "playerIndex"), 0), saved.queue.count - 1)
        let position = UserDefaults.standard.double(forKey: "playerPosition")
        progress.position = position
        progress.duration = queue[index].duration
        pendingSeek = position
    }
}
