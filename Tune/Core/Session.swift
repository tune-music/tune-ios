import Combine
import Foundation
import UIKit
import WebKit

/// Аккаунт и коллекция. Последнее состояние хранится на диске: приложение открывается
/// и без сети.
@MainActor
final class Session: ObservableObject {
    static let shared = Session()

    private struct Saved: Codable {
        var profile: Profile?
        var liked: [String]
        var playlists: [Playlist]
        var likedPlaylists: [Playlist]?
        var albums: [String]?
        var artists: [String]?
        var disliked: [String]?
    }

    @Published private(set) var token: String?
    @Published private(set) var profile: Profile?
    @Published private(set) var likedIds: [String] = []
    @Published private(set) var localLikedTracks: [Track] = []
    static let restoredLikesSynced = Notification.Name("tune.restoredLikesSynced")
    static let catalogLibrarySynced = Notification.Name("tune.catalogLibrarySynced")
    static let uploadedTrackEdited = Notification.Name("tune.uploadedTrackEdited")
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var playlistTrackIds: [String: Set<String>] = [:]
    @Published private(set) var likedPlaylists: [Playlist] = []
    @Published private(set) var likedAlbums: Set<String> = []
    @Published private(set) var likedArtists: Set<String> = []
    @Published private(set) var disliked: Set<String> = []
    @Published private(set) var blockedArtists = Set(UserDefaults.standard.stringArray(forKey: "blockedArtists") ?? [])
    @Published private(set) var offline = false
    /// Короткое сообщение поверх экрана: «Добавлено в плейлист».
    @Published var toast: String?
    /// Все аккаунты, в которые входили на этом устройстве.
    @Published private(set) var accounts: [Account] = []
    /// Открыт вход для ещё одного аккаунта.
    @Published var adding = false
    /// Растёт при смене аккаунта: по нему страницы строятся заново.
    @Published private(set) var epoch = 0
    private var likedSet: Set<String> = []
    private var pendingLikes = Set<String>()
    private var restoredChanges: [String: Bool] = [:]
    private var restoredSyncTask: Task<Void, Never>?
    private var likesRevision = 0
    private var refreshTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var bag = Set<AnyCancellable>()
    private var appliedCatalogPlaylistCounts: [String: Int] = [:]

    private init() {
        token = Demo.on ? "demo" : TokenStore.token
        if Demo.on {
            accounts = [
                Account(uid: "demo", name: "Демо", login: "demo", token: ""),
                Account(uid: "demo2", name: "Второй аккаунт", login: "second", token: ""),
            ]
            return
        }
        accounts = AccountStore.load()
        TuneSyncService.installHooks()
        if let saved: Saved = Storage.load("session.json") {
            profile = saved.profile
            if let uid = saved.profile?.uid {
                loadRestoredLikes(uid)
                CatalogLibraryStore.shared.load(uid: uid)
            }
            let catalogLikes = CatalogLibraryStore.shared.likedTracks
            let localIDs = Self.uniqueIDs(catalogLikes + localLikedTracks.map(\.id))
            likedIds = Self.reconcileOrderedLikes(
                existing: saved.liked,
                catalogLikes: catalogLikes,
                pendingLocal: localIDs,
                catalogEnabled: Settings.catalog
            )
            likedSet = Set(likedIds)
            playlists = saved.playlists.filter { !TuneSyncCodec.isSyncPlaylist(title: $0.title, description: $0.description) }
            for pl in playlists {
                appliedCatalogPlaylistCounts[pl.id] = Settings.catalog ? CatalogLibraryStore.shared.playlistTracks(owner: pl.owner, kind: pl.kind).count : 0
            }
            likedPlaylists = (saved.likedPlaylists ?? []).filter {
                !TuneSyncCodec.isSyncPlaylist(title: $0.title, description: $0.description)
                    && (Settings.catalog || $0.owner != TuneCatalogID.owner)
            }
            likedAlbums = Set((saved.albums ?? []).filter { Settings.catalog || !TuneCatalogID.isSyntheticAlbum($0) })
            likedArtists = Set((saved.artists ?? []).filter { Settings.catalog || !TuneCatalogID.isSyntheticArtist($0) })
            disliked = Set((saved.disliked ?? []).filter { Settings.catalog || !TuneCatalogID.isSyntheticTrack($0) })
            if Settings.catalog {
                likedAlbums.formUnion(CatalogLibraryStore.shared.likedAlbums)
                likedArtists.formUnion(CatalogLibraryStore.shared.likedArtists)
                disliked.formUnion(CatalogLibraryStore.shared.dislikedTracks)
                blockedArtists.formUnion(CatalogLibraryStore.shared.dislikedArtists)
            }
        }
        NotificationCenter.default.publisher(for: Uncensor.changed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.catalogChanged()
            }
            .store(in: &bag)
    }

