import Foundation

/// Разобранный список FckCensor или Каталога Tune (или их слияние).
struct CatalogList {
    var files: [String: String] = [:]
    var audioRevs: [String: String] = [:]
    var audioDurations: [String: Int] = [:]
    var trackRedirects: [String: String] = [:]
    var tracks: [String: [String: Any]] = [:]
    var albums: [String: [String: Any]] = [:]
    var artists: [String: [String: Any]] = [:]
    var playlists: [String: [String: Any]] = [:]
    var inserts: [String: (tracks: [String], albums: [String])] = [:]
    var trackAlbums: [String: [String: Any]] = [:]
    var byArtist: [String: (tracks: [String], albums: [String])] = [:]
}

enum CatalogIndex {
    private static let skip: Set<String> = ["__fckCensor", "audio", "insert", "noAuto", "volumes", "id"]

    static func isID(_ text: String) -> Bool {
        TuneCatalogID.isNumeric(text)
    }

    static func id(of value: Any) -> String? {
        let text: String?
        if let object = value as? [String: Any] {
            text = JSON(object["releaseId"]).idText ?? JSON(object["id"]).idText
        } else {
            text = JSON(value).idText
        }
        return text.flatMap { isID($0) ? $0 : nil }
    }

    static func idList(_ value: Any?) -> [String] {
        ((value as? [Any]) ?? []).compactMap { id(of: $0) }
    }

    static func parseSingle(_ root: [String: Any]) -> CatalogList {
        var list = CatalogList()
        parseMetadata(from: root, into: &list)
        parseStorages(from: root, into: &list)
        fillCupsizeMetadata(&list)
        finalize(&list)
        return list
    }

    /// Метаданные Каталога Tune имеют приоритет над FckCensorData;
    /// аудиопотоки — наоборот: Каталог Tune пишется вторым, перезаписывая FckCensorData.
    static func parseMerged(catalog catalogRoot: [String: Any], fck fckRoot: [String: Any]) -> CatalogList {
        var list = CatalogList()
        parseMetadata(from: catalogRoot, into: &list)
        parseMetadata(from: fckRoot, into: &list)
        parseStorages(from: fckRoot, into: &list)
        parseStorages(from: catalogRoot, into: &list)
        fillCupsizeMetadata(&list)
        finalize(&list)
        return list
    }

    static func parseMetadata(from root: [String: Any], into list: inout CatalogList) {
        if let redirects = root["trackRedirects"] as? [String: Any] {
            for (oldID, rawTarget) in redirects {
                guard isID(oldID), let newID = JSON(rawTarget).idText, isID(newID), oldID != newID, list.trackRedirects[oldID] == nil else { continue }
                list.trackRedirects[oldID] = newID
            }
        }
        for case let source as [String: Any] in (root["sources"] as? [Any]) ?? [] {
            for (id, value) in (source["tracks"] as? [String: Any]) ?? [:] {
                if isID(id), let fields = value as? [String: Any], list.tracks[id] == nil {
                    list.tracks[id] = fields
                }
            }
            for (id, value) in (source["albums"] as? [String: Any]) ?? [:] {
                if isID(id), let fields = value as? [String: Any], list.albums[id] == nil {
                    list.albums[id] = fields
                }
            }
            for (id, value) in (source["artists"] as? [String: Any]) ?? [:] {
                if isID(id), let fields = value as? [String: Any], list.artists[id] == nil {
                    list.artists[id] = fields
                }
            }
            for (id, value) in (source["playlists"] as? [String: Any]) ?? [:] {
                if isID(id), let fields = value as? [String: Any], list.playlists[id] == nil {
                    list.playlists[id] = fields
                }
            }
            for (id, value) in (source["artistsInsertions"] as? [String: Any]) ?? [:] {
                guard isID(id), let fields = value as? [String: Any] else { continue }
                var entry = list.inserts[id] ?? ([], [])
                for tid in idList(fields["tracks"]) where !entry.tracks.contains(tid) {
                    entry.tracks.append(tid)
                }
                for aid in idList(fields["albums"]) where !entry.albums.contains(aid) {
                    entry.albums.append(aid)
                }
                list.inserts[id] = entry
            }
        }
    }

    static func parseStorages(from root: [String: Any], into list: inout CatalogList) {
        for case let source as [String: Any] in (root["sources"] as? [Any]) ?? [] {
            for case let storage as [String: Any] in (source["tracksStorages"] as? [Any]) ?? [] {
                let template = storage["urlTemplate"] as? String ?? ""
                if !template.isEmpty {
                    for item in (storage["trackIds"] as? [Any]) ?? [] {
                        let object = item as? [String: Any]
                        guard let id = JSON(object?["id"] ?? item).idText, isID(id) else { continue }
                        list.files[id] = template.replacingOccurrences(of: "%%", with: id)
                        if let rev = (object?["rev"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !rev.isEmpty {
                            list.audioRevs[id] = rev
                        } else {
                            list.audioRevs.removeValue(forKey: id)
                        }
                        if let duration = object?["durationMs"] as? NSNumber {
                            list.tracks[id, default: [:]]["durationMs"] = duration
                            if duration.intValue > 0 {
                                list.audioDurations[id] = duration.intValue
                            } else {
                                list.audioDurations.removeValue(forKey: id)
                            }
                        } else {
                            list.audioDurations.removeValue(forKey: id)
                        }
                    }
                }
                for (id, value) in (storage["tracks"] as? [String: Any]) ?? [:] {
                    guard isID(id) else { continue }
                    let object = value as? [String: Any]
                    let raw: Any? = object != nil ? object?["url"] : value
                    var url: String?
                    if let text = raw as? String {
                        url = (!text.contains("://") && !template.isEmpty) ? template.replacingOccurrences(of: "%%", with: text) : text
                    } else if let number = raw as? NSNumber, !template.isEmpty {
                        url = template.replacingOccurrences(of: "%%", with: number.stringValue)
                    }
                    if let url, !url.isEmpty {
                        list.files[id] = url
                        if let rev = (object?["rev"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !rev.isEmpty {
                            list.audioRevs[id] = rev
                        } else {
                            list.audioRevs.removeValue(forKey: id)
                        }
                        if let duration = object?["durationMs"] as? NSNumber, duration.intValue > 0 {
                            list.audioDurations[id] = duration.intValue
                        } else {
                            list.audioDurations.removeValue(forKey: id)
                        }
                    }
                    if let duration = object?["durationMs"] as? NSNumber {
                        list.tracks[id, default: [:]]["durationMs"] = duration
                    }
                }
            }
        }
    }

    static func finalize(_ list: inout CatalogList) {
        for (albumID, album) in list.albums.sorted(by: { $0.key < $1.key }) {
            let fields = catalogEntry(albumID, album).dict ?? [:]
            for case let disk as [Any] in (album["volumes"] as? [Any]) ?? [] {
                for item in disk {
                    guard let id = id(of: item) else { continue }
                    if list.trackAlbums[id] == nil {
                        list.trackAlbums[id] = fields
                    }
                    if list.tracks[id]?["coverUri"] == nil,
                       let cover = album["coverUri"] as? String, !cover.isEmpty {
                        list.tracks[id, default: [:]]["coverUri"] = cover
                    }
                }
            }
        }
        func artists(_ fields: [String: Any]) -> [String] {
            JSON(fields)["artists"].array.compactMap { $0["id"].idText }
        }
        for (id, album) in list.albums.sorted(by: { $0.key < $1.key }) {
            for artist in artists(album) {
                var entry = list.byArtist[artist] ?? ([], [])
                if !entry.albums.contains(id) { entry.albums.append(id) }
                list.byArtist[artist] = entry
            }
        }
        for id in list.files.keys.sorted() {
            let track = list.tracks[id] ?? [:]
            let owners = Set(artists(track) + (list.trackAlbums[id].map(artists) ?? []))
            for artist in owners.sorted() {
                var entry = list.byArtist[artist] ?? ([], [])
                if !entry.tracks.contains(id) { entry.tracks.append(id) }
                list.byArtist[artist] = entry
            }
        }
        list.trackRedirects = list.trackRedirects.filter { oldID, newID in
            guard list.tracks[oldID] == nil, list.files[oldID] == nil else { return false }
            return !TuneCatalogID.isSyntheticTrack(newID) || list.tracks[newID] != nil || list.files[newID] != nil
        }
    }

    /// У этого релиза FckCensor хранит порядок и аудио, а названия есть в ID3-тегах файлов.
    private static func fillCupsizeMetadata(_ list: inout CatalogList) {
        let albumID = "24720439"
        guard list.albums[albumID] != nil else { return }
        let artist: [String: Any] = ["id": 10946087, "name": "CUPSIZE"]
        let featured: [String: Any] = ["name": "17 SEVENTEEN"]
        let titles = [
            "110945082": "ДАВАЙ ТРАХАТЬСЯ В МАШИНЕ",
            "110945083": "люби меня, алина",
            "110945084": "ГИДРОПОН",
            "110945085": "Папик",
            "110945087": "вайфуу",
            "110945088": "я схавал опиат",
            "110945089": "Вирус",
            "110945090": "МОЯ МАМА ПЬЕТ",
            "110945091": "Ты любишь травку",
            "110945092": "Забуду",
            "110945093": "мне похуй",
        ]
        let album: [String: Any] = ["title": "Еби меня, малышка", "artists": [artist], "year": 2023]
        list.albums[albumID]?.merge(album) { existing, fallback in existing is NSNull ? fallback : existing }
        for (id, title) in titles where list.files[id] != nil {
            let artists = id == "110945085" ? [artist, featured] : [artist]
            let metadata: [String: Any] = ["title": title, "artists": artists, "contentWarning": "explicit"]
            list.tracks[id, default: [:]].merge(metadata) { existing, fallback in existing is NSNull ? fallback : existing }
        }
    }

    static func apply(_ target: inout [String: Any], _ spoof: [String: Any]) {
        for (key, value) in spoof {
            if skip.contains(key) || value is NSNull { continue }
            if key == "artists", (value as? [Any])?.isEmpty ?? true { continue }
            if key == "coverUri" {
                if var cover = target["cover"] as? [String: Any] {
                    cover["uri"] = value
                    cover["prefix"] = nil
                    target["cover"] = cover
                }
            }
            target[key] = value
        }
    }

    static func catalogEntry(_ id: String, _ metadata: [String: Any]) -> JSON {
        var fields: [String: Any] = ["id": id]
        apply(&fields, metadata)
        return JSON(fields)
    }

    static func catalogTrack(_ id: String, in list: CatalogList) -> JSON {
        var fields = list.tracks[id] ?? [:]
        fields["available"] = false
        if fields["albums"] == nil, let album = list.trackAlbums[id] {
            fields["albums"] = [album]
            if fields["artists"] == nil { fields["artists"] = album["artists"] }
        }
        return catalogEntry(id, fields)
    }

    static func searchWords(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func matchesQuery(_ query: String, fields: [String]) -> Bool {
        let terms = searchWords(query)
        guard !terms.isEmpty else { return false }
        let allowPrefix = terms.reduce(0) { $0 + $1.count } >= 2
        let tokens = fields.flatMap(searchWords)
        return terms.allSatisfy { term in
            allowPrefix ? tokens.contains { $0.hasPrefix(term) } : tokens.contains(term)
        }
    }
}

/// Чистое состояние объединённого и раздельных списков для тестов и `Uncensor`.
final class CatalogState {
    private let lock = NSLock()
    private var fckRaw: [String: Any]?
    private var catalogRaw: [String: Any]?
    private var fckList: CatalogList?
    private var catalogList: CatalogList?
    private var mergedList: CatalogList?
    private(set) var version: UInt64 = 0

    func setFck(_ root: [String: Any]?) {
        lock.lock()
        fckRaw = root
        rebuildLocked()
        lock.unlock()
    }

    func setCatalog(_ root: [String: Any]?) {
        lock.lock()
        catalogRaw = root
        rebuildLocked()
        lock.unlock()
    }

    func bumpVersion() {
        lock.lock()
        version &+= 1
        lock.unlock()
    }

    var hasFckData: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fckList != nil
    }

    var hasCatalogData: Bool {
        lock.lock()
        defer { lock.unlock() }
        return catalogList != nil
    }

    private func rebuildLocked() {
        fckList = fckRaw.map(CatalogIndex.parseSingle)
        catalogList = catalogRaw.map(CatalogIndex.parseSingle)
        switch (catalogRaw, fckRaw) {
        case (let cat?, let fck?):
            mergedList = CatalogIndex.parseMerged(catalog: cat, fck: fck)
        case (let cat?, nil):
            mergedList = CatalogIndex.parseSingle(cat)
        case (nil, let fck?):
            mergedList = CatalogIndex.parseSingle(fck)
        case (nil, nil):
            mergedList = nil
        }
        version &+= 1
    }

    func current(uncensorEnabled: Bool, catalogEnabled: Bool) -> CatalogList? {
        lock.lock()
        defer { lock.unlock() }
        switch (uncensorEnabled, catalogEnabled) {
        case (true, true): return mergedList
        case (true, false): return fckList
        case (false, true): return catalogList
        case (false, false): return nil
        }
    }

    func catalogOnly(catalogEnabled: Bool) -> CatalogList? {
        guard catalogEnabled else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return catalogList
    }

    func fckOnly(uncensorEnabled: Bool) -> CatalogList? {
        guard uncensorEnabled else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return fckList
    }

    /// Значок «T» — только когда Каталог Tune включён и у трека есть файл именно в каталоге Tune.
    func isCatalogTrack(_ id: String, catalogEnabled: Bool, autoOn: Bool = true) -> Bool {
        guard catalogEnabled, autoOn else { return false }
        lock.lock()
        let found = catalogList?.files[id] != nil
        lock.unlock()
        return found
    }

    /// Значок замка FckCensor — только для треков с файлом в FckCensor и без значка «T».
    func hasFckCensor(_ id: String, uncensorEnabled: Bool, catalogEnabled: Bool, autoOn: Bool = true) -> Bool {
        guard uncensorEnabled, autoOn, !isCatalogTrack(id, catalogEnabled: catalogEnabled, autoOn: autoOn) else { return false }
        lock.lock()
        let found = fckList?.files[id] != nil
        lock.unlock()
        return found
    }

    func hasAudio(_ id: String, uncensorEnabled: Bool, catalogEnabled: Bool, autoOn: Bool = true) -> Bool {
        guard autoOn, let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled) else { return false }
        return list.files[id] != nil
    }

    func catalogTrack(_ id: String, uncensorEnabled: Bool, catalogEnabled: Bool, allowWithoutFile: Bool = false) -> JSON? {
        guard let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled) else { return nil }
        guard allowWithoutFile || list.files[id] != nil else { return nil }
        let track = CatalogIndex.catalogTrack(id, in: list)
        return track["title"].string?.isEmpty == false ? track : nil
    }

    func catalogAlbum(_ id: String, uncensorEnabled: Bool, catalogEnabled: Bool) -> JSON? {
        guard let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled),
              let fields = list.albums[id],
              let title = fields["title"] as? String, !title.isEmpty else { return nil }
        return CatalogIndex.catalogEntry(id, fields)
    }

    func volumes(album id: String, uncensorEnabled: Bool, catalogEnabled: Bool) -> [[String]]? {
        guard let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled),
              let volumes = list.albums[id]?["volumes"] as? [Any] else { return nil }
        let disks = volumes.compactMap { disk in (disk as? [Any])?.compactMap { CatalogIndex.id(of: $0) } }
        return disks.contains { !$0.isEmpty } ? disks : nil
    }

