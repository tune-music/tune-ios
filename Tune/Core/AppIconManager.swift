import Photos
import SwiftUI
import UIKit

enum BuiltinAppIcon: String, CaseIterable, Identifiable {
    case tune
    case circles
    case dark
    case darkBars
    case light
    case mono
    case rebel

    var id: String { rawValue }

    var alternateName: String? {
        switch self {
        case .tune: return nil
        case .circles: return "AppIconCircles"
        case .dark: return "AppIconDark"
        case .darkBars: return "AppIconDarkBars"
        case .light: return "AppIconLight"
        case .mono: return "AppIconMono"
        case .rebel: return "AppIconRebel"
        }
    }

    var previewAsset: String {
        switch self {
        case .tune: return "IconPreviewTune"
        case .circles: return "IconPreviewCircles"
        case .dark: return "IconPreviewDark"
        case .darkBars: return "IconPreviewDarkBars"
        case .light: return "IconPreviewLight"
        case .mono: return "IconPreviewMono"
        case .rebel: return "IconPreviewRebel"
        }
    }

    var title: String {
        switch self {
        case .tune: return "Tune"
        case .circles: return "Tune · Кружки"
        case .dark: return "Ночная"
        case .darkBars: return "Ночная · Полосочки"
        case .light: return "Светлая"
        case .mono: return "Монохром"
        case .rebel: return "Без цензуры"
        }
    }

    var subtitle: String {
        switch self {
        case .tune: return "Классическая с полосочками"
        case .circles: return "Классическая с кружками"
        case .dark: return "Тёмный фон, кружки с золотом"
        case .darkBars: return "Тёмный фон и полосочки"
        case .light: return "Светлый фон и золотые акценты"
        case .mono: return "Спокойный графит и белый"
        case .rebel: return "Перечёркнутый символ Яндекса"
        }
    }
}

struct SavedCustomIcon: Codable, Identifiable, Equatable {
    var id: String
    var label: String
    var fileName: String
    var createdAt: Date
}

@MainActor
final class AppIconManager: ObservableObject {
    static let shared = AppIconManager()

    @Published private(set) var current: BuiltinAppIcon
    @Published private(set) var customIcons: [SavedCustomIcon] = []

    private let folder: URL = {
        let url = Storage.support.appendingPathComponent("CustomIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private init() {
        let active = UIApplication.shared.alternateIconName
        current = BuiltinAppIcon.allCases.first { $0.alternateName == active } ?? .tune
        let loaded: [SavedCustomIcon] = Storage.load("custom-icons.json") ?? []
        customIcons = loaded.filter {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.fileName).path)
        }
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

    func imageURL(for saved: SavedCustomIcon) -> URL {
        folder.appendingPathComponent(saved.fileName)
    }

    func loadImage(for saved: SavedCustomIcon) -> UIImage? {
        guard let data = try? Data(contentsOf: imageURL(for: saved)) else { return nil }
        return UIImage(data: data)
    }

    @discardableResult
    func saveCustom(label: String, image: UIImage) -> SavedCustomIcon? {
        guard let data = image.pngData() else { return nil }
        let id = UUID().uuidString
        let fileName = "\(id).png"
        let dest = folder.appendingPathComponent(fileName)
        do {
            try data.write(to: dest, options: .atomic)
        } catch {
            return nil
        }
        let item = SavedCustomIcon(
            id: id,
            label: label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Tune" : label.trimmingCharacters(in: .whitespacesAndNewlines),
            fileName: fileName,
            createdAt: Date()
        )
        customIcons.insert(item, at: 0)
        Storage.save(customIcons, "custom-icons.json")
        return item
    }

    func deleteCustom(_ item: SavedCustomIcon) {
        try? FileManager.default.removeItem(at: imageURL(for: item))
        customIcons.removeAll { $0.id == item.id }
        Storage.save(customIcons, "custom-icons.json")
    }

    func saveToPhotos(_ image: UIImage) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { ok, _ in
                continuation.resume(returning: ok)
            }
        }
    }
}
