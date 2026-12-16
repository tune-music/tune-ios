import Photos
import SwiftUI
import UIKit

enum BuiltinAppIcon: String, CaseIterable, Identifiable {
    case tune
    case rebel
    case dark
    case light
    case mono

    var id: String { rawValue }

    var alternateName: String? {
        switch self {
        case .tune: return nil
        case .rebel: return "AppIconRebel"
        case .dark: return "AppIconDark"
        case .light: return "AppIconLight"
        case .mono: return "AppIconMono"
        }
    }

    var previewAsset: String {
        switch self {
        case .tune: return "IconPreviewTune"
        case .rebel: return "IconPreviewRebel"
        case .dark: return "IconPreviewDark"
        case .light: return "IconPreviewLight"
        case .mono: return "IconPreviewMono"
        }
    }

    var title: String {
        switch self {
        case .tune: return "Tune"
        case .rebel: return "Без правил"
        case .dark: return "Ночная"
        case .light: return "Светлая"
        case .mono: return "Монохром"
        }
    }

    var subtitle: String {
        switch self {
        case .tune: return "Фирменная иконка"
        case .rebel: return "Бунтарская нота против ограничений"
        case .dark: return "Глубокий чёрный и золото"
        case .light: return "Светлый фон и тёмные полосы"
        case .mono: return "Спокойный графит и белый"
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
