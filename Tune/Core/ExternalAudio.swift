import Combine
import Foundation

enum ExternalAudioSource: String, Codable, Hashable {
    case piped
    case invidious
    case youtubeMusic
    case soundCloud

    var shortName: String {
        switch self {
        case .piped: return "Piped"
        case .invidious: return "Invidious"
        case .youtubeMusic: return "YT Music"
        case .soundCloud: return "SoundCloud"
        }
    }

    var displayName: String {
        switch self {
        case .piped: return "Piped"
        case .invidious: return "Invidious"
        case .youtubeMusic: return "YouTube Music"
        case .soundCloud: return "SoundCloud"
        }
    }
}

struct ExternalAudioCandidate {
    let id: String
    let title: String
    let artist: String
    let durationMs: Int
    let source: ExternalAudioSource
    var streamURL: String? = nil
}

struct ExternalAudioHit {
    let source: ExternalAudioSource
    let url: URL
    let headers: [String: String]
    let title: String
    let artist: String
    let durationMs: Int
    let fetchedAt: Date
}

@MainActor
final class ExternalAudio: ObservableObject {
    static let shared = ExternalAudio()

    @Published private(set) var activeSources: [String: ExternalAudioSource] = [:]

    private var positiveCache: [String: ExternalAudioHit] = [:]
    private var negativeCache: [String: Date] = [:]

