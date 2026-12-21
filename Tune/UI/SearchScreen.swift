import SwiftUI

/// Вкладка результатов поиска: что запрашивать и сколько.
enum SearchTab: String, CaseIterable, Identifiable {
    case all, downloads, tracks, artists, albums, playlists, podcasts, lyrics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Всё"
        case .downloads: return "Скачанные"
        case .tracks: return "Треки"
        case .artists: return "Исполнители"
        case .albums: return "Альбомы"
        case .playlists: return "Плейлисты"
        case .podcasts: return "Подкасты"
        case .lyrics: return "По тексту"
        }
    }

    var types: String {
        switch self {
        case .all: return "track,album,artist,playlist,podcast,podcast_episode"
        case .downloads: return "downloaded"
        case .tracks: return "track"
        case .artists: return "artist"
        case .albums: return "album"
        case .playlists: return "playlist"
        case .podcasts: return "album,artist,playlist,track,wave,podcast,podcast_episode"
        case .lyrics: return "track"
        }
    }

    var filter: String? { self == .podcasts ? "podcast" : nil }
}

struct SearchScreen: View {
    private struct Request: Equatable {
        let text: String
        let tab: SearchTab
    }

    @EnvironmentObject private var downloads: Downloads
    @EnvironmentObject private var session: Session
    @ObservedObject private var connectivity = Connectivity.shared
    private var player: Player { Player.shared }
    @Environment(\.navigate) private var navigate
    @State private var query = Demo.screen == "search" ? "queen" : ""
    @State private var tab = SearchTab.all
    @State private var result = SearchResult()
    @State private var displayed: Request?
    @State private var completedPage = -1
    @State private var requestedPage = 0
    @State private var retryCount = 0
    @State private var failure: String?
    @State private var suggestions: [String] = []
    @State private var suggestedFor = ""
    /// Волны по жанрам: показаны, пока в поиске ничего не набрано.
    @State private var genres: [WaveCard] = []
    @State private var collections: [Playlist] = []
    @State private var recent = UserDefaults.standard.stringArray(forKey: "recentSearches") ?? []
    @FocusState private var focused: Bool

    private var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var request: Request { Request(text: text, tab: tab) }