    func catalogArtist(_ id: String, uncensorEnabled: Bool, catalogEnabled: Bool) -> (json: JSON, trackIDs: [String], albumIDs: [String])? {
        guard let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled) ?? catalogOnly(catalogEnabled: catalogEnabled),
              let fields = list.artists[id] else { return nil }
        var obj = fields
        obj["id"] = id
        var seenTracks = Set<String>()
        var trackIDs: [String] = []
        var seenAlbums = Set<String>()
        var albumIDs: [String] = []

        if let ins = list.inserts[id] {
            for tid in ins.tracks where seenTracks.insert(tid).inserted { trackIDs.append(tid) }
            for aid in ins.albums where seenAlbums.insert(aid).inserted { albumIDs.append(aid) }
        }

        func hasArtist(_ obj: [String: Any]) -> Bool {
            JSON(obj)["artists"].array.contains { CatalogIndex.id(of: $0.raw ?? [:]) == id }
        }

        for tid in list.tracks.keys.sorted() {
            if let fields = list.tracks[tid], hasArtist(fields),
               (list.files[tid] != nil || !TuneCatalogID.isSyntheticTrack(tid)),
               seenTracks.insert(tid).inserted {
                trackIDs.append(tid)
            }
        }
        for aid in list.albums.keys.sorted() {
            if let fields = list.albums[aid], hasArtist(fields), seenAlbums.insert(aid).inserted {
                albumIDs.append(aid)
            }
        }
        return (JSON(obj), trackIDs, albumIDs)
    }

    func catalogPlaylist(_ kind: String, catalogEnabled: Bool) -> (fields: [String: Any], trackIDs: [String])? {
        guard let list = catalogOnly(catalogEnabled: catalogEnabled),
              let fields = list.playlists[kind] else { return nil }
        return (fields, CatalogIndex.idList(fields["tracks"]))
    }

    func catalogWaveTrackIDs(catalogEnabled: Bool) -> [String] {
        guard let list = catalogOnly(catalogEnabled: catalogEnabled) else { return [] }
        return list.tracks.keys.filter { TuneCatalogID.isSyntheticTrack($0) && list.files[$0] != nil }.sorted()
    }

    func catalogAudioProfile(_ id: String, catalogEnabled: Bool) -> AudioProfile? {
        guard TuneCatalogID.isSyntheticTrack(id),
              let list = catalogOnly(catalogEnabled: catalogEnabled),
              let raw = list.tracks[id]?["audioProfile"] as? [String: Any] else { return nil }
        return AudioProfile(json: raw)
    }

    func canonicalAudioURL(_ id: String, uncensorEnabled: Bool, catalogEnabled: Bool, autoOn: Bool = true) -> String? {
        guard autoOn, let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled) else { return nil }
        return list.files[id]
    }

    func canonicalAudioRev(_ id: String, uncensorEnabled: Bool, catalogEnabled: Bool, autoOn: Bool = true) -> String? {
        guard autoOn, let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled) else { return nil }
        return list.audioRevs[id]
    }

    func canonicalAudioDurationMs(_ id: String, uncensorEnabled: Bool, catalogEnabled: Bool, autoOn: Bool = true) -> Int? {
        guard autoOn, let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled) else { return nil }
        if let dur = list.audioDurations[id], dur > 0 { return dur }
        if let num = list.tracks[id]?["durationMs"] as? NSNumber, num.intValue > 0 { return num.intValue }
        return nil
    }

    func audioCacheTag(_ id: String, uncensorEnabled: Bool, catalogEnabled: Bool, autoOn: Bool = true) -> String {
        let url = canonicalAudioURL(id, uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled, autoOn: autoOn) ?? ""
        let rev = canonicalAudioRev(id, uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled, autoOn: autoOn) ?? ""
        let dur = canonicalAudioDurationMs(id, uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled, autoOn: autoOn) ?? 0
        let raw = "\(url)|\(rev)|\(dur)"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in raw.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    func resolveWaveSeeds(
        _ seeds: [String],
        uncensorEnabled: Bool,
        catalogEnabled: Bool,
        randomInt: (Int) -> Int = { Int.random(in: 0..<$0) }
    ) -> ResolvedWaveSeeds {
        func syntheticSeedKind(_ seed: String) -> (kind: String, id: String)? {
            if seed.hasPrefix("track:") {
                let id = String(seed.dropFirst("track:".count))
                return TuneCatalogID.isSyntheticTrack(id) ? ("track", id) : nil
            }
            if seed.hasPrefix("album:") {
                let id = String(seed.dropFirst("album:".count))
                return TuneCatalogID.isSyntheticAlbum(id) ? ("album", id) : nil
            }
            if seed.hasPrefix("artist:") {
                let id = String(seed.dropFirst("artist:".count))
                return TuneCatalogID.isSyntheticArtist(id) ? ("artist", id) : nil
            }
            if seed.hasPrefix("playlist:") {
                let rest = String(seed.dropFirst("playlist:".count))
                let sep = rest.firstIndex(of: "_") ?? rest.firstIndex(of: ":")
                let owner = sep.map { String(rest[..<$0]) } ?? ""
                let kind = sep.map { String(rest[rest.index(after: $0)...]) } ?? rest
                if owner == TuneCatalogID.owner || TuneCatalogID.isSyntheticPlaylist(kind) {
                    return ("playlist", kind)
                }
            }
            return nil
        }

        let matched = seeds.compactMap(syntheticSeedKind)
        guard !matched.isEmpty else {
            return ResolvedWaveSeeds(
                yandexSeeds: seeds,
                simpleSeeds: seeds,
                fallbackSeeds: ["user:onyourwave"],
                excludedTrackIDs: [],
                targetEnergy: nil,
                targetBpm: nil,
                synthetic: false
            )
        }

        let extras = seeds.filter { syntheticSeedKind($0) == nil }
        let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled)
            ?? catalogOnly(catalogEnabled: catalogEnabled)

        var realTrackIDs: [String] = []
        var realArtistIDs: [String] = []
        var similarArtistIDs: [String] = []
        var genres: [String] = []
        var excludedTrackIDs: Set<String> = []
        var moodHint: AudioMood? = nil
        var moodMixed = false
        var langHint: WaveLanguage? = nil
        var langMixed = false
        var targetEnergy: Double? = nil
        var targetBpm: Double? = nil

        func addUnique(_ value: String, to target: inout [String]) {
            if !value.isEmpty, !target.contains(value) { target.append(value) }
        }

        func sampleDistinct(_ pool: [String], count: Int) -> [String] {
            guard count > 0, !pool.isEmpty else { return [] }
            if pool.count <= count { return pool }
            var remaining = pool
            var picked: [String] = []
            if count >= 2 && remaining.count >= 4 {
                let half = remaining.count / 2
                let idx1 = max(0, min(half - 1, randomInt(half)))
                picked.append(remaining.remove(at: idx1))
                let tailCount = max(1, remaining.count - max(0, half - 1))
                let idx2 = max(0, min(remaining.count - 1, (half - 1) + randomInt(tailCount)))
                picked.append(remaining.remove(at: idx2))
            }
            while picked.count < count, !remaining.isEmpty {
                let idx = max(0, min(remaining.count - 1, randomInt(remaining.count)))
                picked.append(remaining.remove(at: idx))
            }
            return picked
        }

        func collectArtists(from raw: Any?) {
            for item in JSON(raw ?? []).array {
                if let aid = item["id"].idText, TuneCatalogID.isNumeric(aid), !TuneCatalogID.isSyntheticArtist(aid) {
                    addUnique(aid, to: &realArtistIDs)
                }
            }
        }

        func inspectTrack(_ tid: String, recordProfile: Bool) {
            if !TuneCatalogID.isSyntheticTrack(tid), TuneCatalogID.isNumeric(tid) {
                addUnique(tid, to: &realTrackIDs)
            }
            guard let list else { return }
            let fields = list.tracks[tid]
            collectArtists(from: fields?["artists"])
            let albumFields = list.trackAlbums[tid]
            collectArtists(from: albumFields?["artists"])
            for sim in JSON(fields?["similarArtists"] ?? []).array {
                if let sid = sim.idText, TuneCatalogID.isNumeric(sid), !TuneCatalogID.isSyntheticArtist(sid) {
                    addUnique(sid, to: &similarArtistIDs)
                }
            }
            for rawGenre in JSON(fields?["genres"] ?? []).array.compactMap(\.string) {
                let code = rawGenre.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                addUnique(code, to: &genres)
            }
            if let ag = (albumFields?["genre"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                addUnique(ag, to: &genres)
            }
            if let rawProf = fields?["audioProfile"] as? [String: Any], let prof = AudioProfile(json: rawProf) {
                if recordProfile && targetEnergy == nil {
                    targetEnergy = Double(prof.energy)
                    if prof.tempo >= 30 && prof.tempo <= 240 {
                        targetBpm = Double(prof.tempo)
                    }
                }
                if let existing = moodHint, existing != prof.mood {
                    moodMixed = true
                } else {
                    moodHint = prof.mood
                }
            }
            if let rawLang = fields?["language"] as? String, let lang = WaveLanguage(wire: rawLang) {
                if let existing = langHint, existing != lang {
                    langMixed = true
                } else {
                    langHint = lang
                }
            }
        }

        for item in matched {
            switch item.kind {
            case "track":
                excludedTrackIDs.insert(item.id)
                inspectTrack(item.id, recordProfile: true)
            case "album":
                guard let list else { break }
                if let album = list.albums[item.id] {
                    collectArtists(from: album["artists"])
                    if let ag = (album["genre"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                        addUnique(ag, to: &genres)
                    }
                    let trackIDs = ((album["volumes"] as? [Any]) ?? []).flatMap { ($0 as? [Any])?.compactMap { CatalogIndex.id(of: $0) } ?? [] }
                    for tid in trackIDs {
                        inspectTrack(tid, recordProfile: false)
                    }
                }
            case "artist":
                guard let list else { break }
                let ins = list.inserts[item.id] ?? ([], [])
                let cat = list.byArtist[item.id] ?? ([], [])
                var seenTracks = Set<String>()
                let tids = (ins.tracks + cat.tracks).filter { seenTracks.insert($0).inserted }
                for tid in tids {
                    inspectTrack(tid, recordProfile: false)
                }
                for aid in (ins.albums + cat.albums) {
                    if let album = list.albums[aid] {
                        collectArtists(from: album["artists"])
                        if let ag = (album["genre"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                            addUnique(ag, to: &genres)
                        }
                    }
                }
            case "playlist":
                guard let list, let fields = list.playlists[item.id] else { break }
                let tids = CatalogIndex.idList(fields["tracks"])
                for tid in tids {
                    inspectTrack(tid, recordProfile: false)
                }
            default:
                break
            }
        }

        let effectiveMood = moodMixed ? nil : moodHint
        let effectiveLang = langMixed ? nil : langHint

        var settingSeeds: [String] = []
        if let mood = effectiveMood, !extras.contains(where: { $0.hasPrefix("settingMoodEnergy:") }) {
            settingSeeds.append("settingMoodEnergy:\(mood.rawValue)")
        }
        if let lang = effectiveLang, !extras.contains(where: { $0.hasPrefix("settingLanguage:") }) {
            switch lang {
            case .russian: settingSeeds.append("settingLanguage:russian")
            case .foreign: settingSeeds.append("settingLanguage:not-russian")
            case .instrumental: settingSeeds.append("settingLanguage:without-words")
            }
        }

        let simpleBase: [String]
        var primary: [String] = []
        if !realTrackIDs.isEmpty {
            let pickedTracks = sampleDistinct(realTrackIDs, count: min(5, realTrackIDs.count))
            primary = pickedTracks.map { "track:\($0)" }
            simpleBase = ["track:\(realTrackIDs[0])"]
        } else if !realArtistIDs.isEmpty {
            let mainArtist = realArtistIDs[0]
            addUnique("artist:\(mainArtist)", to: &primary)
            for aid in realArtistIDs.dropFirst().prefix(1) {
                addUnique("artist:\(aid)", to: &primary)
            }
            let simPool = similarArtistIDs.filter { !realArtistIDs.contains($0) }
            for sid in sampleDistinct(simPool, count: max(0, 3 - primary.count)) {
                addUnique("artist:\(sid)", to: &primary)
            }
            simpleBase = ["artist:\(mainArtist)"]
        } else if !similarArtistIDs.isEmpty {
            let picked = sampleDistinct(similarArtistIDs, count: 3)
            primary = picked.map { "artist:\($0)" }
            simpleBase = ["artist:\(similarArtistIDs[0])"]
        } else if let genre = genres.first {
            primary = ["genre:\(genre)"]
            simpleBase = ["genre:\(genre)"]
        } else {
            primary = ["user:onyourwave"]
            simpleBase = ["user:onyourwave"]
        }

        if primary != ["user:onyourwave"] {
            for s in settingSeeds where !primary.contains(s) {
                primary.append(s)
            }
        }
        for seed in extras where !primary.contains(seed) {
            primary.append(seed)
        }

        var simpleSeeds = simpleBase
        for seed in extras where !simpleSeeds.contains(seed) {
            simpleSeeds.append(seed)
        }

        var fallback = ["user:onyourwave"]
        for s in settingSeeds where !fallback.contains(s) {
            fallback.append(s)
        }
        for seed in extras where !fallback.contains(seed) {
            fallback.append(seed)
        }

        return ResolvedWaveSeeds(
            yandexSeeds: primary,
            simpleSeeds: simpleSeeds,
            fallbackSeeds: fallback,
            excludedTrackIDs: excludedTrackIDs,
            targetEnergy: targetEnergy,
            targetBpm: targetBpm,
            synthetic: true
        )
    }

    func search(
        _ query: String,
        tracks wantTracks: Bool,
        albums wantAlbums: Bool,
        artists wantArtists: Bool = false,
        playlists wantPlaylists: Bool = false,
        uncensorEnabled: Bool,
        catalogEnabled: Bool
    ) -> (tracks: [JSON], albums: [JSON], artists: [JSON], playlists: [(kind: String, fields: [String: Any])]) {
        guard let list = current(uncensorEnabled: uncensorEnabled, catalogEnabled: catalogEnabled) else {
            return ([], [], [], [])
        }
        let terms = CatalogIndex.searchWords(query)
        guard !terms.isEmpty else { return ([], [], [], []) }

        func matchTitleObjects(_ entries: [JSON], titleKey: String = "title") -> [JSON] {
            entries.compactMap { entry -> (JSON, Bool)? in
                guard let title = entry[titleKey].string, !title.isEmpty else { return nil }
                let names = entry["artists"].array + entry["albums"][0]["artists"].array
                let fields = [title, entry["version"].string, entry["albums"][0]["title"].string].compactMap { $0 }
                    + names.compactMap { $0["name"].string }
                guard CatalogIndex.matchesQuery(query, fields: fields) else { return nil }
                return (entry, CatalogIndex.searchWords(title) == terms)
            }.sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 }
                return (lhs.0[titleKey].string ?? "", lhs.0["id"].idText ?? "")
                    < (rhs.0[titleKey].string ?? "", rhs.0["id"].idText ?? "")
            }.map(\.0)
        }

        let foundTracks = wantTracks
            ? matchTitleObjects(list.tracks.keys.filter { list.files[$0] != nil }.map { CatalogIndex.catalogTrack($0, in: list) })
            : []
        let foundAlbums = wantAlbums
            ? matchTitleObjects(list.albums.map { CatalogIndex.catalogEntry($0.key, $0.value) })
            : []
        let catList = catalogOnly(catalogEnabled: catalogEnabled)
        let foundArtists: [JSON] = wantArtists && catList != nil
            ? matchTitleObjects(catList!.artists.map { CatalogIndex.catalogEntry($0.key, $0.value) }, titleKey: "name")
            : []
        let foundPlaylists: [(kind: String, fields: [String: Any])] = wantPlaylists && catList != nil
            ? catList!.playlists.compactMap { kind, fields -> (kind: String, fields: [String: Any], exact: Bool)? in
                guard let title = fields["title"] as? String, !title.isEmpty else { return nil }
                let desc = fields["description"] as? String ?? ""
                guard CatalogIndex.matchesQuery(query, fields: [title, desc]) else { return nil }
                return (kind, fields, CatalogIndex.searchWords(title) == terms)
            }.sorted { lhs, rhs in
                if lhs.exact != rhs.exact { return lhs.exact }
                return ((lhs.fields["title"] as? String) ?? "", lhs.kind)
                    < ((rhs.fields["title"] as? String) ?? "", rhs.kind)
            }.map { ($0.kind, $0.fields) }
            : []

        return (foundTracks, foundAlbums, foundArtists, foundPlaylists)
    }
}

