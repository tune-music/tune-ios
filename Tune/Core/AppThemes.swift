import Foundation
import SwiftUI
import UIKit

enum ThemeParticleKind: String, Codable {
    case none
    case bubbles
    case petals
    case mist
}

enum TuneSkin: String, CaseIterable, Codable, Identifiable {
    case classic = "classic"
    case aquarium = "aquarium"
    case everythingWillFreeze = "everything-will-freeze"
    case frutigerAero = "frutiger-aero"
    case kokouNoSousei = "kokou-no-sousei"
    case nightOfKnights = "night-of-knights"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "Обычная"
        case .aquarium: return "Aquarium"
        case .everythingWillFreeze: return "EVERYTHING WILL FREEZE"
        case .frutigerAero: return "Frutiger Aero"
        case .kokouNoSousei: return "Kokou no Sousei"
        case .nightOfKnights: return "Night of Knights"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: return "Классическое оформление Tune: тёмное, светлое или системное"
        case .aquarium: return "Живой аквариум с обложки sqwore, бирюзовое стекло и пузыри"
        case .everythingWillFreeze: return "Чёрно-белый монохром с матовым стеклом и строгим контрастом"
        case .frutigerAero: return "Голубое небо, зелёные холмы, глянец и воздушные пузыри"
        case .kokouNoSousei: return "Холодное кристальное стекло, дымка и прозрачные панели"
        case .nightOfKnights: return "Сакуя под луной: алые лепестки и сияние глаз под музыку"
        }
    }

    var hasBackdrop: Bool { self != .classic }

    var spec: SkinSpec { SkinSpec.forSkin(self) }
}

enum ThemePage: String, CaseIterable, Codable, Identifiable {
    case home = "home"
    case search = "search"
    case library = "library"
    case details = "details"
    case player = "player"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Главная"
        case .search: return "Поиск"
        case .library: return "Коллекция"
        case .details: return "Экраны"
        case .player: return "Плеер"
        }
    }
}

struct SkinSpec {
    let posterAsset: String?
    let foregroundAsset: String?
    let eyesMaskAsset: String?
    let focusX: CGFloat
    let focusY: CGFloat
    let videoFocusX: CGFloat
    let saturation: CGFloat
    let contrast: CGFloat
    let vignetteCenterX: CGFloat
    let vignetteCenterY: CGFloat
    let vignetteEdge: CGFloat
    let dimColor: UIColor
    let panelColor: UIColor
    let accentColor: UIColor
    let glowColor: UIColor
    let aeroSheen: CGFloat
    let particleKind: ThemeParticleKind
    let particleColor: UIColor
    let particleCount: Int
    let eyesReactive: Bool
    let hasLiveVideo: Bool
    let particlesLabel: String
    let particlesSubtitle: String

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor {
        UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }

    static func forSkin(_ skin: TuneSkin) -> SkinSpec {
        switch skin {
        case .classic:
            return SkinSpec(
                posterAsset: nil,
                foregroundAsset: nil,
                eyesMaskAsset: nil,
                focusX: 0.5, focusY: 0.5, videoFocusX: 0.5,
                saturation: 1.0, contrast: 1.0,
                vignetteCenterX: 0.5, vignetteCenterY: 0.5, vignetteEdge: 0,
                dimColor: .black,
                panelColor: rgb(28, 28, 28),
                accentColor: rgb(250, 204, 21),
                glowColor: .white,
                aeroSheen: 0,
                particleKind: .none,
                particleColor: .white,
                particleCount: 0,
                eyesReactive: false,
                hasLiveVideo: false,
                particlesLabel: "Частицы",
                particlesSubtitle: ""
            )
        case .aquarium:
            return SkinSpec(
                posterAsset: "ThemeAquarium",
                foregroundAsset: "ThemeAquariumFg",
                eyesMaskAsset: nil,
                focusX: 0.5, focusY: 0.5, videoFocusX: 0.40,
                saturation: 0.88, contrast: 1.05,
                vignetteCenterX: 0.5, vignetteCenterY: 0.45, vignetteEdge: 0.28,
                dimColor: rgb(3, 30, 40),
                panelColor: rgb(6, 46, 58),
                accentColor: rgb(63, 224, 208),
                glowColor: rgb(140, 247, 232),
                aeroSheen: 0,
                particleKind: .bubbles,
                particleColor: rgb(161, 255, 240),
                particleCount: 16,
                eyesReactive: false,
                hasLiveVideo: true,
                particlesLabel: "Пузыри",
                particlesSubtitle: "Медленно поднимаются на разной глубине"
            )
        case .everythingWillFreeze:
            return SkinSpec(
                posterAsset: "ThemeEverythingWillFreeze",
                foregroundAsset: "ThemeEverythingWillFreezeFg",
                eyesMaskAsset: nil,
                focusX: 0.5, focusY: 0.5, videoFocusX: 0.5,
                saturation: 0.0, contrast: 1.12,
                vignetteCenterX: 0.5, vignetteCenterY: 0.48, vignetteEdge: 0.36,
                dimColor: rgb(8, 8, 8),
                panelColor: rgb(16, 16, 16),
                accentColor: rgb(238, 238, 238),
                glowColor: rgb(235, 235, 235),
                aeroSheen: 0,
                particleKind: .mist,
                particleColor: rgb(228, 228, 228),
                particleCount: 14,
                eyesReactive: false,
                hasLiveVideo: false,
                particlesLabel: "Снежная дымка",
                particlesSubtitle: "Тонкие холодные пылинки в монохроме"
            )
        case .frutigerAero:
            return SkinSpec(
                posterAsset: "ThemeFrutigerAero",
                foregroundAsset: "ThemeFrutigerAeroFg",
                eyesMaskAsset: nil,
                focusX: 0.5, focusY: 0.5, videoFocusX: 0.5,
                saturation: 1.08, contrast: 1.02,
                vignetteCenterX: 0.6, vignetteCenterY: 0.25, vignetteEdge: 0.16,
                dimColor: rgb(6, 48, 96),
                panelColor: rgb(12, 70, 130),
                accentColor: rgb(47, 181, 255),
                glowColor: rgb(125, 212, 255),
                aeroSheen: 1.0,
                particleKind: .bubbles,
                particleColor: rgb(161, 224, 255),
                particleCount: 16,
                eyesReactive: false,
                hasLiveVideo: false,
                particlesLabel: "Пузыри",
                particlesSubtitle: "Воздушные пузыри поверх неба Aero"
            )
        case .kokouNoSousei:
            return SkinSpec(
                posterAsset: "ThemeKokouNoSousei",
                foregroundAsset: "ThemeKokouNoSouseiFg",
                eyesMaskAsset: nil,
                focusX: 0.5, focusY: 0.5, videoFocusX: 0.5,
                saturation: 0.96, contrast: 1.06,
                vignetteCenterX: 0.5, vignetteCenterY: 0.48, vignetteEdge: 0.34,
                dimColor: rgb(11, 12, 17),
                panelColor: rgb(14, 17, 26),
                accentColor: rgb(189, 204, 216),
                glowColor: rgb(189, 204, 216),
                aeroSheen: 0.35,
                particleKind: .mist,
                particleColor: rgb(200, 216, 230),
                particleCount: 16,
                eyesReactive: false,
                hasLiveVideo: false,
                particlesLabel: "Кристальная пыль",
                particlesSubtitle: "Мягкое сияние холодных граней"
            )
        case .nightOfKnights:
            return SkinSpec(
                posterAsset: "ThemeNightOfKnights",
                foregroundAsset: "ThemeNightOfKnightsFg",
                eyesMaskAsset: "ThemeNightOfKnightsEyes",
                focusX: 0.5, focusY: 0.46, videoFocusX: 0.5,
                saturation: 1.06, contrast: 1.06,
                vignetteCenterX: 0.5, vignetteCenterY: 0.35, vignetteEdge: 0.38,
                dimColor: rgb(4, 6, 18),
                panelColor: rgb(12, 18, 48),
                accentColor: rgb(255, 45, 85),
                glowColor: rgb(255, 77, 112),
                aeroSheen: 0,
                particleKind: .petals,
                particleColor: rgb(255, 74, 106),
                particleCount: 18,
                eyesReactive: true,
                hasLiveVideo: false,
                particlesLabel: "Лепестки",
                particlesSubtitle: "Алые лепестки плавно падают на переднем плане"
            )
        }
    }
}

struct PageThemeConfig: Codable, Equatable {
    var skinOverride: TuneSkin?
    var intensity: Double
    var dim: Double
    var blur: Double
    var parallax: Double
    var particles: Bool
    var liveVideo: Bool
    var reactive: Bool
    var overrideVideoCover: Bool