    var body: some View {
        let request = request
        let page = requestedPage
        List {
            if text.isEmpty {
                if !recent.isEmpty {
                    history
                }
                if !genres.isEmpty {
                    title("Жанры")
                    WaveGrid(waves: genres)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 20, trailing: 16))
                }
                if !collections.isEmpty {
                    row {
                        Shelf("Подборки") {
                            ForEach(collections) { playlist in
                                HomeCard(item: .playlist(playlist))
                            }
                        }
                    }
                } else if recent.isEmpty && genres.isEmpty {
                    Placeholder(icon: "magnifyingglass", title: "Найдётся всё", text: "Треки, альбомы, исполнители и плейлисты")
                }
            } else {
                if tab != .lyrics, tab != .downloads, suggestedFor == text, !suggestions.isEmpty {
                    hints
                }
                tabs
                if displayed != request || (completedPage < 0 && result.isEmpty && failure == nil) {
                    RowsSkeleton(count: 8)
                } else if completedPage < 0, result.isEmpty, let failure {
                    Placeholder(icon: "wifi.slash", title: "Не удалось выполнить поиск", text: failure) { retryCount += 1 }
                } else if result.isEmpty {
                    Placeholder(
                        icon: "magnifyingglass", title: "Ничего не найдено",
                        text: tab == .lyrics ? "Попробуйте другую строку из песни." : (tab == .downloads ? "Скачайте треки для офлайн-поиска." : "")
                    )
                } else {
                    switch tab {
                    case .all: everything
                    case .downloads, .tracks, .lyrics: tracks(result.tracks)
                    case .artists: grid(result.artists.map { .artist($0) })
                    case .albums: grid(result.albums.map { .album($0) })
                    case .playlists: grid(result.playlists.map { .playlist($0) })
                    case .podcasts:
                        if !result.podcasts.isEmpty { grid(result.podcasts.map { .album($0) }) }
                        if !result.episodes.isEmpty {
                            title("Выпуски")
                            tracks(result.episodes, context: "Подкасты")
                        }
                    }
                }
                if tab != .all, tab != .downloads, displayed == request, completedPage >= 0, result.hasMore {
                    pagination
                } else if displayed == request, completedPage < 0, !result.isEmpty, let failure {
                    Placeholder(icon: "wifi.slash", title: "Показаны сохранённые результаты", text: failure) { retryCount += 1 }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .themedScreenBackground(.search)
        .safeAreaInset(edge: .top, spacing: 0) { field }
        .toolbar(.hidden, for: .navigationBar)
        .scrollDismissesKeyboard(.immediately)
        .task(id: [request.text, request.tab.rawValue, String(page), String(retryCount)]) {
            await search(request, page: page)
        }
        .task(id: (request.tab == .lyrics || request.tab == .downloads) ? "" : request.text) {
            if request.tab != .lyrics, request.tab != .downloads { await suggest() }
        }
        .task {
            guard genres.isEmpty else { return }
            genres = (try? await API.shared.stations())?.first { $0.id == "genre" }?.waves ?? []
        }
        .task(id: text.isEmpty) {
            guard text.isEmpty, collections.isEmpty else { return }
            await loadCollections()
        }
        .onChange(of: request) { _ in requestedPage = 0 }
        .onReceive(NotificationCenter.default.publisher(for: Uncensor.changed)) { _ in
            guard !text.isEmpty else { return }
            displayed = nil
            completedPage = -1
            requestedPage = 0
            retryCount += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: Session.uploadedTrackEdited)) { note in
            guard let edited = note.object as? Track else { return }
            result.tracks = result.tracks.map {
                $0.id == edited.id ? $0.withUploadedMetadata(title: edited.title, artist: edited.artists) : $0
            }
            if let best = result.best, case .track(let track) = best, track.id == edited.id {
                result.best = .track(track.withUploadedMetadata(title: edited.title, artist: edited.artists))
            }
        }
        .onChange(of: query) { value in
            // В поиск вставили ссылку на Яндекс Музыку: открываем то, на что она ведёт.
            guard let url = Links.url(in: value) else { return }
            query = ""
            Task {
                if let route = await Links.route(for: url) { navigate(route) }
            }
        }
    }