/// Состояние элемента с LWW-меткой времени (epoch секунд) для `tune-sync:v1`.
struct SyncItemState: Codable, Equatable {
    var active: Bool
    var ts: Int64
}

/// Локальная медиатека для синтетических треков, альбомов, исполнителей и плейлистов Каталога Tune.
struct CatalogLibrary: Codable, Equatable {
    var likedTracks: [String] = []
    var dislikedTracks: [String] = []
    var likedAlbums: [String] = []
    var likedArtists: [String] = []
    var dislikedArtists: [String] = []
    var likedPlaylists: [String] = []
    var playlistTracks: [String: [String]] = [:]
    var playlistTrackAdded: [String: [String: Int64]] = [:]
    var pins: [String] = []
    var history: [String: Int64] = [:]
    var remotePlayTimes: [String: Int64] = [:]

    var likedTracksMeta: [String: SyncItemState] = [:]
    var dislikedTracksMeta: [String: SyncItemState] = [:]
    var likedAlbumsMeta: [String: SyncItemState] = [:]
    var likedArtistsMeta: [String: SyncItemState] = [:]
    var dislikedArtistsMeta: [String: SyncItemState] = [:]
    var likedPlaylistsMeta: [String: SyncItemState] = [:]
    var playlistMeta: [String: Int64] = [:]
    var pinsMeta: [String: SyncItemState] = [:]

    enum CodingKeys: String, CodingKey {
        case likedTracks, dislikedTracks, likedAlbums, likedArtists, dislikedArtists, likedPlaylists
        case playlistTracks, playlistTrackAdded, pins, history, remotePlayTimes
        case likedTracksMeta, dislikedTracksMeta, likedAlbumsMeta, likedArtistsMeta, dislikedArtistsMeta, likedPlaylistsMeta
        case playlistMeta, pinsMeta
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        likedTracks = try c.decodeIfPresent([String].self, forKey: .likedTracks) ?? []
        dislikedTracks = try c.decodeIfPresent([String].self, forKey: .dislikedTracks) ?? []
        likedAlbums = try c.decodeIfPresent([String].self, forKey: .likedAlbums) ?? []
        likedArtists = try c.decodeIfPresent([String].self, forKey: .likedArtists) ?? []
        dislikedArtists = try c.decodeIfPresent([String].self, forKey: .dislikedArtists) ?? []
        likedPlaylists = try c.decodeIfPresent([String].self, forKey: .likedPlaylists) ?? []
        playlistTracks = try c.decodeIfPresent([String: [String]].self, forKey: .playlistTracks) ?? [:]
        playlistTrackAdded = try c.decodeIfPresent([String: [String: Int64]].self, forKey: .playlistTrackAdded) ?? [:]
        pins = try c.decodeIfPresent([String].self, forKey: .pins) ?? []
        history = try c.decodeIfPresent([String: Int64].self, forKey: .history) ?? [:]
        Self.trimHistory(&history)
        remotePlayTimes = try c.decodeIfPresent([String: Int64].self, forKey: .remotePlayTimes) ?? [:]
        Self.trimRemotePlayTimes(&remotePlayTimes)
        likedTracksMeta = try c.decodeIfPresent([String: SyncItemState].self, forKey: .likedTracksMeta) ?? [:]
        dislikedTracksMeta = try c.decodeIfPresent([String: SyncItemState].self, forKey: .dislikedTracksMeta) ?? [:]
        likedAlbumsMeta = try c.decodeIfPresent([String: SyncItemState].self, forKey: .likedAlbumsMeta) ?? [:]
        likedArtistsMeta = try c.decodeIfPresent([String: SyncItemState].self, forKey: .likedArtistsMeta) ?? [:]
        dislikedArtistsMeta = try c.decodeIfPresent([String: SyncItemState].self, forKey: .dislikedArtistsMeta) ?? [:]
        likedPlaylistsMeta = try c.decodeIfPresent([String: SyncItemState].self, forKey: .likedPlaylistsMeta) ?? [:]
        playlistMeta = try c.decodeIfPresent([String: Int64].self, forKey: .playlistMeta) ?? [:]
        pinsMeta = try c.decodeIfPresent([String: SyncItemState].self, forKey: .pinsMeta) ?? [:]
    }

    var hasActiveData: Bool {
        !likedTracks.isEmpty || !dislikedTracks.isEmpty || !likedAlbums.isEmpty
            || !likedArtists.isEmpty || !dislikedArtists.isEmpty || !likedPlaylists.isEmpty
            || playlistTracks.values.contains { !$0.isEmpty } || !pins.isEmpty || !history.isEmpty || !remotePlayTimes.isEmpty
    }

    private static func pushFront(_ list: inout [String], _ id: String) {
        list.removeAll { $0 == id }
        list.insert(id, at: 0)
    }

    mutating func setTrackLiked(_ id: String, _ liked: Bool, now: Int64? = nil) {
        let ts = now ?? TuneSyncCodec.nowSeconds()
        if liked {
            if dislikedTracks.contains(id) || dislikedTracksMeta[id]?.active == true {
                dislikedTracks.removeAll { $0 == id }
                dislikedTracksMeta[id] = SyncItemState(active: false, ts: ts)
            }
            Self.pushFront(&likedTracks, id)
        } else {
            likedTracks.removeAll { $0 == id }
        }
        likedTracksMeta[id] = SyncItemState(active: liked, ts: ts)
    }

    mutating func setTrackDisliked(_ id: String, _ disliked: Bool, now: Int64? = nil) {
        let ts = now ?? TuneSyncCodec.nowSeconds()
        if disliked {
            if likedTracks.contains(id) || likedTracksMeta[id]?.active == true {
                likedTracks.removeAll { $0 == id }
                likedTracksMeta[id] = SyncItemState(active: false, ts: ts)
            }
            Self.pushFront(&dislikedTracks, id)
        } else {
            dislikedTracks.removeAll { $0 == id }
        }
        dislikedTracksMeta[id] = SyncItemState(active: disliked, ts: ts)
    }

    mutating func setAlbumLiked(_ id: String, _ liked: Bool, now: Int64? = nil) {
        let ts = now ?? TuneSyncCodec.nowSeconds()
        if liked {
            Self.pushFront(&likedAlbums, id)
        } else {
            likedAlbums.removeAll { $0 == id }
        }
        likedAlbumsMeta[id] = SyncItemState(active: liked, ts: ts)
    }

    mutating func setArtistLiked(_ id: String, _ liked: Bool, now: Int64? = nil) {
        let ts = now ?? TuneSyncCodec.nowSeconds()
        if liked {
            if dislikedArtists.contains(id) || dislikedArtistsMeta[id]?.active == true {
                dislikedArtists.removeAll { $0 == id }
                dislikedArtistsMeta[id] = SyncItemState(active: false, ts: ts)
            }
            Self.pushFront(&likedArtists, id)
        } else {
            likedArtists.removeAll { $0 == id }
        }
        likedArtistsMeta[id] = SyncItemState(active: liked, ts: ts)
    }

    mutating func setArtistDisliked(_ id: String, _ disliked: Bool, now: Int64? = nil) {
        let ts = now ?? TuneSyncCodec.nowSeconds()
        if disliked {
            if likedArtists.contains(id) || likedArtistsMeta[id]?.active == true {
                likedArtists.removeAll { $0 == id }
                likedArtistsMeta[id] = SyncItemState(active: false, ts: ts)
            }
            Self.pushFront(&dislikedArtists, id)
        } else {
            dislikedArtists.removeAll { $0 == id }
        }
        dislikedArtistsMeta[id] = SyncItemState(active: disliked, ts: ts)
    }

    mutating func setPlaylistLiked(_ kind: String, _ liked: Bool, now: Int64? = nil) {
        let ts = now ?? TuneSyncCodec.nowSeconds()
        if liked {
            Self.pushFront(&likedPlaylists, kind)
        } else {
            likedPlaylists.removeAll { $0 == kind }
        }
        likedPlaylistsMeta[kind] = SyncItemState(active: liked, ts: ts)
    }

    /// Возвращает число реально добавленных новых треков (без дубликатов).
    @discardableResult
    mutating func addPlaylistTracks(_ ids: [String], to key: String, atEnd: Bool = false, now: Int64? = nil) -> Int {
        var list = playlistTracks[key] ?? []
        let oldList = list
        let before = Set(list)
        let ts = now ?? TuneSyncCodec.nowSeconds()
        var dates = playlistTrackAdded[key] ?? [:]
        if atEnd {
            for id in ids where !list.contains(id) {
                list.append(id)
            }
        } else {
            for id in ids.reversed() {
                Self.pushFront(&list, id)
            }
        }
        for id in ids {
            if dates[id] == nil || !before.contains(id) {
                dates[id] = ts
            }
        }
        playlistTracks[key] = list
        if !dates.isEmpty { playlistTrackAdded[key] = dates }
        if list != oldList || playlistMeta[key] == nil {
            playlistMeta[key] = ts
        }
        return Set(list).subtracting(before).count
    }

    mutating func removePlaylistTrack(_ trackID: String, from key: String, now: Int64? = nil) -> Bool {
        guard var list = playlistTracks[key] else { return false }
        let before = list.count
        list.removeAll { $0 == trackID }
        if list.isEmpty {
            playlistTracks.removeValue(forKey: key)
            playlistTrackAdded.removeValue(forKey: key)
        } else {
            playlistTracks[key] = list
            playlistTrackAdded[key]?[trackID] = nil
        }
        if list.count != before {
            playlistMeta[key] = now ?? TuneSyncCodec.nowSeconds()
        }
        return list.count != before
    }

    mutating func movePlaylistTrack(_ trackID: String, in key: String, before nextID: String?, now: Int64? = nil) {
        guard var list = playlistTracks[key], let from = list.firstIndex(of: trackID) else { return }
        let oldList = list
        list.remove(at: from)
        if let nextID, let target = list.firstIndex(of: nextID) {
            list.insert(trackID, at: target)
        } else {
            list.append(trackID)
        }
        playlistTracks[key] = list
        if list != oldList {
            playlistMeta[key] = now ?? TuneSyncCodec.nowSeconds()
        }
    }

    mutating func clearPlaylist(_ key: String, now: Int64? = nil) {
        playlistTracks.removeValue(forKey: key)
        playlistTrackAdded.removeValue(forKey: key)
        playlistMeta[key] = now ?? TuneSyncCodec.nowSeconds()
    }

    var likedTrackEntries: [(id: String, ts: Int64?)] {
        likedTracks.map { id in
            let meta = likedTracksMeta[id]
            return (id, meta?.active == true ? meta?.ts : nil)
        }
    }

    func playlistTrackEntries(key: String) -> [(id: String, ts: Int64?)] {
        let list = playlistTracks[key] ?? []
        let dates = playlistTrackAdded[key] ?? [:]
        let fallback = playlistMeta[key]
        return list.map { ($0, dates[$0] ?? fallback) }
    }

    mutating func setPin(_ key: String, pinned: Bool, now: Int64? = nil) {
        let ts = now ?? TuneSyncCodec.nowSeconds()
        if pinned {
            Self.pushFront(&pins, key)
        } else {
            pins.removeAll { $0 == key }
        }
        pinsMeta[key] = SyncItemState(active: pinned, ts: ts)
    }

    var latestHistoryTs: Int64? {
        history.values.max()
    }

    var historyEntries: [(id: String, ts: Int64)] {
        Self.sortedTimestamps(history, limit: TuneSyncCodec.maxHistoryEntries)
    }

    mutating func recordHistory(_ id: String, now: Int64? = nil) {
        let ts = now ?? TuneSyncCodec.nowSeconds()
        if let prev = history[id], prev >= ts { return }
        history[id] = ts
        Self.trimHistory(&history)
    }

    var remotePlayTimeEntries: [(id: String, ts: Int64)] {
        Self.sortedTimestamps(remotePlayTimes, limit: TuneSyncCodec.maxRemotePlayTimes)
    }

    @discardableResult
    mutating func recordRemotePlayTime(_ id: String, now: Int64? = nil) -> Bool {
        guard !id.isEmpty else { return false }
        let ts = now ?? TuneSyncCodec.nowSeconds()
        if let prev = remotePlayTimes[id], prev >= ts { return false }
        remotePlayTimes[id] = ts
        Self.trimRemotePlayTimes(&remotePlayTimes)
        return true
    }

    @discardableResult
    mutating func seedRemotePlayTimes(_ times: [String: Int64]) -> Bool {
        var changed = false
        for (id, ts) in Self.sortedTimestamps(times, limit: TuneSyncCodec.maxRemotePlayTimes) where !id.isEmpty && ts > 0 {
            if let prev = remotePlayTimes[id], prev >= ts { continue }
            remotePlayTimes[id] = ts
            changed = true
        }
        if changed { Self.trimRemotePlayTimes(&remotePlayTimes) }
        return changed
    }

