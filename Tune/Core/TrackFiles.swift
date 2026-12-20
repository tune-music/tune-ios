import AVFoundation
import Foundation
import ImageIO
import UIKit

/// Откуда брать файл трека.
struct TrackSource {
    /// Ссылки по очереди: вторая — зеркало первой.
    var urls: [URL]
    var key: String?
    /// Файл надо сначала скачать: он зашифрован или сервер отдаёт его не как аудио.
    var needsFile: Bool
    var codec = "mp3"
    var version: TrackFiles.Version = .yandex
    var headers: [String: String] = [:]

    /// Тип содержимого для плеера: сервер Яндекса отдаёт поток как application/octet-stream,
    /// и без подсказки AVPlayer его не играет.
    var mime: String {
        switch codec {
        case "mp3": return "audio/mpeg"
        case "flac": return "audio/flac"
        case "aac", "he-aac": return "audio/aac"
        default: return "audio/mp4"
        }
    }
}

enum TrackFiles {
    enum Version: String, CaseIterable, Codable {
        case yandex, uncensored

        var title: String {
            switch self {
            case .yandex: return "Версия Яндекса"
            case .uncensored: return "Без цензуры"
            }
        }

        func cacheID(_ id: String, tag: String? = nil) -> String {
            if self == .uncensored, let tag, !tag.isEmpty {
                return "version-\(rawValue)-\(id)-\(tag)"
            }
            return "version-\(rawValue)-\(id)"
        }
    }

    /// Версия без цензуры из списка, иначе файл Яндекса.
    static func source(for track: Track, quality: String, version: Version? = nil) async throws -> TrackSource {
        if version != .yandex {
            let uncensored = Uncensor.shared.files(for: track.id)
            if !uncensored.isEmpty {
                return TrackSource(urls: uncensored, key: nil, needsFile: true, version: .uncensored)
            }
            if version == .uncensored { throw TuneError("Версия без цензуры недоступна") }
        }
        if TuneCatalogID.isSyntheticTrack(track.id) {
            throw TuneError("Аудиофайл трека недоступен")
        }
        do {
            let info = try await API.shared.fileInfo(track: track.id, quality: quality, transport: "raw")
            if let url = URL(string: info.url) {
                return TrackSource(urls: [url], key: info.key, needsFile: info.key != nil, codec: info.codec)
            }
        } catch let error as APIError where error.isNetwork {
            throw error
        } catch APIError.needLogin {
            throw APIError.needLogin
        } catch {
            // Обычный файл не дали — просим зашифрованный, как официальный клиент.
        }
        let info = try await API.shared.fileInfo(track: track.id, quality: quality, transport: "encraw")
        guard let url = URL(string: info.url) else { throw APIError.server("Яндекс не дал файл трека") }
        return TrackSource(urls: [url], key: info.key, needsFile: true, codec: info.codec)
    }

    static func versionFile(for track: Track, version: Version, quality: String) async throws -> URL {
        if version == .uncensored, let local = Uncensor.shared.localAudio(track.id) { return local }
        let tag = version == .uncensored ? Uncensor.shared.audioCacheTag(for: track.id) : nil
        let id = version.cacheID(track.id, tag: tag)
        if let file = existing(id: id, in: Storage.stream) { return file }
        if Settings.offlineMode { throw TuneError("Для этой версии нужно подключение к интернету") }
        let source = try await source(for: track, quality: quality, version: version)
        return try await download(id: id, from: source, to: Storage.stream)
    }