    /// Строка поиска: всегда стеклянная, список растворяется под ней.
    private var field: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .accessibilityLabel("Поиск")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.dim)
                TextField(tab == .lyrics ? "Строка из песни" : "Трек, альбом или ссылка", text: $query)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit { remember() }
                    .font(.scaled(size: 17))
                    .foregroundStyle(Theme.text)
                if query.isEmpty {
                    Button {
                        tab = tab == .lyrics ? .all : .lyrics
                    } label: {
                        Text("По тексту")
                            .font(.scaled(size: 12, weight: .semibold))
                            .foregroundStyle(tab == .lyrics ? Color.black : Theme.text)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(tab == .lyrics ? Theme.accent : Theme.raised, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .accessibilityLabel("Очистить")
                            .foregroundStyle(Theme.dim)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .glass(in: Capsule())
            .contentShape(Capsule())
            .onTapGesture { focused = true }
            if focused || !query.isEmpty {
                Button {
                    query = ""
                    focused = false
                    tab = .all
                } label: {
                    Text("Отмена")
                        .font(.scaled(size: 16, weight: .medium))
                        .foregroundStyle(Theme.text)
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: focused || !query.isEmpty)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .background {
            let searchTheme = ThemeManager.shared.resolve(.search)
            let topColor = searchTheme.active ? Color(searchTheme.spec.dimColor) : Theme.background
            LinearGradient(
                stops: [
                    .init(color: topColor.opacity(searchTheme.active ? 0.72 : 1), location: 0),
                    .init(color: topColor.opacity(searchTheme.active ? 0.48 : 0.92), location: 0.7),
                    .init(color: topColor.opacity(0), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        }
    }

    // MARK: - Подсказки

    /// Варианты продолжения запроса: лента над вкладками, нажатие подставляет запрос.
    private var hints: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(suggestions, id: \.self) { item in
                    Button {
                        query = item
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .accessibilityLabel("Поиск")
                                .font(.system(size: 12, weight: .semibold))
                            Text(item)
                                .font(.scaled(size: 14, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Theme.text.opacity(0.85))
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .overlay(Capsule().strokeBorder(Theme.text.opacity(0.18)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 2, trailing: 0))
    }

    private func suggest() async {
        let asked = text
        suggestions = []
        guard asked.count > 1, Demo.on || (!Settings.offlineMode && !connectivity.offline) else {
            suggestions = []
            return
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        if Task.isCancelled { return }
        let found = (try? await API.shared.suggest(asked)) ?? []
        if Task.isCancelled || asked != text { return }
        suggestions = Array(found.filter { $0.caseInsensitiveCompare(asked) != .orderedSame }.prefix(8))
        suggestedFor = asked
    }

    // MARK: - Вкладки

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchTab.allCases) { item in
                    let on = item == tab
                    Button {
                        guard item != tab else { return }
                        tab = item
                    } label: {
                        Text(item.title)
                            .font(.scaled(size: 15, weight: .semibold))
                            .foregroundStyle(on ? Color.black : Theme.text)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(on ? Theme.accent : Theme.raised, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 8, trailing: 0))
    }

    // MARK: - Результаты

    @ViewBuilder private var everything: some View {
        if let best = result.best {
            title("Лучший результат")
            BestCard(best: best) {
                remember()
                open(best)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
        }
        if !result.tracks.isEmpty {
            title("Треки", more: result.tracks.count > 5 || result.hasMore ? .tracks : nil)
            tracks(result.tracks, limit: 5)
        }
        if !result.artists.isEmpty {
            row {
                Shelf("Исполнители", more: result.artists.count > 3 || result.hasMore ? { tab = .artists } : nil) {
                    ForEach(result.artists) { card in
                        HomeCard(item: .artist(card), size: 116)
                    }
                }
            }
        }
        if !result.albums.isEmpty {
            row {
                Shelf("Альбомы", more: result.albums.count > 3 || result.hasMore ? { tab = .albums } : nil) {
                    ForEach(result.albums) { card in
                        HomeCard(item: .album(card))
                    }
                }
            }
        }
        if !result.playlists.isEmpty {
            row {
                Shelf("Плейлисты", more: result.playlists.count > 3 || result.hasMore ? { tab = .playlists } : nil) {
                    ForEach(result.playlists) { playlist in
                        HomeCard(item: .playlist(playlist))
                    }
                }
            }
        }
        if !result.podcasts.isEmpty {
            row {
                Shelf("Подкасты", more: { tab = .podcasts }) {
                    ForEach(result.podcasts) { podcast in
                        HomeCard(item: .album(podcast))
                    }
                }
            }
        }
        if !result.episodes.isEmpty {
            title("Выпуски", more: .podcasts)
            tracks(result.episodes, limit: 5, context: "Подкасты")
        }
    }

    private func tracks(_ list: [Track], limit: Int? = nil, context: String = "Поиск") -> some View {
        ForEach(Array(list.prefix(limit ?? list.count).enumerated()), id: \.element.id) { index, track in
            TrackRow(track: track) {
                remember()
                player.play(list, at: index, context: .various(context))
            }
        }
    }

    private func grid(_ items: [HomeItem]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)], spacing: 20) {
            ForEach(items) { item in
                HomeCard(item: item, size: 160)
            }
        }
        .padding(.horizontal, 16)
        .simultaneousGesture(TapGesture().onEnded { remember() })
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
    }

    private func open(_ best: SearchBest) {
        switch best {
        case .track(let track): player.play([track], context: .various("Поиск"))
        case .artist(let card): navigate(.artist(card.id, card.title))
        case .album(let card), .podcast(let card): navigate(.album(card.id))
        case .playlist(let playlist): navigate(.playlist(playlist))
        }
    }

    // MARK: - Недавние запросы

    @ViewBuilder private var history: some View {
        HStack {
            Text("Вы искали")
                .font(.scaled(size: 22, weight: .bold))
                .foregroundStyle(Theme.text)
            Spacer()
            Button {
                recent = []
                UserDefaults.standard.removeObject(forKey: "recentSearches")
                if let account = session.profile?.uid {
                    Task { await SearchCache.shared.clear(account: account) }
                }
            } label: {
                Text("Очистить")
                    .font(.scaled(size: 15, weight: .medium))
                    .foregroundStyle(Theme.dim)
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 6, trailing: 16))
        WrapLayout(spacing: 8) {
            ForEach(recent, id: \.self) { item in
                HStack(spacing: 2) {
                    Button {
                        query = item
                    } label: {
                        Text(item)
                            .font(.scaled(size: 14, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .padding(.leading, 12)
                            .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    Button {
                        removeRecent(item)
                    } label: {
                        Image(systemName: "xmark")
                            .accessibilityLabel("Удалить \(item)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.dim)
                            .frame(width: 24, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
                }
                .background(Theme.surface, in: Capsule())
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 10, trailing: 16))
    }

    private func removeRecent(_ item: String) {
        recent.removeAll { $0 == item }
        UserDefaults.standard.set(recent, forKey: "recentSearches")
    }

    private func remember() {
        guard text.count > 1, !Demo.on else { return }
        var list = recent.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        list.insert(text, at: 0)
        recent = Array(list.prefix(12))
        UserDefaults.standard.set(recent, forKey: "recentSearches")
    }

    // MARK: - Оформление

    private func title(_ text: String, more: SearchTab? = nil) -> some View {
        HStack {
            Text(text)
                .font(.scaled(size: 22, weight: .bold))
                .foregroundStyle(Theme.text)
            Spacer()
            if let more {
                Button {
                    tab = more
                } label: {
                    Text("Все")
                        .font(.scaled(size: 15, weight: .medium))
                        .foregroundStyle(Theme.dim)
                }
                .buttonStyle(.plain)
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 6, trailing: 16))
    }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .simultaneousGesture(TapGesture().onEnded { remember() })
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 14, leading: 0, bottom: 8, trailing: 0))
    }

    private var pagination: some View {
        HStack {
            Spacer()
            if requestedPage > completedPage && failure == nil {
                ProgressView()
                    .accessibilityLabel("Загрузка результатов")
            } else {
                Button(failure == nil ? "Показать ещё" : "Повторить загрузку") {
                    if failure != nil {
                        retryCount += 1
                    } else {
                        requestedPage = completedPage + 1
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accentText)
            }
            Spacer()
        }
        .padding(.vertical, 12)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func loadCollections() async {
        let cached = Demo.on ? nil : Storage.load("home.json", as: HomePage.self)
        let home: HomePage?
        if let cached { home = cached } else { home = try? await API.shared.home() }
        guard !Task.isCancelled, let home else { return }
        var ids = Set<String>()
        collections = Array(home.blocks.flatMap(\.items).compactMap { item -> Playlist? in
            guard case .playlist(let playlist) = item, ids.insert(playlist.id).inserted else { return nil }
            return playlist
        }.prefix(12))
    }

    nonisolated private static func normalize(_ text: String) -> String {
        let lowered = text.lowercased().replacingOccurrences(of: "ё", with: "е")
        let scalars = lowered.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }

    nonisolated private static func searchDownloaded(_ query: String, in tracks: [Track], tab: SearchTab) -> SearchResult {
        let cleanQuery = normalize(query)
        let tokens = cleanQuery.split(separator: " ").map(String.init)
        guard !tokens.isEmpty, !tracks.isEmpty else { return SearchResult() }

        let matched = tracks.compactMap { track -> (Track, Int)? in
            let titleNorm = normalize(track.fullTitle)
            let artistNorm = normalize(track.artists)
            let albumNorm = normalize(track.albumTitle)
            let haystack = "\(titleNorm) \(artistNorm) \(albumNorm)"
            guard tokens.allSatisfy({ haystack.contains($0) }) else { return nil }
            var score = 0
            if titleNorm == cleanQuery || artistNorm == cleanQuery { score += 100 }
            if titleNorm.hasPrefix(cleanQuery) || artistNorm.hasPrefix(cleanQuery) { score += 40 }
            if titleNorm.contains(cleanQuery) { score += 25 }
            if artistNorm.contains(cleanQuery) { score += 20 }
            score += tokens.filter { titleNorm.contains($0) }.count * 5
            return (track, score)
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)

        var seenArtists = Set<String>()
        let artists: [Card] = matched.flatMap(\.artistList).compactMap { ref in
            guard !ref.name.isEmpty else { return nil }
            let key = ref.id.isEmpty ? ref.name.lowercased() : ref.id
            guard seenArtists.insert(key).inserted else { return nil }
            let norm = normalize(ref.name)
            guard tokens.allSatisfy({ norm.contains($0) }) else { return nil }
            return Card(id: ref.id, title: ref.name, subtitle: "Исполнитель", cover: nil)
        }

        var seenAlbums = Set<String>()
        let albums: [Card] = matched.compactMap { track in
            guard let albumId = track.albumId, !albumId.isEmpty, !track.albumTitle.isEmpty, seenAlbums.insert(albumId).inserted else { return nil }
            let norm = normalize("\(track.albumTitle) \(track.artists)")
            guard tokens.allSatisfy({ norm.contains($0) }) else { return nil }
            return Card(id: albumId, title: track.albumTitle, subtitle: track.artists, cover: track.cover)
        }

        switch tab {
        case .downloads, .tracks:
            return SearchResult(tracks: matched)
        case .artists:
            return SearchResult(artists: artists)
        case .albums:
            return SearchResult(albums: albums)
        case .podcasts:
            return SearchResult(episodes: matched.filter { $0.mediaType == "podcast_episode" })
        case .playlists, .lyrics:
            return SearchResult()
        case .all:
            return SearchResult(tracks: matched, albums: albums, artists: artists)
        }
    }

    private func search(_ asked: Request, page: Int) async {
        guard asked == request, !Task.isCancelled else { return }
        if displayed != asked {
            displayed = asked
            result = SearchResult()
            completedPage = -1
        }
        guard !asked.text.isEmpty else { return }
        guard page == completedPage + 1 else { return }
        failure = nil
        if asked.tab == .downloads {
            let saved = downloads.tracks
            let local = await Task.detached(priority: .userInitiated) {
                Self.searchDownloaded(asked.text, in: saved, tab: .downloads)
            }.value
            guard !Task.isCancelled, request == asked else { return }
            result = local
            completedPage = 0
            return
        }
        let isOffline = Settings.offlineMode || connectivity.offline
        let cacheKey: SearchCache.Key?
        if !Demo.on, asked.tab != .lyrics, let account = session.profile?.uid {
            cacheKey = SearchCache.Key(account: account, query: asked.text.lowercased(), tab: asked.tab.rawValue,
                                       uncensor: Settings.uncensor, catalog: Settings.catalog)
        } else {
            cacheKey = nil
        }
        do {
            if page == 0, let cacheKey {
                let saved = await SearchCache.shared.result(for: cacheKey)
                try Task.checkCancellation()
                guard request == asked else { return }
                if let saved { result = saved }
            }
            if !Demo.on, isOffline, asked.tab != .lyrics {
                let savedTracks = downloads.tracks
                let local = await Task.detached(priority: .userInitiated) {
                    Self.searchDownloaded(asked.text, in: savedTracks, tab: asked.tab)
                }.value
                guard !Task.isCancelled, request == asked else { return }
                var merged = local
                merged.append(result)
                merged.best = result.best
                merged.hasMore = false
                result = merged
                completedPage = 0
                return
            }
            if page == 0 { try await Task.sleep(nanoseconds: 350_000_000) }
            var byLine: [Track] = []
            var lineError: Error?
            if asked.tab == .lyrics, page == 0 {
                let tracks = downloads.tracks + (isOffline ? [] : player.queue)
                let lookup = Task.detached(priority: .userInitiated) {
                    API.searchSavedLyrics(asked.text, in: tracks)
                }
                byLine = await withTaskCancellationHandler {
                    await lookup.value
                } onCancel: {
                    lookup.cancel()
                }
                try Task.checkCancellation()
                if !isOffline || Demo.on {
                    do {
                        byLine += try await API.shared.searchTracksByLine(asked.text)
                    } catch {
                        lineError = error
                    }
                }
                if isOffline && !Demo.on {
                    guard !Task.isCancelled, request == asked else { return }
                    result = SearchResult(tracks: byLine)
                    completedPage = page
                    return
                }
            }
            try Task.checkCancellation()
            let found: SearchResult
            do {
                found = try await API.shared.search(asked.text, types: asked.tab.types, filter: asked.tab.filter, page: page, size: 36)
            } catch {
                if asked.tab != .lyrics, page == 0 {
                    let savedTracks = downloads.tracks
                    let local = await Task.detached(priority: .userInitiated) {
                        Self.searchDownloaded(asked.text, in: savedTracks, tab: asked.tab)
                    }.value
                    guard !Task.isCancelled, request == asked else { return }
                    if !local.isEmpty || connectivity.offline {
                        var merged = local
                        merged.append(result)
                        merged.best = result.best
                        merged.hasMore = false
                        result = merged
                        completedPage = 0
                        return
                    }
                }
                guard !byLine.isEmpty else { throw error }
                guard !Task.isCancelled, request == asked else { return }
                result = SearchResult()
                result.append(SearchResult(tracks: byLine))
                completedPage = page
                return
            }
            guard !Task.isCancelled, request == asked else { return }
            if found.isEmpty, byLine.isEmpty, let lineError { throw lineError }
            if page == 0 {
                result = SearchResult(best: found.best)
                result.append(SearchResult(tracks: byLine))
            }
            result.append(found)
            completedPage = page
            if page == 0, let cacheKey { await SearchCache.shared.save(result, for: cacheKey) }
        } catch {
            guard !Task.isCancelled, request == asked else { return }
            failure = error.localizedDescription
        }
    }
}

/// «Лучший результат»: первое, что нашёл Яндекс, крупной карточкой.
private struct BestCard: View {
    let best: SearchBest
    let action: () -> Void

    @ObservedObject private var now = Player.shared.now

    /// Этот трек сейчас в плеере.
    private var current: Bool {
        if case .track(let track) = best { return now.id == track.id }
        return false
    }

    private var content: (cover: String?, title: String, kind: String, round: Bool, symbol: String) {
        switch best {
        case .track(let track): return (track.cover, track.fullTitle, "Трек · \(track.artists)", false, "play.fill")
        case .artist(let card): return (card.cover, card.title, "Исполнитель", true, "chevron.right")
        case .album(let card): return (card.cover, card.title, card.subtitle.isEmpty ? "Альбом" : "Альбом · \(card.subtitle)", false, "chevron.right")
        case .playlist(let playlist): return (playlist.cover, playlist.title, "Плейлист", false, "chevron.right")
        case .podcast(let card): return (card.cover, card.title, "Подкаст", false, "chevron.right")
        }
    }

    var body: some View {
        let item = content
        Button(action: action) {
            HStack(spacing: 14) {
                CoverView(uri: item.cover, size: 76, corner: 12, round: item.round)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.scaled(size: 19, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Text(item.kind)
                        .font(.scaled(size: 14))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if item.symbol == "play.fill" {
                    let on = current
                    ZStack {
                        if on, now.playing {
                            PlayingBars(playing: true, size: 16, color: .black)
                                .transition(.scale.combined(with: .opacity))
                        } else {
                            PlayGlyph(playing: false, size: 15)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .foregroundStyle(Color.black)
                    .frame(width: 38, height: 38)
                    .background(Theme.accent, in: Circle())
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: on && now.playing)
                } else {
                    Image(systemName: item.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.dim)
                        .frame(width: 38, height: 38)
                }
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.97))
    }
}

private struct WrapLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? x, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
