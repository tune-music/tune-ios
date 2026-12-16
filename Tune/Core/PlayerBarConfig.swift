import Foundation

enum PlayerBottomAction: String, CaseIterable, Identifiable, Codable {
    case lyrics
    case output
    case sound
    case sleep
    case download
    case queue
    case playlist
    case share
    case speed
    case quality
    case like
    case dislike
    case variants
    case copy

    var id: String { rawValue }

    var label: String {
        switch self {
        case .lyrics: return "Текст песни"
        case .output: return "Устройство вывода"
        case .sound: return "Эквалайзер и звук"
        case .sleep: return "Таймер сна"
        case .download: return "Скачать трек"
        case .queue: return "Очередь"
        case .playlist: return "Добавить в плейлист"
        case .share: return "Поделиться"
        case .speed: return "Скорость воспроизведения"
        case .quality: return "Качество звука"
        case .like: return "Мне нравится"
        case .dislike: return "Не нравится"
        case .variants: return "Другие источники"
        case .copy: return "Скопировать название"
        }
    }

    var systemImage: String {
        switch self {
        case .lyrics: return "text.quote"
        case .output: return "airplayaudio"
        case .sound: return "slider.horizontal.3"
        case .sleep: return "moon.zzz"
        case .download: return "arrow.down.circle"
        case .queue: return "list.bullet"
        case .playlist: return "text.badge.plus"
        case .share: return "square.and.arrow.up"
        case .speed: return "gauge.with.needle"
        case .quality: return "waveform"
        case .like: return "heart"
        case .dislike: return "hand.thumbsdown"
        case .variants: return "globe"
        case .copy: return "doc.on.doc"
        }
    }
}

enum PlayerBarConfig {
    static let prefKey = "playerBottomActions"

    static let defaults: [PlayerBottomAction] = [
        .lyrics,
        .output,
        .sound,
        .sleep,
        .download,
        .queue,
    ]

    static func parse(_ raw: String?) -> [PlayerBottomAction] {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return defaults
        }
        var seen = Set<PlayerBottomAction>()
        var result: [PlayerBottomAction] = []
        for token in raw.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if let action = PlayerBottomAction(rawValue: trimmed), seen.insert(action).inserted {
                result.append(action)
            }
        }
        return result.isEmpty ? defaults : result
    }

    static func serialize(_ actions: [PlayerBottomAction]) -> String {
        var seen = Set<PlayerBottomAction>()
        let cleaned = actions.filter { seen.insert($0).inserted }
        let effective = cleaned.isEmpty ? defaults : cleaned
        return effective.map(\.rawValue).joined(separator: ",")
    }

    static var current: [PlayerBottomAction] {
        get { parse(UserDefaults.standard.string(forKey: prefKey)) }
        set { UserDefaults.standard.set(serialize(newValue), forKey: prefKey) }
    }
}
