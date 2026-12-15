import Combine
import CommonCrypto
import Foundation

enum ExternalAudioSource: String, Codable, Hashable, Sendable {
    case mp3uk
    case hitmotop
    case lMusic
    case mp3pm
    case jioSaavn
    case soundCloud
    case youtubeMusic
    case audius
    case invidious

    var shortName: String {
        switch self {
        case .mp3uk: return "MP3uk"
        case .hitmotop: return "Hitmotop"
        case .lMusic: return "LMusic"
        case .mp3pm: return "MP3.pm"
        case .jioSaavn: return "JioSaavn"
        case .soundCloud: return "SoundCloud"
        case .youtubeMusic: return "YT Music"
        case .audius: return "Audius"
        case .invidious: return "Invidious"
        }
    }

    var displayName: String {
        switch self {
        case .mp3uk: return "MP3uk"
        case .hitmotop: return "Hitmotop"
        case .lMusic: return "LMusic"
        case .mp3pm: return "MP3.pm"
        case .jioSaavn: return "JioSaavn"
        case .soundCloud: return "SoundCloud"
        case .youtubeMusic: return "YouTube Music"
        case .audius: return "Audius"
        case .invidious: return "Invidious"
        }
    }
}

struct ExternalAudioCandidate: Sendable {
    let id: String
    let title: String
    let artist: String
    let durationMs: Int
    let source: ExternalAudioSource
    var streamURL: String? = nil
    var headers: [String: String] = [:]
    var isHls: Bool = false
}

struct ExternalAudioHit: Sendable {
    let source: ExternalAudioSource
    let url: URL
    let headers: [String: String]
    let title: String
    let artist: String
    let durationMs: Int
    let isHls: Bool
    let supportsRange: Bool
    let fetchedAt: Date
}

struct StreamProbeResult {
    let ok: Bool
    let supportsRange: Bool
}

struct SoundCloudTranscoding {
    let url: String
    let isHls: Bool
    let priority: Int
}

@MainActor
final class ExternalAudio: ObservableObject {
    static let shared = ExternalAudio()

    @Published private(set) var activeSources: [String: ExternalAudioSource] = [:]

    private var positiveCache: [String: ExternalAudioHit] = [:]
    private var negativeCache: [String: Date] = [:]
    private var invidiousHosts: [String] = []
    private var invidiousHostsAt: Date = .distantPast
    private var scClientIdTask: Task<String?, Never>?

    private static let hitTTL: TimeInterval = 25 * 60
    private static let missTTL: TimeInterval = 60
    private static let scIdTTL: TimeInterval = 24 * 60 * 60
    private static let invidiousTTL: TimeInterval = 6 * 60 * 60
    private static let jioSaavnKey = "38346591"
    private static let webUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
    private static let unwantedVariants = [
        "cover", "live", "karaoke", "instrumental", "remix", "slowed", "reverb",
        "sped up", "nightcore", "8d", "bass boosted", "кавер", "минус", "ремикс",
        "замедлен", "концерт",
    ]

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 16
        config.timeoutIntervalForResource = 28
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

    func setActive(_ trackID: String, source: ExternalAudioSource) {
        activeSources[trackID] = source
    }

    func rememberSource(_ trackID: String, source: ExternalAudioSource) {
        UserDefaults.standard.set(source.rawValue, forKey: "extSrc:\(trackID)")
        activeSources[trackID] = source
    }

    func savedSource(_ trackID: String) -> ExternalAudioSource? {
        guard let raw = UserDefaults.standard.string(forKey: "extSrc:\(trackID)") else { return nil }
        return ExternalAudioSource(rawValue: raw)
    }

    @discardableResult
    func restoreSource(_ trackID: String) -> ExternalAudioSource? {
        guard let source = savedSource(trackID) else { return nil }
        activeSources[trackID] = source
        return source
    }