    private static func sortedTimestamps(_ map: [String: Int64], limit: Int) -> [(id: String, ts: Int64)] {
        map.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }.prefix(limit).map { (id: $0.key, ts: $0.value) }
    }

    private static func trimTimestampMap(_ map: inout [String: Int64], limit: Int) {
        guard map.count > limit else { return }
        let kept = sortedTimestamps(map, limit: limit)
        map = Dictionary(uniqueKeysWithValues: kept.map { ($0.id, $0.ts) })
    }

    static func trimHistory(_ map: inout [String: Int64]) {
        trimTimestampMap(&map, limit: TuneSyncCodec.maxHistoryEntries)
    }

    static func trimRemotePlayTimes(_ map: inout [String: Int64]) {
        trimTimestampMap(&map, limit: TuneSyncCodec.maxRemotePlayTimes)
    }

    /// Заполняет недостающие LWW-метки для устаревших записей без меток времени.
    @discardableResult
    mutating func ensureMigrated(now: Int64 = TuneSyncCodec.nowSeconds()) -> Bool {
        var changed = false
        func seed(_ list: [String], into meta: inout [String: SyncItemState]) {
            for (index, id) in list.enumerated() where meta[id] == nil || meta[id]?.active == false {
                meta[id] = SyncItemState(active: true, ts: now - Int64(index))
                changed = true
            }
        }
        seed(likedTracks, into: &likedTracksMeta)
        seed(dislikedTracks, into: &dislikedTracksMeta)
        seed(likedAlbums, into: &likedAlbumsMeta)
        seed(likedArtists, into: &likedArtistsMeta)
        seed(dislikedArtists, into: &dislikedArtistsMeta)
        seed(likedPlaylists, into: &likedPlaylistsMeta)
        seed(pins, into: &pinsMeta)
        for (offset, key) in playlistTracks.keys.sorted().enumerated() where playlistMeta[key] == nil {
            playlistMeta[key] = now - Int64(offset)
            changed = true
        }
        return changed
    }

    mutating func rebuildActiveArrays() {
        func activeList(_ meta: [String: SyncItemState]) -> [String] {
            meta.filter(\.value.active)
                .sorted { lhs, rhs in
                    if lhs.value.ts != rhs.value.ts { return lhs.value.ts > rhs.value.ts }
                    return lhs.key < rhs.key
                }
                .map(\.key)
        }
        likedTracks = activeList(likedTracksMeta)
        dislikedTracks = activeList(dislikedTracksMeta)
        likedAlbums = activeList(likedAlbumsMeta)
        likedArtists = activeList(likedArtistsMeta)
        dislikedArtists = activeList(dislikedArtistsMeta)
        likedPlaylists = activeList(likedPlaylistsMeta)
        pins = activeList(pinsMeta)
        playlistTracks = playlistTracks.filter { !$0.value.isEmpty }
    }

    static func merge(
        local: CatalogLibrary,
        remote: CatalogLibrary,
        now: Int64 = TuneSyncCodec.nowSeconds()
    ) -> (merged: CatalogLibrary, changedLocal: Bool, localDiffersFromRemote: Bool) {
        var lhs = local
        var rhs = remote
        _ = lhs.ensureMigrated(now: now)
        _ = rhs.ensureMigrated(now: now)

        func mergeMeta(_ a: [String: SyncItemState], _ b: [String: SyncItemState]) -> [String: SyncItemState] {
            var out = a
            for (key, rb) in b {
                if let la = out[key] {
                    if rb.ts > la.ts {
                        out[key] = rb
                    } else if rb.ts == la.ts && rb.active && !la.active {
                        out[key] = rb
                    }
                } else {
                    out[key] = rb
                }
            }
            return out
        }

        func reconcile(_ likes: inout [String: SyncItemState], _ dislikes: inout [String: SyncItemState]) {
            let shared = Set(likes.keys).intersection(dislikes.keys)
            for id in shared {
                guard let l = likes[id], let d = dislikes[id], l.active && d.active else { continue }
                if d.ts > l.ts {
                    likes[id] = SyncItemState(active: false, ts: d.ts)
                } else {
                    dislikes[id] = SyncItemState(active: false, ts: l.ts)
                }
            }
        }

        var merged = CatalogLibrary()
        merged.likedTracksMeta = mergeMeta(lhs.likedTracksMeta, rhs.likedTracksMeta)
        merged.dislikedTracksMeta = mergeMeta(lhs.dislikedTracksMeta, rhs.dislikedTracksMeta)
        reconcile(&merged.likedTracksMeta, &merged.dislikedTracksMeta)
        merged.likedAlbumsMeta = mergeMeta(lhs.likedAlbumsMeta, rhs.likedAlbumsMeta)
        merged.likedArtistsMeta = mergeMeta(lhs.likedArtistsMeta, rhs.likedArtistsMeta)
        merged.dislikedArtistsMeta = mergeMeta(lhs.dislikedArtistsMeta, rhs.dislikedArtistsMeta)
        reconcile(&merged.likedArtistsMeta, &merged.dislikedArtistsMeta)
        merged.likedPlaylistsMeta = mergeMeta(lhs.likedPlaylistsMeta, rhs.likedPlaylistsMeta)
        merged.pinsMeta = mergeMeta(lhs.pinsMeta, rhs.pinsMeta)

        let allPlaylistKeys = Set(lhs.playlistMeta.keys)
            .union(rhs.playlistMeta.keys)
            .union(lhs.playlistTracks.keys)
            .union(rhs.playlistTracks.keys)
        for key in allPlaylistKeys {
            let lts = lhs.playlistMeta[key]
            let rts = rhs.playlistMeta[key]
            let lTracks = lhs.playlistTracks[key] ?? []
            let rTracks = rhs.playlistTracks[key] ?? []
            let takeRemote: Bool
            switch (lts, rts) {
            case (nil, .some):
                takeRemote = true
            case (.some, nil):
                takeRemote = false
            case (let l?, let r?):
                if r > l {
                    takeRemote = true
                } else if r < l {
                    takeRemote = false
                } else if lTracks == rTracks {
                    takeRemote = false
                } else if rTracks.isEmpty != lTracks.isEmpty {
                    takeRemote = !rTracks.isEmpty
                } else if rTracks.count != lTracks.count {
                    takeRemote = rTracks.count > lTracks.count
                } else {
                    takeRemote = rTracks.joined(separator: ".") > lTracks.joined(separator: ".")
                }
            case (nil, nil):
                takeRemote = rTracks.count > lTracks.count
            }
            if takeRemote {
                if !rTracks.isEmpty { merged.playlistTracks[key] = rTracks }
                if let rts { merged.playlistMeta[key] = rts }
            } else {
                if !lTracks.isEmpty { merged.playlistTracks[key] = lTracks }
                if let lts { merged.playlistMeta[key] = lts }
            }
            if let finalList = merged.playlistTracks[key], !finalList.isEmpty {
                var dates: [String: Int64] = [:]
                let lDates = lhs.playlistTrackAdded[key] ?? [:]
                let rDates = rhs.playlistTrackAdded[key] ?? [:]
                for id in finalList {
                    if let d = [lDates[id], rDates[id]].compactMap({ $0 }).max() {
                        dates[id] = d
                    }
                }
                if !dates.isEmpty { merged.playlistTrackAdded[key] = dates }
            }
        }

        merged.history = lhs.history
        for (id, rts) in rhs.history {
            if let lts = merged.history[id] {
                if rts > lts { merged.history[id] = rts }
            } else {
                merged.history[id] = rts
            }
        }
        Self.trimHistory(&merged.history)

        merged.remotePlayTimes = lhs.remotePlayTimes
        for (id, rts) in rhs.remotePlayTimes {
            if let lts = merged.remotePlayTimes[id] {
                if rts > lts { merged.remotePlayTimes[id] = rts }
            } else {
                merged.remotePlayTimes[id] = rts
            }
        }
        Self.trimRemotePlayTimes(&merged.remotePlayTimes)

        merged.rebuildActiveArrays()
        let changedLocal = merged != local
        let differsFromRemote = merged != rhs
        return (merged, changedLocal, differsFromRemote)
    }
}

/// Протокол синхронизации медиатеки Каталога Tune (`tune-sync:v1`).
enum TuneSyncCodec {
    static let maxDescriptionLength = 490
    static let maxHistoryEntries = 100
    static let maxRemotePlayTimes = 25
    static let tsEpoch: Int64 = 1_700_000_000
    static let tombstoneTTL: Int64 = 2_592_000
    static let shardZeroHeader = "Служебный плейлист Tune — синхронизация лайков и медиатеки Каталога Tune между устройствами. Не удаляйте его (в Tune он скрыт)."

    enum RemoteParseResult: Equatable {
        case empty
        case incomplete(String)
        case ready(libraries: [CatalogLibrary], duplicatesDetected: Bool, needsCleanup: Bool)
    }

    static func nowSeconds() -> Int64 {
        Int64(Date().timeIntervalSince1970)
    }

    static func shardHeader(index: Int) -> String {
        if index == 0 { return shardZeroHeader }
        return "Служебный плейлист Tune (часть \(index + 1)) — синхронизация Каталога Tune. Не удаляйте."
    }

    static func playlistTitle(index: Int) -> String {
        index == 0 ? "Tune Sync" : "Tune Sync \(index + 1)"
    }

    static func isSyncPlaylist(title: String, description: String?) -> Bool {
        if let description, description.contains("[tune-sync:v1:") { return true }
        if title == "Tune Sync" { return true }
        return title.range(of: "^Tune Sync [2-9]\\d*$", options: .regularExpression) != nil
    }

    static func shardIndexFromTitle(_ title: String) -> Int? {
        if title == "Tune Sync" { return 0 }
        guard title.range(of: "^Tune Sync [2-9]\\d*$", options: .regularExpression) != nil,
              let part = Int(title.dropFirst("Tune Sync ".count)), part >= 2 else { return nil }
        return part - 1
    }

    static func encodeId(_ raw: String, base: Int64) -> String {
        guard !raw.isEmpty else { return "" }
        if TuneCatalogID.isNumeric(raw), let n = Int64(raw),
           n > base && n <= base + 999_999_999 {
            return String(n - base, radix: 36, uppercase: false)
        }
        return "~\(raw)"
    }

    static func decodeId(_ token: String, base: Int64) -> String? {
        guard !token.isEmpty else { return nil }
        if token.hasPrefix("~") {
            let raw = String(token.dropFirst())
            return raw.isEmpty ? nil : raw
        }
        guard let delta = Int64(token, radix: 36), delta > 0 && delta <= 999_999_999 else {
            return nil
        }
        return String(base + delta)
    }

    static func encodeTs(_ epochSec: Int64) -> String {
        String(max(0, epochSec - tsEpoch), radix: 36, uppercase: false)
    }

    static func decodeTs(_ token: String) -> Int64? {
        guard !token.isEmpty, let delta = Int64(token, radix: 36), delta >= 0 else { return nil }
        return tsEpoch + delta
    }

    private static func pinBase(for kind: String) -> Int64? {
        switch kind {
        case "album": return TuneCatalogID.syntheticAlbumBase
        case "artist": return TuneCatalogID.syntheticArtistBase
        case "playlist": return TuneCatalogID.syntheticPlaylistBase
        case "track": return TuneCatalogID.syntheticTrackBase
        default: return nil
        }
    }