    func clamped() -> PageThemeConfig {
        PageThemeConfig(
            skinOverride: skinOverride,
            intensity: Self.clamp(intensity, 0, 1),
            dim: Self.clamp(dim, 0, 0.95),
            blur: Self.clamp(blur, 0, 1),
            parallax: Self.clamp(parallax, 0, 1),
            particles: particles,
            liveVideo: liveVideo,
            reactive: reactive,
            overrideVideoCover: overrideVideoCover
        )
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        guard value.isFinite else { return low }
        return min(max(value, low), high)
    }

    static func preset(for page: ThemePage) -> PageThemeConfig {
        switch page {
        case .home:
            return PageThemeConfig(
                skinOverride: nil, intensity: 0.92, dim: 0.30, blur: 0.08, parallax: 0.85,
                particles: true, liveVideo: true, reactive: true, overrideVideoCover: false
            )
        case .search:
            return PageThemeConfig(
                skinOverride: nil, intensity: 0.48, dim: 0.62, blur: 0.35, parallax: 0.55,
                particles: true, liveVideo: false, reactive: true, overrideVideoCover: false
            )
        case .library:
            return PageThemeConfig(
                skinOverride: nil, intensity: 0.50, dim: 0.60, blur: 0.32, parallax: 0.55,
                particles: true, liveVideo: false, reactive: true, overrideVideoCover: false
            )
        case .details:
            return PageThemeConfig(
                skinOverride: nil, intensity: 0.42, dim: 0.68, blur: 0.42, parallax: 0.45,
                particles: false, liveVideo: false, reactive: false, overrideVideoCover: false
            )
        case .player:
            return PageThemeConfig(
                skinOverride: nil, intensity: 0.88, dim: 0.36, blur: 0.14, parallax: 0.90,
                particles: true, liveVideo: true, reactive: true, overrideVideoCover: false
            )
        }
    }
}

struct ResolvedPageTheme: Equatable {
    let page: ThemePage
    let skin: TuneSkin
    let config: PageThemeConfig

    var spec: SkinSpec { skin.spec }
    var active: Bool { skin != .classic && config.intensity > 0.01 }
}

struct AppThemeState: Codable, Equatable {
    var globalSkin: TuneSkin
    var pages: [String: PageThemeConfig]

    init(
        globalSkin: TuneSkin = .classic,
        pages: [String: PageThemeConfig] = Dictionary(uniqueKeysWithValues: ThemePage.allCases.map { ($0.rawValue, PageThemeConfig.preset(for: $0)) })
    ) {
        self.globalSkin = globalSkin
        self.pages = pages
    }

    func config(for page: ThemePage) -> PageThemeConfig {
        (pages[page.rawValue] ?? PageThemeConfig.preset(for: page)).clamped()
    }

    mutating func setConfig(_ config: PageThemeConfig, for page: ThemePage) {
        pages[page.rawValue] = config.clamped()
    }

    mutating func resetPage(_ page: ThemePage) {
        pages[page.rawValue] = PageThemeConfig.preset(for: page)
    }

    func resolve(page: ThemePage) -> ResolvedPageTheme {
        let cfg = config(for: page)
        return ResolvedPageTheme(page: page, skin: cfg.skinOverride ?? globalSkin, config: cfg)
    }

    var hasAppBackdrop: Bool {
        resolve(page: .home).active ||
        resolve(page: .search).active ||
        resolve(page: .library).active ||
        resolve(page: .details).active
    }

    var hasAnyCustomPage: Bool {
        ThemePage.allCases.contains { config(for: $0).skinOverride != nil }
    }

    var needsAudioMeter: Bool {
        ThemePage.allCases.contains { page in
            let resolved = resolve(page: page)
            return resolved.active && resolved.spec.eyesReactive && resolved.config.reactive
        }
    }

    static func decode(from data: Data?) -> AppThemeState {
        guard let data, let decoded = try? JSONDecoder().decode(AppThemeState.self, from: data) else {
            return AppThemeState()
        }
        var sanitized = AppThemeState(globalSkin: decoded.globalSkin)
        for page in ThemePage.allCases {
            if let existing = decoded.pages[page.rawValue] {
                sanitized.pages[page.rawValue] = existing.clamped()
            }
        }
        return sanitized
    }
}

enum ThemeVideoState: Equatable {
    case idle
    case downloading(Int)
    case ready
    case failed(String)
}

