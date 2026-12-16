import ImageIO
import SwiftUI
import UIKit

/// Обложки: память → диск → сеть. Картинка ужимается до нужного размера не в главном
/// потоке, поэтому списки листаются без рывков.
final class ImageLoader {
    static let shared = ImageLoader()

    private let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 1200
        cache.totalCostLimit = 160 << 20
        return cache
    }()
    private let inflight = Inflight()
    private let tones = NSCache<NSString, UIColor>()
    private let http: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    /// Сторона картинки у Яндекса под нужный размер в точках.
    static func side(for points: CGFloat) -> Int {
        let pixels = points * 3
        if pixels <= 220 { return 200 }
        if pixels <= 480 { return 400 }
        return 800
    }

    private func key(_ uri: String, _ side: Int) -> String { "\(side)|\(uri)" }

    func cached(_ uri: String?, side: Int) -> UIImage? {
        guard let uri, !uri.isEmpty else { return nil }
        return memory.object(forKey: key(uri, side) as NSString)
    }

    func load(_ uri: String?, side: Int) async -> UIImage? {
        guard let uri, !uri.isEmpty else { return nil }
        let name = key(uri, side)
        if let image = memory.object(forKey: name as NSString) { return image }
        let image = await inflight.run(name) { [self] in await fetch(uri, side) }
        if let image {
            memory.setObject(image, forKey: name as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        }
        return image
    }

    /// Приглушённый цвет обложки: фон плеера и шапки альбома.
    func cachedTone(_ uri: String?) -> Color? {
        guard let uri, let color = tones.object(forKey: uri as NSString) else { return nil }
        return Color(color)
    }

    func tone(_ uri: String?) async -> Color? {
        guard let uri, !uri.isEmpty else { return nil }
        if let color = tones.object(forKey: uri as NSString) { return Color(color) }
        guard let image = await load(uri, side: 200), let color = Self.average(image) else { return nil }
        tones.setObject(color, forKey: uri as NSString)
        return Color(color)
    }

    /// Средний цвет картинки, приведённый к спокойной тёмной гамме.
    private static func average(_ image: UIImage) -> UIColor? {
        guard let source = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        let raw = UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard raw.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return raw }
        return UIColor(hue: hue, saturation: min(saturation * 1.15, 0.7), brightness: min(max(brightness, 0.3), 0.46), alpha: 1)
    }

    static func embeddedURI(for trackId: String) -> String {
        "tune-embedded:\(trackId)"
    }

    private func pinned(_ uri: String) -> URL {
        Storage.covers.appendingPathComponent(Storage.hash(uri))
    }

    private func embeddedURL(_ trackId: String) -> URL {
        Storage.covers.appendingPathComponent("emb-\(Storage.hash(trackId)).jpg")
    }

    private func downloadData(from url: URL) async -> (Data?, Int?) {
        for attempt in 0..<2 {
            do {
                let (data, response) = try await http.data(from: url)
                let status = (response as? HTTPURLResponse)?.statusCode
                if let status, (200..<300).contains(status) {
                    return (data, status)
                }
                if attempt == 0, let status, status == 429 || status >= 500 {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    continue
                }
                return (nil, status)
            } catch {
                if attempt == 0, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    continue
                }
                return (nil, nil)
            }
        }
        return (nil, nil)
    }

    private func fetch(_ uri: String, _ side: Int) async -> UIImage? {
        if uri.hasPrefix("tune-override:") {
            let name = String(uri.dropFirst("tune-override:".count))
            guard let url = MetadataOverrides.file(name), let data = try? Data(contentsOf: url) else { return nil }
            return Self.decode(data, side: side)
        }
        if uri.hasPrefix("tune-embedded:") {
            let trackId = String(uri.dropFirst("tune-embedded:".count))
            let url = embeddedURL(trackId)
            if let data = try? Data(contentsOf: url), let image = Self.decode(data, side: side) { return image }
            if let audio = await localAudioURL(for: trackId),
               await saveEmbeddedArtwork(trackId: trackId, from: audio) != nil,
               let data = try? Data(contentsOf: url),
               let image = Self.decode(data, side: side) {
                return image
            }
            return nil
        }
        // Обложка скачанного трека лежит рядом с ним и видна без сети.
        if let data = try? Data(contentsOf: pinned(uri)), let image = Self.decode(data, side: side) { return image }
        let file = Storage.images.appendingPathComponent("\(Storage.hash(uri))-\(side)")
        if let data = try? Data(contentsOf: file), let image = Self.decode(data, side: side) { return image }
        guard let url = Cover.url(uri, side: side) else { return nil }
        let (primaryData, status) = await downloadData(from: url)
        if let data = primaryData, let image = Self.decode(data, side: side) {
            try? data.write(to: file, options: .atomic)
            return image
        }
        if let status, (status == 400 || status == 404), side > 200, uri.contains("%%"),
           let fallbackURL = Cover.url(uri, side: 200) {
            let (fallbackData, _) = await downloadData(from: fallbackURL)
            if let data = fallbackData, let image = Self.decode(data, side: side) {
                try? data.write(to: file, options: .atomic)
                return image
            }
        }
        return nil
    }

    private func localAudioURL(for trackId: String) async -> URL? {
        await MainActor.run {
            Uncensor.shared.localAudio(trackId)
                ?? ExternalAudio.shared.pinnedFileURL(trackId)
                ?? Downloads.shared.fileURL(for: trackId)
                ?? TrackFiles.existing(id: "ext-\(trackId)", in: Storage.stream)
        }
    }

    func saveEmbeddedArtwork(trackId: String, from audioURL: URL, alsoPinCover: String? = nil) async -> String? {
        let dest = embeddedURL(trackId)
        if FileManager.default.fileExists(atPath: dest.path) {
            if let alsoPinCover, !alsoPinCover.isEmpty,
               !alsoPinCover.hasPrefix("tune-embedded:"), !alsoPinCover.hasPrefix("tune-override:"),
               !FileManager.default.fileExists(atPath: pinned(alsoPinCover).path),
               let data = try? Data(contentsOf: dest) {
                try? data.write(to: pinned(alsoPinCover), options: .atomic)
            }
            return Self.embeddedURI(for: trackId)
        }
        guard let data = await TrackFiles.probeEmbeddedArtwork(url: audioURL), !data.isEmpty else { return nil }
        try? data.write(to: dest, options: .atomic)
        if let alsoPinCover, !alsoPinCover.isEmpty,
           !alsoPinCover.hasPrefix("tune-embedded:"), !alsoPinCover.hasPrefix("tune-override:"),
           !FileManager.default.fileExists(atPath: pinned(alsoPinCover).path) {
            try? data.write(to: pinned(alsoPinCover), options: .atomic)
        }
        return Self.embeddedURI(for: trackId)
    }

    func load(cover uri: String?, trackId: String?, side: Int) async -> UIImage? {
        if let image = await load(uri, side: side) { return image }
        guard let trackId, !trackId.isEmpty else { return nil }
        return await load(Self.embeddedURI(for: trackId), side: side)
    }

    func tone(cover uri: String?, trackId: String?) async -> Color? {
        if let color = await tone(uri) { return color }
        guard let trackId, !trackId.isEmpty else { return nil }
        return await tone(Self.embeddedURI(for: trackId))
    }

    /// Сохраняет обложку насовсем: для скачанных треков.
    func pin(_ uri: String?) async {
        guard let uri, !uri.isEmpty, !FileManager.default.fileExists(atPath: pinned(uri).path) else { return }
        guard let url = Cover.url(uri, side: 800),
              let (data, response) = try? await http.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return }
        try? data.write(to: pinned(uri), options: .atomic)
    }

    func unpin(_ uri: String?) {
        guard let uri, !uri.isEmpty else { return }
        try? FileManager.default.removeItem(at: pinned(uri))
    }

    private static func decode(_ data: Data, side: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    static func playlistCoverJPEG(_ data: Data) -> Data? {
        decode(data, side: 1024)?.jpegData(compressionQuality: 0.88)
    }
}