    nonisolated static func unescapeHtml(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        guard let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9a-fA-F]+);"#) else {
            return result
        }
        let matches = regex.matches(in: result, range: NSRange(result.startIndex..<result.endIndex, in: result))
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let codeRange = Range(match.range(at: 1), in: result) else { continue }
            let raw = String(result[codeRange])
            let code: UInt32?
            if raw.lowercased().hasPrefix("x") {
                code = UInt32(raw.dropFirst(), radix: 16)
            } else {
                code = UInt32(raw, radix: 10)
            }
            if let code, let scalar = UnicodeScalar(code) {
                result.replaceSubrange(fullRange, with: String(scalar))
            }
        }
        return result
    }

    nonisolated static func normalizeText(_ text: String) -> String {
        let lowered = text.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "ё", with: "е")
        let mapped = lowered.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    nonisolated static func stripParens(_ text: String) -> String {
        let pattern = "\\s*[(\\[]([^)\\]]*)[)\\]]"
        let stripped = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        return stripped.split(separator: " ").joined(separator: " ")
    }

    nonisolated static func parseDurationMs(_ text: String?) -> Int {
        guard let text else { return 0 }
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 || parts.count == 3 else { return 0 }
        let seconds = parts.reduce(0) { $0 * 60 + $1 }
        return max(0, seconds * 1000)
    }

    nonisolated private static func firstMatch(_ pattern: String, in text: String, group: Int = 1) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              group < match.numberOfRanges,
              let r = Range(match.range(at: group), in: text) else { return nil }
        return String(text[r])
    }

    nonisolated static func parseLMusicHtml(_ html: String) -> [ExternalAudioCandidate] {
        let chunks = html.components(separatedBy: "class=\"c-card-mp3 ")
        guard chunks.count > 1 else { return [] }
        return chunks.dropFirst().compactMap { block in
            guard let id = firstMatch(#"data-mp3_id="([^"]+)""#, in: block), !id.isEmpty else { return nil }
            let rawTitle = firstMatch(#"data-song_name="([^"]*)""#, in: block) ?? ""
            let title = unescapeHtml(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let rawArtist = firstMatch(#"data-artist_name="([^"]*)""#, in: block) ?? ""
            let artist = unescapeHtml(rawArtist).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawSrc = (firstMatch(#"data-src_url="([^"]*)""#, in: block) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let url: String
            if rawSrc.hasPrefix("https://") {
                url = rawSrc
            } else if rawSrc.hasPrefix("/") {
                url = "https://lmusic.kz\(rawSrc)"
            } else {
                url = "https://lmusic.kz/api/stream/\(id)"
            }
            let durationMs = parseDurationMs(firstMatch(#"c-card-mp3__duration[^>]*>\s*([0-9:]+)\s*<"#, in: block))
            return ExternalAudioCandidate(id: id, title: title, artist: artist, durationMs: durationMs, source: .lMusic, streamURL: url)
        }
    }

    nonisolated static func parseMp3PmHtml(_ html: String) -> [ExternalAudioCandidate] {
        guard let itemRegex = try? NSRegularExpression(pattern: #"<li class="cplayer-sound-item"[\s\S]*?</li>"#) else {
            return []
        }
        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        return itemRegex.matches(in: html, range: fullRange).compactMap { match in
            guard let r = Range(match.range, in: html) else { return nil }
            let item = String(html[r])
            guard let id = firstMatch(#"data-sound-id="([^"]+)""#, in: item), !id.isEmpty,
                  let rawURL = firstMatch(#"data-sound-url="([^"]+)""#, in: item) else { return nil }
            let url = unescapeHtml(rawURL).trimmingCharacters(in: .whitespacesAndNewlines)
            guard url.hasPrefix("https://") else { return nil }
            let rawTitle = firstMatch(#"cplayer-data-sound-title[^>]*>([^<]*)<"#, in: item) ?? ""
            let title = unescapeHtml(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let rawArtist = firstMatch(#"cplayer-data-sound-author[^>]*>([^<]*)<"#, in: item) ?? ""
            let artist = unescapeHtml(rawArtist).trimmingCharacters(in: .whitespacesAndNewlines)
            let durationMs = parseDurationMs(firstMatch(#"cplayer-data-sound-time[^>]*>([^<]*)<"#, in: item))
            return ExternalAudioCandidate(id: id, title: title, artist: artist, durationMs: durationMs, source: .mp3pm, streamURL: url)
        }
    }

    nonisolated static func parseMp3UkHtml(_ html: String, baseURL: URL) -> [ExternalAudioCandidate] {
        let chunks = html.components(separatedBy: "class=\"track-item ")
        guard chunks.count > 1 else { return [] }
        return chunks.dropFirst().compactMap { block in
            guard let rawTrack = firstMatch(#"data-track="([^"]+)""#, in: block) else { return nil }
            let cleanTrack = unescapeHtml(rawTrack).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTrack.isEmpty, let streamURL = resolveHttpsURL(cleanTrack, baseURL: baseURL) else { return nil }
            let rawTitle = firstMatch(#"data-title="([^"]*)""#, in: block) ?? ""
            let title = unescapeHtml(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let artist = unescapeHtml(firstMatch(#"data-artist="([^"]*)""#, in: block) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let durationMs = parseDurationMs(firstMatch(#"track-time[^>]*>\s*([0-9:]+)\s*<"#, in: block))
            return ExternalAudioCandidate(
                id: cleanTrack,
                title: title,
                artist: artist,
                durationMs: durationMs,
                source: .mp3uk,
                streamURL: streamURL.absoluteString
            )
        }
    }

    nonisolated static func parseHitmotopHtml(_ html: String) -> [ExternalAudioCandidate] {
        let chunks = html.components(separatedBy: "class=\"tracks__item")
        guard chunks.count > 1, let hitBase = URL(string: "https://rus.hitmotop.com/") else { return [] }
        return chunks.dropFirst().compactMap { block in
            guard let rawMeta = firstMatch(#"data-musmeta='([^']+)'"#, in: block)
                ?? firstMatch(#"data-musmeta="([^"]+)""#, in: block),
                  let metaData = unescapeHtml(rawMeta).data(using: .utf8) else { return nil }
            let json = JSON.parse(metaData)
            guard json.isObject else { return nil }
            let rawURL = (json["url"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let streamURL = resolveHttpsURL(rawURL, baseURL: hitBase) else { return nil }
            let rawTitle = json["title"].string ?? ""
            let title = unescapeHtml(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let artist = unescapeHtml(json["artist"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let id = json["id"].idText.flatMap { $0.isEmpty ? nil : $0 } ?? streamURL.absoluteString
            let durationMs = parseDurationMs(firstMatch(#"track__fulltime[^>]*>\s*([0-9:]+)\s*<"#, in: block))
            return ExternalAudioCandidate(
                id: id,
                title: title,
                artist: artist,
                durationMs: durationMs,
                source: .hitmotop,
                streamURL: streamURL.absoluteString
            )
        }
    }

    nonisolated static func decryptJioSaavnUrl(_ encrypted: String) -> String? {
        let clean = encrypted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let inputData = Data(base64Encoded: clean),
              let keyData = jioSaavnKey.data(using: .utf8) else { return nil }
        var outBytes = [UInt8](repeating: 0, count: inputData.count + kCCBlockSizeDES)
        var outMoved = 0
        let status = inputData.withUnsafeBytes { inputPtr in
            keyData.withUnsafeBytes { keyPtr in
                CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmDES),
                    CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                    keyPtr.baseAddress,
                    keyData.count,
                    nil,
                    inputPtr.baseAddress,
                    inputData.count,
                    &outBytes,
                    outBytes.count,
                    &outMoved
                )
            }
        }
        guard status == kCCSuccess,
              let decoded = String(bytes: outBytes.prefix(outMoved), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        let httpsUrl = decoded.hasPrefix("http://") ? "https://" + decoded.dropFirst("http://".count) : decoded
        return httpsUrl.hasPrefix("https://") ? httpsUrl : nil
    }

    nonisolated static func scoreCandidate(track: Track, candidate: ExternalAudioCandidate) -> Int {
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

    func resolve(_ track: Track, exclude: Set<ExternalAudioSource> = []) async -> ExternalAudioHit? {
        let now = Date()
        if let cached = positiveCache[track.id],
           now.timeIntervalSince(cached.fetchedAt) < Self.hitTTL,
           !exclude.contains(cached.source) {
            return cached
        }
        if exclude.isEmpty, let missedAt = negativeCache[track.id], now.timeIntervalSince(missedAt) < Self.missTTL {
            clearActive(track.id)
            return nil
        }

        let primaryArtist = track.artistList.first?.name ?? track.artists
        let query = "\(primaryArtist) \(track.fullTitle)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        var hit = await resolveQuery(track, query: query, exclude: exclude, includeTier2: true, includeSoundCloud: true)
        if hit == nil {
            let stripped = Self.stripParens(track.fullTitle)
            if !stripped.isEmpty && stripped != track.fullTitle {
                let fallbackQuery = "\(primaryArtist) \(stripped)".trimmingCharacters(in: .whitespacesAndNewlines)
                if !fallbackQuery.isEmpty && fallbackQuery != query {
                    hit = await resolveQuery(track, query: fallbackQuery, exclude: exclude, includeTier2: false, includeSoundCloud: false)
                }
            }
        }
        if hit == nil {
            let folded = query.precomposedStringWithCanonicalMapping
                .replacingOccurrences(of: "ё", with: "е")
                .replacingOccurrences(of: "Ё", with: "Е")
            if folded != query && !folded.isEmpty {
                hit = await resolveQuery(track, query: folded, exclude: exclude, includeTier2: false, includeSoundCloud: false)
            }
        }

        if let hit {
            positiveCache[track.id] = hit
            negativeCache.removeValue(forKey: track.id)
        } else if exclude.isEmpty {
            positiveCache.removeValue(forKey: track.id)
            negativeCache[track.id] = now
            clearActive(track.id)
        }
        return hit
    }

    func resolveAndDownload<T>(_ track: Track, download: (ExternalAudioHit) async throws -> T) async throws -> (ExternalAudioHit, T) {
        var failed: Set<ExternalAudioSource> = []
        var lastError: Error?
        for _ in 0..<3 {
            guard let hit = await resolve(track, exclude: failed) else { break }
            do {
                let result = try await download(hit)
                rememberSource(track.id, source: hit.source)
                return (hit, result)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                failed.insert(hit.source)
                positiveCache.removeValue(forKey: track.id)
                clearActive(track.id)
                lastError = error
            }
        }
        if failed.isEmpty {
            throw APIError.server("Трек не найден в других сервисах")
        }
        negativeCache[track.id] = Date()
        clearActive(track.id)
        throw lastError ?? APIError.server("Трек не найден в других сервисах")
    }

    private enum ResolveProvider: Sendable {
        case mp3uk, hitmotop, lMusic, mp3pm, jioSaavn, soundCloud, youtubeMusic, audius, invidious

        var source: ExternalAudioSource {
            switch self {
            case .mp3uk: return .mp3uk
            case .hitmotop: return .hitmotop
            case .lMusic: return .lMusic
            case .mp3pm: return .mp3pm
            case .jioSaavn: return .jioSaavn
            case .soundCloud: return .soundCloud
            case .youtubeMusic: return .youtubeMusic
            case .audius: return .audius
            case .invidious: return .invidious
            }
        }
    }

    private func resolveQuery(
        _ track: Track,
        query: String,
        exclude: Set<ExternalAudioSource>,
        includeTier2: Bool,
        includeSoundCloud: Bool
    ) async -> ExternalAudioHit? {
        let tier1: [ResolveProvider] = [
            .mp3uk, .hitmotop, .lMusic, .mp3pm, .jioSaavn, .soundCloud,
        ].filter { provider in
            (includeSoundCloud || provider != .soundCloud) && !exclude.contains(provider.source)
        }
        if let hit = await raceProviders(tier1, track: track, query: query) {
            return hit
        }
        guard includeTier2 else { return nil }
        let tier2: [ResolveProvider] = [
            .audius, .youtubeMusic, .invidious,
        ].filter { !exclude.contains($0.source) }
        return await raceProviders(tier2, track: track, query: query)
    }

    private func runProvider(_ provider: ResolveProvider, track: Track, query: String) async -> ExternalAudioHit? {
        switch provider {
        case .mp3uk: return await tryMp3Uk(track: track, query: query)
        case .hitmotop: return await tryHitmotop(track: track, query: query)
        case .lMusic: return await tryLMusic(track: track, query: query)
        case .mp3pm: return await tryMp3Pm(track: track, query: query)
        case .jioSaavn: return await tryJioSaavn(track: track, query: query)
        case .soundCloud: return await trySoundCloud(track: track, query: query)
        case .youtubeMusic: return await tryYouTubeMusic(track: track, query: query)
        case .audius: return await tryAudius(track: track, query: query)
        case .invidious: return await tryInvidiousAuto(track: track, query: query)
        }
    }

    private func raceProviders(_ providers: [ResolveProvider], track: Track, query: String) async -> ExternalAudioHit? {
        guard !providers.isEmpty else { return nil }
        return await withTaskGroup(of: ExternalAudioHit?.self) { group -> ExternalAudioHit? in
            for provider in providers {
                group.addTask { await self.runProvider(provider, track: track, query: query) }
            }
            for await result in group {
                if let hit = result {
                    group.cancelAll()
                    return hit
                }
            }
            return nil
        }
    }

    nonisolated static func resolveHttpsURL(_ raw: String, baseURL: URL) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url: URL?
        if trimmed.hasPrefix("https://") {
            url = URL(string: trimmed)
        } else {
            url = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL
        }
        guard let url, url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    nonisolated static func parseHlsStreamURLs(_ m3u8: String, baseURL: URL) -> [URL] {
        let lines = m3u8.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if lines.contains(where: { $0.hasPrefix("#EXT-X-KEY") && !$0.uppercased().contains("METHOD=NONE") }) {
            return []
        }
        var urls: [URL] = []
        for line in lines where line.hasPrefix("#EXT-X-MAP") {
            let uriStr = firstMatch(#"URI="([^"]+)""#, in: line) ?? firstMatch(#"URI=([^,\s]+)"#, in: line)
            if let uriStr, let mapURL = resolveHttpsURL(uriStr, baseURL: baseURL) {
                urls.append(mapURL)
            }
            break
        }
        for line in lines where !line.hasPrefix("#") {
            if let segURL = resolveHttpsURL(line, baseURL: baseURL) {
                urls.append(segURL)
            }
        }
        return urls
    }

    nonisolated static func selectSoundCloudTranscodings(_ item: JSON) -> [SoundCloudTranscoding] {
        item["media"]["transcodings"].array.compactMap { entry in
            if entry["snipped"].bool == true { return nil }
            guard let url = entry["url"].string, url.hasPrefix("https://") else { return nil }
            let proto = entry["format"]["protocol"].string ?? ""
            let mime = (entry["format"]["mime_type"].string ?? "").lowercased()
            let quality = (entry["quality"].string ?? "").lowercased()
            let priority: Int
            let isHls: Bool
            if proto == "progressive", mime.contains("audio/mpeg") || mime.contains("audio/mp4") {
                priority = 0
                isHls = false
            } else if proto == "hls", mime.hasPrefix("audio/mpeg"), !mime.contains("mpegurl") {
                priority = 1
                isHls = true
            } else if proto == "hls", mime.contains("audio/mp4"), quality == "sq" {
                priority = 2
                isHls = true
            } else if proto == "hls", mime.contains("audio/mp4") {
                priority = 3
                isHls = true
            } else if proto == "hls", mime.contains("audio/mpegurl") {
                priority = 4
                isHls = true
            } else {
                return nil
            }
            return SoundCloudTranscoding(url: url, isHls: isHls, priority: priority)
        }.sorted { $0.priority < $1.priority }
    }

    func downloadHlsAudio(m3u8URL: URL, headers: [String: String], to destination: URL) async throws {
        guard let playlist = await getText(m3u8URL.absoluteString, headers: headers, maxBytes: 1024 * 1024) else {
            throw APIError.server("Не удалось загрузить поток")
        }
        let segments = Self.parseHlsStreamURLs(playlist, baseURL: m3u8URL)
        guard !segments.isEmpty else { throw APIError.server("Пустой аудиопоток") }

        let temp = Storage.stream.appendingPathComponent(".\(UUID().uuidString).part")
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: temp) }
        let handle = try FileHandle(forWritingTo: temp)
        defer { try? handle.close() }

        var offset = 0
        while offset < segments.count {
            let batchEnd = min(offset + 6, segments.count)
            let batch = Array(offset..<batchEnd)
            let chunks = try await withThrowingTaskGroup(of: (Int, Data).self) { group -> [(Int, Data)] in
                for idx in batch {
                    let segmentURL = segments[idx]
                    group.addTask {
                        var req = URLRequest(url: segmentURL)
                        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                        let (data, response) = try await self.session.data(for: req)
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        guard (200..<300).contains(code) else {
                            throw APIError.server("Ошибка загрузки потока")
                        }
                        return (idx, data)
                    }
                }
                var collected: [(Int, Data)] = []
                collected.reserveCapacity(batch.count)
                for try await item in group {
                    collected.append(item)
                }
                return collected.sorted { $0.0 < $1.0 }
            }
            for (_, data) in chunks {
                try handle.write(contentsOf: data)
            }
            offset = batchEnd
        }
        try handle.close()
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temp, to: destination)
    }

    private func probeStream(_ url: URL, headers: [String: String], requireFullGet: Bool = false) async -> StreamProbeResult {
        guard url.scheme?.lowercased() == "https" else {
            return StreamProbeResult(ok: false, supportsRange: false)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        if !requireFullGet {
            req.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (bytes, response) = try await session.bytes(for: req)
            bytes.task.cancel()
            guard let http = response as? HTTPURLResponse else {
                return StreamProbeResult(ok: false, supportsRange: false)
            }
            let code = http.statusCode
            guard code == 200 || code == 206 else {
                return StreamProbeResult(ok: false, supportsRange: false)
            }
            let rawType = http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType ?? ""
            let ct = rawType.lowercased().split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if ct.hasPrefix("text/") || ct == "application/json" || ct == "application/xml" {
                return StreamProbeResult(ok: false, supportsRange: false)
            }
            let ok = ct.isEmpty || ct.hasPrefix("audio/") || ct == "video/mp4" ||
                ct == "application/octet-stream" || ct == "binary/octet-stream"
            let supportsRange = requireFullGet ? true : (code == 206)
            return StreamProbeResult(ok: ok, supportsRange: supportsRange)
        } catch {
            return StreamProbeResult(ok: false, supportsRange: false)
        }
    }

    private func rank(_ candidates: [ExternalAudioCandidate], for track: Track) -> [ExternalAudioCandidate] {
        candidates.compactMap { cand -> (ExternalAudioCandidate, Int)? in
            let score = Self.scoreCandidate(track: track, candidate: cand)
            return score >= 0 ? (cand, score) : nil
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    private func probeRankedCandidates(
        track: Track,
        candidates: [ExternalAudioCandidate],
        headers: [String: String],
        source: ExternalAudioSource
    ) async -> ExternalAudioHit? {
        for candidate in rank(candidates, for: track).prefix(2) {
            guard let urlStr = candidate.streamURL, let url = URL(string: urlStr) else { continue }
            let probe = await probeStream(url, headers: headers)
            if probe.ok {
                return ExternalAudioHit(
                    source: source,
                    url: url,
                    headers: headers,
                    title: candidate.title,
                    artist: candidate.artist,
                    durationMs: candidate.durationMs,
                    isHls: false,
                    supportsRange: probe.supportsRange,
                    fetchedAt: Date()
                )
            }
        }
        return nil
    }

    private func tryMp3Uk(track: Track, query: String) async -> ExternalAudioHit? {
        let (_, html, finalURL) = await getTextWithFinalURL(
            "https://mp3uk.net/search?q=\(encodePlus(query))",
            headers: ["User-Agent": Self.webUA, "Accept-Language": "ru-RU,ru;q=0.9"],
            maxBytes: 1024 * 1024
        )
        guard let html, let baseURL = finalURL else { return nil }
        let candidates = Self.parseMp3UkHtml(html, baseURL: baseURL)
        let headers = ["User-Agent": Self.webUA, "Referer": baseURL.absoluteString]
        return await probeRankedCandidates(track: track, candidates: candidates, headers: headers, source: .mp3uk)
    }

    private func tryHitmotop(track: Track, query: String) async -> ExternalAudioHit? {
        guard let html = await getText(
            "https://rus.hitmotop.com/search?q=\(encodePlus(query))",
            headers: ["User-Agent": Self.webUA, "Accept-Language": "ru-RU,ru;q=0.9"],
            maxBytes: 1024 * 1024
        ) else { return nil }
        let candidates = Self.parseHitmotopHtml(html)
        let headers = ["User-Agent": Self.webUA, "Referer": "https://rus.hitmotop.com/"]
        return await probeRankedCandidates(track: track, candidates: candidates, headers: headers, source: .hitmotop)
    }

    private func tryLMusic(track: Track, query: String) async -> ExternalAudioHit? {
        let headers = ["User-Agent": Self.webUA, "Referer": "https://lmusic.kz/"]
        guard let html = await getText(
            "https://lmusic.kz/search?q=\(encodePlus(query))",
            headers: ["User-Agent": Self.webUA, "Accept-Language": "ru-RU,ru;q=0.9"],
            maxBytes: 1024 * 1024
        ) else { return nil }
        let candidates = Self.parseLMusicHtml(html)
        return await probeRankedCandidates(track: track, candidates: candidates, headers: headers, source: .lMusic)
    }

    private func tryMp3Pm(track: Track, query: String) async -> ExternalAudioHit? {
        let headers = ["User-Agent": Self.webUA, "Referer": "https://mp3.pm/"]
        guard let html = await getText(
            "https://mp3.pm/s/f/\(encodePlus(query.lowercased()))/",
            headers: ["User-Agent": Self.webUA, "Accept-Language": "ru-RU,ru;q=0.9"],
            maxBytes: 1024 * 1024
        ) else { return nil }
        let candidates = Self.parseMp3PmHtml(html)
        return await probeRankedCandidates(track: track, candidates: candidates, headers: headers, source: .mp3pm)
    }

    private func tryAudius(track: Track, query: String) async -> ExternalAudioHit? {
        let headers = ["User-Agent": Self.webUA]
        guard let json = await getJSON(
            "https://api.audius.co/v1/tracks/search?query=\(encode(query))",
            headers: headers
        ), json.isObject else { return nil }
        let candidates: [ExternalAudioCandidate] = json["data"].array.compactMap { item in
            guard let id = item["id"].idText, !id.isEmpty,
                  let title = item["title"].string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            let name = item["user"]["name"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let handle = item["user"]["handle"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let artist = name.isEmpty ? handle : name
            let durationMs = max(0, (item["duration"].int ?? 0) * 1000)
            return ExternalAudioCandidate(
                id: id,
                title: title,
                artist: artist,
                durationMs: durationMs,
                source: .audius,
                streamURL: "https://api.audius.co/v1/tracks/\(encode(id))/stream"
            )
        }
        return await probeRankedCandidates(track: track, candidates: candidates, headers: headers, source: .audius)
    }

    private func tryJioSaavn(track: Track, query: String) async -> ExternalAudioHit? {
        let headers = ["User-Agent": Self.webUA]
        guard let json = await getJSON(
            "https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&q=\(encode(query))&p=1&n=10",
            headers: headers
        ), json.isObject else { return nil }

        let results = json["results"].array
        guard !results.isEmpty else { return nil }
        let candidates: [ExternalAudioCandidate] = results.compactMap { item in
            guard let id = item["id"].idText,
                  let rawTitle = item["title"].string else { return nil }
            let title = Self.unescapeHtml(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let info = item["more_info"]
            let primary = info["artistMap"]["primary_artists"].array
                .compactMap { $0["name"].string.map { Self.unescapeHtml($0).trimmingCharacters(in: .whitespacesAndNewlines) } }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            let subtitle = item["subtitle"].string.map { Self.unescapeHtml($0) } ?? ""
            let artist = primary.isEmpty ? subtitle : primary
            let durSec = Int(info["duration"].string ?? "") ?? info["duration"].int ?? 0
            let durationMs = max(0, durSec * 1000)
            guard let encrypted = info["encrypted_media_url"].string, !encrypted.isEmpty else { return nil }
            return ExternalAudioCandidate(id: id, title: title, artist: artist, durationMs: durationMs,
                                          source: .jioSaavn, streamURL: encrypted)
        }

        for candidate in rank(candidates, for: track).prefix(2) {
            guard let encrypted = candidate.streamURL,
                  let rawURL = Self.decryptJioSaavnUrl(encrypted) else { continue }
            var variants: [String] = []
            for candidateStr in [
                rawURL.replacingOccurrences(of: "_96.mp4", with: "_320.mp4"),
                rawURL.replacingOccurrences(of: "_96.mp4", with: "_160.mp4"),
                rawURL,
            ] {
                if !variants.contains(candidateStr) { variants.append(candidateStr) }
            }
            for urlStr in variants {
                guard let url = URL(string: urlStr) else { continue }
                let probe = await probeStream(url, headers: headers)
                if probe.ok {
                    return ExternalAudioHit(
                        source: .jioSaavn,
                        url: url,
                        headers: headers,
                        title: candidate.title,
                        artist: candidate.artist,
                        durationMs: candidate.durationMs,
                        isHls: false,
                        supportsRange: probe.supportsRange,
                        fetchedAt: Date()
                    )
                }
            }
        }
        return nil
    }

    private func trySoundCloud(track: Track, query: String) async -> ExternalAudioHit? {
        if let hit = await trySoundCloudQuery(track: track, query: query) {
            return hit
        }
        let stripped = Self.stripParens(track.fullTitle)
        if !stripped.isEmpty && stripped != track.fullTitle {
            let primaryArtist = track.artistList.first?.name ?? track.artists
            let fallbackQuery = "\(primaryArtist) \(stripped)".trimmingCharacters(in: .whitespacesAndNewlines)
            if !fallbackQuery.isEmpty && fallbackQuery != query {
                return await trySoundCloudQuery(track: track, query: fallbackQuery)
            }
        }
        return nil
    }

    private func trySoundCloudQuery(track: Track, query: String) async -> ExternalAudioHit? {
        guard var clientId = await soundCloudClientId(forceRefresh: false) else { return nil }
        let headers = ["User-Agent": Self.webUA]
        var (status, search) = await getJSONWithStatus(
            "https://api-v2.soundcloud.com/search/tracks?q=\(encode(query))&client_id=\(clientId)&limit=20",
            headers: headers
        )
        if status == 401 || status == 403 {
            guard let refreshed = await soundCloudClientId(forceRefresh: true) else { return nil }
            clientId = refreshed
            (_, search) = await getJSONWithStatus(
                "https://api-v2.soundcloud.com/search/tracks?q=\(encode(query))&client_id=\(clientId)&limit=20",
                headers: headers
            )
        }
        guard let collection = search?["collection"].array, !collection.isEmpty else { return nil }
        let scored = collection.compactMap { item -> (candidate: ExternalAudioCandidate, transcodings: [SoundCloudTranscoding], trackAuth: String?, score: Int)? in
            if item["policy"].string == "SNIP" { return nil }
            guard let id = item["id"].idText, let title = item["title"].string else { return nil }
            let artist = item["user"]["username"].string ?? ""
            let durationMs = max(0, item["duration"].int ?? 0)
            if track.durationMs > 60_000 && durationMs > 0 && durationMs < 40_000 { return nil }
            let transcodings = Self.selectSoundCloudTranscodings(item)
            guard let first = transcodings.first else { return nil }
            let candidate = ExternalAudioCandidate(id: id, title: title, artist: artist, durationMs: durationMs,
                                                   source: .soundCloud, streamURL: first.url, isHls: first.isHls)
            let score = Self.scoreCandidate(track: track, candidate: candidate)
            return score >= 0 ? (candidate, transcodings, item["track_authorization"].string, score) : nil
        }
        .sorted { $0.score > $1.score }

        for entry in scored.prefix(3) {
            let candidate = entry.candidate
            let authSuffix: String
            if let auth = entry.trackAuth, !auth.isEmpty {
                authSuffix = "&track_authorization=\(encode(auth))"
            } else {
                authSuffix = ""
            }
            for transcoding in entry.transcodings {
                let sep = transcoding.url.contains("?") ? "&" : "?"
                guard let resolved = await getJSON("\(transcoding.url)\(sep)client_id=\(clientId)\(authSuffix)", headers: headers),
                      let streamStr = resolved["url"].string,
                      streamStr.hasPrefix("https://"),
                      let streamURL = URL(string: streamStr) else { continue }

                if transcoding.isHls {
                    guard let m3u8 = await getText(streamStr, headers: headers, maxBytes: 1024 * 1024),
                          let probeURL = Self.parseHlsStreamURLs(m3u8, baseURL: streamURL).first else { continue }
                    let probe = await probeStream(probeURL, headers: headers)
                    if probe.ok {
                        return ExternalAudioHit(
                            source: .soundCloud,
                            url: streamURL,
                            headers: headers,
                            title: candidate.title,
                            artist: candidate.artist,
                            durationMs: candidate.durationMs,
                            isHls: true,
                            supportsRange: true,
                            fetchedAt: Date()
                        )
                    }
                } else {
                    let probe = await probeStream(streamURL, headers: headers)
                    if probe.ok {
                        return ExternalAudioHit(
                            source: .soundCloud,
                            url: streamURL,
                            headers: headers,
                            title: candidate.title,
                            artist: candidate.artist,
                            durationMs: candidate.durationMs,
                            isHls: false,
                            supportsRange: probe.supportsRange,
                            fetchedAt: Date()
                        )
                    }
                }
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
            let skipWords: Set<String> = ["трек", "песня", "сингл", "альбом", "song", "single", "album", "видео", "video"]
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
                let headers = ["User-Agent": ua]
                let probe = await probeStream(url, headers: headers, requireFullGet: true)
                if probe.ok {
                    return ExternalAudioHit(
                        source: .youtubeMusic,
                        url: url,
                        headers: headers,
                        title: candidate.title,
                        artist: candidate.artist,
                        durationMs: candidate.durationMs,
                        isHls: false,
                        supportsRange: probe.supportsRange,
                        fetchedAt: Date()
                    )
                }
            }
        }
        return nil
    }

    private func tryInvidiousAuto(track: Track, query: String) async -> ExternalAudioHit? {
        let headers = ["User-Agent": Self.webUA]
        for mirror in await publicInvidiousInstances().prefix(3) {
            guard let search = await getJSON("\(mirror)/api/v1/search?q=\(encode(query))&type=video"), search.isArray else { continue }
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
                        return mime.hasPrefix("audio/mp4") && ($0["url"].string?.hasPrefix("https://") ?? false)
                    }
                    .sorted { a, b in
                        let aRate = Int(a["bitrate"].string ?? "") ?? a["bitrate"].int ?? 0
                        let bRate = Int(b["bitrate"].string ?? "") ?? b["bitrate"].int ?? 0
                        return aRate > bRate
                    }
                    .first
                if let urlStr = best?["url"].string, let url = URL(string: urlStr) {
                    let probe = await probeStream(url, headers: headers)
                    if probe.ok {
                        return ExternalAudioHit(
                            source: .invidious,
                            url: url,
                            headers: headers,
                            title: candidate.title,
                            artist: candidate.artist,
                            durationMs: candidate.durationMs,
                            isHls: false,
                            supportsRange: probe.supportsRange,
                            fetchedAt: Date()
                        )
                    }
                }
            }
        }
        return nil
    }

    private func publicInvidiousInstances() async -> [String] {
        let now = Date()
        if !invidiousHosts.isEmpty && now.timeIntervalSince(invidiousHostsAt) < Self.invidiousTTL {
            return invidiousHosts
        }
        guard let list = await getJSON("https://api.invidious.io/instances.json"), list.isArray else {
            return invidiousHosts
        }
        let found: [String] = list.array.compactMap { pair in
            let domain = pair[0].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let info = pair[1]
            guard !domain.isEmpty, info["type"].string == "https", info["api"].bool == true else { return nil }
            return "https://\(domain)"
        }
        if !found.isEmpty {
            invidiousHosts = found
            invidiousHostsAt = now
        }
        return found
    }

    private func soundCloudClientId(forceRefresh: Bool) async -> String? {
        let defaults = UserDefaults.standard
        if !forceRefresh,
           let cached = defaults.string(forKey: "scClientId"), !cached.isEmpty,
           Date().timeIntervalSince1970 - defaults.double(forKey: "scClientIdAt") < Self.scIdTTL {
            return cached
        }
        if !forceRefresh, let inFlight = scClientIdTask {
            return await inFlight.value
        }
        let task = Task<String?, Never> { @MainActor in
            guard let html = await self.getText("https://soundcloud.com", headers: ["User-Agent": Self.webUA]) else { return nil }
            guard let scriptRegex = try? NSRegularExpression(pattern: #"https://a-v2\.sndcdn\.com/assets/[^"'\s]+\.js"#),
                  let idRegex = try? NSRegularExpression(pattern: #"client_id\s*:\s*"([a-zA-Z0-9]{32})""#),
                  let queryIdRegex = try? NSRegularExpression(pattern: #"client_id=([a-zA-Z0-9]{32})"#) else {
                return nil
            }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            let scriptURLs = scriptRegex.matches(in: html, range: range).compactMap {
                Range($0.range, in: html).map { String(html[$0]) }
            }.reversed()
            for scriptURL in scriptURLs.prefix(12) {
                guard let js = await self.getText(scriptURL, headers: ["User-Agent": Self.webUA], maxBytes: 8 * 1024 * 1024) else { continue }
                let jsRange = NSRange(js.startIndex..<js.endIndex, in: js)
                let match = idRegex.firstMatch(in: js, range: jsRange) ?? queryIdRegex.firstMatch(in: js, range: jsRange)
                if let match, let idRange = Range(match.range(at: 1), in: js) {
                    let found = String(js[idRange])
                    defaults.set(found, forKey: "scClientId")
                    defaults.set(Date().timeIntervalSince1970, forKey: "scClientIdAt")
                    return found
                }
            }
            return nil
        }
        scClientIdTask = task
        let value = await task.value
        scClientIdTask = nil
        return value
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
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: ":#[]@!$&'()*+,;=/\\?")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private func encodePlus(_ text: String) -> String {
        encode(text).replacingOccurrences(of: "%20", with: "+")
    }

    private func getText(_ urlString: String, headers: [String: String] = [:], maxBytes: Int = 512 * 1024) async -> String? {
        await getTextWithStatus(urlString, headers: headers, maxBytes: maxBytes).1
    }

    private func getTextWithStatus(_ urlString: String, headers: [String: String] = [:], maxBytes: Int = 512 * 1024) async -> (Int, String?) {
        let (code, text, _) = await getTextWithFinalURL(urlString, headers: headers, maxBytes: maxBytes)
        return (code, text)
    }

    private func getTextWithFinalURL(_ urlString: String, headers: [String: String] = [:], maxBytes: Int = 512 * 1024) async -> (Int, String?, URL?) {
        guard urlString.hasPrefix("https://"), let url = URL(string: urlString) else { return (0, nil, nil) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let finalURL = response.url ?? url
            guard (200..<300).contains(code), data.count <= maxBytes else { return (code, nil, finalURL) }
            return (code, String(data: data, encoding: .utf8), finalURL)
        } catch {
            return (0, nil, nil)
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