    private static func isAllowedPayload(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57)
                || v == 95 || v == 43 || v == 64 || v == 46 || v == 44 || v == 61 || v == 58 || v == 59 || v == 126 || v == 45
        }
    }

    static func encode(_ library: CatalogLibrary, uid: String? = nil, now: Int64 = nowSeconds()) -> String {
        var lib = library
        _ = lib.ensureMigrated(now: now)

        var sections: [String] = []

        func encodeSet(_ code: String, _ meta: [String: SyncItemState], base: Int64) {
            let items = meta.filter { _, state in
                state.active || (now - state.ts) <= tombstoneTTL
            }.sorted { lhs, rhs in
                if lhs.value.ts != rhs.value.ts { return lhs.value.ts > rhs.value.ts }
                if lhs.value.active != rhs.value.active { return lhs.value.active }
                return lhs.key < rhs.key
            }.compactMap { id, state -> String? in
                let enc = encodeId(id, base: base)
                guard !enc.isEmpty else { return nil }
                return "\(state.active ? "+" : "-")\(enc)@\(encodeTs(state.ts))"
            }
            if !items.isEmpty {
                sections.append("\(code):\(items.joined(separator: ","))")
            }
        }

        encodeSet("L", lib.likedTracksMeta, base: TuneCatalogID.syntheticTrackBase)
        encodeSet("D", lib.dislikedTracksMeta, base: TuneCatalogID.syntheticTrackBase)
        encodeSet("A", lib.likedAlbumsMeta, base: TuneCatalogID.syntheticAlbumBase)
        encodeSet("R", lib.likedArtistsMeta, base: TuneCatalogID.syntheticArtistBase)
        encodeSet("B", lib.dislikedArtistsMeta, base: TuneCatalogID.syntheticArtistBase)
        encodeSet("Q", lib.likedPlaylistsMeta, base: TuneCatalogID.syntheticPlaylistBase)

        let allPlKeys = Set(lib.playlistTracks.keys).union(lib.playlistMeta.keys)
        var plEntries: [(kind: String, line: String)] = []
        for key in allPlKeys {
            let wireKind: String
            if let uid, !uid.isEmpty {
                if key.hasPrefix("\(uid):") {
                    wireKind = String(key.dropFirst(uid.count + 1))
                } else if key.contains(":") {
                    continue
                } else {
                    wireKind = key
                }
            } else {
                wireKind = key
            }
            guard !wireKind.isEmpty else { continue }
            let tracks = lib.playlistTracks[key] ?? []
            let ts = lib.playlistMeta[key] ?? now
            if tracks.isEmpty && (lib.playlistMeta[key] == nil || (now - ts) > tombstoneTTL) {
                continue
            }
            let encTracks = tracks.map { encodeId($0, base: TuneCatalogID.syntheticTrackBase) }.filter { !$0.isEmpty }
            plEntries.append((wireKind, "\(wireKind)@\(encodeTs(ts))=\(encTracks.joined(separator: "."))"))
        }
        if !plEntries.isEmpty {
            plEntries.sort { $0.kind < $1.kind }
            sections.append("P:\(plEntries.map(\.line).joined(separator: ","))")
        }

        let pinEntries = lib.pinsMeta.filter { _, state in
            state.active || (now - state.ts) <= tombstoneTTL
        }.sorted { lhs, rhs in
            if lhs.value.ts != rhs.value.ts { return lhs.value.ts > rhs.value.ts }
            if lhs.value.active != rhs.value.active { return lhs.value.active }
            return lhs.key < rhs.key
        }.compactMap { key, state -> String? in
            guard let colon = key.firstIndex(of: ":") else { return nil }
            let pinKind = String(key[..<colon])
            let rawId = String(key[key.index(after: colon)...])
            guard !pinKind.isEmpty, !rawId.isEmpty, let base = pinBase(for: pinKind) else { return nil }
            let encId = encodeId(rawId, base: base)
            return "\(state.active ? "+" : "-")\(pinKind):\(encId)@\(encodeTs(state.ts))"
        }
        if !pinEntries.isEmpty {
            sections.append("N:\(pinEntries.joined(separator: ","))")
        }

        func encodeTimestampSection(_ code: String, _ entries: [(id: String, ts: Int64)]) {
            let items = entries.compactMap { entry -> String? in
                let encId = encodeId(entry.id, base: TuneCatalogID.syntheticTrackBase)
                guard !encId.isEmpty else { return nil }
                return "\(encId)@\(encodeTs(entry.ts))"
            }
            if !items.isEmpty {
                sections.append("\(code):\(items.joined(separator: ","))")
            }
        }
        encodeTimestampSection("H", lib.historyEntries)
        encodeTimestampSection("T", lib.remotePlayTimeEntries)

        return sections.joined(separator: ";")
    }

    static func decode(_ payload: String, uid: String? = nil) -> CatalogLibrary? {
        if payload.isEmpty { return CatalogLibrary() }
        guard isAllowedPayload(payload) else { return nil }

        var lib = CatalogLibrary()

        func parseSetEntry(_ token: String, base: Int64) -> (id: String, state: SyncItemState)? {
            guard let sign = token.first, sign == "+" || sign == "-",
                  let at = token.lastIndex(of: "@") else { return nil }
            let idStart = token.index(after: token.startIndex)
            guard idStart < at else { return nil }
            let encId = String(token[idStart..<at])
            let tsTok = String(token[token.index(after: at)...])
            guard let rawId = decodeId(encId, base: base),
                  let ts = decodeTs(tsTok) else { return nil }
            return (rawId, SyncItemState(active: sign == "+", ts: ts))
        }

        func fillSet(_ body: String, base: Int64, into meta: inout [String: SyncItemState]) {
            for part in body.split(separator: ",", omittingEmptySubsequences: false) where !part.isEmpty {
                if let parsed = parseSetEntry(String(part), base: base) {
                    meta[parsed.id] = parsed.state
                }
            }
        }

        func fillTimestamps(_ body: Substring, into map: inout [String: Int64], limit: Int) {
            for entry in body.split(separator: ",", omittingEmptySubsequences: false) where !entry.isEmpty {
                guard let at = entry.lastIndex(of: "@") else { continue }
                let encId = String(entry[..<at])
                let tsTok = String(entry[entry.index(after: at)...])
                guard !encId.isEmpty,
                      let rawId = decodeId(encId, base: TuneCatalogID.syntheticTrackBase),
                      let ts = decodeTs(tsTok) else { continue }
                if let prev = map[rawId], prev >= ts { continue }
                map[rawId] = ts
            }
            if limit == TuneSyncCodec.maxHistoryEntries {
                CatalogLibrary.trimHistory(&map)
            } else {
                CatalogLibrary.trimRemotePlayTimes(&map)
            }
        }

        for section in payload.split(separator: ";", omittingEmptySubsequences: true) {
            guard let colon = section.firstIndex(of: ":") else { return nil }
            let code = String(section[..<colon])
            let body = String(section[section.index(after: colon)...])
            switch code {
            case "L": fillSet(body, base: TuneCatalogID.syntheticTrackBase, into: &lib.likedTracksMeta)
            case "D": fillSet(body, base: TuneCatalogID.syntheticTrackBase, into: &lib.dislikedTracksMeta)
            case "A": fillSet(body, base: TuneCatalogID.syntheticAlbumBase, into: &lib.likedAlbumsMeta)
            case "R": fillSet(body, base: TuneCatalogID.syntheticArtistBase, into: &lib.likedArtistsMeta)
            case "B": fillSet(body, base: TuneCatalogID.syntheticArtistBase, into: &lib.dislikedArtistsMeta)
            case "Q": fillSet(body, base: TuneCatalogID.syntheticPlaylistBase, into: &lib.likedPlaylistsMeta)
            case "P":
                for entry in body.split(separator: ",", omittingEmptySubsequences: false) where !entry.isEmpty {
                    guard let eq = entry.firstIndex(of: "=") else { continue }
                    let head = entry[..<eq]
                    let listPart = entry[entry.index(after: eq)...]
                    guard let at = head.lastIndex(of: "@") else { continue }
                    let wireKind = String(head[..<at])
                    let tsTok = String(head[head.index(after: at)...])
                    guard !wireKind.isEmpty, let ts = decodeTs(tsTok) else { continue }
                    let localKey = (uid?.isEmpty == false) ? "\(uid!):\(wireKind)" : wireKind
                    let tracks = listPart.isEmpty
                        ? []
                        : listPart.split(separator: ".").compactMap { decodeId(String($0), base: TuneCatalogID.syntheticTrackBase) }
                    lib.playlistMeta[localKey] = ts
                    if !tracks.isEmpty {
                        lib.playlistTracks[localKey] = tracks
                    }
                }
            case "N":
                for entry in body.split(separator: ",", omittingEmptySubsequences: false) where !entry.isEmpty {
                    guard let sign = entry.first, sign == "+" || sign == "-",
                          let at = entry.lastIndex(of: "@") else { continue }
                    let start = entry.index(after: entry.startIndex)
                    guard start < at else { continue }
                    let kindAndId = entry[start..<at]
                    let tsTok = String(entry[entry.index(after: at)...])
                    guard let colon2 = kindAndId.firstIndex(of: ":"),
                          let ts = decodeTs(tsTok) else { continue }
                    let pinKind = String(kindAndId[..<colon2])
                    let encId = String(kindAndId[kindAndId.index(after: colon2)...])
                    guard let base = pinBase(for: pinKind),
                          let rawId = decodeId(encId, base: base) else { continue }
                    lib.pinsMeta["\(pinKind):\(rawId)"] = SyncItemState(active: sign == "+", ts: ts)
                }
            case "H":
                fillTimestamps(Substring(body), into: &lib.history, limit: TuneSyncCodec.maxHistoryEntries)
            case "T":
                fillTimestamps(Substring(body), into: &lib.remotePlayTimes, limit: TuneSyncCodec.maxRemotePlayTimes)
            default:
                continue
            }
        }

        lib.rebuildActiveArrays()
        return lib
    }

    static func buildShards(payload: String) -> [(index: Int, title: String, description: String)] {
        if payload.isEmpty {
            let desc = "\(shardHeader(index: 0))\n\n[tune-sync:v1:1/1:]"
            return [(0, playlistTitle(index: 0), desc)]
        }

        var total = 1
        while true {
            let capacities = (0..<total).map { idx -> Int in
                let template = "\(shardHeader(index: idx))\n\n[tune-sync:v1:\(idx + 1)/\(total):]"
                return max(0, maxDescriptionLength - template.utf16.count)
            }
            if capacities.reduce(0, +) >= payload.utf16.count {
                var result: [(Int, String, String)] = []
                var cursor = payload.startIndex
                for idx in 0..<total {
                    let cap = capacities[idx]
                    var end = cursor
                    var utf16Used = 0
                    while end < payload.endIndex {
                        let next = payload.index(after: end)
                        let stepCost = payload[end..<next].utf16.count
                        if utf16Used + stepCost > cap { break }
                        utf16Used += stepCost
                        end = next
                    }
                    let chunk = String(payload[cursor..<end])
                    cursor = end
                    let desc = "\(shardHeader(index: idx))\n\n[tune-sync:v1:\(idx + 1)/\(total):\(chunk)]"
                    result.append((idx, playlistTitle(index: idx), desc))
                }
                return result
            }
            total += 1
        }
    }

    static func extractEnvelope(_ description: String) -> (part: Int, total: Int, chunk: String)? {
        let marker = "[tune-sync:v1:"
        guard let startRange = description.range(of: marker),
              let endBracket = description[startRange.upperBound...].firstIndex(of: "]") else {
            return nil
        }
        let inner = description[startRange.upperBound..<endBracket]
        guard let colon = inner.firstIndex(of: ":") else { return nil }
        let ratio = inner[..<colon]
        let chunk = String(inner[inner.index(after: colon)...])
        let parts = ratio.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let part = Int(parts[0]), let total = Int(parts[1]),
              part >= 1, total >= 1, part <= total else {
            return nil
        }
        return (part, total, chunk)
    }

    static func parseRemoteShards(_ shards: [Playlist], uid: String?) -> RemoteParseResult {
        guard !shards.isEmpty else { return .empty }
        let sorted = shards.sorted {
            let a = Int64($0.kind) ?? Int64.max
            let b = Int64($1.kind) ?? Int64.max
            return a != b ? a < b : $0.kind < $1.kind
        }

        var missingEnvelope = false
        var parsed: [(shard: Playlist, part: Int, total: Int, chunk: String)] = []
        for shard in sorted {
            if let desc = shard.description, let env = extractEnvelope(desc) {
                parsed.append((shard, env.part, env.total, env.chunk))
            } else {
                missingEnvelope = true
            }
        }

        guard let firstPart = parsed.first(where: { $0.part == 1 }) else {
            return .incomplete("Не найдена часть 1")
        }

        let expectedTotal = firstPart.total
        var byPart: [Int: (shard: Playlist, chunk: String)] = [:]
        var duplicateSinglePayloads: [String] = []
        var duplicatesDetected = false
        var needsCleanup = missingEnvelope

        for item in parsed {
            if item.total != expectedTotal {
                needsCleanup = true
                if item.part == 1 && item.total == 1 {
                    duplicateSinglePayloads.append(item.chunk)
                }
                continue
            }
            if byPart[item.part] == nil {
                byPart[item.part] = (item.shard, item.chunk)
            } else {
                duplicatesDetected = true
                needsCleanup = true
                if item.part == 1 && item.total == 1 {
                    duplicateSinglePayloads.append(item.chunk)
                }
            }
        }

        for part in 1...expectedTotal where byPart[part] == nil {
            return .incomplete("Не хватает части \(part)/\(expectedTotal)")
        }

        let primaryPayload = (1...expectedTotal).compactMap { byPart[$0]?.chunk }.joined()
        guard let primaryLib = decode(primaryPayload, uid: uid) else {
            return .incomplete("Повреждён payload")
        }

        var libs = [primaryLib]
        for extraPayload in duplicateSinglePayloads {
            if let extraLib = decode(extraPayload, uid: uid) {
                libs.append(extraLib)
            }
        }
        return .ready(libraries: libs, duplicatesDetected: duplicatesDetected, needsCleanup: needsCleanup)
    }
}

/// Потокобезопасное хранилище локальной медиатеки Каталога Tune (привязано к uid аккаунта).
final class CatalogLibraryStore {
    static let shared = CatalogLibraryStore()

    private let lock = NSLock()
    private var uid: String?
    private var library = CatalogLibrary()
    private var lastRemoteTimePushAt: Int64 = 0
    var onMutation: ((String) -> Void)?

    private init() {}

    private static func fileName(for uid: String) -> String {
        "catalog-library-\(Storage.hash(uid)).json"
    }

    func load(uid: String) {
        var loaded: CatalogLibrary = Storage.load(Self.fileName(for: uid)) ?? CatalogLibrary()
        let migrated = loaded.ensureMigrated()
        lock.lock()
        self.uid = uid
        self.library = loaded
        lock.unlock()
        if migrated, !uid.isEmpty {
            Storage.save(loaded, Self.fileName(for: uid))
        }
    }

    func clearInMemory() {
        lock.lock()
        uid = nil
        library = CatalogLibrary()
        lock.unlock()
    }

    private func ensureLoaded(uid: String?) {
        guard let uid, !uid.isEmpty else { return }
        lock.lock()
        let needsLoad = self.uid != uid
        lock.unlock()
        if needsLoad {
            load(uid: uid)
        }
    }

    private func mutate<R>(_ block: (inout CatalogLibrary) -> R) -> R {
        lock.lock()
        let result = block(&library)
        let activeUID = uid
        let snapshot = library
        lock.unlock()
        if let activeUID, !activeUID.isEmpty {
            Storage.save(snapshot, Self.fileName(for: activeUID))
            onMutation?(activeUID)
        }
        return result
    }

    private func read<R>(_ block: (CatalogLibrary) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return block(library)
    }

    func snapshot(uid: String? = nil) -> CatalogLibrary {
        ensureLoaded(uid: uid)
        return read { $0 }
    }

    @discardableResult
    func ensureMigrated(uid: String, now: Int64 = TuneSyncCodec.nowSeconds()) -> Bool {
        ensureLoaded(uid: uid)
        lock.lock()
        let migrated = library.ensureMigrated(now: now)
        let snapshot = library
        lock.unlock()
        if migrated, !uid.isEmpty {
            Storage.save(snapshot, Self.fileName(for: uid))
        }
        return migrated
    }

    func applyRemoteMerge(
        uid: String,
        mergeWith remotes: [CatalogLibrary],
        now: Int64 = TuneSyncCodec.nowSeconds()
    ) -> (merged: CatalogLibrary, changedLocal: Bool, needsPush: Bool) {
        ensureLoaded(uid: uid)
        lock.lock()
        let initialLocal = library
        var working = library
        _ = working.ensureMigrated(now: now)
        var anyChangedLocal = working != initialLocal
        for remote in remotes {
            let res = CatalogLibrary.merge(local: working, remote: remote, now: now)
            working = res.merged
            if res.changedLocal { anyChangedLocal = true }
        }
        let needsPush: Bool
        if let primaryRemote = remotes.first {
            needsPush = TuneSyncCodec.encode(working, uid: uid, now: now) != TuneSyncCodec.encode(primaryRemote, uid: uid, now: now)
        } else {
            needsPush = working.hasActiveData
        }
        if anyChangedLocal {
            self.library = working
        }
        lock.unlock()
        if anyChangedLocal, !uid.isEmpty {
            Storage.save(working, Self.fileName(for: uid))
        }
        return (working, anyChangedLocal, needsPush)
    }

    var likedTracks: [String] {
        guard Settings.catalog else { return [] }
        return read(\.likedTracks)
    }

    var dislikedTracks: [String] {
        guard Settings.catalog else { return [] }
        return read(\.dislikedTracks)
    }

    var likedAlbums: [String] {
        guard Settings.catalog else { return [] }
        return read(\.likedAlbums)
    }

    var likedArtists: [String] {
        guard Settings.catalog else { return [] }
        return read(\.likedArtists)
    }

    var dislikedArtists: [String] {
        guard Settings.catalog else { return [] }
        return read(\.dislikedArtists)
    }

    var likedPlaylists: [String] {
        guard Settings.catalog else { return [] }
        return read(\.likedPlaylists)
    }

    var pins: [String] {
        guard Settings.catalog else { return [] }
        return read(\.pins)
    }