/// Одна и та же обложка не качается дважды одновременно.
private actor Inflight {
    private var tasks: [String: Task<UIImage?, Never>] = [:]

    func run(_ key: String, _ work: @escaping () async -> UIImage?) async -> UIImage? {
        if let task = tasks[key] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { await work() }
        tasks[key] = task
        let image = await task.value
        tasks[key] = nil
        return image
    }
}

struct CoverView: View {
    let uri: String?
    let size: CGFloat
    var corner: CGFloat = 6
    var round = false
    /// Подложка, пока картинки нет. nil — прозрачная: под картинкой виден цвет волны.
    var backdrop: Color? = Theme.raised
    var trackId: String? = nil

    @State private var loaded: (key: String, image: UIImage)?
    @State private var retry = 0

    var body: some View {
        let side = ImageLoader.side(for: size)
        let embedded = trackId.map { ImageLoader.embeddedURI(for: $0) }
        let cached = ImageLoader.shared.cached(uri, side: side)
            ?? (embedded.flatMap { ImageLoader.shared.cached($0, side: side) })
        let taskKey = "\(uri ?? "")|\(trackId ?? "")|\(side)|\(retry)"
        let shown = cached ?? (loaded?.key == taskKey ? loaded?.image : nil)
        ZStack {
            if let backdrop { backdrop }
            if let shown {
                Image(uiImage: shown)
                    .resizable()
                    .scaledToFill()
            } else if backdrop != nil {
                Image(systemName: round ? "person.fill" : "music.note")
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(Theme.dim)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : corner, style: .continuous))
        .task(id: taskKey) {
            guard cached == nil, (uri?.isEmpty == false) || (trackId?.isEmpty == false) else { return }
            if let image = await ImageLoader.shared.load(cover: uri, trackId: trackId, side: side), !Task.isCancelled {
                loaded = (taskKey, image)
            }
        }
        .onReceive(Connectivity.shared.onlineRestored) {
            if shown == nil, (uri?.isEmpty == false) || (trackId?.isEmpty == false) {
                retry += 1
            }
        }
    }
}