    /// Скачивает файл в папку и возвращает его путь: имя — номер трека, расширение — по содержимому.
    static func download(id: String, from source: TrackSource, to directory: URL, progress: @escaping (Double) -> Void = { _ in }) async throws -> URL {
        var last: Error = TuneError("Не удалось получить файл трека")
        for url in source.urls {
            do {
                if url.isFileURL {
                    try Task.checkCancellation()
                    let temporary = directory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    try FileManager.default.copyItem(at: url, to: temporary)
                    let target = directory.appendingPathComponent("\(id).\(url.pathExtension)")
                    remove(id: id, in: directory)
                    try FileManager.default.moveItem(at: temporary, to: target)
                    progress(1)
                    return target
                }
                var request = URLRequest(url: url)
                request.timeoutInterval = 60
                for (k, v) in source.headers {
                    request.setValue(v, forHTTPHeaderField: k)
                }
                // Скачивание «насовсем» идёт через фоновую сессию: оно продолжается и при
                // свёрнутом приложении. Файлы для немедленной игры качаются как раньше.
                let keeps = directory == Storage.tracks
                if keeps { request.allowsCellularAccess = !Settings.wifiOnly }
                let (temp, response) = try await fetch(request, background: keeps, progress: progress)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else {
                    try? FileManager.default.removeItem(at: temp)
                    throw TuneError("Сервер ответил \(status)")
                }
                var file = temp
                if let key = source.key {
                    let plain = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try AESCTR.decrypt(file: temp, to: plain, keyHex: key)
                    try? FileManager.default.removeItem(at: temp)
                    file = plain
                }
                guard let ext = format(of: file) else {
                    try? FileManager.default.removeItem(at: file)
                    throw TuneError("Файл трека не похож на аудио")
                }
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: file)
                    throw CancellationError()
                }
                remove(id: id, in: directory)
                let target = directory.appendingPathComponent("\(id).\(ext)")
                try FileManager.default.moveItem(at: file, to: target)
                return target
            } catch {
                last = error
                if Task.isCancelled { break }
            }
        }
        throw last
    }

    private static func fetch(_ request: URLRequest, background: Bool, progress: @escaping (Double) -> Void) async throws -> (URL, URLResponse) {
        if let url = request.url, HTTP11Client.isSoundCloudMediaHost(url) {
            let headers = request.allHTTPHeaderFields ?? [:]
            let (data, response) = try await HTTP11Client.downloadChunked(
                url: url,
                headers: headers,
                allowsCellular: request.allowsCellularAccess,
                progress: progress
            )
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try data.write(to: temp, options: .atomic)
            return (temp, response)
        }
        if request.url?.host?.lowercased() == "tune-sc-proxy.netlify.app" {
            var http1Req = request
            if http1Req.value(forHTTPHeaderField: "Accept") == nil {
                http1Req.setValue("*/*", forHTTPHeaderField: "Accept")
            }
            let (data, response) = try await HTTP11Client.send(http1Req, maxBytes: 48 * 1024 * 1024)
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try data.write(to: temp, options: .atomic)
            progress(1)
            return (temp, response)
        }
        if background {
            do {
                return try await BackgroundFetcher.shared.download(request, progress: progress)
            } catch {
                // Фоновая сессия не справилась — пробуем обычную, как раньше.
                if Task.isCancelled { throw error }
            }
        }
        let watcher = ProgressWatcher(progress)
        return try await URLSession.shared.download(for: request, delegate: watcher)
    }

    /// Уже скачанный файл трека в папке.
    static func existing(id: String, in directory: URL) -> URL? {
        for ext in ["mp3", "m4a", "flac", "aac", "wav", "aiff", "caf", "mp4"] {
            let url = directory.appendingPathComponent("\(id).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    static func remove(id: String, in directory: URL) {
        while let url = existing(id: id, in: directory) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                return
            }
        }
    }

    /// Формат по первым байтам: в списке FckCensor встречаются и m4a под видом mp3.
    static func format(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 12), head.count >= 12 else { return nil }
        let bytes = [UInt8](head)
        if bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 { return "flac" }
        if bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 { return "m4a" }
        if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 { return "mp3" }
        if bytes[0] == 0xFF, bytes[1] & 0xF6 == 0xF0 { return "aac" }
        if bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0 { return "mp3" }
        return nil
    }

    /// Держит кэш потока в пределах 400 МБ: старые файлы удаляются первыми.
    static func trimStreamCache(limit: Int64 = 400 << 20) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: Storage.stream, includingPropertiesForKeys: keys)) ?? []
        var items = files.map { url -> (URL, Int64, Date) in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, Int64(values?.fileSize ?? 0), values?.contentModificationDate ?? .distantPast)
        }
        var total = items.reduce(0) { $0 + $1.1 }
        items.sort { $0.2 < $1.2 }
        for item in items where total > limit {
            try? FileManager.default.removeItem(at: item.0)
            total -= item.1
        }
    }

    static func probeDurationMs(url: URL) async -> Int? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        if let duration = try? await asset.load(.duration) {
            let seconds = duration.seconds
            if seconds.isFinite && seconds > 0 {
                let ms = Int((seconds * 1000).rounded())
                if ms > 0 { return ms }
            }
        }
        return await Task.detached(priority: .utility) {
            guard let audio = try? AVAudioFile(forReading: url) else { return nil }
            let rate = audio.processingFormat.sampleRate
            guard rate > 0, audio.length > 0 else { return nil }
            let ms = Int((Double(audio.length) / rate * 1000).rounded())
            return ms > 0 ? ms : nil
        }.value
    }

    static func probeEmbeddedArtwork(url: URL, maxSide: Int = 800) async -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        for item in metadata where item.commonKey == .commonKeyArtwork {
            guard let raw = try? await item.load(.dataValue), !raw.isEmpty else { continue }
            guard let source = CGImageSourceCreateWithData(raw as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                continue
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
               let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.9) {
                return data
            }
        }
        return nil
    }
}

/// Ход загрузки: у async-загрузки его видно только через Progress задачи.
private final class ProgressWatcher: NSObject, URLSessionTaskDelegate {
    private let report: (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(_ report: @escaping (Double) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in
            report(progress.fractionCompleted)
        }
    }
}