    var historyEntries: [(id: String, ts: Int64)] {
        guard Settings.catalog else { return [] }
        return read(\.historyEntries)
    }

    func recordHistory(_ id: String) {
        mutate { $0.recordHistory(id) }
    }

    var remotePlayTimes: [String: Int64] {
        read(\.remotePlayTimes)
    }

    func recordRemotePlayTime(_ id: String, now: Int64? = nil) {
        let nowSec = now ?? TuneSyncCodec.nowSeconds()
        var activeUID: String?
        var snapshot: CatalogLibrary?
        var shouldPush = false
        lock.lock()
        let latestCat = library.latestHistoryTs
        let hadAbove = latestCat != nil && library.remotePlayTimes.values.contains { $0 > latestCat! }
        if library.recordRemotePlayTime(id, now: nowSec) {
            activeUID = uid
            snapshot = library
            let isCrossing = latestCat != nil && nowSec > latestCat! && !hadAbove
            if isCrossing || (nowSec - lastRemoteTimePushAt) >= 60 {
                lastRemoteTimePushAt = nowSec
                shouldPush = true
            }
        }
        lock.unlock()
        if let activeUID, !activeUID.isEmpty, let snapshot {
            Storage.save(snapshot, Self.fileName(for: activeUID))
            if shouldPush { onMutation?(activeUID) }
        }
    }

    func seedRemotePlayTimes(_ times: [String: Int64]) {
        guard !times.isEmpty else { return }
        lock.lock()
        let changed = library.seedRemotePlayTimes(times)
        let activeUID = changed ? uid : nil
        let snapshot = changed ? library : nil
        lock.unlock()
        if let activeUID, !activeUID.isEmpty, let snapshot {
            Storage.save(snapshot, Self.fileName(for: activeUID))
            onMutation?(activeUID)
        }
    }

    func playlistTracks(owner: String, kind: String) -> [String] {
        guard Settings.catalog else { return [] }
        let key = "\(owner):\(kind)"
        return read { $0.playlistTracks[key] ?? [] }
    }

    var likedTrackEntries: [(id: String, ts: Int64?)] {
        guard Settings.catalog else { return [] }
        return read(\.likedTrackEntries)
    }

    func playlistTrackEntries(owner: String, kind: String) -> [(id: String, ts: Int64?)] {
        guard Settings.catalog else { return [] }
        let key = "\(owner):\(kind)"
        return read { $0.playlistTrackEntries(key: key) }
    }

    func setTrackLiked(_ id: String, _ liked: Bool) {
        mutate { $0.setTrackLiked(id, liked) }
    }

    func setTrackDisliked(_ id: String, _ disliked: Bool) {
        mutate { $0.setTrackDisliked(id, disliked) }
    }

    func setAlbumLiked(_ id: String, _ liked: Bool) {
        mutate { $0.setAlbumLiked(id, liked) }
    }

    func setArtistLiked(_ id: String, _ liked: Bool) {
        mutate { $0.setArtistLiked(id, liked) }
    }

    func setArtistDisliked(_ id: String, _ disliked: Bool) {
        mutate { $0.setArtistDisliked(id, disliked) }
    }

    func setPlaylistLiked(_ kind: String, _ liked: Bool) {
        mutate { $0.setPlaylistLiked(kind, liked) }
    }

    func setPin(_ key: String, pinned: Bool) {
        mutate { $0.setPin(key, pinned: pinned) }
    }

    @discardableResult
    func addPlaylistTracks(_ ids: [String], owner: String, kind: String, atEnd: Bool = false) -> Int {
        mutate { $0.addPlaylistTracks(ids, to: "\(owner):\(kind)", atEnd: atEnd) }
    }

    @discardableResult
    func removePlaylistTrack(_ trackID: String, owner: String, kind: String) -> Bool {
        mutate { $0.removePlaylistTrack(trackID, from: "\(owner):\(kind)") }
    }

    func movePlaylistTrack(_ trackID: String, owner: String, kind: String, before nextID: String?) {
        mutate { $0.movePlaylistTrack(trackID, in: "\(owner):\(kind)", before: nextID) }
    }

    func clearPlaylist(owner: String, kind: String) {
        mutate { $0.clearPlaylist("\(owner):\(kind)") }
    }
}

struct CatalogReconcileResult {
    var changed = false
    var redirectedYandexLikes: [String] = []
    var redirectedYandexDislikes: [String] = []
    var redirectedYandexPlaylistTracks: [String: [String]] = [:]
    var redirectedTracks: [String: String] = [:]
}

extension CatalogLibrary {
    mutating func reconcileWithCatalog(
        activeTracks: Set<String>,
        activeAlbums: Set<String>,
        activeArtists: Set<String>,
        activePlaylists: Set<String>,
        redirects: [String: String],
        now: Int64? = nil
    ) -> CatalogReconcileResult {
        let ts = now ?? TuneSyncCodec.nowSeconds()
        var result = CatalogReconcileResult()

        for id in likedTracks {
            if let newID = redirects[id] {
                setTrackLiked(id, false, now: ts)
                if TuneCatalogID.isSyntheticTrack(newID) {
                    if !likedTracks.contains(newID) { setTrackLiked(newID, true, now: ts) }
                } else if !result.redirectedYandexLikes.contains(newID) {
                    result.redirectedYandexLikes.append(newID)
                }
                result.redirectedTracks[id] = newID
                result.changed = true
            } else if TuneCatalogID.isSyntheticTrack(id), !activeTracks.contains(id) {
                setTrackLiked(id, false, now: ts)
                result.changed = true
            }
        }

        for id in dislikedTracks {
            if let newID = redirects[id] {
                setTrackDisliked(id, false, now: ts)
                if TuneCatalogID.isSyntheticTrack(newID) {
                    if !dislikedTracks.contains(newID) { setTrackDisliked(newID, true, now: ts) }
                } else if !result.redirectedYandexDislikes.contains(newID) {
                    result.redirectedYandexDislikes.append(newID)
                }
                result.redirectedTracks[id] = newID
                result.changed = true
            } else if TuneCatalogID.isSyntheticTrack(id), !activeTracks.contains(id) {
                setTrackDisliked(id, false, now: ts)
                result.changed = true
            }
        }

        for key in Array(playlistTracks.keys) {
            for id in (playlistTracks[key] ?? []) {
                if let newID = redirects[id] {
                    _ = removePlaylistTrack(id, from: key, now: ts)
                    if TuneCatalogID.isSyntheticTrack(newID) {
                        addPlaylistTracks([newID], to: key, atEnd: false, now: ts)
                    } else {
                        var arr = result.redirectedYandexPlaylistTracks[key] ?? []
                        if !arr.contains(newID) { arr.append(newID) }
                        result.redirectedYandexPlaylistTracks[key] = arr
                    }
                    result.redirectedTracks[id] = newID
                    result.changed = true
                } else if TuneCatalogID.isSyntheticTrack(id), !activeTracks.contains(id) {
                    _ = removePlaylistTrack(id, from: key, now: ts)
                    result.changed = true
                }
            }
        }

        for id in likedAlbums where TuneCatalogID.isSyntheticAlbum(id) && !activeAlbums.contains(id) {
            setAlbumLiked(id, false, now: ts)
            result.changed = true
        }
        for id in likedArtists where TuneCatalogID.isSyntheticArtist(id) && !activeArtists.contains(id) {
            setArtistLiked(id, false, now: ts)
            result.changed = true
        }
        for id in dislikedArtists where TuneCatalogID.isSyntheticArtist(id) && !activeArtists.contains(id) {
            setArtistDisliked(id, false, now: ts)
            result.changed = true
        }
        for id in likedPlaylists where !activePlaylists.contains(id) {
            setPlaylistLiked(id, false, now: ts)
            result.changed = true
        }

        for key in pins {
            guard let sep = key.firstIndex(of: ":") else { continue }
            let kind = String(key[..<sep]).lowercased()
            let targetID = String(key.split(separator: ":").last ?? "")
            guard !targetID.isEmpty else { continue }
            switch kind {
            case "track":
                if let newID = redirects[targetID] {
                    setPin(key, pinned: false, now: ts)
                    if TuneCatalogID.isSyntheticTrack(newID), activeTracks.contains(newID) {
                        setPin("track:\(newID)", pinned: true, now: ts)
                    }
                    result.changed = true
                } else if TuneCatalogID.isSyntheticTrack(targetID), !activeTracks.contains(targetID) {
                    setPin(key, pinned: false, now: ts)
                    result.changed = true
                }
            case "album":
                if TuneCatalogID.isSyntheticAlbum(targetID), !activeAlbums.contains(targetID) {
                    setPin(key, pinned: false, now: ts)
                    result.changed = true
                }
            case "artist":
                if TuneCatalogID.isSyntheticArtist(targetID), !activeArtists.contains(targetID) {
                    setPin(key, pinned: false, now: ts)
                    result.changed = true
                }
            case "playlist":
                let isCatalogPin = key.hasPrefix("playlist:\(TuneCatalogID.owner):") || TuneCatalogID.isSyntheticPlaylist(targetID)
                if isCatalogPin, !activePlaylists.contains(targetID) {
                    setPin(key, pinned: false, now: ts)
                    result.changed = true
                }
            default:
                break
            }
        }

        for (id, histTs) in Array(history) {
            if let newID = redirects[id] {
                history.removeValue(forKey: id)
                if TuneCatalogID.isSyntheticTrack(newID) {
                    history[newID] = max(history[newID] ?? 0, histTs)
                }
                result.changed = true
            } else if TuneCatalogID.isSyntheticTrack(id), !activeTracks.contains(id) {
                history.removeValue(forKey: id)
                result.changed = true
            }
        }

        return result
    }
}

extension CatalogLibraryStore {
    @discardableResult
    func reconcileWithCatalog(
        activeTracks: Set<String>,
        activeAlbums: Set<String>,
        activeArtists: Set<String>,
        activePlaylists: Set<String>,
        redirects: [String: String]
    ) -> CatalogReconcileResult {
        lock.lock()
        let result = library.reconcileWithCatalog(
            activeTracks: activeTracks,
            activeAlbums: activeAlbums,
            activeArtists: activeArtists,
            activePlaylists: activePlaylists,
            redirects: redirects
        )
        let activeUID = result.changed ? uid : nil
        let snapshot = result.changed ? library : nil
        lock.unlock()
        if let activeUID, !activeUID.isEmpty, let snapshot {
            Storage.save(snapshot, Self.fileName(for: activeUID))
            onMutation?(activeUID)
        }
        return result
    }
}

// MARK: - Хронологическое слияние и DSP-профиль треков

enum CatalogMerge {
    static func mergeTimedOrdered<T>(
        local: [(item: T, date: Date?)],
        remote: [(item: T, date: Date?)],
        ascending: Bool,
        id: (T) -> String
    ) -> [T] {
        var seen = Set<String>()
        var out: [T] = []
        out.reserveCapacity(local.count + remote.count)
        var li = 0
        var ri = 0
        var lastRemoteDate: Date?
        func push(_ item: T) {
            if seen.insert(id(item)).inserted { out.append(item) }
        }
        while li < local.count && ri < remote.count {
            let localDate = local[li].date
            let remoteDate = remote[ri].date ?? lastRemoteDate
            let takeRemote: Bool
            if let ld = localDate, let rd = remoteDate {
                takeRemote = ascending ? (rd < ld) : (rd > ld)
            } else if localDate == nil, remoteDate != nil {
                takeRemote = true
            } else {
                takeRemote = false
            }
            if takeRemote {
                let entry = remote[ri]
                ri += 1
                if let d = entry.date { lastRemoteDate = d }
                push(entry.item)
            } else {
                push(local[li].item)
                li += 1
            }
        }
        while li < local.count { push(local[li].item); li += 1 }
        while ri < remote.count { push(remote[ri].item); ri += 1 }
        return out
    }

    static func mergeTimedDesc<T>(
        local: [(item: T, date: Date?)],
        remote: [(item: T, date: Date?)],
        id: (T) -> String
    ) -> [T] {
        let sortedLocal = local.sorted { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case (let l?, let r?):
                return l != r ? l > r : id(lhs.item) < id(rhs.item)
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return id(lhs.item) < id(rhs.item)
            }
        }
        return mergeTimedOrdered(local: sortedLocal, remote: remote, ascending: false, id: id)
    }

    static func mergeTimedPlaylist<T>(
        local: [(item: T, date: Date?)],
        remote: [(item: T, date: Date?)],
        forceDesc: Bool,
        id: (T) -> String
    ) -> [T] {
        let firstDate = remote.first(where: { $0.date != nil })?.date
        let lastDate = remote.last(where: { $0.date != nil })?.date
        let ascending = !forceDesc && firstDate != nil && lastDate != nil && firstDate! < lastDate!
        let sortedLocal = local.sorted { lhs, rhs in
            if ascending {
                switch (lhs.date, rhs.date) {
                case (let l?, let r?): return l != r ? l < r : id(lhs.item) < id(rhs.item)
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return id(lhs.item) < id(rhs.item)
                }
            } else {
                switch (lhs.date, rhs.date) {
                case (let l?, let r?): return l != r ? l > r : id(lhs.item) < id(rhs.item)
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return id(lhs.item) < id(rhs.item)
                }
            }
        }
        return mergeTimedOrdered(local: sortedLocal, remote: remote, ascending: ascending, id: id)
    }
}

enum AudioMood: String, Codable, CaseIterable {
    case calm, sad, fun, active
}

struct AudioProfile: Codable, Equatable {
    var energy: Float
    var bass: Float
    var brightness: Float
    var tempo: Float
    var pulse: Float
    var mood: AudioMood
    var vocal: Float? = nil
    var timbre: [Float]? = nil

    init(
        energy: Float,
        bass: Float,
        brightness: Float,
        tempo: Float,
        pulse: Float,
        mood: AudioMood,
        vocal: Float? = nil,
        timbre: [Float]? = nil
    ) {
        self.energy = energy
        self.bass = bass
        self.brightness = brightness
        self.tempo = tempo
        self.pulse = pulse
        self.mood = mood
        self.vocal = vocal
        self.timbre = timbre
    }

    init?(json dict: [String: Any]?) {
        guard let dict, let e = (dict["energy"] as? NSNumber)?.floatValue, e.isFinite else { return nil }
        let b = (dict["bass"] as? NSNumber)?.floatValue ?? 0.3
        let br = (dict["brightness"] as? NSNumber)?.floatValue ?? 0.4
        let t = (dict["tempo"] as? NSNumber)?.floatValue ?? 110
        let p = (dict["pulse"] as? NSNumber)?.floatValue ?? 0.35
        var parsedVocal: Float? = nil
        if let v = (dict["vocal"] as? NSNumber)?.floatValue, v.isFinite {
            parsedVocal = min(1, max(0, v))
        }
        var parsedTimbre: [Float]? = nil
        if let rawTimbre = dict["timbre"] as? [Any], rawTimbre.count == 12 {
            let vals = rawTimbre.compactMap { ($0 as? NSNumber)?.floatValue }.filter(\.isFinite)
            if vals.count == 12 { parsedTimbre = vals }
        }
        let base = AudioProfile(
            energy: min(1, max(0, e)),
            bass: min(1, max(0, b.isFinite ? b : 0.3)),
            brightness: min(1, max(0, br.isFinite ? br : 0.4)),
            tempo: min(220, max(40, t.isFinite ? t : 110)),
            pulse: min(1, max(0, p.isFinite ? p : 0.35)),
            mood: .calm,
            vocal: parsedVocal,
            timbre: parsedTimbre
        )
        let parsedMood = (dict["mood"] as? String).flatMap(AudioMood.init(rawValue:)) ?? base.bestMood()
        self = AudioProfile(
            energy: base.energy,
            bass: base.bass,
            brightness: base.brightness,
            tempo: base.tempo,
            pulse: base.pulse,
            mood: parsedMood,
            vocal: base.vocal,
            timbre: base.timbre
        )
    }