    private static func uniqueIDs(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    func catalogLikedTracksList() -> [Track] {
        CatalogLibraryStore.shared.likedTrackEntries.compactMap { entry in
            guard let json = Uncensor.shared.catalogTrack(entry.id), var track = API.parseTrack(json) else { return nil }
            if let ts = entry.ts { track.addedAt = Date(timeIntervalSince1970: Double(ts)) }
            return track
        }
    }

    private func catalogChanged() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let cat = Uncensor.shared.activeCatalogSnapshot() {
                let activeTracks = Set(cat.tracks.keys).union(cat.files.keys)
                let res = CatalogLibraryStore.shared.reconcileWithCatalog(
                    activeTracks: activeTracks,
                    activeAlbums: Set(cat.albums.keys),
                    activeArtists: Set(cat.artists.keys),
                    activePlaylists: Set(cat.playlists.keys),
                    redirects: cat.trackRedirects
                )
                if !Demo.on, !Connectivity.shared.offline, !Settings.offlineMode, let uid = self.profile?.uid, self.token != nil {
                    for newID in res.redirectedYandexLikes {
                        if let _ = try? await API.shared.setLiked(uid: uid, track: newID, liked: true) {
                            if !self.likedSet.contains(newID) {
                                self.likedIds.insert(newID, at: 0)
                                self.likedSet.insert(newID)
                                self.likesRevision += 1
                            }
                        }
                    }
                    for newID in res.redirectedYandexDislikes {
                        if let _ = try? await API.shared.setDisliked(uid: uid, track: newID, disliked: true) {
                            self.disliked.insert(newID)
                        }
                    }
                    for (key, newIDs) in res.redirectedYandexPlaylistTracks {
                        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
                        guard parts.count == 2 else { continue }
                        if let resolved = try? await API.shared.tracks(ids: newIDs), !resolved.isEmpty {
                            try? await API.shared.addToPlaylist(uid: parts[0], kind: parts[1], tracks: resolved)
                        }
                    }
                }
                Downloads.shared.reconcileCatalogLifecycle(activeTracks: activeTracks, redirects: cat.trackRedirects)
            }
            self.reconcileCatalogVisibility()
            if self.token != nil, !Demo.on, !Connectivity.shared.offline, !Settings.offlineMode {
                await self.refresh()
            }
        }
    }

    func applySyncedCatalogLibrary(uid: String) {
        guard !Demo.on, profile?.uid == uid else { return }
        reconcileCatalogVisibility()
        NotificationCenter.default.post(name: Self.catalogLibrarySynced, object: nil)
    }

    private static func reconcileOrderedLikes(
        existing: [String],
        catalogLikes: [String],
        pendingLocal: [String],
        catalogEnabled: Bool
    ) -> [String] {
        let catalogSet = Set(catalogEnabled ? catalogLikes : [])
        let pendingSet = Set(pendingLocal)
        let existingSet = Set(existing)
        var head: [String] = []
        for id in catalogLikes where catalogEnabled && !existingSet.contains(id) {
            head.append(id)
        }
        for id in pendingLocal where !existingSet.contains(id) {
            head.append(id)
        }
        let kept = existing.filter { id in
            if TuneCatalogID.isSyntheticTrack(id) {
                return catalogSet.contains(id) || pendingSet.contains(id)
            }
            return true
        }
        return uniqueIDs(head + kept)
    }

    func reconcileCatalogVisibility() {
        guard !Demo.on else { return }
        let catalogLikes = Settings.catalog ? CatalogLibraryStore.shared.likedTracks : []
        let nextLikes = Self.reconcileOrderedLikes(
            existing: likedIds,
            catalogLikes: catalogLikes,
            pendingLocal: localLikedTracks.map(\.id),
            catalogEnabled: Settings.catalog
        )
        if nextLikes != likedIds {
            likedIds = nextLikes
            likedSet = Set(nextLikes)
        }

        let catalogDisliked = Settings.catalog ? Set(CatalogLibraryStore.shared.dislikedTracks) : []
        let nextDisliked = disliked.filter { !TuneCatalogID.isSyntheticTrack($0) }.union(catalogDisliked)
        if nextDisliked != disliked { disliked = nextDisliked }

        let catalogAlbums = Settings.catalog ? Set(CatalogLibraryStore.shared.likedAlbums) : []
        let nextAlbums = likedAlbums.filter { !TuneCatalogID.isSyntheticAlbum($0) }.union(catalogAlbums)
        if nextAlbums != likedAlbums { likedAlbums = nextAlbums }

        let catalogArtists = Settings.catalog ? Set(CatalogLibraryStore.shared.likedArtists) : []
        let nextArtists = likedArtists.filter { !TuneCatalogID.isSyntheticArtist($0) }.union(catalogArtists)
        if nextArtists != likedArtists { likedArtists = nextArtists }

        let catalogBlocked = Settings.catalog ? Set(CatalogLibraryStore.shared.dislikedArtists) : []
        let nextBlocked = blockedArtists.filter { !TuneCatalogID.isSyntheticArtist($0) }.union(catalogBlocked)
        if nextBlocked != blockedArtists {
            blockedArtists = nextBlocked
            UserDefaults.standard.set(Array(nextBlocked), forKey: "blockedArtists")
        }

        let localPlaylists: [Playlist] = Settings.catalog
            ? CatalogLibraryStore.shared.likedPlaylists.compactMap { kind in
                guard let (fields, _) = Uncensor.shared.catalogPlaylist(kind) else { return nil }
                return API.catalogPlaylistCard(kind: kind, fields: fields)
            }
            : []
        let yandexPlaylists = likedPlaylists.filter {
            $0.owner != TuneCatalogID.owner && !TuneSyncCodec.isSyncPlaylist(title: $0.title, description: $0.description)
        }
        var seenPlaylists = Set<String>()
        let nextLikedPlaylists = (localPlaylists + yandexPlaylists).filter { seenPlaylists.insert($0.id).inserted }
        if nextLikedPlaylists != likedPlaylists { likedPlaylists = nextLikedPlaylists }

        for index in playlists.indices {
            let pl = playlists[index]
            let prevApplied = appliedCatalogPlaylistCounts[pl.id] ?? 0
            let nextApplied = Settings.catalog ? CatalogLibraryStore.shared.playlistTracks(owner: pl.owner, kind: pl.kind).count : 0
            if prevApplied != nextApplied {
                playlists[index].count = max(0, pl.count - prevApplied + nextApplied)
                appliedCatalogPlaylistCounts[pl.id] = nextApplied
            }
        }
        save()
    }

    func isLiked(_ id: String) -> Bool {
        likedSet.contains(id)
    }

    func hasPendingRestoredUnlike(_ id: String) -> Bool {
        restoredChanges[id] == false
    }

    /// Свой плейлист можно править, чужой — только добавить в коллекцию.
    func isOwn(_ playlist: Playlist) -> Bool {
        playlist.owner == profile?.uid
    }

    func isLiked(_ playlist: Playlist) -> Bool {
        likedPlaylists.contains { $0.id == playlist.id }
    }

    func editUploadedTrack(_ track: Track, title: String, artist: String) async throws {
        guard track.isPrivate else { return }
        let account = token
        try await API.shared.changeUploadedTrack(id: track.id, title: title, artist: artist)
        guard token == account else { return }
        Player.shared.updateUploadedMetadata(id: track.id, title: title, artist: artist)
        Downloads.shared.updateUploadedMetadata(id: track.id, title: title, artist: artist)
        let edited = track.withUploadedMetadata(title: title, artist: artist)
        NotificationCenter.default.post(name: Self.uploadedTrackEdited, object: edited)
        show("Трек обновлён в Яндекс Музыке")
    }

    func show(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    private func fail(_ text: String) {
        Player.shared.errorText = text
    }

    // MARK: - Вход

    func login(token: String) {
        // Вход вторым аккаунтом: данные прежнего убираются с экрана.
        let switching = self.token != nil
        if switching { reset() }
        TokenStore.set(token)
        self.token = token
        adding = false
        if switching { epoch += 1 }
        Task { await refresh() }
    }

    /// Вход ещё одним аккаунтом. Страница Яндекса помнит прежний вход, поэтому её данные стираются.
    func addAccount() {
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        adding = true
    }

    func switchTo(_ account: Account) {
        guard account.token != token, !account.token.isEmpty else { return }
        reset()
        TokenStore.set(account.token)
        token = account.token
        epoch += 1
        show("Аккаунт: " + (account.name.isEmpty ? account.login : account.name))
        Task { await refresh() }
    }

    /// Выход из текущего аккаунта. Если есть другие — открывается следующий.
    func logout() {
        let gone = token
        reset()
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        accounts.removeAll { $0.token == gone }
        AccountStore.save(accounts)
        if let next = accounts.first {
            TokenStore.set(next.token)
            token = next.token
            epoch += 1
            Task { await refresh() }
        } else {
            TokenStore.set(nil)
            token = nil
        }
    }

    /// Убирает всё, что относится к текущему аккаунту. Скачанная музыка остаётся.
    private func reset() {
        Ynison.shared.disconnect()
        refreshTask?.cancel()
        refreshTask = nil
        Player.shared.stop()
        profile = nil
        likedSet = []
        likedIds = []
        localLikedTracks = []
        restoredChanges = [:]
        restoredSyncTask?.cancel()
        restoredSyncTask = nil
        pendingLikes.removeAll()
        likesRevision += 1
        playlists = []
        playlistTrackIds.removeAll()
        likedPlaylists = []
        likedAlbums = []
        likedArtists = []
        disliked = []
        appliedCatalogPlaylistCounts.removeAll()
        CatalogLibraryStore.shared.clearInMemory()
        for name in ["session.json", "likes-tracks.json", "home.json", "liked-albums.json", "liked-artists.json", "top-artists.json"] {
            Storage.remove(name)
        }
        Storage.clear(Storage.lists)
        Router.shared.paths = [[], [], []]
    }

    /// Запоминает аккаунт с его токеном, когда Яндекс подтвердил вход.
    private func remember(_ profile: Profile) {
        guard !Demo.on, let token else { return }
        let account = Account(uid: profile.uid, name: profile.name, login: profile.login, token: token)
        var list = accounts
        if let index = list.firstIndex(where: { $0.uid == account.uid }) {
            list[index] = account
        } else {
            list.append(account)
        }
        guard list != accounts else { return }
        accounts = list
        AccountStore.save(list)
    }

    /// Профиль, лайки и плейлисты с сервера. Без сети остаётся то, что было.
    func refresh(interactive: Bool = false) async {
        guard token != nil, !Task.isCancelled else { return }
        if interactive {
            _ = await Uncensor.shared.refreshCatalog()
        }
        if let task = refreshTask {
            if !interactive { await task.value }
            return
        }
        let requestedToken = token
        let task = Task { await load() }
        refreshTask = task
        if interactive {
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
        } else {
            await task.value
        }
        if token == requestedToken { refreshTask = nil }
    }

    private func load() async {
        let requestedToken = token
        do {
            let profile = try await API.shared.profile()
            guard !Task.isCancelled, token == requestedToken else { return }
            let previousUID = self.profile?.uid
            self.profile = profile
            remember(profile)
            offline = false
            let uid = profile.uid
            if previousUID != uid {
                loadRestoredLikes(uid)
                CatalogLibraryStore.shared.load(uid: uid)
                for track in localLikedTracks.reversed() { apply(track.id, true) }
                for (id, liked) in restoredChanges where !liked { apply(id, false) }
            }
            var seedTimes: [String: Int64] = [:]
            for play in Stats.shared.plays.suffix(500) where !TuneCatalogID.isSyntheticTrack(play.id) {
                let ts = Int64(play.date.timeIntervalSince1970)
                if ts > 0 { seedTimes[play.id] = max(seedTimes[play.id] ?? 0, ts) }
            }
            for (id, ts) in PlayTimeStore.shared.snapshot() where !TuneCatalogID.isSyntheticTrack(id) && ts > 0 {
                seedTimes[id] = max(seedTimes[id] ?? 0, ts)
            }
            if !seedTimes.isEmpty {
                CatalogLibraryStore.shared.seedRemotePlayTimes(seedTimes)
            }
            let revision = likesRevision
            async let likedTask = API.shared.likedIds(uid: uid)
            async let listsTask = API.shared.playlists(uid: uid)
            async let likedListsTask = API.shared.likedPlaylists(uid: uid)
            async let albumsTask = API.shared.likedAlbumIds(uid: uid)
            async let artistsTask = API.shared.likedArtistIds(uid: uid)
            async let dislikedTask = API.shared.dislikedIds(uid: uid)
            let snapshot = (try? await likedTask, try? await listsTask, try? await likedListsTask,
                            try? await albumsTask, try? await artistsTask, try? await dislikedTask)
            guard !Task.isCancelled, token == requestedToken else { return }
            if let ids = snapshot.0, revision == likesRevision { setLiked(ids) }
            if let lists = snapshot.1 {
                let visible = lists.filter { !TuneSyncCodec.isSyncPlaylist(title: $0.title, description: $0.description) }
                if visible != playlists { playlists = visible }
                for pl in visible {
                    appliedCatalogPlaylistCounts[pl.id] = Settings.catalog ? CatalogLibraryStore.shared.playlistTracks(owner: pl.owner, kind: pl.kind).count : 0
                }
            }
            if let lists = snapshot.2 {
                let visible = lists.filter { !TuneSyncCodec.isSyncPlaylist(title: $0.title, description: $0.description) }
                if visible != likedPlaylists { likedPlaylists = visible }
            }
            if let ids = snapshot.3, Set(ids) != likedAlbums { likedAlbums = Set(ids) }
            if let ids = snapshot.4, Set(ids) != likedArtists { likedArtists = Set(ids) }
            if let ids = snapshot.5, Set(ids) != disliked { disliked = Set(ids) }
            reconcileCatalogVisibility()
            save()
            Uploads.shared.resume()
            syncRestoredLikes()
        } catch APIError.needLogin {
            if !Task.isCancelled, token == requestedToken { logout() }
        } catch {
            if !Task.isCancelled, token == requestedToken { offline = true }
        }
    }

    // MARK: - Лайки и дизлайки

    func setLiked(_ ids: [String]) {
        let local = Self.uniqueIDs(CatalogLibraryStore.shared.likedTracks + localLikedTracks.map(\.id))
        let incomingSet = Set(ids)
        let missingLocal = local.filter { !incomingSet.contains($0) }
        let ids = missingLocal + ids.filter {
            restoredChanges[$0] != false && (Settings.catalog || !TuneCatalogID.isSyntheticTrack($0))
        }
        guard pendingLikes.isEmpty, ids != likedIds else { return }
        likedSet = Set(ids)
        likedIds = ids
        save()
    }

    func registerUploadedLikes(_ ids: Set<String>) {
        likesRevision += 1
        for id in ids { apply(id, true) }
        save()
    }

    func toggleLike(_ track: Track) {
        guard let uid = profile?.uid, pendingLikes.insert(track.id).inserted else { return }
        let requestedToken = token
        likesRevision += 1
        let liked = !isLiked(track.id)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        WaveTaste.shared.react(liked ? "like" : "unlike", track: track, played: nil)
        apply(track.id, liked)
        if liked {
            disliked.remove(track.id)
            Downloads.shared.auto([track])
        }
        if TuneCatalogID.isSyntheticTrack(track.id) {
            pendingLikes.remove(track.id)
            CatalogLibraryStore.shared.setTrackLiked(track.id, liked)
            save()
            return
        }
        if localLikedTracks.contains(where: { $0.id == track.id }) || ((track.uncensored || track.isCatalog) && track.yandexAvailable == false) {
            pendingLikes.remove(track.id)
            var updated = localLikedTracks.filter { $0.id != track.id }
            if liked {
                var copy = track
                copy.addedAt = .now
                updated.insert(copy, at: 0)
            }
            localLikedTracks = updated
            restoredChanges[track.id] = liked
            saveRestoredLikes(uid)
            save()
            syncRestoredLikes()
            return
        }
        Task {
            defer {
                if token == requestedToken {
                    pendingLikes.remove(track.id)
                    likesRevision += 1
                }
            }
            do {
                try await API.shared.setLiked(uid: uid, track: track.id, liked: liked)
                guard token == requestedToken else { return }
                save()
            } catch {
                guard token == requestedToken else { return }
                apply(track.id, !liked)
                fail("Не удалось сохранить лайк")
            }
        }
    }

    private static func localLikesFile(_ uid: String) -> String {
        "restored-likes-\(Storage.hash(uid)).json"
    }

    private struct RestoredLikes: Codable {
        var tracks: [Track]
        var changes: [String: Bool]
    }

    private func loadRestoredLikes(_ uid: String) {
        let name = Self.localLikesFile(uid)
        if let stored: RestoredLikes = Storage.load(name) {
            localLikedTracks = stored.tracks
            restoredChanges = stored.changes
        } else {
            let legacy: [Track] = Storage.load(name) ?? []
            localLikedTracks = legacy
            restoredChanges = Dictionary(legacy.map { ($0.id, true) }, uniquingKeysWith: { a, _ in a })
        }
    }

    private func saveRestoredLikes(_ uid: String) {
        Storage.save(RestoredLikes(tracks: localLikedTracks, changes: restoredChanges), Self.localLikesFile(uid))
    }

    func syncRestoredLikes() {
        guard restoredSyncTask == nil, !restoredChanges.isEmpty, !Demo.on, !Connectivity.shared.offline,
              let uid = profile?.uid, let requestedToken = token else { return }
        let batch = restoredChanges
        restoredSyncTask = Task {
            defer {
                if token == requestedToken {
                    restoredSyncTask = nil
                    if restoredChanges.contains(where: { batch[$0.key] != $0.value }) { syncRestoredLikes() }
                }
            }
            do {
                let before = Set(try await API.shared.fullLikedEntries().map(\.id))
                for (id, liked) in batch where before.contains(id) != liked {
                    try Task.checkCancellation()
                    guard token == requestedToken, profile?.uid == uid, restoredChanges[id] == liked else { continue }
                    _ = try? await API.shared.setLiked(uid: uid, track: id, liked: liked)
                }
                try Task.checkCancellation()
                let ids = try await API.shared.fullLikedEntries().map(\.id)
                let confirmed = Set(ids)
                guard !Task.isCancelled, token == requestedToken, profile?.uid == uid else { return }
                let acknowledged = Set(batch.compactMap { id, liked in
                    restoredChanges[id] == liked && confirmed.contains(id) == liked ? id : nil
                })
                guard !acknowledged.isEmpty else { return }
                likesRevision += 1
                for id in acknowledged { restoredChanges[id] = nil }
                localLikedTracks.removeAll { acknowledged.contains($0.id) }
                saveRestoredLikes(uid)
                setLiked(ids)
                save()
                NotificationCenter.default.post(name: Self.restoredLikesSynced, object: nil)
            } catch {
                if !Task.isCancelled { Log.shared.add("Синхронизация восстановленных лайков: \(error.localizedDescription)") }
            }
        }
    }

    /// Возвращает true, если трек теперь с дизлайком.
    @discardableResult
    func toggleDislike(_ track: Track) -> Bool {
        guard let uid = profile?.uid else { return false }
        let now = !disliked.contains(track.id)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        WaveTaste.shared.react(now ? "dislike" : "undislike", track: track, played: nil)
        if now {
            disliked.insert(track.id)
            apply(track.id, false)
            show("Больше не порекомендуем")
        } else {
            disliked.remove(track.id)
        }
        if TuneCatalogID.isSyntheticTrack(track.id) {
            CatalogLibraryStore.shared.setTrackDisliked(track.id, now)
            save()
            return now
        }
        Task {
            do {
                try await API.shared.setDisliked(uid: uid, track: track.id, disliked: now)
                save()
            } catch {
                if now { disliked.remove(track.id) } else { disliked.insert(track.id) }
                fail("Не удалось сохранить дизлайк")
            }
        }
        return now
    }

    private func apply(_ id: String, _ liked: Bool) {
        if liked {
            guard !likedSet.contains(id) else { return }
            likedSet.insert(id)
            likedIds.insert(id, at: 0)
        } else {
            guard likedSet.contains(id) else { return }
            likedSet.remove(id)
            likedIds.removeAll { $0 == id }
        }
    }

    func toggleAlbum(_ id: String) {
        guard let uid = profile?.uid else { return }
        let liked = !likedAlbums.contains(id)
        if liked { likedAlbums.insert(id) } else { likedAlbums.remove(id) }
        show(liked ? "Альбом добавлен в коллекцию" : "Альбом убран из коллекции")
        if TuneCatalogID.isSyntheticAlbum(id) {
            CatalogLibraryStore.shared.setAlbumLiked(id, liked)
            save()
            return
        }
        Task {
            do {
                try await API.shared.setLiked(uid: uid, kind: "albums", param: "album-id", id: id, liked: liked)
                save()
            } catch {
                if liked { likedAlbums.remove(id) } else { likedAlbums.insert(id) }
                fail("Не удалось изменить коллекцию")
            }
        }
    }

    func toggleArtist(_ id: String) {
        guard let uid = profile?.uid else { return }
        let liked = !likedArtists.contains(id)
        if liked { likedArtists.insert(id) } else { likedArtists.remove(id) }
        show(liked ? "Исполнитель добавлен в коллекцию" : "Исполнитель убран из коллекции")
        if TuneCatalogID.isSyntheticArtist(id) {
            CatalogLibraryStore.shared.setArtistLiked(id, liked)
            save()
            return
        }
        Task {
            do {
                try await API.shared.setLiked(uid: uid, kind: "artists", param: "artist-id", id: id, liked: liked)
                save()
            } catch {
                if liked { likedArtists.remove(id) } else { likedArtists.insert(id) }
                fail("Не удалось изменить коллекцию")
            }
        }
    }

    /// Исполнитель, которого попросили не рекомендовать. Список хранится на устройстве.
    func isBlocked(_ artist: String) -> Bool {
        blockedArtists.contains(artist)
    }

    func toggleBlocked(_ artist: ArtistRef) {
        guard let uid = profile?.uid, !artist.id.isEmpty else { return }
        let blocked = !blockedArtists.contains(artist.id)
        if blocked { blockedArtists.insert(artist.id) } else { blockedArtists.remove(artist.id) }
        UserDefaults.standard.set(Array(blockedArtists), forKey: "blockedArtists")
        show(blocked ? "\(artist.name) больше не будет в рекомендациях" : "\(artist.name) снова в рекомендациях")
        if TuneCatalogID.isSyntheticArtist(artist.id) {
            CatalogLibraryStore.shared.setArtistDisliked(artist.id, blocked)
            if blocked { likedArtists.remove(artist.id) }
            save()
            return
        }
        Task {
            do {
                try await API.shared.setBlocked(uid: uid, artist: artist.id, blocked: blocked)
            } catch {
                if blocked { blockedArtists.remove(artist.id) } else { blockedArtists.insert(artist.id) }
                UserDefaults.standard.set(Array(blockedArtists), forKey: "blockedArtists")
                fail("Не удалось сохранить")
            }
        }
    }

    func clearBlocked(_ id: String) {
        blockedArtists.remove(id)
        UserDefaults.standard.set(Array(blockedArtists), forKey: "blockedArtists")
        if TuneCatalogID.isSyntheticArtist(id) {
            CatalogLibraryStore.shared.setArtistDisliked(id, false)
        }
    }

    func togglePlaylist(_ playlist: Playlist) {
        guard let uid = profile?.uid else { return }
        let liked = !isLiked(playlist)
        if liked { likedPlaylists.insert(playlist, at: 0) } else { likedPlaylists.removeAll { $0.id == playlist.id } }
        show(liked ? "Плейлист добавлен в коллекцию" : "Плейлист убран из коллекции")
        if playlist.owner == TuneCatalogID.owner {
            CatalogLibraryStore.shared.setPlaylistLiked(playlist.kind, liked)
            save()
            return
        }
        Task {
            do {
                try await API.shared.setLiked(uid: uid, playlist: playlist, liked: liked)
                save()
            } catch {
                if liked { likedPlaylists.removeAll { $0.id == playlist.id } } else { likedPlaylists.insert(playlist, at: 0) }
                fail("Не удалось изменить коллекцию")
            }
        }
    }

    // MARK: - Свои плейлисты

    func createPlaylist(_ title: String) async -> Playlist? {
        let name = title.trimmingCharacters(in: .whitespaces)
        guard let uid = profile?.uid, !name.isEmpty else { return nil }
        do {
            let playlist = try await API.shared.createPlaylist(uid: uid, title: name)
            guard profile?.uid == uid else { return nil }
            playlists.insert(playlist, at: 0)
            save()
            return playlist
        } catch {
            fail("Не удалось создать плейлист")
            return nil
        }
    }

    func rename(_ playlist: Playlist, to title: String) async -> Bool {
        let name = title.trimmingCharacters(in: .whitespaces)
        guard let uid = profile?.uid, !name.isEmpty else { return false }
        do {
            try await API.shared.renamePlaylist(uid: uid, kind: playlist.kind, title: name)
            if let index = playlists.firstIndex(where: { $0.id == playlist.id }) { playlists[index].title = name }
            save()
            return true
        } catch {
            fail("Не удалось переименовать плейлист")
            return false
        }
    }

    func updateCover(_ playlist: Playlist, jpeg: Data) async throws -> String {
        guard isOwn(playlist) else { throw APIError.needLogin }
        let cover = try await API.shared.uploadPlaylistCover(playlist, jpeg: jpeg)
        guard isOwn(playlist) else { throw CancellationError() }
        if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
            playlists[index].cover = cover
        }
        save()
        return cover
    }

    func delete(_ playlist: Playlist) async -> Bool {
        guard let uid = profile?.uid else { return false }
        do {
            try await API.shared.deletePlaylist(uid: uid, kind: playlist.kind)
            playlists.removeAll { $0.id == playlist.id }
            appliedCatalogPlaylistCounts.removeValue(forKey: playlist.id)
            save()
            return true
        } catch {
            fail("Не удалось удалить плейлист")
            return false
        }
    }

    func add(_ track: Track, to playlist: Playlist) async {
        await add([track], to: playlist)
    }

    @discardableResult
    func add(_ tracks: [Track], to playlist: Playlist, atEnd: Bool = false, announce: Bool = true) async -> Bool {
        guard let uid = profile?.uid, playlist.owner == uid, !tracks.isEmpty else { return false }
        do {
            let prevLocal = CatalogLibraryStore.shared.playlistTracks(owner: uid, kind: playlist.kind).count
            try await API.shared.addToPlaylist(uid: uid, kind: playlist.kind, tracks: tracks, atEnd: atEnd)
            guard profile?.uid == uid else { return false }
            let nextLocal = CatalogLibraryStore.shared.playlistTracks(owner: uid, kind: playlist.kind).count
            let yandexCount = tracks.filter { !TuneCatalogID.isSyntheticTrack($0.id) }.count
            if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
                playlists[index].count += yandexCount + max(0, nextLocal - prevLocal)
                appliedCatalogPlaylistCounts[playlist.id] = nextLocal
            }
            if playlistTrackIds[playlist.id] != nil {
                playlistTrackIds[playlist.id, default: []].formUnion(tracks.map(\.id))
            }
            Downloads.shared.autoPlaylist(playlist, tracks)
            if announce {
                show(tracks.count == 1 ? "Добавлено в «\(playlist.title)»" : "В «\(playlist.title)» добавлено: \(plural(tracks.count, "трек", "трека", "треков"))")
            }
            save()
            return true
        } catch {
            if announce { fail("Не удалось добавить в плейлист") }
            return false
        }
    }

    /// Переставляет трек в своём плейлисте: перед треком `before` или в конец.
    func move(_ track: Track, in playlist: Playlist, before: String?) async -> Bool {
        guard let uid = profile?.uid else { return false }
        do {
            try await API.shared.moveInPlaylist(uid: uid, kind: playlist.kind, track: track, before: before)
            return true
        } catch {
            fail("Не удалось переставить трек")
            return false
        }
    }

    func remove(_ track: Track, from playlist: Playlist) async -> Bool {
        guard let uid = profile?.uid else { return false }
        do {
            let prevLocal = CatalogLibraryStore.shared.playlistTracks(owner: uid, kind: playlist.kind).count
            try await API.shared.removeFromPlaylist(uid: uid, kind: playlist.kind, track: track)
            let nextLocal = CatalogLibraryStore.shared.playlistTracks(owner: uid, kind: playlist.kind).count
            if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
                if TuneCatalogID.isSyntheticTrack(track.id) {
                    playlists[index].count = max(0, playlists[index].count - max(0, prevLocal - nextLocal))
                } else if playlists[index].count > 0 {
                    playlists[index].count -= 1
                }
                appliedCatalogPlaylistCounts[playlist.id] = nextLocal
            }
            if playlistTrackIds[playlist.id] != nil {
                playlistTrackIds[playlist.id]?.remove(track.id)
            }
            save()
            return true
        } catch {
            fail("Не удалось убрать трек из плейлиста")
            return false
        }
    }

    func recordPlaylistTracks(_ playlist: Playlist, tracks: [Track]) {
        guard playlist.owner == profile?.uid else { return }
        playlistTrackIds[playlist.id] = Set(tracks.map(\.id))
    }

    func refreshPlaylistMembership() async {
        guard let uid = profile?.uid, !offline else { return }
        let own = playlists.filter { $0.owner == uid }
        guard !own.isEmpty else { return }
        if Settings.catalog {
            for pl in own {
                let localIds = CatalogLibraryStore.shared.playlistTracks(owner: uid, kind: pl.kind)
                if !localIds.isEmpty {
                    playlistTrackIds[pl.id, default: []].formUnion(localIds)
                }
            }
        }
        let loaded = await API.shared.playlistTrackIds(uid: uid, kinds: own.map(\.kind))
        guard profile?.uid == uid else { return }
        for (key, ids) in loaded {
            playlistTrackIds[key] = ids
        }
    }

    private func save() {
        if Demo.on { return }
        let local = Set(localLikedTracks.map(\.id))
        let saved = Saved(
            profile: profile, liked: likedIds.filter { !local.contains($0) }, playlists: playlists, likedPlaylists: likedPlaylists,
            albums: Array(likedAlbums), artists: Array(likedArtists), disliked: Array(disliked))
        Task.detached(priority: .utility) { Storage.save(saved, "session.json") }
    }
}