    private static let hitTTL: TimeInterval = 25 * 60
    private static let missTTL: TimeInterval = 10 * 60
    private static let scIdTTL: TimeInterval = 24 * 60 * 60
    private static let webUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
    private static let unwantedVariants = [
        "cover", "live", "karaoke", "instrumental", "remix", "slowed", "reverb",
        "sped up", "nightcore", "8d", "bass boosted", "кавер", "минус", "ремикс",
        "замедлен", "концерт",
    ]

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config)
    }()

    private init() {}

    func clearActive(_ trackID: String? = nil) {
        if let trackID {
            activeSources.removeValue(forKey: trackID)
        } else {
            activeSources.removeAll()
        }
    }

    func clearCache() {
        positiveCache.removeAll()
        negativeCache.removeAll()
        activeSources.removeAll()
    }

    static func normalizeMirror(_ input: String) -> String? {
        var clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasSuffix("/") { clean.removeLast() }
        guard !clean.isEmpty else { return nil }
        let withScheme = clean.contains("://") ? clean : "https://\(clean)"
        guard let url = URL(string: withScheme),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else {
            return nil
        }
        return url.absoluteString
    }

    static func normalizeText(_ text: String) -> String {
        let lowered = text.lowercased().replacingOccurrences(of: "ё", with: "е")
        let mapped = lowered.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    static func stripParens(_ text: String) -> String {
        let pattern = "\\s*[(\\[]([^)\\]]*)[)\\]]"
        let stripped = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        return stripped.split(separator: " ").joined(separator: " ")
    }

    static func parseDurationMs(_ text: String?) -> Int {
        guard let text else { return 0 }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 || parts.count == 3 else { return 0 }
        let seconds = parts.reduce(0) { $0 * 60 + $1 }
        return max(0, seconds * 1000)
    }

    static func scoreCandidate(track: Track, candidate: ExternalAudioCandidate) -> Int {
        if track.durationMs > 0 && candidate.durationMs > 0 {
            let diff = abs(track.durationMs - candidate.durationMs)
            let maxDiff = max(12_000, Int(Double(track.durationMs) * 0.08))
            if diff > maxDiff { return -1 }
        }

        let rawTrackNorm = normalizeText(track.fullTitle)
        let baseTrackNorm = {
            let s = normalizeText(stripParens(track.fullTitle))
            return s.isEmpty ? rawTrackNorm : s
        }()
        let candTitleNorm = normalizeText(candidate.title)
        let candArtistNorm = normalizeText(candidate.artist)
        guard !baseTrackNorm.isEmpty, !candTitleNorm.isEmpty else { return -1 }

        let candCombined = " \(candTitleNorm) \(candArtistNorm) "
        let paddedTrack = " \(rawTrackNorm) "
        for variant in unwantedVariants {
            let needle = " \(variant) "
            if candCombined.contains(needle) && !paddedTrack.contains(needle) {
                return -1
            }
        }

        let titleTokens = baseTrackNorm.split(separator: " ").map(String.init)
        guard !titleTokens.isEmpty else { return -1 }
        let paddedCandTitle = " \(candTitleNorm) "
        let matchedTokens = titleTokens.filter { paddedCandTitle.contains(" \($0) ") }.count
        let minTokens = titleTokens.count <= 2 ? titleTokens.count : Int(ceil(Double(titleTokens.count) * 0.7))
        guard matchedTokens >= minTokens else { return -1 }

        var artistMatchedDirectly = false
        let artistNames = track.artistList.map(\.name).filter { !$0.isEmpty }
        if !artistNames.isEmpty {
            var anyArtist = false
            for name in artistNames {
                let artistNorm = normalizeText(name)
                guard !artistNorm.isEmpty else { continue }
                let rawTokens = artistNorm.split(separator: " ").map(String.init)
                let tokens = artistNorm.count <= 2 ? rawTokens : rawTokens.filter { $0.count > 1 }
                let checkTokens = tokens.isEmpty ? rawTokens : tokens
                guard !checkTokens.isEmpty else { continue }

                let paddedCandArtist = " \(candArtistNorm) "
                if paddedCandArtist.contains(" \(artistNorm) ") || checkTokens.allSatisfy({ paddedCandArtist.contains(" \($0) ") }) {
                    anyArtist = true
                    artistMatchedDirectly = true
                    break
                }
                if paddedCandTitle.contains(" \(artistNorm) ") || checkTokens.allSatisfy({ paddedCandTitle.contains(" \($0) ") }) {
                    anyArtist = true
                    break
                }
            }
            guard anyArtist else { return -1 }
        }

        var score = 40
        if candTitleNorm == rawTrackNorm || candTitleNorm == baseTrackNorm {
            score += 30
        } else if candTitleNorm.contains(baseTrackNorm) {
            score += 24
        } else {
            score += (matchedTokens * 20) / titleTokens.count
        }
        if artistMatchedDirectly { score += 20 }
        if track.durationMs > 0 && candidate.durationMs > 0 {
            let diff = abs(track.durationMs - candidate.durationMs)
            if diff <= 3_000 { score += 15 }
            else if diff <= 7_000 { score += 8 }
        }
        return score >= 60 ? score : -1
    }

    func resolve(_ track: Track) async -> ExternalAudioHit? {
        let now = Date()
        if let cached = positiveCache[track.id], now.timeIntervalSince(cached.fetchedAt) < Self.hitTTL {
            activeSources[track.id] = cached.source
            return cached
        }
        if let missedAt = negativeCache[track.id], now.timeIntervalSince(missedAt) < Self.missTTL {
            clearActive(track.id)
            return nil
        }

        let primaryArtist = track.artistList.first?.name ?? track.artists
        let query = "\(primaryArtist) \(track.fullTitle)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        var hit: ExternalAudioHit?
        if let mirror = Self.normalizeMirror(Settings.externalMirror) {
            hit = await tryPiped(mirror: mirror, track: track, query: query)
            if hit == nil {
                hit = await tryInvidious(mirror: mirror, track: track, query: query)
            }
        }
        if hit == nil {
            hit = await tryYouTubeMusic(track: track, query: query)
        }
        if hit == nil {
            hit = await trySoundCloud(track: track, query: query)
        }

        if let hit {
            positiveCache[track.id] = hit
            negativeCache.removeValue(forKey: track.id)
            activeSources[track.id] = hit.source
        } else {
            positiveCache.removeValue(forKey: track.id)
            negativeCache[track.id] = now
            clearActive(track.id)
        }
        return hit
    }

    private func rank(_ candidates: [ExternalAudioCandidate], for track: Track) -> [ExternalAudioCandidate] {
        candidates.compactMap { cand -> (ExternalAudioCandidate, Int)? in
            let score = Self.scoreCandidate(track: track, candidate: cand)
            return score >= 0 ? (cand, score) : nil
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    private func tryPiped(mirror: String, track: Track, query: String) async -> ExternalAudioHit? {
        let encoded = encode(query)
        var searchJSON = await getJSON("\(mirror)/search?q=\(encoded)&filter=music_songs")
        if searchJSON == nil {
            searchJSON = await getJSON("\(mirror)/search?q=\(encoded)&filter=videos")
        }
        guard let search = searchJSON, search.isObject else { return nil }
        let candidates: [ExternalAudioCandidate] = search["items"].array.compactMap { item in
            guard let rawURL = item["url"].string, let title = item["title"].string else { return nil }
            let videoId: String
            if let range = rawURL.range(of: "v=") {
                videoId = String(rawURL[range.upperBound...].prefix(while: { $0 != "&" }))
            } else {
                videoId = String(rawURL.split(separator: "/").last ?? "")
            }
            guard !videoId.isEmpty else { return nil }
            let artist = item["uploaderName"].string ?? ""
            let durationMs = max(0, (item["duration"].int ?? 0) * 1000)
            return ExternalAudioCandidate(id: videoId, title: title, artist: artist, durationMs: durationMs, source: .piped)
        }
        for candidate in rank(candidates, for: track).prefix(2) {
            guard let streams = await getJSON("\(mirror)/streams/\(candidate.id)"), streams.isObject else { continue }
            let best = streams["audioStreams"].array
                .filter { ($0["videoOnly"].bool ?? false) == false && ($0["url"].string?.hasPrefix("https://") ?? false) }
                .sorted { a, b in
                    let aMp4 = a["mimeType"].string?.hasPrefix("audio/mp4") == true
                    let bMp4 = b["mimeType"].string?.hasPrefix("audio/mp4") == true
                    if aMp4 != bMp4 { return aMp4 }
                    return (a["bitrate"].int ?? 0) > (b["bitrate"].int ?? 0)
                }
                .first
            if let urlStr = best?["url"].string, let url = URL(string: urlStr) {
                return ExternalAudioHit(source: .piped, url: url, headers: [:], title: candidate.title,
                                        artist: candidate.artist, durationMs: candidate.durationMs, fetchedAt: Date())
            }
        }
        return nil
    }

    private func tryInvidious(mirror: String, track: Track, query: String) async -> ExternalAudioHit? {
        guard let search = await getJSON("\(mirror)/api/v1/search?q=\(encode(query))&type=video"), search.isArray else { return nil }
        let candidates: [ExternalAudioCandidate] = search.array.compactMap { item in
            guard let videoId = item["videoId"].string, let title = item["title"].string else { return nil }
            let artist = item["author"].string ?? ""
            let durationMs = max(0, (item["lengthSeconds"].int ?? 0) * 1000)
            return ExternalAudioCandidate(id: videoId, title: title, artist: artist, durationMs: durationMs, source: .invidious)
        }
        for candidate in rank(candidates, for: track).prefix(2) {
            guard let video = await getJSON("\(mirror)/api/v1/videos/\(candidate.id)"), video.isObject else { continue }
            let best = video["adaptiveFormats"].array
                .filter {
                    let mime = $0["type"].string ?? ""
                    return (mime.hasPrefix("audio/mp4") || mime.hasPrefix("audio/webm")) &&
                        ($0["url"].string?.hasPrefix("https://") ?? false)
                }
                .sorted { a, b in
                    let aMp4 = a["type"].string?.hasPrefix("audio/mp4") == true
                    let bMp4 = b["type"].string?.hasPrefix("audio/mp4") == true
                    if aMp4 != bMp4 { return aMp4 }
                    let aRate = Int(a["bitrate"].string ?? "") ?? a["bitrate"].int ?? 0
                    let bRate = Int(b["bitrate"].string ?? "") ?? b["bitrate"].int ?? 0
                    return aRate > bRate
                }
                .first
            if let urlStr = best?["url"].string, let url = URL(string: urlStr) {
                return ExternalAudioHit(source: .invidious, url: url, headers: [:], title: candidate.title,
                                        artist: candidate.artist, durationMs: candidate.durationMs, fetchedAt: Date())
            }
        }
        return nil
    }

    private func tryYouTubeMusic(track: Track, query: String) async -> ExternalAudioHit? {
        var candidates = await searchYouTubeMusic(query: query, withSongsFilter: true)
        if candidates.isEmpty {
            candidates = await searchYouTubeMusic(query: query, withSongsFilter: false)
        }
        for candidate in rank(candidates, for: track).prefix(2) {
            if let hit = await resolveYouTubePlayer(candidate) {
                return hit
            }
        }
        return nil
    }

    private func searchYouTubeMusic(query: String, withSongsFilter: Bool) async -> [ExternalAudioCandidate] {
        var body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20250312.01.00",
                    "hl": "ru",
                    "gl": "RU",
                ]
            ],
            "query": query,
        ]
        if withSongsFilter {
            body["params"] = "EgWKAQIIAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"
        }
        guard let root = await postJSON(
            "https://music.youtube.com/youtubei/v1/search?prettyPrint=false",
            body: body,
            headers: ["User-Agent": Self.webUA, "Origin": "https://music.youtube.com"]
        ) else { return [] }

        var renderers: [JSON] = []
        collectRenderers(root, key: "musicResponsiveListItemRenderer", out: &renderers)
        return renderers.compactMap { item in
            let videoId = item["playlistItemData"]["videoId"].string
                ?? item["overlay"]["musicItemThumbnailOverlayRenderer"]["content"]["musicPlayButtonRenderer"]["playNavigationEndpoint"]["watchEndpoint"]["videoId"].string
            guard let videoId, !videoId.isEmpty else { return nil }
            let columns = item["flexColumns"].array
            guard let firstCol = columns.first else { return nil }
            let title = firstCol["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"].array
                .compactMap { $0["text"].string }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let subtitleRuns = columns.count > 1 ? columns[1]["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"].array : []
            let parts = subtitleRuns.compactMap { $0["text"].string?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "•" }
            let durationMs = Self.parseDurationMs(parts.last)
            let skipWords: Set<String> = ["трек", "song", "видео", "video"]
            let artist = parts.first { Self.parseDurationMs($0) == 0 && !skipWords.contains($0.lowercased()) } ?? ""
            return ExternalAudioCandidate(id: videoId, title: title, artist: artist, durationMs: durationMs, source: .youtubeMusic)
        }
    }

    private func resolveYouTubePlayer(_ candidate: ExternalAudioCandidate) async -> ExternalAudioHit? {
        let clients: [(client: [String: Any], ua: String)] = [
            (
                ["clientName": "IOS", "clientVersion": "20.10.4", "deviceModel": "iPhone16,2", "hl": "ru", "gl": "RU"],
                "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)"
            ),
            (
                ["clientName": "ANDROID_VR", "clientVersion": "1.60.19", "androidSdkVersion": 32, "hl": "ru", "gl": "RU"],
                "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
            ),
        ]
        for (clientObj, ua) in clients {
            let body: [String: Any] = [
                "context": ["client": clientObj],
                "videoId": candidate.id,
                "contentCheckOk": true,
                "racyOk": true,
            ]
            guard let response = await postJSON(
                "https://youtubei.googleapis.com/youtubei/v1/player?prettyPrint=false",
                body: body,
                headers: ["User-Agent": ua]
            ) else { continue }
            if let status = response["playabilityStatus"]["status"].string, status != "OK" { continue }
            let best = response["streamingData"]["adaptiveFormats"].array
                .filter {
                    let mime = $0["mimeType"].string ?? ""
                    return mime.hasPrefix("audio/mp4") && ($0["url"].string?.hasPrefix("https://") ?? false)
                }
                .sorted { ($0["bitrate"].int ?? 0) > ($1["bitrate"].int ?? 0) }
                .first
            if let urlStr = best?["url"].string, let url = URL(string: urlStr) {
                return ExternalAudioHit(
                    source: .youtubeMusic,
                    url: url,
                    headers: ["User-Agent": ua],
                    title: candidate.title,
                    artist: candidate.artist,
                    durationMs: candidate.durationMs,
                    fetchedAt: Date()
                )
            }
        }
        return nil
    }

    private func trySoundCloud(track: Track, query: String) async -> ExternalAudioHit? {
        guard var clientId = await soundCloudClientId(forceRefresh: false) else { return nil }
        var (status, search) = await getJSONWithStatus(
            "https://api-v2.soundcloud.com/search/tracks?q=\(encode(query))&client_id=\(clientId)&limit=10",
            headers: ["User-Agent": Self.webUA]
        )
        if status == 401 || status == 403 {
            guard let refreshed = await soundCloudClientId(forceRefresh: true) else { return nil }
            clientId = refreshed
            (_, search) = await getJSONWithStatus(
                "https://api-v2.soundcloud.com/search/tracks?q=\(encode(query))&client_id=\(clientId)&limit=10",
                headers: ["User-Agent": Self.webUA]
            )
        }
        guard let collection = search?["collection"].array, !collection.isEmpty else { return nil }
        let scored = collection.compactMap { item -> (ExternalAudioCandidate, Int)? in
            if item["policy"].string == "SNIP" { return nil }
            guard let id = item["id"].idText, let title = item["title"].string else { return nil }
            let artist = item["user"]["username"].string ?? ""
            let durationMs = max(0, item["duration"].int ?? 0)
            if track.durationMs > 60_000 && durationMs > 0 && durationMs < 40_000 { return nil }
            guard let progressive = item["media"]["transcodings"].array.first(where: {
                $0["format"]["protocol"].string == "progressive" && ($0["url"].string?.hasPrefix("https://") ?? false)
            })?["url"].string else { return nil }
            let candidate = ExternalAudioCandidate(id: id, title: title, artist: artist, durationMs: durationMs,
                                                   source: .soundCloud, streamURL: progressive)
            let score = Self.scoreCandidate(track: track, candidate: candidate)
            return score >= 0 ? (candidate, score) : nil
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)

        for candidate in scored.prefix(2) {
            guard let transcodingURL = candidate.streamURL else { continue }
            let sep = transcodingURL.contains("?") ? "&" : "?"
            guard let resolved = await getJSON("\(transcodingURL)\(sep)client_id=\(clientId)",
                                               headers: ["User-Agent": Self.webUA]),
                  let mp3Str = resolved["url"].string,
                  mp3Str.hasPrefix("https://"),
                  let mp3URL = URL(string: mp3Str) else { continue }
            return ExternalAudioHit(
                source: .soundCloud,
                url: mp3URL,
                headers: ["User-Agent": Self.webUA],
                title: candidate.title,
                artist: candidate.artist,
                durationMs: candidate.durationMs,
                fetchedAt: Date()
            )
        }
        return nil
    }

    private func soundCloudClientId(forceRefresh: Bool) async -> String? {
        let defaults = UserDefaults.standard
        if !forceRefresh,
           let cached = defaults.string(forKey: "scClientId"), !cached.isEmpty,
           Date().timeIntervalSince1970 - defaults.double(forKey: "scClientIdAt") < Self.scIdTTL {
            return cached
        }
        guard let html = await getText("https://soundcloud.com", headers: ["User-Agent": Self.webUA]) else { return nil }
        guard let scriptRegex = try? NSRegularExpression(pattern: #"https://a-v2\.sndcdn\.com/assets/[^"'\s]+\.js"#),
              let idRegex = try? NSRegularExpression(pattern: #"client_id\s*:\s*"([a-zA-Z0-9]{32})""#) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let scriptURLs = scriptRegex.matches(in: html, range: range).compactMap {
            Range($0.range, in: html).map { String(html[$0]) }
        }.reversed()
        for scriptURL in scriptURLs.prefix(6) {
            guard let js = await getText(scriptURL, headers: ["User-Agent": Self.webUA], maxBytes: 2 * 1024 * 1024) else { continue }
            let jsRange = NSRange(js.startIndex..<js.endIndex, in: js)
            if let match = idRegex.firstMatch(in: js, range: jsRange),
               let idRange = Range(match.range(at: 1), in: js) {
                let found = String(js[idRange])
                defaults.set(found, forKey: "scClientId")
                defaults.set(Date().timeIntervalSince1970, forKey: "scClientIdAt")
                return found
            }
        }
        return nil
    }

    private func collectRenderers(_ node: JSON, key: String, out: inout [JSON]) {
        if let dict = node.dict {
            if let found = dict[key] {
                out.append(JSON(found))
            }
            for (k, v) in dict where k != key {
                collectRenderers(JSON(v), key: key, out: &out)
            }
        } else if node.isArray {
            for item in node.array {
                collectRenderers(item, key: key, out: &out)
            }
        }
    }

    private func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
    }

    private func getText(_ urlString: String, headers: [String: String] = [:], maxBytes: Int = 512 * 1024) async -> String? {
        await getTextWithStatus(urlString, headers: headers, maxBytes: maxBytes).1
    }

    private func getTextWithStatus(_ urlString: String, headers: [String: String] = [:], maxBytes: Int = 512 * 1024) async -> (Int, String?) {
        guard urlString.hasPrefix("https://"), let url = URL(string: urlString) else { return (0, nil) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code), data.count <= maxBytes else { return (code, nil) }
            return (code, String(data: data, encoding: .utf8))
        } catch {
            return (0, nil)
        }
    }

    private func getJSON(_ urlString: String, headers: [String: String] = [:]) async -> JSON? {
        await getJSONWithStatus(urlString, headers: headers).1
    }

    private func getJSONWithStatus(_ urlString: String, headers: [String: String] = [:]) async -> (Int, JSON?) {
        let (code, text) = await getTextWithStatus(urlString, headers: headers)
        guard let data = text?.data(using: .utf8) else { return (code, nil) }
        let parsed = JSON.parse(data)
        return (code, parsed.exists ? parsed : nil)
    }

    private func postJSON(_ urlString: String, body: [String: Any], headers: [String: String] = [:]) async -> JSON? {
        guard urlString.hasPrefix("https://"),
              let url = URL(string: urlString),
              let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { return nil }
            let parsed = JSON.parse(data)
            return parsed.exists ? parsed : nil
        } catch {
            return nil
        }
    }
}
