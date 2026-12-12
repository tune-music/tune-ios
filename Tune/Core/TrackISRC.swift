import Foundation

/// Поиск и кэширование ISRC-кода трека для интеграции с Apple Music Haptics (iOS 18+).
enum TrackISRC {
    private static let cacheKey = "tuneTrackISRC"
    private static let maxCachedEntries = 400
    private static let lock = NSLock()
    private static var loaded = false
    private static var memoryCache: [String: String] = [:]
    private static var sessionMisses = Set<String>()
    private static var nextMusicBrainzNs: UInt64 = 0

    private static let deezerSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.5
        config.timeoutIntervalForResource = 4.5
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    private static let mbSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    /// Приводит ISRC к 12-символьному верхнему регистру по ISO 3901 (CCXXXYYNNNNN), либо возвращает nil.
    static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let scalars = raw.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        let code = String(String.UnicodeScalarView(scalars)).uppercased()
        guard code.count == 12 else { return nil }
        let chars = Array(code)
        for idx in 0..<2 {
            guard chars[idx].isASCII, chars[idx].isLetter else { return nil }
        }
        for idx in 2..<5 {
            guard chars[idx].isASCII, chars[idx].isLetter || chars[idx].isNumber else { return nil }
        }
        for idx in 5..<12 {
            guard chars[idx].isASCII, chars[idx].isNumber else { return nil }
        }
        return code
    }

    static func cached(for track: Track) -> String? {
        if let direct = normalize(track.isrc) { return direct }
        lock.lock()
        ensureLoadedLocked()
        let hit = memoryCache[track.id]
        lock.unlock()
        return hit
    }

    static func remember(trackId: String, isrc: String) {
        guard let normalized = normalize(isrc) else { return }
        store(trackId: trackId, isrc: normalized)
    }

    static func resolve(_ track: Track) async -> String? {
        await resolveCandidates(track).first
    }

    /// Возвращает до 6 кандидатов ISRC (сначала прямой код Яндекса и кэш, затем MusicBrainz и Deezer).
    static func resolveCandidates(_ track: Track, extraDirectIsrc: String? = nil) async -> [String] {
        var candidates: [String] = []
        func appendUnique(_ raw: String?) {
            guard let code = normalize(raw), !candidates.contains(code), candidates.count < 6 else { return }
            candidates.append(code)
        }

        appendUnique(track.isrc)
        appendUnique(extraDirectIsrc)
        appendUnique(cached(for: track))

        guard !track.isPrivate else { return candidates }
        if let type = track.mediaType, type != "music" { return candidates }
        if candidates.count >= 6 { return candidates }

        let title = track.fullTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryArtist = (track.artistList.first?.name ?? track.artists)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let allArtists = track.artists.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryArtist = primaryArtist.isEmpty ? allArtists : primaryArtist
        guard !title.isEmpty, !queryArtist.isEmpty else { return candidates }

        if candidates.isEmpty, isSessionMiss(track.id) {
            return []
        }

        let durationSec = max(0, Int((Double(track.durationMs) / 1000.0).rounded()))

        async let mbResult = queryMusicBrainz(
            title: shortTitle.isEmpty ? title : shortTitle,
            fullArtists: allArtists,
            queryArtist: queryArtist,
            durationSec: durationSec
        )
        async let dzResult = queryDeezer(
            title: shortTitle.isEmpty ? title : shortTitle,
            altTitle: title,
            fullArtists: allArtists,
            queryArtist: queryArtist,
            durationSec: durationSec
        )

        let (mb, dz) = await (mbResult, dzResult)
        for code in mb.codes { appendUnique(code) }
        for code in dz.codes { appendUnique(code) }

        if candidates.isEmpty && (mb.responded200 || dz.responded200) {
            markSessionMiss(track.id)
        } else if let first = candidates.first, track.isrc == nil, extraDirectIsrc == nil, cached(for: track) == nil {
            store(trackId: track.id, isrc: first)
        }
        return candidates
    }

    static func bestDeezerMatch(data: Data, title: String, artist: String, durationSec: Int) -> String? {
        rankedDeezerMatches(data: data, title: title, artist: artist, durationSec: durationSec).first
    }

    static func rankedDeezerMatches(data: Data, title: String, artist: String, durationSec: Int) -> [String] {
        let root = JSON.parse(data)
        let items = root["data"].array
        guard !items.isEmpty else { return [] }

        var scored: [(score: Int, isrc: String)] = []
        for item in items {
            guard let isrc = normalize(item["isrc"].string) else { continue }
            let candTitle = item["title"].string ?? item["title_short"].string ?? ""
            let candArtist = item["artist"]["name"].string ?? ""
            let candDuration = item["duration"].int ?? 0
            let score = matchScore(
                targetTitle: title,
                targetArtist: artist,
                targetDurationSec: durationSec,
                candTitle: candTitle,
                candArtist: candArtist,
                candDurationSec: candDuration
            )
            if score >= 55 {
                scored.append((score, isrc))
            }
        }
        return deduplicatedSorted(scored)
    }

    static func bestMusicBrainzMatch(data: Data, title: String, artist: String, durationSec: Int) -> String? {
        rankedMusicBrainzMatches(data: data, title: title, artist: artist, durationSec: durationSec).first
    }

    static func rankedMusicBrainzMatches(data: Data, title: String, artist: String, durationSec: Int) -> [String] {
        let root = JSON.parse(data)
        let recordings = root["recordings"].array
        guard !recordings.isEmpty else { return [] }

        var scored: [(score: Int, isrc: String)] = []
        for rec in recordings {
            let isrcs = rec["isrcs"].array.compactMap { entry in
                normalize(entry.string ?? entry["id"].string)
            }
            guard !isrcs.isEmpty else { continue }
            let candTitle = rec["title"].string ?? ""
            let candArtist = rec["artist-credit"].array.compactMap { $0["name"].string ?? $0["artist"]["name"].string }.joined(separator: " ")
            let candDuration = (rec["length"].int ?? 0) / 1000
            let score = matchScore(
                targetTitle: title,
                targetArtist: artist,
                targetDurationSec: durationSec,
                candTitle: candTitle,
                candArtist: candArtist,
                candDurationSec: candDuration
            )
            if score >= 55 {
                for code in isrcs {
                    scored.append((score, code))
                }
            }
        }
        return deduplicatedSorted(scored)
    }

    private static func deduplicatedSorted(_ pairs: [(score: Int, isrc: String)]) -> [String] {
        let ordered = pairs.sorted { $0.score > $1.score }
        var out: [String] = []
        var seen = Set<String>()
        for entry in ordered where seen.insert(entry.isrc).inserted {
            out.append(entry.isrc)
            if out.count >= 6 { break }
        }
        return out
    }

    private static func queryDeezer(
        title: String,
        altTitle: String,
        fullArtists: String,
        queryArtist: String,
        durationSec: Int
    ) async -> (codes: [String], responded200: Bool) {
        var queries = [
            #"artist:"\#(sanitizedQuote(queryArtist))" track:"\#(sanitizedQuote(title))""#,
            "\(queryArtist) \(title)",
        ]
        if altTitle != title {
            queries.append("\(queryArtist) \(altTitle)")
        }
        var got200 = false
        for q in queries {
            guard var comps = URLComponents(string: "https://api.deezer.com/search/track") else { continue }
            comps.queryItems = [
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "q", value: q),
            ]
            guard let url = comps.url else { continue }
            var request = URLRequest(url: url, timeoutInterval: 3.5)
            request.httpShouldHandleCookies = false
            request.setValue("Tune/1.0", forHTTPHeaderField: "User-Agent")
            let res = await fetch(request, using: deezerSession)
            if res.status == 200 { got200 = true }
            if let data = res.data {
                let codes = rankedDeezerMatches(data: data, title: title, artist: fullArtists, durationSec: durationSec)
                if !codes.isEmpty { return (codes, got200) }
            }
        }
        return ([], got200)
    }

    private static func queryMusicBrainz(
        title: String,
        fullArtists: String,
        queryArtist: String,
        durationSec: Int
    ) async -> (codes: [String], responded200: Bool) {
        let lucene = #"recording:"\#(sanitizedQuote(title))" AND artist:"\#(sanitizedQuote(queryArtist))" AND isrc:*"#
        guard var comps = URLComponents(string: "https://musicbrainz.org/ws/2/recording/") else { return ([], false) }
        comps.queryItems = [
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "query", value: lucene),
        ]
        guard let url = comps.url else { return ([], false) }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpShouldHandleCookies = false
        request.setValue("TunePlayer/\(version) (https://github.com/tune-music/tune-ios)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        for attempt in 0..<2 {
            await waitMusicBrainzSlot()
            let res = await fetch(request, using: mbSession)
            if res.status == 200, let data = res.data {
                return (rankedMusicBrainzMatches(data: data, title: title, artist: fullArtists, durationSec: durationSec), true)
            }
            if res.status == 503 && attempt == 0 {
                continue
            }
            break
        }
        return ([], false)
    }

    private static func waitMusicBrainzSlot() async {
        let delayNs = reserveMusicBrainzDelayNs()
        if delayNs > 0 {
            try? await Task.sleep(nanoseconds: delayNs)
        }
    }

    private static func isSessionMiss(_ trackId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        return sessionMisses.contains(trackId)
    }

    private static func markSessionMiss(_ trackId: String) {
        lock.lock()
        sessionMisses.insert(trackId)
        lock.unlock()
    }

    private static func reserveMusicBrainzDelayNs() -> UInt64 {
        let step: UInt64 = 1_100_000_000
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        let scheduled = max(now, nextMusicBrainzNs)
        nextMusicBrainzNs = scheduled + step
        lock.unlock()
        return scheduled > now ? (scheduled - now) : 0
    }

    private static func fetch(_ request: URLRequest, using urlSession: URLSession) async -> (data: Data?, status: Int) {
        do {
            let (data, response) = try await urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status), !data.isEmpty, data.count <= 512 * 1024 else {
                return (nil, status)
            }
            return (data, status)
        } catch {
            return (nil, 0)
        }
    }

    private static func sanitizedQuote(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: " ")
    }

    private static func matchScore(
        targetTitle: String,
        targetArtist: String,
        targetDurationSec: Int,
        candTitle: String,
        candArtist: String,
        candDurationSec: Int
    ) -> Int {
        let tNorm = clean(targetTitle)
        let tBase = clean(stripParen(targetTitle))
        let cNorm = clean(candTitle)
        let cBase = clean(stripParen(candTitle))
        guard !tNorm.isEmpty, !cNorm.isEmpty else { return Int.min }

        let titleScore: Int
        if tNorm == cNorm {
            titleScore = 60
        } else if !tBase.isEmpty && tBase == cBase {
            let targetHadQual = tNorm != tBase
            let candHadQual = cNorm != cBase
            titleScore = (targetHadQual == candHadQual) ? 50 : 35
        } else if tNorm.contains(cBase) || cNorm.contains(tBase) {
            titleScore = 28
        } else {
            return Int.min
        }

        let aTarget = tokenSet(targetArtist)
        let aCand = tokenSet(candArtist)
        guard !aTarget.isEmpty, !aCand.isEmpty else { return Int.min }
        let overlap = aTarget.intersection(aCand).count
        let aTargetNorm = clean(targetArtist)
        let aCandNorm = clean(candArtist)
        let artistScore: Int
        if aTargetNorm == aCandNorm {
            artistScore = 40
        } else if overlap > 0 {
            artistScore = 25 + min(12, overlap * 6)
        } else if aTargetNorm.contains(aCandNorm) || aCandNorm.contains(aTargetNorm) {
            artistScore = 24
        } else {
            return Int.min
        }

        var durationScore = 0
        if targetDurationSec > 0 && candDurationSec > 0 {
            let diff = abs(targetDurationSec - candDurationSec)
            if diff > 15 { return Int.min }
            if diff <= 2 { durationScore = 30 }
            else if diff <= 4 { durationScore = 22 }
            else if diff <= 8 { durationScore = 10 }
            else { durationScore = -10 }
        }

        return titleScore + artistScore + durationScore
    }

    private static func clean(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ru_RU"))
            .replacingOccurrences(of: "ё", with: "е")
        var out = ""
        out.reserveCapacity(folded.count)
        var lastSpace = true
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastSpace = false
            } else if !lastSpace {
                out.append(" ")
                lastSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func stripParen(_ raw: String) -> String {
        var result = ""
        var depth = 0
        for ch in raw {
            if ch == "(" || ch == "[" {
                depth += 1
            } else if ch == ")" || ch == "]" {
                if depth > 0 { depth -= 1 }
            } else if depth == 0 {
                result.append(ch)
            }
        }
        return result
    }

    private static func tokenSet(_ raw: String) -> Set<String> {
        Set(clean(raw).split(separator: " ").map(String.init).filter { $0.count >= 2 || $0.allSatisfy(\.isNumber) })
    }

    private static func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        if let stored = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String] {
            memoryCache = stored
        }
    }

    private static func store(trackId: String, isrc: String) {
        lock.lock()
        ensureLoadedLocked()
        memoryCache[trackId] = isrc
        if memoryCache.count > maxCachedEntries {
            let dropCount = memoryCache.count - maxCachedEntries
            for key in Array(memoryCache.keys.prefix(dropCount)) where key != trackId {
                memoryCache.removeValue(forKey: key)
            }
        }
        let snapshot = memoryCache
        lock.unlock()
        UserDefaults.standard.set(snapshot, forKey: cacheKey)
    }
}