    func moodAffinity(_ target: AudioMood) -> Float {
        let tempoNorm = min(1, max(0, (tempo - 95) / 60))
        let raw: Float
        switch target {
        case .sad:
            raw = (1 - energy) * 0.45 + (1 - bass) * 0.30 + (1 - pulse) * 0.15 + (1 - brightness) * 0.10
        case .calm:
            raw = (1 - energy) * 0.50 + (1 - bass) * 0.25 + (1 - pulse) * 0.25
        case .active:
            raw = energy * 0.45 + pulse * 0.25 + bass * 0.20 + tempoNorm * 0.10
        case .fun:
            raw = energy * 0.35 + brightness * 0.30 + pulse * 0.25 + tempoNorm * 0.10
        }
        return min(1, max(0, raw))
    }

    func bestMood() -> AudioMood {
        AudioMood.allCases.max { moodAffinity($0) < moodAffinity($1) } ?? .calm
    }

    func timbreSimilarity(to other: AudioProfile) -> Float? {
        guard let a = timbre, let b = other.timbre, a.count == 12, b.count == 12 else { return nil }
        var dot: Float = 0
        var na: Float = 0
        var nb: Float = 0
        for i in 0..<12 {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        let denom = sqrtf(na) * sqrtf(nb)
        guard denom >= 1e-6 else { return nil }
        return min(1, max(-1, dot / denom))
    }

    func distance(to other: AudioProfile) -> Float {
        let de = abs(energy - other.energy) * 0.36
        let db = abs(bass - other.bass) * 0.34
        let dp = abs(pulse - other.pulse) * 0.16
        let dbr = abs(brightness - other.brightness) * 0.14
        let scalar = min(1, max(0, de + db + dp + dbr))
        guard let sim = timbreSimilarity(to: other) else { return scalar }
        let timbreDist = min(1, max(0, (1 - sim) * 0.5))
        return min(1, max(0, 0.70 * scalar + 0.30 * timbreDist))
    }

    static func average(_ list: [AudioProfile]) -> AudioProfile? {
        guard !list.isEmpty else { return nil }
        let n = Float(list.count)
        let vocals = list.compactMap(\.vocal)
        let avgVocal: Float? = vocals.isEmpty ? nil : vocals.reduce(0, +) / Float(vocals.count)
        let timbres = list.compactMap { $0.timbre?.count == 12 ? $0.timbre : nil }
        var avgTimbre: [Float]? = nil
        if !timbres.isEmpty {
            var sum = [Float](repeating: 0, count: 12)
            for t in timbres {
                for i in 0..<12 { sum[i] += t[i] }
            }
            let norm = sqrtf(sum.reduce(0) { $0 + $1 * $1 })
            if norm > 1e-6 { avgTimbre = sum.map { $0 / norm } }
        }
        let tmp = AudioProfile(
            energy: list.reduce(0) { $0 + $1.energy } / n,
            bass: list.reduce(0) { $0 + $1.bass } / n,
            brightness: list.reduce(0) { $0 + $1.brightness } / n,
            tempo: list.reduce(0) { $0 + $1.tempo } / n,
            pulse: list.reduce(0) { $0 + $1.pulse } / n,
            mood: .calm,
            vocal: avgVocal,
            timbre: avgTimbre
        )
        return AudioProfile(
            energy: tmp.energy,
            bass: tmp.bass,
            brightness: tmp.brightness,
            tempo: tmp.tempo,
            pulse: tmp.pulse,
            mood: tmp.bestMood(),
            vocal: avgVocal,
            timbre: avgTimbre
        )
    }
}

final class StreamingAudioAnalyzer {
    private static let framesPerSec = 40
    private static let minFinalizeFrames = 10 * framesPerSec
    private static let targetReadyFrames = 45 * framesPerSec
    private static let maxFrames = 90 * framesPerSec
    private static let timbreWin = 512
    private static let timbreBands: [Float] = [55, 85, 130, 200, 310, 480, 740, 1150, 1780, 2750, 4200, 5100]

    private struct FrameStat {
        var rms: Float
        var bassRms: Float
        var highRms: Float
        var vocalRms: Float
        var zcrHz: Float
    }

    private let channels: Int
    private let rate: Int
    private let frameSamples: Int
    private let alphaLp: Float
    private let alphaHp: Float
    private let alphaVHp: Float
    private let alphaVLp: Float
    private let timbreHann: [Float]
    private let timbreCoeffs: [Float]

    private var timbreBuf = [Float](repeating: 0, count: StreamingAudioAnalyzer.timbreWin)
    private var timbrePos = 0
    private var timbreSums = [Double](repeating: 0, count: 12)
    private var timbreBlocks = 0

    private var lp1: Float = 0
    private var lp2: Float = 0
    private var lpHi: Float = 0
    private var vHpLp: Float = 0
    private var vLp: Float = 0
    private var prevMono: Float = 0
    private var chAcc: Float = 0
    private var chPos = 0
    private var curCount = 0
    private var sumSq: Float = 0
    private var bassSq: Float = 0
    private var highSq: Float = 0
    private var vocalSq: Float = 0
    private var zcrCount = 0
    private var frames: [FrameStat] = []

    init(channels: Int, sampleRate: Int) {
        let safeRate = max(8_000, sampleRate)
        self.channels = max(1, channels)
        self.rate = safeRate
        self.frameSamples = max(1, safeRate / Self.framesPerSec)
        let sampleRateD = Double(safeRate)
        self.alphaLp = Float(1.0 - exp(-2.0 * Double.pi * 180.0 / sampleRateD))
        self.alphaHp = Float(1.0 - exp(-2.0 * Double.pi * 2000.0 / sampleRateD))
        self.alphaVHp = Float(1.0 - exp(-2.0 * Double.pi * 300.0 / sampleRateD))
        self.alphaVLp = Float(1.0 - exp(-2.0 * Double.pi * 3400.0 / sampleRateD))
        self.timbreHann = (0..<Self.timbreWin).map { i in
            Float(0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / Double(Self.timbreWin - 1))))
        }
        self.timbreCoeffs = Self.timbreBands.map { bandHz in
            let hz = Double(min(bandHz, Float(safeRate) * 0.47))
            let k = (Double(Self.timbreWin) * hz / sampleRateD).rounded()
            return Float(2.0 * cos(2.0 * Double.pi * k / Double(Self.timbreWin)))
        }
        self.frames.reserveCapacity(Self.targetReadyFrames)
    }

    func pushSample(_ s: Float) {
        guard frames.count < Self.maxFrames else { return }
        chAcc += s
        chPos += 1
        if chPos < channels { return }
        let mono = chAcc / Float(channels)
        chAcc = 0
        chPos = 0
        pushMono(mono)
    }

    func pushMono(_ mono: Float) {
        guard frames.count < Self.maxFrames else { return }
        let x = min(2, max(-2, mono))

        lp1 += alphaLp * (x - lp1)
        lp2 += alphaLp * (lp1 - lp2)
        let bass = lp2

        lpHi += alphaHp * (x - lpHi)
        let high = x - lpHi

        vHpLp += alphaVHp * (x - vHpLp)
        let vAfterHp = x - vHpLp
        vLp += alphaVLp * (vAfterHp - vLp)
        let vocal = vLp

        if (x >= 0 && prevMono < 0) || (x < 0 && prevMono >= 0) {
            zcrCount += 1
        }
        prevMono = x

        sumSq += x * x
        bassSq += bass * bass
        highSq += high * high
        vocalSq += vocal * vocal
        curCount += 1

        timbreBuf[timbrePos] = x
        timbrePos += 1
        if timbrePos >= Self.timbreWin {
            var blockSq: Float = 0
            for s in timbreBuf { blockSq += s * s }
            let blockRms = sqrtf(blockSq / Float(Self.timbreWin))
            if blockRms > 0.003 {
                for b in 0..<12 {
                    let coeff = timbreCoeffs[b]
                    var s1: Float = 0
                    var s2: Float = 0
                    for i in 0..<Self.timbreWin {
                        let s0 = (timbreBuf[i] * timbreHann[i]) + coeff * s1 - s2
                        s2 = s1
                        s1 = s0
                    }
                    let power = max(0, s1 * s1 + s2 * s2 - coeff * s1 * s2) / Float(Self.timbreWin)
                    timbreSums[b] += log10(Double(power) + 1e-8)
                }
                timbreBlocks += 1
            }
            timbrePos = 0
        }

        if curCount >= frameSamples {
            let n = Float(curCount)
            let secs = n / Float(rate)
            frames.append(FrameStat(
                rms: sqrtf(sumSq / n),
                bassRms: sqrtf(bassSq / n),
                highRms: sqrtf(highSq / n),
                vocalRms: sqrtf(vocalSq / n),
                zcrHz: (Float(zcrCount) / secs) * 0.5
            ))
            curCount = 0
            sumSq = 0
            bassSq = 0
            highSq = 0
            vocalSq = 0
            zcrCount = 0
        }
    }

    var isReady: Bool { frames.count >= Self.targetReadyFrames }
    var hasMinimum: Bool { frames.count >= Self.minFinalizeFrames }

    private func finalizeTimbre() -> [Float]? {
        guard timbreBlocks >= 8 else { return nil }
        var vec = timbreSums.map { $0 / Double(timbreBlocks) }
        let mean = vec.reduce(0, +) / 12.0
        for i in 0..<12 { vec[i] -= mean }
        let norm = sqrt(vec.reduce(0) { $0 + $1 * $1 })
        guard norm >= 1e-6 else { return nil }
        return vec.map { Float($0 / norm) }
    }

    func finalizeProfile() -> AudioProfile? {
        let active = frames.filter { $0.rms > 0.003 }
        guard active.count >= 8 * Self.framesPerSec else { return nil }

        func percentile(_ vals: [Float], _ q: Float) -> Float {
            guard !vals.isEmpty else { return 0 }
            let sorted = vals.sorted()
            let idx = min(sorted.count - 1, max(0, Int((Float(sorted.count - 1) * min(1, max(0, q))).rounded())))
            return sorted[idx]
        }

        let rmsP75 = percentile(active.map(\.rms), 0.75)
        let bassP85 = percentile(active.map(\.bassRms), 0.85)
        let bassRatioP75 = percentile(active.map { $0.bassRms / max(1e-6, $0.rms) }, 0.75)
        let highRatioP50 = percentile(active.map { $0.highRms / max(1e-6, $0.rms) }, 0.50)
        let vocalRatioP50 = percentile(active.map { $0.vocalRms / max(1e-6, $0.rms) }, 0.50)
        let zcrP50 = percentile(active.map(\.zcrHz), 0.50)

        let rmsDb = 20 * log10f(max(1e-6, rmsP75))
        let loudnessScore = Float(pow(Double(min(1, max(0, (rmsDb + 26) / 21))), 1.15))

        let bassDb = 20 * log10f(max(1e-6, bassP85))
        let bassLevel = min(1, max(0, (bassDb + 26) / 18))
        let bassRatio = min(1, max(0, (bassRatioP75 - 0.16) / 0.54))
        let bass = min(1, max(0, 0.55 * bassRatio + 0.45 * bassLevel))

        let highScore = min(1, max(0, (highRatioP50 - 0.08) / 0.42))
        let zcrScore = min(1, max(0, (zcrP50 - 180) / 1800))
        let brightness = min(1, max(0, 0.65 * highScore + 0.35 * zcrScore))

        let (tempo, pulse, meanOnset) = Self.estimateTempo(frames)
        let onsetNorm = min(1, max(0, meanOnset / max(1e-4, rmsP75)))
        let onsetScore = min(1, max(0, (onsetNorm - 0.04) / 0.24))
        let energy = min(1, max(0, 0.40 * loudnessScore + 0.25 * onsetScore + 0.20 * pulse + 0.15 * bass))

        let modVals: [Float]
        if active.count >= 5 {
            modVals = (0...(active.count - 5)).map { i in
                let a = active[i].vocalRms
                let b = active[i + 4].vocalRms
                return abs(b - a) / (a + b + 1e-4)
            }
        } else {
            modVals = []
        }
        let modP75 = percentile(modVals, 0.75)
        let modScore = min(1, max(0, (modP75 - 0.05) / 0.28))
        let vocalRatioScore = min(1, max(0, (vocalRatioP50 - 0.15) / 0.45))
        let vocal = min(1, max(0, vocalRatioScore * (0.20 + 0.80 * modScore)))

        let timbre = finalizeTimbre()
        let base = AudioProfile(
            energy: energy,
            bass: bass,
            brightness: brightness,
            tempo: tempo,
            pulse: pulse,
            mood: .calm,
            vocal: vocal,
            timbre: timbre
        )
        return AudioProfile(
            energy: energy,
            bass: bass,
            brightness: brightness,
            tempo: tempo,
            pulse: pulse,
            mood: base.bestMood(),
            vocal: vocal,
            timbre: timbre
        )
    }

    private static func estimateTempo(_ all: [FrameStat]) -> (Float, Float, Float) {
        guard all.count >= 4 * framesPerSec else { return (100, 0, 0) }
        var onsets = [Float](repeating: 0, count: all.count - 1)
        var sum: Float = 0
        for i in 0..<onsets.count {
            let d = max(0, all[i + 1].rms - all[i].rms) + 0.8 * max(0, all[i + 1].bassRms - all[i].bassRms)
            onsets[i] = d
            sum += d
        }
        let mean = sum / Float(onsets.count)
        var denom: Float = 0
        for i in 0..<onsets.count {
            let centered = max(0, onsets[i] - mean)
            onsets[i] = centered
            denom += centered * centered
        }
        guard denom >= 1e-6 else { return (90, 0, mean) }
        var bestLag = 20
        var bestWeighted: Float = 0
        var bestCorr: Float = 0
        let maxLag = min(40, onsets.count / 2)
        if 12 <= maxLag {
            for lag in 12...maxLag {
                var num: Float = 0
                for i in 0..<(onsets.count - lag) { num += onsets[i] * onsets[i + lag] }
                let corr = min(1, max(0, num / denom))
                let bpm = Float(framesPerSec * 60) / Float(lag)
                let prior = Float(exp(-0.5 * pow(log(Double(bpm / 118)) / 0.38, 2.0)))
                let weighted = corr * prior
                if weighted > bestWeighted {
                    bestWeighted = weighted
                    bestCorr = corr
                    bestLag = lag
                }
            }
        }
        let tempo = min(200, max(60, Float(framesPerSec * 60) / Float(bestLag)))
        let pulse = min(1, max(0, bestCorr * 1.45))
        return (tempo, pulse, mean)
    }
}

