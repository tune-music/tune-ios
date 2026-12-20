import Combine
import CommonCrypto
import Foundation

enum ExternalAudioSource: String, Codable, Hashable, Sendable {
    case vk
    case mp3uk
    case hitmotop
    case lMusic
    case mp3pm
    case jioSaavn
    case soundCloud
    case audius
    case invidious

    var shortName: String {
        switch self {
        case .vk: return "VK"
        case .mp3uk: return "MP3uk"
        case .hitmotop: return "Hitmotop"
        case .lMusic: return "LMusic"
        case .mp3pm: return "MP3.pm"
        case .jioSaavn: return "JioSaavn"
        case .soundCloud: return "SoundCloud"
        case .audius: return "Audius"
        case .invidious: return "Invidious"
        }
    }

    var displayName: String {
        switch self {
        case .vk: return "ВКонтакте"
        case .mp3uk: return "MP3uk"
        case .hitmotop: return "Hitmotop"
        case .lMusic: return "LMusic"
        case .mp3pm: return "MP3.pm"
        case .jioSaavn: return "JioSaavn"
        case .soundCloud: return "SoundCloud"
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

struct StreamProbeResult: Sendable {
    let ok: Bool
    let supportsRange: Bool
}

struct SoundCloudTranscoding: Sendable {
    let url: String
    let isHls: Bool
    let priority: Int
}

struct ExternalAudioOption: Identifiable, Sendable {
    let candidate: ExternalAudioCandidate
    let score: Int
    var soundCloudTranscodings: [SoundCloudTranscoding] = []
    var soundCloudAuth: String? = nil

    var id: String { "\(candidate.source.rawValue):\(candidate.id)" }
}

struct HlsSegment: Sendable {
    let url: URL
    var keyURL: URL? = nil
    var iv: Data? = nil
    var sequence: Int64 = 0
}

private struct VkSessionRecord: Codable {
    var cookie: String
    var token: String
    var expiresSec: TimeInterval
    var userName: String
}

struct PinnedExternalRecord: Codable, Sendable {
    var source: ExternalAudioSource
    var url: String
    var title: String
    var artist: String
    var durationMs: Int
}

@MainActor
final class ExternalAudio: ObservableObject {
    static let shared = ExternalAudio()

    @Published private(set) var activeSources: [String: ExternalAudioSource] = [:]
    @Published private(set) var vkAccountName: String?

    private var positiveCache: [String: ExternalAudioHit] = [:]
    private var pinnedHits: [String: ExternalAudioHit] = [:]
    private var pinnedRecords: [String: PinnedExternalRecord] = [:]
    private var pinnedFiles: [String: URL] = [:]
    private var optionsCache: [String: (options: [ExternalAudioOption], fetchedAt: Date)] = [:]
    private var negativeCache: [String: Date] = [:]
    private var invidiousHosts: [String] = []
    private var invidiousHostsAt: Date = .distantPast
    private var vkSession: VkSessionRecord?
    private var vkRefreshTask: Task<String?, Never>?

    private static let vkAppID = "6287487"
    private static let vkApiVersion = "5.289"
    private static let vkHeaders: [String: String] = [
        "User-Agent": webUA,
        "Origin": "https://vk.ru",
        "Referer": "https://vk.ru/",
    ]
    private static let audioExtensions: Set<String> = ["mp3", "m4a", "flac", "aac", "wav", "aiff", "caf", "mp4"]
    private static let hitTTL: TimeInterval = 25 * 60
    private static let missTTL: TimeInterval = 60
    private static let scIdTTL: TimeInterval = 24 * 60 * 60
    private static let invidiousTTL: TimeInterval = 6 * 60 * 60
    private static let jioSaavnKey = "38346591"
    private static let scProxyBase = "https://tune-sc-proxy.netlify.app"
    private static let webUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
    private static let unwantedVariants = [
        "cover", "live", "karaoke", "instrumental", "remix", "slowed", "reverb",
        "sped up", "nightcore", "8d", "bass boosted", "кавер", "минус", "ремикс",
        "замедлен", "концерт",
    ]

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 28
        return URLSession(configuration: config)
    }()

    private init() {
        pinnedRecords = Storage.load("pinned_external.json", as: [String: PinnedExternalRecord].self) ?? [:]
        if let files = try? FileManager.default.contentsOfDirectory(at: Storage.pinned, includingPropertiesForKeys: nil) {
            for file in files where Self.audioExtensions.contains(file.pathExtension.lowercased()) {
                let id = file.deletingPathExtension().lastPathComponent
                if !id.isEmpty { pinnedFiles[id] = file }
            }
        }
        if let saved = Storage.load("vk_session.json", as: VkSessionRecord.self),
           !saved.cookie.isEmpty || !saved.token.isEmpty {
            vkSession = saved
            vkAccountName = saved.userName.isEmpty ? "Подключён" : saved.userName
        }
    }

    var hasVkSession: Bool {
        guard let s = vkSession else { return false }
        return !s.cookie.isEmpty || !s.token.isEmpty
    }

    func clearActive(_ trackID: String? = nil) {
        if let trackID {
            activeSources.removeValue(forKey: trackID)
        } else {
            activeSources.removeAll()
        }
    }

    func clearCache() {
        positiveCache.removeAll()
        pinnedHits.removeAll()
        optionsCache.removeAll()
        negativeCache.removeAll()
        activeSources.removeAll()
    }

    func connectVk(cookie: String) async -> Bool {
        guard let record = await exchangeVkWebToken(cookie: cookie) else { return false }
        saveVkSession(record)
        return true
    }

    func clearVkSession() {
        vkSession = nil
        vkAccountName = nil
        Storage.remove("vk_session.json")
        clearCache()
    }

    private func saveVkSession(_ record: VkSessionRecord) {
        vkSession = record
        let display = record.userName.isEmpty ? "Подключён" : record.userName
        vkAccountName = display
        Storage.save(record, "vk_session.json")
        let file = Storage.support.appendingPathComponent("vk_session.json")
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        optionsCache.removeAll()
        negativeCache.removeAll()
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

    func pinnedFileURL(_ trackID: String) -> URL? {
        pinnedFiles[trackID]
    }

    func pinnedRecord(_ trackID: String) -> PinnedExternalRecord? {
        pinnedRecords[trackID]
    }

    func hasPinnedVariant(_ trackID: String) -> Bool {
        pinnedFiles[trackID] != nil || pinnedRecords[trackID] != nil || pinnedHits[trackID] != nil
    }

    func savePinnedVariant(for track: Track, hit: ExternalAudioHit) async throws -> URL {
        let target: URL
        if hit.isHls {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).part")
            defer { try? FileManager.default.removeItem(at: temp) }
            try await downloadHlsAudio(m3u8URL: hit.url, headers: hit.headers, to: temp)
            guard let ext = TrackFiles.format(of: temp) else {
                throw APIError.server("Формат аудиофайла не поддерживается")
            }
            TrackFiles.remove(id: track.id, in: Storage.pinned)
            let dest = Storage.pinned.appendingPathComponent("\(track.id).\(ext)")
            try FileManager.default.moveItem(at: temp, to: dest)
            target = dest
        } else {
            let source = TrackSource(urls: [hit.url], key: nil, needsFile: true, headers: hit.headers)
            target = try await TrackFiles.download(id: track.id, from: source, to: Storage.pinned)
        }
        TrackFiles.remove(id: "ext-\(track.id)", in: Storage.stream)
        _ = await ImageLoader.shared.saveEmbeddedArtwork(trackId: track.id, from: target, alsoPinCover: track.cover)
        let probedDuration = hit.durationMs > 0 ? hit.durationMs : ((await TrackFiles.probeDurationMs(url: target)) ?? 0)
        pinnedFiles[track.id] = target
        pinnedRecords[track.id] = PinnedExternalRecord(
            source: hit.source,
            url: hit.url.absoluteString,
            title: hit.title,
            artist: hit.artist,
            durationMs: probedDuration
        )
        Storage.save(pinnedRecords, "pinned_external.json")
        pinHit(hit, for: track.id)
        return target
    }

    func clearPinnedVariant(_ trackID: String) {
        pinnedFiles.removeValue(forKey: trackID)
        TrackFiles.remove(id: trackID, in: Storage.pinned)
        TrackFiles.remove(id: "ext-\(trackID)", in: Storage.stream)
        if pinnedRecords.removeValue(forKey: trackID) != nil {
            Storage.save(pinnedRecords, "pinned_external.json")
        }
        clearPinnedHit(trackID)
    }

    func pinHit(_ hit: ExternalAudioHit, for trackID: String) {
        pinnedHits[trackID] = hit
        positiveCache[trackID] = hit
        negativeCache.removeValue(forKey: trackID)
        rememberSource(trackID, source: hit.source)
    }

    func clearPinnedHit(_ trackID: String) {
        pinnedHits.removeValue(forKey: trackID)
        positiveCache.removeValue(forKey: trackID)
        negativeCache.removeValue(forKey: trackID)
        clearActive(trackID)
    }

    func hasPinnedHit(_ trackID: String) -> Bool {
        pinnedHits[trackID] != nil
    }

    func activeHitURL(_ trackID: String) -> URL? {
        pinnedHits[trackID]?.url
            ?? pinnedRecords[trackID].flatMap { URL(string: $0.url) }
            ?? positiveCache[trackID]?.url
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

    nonisolated static func scoreLooseCandidate(track: Track, candidate: ExternalAudioCandidate) -> Int {
        let strict = scoreCandidate(track: track, candidate: candidate)
        if strict >= 0 { return strict }

        let baseTrackNorm = {
            let s = normalizeText(stripParens(track.fullTitle))
            return s.isEmpty ? normalizeText(track.fullTitle) : s
        }()
        let candTitleNorm = normalizeText(candidate.title)
        let candArtistNorm = normalizeText(candidate.artist)
        guard !baseTrackNorm.isEmpty, !candTitleNorm.isEmpty else { return -1 }

        let rawTokens = baseTrackNorm.split(separator: " ").map(String.init)
        let longTokens = rawTokens.filter { $0.count >= 2 }
        let titleTokens = longTokens.isEmpty ? rawTokens : longTokens
        guard !titleTokens.isEmpty else { return -1 }

        let candAll = " \(candTitleNorm) \(candArtistNorm) "
        let matchedTitle = titleTokens.filter { candAll.contains(" \($0) ") }.count
        guard matchedTitle > 0 else { return -1 }

        var score = (matchedTitle * 30) / titleTokens.count
        if " \(candTitleNorm) ".contains(" \(baseTrackNorm) ") { score += 12 }
        let artistMatch = track.artistList.map(\.name).contains { name in
            let norm = normalizeText(name)
            guard !norm.isEmpty else { return false }
            let raw = norm.split(separator: " ").map(String.init)
            let tokens = norm.count <= 2 ? raw : raw.filter { $0.count > 1 }
            let check = tokens.isEmpty ? raw : tokens
            return !check.isEmpty && (candAll.contains(" \(norm) ") || check.allSatisfy { candAll.contains(" \($0) ") })
        }
        if artistMatch { score += 15 }
        return min(max(score, 1), 58)
    }

    func resolve(_ track: Track, exclude: Set<ExternalAudioSource> = []) async -> ExternalAudioHit? {
        let now = Date()
        if let pinned = pinnedHits[track.id], !exclude.contains(pinned.source) {
            return pinned
        }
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
                pinnedHits.removeValue(forKey: track.id)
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
        case vk, mp3uk, hitmotop, lMusic, mp3pm, jioSaavn, soundCloud, audius, invidious

        var source: ExternalAudioSource {
            switch self {
            case .vk: return .vk
            case .mp3uk: return .mp3uk
            case .hitmotop: return .hitmotop
            case .lMusic: return .lMusic
            case .mp3pm: return .mp3pm
            case .jioSaavn: return .jioSaavn
            case .soundCloud: return .soundCloud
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
        var tier1List: [ResolveProvider] = [.mp3uk, .hitmotop, .lMusic, .mp3pm, .jioSaavn]
        if hasVkSession { tier1List.insert(.vk, at: 0) }
        if includeSoundCloud { tier1List.append(.soundCloud) }
        let tier1 = tier1List.filter { !exclude.contains($0.source) }
        if let hit = await raceProviders(tier1, track: track, query: query) {
            return hit
        }
        guard includeTier2 else { return nil }
        let tier2: [ResolveProvider] = [
            .audius, .invidious,
        ].filter { !exclude.contains($0.source) }
        return await raceProviders(tier2, track: track, query: query)
    }

    private func runProvider(_ provider: ResolveProvider, track: Track, query: String) async -> ExternalAudioHit? {
        switch provider {
        case .vk: return await tryVk(track: track, query: query)
        case .mp3uk: return await tryMp3Uk(track: track, query: query)
        case .hitmotop: return await tryHitmotop(track: track, query: query)
        case .lMusic: return await tryLMusic(track: track, query: query)
        case .mp3pm: return await tryMp3Pm(track: track, query: query)
        case .jioSaavn: return await tryJioSaavn(track: track, query: query)
        case .soundCloud: return await trySoundCloud(track: track, query: query)
        case .audius: return await tryAudius(track: track, query: query)
        case .invidious: return await tryInvidiousAuto(track: track, query: query)
        }
    }

    func cachedOptions(_ trackID: String) -> [ExternalAudioOption]? {
        guard let cached = optionsCache[trackID] else { return nil }
        if Date().timeIntervalSince(cached.fetchedAt) >= Self.hitTTL {
            optionsCache.removeValue(forKey: trackID)
            return nil
        }
        return cached.options
    }

    func searchAllOptions(_ track: Track, forceRefresh: Bool = false) async -> [ExternalAudioOption] {
        if !forceRefresh, let cached = cachedOptions(track.id) {
            return cached
        }
        let primaryArtist = track.artistList.first?.name ?? track.artists
        let rawQuery = "\(primaryArtist) \(track.fullTitle)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQuery.isEmpty else { return [] }
        let stripped = Self.stripParens(track.fullTitle)
        let searchQuery = (!stripped.isEmpty && stripped != track.fullTitle)
            ? "\(primaryArtist) \(stripped)".trimmingCharacters(in: .whitespacesAndNewlines)
            : rawQuery

        var providers: [ResolveProvider] = [.mp3uk, .hitmotop, .lMusic, .mp3pm, .jioSaavn, .soundCloud, .audius]
        if hasVkSession { providers.insert(.vk, at: 0) }
        let providerCount = providers.count

        enum SearchBatch: Sendable {
            case items([ExternalAudioOption])
            case timeout
            case cancelled
        }

        let collected = await withTaskGroup(of: SearchBatch.self) { group -> [ExternalAudioOption] in
            for provider in providers {
                group.addTask {
                    let opts = await self.fetchProviderOptions(provider, track: track, rawQuery: rawQuery, searchQuery: searchQuery)
                    return .items(opts)
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: 8_000_000_000)
                    return .timeout
                } catch {
                    return .cancelled
                }
            }
            var all: [ExternalAudioOption] = []
            var finished = 0
            for await batch in group {
                switch batch {
                case .items(let opts):
                    all.append(contentsOf: opts)
                    finished += 1
                    if finished >= providerCount {
                        group.cancelAll()
                        return all
                    }
                case .timeout, .cancelled:
                    group.cancelAll()
                    return all
                }
            }
            return all
        }

        let sorted = collected.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            let diffA = (track.durationMs > 0 && a.candidate.durationMs > 0) ? abs(track.durationMs - a.candidate.durationMs) : Int.max
            let diffB = (track.durationMs > 0 && b.candidate.durationMs > 0) ? abs(track.durationMs - b.candidate.durationMs) : Int.max
            return diffA < diffB
        }

        var seen: Set<String> = []
        var perSource: [ExternalAudioSource: Int] = [:]
        var result: [ExternalAudioOption] = []
        for opt in sorted {
            guard seen.insert(opt.id).inserted else { continue }
            let count = perSource[opt.candidate.source] ?? 0
            guard count < 8 else { continue }
            perSource[opt.candidate.source] = count + 1
            result.append(opt)
            if result.count >= 50 { break }
        }
        if !result.isEmpty && !Task.isCancelled {
            optionsCache[track.id] = (result, Date())
        }
        return result
    }

    private func fetchProviderOptions(
        _ provider: ResolveProvider,
        track: Track,
        rawQuery: String,
        searchQuery: String
    ) async -> [ExternalAudioOption] {
        switch provider {
        case .vk:
            var cands = await searchVkCandidates(query: rawQuery)
            if cands.isEmpty, searchQuery != rawQuery {
                cands = await searchVkCandidates(query: searchQuery)
            }
            return cands.compactMap { wrapLoose($0, track: track) }
        case .mp3uk:
            return await searchMp3UkCandidates(query: rawQuery).compactMap { wrapLoose($0, track: track) }
        case .hitmotop:
            return await searchHitmotopCandidates(query: rawQuery).compactMap { wrapLoose($0, track: track) }
        case .lMusic:
            return await searchLMusicCandidates(query: rawQuery).compactMap { wrapLoose($0, track: track) }
        case .mp3pm:
            return await searchMp3PmCandidates(query: rawQuery).compactMap { wrapLoose($0, track: track) }
        case .jioSaavn:
            return await searchJioSaavnCandidates(query: rawQuery).compactMap { wrapLoose($0, track: track) }
        case .audius:
            return await searchAudiusCandidates(query: rawQuery).compactMap { wrapLoose($0, track: track) }
        case .soundCloud:
            return await searchSoundCloudItems(query: searchQuery).compactMap { item in
                let score = Self.scoreLooseCandidate(track: track, candidate: item.candidate)
                guard score >= 0 else { return nil }
                return ExternalAudioOption(
                    candidate: item.candidate,
                    score: score,
                    soundCloudTranscodings: item.transcodings,
                    soundCloudAuth: item.trackAuth
                )
            }
        case .invidious:
            return []
        }
    }

    private func wrapLoose(_ candidate: ExternalAudioCandidate, track: Track) -> ExternalAudioOption? {
        let score = Self.scoreLooseCandidate(track: track, candidate: candidate)
        return score >= 0 ? ExternalAudioOption(candidate: candidate, score: score) : nil
    }

    func resolveOption(_ option: ExternalAudioOption) async -> ExternalAudioHit? {
        let cand = option.candidate
        switch cand.source {
        case .vk:
            return await resolveVkHit(cand)
        case .mp3uk, .hitmotop, .lMusic, .mp3pm, .audius:
            return await probeCandidateHit(cand)
        case .jioSaavn:
            return await resolveJioSaavnHit(cand)
        case .soundCloud:
            return await resolveSoundCloudItem(
                candidate: cand,
                transcodings: option.soundCloudTranscodings,
                trackAuth: option.soundCloudAuth
            )
        case .invidious:
            return nil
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

    nonisolated private static func parseHexIv(_ hex: String) -> Data? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 32 else { return nil }
        let padded = String(repeating: "0", count: 32 - clean.count) + clean
        var bytes = [UInt8]()
        bytes.reserveCapacity(16)
        var idx = padded.startIndex
        while idx < padded.endIndex {
            let next = padded.index(idx, offsetBy: 2)
            guard let value = UInt8(padded[idx..<next], radix: 16) else { return nil }
            bytes.append(value)
            idx = next
        }
        return Data(bytes)
    }

    nonisolated static func hlsSequenceIv(_ sequence: Int64) -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        var v = UInt64(bitPattern: sequence)
        for i in stride(from: 15, through: 8, by: -1) {
            bytes[i] = UInt8(v & 0xff)
            v >>= 8
        }
        return Data(bytes)
    }

    nonisolated static func decryptAes128Cbc(_ data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { return nil }
        guard !data.isEmpty else { return Data() }
        var outBytes = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        let outCapacity = outBytes.count
        var outMoved = 0
        let status = data.withUnsafeBytes { dataPtr in
            key.withUnsafeBytes { keyPtr in
                iv.withUnsafeBytes { ivPtr in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyPtr.baseAddress,
                        key.count,
                        ivPtr.baseAddress,
                        dataPtr.baseAddress,
                        data.count,
                        &outBytes,
                        outCapacity,
                        &outMoved
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(outBytes.prefix(outMoved))
    }

    nonisolated static func isMpegTsPacketStream(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard raw.count >= 188 else { return false }
            let bytes = raw.bindMemory(to: UInt8.self)
            return bytes[0] == 0x47 && (raw.count < 376 || bytes[188] == 0x47)
        }
    }

    nonisolated static func extractMpegTsAudio(_ data: Data, audioPid: inout Int) -> Data {
        var out = Data()
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var pos = 0
            while pos + 188 <= count {
                if bytes[pos] != 0x47 {
                    pos += 1
                    continue
                }
                let b1 = Int(bytes[pos + 1])
                let b2 = Int(bytes[pos + 2])
                let b3 = Int(bytes[pos + 3])
                let pusi = (b1 & 0x40) != 0
                let pid = ((b1 & 0x1f) << 8) | b2
                let afc = (b3 & 0x30) >> 4
                let packetEnd = pos + 188
                pos += 188
                if (afc & 1) == 0 { continue }
                var offset = pos - 188 + 4
                if (afc & 2) != 0 {
                    offset += 1 + Int(bytes[offset])
                }
                if offset >= packetEnd || pid == 0 || pid == 0x1fff { continue }
                if pusi, offset + 9 <= packetEnd,
                   bytes[offset] == 0, bytes[offset + 1] == 0, bytes[offset + 2] == 1 {
                    let streamId = Int(bytes[offset + 3])
                    if (0xc0...0xdf).contains(streamId) {
                        audioPid = pid
                        let pesHeaderLen = 9 + Int(bytes[offset + 8])
                        let payloadStart = offset + pesHeaderLen
                        if payloadStart < packetEnd {
                            out.append(bytes.baseAddress!.advanced(by: payloadStart), count: packetEnd - payloadStart)
                        }
                    }
                } else if !pusi, audioPid == pid {
                    out.append(bytes.baseAddress!.advanced(by: offset), count: packetEnd - offset)
                }
            }
        }
        return out
    }

    nonisolated static func parseHlsSegments(_ m3u8: String, baseURL: URL) -> [HlsSegment] {
        let lines = m3u8.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var segments: [HlsSegment] = []
        for line in lines where line.hasPrefix("#EXT-X-MAP") {
            let uriStr = firstMatch(#"URI="([^"]+)""#, in: line) ?? firstMatch(#"URI=([^,\s]+)"#, in: line)
            if let uriStr, let mapURL = resolveHttpsURL(uriStr, baseURL: baseURL) {
                segments.append(HlsSegment(url: mapURL))
            }
            break
        }
        var seq: Int64 = 0
        var currentKeyURL: URL?
        var currentIv: Data?
        for line in lines {
            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                let raw = line.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
                seq = Int64(raw.trimmingCharacters(in: .whitespaces)) ?? seq
                continue
            }
            if line.hasPrefix("#EXT-X-KEY") {
                let method = (firstMatch(#"METHOD=([A-Za-z0-9-]+)"#, in: line) ?? "NONE").uppercased()
                if method == "NONE" {
                    currentKeyURL = nil
                    currentIv = nil
                } else if method == "AES-128" {
                    guard let rawKeyURI = firstMatch(#"URI="([^"]+)""#, in: line),
                          let resolvedKey = resolveHttpsURL(rawKeyURI, baseURL: baseURL) else {
                        return []
                    }
                    currentKeyURL = resolvedKey
                    if let rawIv = firstMatch(#"IV=0[xX]([0-9a-fA-F]+)"#, in: line) {
                        guard let parsedIv = parseHexIv(rawIv) else { return [] }
                        currentIv = parsedIv
                    } else {
                        currentIv = nil
                    }
                } else {
                    return []
                }
                continue
            }
            if line.hasPrefix("#") { continue }
            if let segURL = resolveHttpsURL(line, baseURL: baseURL) {
                segments.append(HlsSegment(url: segURL, keyURL: currentKeyURL, iv: currentIv, sequence: seq))
                seq += 1
            }
        }
        return segments
    }

    nonisolated static func parseHlsStreamURLs(_ m3u8: String, baseURL: URL) -> [URL] {
        let lines = m3u8.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if lines.contains(where: { $0.hasPrefix("#EXT-X-KEY") && !$0.uppercased().contains("METHOD=NONE") }) {
            return []
        }
        return parseHlsSegments(m3u8, baseURL: baseURL).map(\.url)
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
        let segments = Self.parseHlsSegments(playlist, baseURL: m3u8URL)
        guard !segments.isEmpty else { throw APIError.server("Пустой аудиопоток") }

        var keys: [URL: Data] = [:]
        for seg in segments {
            guard let keyURL = seg.keyURL, keys[keyURL] == nil else { continue }
            guard let keyData = await getData(keyURL, headers: headers, maxBytes: 1024), keyData.count == 16 else {
                throw APIError.server("Не удалось загрузить ключ потока")
            }
            keys[keyURL] = keyData
        }

        if HTTP11Client.isSoundCloudMediaHost(m3u8URL) || segments.contains(where: { HTTP11Client.isSoundCloudMediaHost($0.url) }) {
            try await downloadSoundCloudHlsAudio(segments: segments, keys: keys, headers: headers, to: destination)
            return
        }

        let temp = Storage.stream.appendingPathComponent(".\(UUID().uuidString).part")
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: temp) }
        let handle = try FileHandle(forWritingTo: temp)
        defer { try? handle.close() }

        let keyMap = keys
        var audioPid = -1
        var offset = 0
        while offset < segments.count {
            let batchEnd = min(offset + 6, segments.count)
            let batch = Array(offset..<batchEnd)
            let chunks = try await withThrowingTaskGroup(of: (Int, Data).self) { group -> [(Int, Data)] in
                for idx in batch {
                    let seg = segments[idx]
                    let key = seg.keyURL.flatMap { keyMap[$0] }
                    group.addTask {
                        var req = URLRequest(url: seg.url)
                        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                        let (raw, response): (Data, URLResponse)
                        if seg.url.host?.lowercased() == "tune-sc-proxy.netlify.app" {
                            req.setValue("*/*", forHTTPHeaderField: "Accept")
                            req.timeoutInterval = 15
                            (raw, response) = try await HTTP11Client.send(req, maxBytes: 8 * 1024 * 1024)
                        } else {
                            (raw, response) = try await self.session.data(for: req)
                        }
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        guard (200..<300).contains(code) else {
                            throw APIError.server("Ошибка загрузки потока")
                        }
                        if let key {
                            let iv = seg.iv ?? Self.hlsSequenceIv(seg.sequence)
                            guard let plain = Self.decryptAes128Cbc(raw, key: key, iv: iv) else {
                                throw APIError.server("Не удалось расшифровать поток")
                            }
                            return (idx, plain)
                        }
                        return (idx, raw)
                    }
                }
                var collected: [(Int, Data)] = []
                collected.reserveCapacity(batch.count)
                for try await item in group {
                    collected.append(item)
                }
                return collected.sorted { $0.0 < $1.0 }
            }
            for (_, chunk) in chunks {
                if Self.isMpegTsPacketStream(chunk) {
                    let audio = Self.extractMpegTsAudio(chunk, audioPid: &audioPid)
                    if !audio.isEmpty { try handle.write(contentsOf: audio) }
                } else {
                    try handle.write(contentsOf: chunk)
                }
            }
            offset = batchEnd
        }
        try handle.close()
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temp, to: destination)
    }

    private func downloadSoundCloudHlsAudio(
        segments: [HlsSegment],
        keys: [URL: Data],
        headers: [String: String],
        to destination: URL
    ) async throws {
        let chunkSize = 12 * 1024
        let concurrency = 12
        var firstChunks = Array<Data>(repeating: Data(), count: segments.count)
        var totalSizes = Array<Int>(repeating: 0, count: segments.count)

        let phase1Limit = min(concurrency, segments.count)
        try await withThrowingTaskGroup(of: (Int, Data, Int).self) { group in
            var nextIdx = 0
            for _ in 0..<phase1Limit {
                let idx = nextIdx
                let segURL = segments[idx].url
                nextIdx += 1
                group.addTask {
                    let (data, resp) = try await HTTP11Client.sendRangeChunk(
                        segURL,
                        headers: headers,
                        start: 0,
                        end: chunkSize - 1
                    )
                    let total = resp.statusCode == 206
                        ? (HTTP11Client.parseContentRangeTotal(resp.value(forHTTPHeaderField: "Content-Range")) ?? data.count)
                        : data.count
                    return (idx, data, total)
                }
            }
            while let (idx, data, total) = try await group.next() {
                firstChunks[idx] = data
                totalSizes[idx] = total
                if nextIdx < segments.count {
                    let nIdx = nextIdx
                    let segURL = segments[nIdx].url
                    nextIdx += 1
                    group.addTask {
                        let (nextData, resp) = try await HTTP11Client.sendRangeChunk(
                            segURL,
                            headers: headers,
                            start: 0,
                            end: chunkSize - 1
                        )
                        let nextTotal = resp.statusCode == 206
                            ? (HTTP11Client.parseContentRangeTotal(resp.value(forHTTPHeaderField: "Content-Range")) ?? nextData.count)
                            : nextData.count
                        return (nIdx, nextData, nextTotal)
                    }
                }
            }
        }

        struct ChunkJob: Sendable {
            let segIdx: Int
            let start: Int
            let end: Int
        }
        var jobs: [ChunkJob] = []
        var segmentParts: [[(Int, Data)]] = firstChunks.map { [(0, $0)] }
        for idx in segments.indices {
            var offset = firstChunks[idx].count
            let total = totalSizes[idx]
            while offset < total {
                let end = min(offset + chunkSize - 1, total - 1)
                jobs.append(ChunkJob(segIdx: idx, start: offset, end: end))
                offset = end + 1
            }
        }

        if !jobs.isEmpty {
            let phase2Limit = min(concurrency, jobs.count)
            try await withThrowingTaskGroup(of: (Int, Int, Data).self) { group in
                var nextIdx = 0
                for _ in 0..<phase2Limit {
                    let job = jobs[nextIdx]
                    let segURL = segments[job.segIdx].url
                    nextIdx += 1
                    group.addTask {
                        let (chunk, _) = try await HTTP11Client.sendRangeChunk(
                            segURL,
                            headers: headers,
                            start: job.start,
                            end: job.end
                        )
                        return (job.segIdx, job.start, chunk)
                    }
                }
                while let (segIdx, start, chunk) = try await group.next() {
                    segmentParts[segIdx].append((start, chunk))
                    if nextIdx < jobs.count {
                        let job = jobs[nextIdx]
                        let segURL = segments[job.segIdx].url
                        nextIdx += 1
                        group.addTask {
                            let (nextChunk, _) = try await HTTP11Client.sendRangeChunk(
                                segURL,
                                headers: headers,
                                start: job.start,
                                end: job.end
                            )
                            return (job.segIdx, job.start, nextChunk)
                        }
                    }
                }
            }
        }

        let temp = Storage.stream.appendingPathComponent(".\(UUID().uuidString).part")
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: temp) }
        let handle = try FileHandle(forWritingTo: temp)
        defer { try? handle.close() }

        var audioPid = -1
        for idx in segments.indices {
            let seg = segments[idx]
            let sorted = segmentParts[idx].sorted { $0.0 < $1.0 }
            var raw = Data(capacity: max(firstChunks[idx].count, totalSizes[idx]))
            for (_, part) in sorted { raw.append(part) }
            let chunk: Data
            if let key = seg.keyURL.flatMap({ keys[$0] }) {
                let iv = seg.iv ?? Self.hlsSequenceIv(seg.sequence)
                guard let plain = Self.decryptAes128Cbc(raw, key: key, iv: iv) else {
                    throw APIError.server("Не удалось расшифровать поток")
                }
                chunk = plain
            } else {
                chunk = raw
            }
            if Self.isMpegTsPacketStream(chunk) {
                let audio = Self.extractMpegTsAudio(chunk, audioPid: &audioPid)
                if !audio.isEmpty { try handle.write(contentsOf: audio) }
            } else {
                try handle.write(contentsOf: chunk)
            }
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

    private func probeCandidateHit(_ candidate: ExternalAudioCandidate) async -> ExternalAudioHit? {
        guard let urlStr = candidate.streamURL, let url = URL(string: urlStr) else { return nil }
        let probe = await probeStream(url, headers: candidate.headers)
        guard probe.ok else { return nil }
        return ExternalAudioHit(
            source: candidate.source,
            url: url,
            headers: candidate.headers,
            title: candidate.title,
            artist: candidate.artist,
            durationMs: candidate.durationMs,
            isHls: false,
            supportsRange: probe.supportsRange,
            fetchedAt: Date()
        )
    }

    private func probeRankedCandidates(
        track: Track,
        candidates: [ExternalAudioCandidate]
    ) async -> ExternalAudioHit? {
        for candidate in rank(candidates, for: track).prefix(2) {
            if let hit = await probeCandidateHit(candidate) { return hit }
        }
        return nil
    }

    private func exchangeVkWebToken(cookie: String) async -> VkSessionRecord? {
        let clean = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let endpoints = [
            ("https://login.vk.ru/?act=web_token", "https://vk.ru", "https://vk.ru/"),
            ("https://login.vk.com/?act=web_token", "https://vk.com", "https://vk.com/"),
        ]
        var token: String?
        var expiresSec: TimeInterval = 0
        for (endpoint, origin, referer) in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.httpBody = "version=1&app_id=\(Self.vkAppID)".data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue(clean, forHTTPHeaderField: "Cookie")
            req.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
            req.setValue(origin, forHTTPHeaderField: "Origin")
            req.setValue(referer, forHTTPHeaderField: "Referer")
            guard let (data, response) = try? await session.data(for: req),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { continue }
            let json = JSON.parse(data)
            let dataObj = json["data"]
            if let parsedToken = dataObj["access_token"].string, !parsedToken.isEmpty {
                token = parsedToken
                expiresSec = dataObj["expires"].double ?? 0
                break
            }
        }
        guard let token else { return nil }
        var userName = ""
        if let userJSON = await callVkMethod("users.get", token: token, params: [:]),
           let user = userJSON["response"].array.first {
            let first = user["first_name"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let last = user["last_name"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            userName = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        }
        return VkSessionRecord(cookie: clean, token: token, expiresSec: expiresSec, userName: userName)
    }

    private func vkAccessToken(forceRefresh: Bool) async -> String? {
        guard let current = vkSession else { return nil }
        let nowSec = Date().timeIntervalSince1970
        if !forceRefresh, !current.token.isEmpty, current.expiresSec == 0 || nowSec < current.expiresSec - 300 {
            return current.token
        }
        if !forceRefresh, let inFlight = vkRefreshTask {
            return await inFlight.value
        }
        guard !current.cookie.isEmpty else { return nil }
        let cookie = current.cookie
        let task = Task<String?, Never> { @MainActor in
            guard let refreshed = await self.exchangeVkWebToken(cookie: cookie) else { return nil }
            self.saveVkSession(refreshed)
            return refreshed.token
        }
        vkRefreshTask = task
        let value = await task.value
        vkRefreshTask = nil
        return value
    }

    private func callVkMethod(_ method: String, token: String, params: [String: String]) async -> JSON? {
        guard let url = URL(string: "https://web.api.vk.ru/method/\(method)?v=\(Self.vkApiVersion)&client_id=\(Self.vkAppID)") else { return nil }
        var form: [String: String] = [
            "access_token": token,
            "v": Self.vkApiVersion,
            "client_id": Self.vkAppID,
            "lang": "ru",
        ]
        for (k, v) in params { form[k] = v }
        let bodyStr = form.map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = bodyStr.data(using: .utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        for (k, v) in Self.vkHeaders { req.setValue(v, forHTTPHeaderField: k) }
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        let parsed = JSON.parse(data)
        return parsed.exists ? parsed : nil
    }

    private func searchVkCandidates(query: String) async -> [ExternalAudioCandidate] {
        guard var token = await vkAccessToken(forceRefresh: false) else { return [] }
        guard var root = await callVkMethod("audio.search", token: token, params: ["q": query, "count": "25"]) else { return [] }
        if root["error"]["error_code"].int == 5 {
            guard let refreshed = await vkAccessToken(forceRefresh: true),
                  let retried = await callVkMethod("audio.search", token: refreshed, params: ["q": query, "count": "25"]) else { return [] }
            token = refreshed
            root = retried
        }
        _ = token
        return root["response"]["items"].array.compactMap { item in
            if (item["content_restricted"].int ?? 0) > 0 { return nil }
            guard let rawURL = item["url"].string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  rawURL.hasPrefix("https://"),
                  let title = item["title"].string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            let artist = item["artist"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let durationMs = max(0, (item["duration"].int ?? 0) * 1000)
            let ownerId = item["owner_id"].idText ?? ""
            let audioId = item["id"].idText ?? ""
            let id = (!ownerId.isEmpty && !audioId.isEmpty) ? "\(ownerId)_\(audioId)" : rawURL
            return ExternalAudioCandidate(
                id: id,
                title: title,
                artist: artist,
                durationMs: durationMs,
                source: .vk,
                streamURL: rawURL,
                headers: Self.vkHeaders,
                isHls: rawURL.lowercased().contains(".m3u8")
            )
        }
    }

    private func resolveVkHit(_ candidate: ExternalAudioCandidate) async -> ExternalAudioHit? {
        guard let urlStr = candidate.streamURL, let url = URL(string: urlStr) else { return nil }
        let headers = candidate.headers.isEmpty ? Self.vkHeaders : candidate.headers
        if candidate.isHls {
            guard let m3u8 = await getText(urlStr, headers: headers, maxBytes: 1024 * 1024),
                  let first = Self.parseHlsSegments(m3u8, baseURL: url).first else { return nil }
            if let keyURL = first.keyURL {
                guard let keyData = await getData(keyURL, headers: headers, maxBytes: 1024),
                      keyData.count == 16 else { return nil }
            }
            let probe = await probeStream(first.url, headers: headers)
            guard probe.ok else { return nil }
            return ExternalAudioHit(
                source: .vk,
                url: url,
                headers: headers,
                title: candidate.title,
                artist: candidate.artist,
                durationMs: candidate.durationMs,
                isHls: true,
                supportsRange: true,
                fetchedAt: Date()
            )
        }
        let probe = await probeStream(url, headers: headers)
        guard probe.ok else { return nil }
        return ExternalAudioHit(
            source: .vk,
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

    private func tryVk(track: Track, query: String) async -> ExternalAudioHit? {
        let candidates = await searchVkCandidates(query: query)
        for candidate in rank(candidates, for: track).prefix(2) {
            if let hit = await resolveVkHit(candidate) { return hit }
        }
        return nil
    }

    private func searchMp3UkCandidates(query: String) async -> [ExternalAudioCandidate] {
        let (_, html, finalURL) = await getTextWithFinalURL(
            "https://mp3uk.net/search?q=\(encodePlus(query))",
            headers: ["User-Agent": Self.webUA, "Accept-Language": "ru-RU,ru;q=0.9"],
            maxBytes: 1024 * 1024
        )
        guard let html, let baseURL = finalURL else { return [] }
        let headers = ["User-Agent": Self.webUA, "Referer": baseURL.absoluteString]
        return Self.parseMp3UkHtml(html, baseURL: baseURL).map {
            var copy = $0
            copy.headers = headers
            return copy
        }
    }

    private func tryMp3Uk(track: Track, query: String) async -> ExternalAudioHit? {
        await probeRankedCandidates(track: track, candidates: await searchMp3UkCandidates(query: query))
    }

    private func searchHitmotopCandidates(query: String) async -> [ExternalAudioCandidate] {
        guard let html = await getText(
            "https://rus.hitmotop.com/search?q=\(encodePlus(query))",
            headers: ["User-Agent": Self.webUA, "Accept-Language": "ru-RU,ru;q=0.9"],
            maxBytes: 1024 * 1024
        ) else { return [] }
        let headers = ["User-Agent": Self.webUA, "Referer": "https://rus.hitmotop.com/"]
        return Self.parseHitmotopHtml(html).map {
            var copy = $0
            copy.headers = headers
            return copy
        }
    }

    private func tryHitmotop(track: Track, query: String) async -> ExternalAudioHit? {
        await probeRankedCandidates(track: track, candidates: await searchHitmotopCandidates(query: query))
    }

    private func searchLMusicCandidates(query: String) async -> [ExternalAudioCandidate] {
        let headers = ["User-Agent": Self.webUA, "Referer": "https://lmusic.kz/"]
        guard let html = await getText(
            "https://lmusic.kz/search?q=\(encodePlus(query))",
            headers: ["User-Agent": Self.webUA, "Accept-Language": "ru-RU,ru;q=0.9"],
            maxBytes: 1024 * 1024
        ) else { return [] }
        return Self.parseLMusicHtml(html).map {
            var copy = $0
            copy.headers = headers
            return copy
        }
    }

    private func tryLMusic(track: Track, query: String) async -> ExternalAudioHit? {
        await probeRankedCandidates(track: track, candidates: await searchLMusicCandidates(query: query))
    }

    private func searchMp3PmCandidates(query: String) async -> [ExternalAudioCandidate] {
        let headers = ["User-Agent": Self.webUA, "Referer": "https://mp3.pm/"]
        guard let html = await getText(
            "https://mp3.pm/s/f/\(encodePlus(query.lowercased()))/",
            headers: ["User-Agent": Self.webUA, "Accept-Language": "ru-RU,ru;q=0.9"],
            maxBytes: 1024 * 1024
        ) else { return [] }
        return Self.parseMp3PmHtml(html).map {
            var copy = $0
            copy.headers = headers
            return copy
        }
    }

    private func tryMp3Pm(track: Track, query: String) async -> ExternalAudioHit? {
        await probeRankedCandidates(track: track, candidates: await searchMp3PmCandidates(query: query))
    }

    private func searchAudiusCandidates(query: String) async -> [ExternalAudioCandidate] {
        let headers = ["User-Agent": Self.webUA]
        guard let json = await getJSON(
            "https://api.audius.co/v1/tracks/search?query=\(encode(query))",
            headers: headers
        ), json.isObject else { return [] }
        return json["data"].array.compactMap { item in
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
                streamURL: "https://api.audius.co/v1/tracks/\(encode(id))/stream",
                headers: headers
            )
        }
    }

    private func tryAudius(track: Track, query: String) async -> ExternalAudioHit? {
        await probeRankedCandidates(track: track, candidates: await searchAudiusCandidates(query: query))
    }

    private func searchJioSaavnCandidates(query: String) async -> [ExternalAudioCandidate] {
        let headers = ["User-Agent": Self.webUA]
        guard let json = await getJSON(
            "https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&q=\(encode(query))&p=1&n=10",
            headers: headers
        ), json.isObject else { return [] }

        let results = json["results"].array
        guard !results.isEmpty else { return [] }
        return results.compactMap { item in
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
                                          source: .jioSaavn, streamURL: encrypted, headers: headers)
        }
    }

    private func resolveJioSaavnHit(_ candidate: ExternalAudioCandidate) async -> ExternalAudioHit? {
        guard let encrypted = candidate.streamURL,
              let rawURL = Self.decryptJioSaavnUrl(encrypted) else { return nil }
        let headers = candidate.headers.isEmpty ? ["User-Agent": Self.webUA] : candidate.headers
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
        return nil
    }

    private func tryJioSaavn(track: Track, query: String) async -> ExternalAudioHit? {
        let candidates = await searchJioSaavnCandidates(query: query)
        for candidate in rank(candidates, for: track).prefix(2) {
            if let hit = await resolveJioSaavnHit(candidate) { return hit }
        }
        return nil
    }

    private func scProxyHlsURL(base: String, streamURL: String) -> String {
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        return "\(trimmed)/sc/hls?url=\(encode(streamURL))"
    }

    private func scProxyMediaURL(base: String, mediaURL: String, rewrite: Bool) -> String {
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        return "\(trimmed)/sc/media?url=\(encode(mediaURL))\(rewrite ? "&rewrite=1" : "")"
    }

    private func searchSoundCloudItems(query: String) async -> [(candidate: ExternalAudioCandidate, transcodings: [SoundCloudTranscoding], trackAuth: String?)] {
        let headers = ["User-Agent": Self.webUA]
        var search = await getJSON(
            "\(Self.scProxyBase)/sc/search?q=\(encode(query))&limit=20&compact=1",
            headers: headers
        )
        if Task.isCancelled { return [] }
        if !(search?["collection"].isArray ?? false) {
            guard var clientId = await soundCloudClientId(forceRefresh: false) else { return [] }
            var status = 0
            (status, search) = await getJSONWithStatus(
                "https://api-v2.soundcloud.com/search/tracks?q=\(encode(query))&client_id=\(clientId)&limit=20",
                headers: headers
            )
            if status == 401 || status == 403 {
                guard let refreshed = await soundCloudClientId(forceRefresh: true) else { return [] }
                clientId = refreshed
                (_, search) = await getJSONWithStatus(
                    "https://api-v2.soundcloud.com/search/tracks?q=\(encode(query))&client_id=\(clientId)&limit=20",
                    headers: headers
                )
            }
        }
        guard let collection = search?["collection"].array, !collection.isEmpty else { return [] }
        return collection.compactMap { item in
            let policy = item["policy"].string ?? ""
            if policy == "SNIP" || policy == "BLOCK" { return nil }
            guard let id = item["id"].idText, let title = item["title"].string else { return nil }
            let artist = item["user"]["username"].string ?? ""
            let durationMs = max(0, item["duration"].int ?? 0)
            let transcodings = Self.selectSoundCloudTranscodings(item)
            guard let first = transcodings.first else { return nil }
            let candidate = ExternalAudioCandidate(id: id, title: title, artist: artist, durationMs: durationMs,
                                                   source: .soundCloud, streamURL: first.url, isHls: first.isHls)
            return (candidate, transcodings, item["track_authorization"].string)
        }
    }

    private func resolveSoundCloudItem(
        candidate: ExternalAudioCandidate,
        transcodings: [SoundCloudTranscoding],
        trackAuth: String?
    ) async -> ExternalAudioHit? {
        let headers = ["User-Agent": Self.webUA]
        let authQuery = (trackAuth.flatMap { $0.isEmpty ? nil : $0 }).map { "&auth=\(encode($0))" } ?? ""
        for transcoding in transcodings {
            let resolveURL = "\(Self.scProxyBase)/sc/resolve?url=\(encode(transcoding.url))\(authQuery)"
            guard let resolved = await getJSON(resolveURL, headers: headers),
                  let streamStr = resolved["url"].string,
                  streamStr.hasPrefix("https://"),
                  let streamURL = URL(string: streamStr) else { continue }

            if transcoding.isHls {
                if let m3u8 = await getText(streamStr, headers: headers, maxBytes: 1024 * 1024, timeout: 5),
                   let probeURL = Self.parseHlsStreamURLs(m3u8, baseURL: streamURL).first,
                   (await probeStream(probeURL, headers: headers)).ok {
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
                if transcoding.priority <= 3 {
                    guard let hlsURL = URL(string: scProxyHlsURL(base: Self.scProxyBase, streamURL: streamStr)) else { continue }
                    return ExternalAudioHit(
                        source: .soundCloud,
                        url: hlsURL,
                        headers: headers,
                        title: candidate.title,
                        artist: candidate.artist,
                        durationMs: candidate.durationMs,
                        isHls: false,
                        supportsRange: false,
                        fetchedAt: Date()
                    )
                } else {
                    let proxiedM3u8Str = scProxyMediaURL(base: Self.scProxyBase, mediaURL: streamStr, rewrite: true)
                    guard let proxiedM3u8URL = URL(string: proxiedM3u8Str),
                          let m3u8 = await getText(proxiedM3u8Str, headers: headers, maxBytes: 1024 * 1024),
                          let probeURL = Self.parseHlsStreamURLs(m3u8, baseURL: proxiedM3u8URL).first else { continue }
                    let probe = await probeStream(probeURL, headers: headers)
                    if probe.ok {
                        return ExternalAudioHit(
                            source: .soundCloud,
                            url: proxiedM3u8URL,
                            headers: headers,
                            title: candidate.title,
                            artist: candidate.artist,
                            durationMs: candidate.durationMs,
                            isHls: true,
                            supportsRange: true,
                            fetchedAt: Date()
                        )
                    }
                }
            } else {
                let directProbe = await probeStream(streamURL, headers: headers)
                if directProbe.ok {
                    return ExternalAudioHit(
                        source: .soundCloud,
                        url: streamURL,
                        headers: headers,
                        title: candidate.title,
                        artist: candidate.artist,
                        durationMs: candidate.durationMs,
                        isHls: false,
                        supportsRange: directProbe.supportsRange,
                        fetchedAt: Date()
                    )
                }
                guard let proxiedMediaURL = URL(string: scProxyMediaURL(base: Self.scProxyBase, mediaURL: streamStr, rewrite: false)) else { continue }
                return ExternalAudioHit(
                    source: .soundCloud,
                    url: proxiedMediaURL,
                    headers: headers,
                    title: candidate.title,
                    artist: candidate.artist,
                    durationMs: candidate.durationMs,
                    isHls: false,
                    supportsRange: true,
                    fetchedAt: Date()
                )
            }
        }

        guard let clientId = await soundCloudClientId(forceRefresh: false) else { return nil }
        let authSuffix = (trackAuth.map { !$0.isEmpty } == true) ? "&track_authorization=\(encode(trackAuth!))" : ""
        for transcoding in transcodings {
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
        let items = await searchSoundCloudItems(query: query)
        guard !items.isEmpty else { return nil }
        let scored = items.compactMap { entry -> (candidate: ExternalAudioCandidate, transcodings: [SoundCloudTranscoding], trackAuth: String?, score: Int)? in
            if track.durationMs > 60_000 && entry.candidate.durationMs > 0 && entry.candidate.durationMs < 40_000 { return nil }
            let score = Self.scoreCandidate(track: track, candidate: entry.candidate)
            return score >= 0 ? (entry.candidate, entry.transcodings, entry.trackAuth, score) : nil
        }
        .sorted { $0.score > $1.score }

        for entry in scored.prefix(3) {
            if let hit = await resolveSoundCloudItem(
                candidate: entry.candidate,
                transcodings: entry.transcodings,
                trackAuth: entry.trackAuth
            ) {
                return hit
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
        if Task.isCancelled { return nil }
        let defaults = UserDefaults.standard
        if !forceRefresh,
           let cached = defaults.string(forKey: "scClientId"), !cached.isEmpty,
           Date().timeIntervalSince1970 - defaults.double(forKey: "scClientIdAt") < Self.scIdTTL {
            return cached
        }
        guard let html = await getText("https://soundcloud.com", headers: ["User-Agent": Self.webUA], timeout: 4) else { return nil }
        if Task.isCancelled { return nil }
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
            if Task.isCancelled { return nil }
            guard let js = await getText(scriptURL, headers: ["User-Agent": Self.webUA], maxBytes: 8 * 1024 * 1024, timeout: 4) else { continue }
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

    private func encode(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: ":#[]@!$&'()*+,;=/\\?")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private func encodePlus(_ text: String) -> String {
        encode(text).replacingOccurrences(of: "%20", with: "+")
    }

    private func getData(_ url: URL, headers: [String: String] = [:], maxBytes: Int = 64 * 1024) async -> Data? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response): (Data, URLResponse)
            if url.host?.lowercased() == "tune-sc-proxy.netlify.app" {
                req.setValue("*/*", forHTTPHeaderField: "Accept")
                req.timeoutInterval = 15
                (data, response) = try await HTTP11Client.send(req, maxBytes: maxBytes)
            } else {
                (data, response) = try await session.data(for: req)
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code), data.count <= maxBytes else { return nil }
            return data
        } catch {
            return nil
        }
    }

    private func getText(_ urlString: String, headers: [String: String] = [:], maxBytes: Int = 512 * 1024, timeout: TimeInterval? = nil) async -> String? {
        await getTextWithStatus(urlString, headers: headers, maxBytes: maxBytes, timeout: timeout).1
    }

    private func getTextWithStatus(_ urlString: String, headers: [String: String] = [:], maxBytes: Int = 512 * 1024, timeout: TimeInterval? = nil) async -> (Int, String?) {
        let (code, text, _) = await getTextWithFinalURL(urlString, headers: headers, maxBytes: maxBytes, timeout: timeout)
        return (code, text)
    }

    private func getTextWithFinalURL(_ urlString: String, headers: [String: String] = [:], maxBytes: Int = 512 * 1024, timeout: TimeInterval? = nil) async -> (Int, String?, URL?) {
        guard urlString.hasPrefix("https://"), let url = URL(string: urlString) else { return (0, nil, nil) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        if let timeout { req.timeoutInterval = timeout }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response): (Data, URLResponse)
            if url.host?.lowercased() == "tune-sc-proxy.netlify.app" || HTTP11Client.isSoundCloudMediaHost(url) {
                req.setValue("*/*", forHTTPHeaderField: "Accept")
                req.timeoutInterval = timeout ?? 15
                (data, response) = try await HTTP11Client.send(req, maxBytes: maxBytes)
            } else {
                (data, response) = try await session.data(for: req)
            }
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
}
