import SwiftUI
import UIKit

enum AppIconGroup: String, CaseIterable, Identifiable {
    case classic
    case alternative
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "Tune"
        case .alternative: return "Tune Альтернатива"
        case .other: return "Другие"
        }
    }
}

enum BuiltinAppIcon: String, CaseIterable, Identifiable {
    case circles
    case dark
    case light
    case mono
    case tune
    case darkBars
    case lightBars
    case monoBars
    case rebel

    var id: String { rawValue }

    var group: AppIconGroup {
        switch self {
        case .circles, .dark, .light, .mono: return .classic
        case .tune, .darkBars, .lightBars, .monoBars: return .alternative
        case .rebel: return .other
        }
    }

    var alternateName: String? {
        switch self {
        case .circles: return "AppIconCircles"
        case .dark: return "AppIconDark"
        case .light: return "AppIconLight"
        case .mono: return "AppIconMono"
        case .tune: return nil
        case .darkBars: return "AppIconDarkBars"
        case .lightBars: return "AppIconLightBars"
        case .monoBars: return "AppIconMonoBars"
        case .rebel: return "AppIconRebel"
        }
    }

    var previewAsset: String {
        switch self {
        case .circles: return "IconPreviewCircles"
        case .dark: return "IconPreviewDark"
        case .light: return "IconPreviewLight"
        case .mono: return "IconPreviewMono"
        case .tune: return "IconPreviewTune"
        case .darkBars: return "IconPreviewDarkBars"
        case .lightBars: return "IconPreviewLightBars"
        case .monoBars: return "IconPreviewMonoBars"
        case .rebel: return "IconPreviewRebel"
        }
    }

    var title: String {
        switch self {
        case .circles: return "Tune"
        case .dark: return "Ночная"
        case .light: return "Светлая"
        case .mono: return "Монохром"
        case .tune: return "Tune Альтернатива"
        case .darkBars: return "Ночная"
        case .lightBars: return "Светлая"
        case .monoBars: return "Монохром"
        case .rebel: return "Без цензуры"
        }
    }

    var displayTitle: String {
        switch self {
        case .darkBars: return "Ночная · Альтернатива"
        case .lightBars: return "Светлая · Альтернатива"
        case .monoBars: return "Монохром · Альтернатива"
        default: return title
        }
    }

    var subtitle: String {
        switch self {
        case .circles: return "Классическая с кружками"
        case .dark: return "Тёмный фон, кружки с золотом"
        case .light: return "Светлый фон и золотые акценты"
        case .mono: return "Спокойный графит и белый"
        case .tune: return "Классическая с полосками"
        case .darkBars: return "Тёмный фон и полоски"
        case .lightBars: return "Светлый фон и полоски"
        case .monoBars: return "Спокойный графит и полоски"
        case .rebel: return "Перечёркнутый символ Яндекса"
        }
    }
}

@MainActor
final class AppIconManager: ObservableObject {
    static let shared = AppIconManager()

    @Published private(set) var current: BuiltinAppIcon

    private init() {
        let active = UIApplication.shared.alternateIconName
        current = BuiltinAppIcon.allCases.first { $0.alternateName == active } ?? .tune
    }

    func apply(_ icon: BuiltinAppIcon) async throws {
        guard UIApplication.shared.supportsAlternateIcons else {
            throw TuneError("Система не разрешает смену иконки")
        }
        if UIApplication.shared.alternateIconName != icon.alternateName {
            try await UIApplication.shared.setAlternateIconName(icon.alternateName)
        }
        current = icon
    }
}