/// Переходы между страницами: у каждой вкладки своя история. Общий объект нужен, чтобы
/// открыть альбом или исполнителя из плеера, который лежит поверх вкладок.
@MainActor
final class Router: ObservableObject {
    static let shared = Router()

    @Published var tab = 0
    @Published var paths: [[Route]] = [[], [], []]

    private init() {
        // Демо-режим сразу открывает нужный экран.
        guard Demo.on else { return }
        let data = Demo.data
        switch Demo.screen {
        case "search", "find": tab = 1
        case "library": tab = 2
        case "likes", "filter": tab = 2; paths[2] = [.likes]
        case "history": tab = 2; paths[2] = [.history]
        case "downloads": tab = 2; paths[2] = [.downloads]
        case "stats": tab = 2; paths[2] = [.stats]
        case "stations": paths[0] = [.stations]
        case "settings": tab = 2; paths[2] = [.settings]
        case "changes": tab = 2; paths[2] = [.changes]
        case "shelf": paths[0] = Demo.home.first.map { [.block($0)] } ?? []
        case "playlist", "select": tab = 2; paths[2] = data.playlists.first.map { [.playlist($0)] } ?? []
        case "album", "albumscroll": paths[0] = data.albums.first.map { [.album($0.id)] } ?? []
        case "artist": paths[0] = data.artists.first.map { [.artist($0.id, $0.title)] } ?? []
        default: break
        }
    }

    func push(_ route: Route) {
        paths[tab].append(route)
    }
}
