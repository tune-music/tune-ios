import Foundation

/// Поиск и кэширование ISRC-кода трека для интеграции с Apple Music Haptics (iOS 18+).
enum TrackISRC {
    private static let cacheKey = "tuneTrackISRC"
    private static let maxCachedEntries = 400
    private static let lock = NSLock()
    private static var loaded = false
    private static var memoryCache: [String: String] = [:]
    private static var sessionMisses = Set<String>()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 7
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

    static func resolve(_ track: Track) async -> String? {
        if let hit = cached(for: track) { return hit }
        guard !track.isPrivate else { return nil }
        if let type = track.mediaType, type != "music" { return nil }

        let title = track.fullTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryArtist = (track.artistList.first?.name ?? track.artists)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let allArtists = track.artists.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryArtist = primaryArtist.isEmpty ? allArtists : primaryArtist
        guard !title.isEmpty, !queryArtist.isEmpty else { return nil }

        lock.lock()
        ensureLoadedLocked()
        let alreadyMissed = sessionMisses.contains(track.id)
        lock.unlock()
        if alreadyMissed { return nil }

        let durationSec = max(0, Int((Double(track.durationMs) / 1000.0).rounded()))

        if let found = await queryDeezer(title: title, fullArtists: allArtists, queryArtist: queryArtist, durationSec: durationSec) {
            store(trackId: track.id, isrc: found)
            return found
        }
        if let found = await queryMusicBrainz(title: track.title, fullArtists: allArtists, queryArtist: queryArtist, durationSec: durationSec) {
            store(trackId: track.id, isrc: found)
            return found
        }

        lock.lock()
        sessionMisses.insert(track.id)
        lock.unlock()
        return nil
    }

    static func bestDeezerMatch(data: Data, title: String, artist: String, durationSec: Int) -> String? {
        let root = JSON.parse(data)
        let items = root["data"].array
        guard !items.isEmpty else { return nil }

        var bestCode: String?
        var bestScore = Int.min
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
            if score > bestScore {
                bestScore = score
                bestCode = isrc
            }
        }
        return bestScore >= 60 ? bestCode : nil
    }

    static func bestMusicBrainzMatch(data: Data, title: String, artist: String, durationSec: Int) -> String? {
        let root = JSON.parse(data)
        let recordings = root["recordings"].array
        guard !recordings.isEmpty else { return nil }

        var bestCode: String?
        var bestScore = Int.min
        for rec in recordings {
            let isrcs = rec["isrcs"].array.compactMap { normalize($0.string) }
            guard let isrc = isrcs.first else { continue }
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
            if score > bestScore {
                bestScore = score
                bestCode = isrc
            }
        }
        return bestScore >= 60 ? bestCode : nil
    }

    private static func queryDeezer(title: String, fullArtists: String, queryArtist: String, durationSec: Int) async -> String? {
        let structured = #"artist:"\#(sanitizedQuote(queryArtist))" track:"\#(sanitizedQuote(title))""#
        let plain = "\(queryArtist) \(title)"
        for q in [structured, plain] {
            guard let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://api.deezer.com/search/track?limit=8&q=\(encoded)") else { continue }
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.httpShouldHandleCookies = false
            request.setValue("Tune/1.0", forHTTPHeaderField: "User-Agent")
            if let data = await fetch(request),
               let isrc = bestDeezerMatch(data: data, title: title, artist: fullArtists, durationSec: durationSec) {
                return isrc
            }
        }
        return nil
    }

    private static func queryMusicBrainz(title: String, fullArtists: String, queryArtist: String, durationSec: Int) async -> String? {
        let lucene = #"recording:"\#(sanitizedQuote(title))" AND artist:"\#(sanitizedQuote(queryArtist))""#
        guard let encoded = lucene.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://musicbrainz.org/ws/2/recording/?fmt=json&limit=5&inc=isrcs&query=\(encoded)") else { return nil }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpShouldHandleCookies = false
        request.setValue("Tune iOS/\(version) (https://github.com/tune-music/tune-ios)", forHTTPHeaderField: "User-Agent")
        guard let data = await fetch(request) else { return nil }
        return bestMusicBrainzMatch(data: data, title: title, artist: fullArtists, durationSec: durationSec)
    }

    private static func fetch(_ request: URLRequest) async -> Data? {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  !data.isEmpty, data.count <= 512 * 1024 else { return nil }
            return data
        } catch {
            return nil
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
