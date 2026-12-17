import Foundation
import Network

/// Скачанные треки. Файлы лежат в Application Support/Tune/Tracks и играют без сети.
@MainActor
final class Downloads: ObservableObject {
    static let shared = Downloads()

    struct Entry: Codable, Equatable {
        var track: Track
        var file: String
        var bytes: Int64
        var date: Date
        var version: TrackFiles.Version? = nil
        var sourceURL: String? = nil
        var audioRev: String? = nil
        var audioDurationMs: Int? = nil
        var externalSource: String? = nil
    }

    struct FailedItem: Codable, Equatable, Identifiable {
        var track: Track
        var error: String? = nil
        var attempts: Int = 1
        var exhausted: Bool = false

        var id: String { track.id }
    }

    /// То, что переживает перезапуск: недокачанное и то, что скачать не вышло.
    private struct Pending: Codable {
        var queue: [Track]
        var failed: [Track]? = nil
        var failedItems: [FailedItem]? = nil
        var exhaustedIds: [String]? = nil
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var downloadedIds = Set<String>()
    /// Ход загрузок: номер трека → доля от 0 до 1. Ждущие своей очереди — 0.
    @Published private(set) var active: [String: Double] = [:]
    /// Очередь по порядку: и те, что качаются сейчас, и ждущие.
    @Published private(set) var queue: [Track] = []
    /// Треки, которые скачать не удалось: их можно повторить.
    @Published private(set) var failedItems: [FailedItem] = []
    var failed: [Track] { failedItems.map(\.track) }
    @Published private(set) var paused = false
    /// Сеть платная (сотовая или раздача с телефона).
    @Published private(set) var cellular = false

    private var files: [String: String] = [:]
    private var running: Set<String> = []
    private var replaceIDs: Set<String> = []
    private var exhaustedIds: Set<String> = []
    private let parallel = 2
    private var pendingAssets: Set<String> = []
    private var checkedLyrics: [String: String] = [:]
    private var activeAssets: Set<String> = []
    private var deferredAssets: Set<String> = []
    private let assetParallel = 2
    private let monitor = NWPathMonitor()

    var tracks: [Track] { entries.map(\.track) }
    var totalBytes: Int64 { entries.reduce(0) { $0 + $1.bytes } }

    func tracks(forArtist id: String, name: String) -> [Track] {
        tracks.filter { track in
            track.artistList.contains { artist in
                (!id.isEmpty && artist.id == id) ||
                    (!name.isEmpty && artist.name.caseInsensitiveCompare(name) == .orderedSame)
            } || (!name.isEmpty && track.artists.localizedCaseInsensitiveContains(name))
        }
    }

    func tracks(forAlbum id: String) -> [Track] {
        guard !id.isEmpty else { return [] }
        return tracks.filter { $0.albumId == id }
    }

    /// Загрузки ждут Wi-Fi: так выбрано в настройках.
    var holding: Bool { Settings.wifiOnly && cellular }