struct ResolvedWaveSeeds: Equatable {
    var yandexSeeds: [String]
    var simpleSeeds: [String]
    var fallbackSeeds: [String]
    var excludedTrackIDs: Set<String>
    var targetEnergy: Double?
    var targetBpm: Double?
    var synthetic: Bool
}

extension CatalogIndex {
    /// Фильтрует исходный трек волны и мягко упорядочивает стартовую порцию с учётом профиля звука,
    /// небольшого разброса (чтобы повторы не застывали) и разноса одинаковых артистов.
    static func shapeSyntheticWaveTracks(
        _ tracks: [Track],
        targetEnergy: Double?,
        targetBpm: Double?,
        excludedIDs: Set<String>,
        jitter: () -> Double = { Double.random(in: -0.35...0.35) }
    ) -> [Track] {
        var seen = Set<String>()
        let filtered = tracks.filter { !excludedIDs.contains($0.id) && seen.insert($0.id).inserted }
        guard filtered.count >= 3 else { return filtered }

        let n = Double(filtered.count)
        let scored = filtered.enumerated().map { (idx, track) -> (track: Track, score: Double) in
            var score = ((n - Double(idx)) / n) * 0.25 + jitter()
            if let te = targetEnergy, let e = track.waveEnergy, e.isFinite {
                score += max(0.0, 1.0 - abs(e - te) * 2.2) * 0.65
            }
            if let tb = targetBpm, tb >= 30, let b = track.waveBpm, b >= 30 {
                let bDiff = min(abs(b - tb), abs(b - tb * 0.5), abs(b - tb * 2.0))
                score += max(0.0, 1.0 - bDiff / 45.0) * 0.25
            }
            return (track, score)
        }.sorted { $0.score > $1.score }

        var remaining = scored.map(\.track)
        var out: [Track] = []
        out.reserveCapacity(remaining.count)

        func primaryArtistKey(_ t: Track) -> String {
            if let id = t.artistList.first?.id, !id.isEmpty { return "id:\(id)" }
            let raw = (t.artistList.first?.name ?? t.artists.split(separator: ",").first.map(String.init) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return raw.isEmpty ? "" : "name:\(raw)"
        }

        while !remaining.isEmpty {
            let lastKey = out.last.map(primaryArtistKey) ?? ""
            let pickIdx = remaining.firstIndex {
                let key = primaryArtistKey($0)
                return lastKey.isEmpty || key.isEmpty || key != lastKey
            } ?? 0
            out.append(remaining.remove(at: pickIdx))
        }
        return out
    }
}

enum WaveDiversity {
    case any, favorite, discover, popular
}

enum WaveLanguage: String {
    case russian, foreign, instrumental

    init?(wire: String?) {
        guard let clean = wire?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !clean.isEmpty else {
            return nil
        }
        self.init(rawValue: clean)
    }
}

func waveGenreFamily(_ code: String) -> String {
    switch code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "rusrock", "rock", "allrock", "punk", "indie", "local-indie", "metal", "alternative",
         "postpunk", "grunge", "hardrock", "hard-rock", "progrock", "folkrock", "newwave", "stonerrock":
        return "rock"
    case "rap", "rusrap", "foreignrap", "hiphop", "hip-hop", "trap", "phonk":
        return "rap"
    case "pop", "ruspop", "dance", "disco", "kpop", "estrada", "rusestrada", "shanson":
        return "pop"
    case "electronics", "electronic", "house", "techno", "edm", "dnb", "trance", "dubstep",
         "ambient", "lofi", "lo-fi", "synthpop", "idm", "breakbeat":
        return "electronic"
    case "jazz", "blues", "soul", "rnb", "funk":
        return "jazz_soul"
    case "classical", "neoclassical", "soundtrack", "instrumental", "classic":
        return "classical"
    case "folk", "rusfolk", "ethnic", "bard":
        return "folk"
    default:
        return "other"
    }
}

struct WaveContext {
    var targetMood: AudioMood? = nil
    var diversity: WaveDiversity = .any
    var focusArtist: String? = nil
    var blockedWave = false
    var centroid: AudioProfile? = nil
    var targetGenres: Set<String> = []
    var targetLanguage: WaveLanguage? = nil
    var targetEpoch: ClosedRange<Int>? = nil
    var recentGenres: [String: Float] = [:]
    var recentGenreTracks: Int = 0
    var yandexEnergy: Float? = nil
    var yandexBpm: Float? = nil
    var repelledArtists: Set<String> = []
    var repelledGenres: Set<String> = []

    static func fromSeeds(
        _ seeds: [String],
        recentProfiles: [AudioProfile],
        recentTracks: [Track] = [],
        repelledArtists: Set<String> = [],
        repelledGenres: Set<String> = []
    ) -> WaveContext {
        var ctx = WaveContext()
        ctx.repelledArtists = repelledArtists
        ctx.repelledGenres = repelledGenres
        for seed in seeds {
            switch seed {
            case "settingMoodEnergy:sad", "mood:sad": ctx.targetMood = .sad
            case "settingMoodEnergy:calm", "activity:fall-asleep", "activity:work-background", "mood:calm", "mood:chill": ctx.targetMood = .calm
            case "settingMoodEnergy:active", "activity:workout", "activity:wake-up", "mood:energetic", "mood:workout": ctx.targetMood = .active
            case "settingMoodEnergy:fun", "activity:road-trip", "mood:happy", "mood:party": ctx.targetMood = .fun
            case "settingDiversity:favorite": ctx.diversity = .favorite
            case "settingDiversity:discover": ctx.diversity = .discover
            case "settingDiversity:popular": ctx.diversity = .popular
            case "settingLanguage:russian": ctx.targetLanguage = .russian
            case "settingLanguage:not-russian": ctx.targetLanguage = .foreign
            case "settingLanguage:without-words": ctx.targetLanguage = .instrumental
            case "epoch:seventies": ctx.targetEpoch = 1970...1979
            case "epoch:eighties": ctx.targetEpoch = 1980...1989
            case "epoch:nineties": ctx.targetEpoch = 1990...1999
            case "epoch:twothousands": ctx.targetEpoch = 2000...2009
            case "epoch:twenty-tens": ctx.targetEpoch = 2010...2019
            case "epoch:twenty-twenties": ctx.targetEpoch = 2020...2029
            case "epoch:new": ctx.targetEpoch = 2023...2100
            default:
                if seed.hasPrefix("artist:") {
                    let artist = String(seed.dropFirst("artist:".count))
                    if !artist.isEmpty { ctx.focusArtist = artist }
                } else if seed.hasPrefix("genre:") {
                    let g = String(seed.dropFirst("genre:".count)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !g.isEmpty { ctx.targetGenres.insert(g) }
                } else if seed.contains("children") || seed.contains("podcast") || seed.contains("audiobook") {
                    ctx.blockedWave = true
                } else if seed.hasPrefix("mix-by-mood:") {
                    let part = String(seed.dropFirst("mix-by-mood:".count))
                    if part.contains("sad") { ctx.targetMood = .sad }
                    else if part.contains("calm") || part.contains("chill") { ctx.targetMood = .calm }
                    else if part.contains("fun") || part.contains("happy") { ctx.targetMood = .fun }
                    else if part.contains("active") || part.contains("energetic") { ctx.targetMood = .active }
                }
            }
        }
        var recentGenres: [String: Float] = [:]
        var recentGenreTracks = 0
        var eSum: Double = 0
        var eCnt = 0
        var bSum: Double = 0
        var bCnt = 0
        let nTracks = max(1, recentTracks.count)
        for (idx, t) in recentTracks.enumerated() {
            let recency = Float(0.6) + Float(0.4) * (Float(idx + 1) / Float(nTracks))
            if let gs = t.genres, !gs.isEmpty {
                recentGenreTracks += 1
                for raw in gs {
                    let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !code.isEmpty {
                        recentGenres[code, default: 0] += recency
                    }
                }
            }
            if let e = t.waveEnergy, e.isFinite {
                eSum += e
                eCnt += 1
            }
            if let b = t.waveBpm, b >= 30 && b <= 240 {
                bSum += b
                bCnt += 1
            }
        }
        ctx.recentGenres = recentGenres
        ctx.recentGenreTracks = recentGenreTracks
        ctx.yandexEnergy = eCnt > 0 ? min(1, max(0, Float(eSum / Double(eCnt)))) : nil
        ctx.yandexBpm = bCnt > 0 ? Float(bSum / Double(bCnt)) : nil
        ctx.centroid = AudioProfile.average(recentProfiles)
        return ctx
    }
}

enum CatalogHistoryMerge {
    static func merge(
        remote: [(id: String, date: String, source: String?)],
        catalog: [(id: String, ts: Int64)],
        remoteTimes: [String: Int64] = [:],
        limit: Int,
        catalogSource: String?,
        timeZone: TimeZone = .current,
        localSources: [String: String] = [:]
    ) -> [(id: String, date: String, source: String?)] {
        guard limit > 0 else { return [] }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = timeZone
        df.dateFormat = "yyyy-MM-dd"
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone

        func formatDate(_ ts: Int64) -> String {
            df.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
        }

        if catalog.isEmpty {
            var out: [(id: String, date: String, source: String?)] = []
            var seen = Set<String>()
            for row in remote where seen.insert(row.id).inserted {
                var date = row.date
                if let ts = remoteTimes[row.id] {
                    let ld = df.date(from: formatDate(ts))
                    let rd = row.date.isEmpty ? nil : df.date(from: String(row.date.prefix(10)))
                    if ld != nil && (rd == nil || abs(cal.dateComponents([.day], from: rd!, to: ld!).day ?? 2) <= 1) {
                        date = formatDate(ts)
                    }
                }
                out.append((row.id, date, row.source))
                if out.count >= limit { break }
            }
            return out
        }

        struct RemoteRow {
            let id: String
            let rawDate: String
            var date: String
            let source: String?
            var minTs: Int64?
        }

        var effectiveRemoteTimes = remoteTimes
        var remoteRawDays: [String: [Date?]] = [:]
        var remoteFirstIndex: [String: Int] = [:]
        let remoteParsedDates: [Date?] = remote.enumerated().map { idx, row in
            let rd = row.date.isEmpty ? nil : df.date(from: String(row.date.prefix(10)))
            remoteRawDays[row.id, default: []].append(rd)
            if remoteFirstIndex[row.id] == nil {
                remoteFirstIndex[row.id] = idx
            }
            return rd
        }
        var matchedInRemote = Set<String>()
        var replayedIds = Set<String>()
        for c in catalog {
            guard let days = remoteRawDays[c.id] else { continue }
            let catDay = df.date(from: formatDate(c.ts))
            let firstIdx = remoteFirstIndex[c.id] ?? Int.max
            let replayedAboveRemote = firstIdx > 0 && (0..<firstIdx).contains { idx in
                if let et = remoteTimes[remote[idx].id], et < c.ts { return true }
                if let rd = remoteParsedDates[idx], let cd = catDay,
                   (cal.dateComponents([.day], from: rd, to: cd).day ?? 0) > 1 {
                    return true
                }
                return false
            }
            if replayedAboveRemote {
                replayedIds.insert(c.id)
                continue
            }
            let matchesDay = days.contains { rd in
                guard let rd, let catDay else { return true }
                return abs(cal.dateComponents([.day], from: rd, to: catDay).day ?? 2) <= 1
            }
            if matchesDay {
                matchedInRemote.insert(c.id)
                effectiveRemoteTimes[c.id] = max(effectiveRemoteTimes[c.id] ?? Int64.min, c.ts)
            }
        }

        var usedTimes = Set<String>()
        var items: [RemoteRow] = remote.map { row in
            let rd = row.date.isEmpty ? nil : df.date(from: String(row.date.prefix(10)))
            let localTs: Int64?
            if !replayedIds.contains(row.id), usedTimes.insert(row.id).inserted, let ts = effectiveRemoteTimes[row.id] {
                let localStr = formatDate(ts)
                if let rd, let ld = df.date(from: localStr) {
                    let diff = abs(cal.dateComponents([.day], from: rd, to: ld).day ?? 2)
                    localTs = diff <= 1 ? ts : nil
                } else {
                    localTs = ts
                }
            } else {
                localTs = nil
            }
            let effDate = localTs.map(formatDate) ?? row.date
            return RemoteRow(id: row.id, rawDate: row.date, date: effDate, source: row.source, minTs: localTs)
        }

        var carryDay: String?
        var carryTs: Int64?
        for i in stride(from: items.count - 1, through: 0, by: -1) {
            if let ct = carryTs, !items[i].rawDate.isEmpty, items[i].rawDate == carryDay {
                let best = max(items[i].minTs ?? ct, ct)
                items[i].minTs = best
                let d = formatDate(best)
                if items[i].date.isEmpty || d > items[i].date { items[i].date = d }
            }
            if let mt = items[i].minTs {
                carryDay = items[i].rawDate
                carryTs = mt
            } else if carryDay != items[i].rawDate {
                carryDay = nil
                carryTs = nil
            }
        }

        let sortedAll = catalog.filter { !matchedInRemote.contains($0.id) }
            .sorted { $0.ts > $1.ts }
        let effectiveCat = (limit <= 20 && !items.isEmpty && localSources.isEmpty) ? Array(sortedAll.prefix(max(1, limit / 2))) : sortedAll
        let catEntries = effectiveCat.map { (id: $0.id, ts: $0.ts, date: formatDate($0.ts)) }

        var out: [(id: String, date: String, source: String?)] = []
        var seen = Set<String>()
        func append(_ id: String, _ date: String, _ source: String?) {
            guard out.count < limit, seen.insert(id).inserted else { return }
            out.append((id, date, source))
        }

        var ci = 0
        var ri = 0
        while out.count < limit && ci < catEntries.count && ri < items.count {
            let c = catEntries[ci]
            let r = items[ri]
            let takeRemote: Bool
            if let rt = r.minTs {
                takeRemote = rt > c.ts
            } else {
                takeRemote = !r.date.isEmpty && r.date >= c.date
            }
            if takeRemote {
                append(r.id, r.date, r.source)
                ri += 1
            } else {
                append(c.id, c.date, localSources[c.id] ?? catalogSource)
                ci += 1
            }
        }
        while out.count < limit && ci < catEntries.count {
            let c = catEntries[ci]
            append(c.id, c.date, localSources[c.id] ?? catalogSource)
            ci += 1
        }
        while out.count < limit && ri < items.count {
            let r = items[ri]
            append(r.id, r.date, r.source)
            ri += 1
        }
        return out
    }
}