@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    private static let prefKey = "tune_themes_v1"
    private static let videoURL = URL(string: "https://raw.githubusercontent.com/tune-music/next-music-themes/main/themes/Aquarium/assets/bg.mp4")!
    private static let minVideoBytes: Int64 = 1024 * 1024

    @Published private(set) var state: AppThemeState
    @Published private(set) var aquariumVideoState: ThemeVideoState = .idle

    private var downloadTask: Task<Void, Never>?

    private init() {
        self.state = AppThemeState.decode(from: UserDefaults.standard.data(forKey: Self.prefKey))
        refreshVideoState()
        maybeTriggerAquariumDownload(self.state)
    }

    var summaryTitle: String {
        if state.hasAnyCustomPage {
            return "\(state.globalSkin.title) · по разделам"
        }
        return state.globalSkin.title
    }

    var needsAudioMeter: Bool {
        state.needsAudioMeter
    }

    func resolve(_ page: ThemePage) -> ResolvedPageTheme {
        state.resolve(page: page)
    }

    func setGlobalSkin(_ skin: TuneSkin) {
        var next = state
        next.globalSkin = skin
        commit(next)
    }

    func updatePage(_ page: ThemePage, _ mutate: (inout PageThemeConfig) -> Void) {
        var next = state
        var cfg = next.config(for: page)
        mutate(&cfg)
        next.setConfig(cfg, for: page)
        commit(next)
    }

    func resetPage(_ page: ThemePage) {
        var next = state
        next.resetPage(page)
        commit(next)
    }

    func resetAll() {
        commit(AppThemeState())
    }

    private func commit(_ next: AppThemeState) {
        state = next
        if let encoded = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(encoded, forKey: Self.prefKey)
        }
        maybeTriggerAquariumDownload(next)
    }

    private func maybeTriggerAquariumDownload(_ next: AppThemeState) {
        guard !isAquariumVideoReady, aquariumVideoState == .idle else { return }
        let needsVideo = ThemePage.allCases.contains { page in
            let resolved = next.resolve(page: page)
            return resolved.active && resolved.skin == .aquarium && resolved.config.liveVideo
        }
        if needsVideo {
            ensureAquariumVideo()
        }
    }

    // MARK: - Aquarium live video

    var aquariumVideoFile: URL {
        Storage.support.appendingPathComponent("themes/aquarium/bg.mp4")
    }

    var isAquariumVideoReady: Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: aquariumVideoFile.path),
              let size = attrs[.size] as? Int64 else { return false }
        return size >= Self.minVideoBytes
    }

    func refreshVideoState() {
        guard downloadTask == nil else { return }
        aquariumVideoState = isAquariumVideoReady ? .ready : .idle
    }

    func ensureAquariumVideo() {
        if isAquariumVideoReady {
            aquariumVideoState = .ready
            return
        }
        guard downloadTask == nil else { return }
        aquariumVideoState = .downloading(0)
        let target = aquariumVideoFile
        let url = Self.videoURL
        downloadTask = Task { [weak self] in
            defer { self?.downloadTask = nil }
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let (bytes, response) = try await URLSession.shared.bytes(from: url)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    self?.aquariumVideoState = .failed("Ошибка загрузки")
                    return
                }
                let part = target.appendingPathExtension("part")
                FileManager.default.createFile(atPath: part.path, contents: nil)
                let handle = try FileHandle(forWritingTo: part)
                defer { try? handle.close() }
                let total = http.expectedContentLength
                var written: Int64 = 0
                var lastPct = -1
                var chunk: [UInt8] = []
                chunk.reserveCapacity(64 * 1024)
                for try await byte in bytes {
                    chunk.append(byte)
                    if chunk.count >= 64 * 1024 {
                        try handle.write(contentsOf: chunk)
                        written += Int64(chunk.count)
                        chunk.removeAll(keepingCapacity: true)
                        if total > 0 {
                            let pct = Int(min(max((written * 100) / total, 0), 100))
                            if pct != lastPct {
                                lastPct = pct
                                self?.aquariumVideoState = .downloading(pct)
                            }
                        }
                    }
                }
                if !chunk.isEmpty {
                    try handle.write(contentsOf: chunk)
                    written += Int64(chunk.count)
                }
                guard written >= Self.minVideoBytes else {
                    try? FileManager.default.removeItem(at: part)
                    self?.aquariumVideoState = .failed("Файл скачался не полностью")
                    return
                }
                if FileManager.default.fileExists(atPath: target.path) {
                    try? FileManager.default.removeItem(at: target)
                }
                try FileManager.default.moveItem(at: part, to: target)
                self?.aquariumVideoState = .ready
            } catch {
                self?.aquariumVideoState = .failed("Не удалось скачать видео")
            }
        }
    }
}