    private init() {
        let saved: [Entry] = Storage.load("downloads.json") ?? []
        // Запись без файла бесполезна: например, после восстановления из копии.
        entries = saved.filter { FileManager.default.fileExists(atPath: Storage.tracks.appendingPathComponent($0.file).path) }
        for entry in entries { files[entry.track.id] = entry.file }
        downloadedIds = Set(files.keys)

        if Demo.on {
            if Demo.screen == "downloads" {
                let sample = Demo.data.tracks
                queue = Array(sample.prefix(4))
                failedItems = Array(sample.dropFirst(4).prefix(2)).map {
                    FailedItem(track: $0, error: "Не найден", attempts: 2, exhausted: true)
                }
                for (index, track) in queue.enumerated() { active[track.id] = [0.62, 0.18][safe: index] ?? 0 }
                running = Set(queue.prefix(2).map(\.id))
            }
            return
        }

        if let pending = Storage.load("download-queue.json", as: Pending.self) {
            queue = pending.queue.filter { files[$0.id] == nil }
            let restored = pending.failedItems ?? (pending.failed ?? []).map {
                FailedItem(track: $0, error: nil, attempts: 1, exhausted: false)
            }
            failedItems = restored.filter { files[$0.id] == nil }
            exhaustedIds = Set(pending.exhaustedIds ?? []).subtracting(files.keys)
            for track in queue { active[track.id] = 0 }
        }
        pendingAssets = Set(Storage.load("download-assets.json", as: [String].self) ?? [])
        checkedLyrics = Storage.load("lyrics-checked.json", as: [String: String].self) ?? [:]
        let validIDs = Set(entries.map(\.track.id))
        let prunedPending = pendingAssets.intersection(validIDs)
        if prunedPending != pendingAssets {
            pendingAssets = prunedPending
            saveAssets()
        }
        BackgroundFetcher.shared.start()
        let center = NotificationCenter.default
        center.addObserver(forName: Uncensor.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncReplacements() }
        }
        center.addObserver(forName: MetadataOverrides.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncReplacements() }
        }
        monitor.pathUpdateHandler = { path in
            let expensive = path.isExpensive
            Task { @MainActor in
                let downloads = Downloads.shared
                if downloads.cellular != expensive { downloads.cellular = expensive }
                downloads.pump()
                downloads.resumeAssets()
                downloads.syncReplacements()
            }
        }
        monitor.start(queue: DispatchQueue(label: "tune.network"))
        Task { @MainActor [weak self] in
            await self?.backfillLocalMetadata()
            self?.resumeAssets()
            self?.syncReplacements()
        }
    }

    func has(_ id: String) -> Bool {
        files[id] != nil
    }

    func fileURL(for id: String) -> URL? {
        guard let file = files[id] else { return nil }
        if !Connectivity.shared.offline,
           let entry = entries.first(where: { $0.track.id == id }),
           replaceIDs.contains(id) || isAudioStale(entry) {
            return nil
        }
        return Storage.tracks.appendingPathComponent(file)
    }

    private func removeUncensoredStreamCache(for id: String) {
        TrackFiles.remove(id: id, in: Storage.stream)
        TrackFiles.remove(id: TrackFiles.Version.uncensored.cacheID(id), in: Storage.stream)
        if let tag = Uncensor.shared.audioCacheTag(for: id) {
            TrackFiles.remove(id: TrackFiles.Version.uncensored.cacheID(id, tag: tag), in: Storage.stream)
        }
    }

    private func isAudioStale(_ entry: Entry) -> Bool {
        let id = entry.track.id
        guard Uncensor.shared.localAudio(id) == nil,
              MetadataOverrides.shared.value(.track, id)?.usePlugin != false,
              let currentURL = Uncensor.shared.canonicalAudioURL(for: id) else {
            return false
        }
        let savedVersion = entry.version ?? ((entry.track.uncensored || entry.track.isCatalog) ? .uncensored : .yandex)
        if savedVersion != .uncensored { return true }
        if let savedURL = entry.sourceURL, savedURL != currentURL { return true }
        if entry.sourceURL == nil && Uncensor.shared.isCatalogTrack(id) && !entry.track.isCatalog { return true }
        if let currentRev = Uncensor.shared.canonicalAudioRev(for: id), entry.audioRev != currentRev { return true }
        let savedDur = entry.audioDurationMs ?? entry.track.durationMs
        if savedDur > 0, let currentDur = Uncensor.shared.canonicalAudioDurationMs(for: id), currentDur > 0,
           abs(savedDur - currentDur) > 2000 {
            return true
        }
        return false
    }

    func version(for id: String) -> TrackFiles.Version? {
        guard let entry = entries.first(where: { $0.track.id == id }) else { return nil }
        return entry.version ?? ((entry.track.uncensored || entry.track.isCatalog) ? .uncensored : .yandex)
    }

    func externalSource(for id: String) -> ExternalAudioSource? {
        guard let raw = entries.first(where: { $0.track.id == id })?.externalSource else { return nil }
        return ExternalAudioSource(rawValue: raw)
    }

    func isBusy(_ id: String) -> Bool {
        active[id] != nil
    }

    /// Качается прямо сейчас, а не ждёт очереди.
    func isRunning(_ id: String) -> Bool {
        running.contains(id)
    }

    func download(_ track: Track) {
        download([track], automatic: false)
    }

    func download(_ list: [Track], automatic: Bool = false) {
        var added = false
        for track in list where !has(track.id) && active[track.id] == nil
            && !(track.unavailable && !track.uncensored && !track.isCatalog && !Uncensor.shared.hasAudio(track.id)
                && !(Settings.externalFallback && !track.title.isEmpty)) {
            if automatic && (exhaustedIds.contains(track.id) || failedItems.first(where: { $0.id == track.id })?.exhausted == true) {
                continue
            }
            if !automatic {
                exhaustedIds.remove(track.id)
                failedItems.removeAll { $0.id == track.id }
            }
            active[track.id] = 0
            queue.append(track)
            added = true
        }
        guard added else { return }
        savePending()
        pump()
    }

    /// Новые лайки скачиваются сами, если это включено в настройках.
    func auto(_ list: [Track]) {
        guard Settings.autoLikes, !Demo.on else { return }
        download(list, automatic: true)
    }

    /// Плейлист помечен «скачивать автоматически»: всё новое в нём скачивается само.
    func autoPlaylist(_ playlist: Playlist, _ tracks: [Track]) {
        guard !Demo.on, Settings.isAutoDownloadPlaylist(playlist, ownUid: Session.shared.profile?.uid) else { return }
        download(tracks, automatic: true)
    }

    /// После запуска: проверяет помеченные плейлисты и докачивает то, чего ещё нет.
    func syncPlaylists() async {
        guard !Demo.on else { return }
        let session = Session.shared
        let ownUid = session.profile?.uid
        let targets = (session.playlists + session.likedPlaylists).filter {
            Settings.isAutoDownloadPlaylist($0, ownUid: ownUid)
        }
        guard !targets.isEmpty else { return }
        for playlist in targets {
            if let tracks = try? await API.shared.playlistTracks(playlist) { download(tracks, automatic: true) }
        }
    }

    /// Настройки загрузок поменялись: пересчитать, можно ли качать.
    func settingsChanged() {
        objectWillChange.send()
        pump()
        resumeAssets()
        syncReplacements()
    }

    /// Проверяет обложки и тексты для скачанных треков (включая старые загрузки и смену настроек).
    func resumeAssets() {
        guard !Demo.on, !Connectivity.shared.offline, !holding else { return }
        deferredAssets.removeAll()
        let key = ExternalLyrics.settingsKey
        var changed = false
        for entry in entries {
            let id = entry.track.id
            if !API.hasSavedLyrics(for: entry.track), checkedLyrics[id] != key {
                if pendingAssets.insert(id).inserted { changed = true }
            }
        }
        if changed { saveAssets() }
        pumpAssets()
    }

    func pause() {
        paused = true
    }

    func resume() {
        paused = false
        pump()
    }

    /// Убирает из очереди всё, что ещё не начало качаться.
    func cancelAll() {
        for track in queue where !running.contains(track.id) { active[track.id] = nil }
        queue.removeAll { !running.contains($0.id) }
        paused = false
        savePending()
    }

    func cancel(_ id: String) {
        guard !running.contains(id) else { return }
        queue.removeAll { $0.id == id }
        active[id] = nil
        savePending()
    }

    func retry(_ id: String) {
        guard let item = failedItems.first(where: { $0.id == id }) else { return }
        download([item.track], automatic: false)
    }

    func dismissFailed(_ id: String) {
        failedItems.removeAll { $0.id == id }
        savePending()
    }

    func retryFailed() {
        let list = failedItems.map(\.track)
        failedItems = []
        exhaustedIds.subtract(list.map(\.id))
        download(list, automatic: false)
    }

    func forgetFailed() {
        failedItems = []
        savePending()
    }

    func reconcileCatalogLifecycle(activeTracks: Set<String>, redirects: [String: String]) {
        guard !Demo.on, !entries.isEmpty else { return }
        let existingIDs = Set(entries.map(\.track.id))
        var toRemove: [String] = []
        var toDownload: [String] = []
        for entry in entries {
            let id = entry.track.id
            if Uncensor.shared.localAudio(id) != nil { continue }
            if let newID = redirects[id] {
                toRemove.append(id)
                if !existingIDs.contains(newID), !toDownload.contains(newID) {
                    toDownload.append(newID)
                }
            } else if TuneCatalogID.isSyntheticTrack(id), !activeTracks.contains(id) {
                toRemove.append(id)
            }
        }
        guard !toRemove.isEmpty else { return }
        for id in toRemove {
            removeUncensoredStreamCache(for: id)
            queue.removeAll { $0.id == id }
            replaceIDs.remove(id)
            active[id] = nil
            remove(id)
        }
        savePending()
        if !toDownload.isEmpty, !Connectivity.shared.offline, !Settings.offlineMode {
            Task { @MainActor in
                if let resolved = try? await API.shared.tracks(ids: toDownload), !resolved.isEmpty {
                    Downloads.shared.download(resolved)
                }
            }
        }
    }

    func syncReplacements() {
        guard !Demo.on, !entries.isEmpty else { return }
        var metaChanged = false
        var queued = false
        for i in entries.indices {
            let oldEntry = entries[i]
            let id = oldEntry.track.id
            let preservedDuration = oldEntry.audioDurationMs ?? oldEntry.track.durationMs
            let refreshed = Uncensor.shared.refreshTrackMetadata(oldEntry.track)
            if refreshed != oldEntry.track {
                entries[i].track = refreshed
                if entries[i].audioDurationMs == nil && preservedDuration > 0 {
                    entries[i].audioDurationMs = preservedDuration
                }
                metaChanged = true
            }
            guard Uncensor.shared.localAudio(id) == nil,
                  MetadataOverrides.shared.value(.track, id)?.usePlugin != false else { continue }
            guard let currentURL = Uncensor.shared.canonicalAudioURL(for: id) else { continue }
            let savedVersion = oldEntry.version ?? ((oldEntry.track.uncensored || oldEntry.track.isCatalog) ? .uncensored : .yandex)
            let needsAudio = isAudioStale(oldEntry)
            if needsAudio {
                removeUncensoredStreamCache(for: id)
                if !Connectivity.shared.offline, !holding, !paused, active[id] == nil, !replaceIDs.contains(id) {
                    replaceIDs.insert(id)
                    active[id] = 0
                    failedItems.removeAll { $0.id == id }
                    queue.append(refreshed)
                    queued = true
                }
            } else if savedVersion == .uncensored {
                if oldEntry.sourceURL == nil {
                    entries[i].sourceURL = currentURL
                    metaChanged = true
                }
                if oldEntry.audioDurationMs == nil && preservedDuration > 0 {
                    entries[i].audioDurationMs = preservedDuration
                    metaChanged = true
                }
            }
        }
        if metaChanged { save() }
        if queued {
            savePending()
            pump()
        }
    }

    private func pump() {
        guard !Demo.on, !paused, !holding else { return }
        while running.count < parallel, let track = queue.first(where: { !running.contains($0.id) }) {
            running.insert(track.id)
            Task {
                await fetch(track)
                running.remove(track.id)
                replaceIDs.remove(track.id)
                queue.removeAll { $0.id == track.id }
                active[track.id] = nil
                savePending()
                pump()
            }
        }
    }

    private func downloadExternal(_ track: Track, progress: @escaping (Double) -> Void) async throws -> (URL, ExternalAudioSource) {
        let cacheID = "ext-\(track.id)"
        if let cached = TrackFiles.existing(id: cacheID, in: Storage.stream) {
            let source = TrackSource(urls: [cached], key: nil, needsFile: false)
            let file = try await TrackFiles.download(id: track.id, from: source, to: Storage.tracks, progress: progress)
            TrackFiles.remove(id: cacheID, in: Storage.stream)
            let src = ExternalAudio.shared.savedSource(track.id) ?? .lMusic
            return (file, src)
        }
        let (hit, file) = try await ExternalAudio.shared.resolveAndDownload(track) { candidateHit in
            if candidateHit.isHls {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp3")
                defer { try? FileManager.default.removeItem(at: temp) }
                try await ExternalAudio.shared.downloadHlsAudio(m3u8URL: candidateHit.url, headers: candidateHit.headers, to: temp)
                guard let ext = TrackFiles.format(of: temp) else {
                    throw TuneError("Файл трека не похож на аудио")
                }
                TrackFiles.remove(id: track.id, in: Storage.tracks)
                let target = Storage.tracks.appendingPathComponent("\(track.id).\(ext)")
                try FileManager.default.moveItem(at: temp, to: target)
                progress(1)
                return target
            } else {
                let source = TrackSource(urls: [candidateHit.url], key: nil, needsFile: true, headers: candidateHit.headers)
                return try await TrackFiles.download(id: track.id, from: source, to: Storage.tracks, progress: progress)
            }
        }
        return (file, hit.source)
    }

    private func fetch(_ track: Track) async {
        do {
            let reportProgress: (Double) -> Void = { value in
                Task { @MainActor [weak self] in
                    // Экран перерисовывается не на каждый пакет, а раз в 4 %.
                    guard let self, let shown = self.active[track.id], value - shown >= 0.04 else { return }
                    self.active[track.id] = value
                }
            }
            let file: URL
            let sourceVersion: TrackFiles.Version
            let extSource: ExternalAudioSource?
            if let pinned = ExternalAudio.shared.pinnedFileURL(track.id) {
                let source = TrackSource(urls: [pinned], key: nil, needsFile: false)
                file = try await TrackFiles.download(id: track.id, from: source, to: Storage.tracks, progress: reportProgress)
                sourceVersion = .yandex
                extSource = ExternalAudio.shared.pinnedRecord(track.id)?.source ?? ExternalAudio.shared.savedSource(track.id) ?? .lMusic
            } else if track.unavailable && !track.uncensored && !track.isCatalog && !Uncensor.shared.hasAudio(track.id) {
                guard Settings.externalFallback else { throw TuneError("Трек недоступен") }
                let (extFile, src) = try await downloadExternal(track, progress: reportProgress)
                file = extFile
                sourceVersion = .yandex
                extSource = src
            } else {
                do {
                    let source = try await TrackFiles.source(for: track, quality: Settings.downloadQuality)
                    file = try await TrackFiles.download(id: track.id, from: source, to: Storage.tracks, progress: reportProgress)
                    sourceVersion = source.version
                    extSource = nil
                } catch let err {
                    if err is CancellationError { throw err }
                    if let apiErr = err as? APIError {
                        if apiErr.isNetwork { throw err }
                        if case .needLogin = apiErr { throw err }
                    }
                    if Settings.externalFallback && !track.isCatalog && !track.title.isEmpty {
                        let (extFile, src) = try await downloadExternal(track, progress: reportProgress)
                        file = extFile
                        sourceVersion = .yandex
                        extSource = src
                    } else {
                        throw err
                    }
                }
            }
            var updatedTrack = Uncensor.shared.refreshTrackMetadata(track)
            if updatedTrack.durationMs <= 0 || extSource != nil,
               let probedMs = await TrackFiles.probeDurationMs(url: file), probedMs > 0 {
                if updatedTrack.durationMs <= 0 {
                    updatedTrack.durationMs = probedMs
                }
            }
            let canonURL = sourceVersion == .uncensored ? Uncensor.shared.canonicalAudioURL(for: track.id) : nil
            let canonRev = sourceVersion == .uncensored ? Uncensor.shared.canonicalAudioRev(for: track.id) : nil
            let canonDur = sourceVersion == .uncensored
                ? (Uncensor.shared.canonicalAudioDurationMs(for: track.id) ?? (updatedTrack.durationMs > 0 ? updatedTrack.durationMs : nil))
                : (updatedTrack.durationMs > 0 ? updatedTrack.durationMs : nil)
            await ImageLoader.shared.pin(updatedTrack.cover)
            if let embeddedURI = await ImageLoader.shared.saveEmbeddedArtwork(trackId: updatedTrack.id, from: file, alsoPinCover: updatedTrack.cover),
               updatedTrack.cover == nil || updatedTrack.cover?.isEmpty == true {
                updatedTrack.cover = embeddedURI
            }
            let bytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if let existingIndex = entries.firstIndex(where: { $0.track.id == track.id }) {
                let keptDate = entries[existingIndex].date
                entries[existingIndex] = Entry(
                    track: updatedTrack,
                    file: file.lastPathComponent,
                    bytes: bytes,
                    date: keptDate,
                    version: sourceVersion,
                    sourceURL: canonURL,
                    audioRev: canonRev,
                    audioDurationMs: canonDur,
                    externalSource: extSource?.rawValue
                )
            } else {
                entries.insert(
                    Entry(
                        track: updatedTrack,
                        file: file.lastPathComponent,
                        bytes: bytes,
                        date: Date(),
                        version: sourceVersion,
                        sourceURL: canonURL,
                        audioRev: canonRev,
                        audioDurationMs: canonDur,
                        externalSource: extSource?.rawValue
                    ),
                    at: 0
                )
            }
            files[track.id] = file.lastPathComponent
            downloadedIds.insert(track.id)
            exhaustedIds.remove(track.id)
            failedItems.removeAll { $0.id == track.id }
            removeUncensoredStreamCache(for: track.id)
            TrackFiles.remove(id: "ext-\(track.id)", in: Storage.stream)
            pendingAssets.insert(track.id)
            deferredAssets.remove(track.id)
            checkedLyrics.removeValue(forKey: track.id)
            save()
            saveAssets()
            pumpAssets()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Log.shared.add("загрузка: \(track.id): \(message)")
            let existingIndex = failedItems.firstIndex(where: { $0.id == track.id })
            let prevAttempts = existingIndex.map { failedItems[$0].attempts } ?? 0
            let nextAttempts = prevAttempts + 1
            let lowered = message.lowercased()
            let notFound = lowered.contains("не найден") || lowered.contains("недоступ") || lowered.contains("not found")
            let exhausted = nextAttempts >= (notFound ? 2 : 3)
            if exhausted { exhaustedIds.insert(track.id) }
            let item = FailedItem(track: track, error: message, attempts: nextAttempts, exhausted: exhausted)
            if let existingIndex {
                failedItems[existingIndex] = item
            } else {
                failedItems.append(item)
            }
        }
    }

    private func backfillLocalMetadata() async {
        guard !Demo.on, !entries.isEmpty else { return }
        var changed = false
        for idx in entries.indices {
            let file = Storage.tracks.appendingPathComponent(entries[idx].file)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            if entries[idx].track.durationMs <= 0, let probed = await TrackFiles.probeDurationMs(url: file), probed > 0 {
                entries[idx].track.durationMs = probed
                if (entries[idx].audioDurationMs ?? 0) <= 0 { entries[idx].audioDurationMs = probed }
                changed = true
            }
            let cover = entries[idx].track.cover
            if cover == nil || cover?.isEmpty == true {
                if let embedded = await ImageLoader.shared.saveEmbeddedArtwork(trackId: entries[idx].track.id, from: file) {
                    entries[idx].track.cover = embedded
                    changed = true
                }
            }
        }
        if changed { save() }
    }

    private func pumpAssets() {
        guard !Demo.on, !Connectivity.shared.offline, !holding else { return }
        while activeAssets.count < assetParallel,
              let entry = entries.first(where: {
                  pendingAssets.contains($0.track.id) &&
                  !activeAssets.contains($0.track.id) &&
                  !deferredAssets.contains($0.track.id)
              }) {
            let track = entry.track
            let key = ExternalLyrics.settingsKey
            activeAssets.insert(track.id)
            Task(priority: .utility) { [weak self] in
                async let cover: Void = ImageLoader.shared.pin(track.cover)
                let done = await API.shared.prefetchLyrics(for: track)
                await cover
                await MainActor.run {
                    guard let self else { return }
                    self.activeAssets.remove(track.id)
                    if done {
                        self.pendingAssets.remove(track.id)
                        self.deferredAssets.remove(track.id)
                        if self.has(track.id) {
                            self.checkedLyrics[track.id] = key
                        }
                        self.saveAssets()
                    } else {
                        self.deferredAssets.insert(track.id)
                    }
                    self.pumpAssets()
                }
            }
        }
    }

    func remove(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.track.id == id }) else { return }
        let entry = entries.remove(at: index)
        files[id] = nil
        downloadedIds.remove(id)
        pendingAssets.remove(id)
        deferredAssets.remove(id)
        checkedLyrics.removeValue(forKey: id)
        try? FileManager.default.removeItem(at: Storage.tracks.appendingPathComponent(entry.file))
        // Обложка могла быть общей с другим скачанным треком альбома.
        if !entries.contains(where: { $0.track.cover == entry.track.cover }) {
            ImageLoader.shared.unpin(entry.track.cover)
        }
        save()
        saveAssets()
    }

    func removeAll() {
        cancelAll()
        failedItems = []
        exhaustedIds.removeAll()
        entries.removeAll()
        files.removeAll()
        downloadedIds.removeAll()
        pendingAssets.removeAll()
        deferredAssets.removeAll()
        checkedLyrics.removeAll()
        Storage.clear(Storage.tracks)
        Storage.clear(Storage.covers)
        save()
        savePending()
        saveAssets()
    }

    func updateUploadedMetadata(id: String, title: String, artist: String) {
        guard let index = entries.firstIndex(where: { $0.track.id == id }) else { return }
        entries[index].track = entries[index].track.withUploadedMetadata(title: title, artist: artist)
        save()
    }

    private func save() {
        let snapshot = entries
        Task.detached(priority: .utility) { Storage.save(snapshot, "downloads.json") }
    }

    private func savePending() {
        if Demo.on { return }
        let snapshot = Pending(queue: queue, failed: nil, failedItems: failedItems, exhaustedIds: Array(exhaustedIds))
        Task.detached(priority: .utility) { Storage.save(snapshot, "download-queue.json") }
    }

    private func saveAssets() {
        if Demo.on { return }
        let pendingSnapshot = Array(pendingAssets)
        let checkedSnapshot = checkedLyrics
        Task.detached(priority: .utility) {
            Storage.save(pendingSnapshot, "download-assets.json")
            Storage.save(checkedSnapshot, "lyrics-checked.json")
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
