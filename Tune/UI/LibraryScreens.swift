import SwiftUI

// MARK: - Коллекция

struct LibraryScreen: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var downloads: Downloads
    @ObservedObject private var now = Player.shared.now
    private var player: Player { Player.shared }
    @Environment(\.navigate) private var navigate
    @State private var creating = false
    @State private var importing = false
    @State private var name = ""
    @State private var playlistFilter = 0
    @State private var startingLikes = false
    @AppStorage("playlistsByName") private var byName = false
    @ObservedObject private var updater = Updater.shared

    private var isLikesActive: Bool {
        now.kind == "various" && now.name == "Мне нравится"
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let version = updater.latest {
                    Button {
                        navigate(.settings)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(Theme.accentText)
                            Text("Доступна версия \(version)")
                                .font(.scaled(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Spacer(minLength: 0)
                            Text("Обновить")
                                .font(.scaled(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.accentText)
                        }
                        .padding(14)
                        .glass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }

                HStack(spacing: 12) {
                    Button {
                        navigate(.likes)
                    } label: {
                        HStack(spacing: 12) {
                            SymbolCover(symbol: "heart.fill", colors: SymbolCover.likes, size: 58, corner: 14)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Мне нравится")
                                    .font(.scaled(size: 20, weight: .bold))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text(plural(session.likedIds.count, "трек", "трека", "треков"))
                                    .font(.scaled(size: 14))
                                    .foregroundStyle(Theme.dim)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        playLikes(shuffled: true)
                    } label: {
                        Image(systemName: "shuffle")
                            .accessibilityLabel("Перемешать «Мне нравится»")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 38, height: 38)
                            .background(Theme.raised, in: Circle())
                    }
                    .buttonStyle(PressStyle())
                    .disabled(session.likedIds.isEmpty || startingLikes)
                    .opacity(session.likedIds.isEmpty ? 0.45 : 1)

                    Button {
                        playLikes(shuffled: false)
                    } label: {
                        ZStack {
                            if isLikesActive && now.playing {
                                PlayingBars(playing: true, size: 15, color: .black)
                            } else {
                                PlayGlyph(playing: false, size: 15)
                                    .foregroundStyle(.black)
                            }
                        }
                        .frame(width: 38, height: 38)
                        .background(Theme.accent, in: Circle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(isLikesActive && now.playing ? "Пауза" : "Слушать «Мне нравится»")
                    .disabled(session.likedIds.isEmpty || startingLikes)
                    .opacity(session.likedIds.isEmpty ? 0.45 : 1)
                }
                .padding(12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 8)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    libraryTile("arrow.down.circle.fill", "Скачанные", downloadsValue.isEmpty ? "На устройстве" : downloadsValue, .downloads)
                    libraryTile("square.stack.fill", "Альбомы", session.likedAlbums.isEmpty ? "Коллекция" : "\(session.likedAlbums.count)", .likedAlbums)
                    libraryTile("music.mic", "Исполнители", session.likedArtists.isEmpty ? "Коллекция" : "\(session.likedArtists.count)", .likedArtists)
                    libraryTile("clock.arrow.circlepath", "История", "Недавние", .history)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        libraryChip("chart.bar.fill", "Статистика", nil, .stats)
                        libraryChip("mic", "Подкасты", nil, .likedPodcasts)
                        libraryChip("book", "Аудиокниги", nil, .likedBooks)
                        libraryChip("balloon", "Детям", nil, .kids)
                        libraryChip("calendar", "Концерты", nil, .concerts)
                        if !session.disliked.isEmpty {
                            libraryChip("hand.thumbsdown.fill", "Не нравится", "\(session.disliked.count)", .disliked)
                        }
                        libraryChip("person.crop.circle.badge.minus", "Скрытые", nil, .dislikedArtists)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
                .padding(.top, 8)

                HStack {
                    Text("Плейлисты")
                        .font(.scaled(size: 22, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Button {
                        byName.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                                .accessibilityLabel("Сортировка")
                                .font(.system(size: 12, weight: .semibold))
                            Text(byName ? "По названию" : "Недавние")
                                .font(.scaled(size: 14, weight: .medium))
                        }
                        .foregroundStyle(Theme.dim)
                        .padding(.trailing, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Menu {
                        Button {
                            name = ""
                            creating = true
                        } label: {
                            Label("Создать плейлист", systemImage: "plus")
                        }
                        Button {
                            importing = true
                        } label: {
                            Label("Импортировать плейлист", systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .accessibilityLabel("Добавить плейлист")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 36, height: 36)
                            .glass(in: Circle(), interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 20)
                .padding(.bottom, 10)

                if !session.playlists.isEmpty && !session.likedPlaylists.isEmpty {
                    HStack(spacing: 8) {
                        playlistFilterPill(0, "Все")
                        playlistFilterPill(1, "Мои")
                        playlistFilterPill(2, "Добавленные")
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }

                if session.playlists.isEmpty && session.likedPlaylists.isEmpty {
                    Text("Создайте плейлист или добавьте чужой в коллекцию — он появится здесь.")
                        .font(.scaled(size: 15))
                        .foregroundStyle(Theme.dim)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                }
                if playlistFilter != 2 {
                    ForEach(ordered(session.playlists)) { playlist in
                        playlistRow(playlist, own: true)
                    }
                }
                if playlistFilter != 1 {
                    ForEach(ordered(session.likedPlaylists)) { playlist in
                        playlistRow(playlist, own: false)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .themedScreenBackground(.library)
        .navigationTitle("Коллекция")
        .screenRefresh { await session.refresh(interactive: true) }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    navigate(.settings)
                } label: {
                    Image(systemName: "gearshape")
                        .accessibilityLabel("Настройки")
                }
            }
        }
        .alert("Новый плейлист", isPresented: $creating) {
            TextField("Название", text: $name)
            Button("Создать") {
                let title = name
                Task {
                    if let playlist = await session.createPlaylist(title) { navigate(.playlist(playlist)) }
                }
            }
            Button("Отмена", role: .cancel) {}
        }
        .sheet(isPresented: $importing) {
            PlaylistImportSheet { navigate(.playlist($0)) }
        }
    }

    private func ordered(_ list: [Playlist]) -> [Playlist] {
        byName ? list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending } : list
    }

    private func playlistFilterPill(_ tag: Int, _ title: String) -> some View {
        let on = playlistFilter == tag
        return Button {
            playlistFilter = tag
        } label: {
            Text(title)
                .font(.scaled(size: 13, weight: .semibold))
                .foregroundStyle(on ? Color.black : Theme.text)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(on ? Theme.accent : Theme.surface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func playlistRow(_ playlist: Playlist, own: Bool) -> some View {
        Button {
            navigate(.playlist(playlist))
        } label: {
            HStack(spacing: 12) {
                CoverView(uri: playlist.cover, size: 56, corner: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(playlist.title)
                        .font(.scaled(size: 16, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(own ? plural(playlist.count, "трек", "трека", "треков") : (playlist.count > 0 ? "Добавлен · \(plural(playlist.count, "трек", "трека", "треков"))" : "Добавлен в коллекцию"))
                        .font(.scaled(size: 14))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var downloadsValue: String {
        if !downloads.queue.isEmpty { return "ещё \(downloads.queue.count) в очереди" }
        return downloads.entries.isEmpty ? "" : "\(downloads.entries.count)"
    }

    private func libraryTile(_ icon: String, _ title: String, _ subtitle: String, _ route: Route) -> some View {
        Button {
            navigate(route)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 38, height: 38)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.scaled(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.scaled(size: 12))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.96))
    }

    private func libraryChip(_ icon: String, _ title: String, _ count: String?, _ route: Route) -> some View {
        Button {
            navigate(route)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .font(.scaled(size: 14, weight: .medium))
                if let count {
                    Text(count)
                        .font(.scaled(size: 13))
                        .foregroundStyle(Theme.dim)
                }
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 13)
            .frame(height: 36)
            .background(Theme.surface, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle(scale: 0.95))
    }

    private func playLikes(shuffled: Bool) {
        if !shuffled && isLikesActive {
            player.toggle()
            return
        }
        guard !startingLikes else { return }
        startingLikes = true
        Task {
            defer { startingLikes = false }
            if Demo.on {
                player.play(Demo.data.tracks, context: .various("Мне нравится"), shuffled: shuffled)
                return
            }
            let cached = await Task.detached(priority: .userInitiated) {
                Storage.load("likes-tracks.json", as: [Track].self)
            }.value ?? []
            let filteredCached = cached.filter { Settings.catalog || !TuneCatalogID.isSyntheticTrack($0.id) }
            var tracks = CatalogMerge.mergeTimedDesc(
                local: (session.catalogLikedTracksList() + session.localLikedTracks).map { (item: $0, date: $0.addedAt) },
                remote: filteredCached.map { (item: $0, date: $0.addedAt) },
                id: { $0.id }
            )
            if tracks.isEmpty && !Connectivity.shared.offline && !session.offline {
                let ids = Array(session.likedIds.prefix(60))
                if !ids.isEmpty {
                    tracks = (try? await API.shared.tracks(ids: ids)) ?? []
                }
            }
            if tracks.isEmpty {
                navigate(.likes)
            } else {
                player.play(tracks, context: .various("Мне нравится"), shuffled: shuffled)
            }
        }
    }
}

struct KidsScreen: View {
    @Environment(\.navigate) private var navigate
    @State private var blocks: [HomeBlock]?
    @State private var error: String?

    var body: some View {
        ScrollView {
            if let blocks, !blocks.isEmpty {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(blocks) { block in
                        Shelf(block.title, more: block.items.count > 3 ? { navigate(.block(block)) } : nil) {
                            ForEach(block.items) { item in
                                HomeCard(item: item)
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
            } else if let error {
                Placeholder(icon: "wifi.slash", title: "Не удалось загрузить раздел", text: error) {
                    Task { await load() }
                }
            } else if blocks != nil {
                Placeholder(icon: "balloon", title: "Подборок пока нет")
            } else {
                TilesSkeleton(height: 170)
                    .padding(.top, 16)
            }
        }
        .themedScreenBackground(.details)
        .navigationTitle("Детям")
        .navigationBarTitleDisplayMode(.inline)
        .task { if blocks == nil { await load() } }
        .screenRefresh { await load() }
    }

    private func load() async {
        error = nil
        do {
            let fresh = try await API.shared.kids()
            guard !Task.isCancelled else { return }
            blocks = fresh
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct DislikedArtistsScreen: View {
    @EnvironmentObject private var session: Session
    @Environment(\.navigate) private var navigate
    @State private var artists: [Card]?
    @State private var error: String?
    @State private var restoring = Set<String>()

    var body: some View {
        List {
            if let artists, !artists.isEmpty {
                ForEach(artists) { artist in
                    HStack(spacing: 14) {
                        Button {
                            navigate(.artist(artist.id, artist.title))
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(uri: artist.cover, size: 48, round: true)
                                Text(artist.title)
                                    .foregroundStyle(Theme.text)
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Button("Вернуть") { Task { await restore(artist) } }
                            .buttonStyle(.borderless)
                            .foregroundStyle(Theme.accentText)
                            .disabled(restoring.contains(artist.id))
                    }
                    .listRowBackground(Color.clear)
                }
            } else if let error {
                Placeholder(icon: "wifi.slash", title: "Не удалось загрузить", text: error) { Task { await load() } }
            } else if artists != nil {
                Placeholder(icon: "person.crop.circle.badge.minus", title: "Нет скрытых исполнителей")
            } else {
                RowsSkeleton(count: 5)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .themedScreenBackground(.details)
        .navigationTitle("Скрытые исполнители")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .screenRefresh { await load() }
        .onReceive(NotificationCenter.default.publisher(for: Uncensor.changed)) { _ in
            Task { await load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Session.catalogLibrarySynced)) { _ in
            Task { await load() }
        }
    }

    private func load() async {
        error = nil
        if session.profile == nil { await session.refresh() }
        guard let uid = session.profile?.uid else {
            error = "Войдите в аккаунт"
            return
        }
        do {
            let found = try await API.shared.dislikedArtists(uid: uid)
            guard !Task.isCancelled else { return }
            artists = found.filter { !restoring.contains($0.id) }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func restore(_ artist: Card) async {
        guard let uid = session.profile?.uid, restoring.insert(artist.id).inserted else { return }
        defer { restoring.remove(artist.id) }
        do {
            try await API.shared.setBlocked(uid: uid, artist: artist.id, blocked: false)
            guard session.profile?.uid == uid else { return }
            session.clearBlocked(artist.id)
            artists?.removeAll { $0.id == artist.id }
            session.show("\(artist.title) снова в рекомендациях")
        } catch {
            session.show("Не удалось вернуть исполнителя")
        }
    }
}

/// Выбор плейлиста, в который добавить трек.
struct PlaylistPicker: View {
    let tracks: [Track]

    init(track: Track) {
        tracks = [track]
    }

    init(tracks: [Track]) {
        self.tracks = tracks
    }

    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Button {
                    name = ""
                    creating = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus")
                            .accessibilityLabel("Создать")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(width: 50, height: 50)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Text("Новый плейлист")
                            .font(.scaled(size: 16, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                ForEach(session.playlists) { playlist in
                    let alreadyAdded = isContained(in: playlist)
                    Button {
                        if tracks.count == 1 && alreadyAdded {
                            let target = tracks[0]
                            Task {
                                if await session.remove(target, from: playlist) {
                                    session.show("Убрано из «\(playlist.title)»")
                                }
                            }
                            dismiss()
                        } else if tracks.count > 1 {
                            let existing = memberIDs(for: playlist)
                            let missing = tracks.filter { !existing.contains($0.id) }
                            if missing.isEmpty {
                                session.show("Уже в «\(playlist.title)»")
                            } else {
                                Task { await session.add(missing, to: playlist) }
                            }
                            dismiss()
                        } else {
                            Task { await session.add(tracks, to: playlist) }
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            CoverView(uri: playlist.cover, size: 50, corner: 10)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(playlist.title)
                                    .font(.scaled(size: 16, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text(plural(playlist.count, "трек", "трека", "треков"))
                                    .font(.scaled(size: 14))
                                    .foregroundStyle(Theme.dim)
                            }
                            Spacer(minLength: 8)
                            if alreadyAdded {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 20))
                                    .foregroundStyle(Theme.accentText)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .navigationTitle(tracks.count == 1 ? "Добавить в плейлист" : "Добавить в плейлист: \(tracks.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
            .task {
                await session.refreshPlaylistMembership()
            }
            .alert("Новый плейлист", isPresented: $creating) {
                TextField("Название", text: $name)
                Button("Создать") {
                    let title = name
                    Task {
                        if let playlist = await session.createPlaylist(title) {
                            await session.add(tracks, to: playlist)
                        }
                    }
                    dismiss()
                }
                Button("Отмена", role: .cancel) {}
            }
        }
        .tint(Theme.text)
        .presentationDetents([.medium, .large])
    }

    private func memberIDs(for playlist: Playlist) -> Set<String> {
        var ids = session.playlistTrackIds[playlist.id] ?? []
        if Settings.catalog {
            ids.formUnion(CatalogLibraryStore.shared.playlistTracks(owner: playlist.owner, kind: playlist.kind))
        }
        return ids
    }

    private func isContained(in playlist: Playlist) -> Bool {
        let ids = memberIDs(for: playlist)
        return !tracks.isEmpty && tracks.allSatisfy { ids.contains($0.id) }
    }
}

// MARK: - Альбомы и исполнители из коллекции

struct CardGridScreen: View {
    enum Kind {
        case albums, artists, podcasts, books

        var title: String {
            switch self {
            case .albums: return "Альбомы"
            case .artists: return "Исполнители"
            case .podcasts: return "Подкасты"
            case .books: return "Аудиокниги"
            }
        }

        var icon: String {
            switch self {
            case .albums: return "square.stack"
            case .artists: return "music.mic"
            case .podcasts: return "mic"
            case .books: return "book"
            }
        }

        func includes(_ card: Card) -> Bool {
            switch self {
            case .albums: return card.kind != "podcast" && card.kind != "audiobook"
            case .artists: return true
            case .podcasts: return card.kind == "podcast"
            case .books: return card.kind == "audiobook"
            }
        }
    }

    let kind: Kind

    @EnvironmentObject private var session: Session
    @State private var cards: [Card]?
    @State private var topArtists: [Card] = []
    @State private var error: String?
    /// 0 — как добавляли, 1 — по названию, 2 — по исполнителю.
    @AppStorage("albumSort") private var albumSort = 0
    @AppStorage("artistSort") private var artistSort = 0

    private var order: Int { kind == .artists ? artistSort : albumSort }

    private var sorted: [Card]? {
        guard let cards else { return nil }
        let shown = cards.filter(kind.includes)
        switch order {
        case 1: return shown.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case 2: return shown.sorted { $0.subtitle.localizedCaseInsensitiveCompare($1.subtitle) == .orderedAscending }
        default: return shown
        }
    }

    var body: some View {
        ScrollView {
            if kind == .artists && !topArtists.isEmpty {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text("Ваш топ месяца")
                        .font(.scaled(size: 22, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 16)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)], spacing: 20) {
                        ForEach(topArtists) { card in
                            HomeCard(item: .artist(card), size: 160)
                        }
                    }
                    .padding(.horizontal, 16)
                    if let liked = sorted, !liked.isEmpty {
                        Text("Вам нравятся")
                            .font(.scaled(size: 22, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)], spacing: 20) {
                            ForEach(liked) { card in
                                HomeCard(item: .artist(card), size: 160)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 16)
            } else if let cards = sorted {
                if cards.isEmpty {
                    Placeholder(icon: kind.icon, title: "Здесь пока пусто", text: "Нажмите на сердечко на странице, чтобы добавить её в коллекцию.")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)], spacing: 20) {
                        ForEach(cards) { card in
                            HomeCard(item: kind == .artists ? .artist(card) : .album(card), size: 160)
                        }
                    }
                    .padding(16)
                }
            } else if let error {
                Placeholder(icon: "wifi.slash", title: "Не удалось загрузить", text: error) {
                    Task { await load() }
                }
            } else {
                TilesSkeleton(height: 170)
                    .padding(.top, 16)
            }
        }
        .themedScreenBackground(.details)
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Сортировка", selection: kind == .artists ? $artistSort : $albumSort) {
                        Text("Недавно добавленные").tag(0)
                        Text(kind == .artists ? "По имени" : "По названию").tag(1)
                        if kind != .artists {
                            Text("По исполнителю").tag(2)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .accessibilityLabel("Сортировка")
                }
            }
        }
        .task { await load() }
        .screenRefresh { await load() }
        .onReceive(NotificationCenter.default.publisher(for: Uncensor.changed)) { _ in
            Task { await load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Session.catalogLibrarySynced)) { _ in
            Task { await load() }
        }
    }

    private func load() async {
        if error != nil { error = nil }
        let file = kind == .artists ? "liked-artists.json" : "liked-albums.json"
        if kind == .artists, !Demo.on, topArtists.isEmpty {
            let savedTop = await Task.detached(priority: .userInitiated) { Storage.load("top-artists.json", as: [Card].self) }.value
            if let savedTop, topArtists.isEmpty { topArtists = savedTop }
        }
        if cards == nil, !Demo.on {
            let saved = await Task.detached(priority: .userInitiated) { Storage.load(file, as: [Card].self) }.value
            if cards == nil, let saved {
                cards = saved.filter {
                    Settings.catalog || !(kind == .artists ? TuneCatalogID.isSyntheticArtist($0.id) : TuneCatalogID.isSyntheticAlbum($0.id))
                }
            }
        } else if !Settings.catalog, let current = cards {
            cards = current.filter { !(kind == .artists ? TuneCatalogID.isSyntheticArtist($0.id) : TuneCatalogID.isSyntheticAlbum($0.id)) }
        }
        if session.profile == nil {
            await session.refresh()
        }
        guard let uid = session.profile?.uid else {
            if cards == nil && topArtists.isEmpty { error = "Нет связи с Яндексом" }
            return
        }
        do {
            async let freshTop: [Card]? = kind == .artists ? (try? await API.shared.topArtists()) : nil
            let fresh = kind == .artists ? try await API.shared.likedArtists(uid: uid) : try await API.shared.likedAlbums(uid: uid)
            let resolvedTop = await freshTop
            guard !Task.isCancelled else { return }
            if cards != fresh { cards = fresh }
            if let resolvedTop {
                if topArtists != resolvedTop { topArtists = resolvedTop }
                if !Demo.on {
                    Task.detached(priority: .utility) { Storage.save(resolvedTop, "top-artists.json") }
                }
            }
            if !Demo.on {
                Task.detached(priority: .utility) { Storage.save(fresh, file) }
            }
        } catch {
            if Task.isCancelled { return }
            if cards == nil && topArtists.isEmpty {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// Все карточки полки главной сеткой.
struct ItemGridScreen: View {
    let title: String
    let items: [HomeItem]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(items) { item in
                    HomeCard(item: item, size: 160)
                }
            }
            .padding(16)
        }
        .themedScreenBackground(.details)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Настройки

struct SettingsScreen: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var downloads: Downloads
    @ObservedObject private var externalAudio = ExternalAudio.shared
    @ObservedObject private var iconManager = AppIconManager.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @Environment(\.navigate) private var navigate
    @State private var showVkLogin = false
    @State private var confirmDisconnectVk = false
    @State private var uncensor = Settings.uncensor
    @State private var catalog = Settings.catalog
    @State private var externalFallback = Settings.externalFallback
    @State private var appearance = Settings.appearance
    @AppStorage("minimizeMiniPlayer") private var minimizeMiniPlayer = true
    @State private var crossfade = Settings.crossfade
    @State private var lockscreenLikeButton = Settings.lockscreenLikeButton
    @State private var playerVideoBackground = Settings.playerVideoBackground
    @AppStorage(PlayerBarConfig.prefKey) private var rawBottomActions = ""
    @State private var lyricsExternal = Settings.lyricsExternal
    @State private var waveWheel = Settings.waveWheel
    @State private var waveWords = Settings.waveWords
    @State private var ownInWave = Settings.ownInWave
    @State private var restoredInWave = Settings.restoredInWave
    @State private var lyricsAlways = Settings.lyricsAlways
    @State private var lyricsLRCLIB = Settings.lyricsLRCLIB
    @State private var lyricsNetEase = Settings.lyricsNetEase
    @State private var lyricsNetEaseFirst = Settings.lyricsNetEaseFirst
    @State private var lyricsMirror = Settings.lyricsMirror
    /// nil — ещё не знаем, что сейчас в аккаунте.
    @State private var aiLess: Bool?
    @State private var normalize = Settings.normalize
    @State private var streamQuality = Settings.streamQuality
    @State private var downloadQuality = Settings.downloadQuality
    @State private var wifiOnly = Settings.wifiOnly
    @State private var autoLikes = Settings.autoLikes
    @State private var autoPlaylistsVersion = 0
    @State private var pickingAutoPlaylists = false
    @State private var offlineMode = Settings.offlineMode
    @State private var cacheBytes: Int64 = 0
    @State private var confirmLogout = false
    @State private var confirmRemove = false
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Form {
            if let version = updater.latest {
                Section {
                    Button("Обновить через AltStore") { updater.install(with: "altstore") }
                    Button("Обновить через SideStore") { updater.install(with: "sidestore") }
                    Button("Скачать файл .ipa") { updater.download() }
                } header: {
                    Text("Доступна версия \(version)")
                } footer: {
                    Text((updater.notes.isEmpty ? "" : updater.notes + "\n\n") + "Установка идёт поверх: вход, настройки и скачанная музыка сохраняются.")
                }
                .tint(Theme.accentText)
            }
            Section {
                HStack(spacing: 14) {
                    Text(String((session.profile?.name ?? "?").prefix(1)).uppercased())
                        .font(.scaled(size: 20, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 46, height: 46)
                        .background(Theme.accent, in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(session.profile?.name ?? "Аккаунт")
                            .font(.scaled(size: 17, weight: .semibold))
                        if let login = session.profile?.login, !login.isEmpty {
                            Text(login)
                                .font(.scaled(size: 14))
                                .foregroundStyle(Theme.dim)
                        }
                    }
                    Spacer(minLength: 8)
                    if let profile = session.profile {
                        Text(profile.plus ? "Плюс активен" : "Без Плюса")
                            .font(.scaled(size: 13, weight: .semibold))
                            .foregroundStyle(profile.plus ? Color.black : Theme.text)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(profile.plus ? Theme.accent : Theme.raised, in: Capsule())
                    }
                }
                .padding(.vertical, 4)
                ForEach(session.accounts.filter { $0.uid != session.profile?.uid }) { account in
                    Button {
                        session.switchTo(account)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "person.crop.circle")
                                .accessibilityLabel("Аккаунт")
                                .font(.system(size: 26))
                                .foregroundStyle(Theme.dim)
                                .frame(width: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(account.name.isEmpty ? account.login : account.name)
                                    .foregroundStyle(Theme.text)
                                Text("Переключиться")
                                    .font(.scaled(size: 13))
                                    .foregroundStyle(Theme.dim)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                }
                Button("Добавить аккаунт") { session.addAccount() }
                    .tint(Theme.accentText)
            } header: {
                Text("Аккаунт")
            } footer: {
                Text("Скачанная музыка общая для всех аккаунтов на этом устройстве. Без Плюса Яндекс отдаёт только отрывки треков.")
            }
            Section {
                Toggle("Без цензуры", isOn: $uncensor)
                    .tint(Theme.accentText)
            } footer: {
                Text("Вместо версий с вырезанными словами играют оригинальные — из открытого списка FckCensor. Треки, удалённые из Яндекса, но оставшиеся в списке, снова доступны.")
            }
            Section {
                Toggle("Каталог Tune", isOn: $catalog)
                    .tint(Theme.accentText)
            } footer: {
                Text("Дополнительные треки, альбомы, исполнители и плейлисты из каталога Tune. У таких треков значок T.")
            }
            Section {
                Toggle("Искать недоступные треки", isOn: $externalFallback)
                    .tint(Theme.accentText)
                Button {
                    if externalAudio.vkAccountName != nil {
                        confirmDisconnectVk = true
                    } else {
                        showVkLogin = true
                    }
                } label: {
                    HStack {
                        Text("ВКонтакте")
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 8)
                        Text(externalAudio.vkAccountName ?? "Подключить")
                            .foregroundStyle(externalAudio.vkAccountName != nil ? Theme.accentText : Theme.dim)
                            .lineLimit(1)
                    }
                }
            } header: {
                Text("Другие сервисы")
            } footer: {
                Text("Недоступные в Яндекс Музыке треки автоматически ищутся во ВКонтакте, открытых музыкальных каталогах и SoundCloud по исполнителю, названию и длительности. Функция экспериментальная: срабатывает не для всех треков, иногда может найтись другая версия. Для некоторых источников может понадобиться VPN или прокси.")
            }
            Section("Оформление") {
                Picker("Тема", selection: $appearance) {
                    Text("Как в системе").tag(0)
                    Text("Тёмная").tag(1)
                    Text("Светлая").tag(2)
                }
                NavigationLink {
                    ThemeSettingsScreen()
                } label: {
                    HStack {
                        Text("Темы оформления")
                        Spacer()
                        Text(themeManager.summaryTitle)
                            .foregroundStyle(Theme.dim)
                    }
                }
                NavigationLink {
                    AppIconSettingsView()
                } label: {
                    HStack {
                        Text("Иконка приложения")
                        Spacer()
                        Text(iconManager.current.displayTitle)
                            .foregroundStyle(Theme.dim)
                    }
                }
                if #available(iOS 26.1, *) {
                    Toggle("Сворачивать мини-плеер при прокрутке", isOn: $minimizeMiniPlayer)
                        .tint(Theme.accentText)
                }
            }
            Section {
                Picker("Плавный переход", selection: $crossfade) {
                    Text("Выключен").tag(0)
                    Text("Авто").tag(-1)
                    Text("3 секунды").tag(3)
                    Text("5 секунд").tag(5)
                    Text("8 секунд").tag(8)
                }
                Toggle("Выравнивать громкость", isOn: $normalize)
                    .tint(Theme.accentText)
                NavigationLink {
                    PlayerButtonsSettingsView()
                } label: {
                    HStack {
                        Text("Кнопки в плеере")
                        Spacer()
                        Text(plural(PlayerBarConfig.parse(rawBottomActions).count, "кнопка", "кнопки", "кнопок"))
                            .foregroundStyle(Theme.dim)
                    }
                }
                Toggle("Кнопка «Нравится» на экране блокировки", isOn: $lockscreenLikeButton)
                    .tint(Theme.accentText)
                Toggle("Видеофон в плеере", isOn: $playerVideoBackground)
                    .tint(Theme.accentText)
            } header: {
                Text("Воспроизведение")
            } footer: {
                Text("«Авто» — как в Tune Native: переход по точкам, которые Яндекс размечает для каждого трека, не дольше 6 секунд; в волнах-сетах — по их сведению. Треки без разметки, в том числе свои и без цензуры, перетекают ровно за 4 секунды. Выравнивание приводит треки к одной громкости по данным Яндекса, а у скачанных без них — по самому файлу.")
            }
            Section {
                Button { navigate(.devices) } label: {
                    Label("Устройства Яндекс Музыки", systemImage: "hifispeaker.and.homepod")
                }
            }
            Section {
                Toggle(isOn: $waveWheel) {
                    setting("Колесо волны", "Подсказки волн по настроению, жанру и артистам под Моей волной")
                }
                Toggle(isOn: $waveWords) {
                    setting("Слова в волне", "Короткие факты о треках от ИИ под Моей волной")
                }
                Toggle(isOn: $ownInWave) {
                    setting("Свои треки в «Моей волне»", "Загруженные вами треки из «Мне нравится» иногда попадаются в волне, но не два раза подряд и без повторов")
                }
                Toggle(isOn: $restoredInWave) {
                    setting("Удалённые треки в «Моей волне»", "Треки, которые Яндекс удалил, а «Без цензуры» вернул, попадаются в волне по вашему вкусу: Tune сам оценивает исполнителей по лайкам, пропускам и похожим. Не чаще одного на 10–15 треков, без повторов неделю")
                }
            } header: {
                Text("Моя волна")
            }
            .tint(Theme.accentText)
            Section {
                Toggle("Меньше ИИ", isOn: Binding(get: { aiLess ?? false }, set: { setAILess($0) }))
                    .disabled(aiLess == nil)
            } header: {
                Text("Рекомендации")
            } footer: {
                Text("В рекомендациях будет реже встречаться музыка, созданная с помощью ИИ")
            }
            .tint(Theme.accentText)
            Section {
                Toggle("Синхронный текст из LRCLIB и NetEase", isOn: $lyricsExternal)
                if lyricsExternal {
                    Toggle("LRCLIB", isOn: $lyricsLRCLIB)
                    Toggle("NetEase Cloud Music", isOn: $lyricsNetEase)
                    Toggle("Сначала NetEase", isOn: $lyricsNetEaseFirst)
                    Toggle("Предпочитать синхронный текст из внешних баз", isOn: $lyricsAlways)
                    if lyricsLRCLIB {
                        TextField("Зеркало LRCLIB", text: $lyricsMirror, prompt: Text("Зеркало LRCLIB, например lrclib.example.com"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.done)
                            .onSubmit { downloads.resumeAssets() }
                    }
                }
            } header: {
                Text("Текст песен")
            } footer: {
                Text("Tune сначала проверяет Яндекс, затем по очереди включённые внешние базы. Поиск заканчивается, когда найден подходящий синхронный текст. Если включено предпочтение внешних баз, текст Яндекса остаётся запасным вариантом. Скачанный текст доступен без сети.")
            }
            .tint(Theme.accentText)
            Section("Качество звука") {
                Picker("При прослушивании", selection: $streamQuality) {
                    qualities
                }
                Picker("При скачивании", selection: $downloadQuality) {
                    qualities
                }
            }
            Section {
                Toggle("Только по Wi-Fi", isOn: $wifiOnly)
                Toggle("Скачивать «Мне нравится»", isOn: $autoLikes)
                Toggle("Скачивать свои плейлисты", isOn: Binding(
                    get: {
                        _ = autoPlaylistsVersion
                        return Settings.anyOwnAutoDownload(ownPlaylists: session.playlists, ownUid: session.profile?.uid)
                    },
                    set: { enabled in
                        Settings.setAutoOwnPlaylists(enabled, ownPlaylists: session.playlists)
                        autoPlaylistsVersion += 1
                        if enabled {
                            Task { await downloads.syncPlaylists() }
                        }
                    }
                ))
                Button {
                    pickingAutoPlaylists = true
                } label: {
                    HStack {
                        Text("Плейлисты для автоскачивания")
                            .foregroundStyle(Theme.text)
                        Spacer()
                        Text({
                            _ = autoPlaylistsVersion
                            return Settings.ownAutoDownloadSummary(ownPlaylists: session.playlists, ownUid: session.profile?.uid)
                        }())
                            .foregroundStyle(Theme.dim)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.dim)
                    }
                }
                Toggle("Офлайн-режим", isOn: $offlineMode)
            } header: {
                Text("Загрузки")
            } footer: {
                Text("С включённым «Только по Wi-Fi» загрузки в сотовой сети ждут в очереди. Треки, добавленные в «Мне нравится» и выбранные свои плейлисты, скачиваются автоматически. В офлайн-режиме в списках сразу показано только скачанное.")
            }
            .tint(Theme.accentText)
            Section {
                Button {
                    navigate(.storage)
                } label: {
                    HStack {
                        Text("Скачанная музыка")
                        Spacer()
                        Text(Storage.sizeText(downloads.totalBytes))
                            .foregroundStyle(Theme.dim)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.dim)
                    }
                }
                LabeledContent("Кэш", value: Storage.sizeText(cacheBytes))
                Button("Очистить кэш") {
                    Storage.clear(Storage.stream)
                    Storage.clear(Storage.images)
                    cacheBytes = 0
                }
                Button("Удалить всю скачанную музыку", role: .destructive) {
                    confirmRemove = true
                }
                .disabled(downloads.entries.isEmpty)
            } header: {
                Text("Память")
            } footer: {
                Text("Скачанная музыка хранится в памяти приложения и не удаляется системой. Кэш iOS может очистить сама, если место закончится.")
            }
            Section {
                Button("Что нового") {
                    navigate(.changes)
                }
                Button("Журнал ошибок") {
                    navigate(.log)
                }
                LabeledContent("Версия", value: Self.version)
            }
            Section {
                Button("Выйти из аккаунта", role: .destructive) {
                    confirmLogout = true
                }
            }
        }
        .scrollContentBackground(.hidden)
        .themedScreenBackground(.details)
        .navigationTitle("Настройки")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: uncensor) { value in
            Settings.uncensor = value
            // В кэше потока могли остаться файлы другой версии трека.
            Storage.clear(Storage.stream)
            Uncensor.shared.notifyChanged()
            if value {
                Task { await Uncensor.shared.refresh() }
            }
        }
        .onChange(of: catalog) { value in
            Settings.catalog = value
            Storage.clear(Storage.stream)
            Uncensor.shared.notifyChanged()
            if value {
                Task { await Uncensor.shared.refreshCatalog() }
            }
        }
        .onChange(of: externalFallback) { value in
            Settings.externalFallback = value
            if !value { ExternalAudio.shared.clearActive() }
            Uncensor.shared.notifyChanged()
        }
        .sheet(isPresented: $showVkLogin) {
            VkLoginSheet()
        }
        .confirmationDialog("Отключить ВКонтакте?", isPresented: $confirmDisconnectVk, titleVisibility: .visible) {
            Button("Выйти", role: .destructive) {
                ExternalAudio.shared.clearVkSession()
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Поиск и воспроизведение треков из ВКонтакте будут отключены.")
        }
        .onChange(of: appearance) { value in
            Settings.appearance = value
            Appearance.apply()
        }
        .onChange(of: crossfade) { Settings.crossfade = $0 }
        .onChange(of: lyricsExternal) {
            Settings.lyricsExternal = $0
            downloads.resumeAssets()
        }
        .onChange(of: waveWheel) { Settings.waveWheel = $0 }
        .onChange(of: waveWords) { Settings.waveWords = $0 }
        .onChange(of: ownInWave) { Settings.ownInWave = $0 }
        .onChange(of: restoredInWave) { Settings.restoredInWave = $0 }
        .onChange(of: lyricsAlways) {
            Settings.lyricsAlways = $0
            downloads.resumeAssets()
        }
        .onChange(of: lyricsLRCLIB) {
            Settings.lyricsLRCLIB = $0
            downloads.resumeAssets()
        }
        .onChange(of: lyricsNetEase) {
            Settings.lyricsNetEase = $0
            downloads.resumeAssets()
        }
        .onChange(of: lyricsNetEaseFirst) {
            Settings.lyricsNetEaseFirst = $0
            downloads.resumeAssets()
        }
        .onChange(of: lyricsMirror) { Settings.lyricsMirror = $0 }
        .task { if aiLess == nil { aiLess = try? await API.shared.aiReduction() } }
        .onChange(of: normalize) { value in
            Settings.normalize = value
            Player.shared.settingsChanged()
        }
        .onChange(of: lockscreenLikeButton) { Settings.lockscreenLikeButton = $0 }
        .onChange(of: playerVideoBackground) { Settings.playerVideoBackground = $0 }
        .onChange(of: streamQuality) { Settings.streamQuality = $0 }
        .onChange(of: downloadQuality) { Settings.downloadQuality = $0 }
        .onChange(of: offlineMode) {
            Settings.offlineMode = $0
            Player.shared.connectivityChanged()
            Ynison.shared.updateConnection()
            if !$0 {
                downloads.settingsChanged()
                session.syncRestoredLikes()
            }
        }
        .onChange(of: wifiOnly) { value in
            Settings.wifiOnly = value
            downloads.settingsChanged()
        }
        .onChange(of: autoLikes) { value in
            Settings.autoLikes = value
            guard value else { return }
            Task {
                // Список лайков, сохранённый с прошлого открытия «Мне нравится».
                let cached = await Task.detached { Storage.load("likes-tracks.json", as: [Track].self) }.value ?? []
                downloads.auto(cached.filter { session.isLiked($0.id) })
            }
        }
        .task {
            cacheBytes = await Task.detached { Storage.size(of: Storage.stream) + Storage.size(of: Storage.images) }.value
        }
        .alert("Выйти из аккаунта?", isPresented: $confirmLogout) {
            Button("Отмена", role: .cancel) {}
            Button("Выйти", role: .destructive) { session.logout() }
        } message: {
            Text("Скачанная музыка останется на устройстве.")
        }
        .alert("Удалить всю скачанную музыку?", isPresented: $confirmRemove) {
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) { downloads.removeAll() }
        }
        .sheet(isPresented: $pickingAutoPlaylists) {
            AutoDownloadPlaylistsSheet {
                autoPlaylistsVersion += 1
            }
        }
    }

    /// Переключатель с пояснением под названием, как в настройках Tune Native.
    private func setting(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(detail)
                .font(.scaled(size: 13))
                .foregroundStyle(Theme.dim)
        }
    }

    private func setAILess(_ value: Bool) {
        let before = aiLess
        aiLess = value
        Task {
            do {
                try await API.shared.setAIReduction(value)
            } catch {
                aiLess = before
                session.show("Не удалось изменить настройку")
            }
        }
    }

    static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "\(short) (\(build))"
    }

    @ViewBuilder private var qualities: some View {
        Text("Высокое").tag("lossless")
        Text("Обычное").tag("nq")
        Text("Экономное").tag("lq")
    }
}

private struct AutoDownloadPlaylistsSheet: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var downloads: Downloads
    @Environment(\.dismiss) private var dismiss
    @State private var version = 0
    let onChanged: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if session.playlists.isEmpty {
                    Placeholder(icon: "music.note.list", title: "Нет своих плейлистов", text: "Создайте плейлист, чтобы включить его автоскачивание.")
                } else {
                    ForEach(session.playlists) { playlist in
                        let enabled = {
                            _ = version
                            return Settings.isAutoDownloadPlaylist(playlist, ownUid: session.profile?.uid)
                        }()
                        Button {
                            let next = !enabled
                            Settings.setAutoDownloadPlaylist(
                                playlist,
                                enabled: next,
                                ownPlaylists: session.playlists,
                                ownUid: session.profile?.uid
                            )
                            version += 1
                            onChanged()
                            if next {
                                Task {
                                    if let tracks = try? await API.shared.playlistTracks(playlist) {
                                        downloads.download(tracks)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(uri: playlist.cover, size: 50, corner: 10)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.title)
                                        .font(.scaled(size: 16, weight: .medium))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                    Text(plural(playlist.count, "трек", "трека", "треков"))
                                        .font(.scaled(size: 14))
                                        .foregroundStyle(Theme.dim)
                                }
                                Spacer(minLength: 8)
                                if enabled {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 20))
                                        .foregroundStyle(Theme.accentText)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .navigationTitle("Плейлисты для автоскачивания")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .tint(Theme.text)
        .presentationDetents([.medium, .large])
    }
}

/// Журнал ошибок: его можно скопировать и прислать разработчику.
struct LogScreen: View {
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Ошибок не было." : text)
                .font(.scaled(size: 12, design: .monospaced))
                .foregroundStyle(text.isEmpty ? Theme.dim : Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .textSelection(.enabled)
        }
        .themedScreenBackground(.details)
        .navigationTitle("Журнал ошибок")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(copied ? "Скопировано" : "Скопировать") {
                    UIPasteboard.general.string = "Tune \(SettingsScreen.version)\n\(text)"
                    copied = true
                }
                .disabled(text.isEmpty)
            }
        }
        .onAppear { text = Log.shared.text }
    }
}

struct PlayerButtonsSettingsView: View {
    @AppStorage(PlayerBarConfig.prefKey) private var rawActions = ""

    private var active: [PlayerBottomAction] {
        PlayerBarConfig.parse(rawActions)
    }

    private var remaining: [PlayerBottomAction] {
        var list: [PlayerBottomAction] = []
        if !active.contains(.playlist) { list.append(.playlist) }
        for item in PlayerBottomAction.allCases where item != .playlist && !active.contains(item) {
            list.append(item)
        }
        return list
    }

    private func save(_ next: [PlayerBottomAction]) {
        rawActions = PlayerBarConfig.serialize(next)
    }

    var body: some View {
        Form {
            Section {
                Group {
                    if active.count <= 6 {
                        HStack(spacing: 0) {
                            ForEach(Array(active.enumerated()), id: \.element.id) { index, action in
                                if index > 0 { Spacer(minLength: 4) }
                                Image(systemName: action.systemImage)
                                    .font(.system(size: 19, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .frame(width: 40, height: 38)
                            }
                        }
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(active) { action in
                                    Image(systemName: action.systemImage)
                                        .font(.system(size: 19, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .frame(width: 40, height: 38)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } header: {
                Text("Предпросмотр")
            }

            Section {
                ForEach(active) { action in
                    HStack(spacing: 12) {
                        Image(systemName: action.systemImage)
                            .font(.system(size: 17))
                            .foregroundStyle(Theme.accentText)
                            .frame(width: 24)
                        Text(action.label)
                            .foregroundStyle(Theme.text)
                        Spacer()
                        if active.count > 1 {
                            Button {
                                save(active.filter { $0 != action })
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.red)
                                    .font(.system(size: 18))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .onMove { source, destination in
                    var next = active
                    next.move(fromOffsets: source, toOffset: destination)
                    save(next)
                }
            } header: {
                Text("На панели")
            } footer: {
                Text("Перетаскивайте строки за правый край, чтобы менять порядок кнопок. Если кнопок больше 6, панель прокручивается горизонтально.")
            }

            if !remaining.isEmpty {
                Section("Можно добавить") {
                    ForEach(remaining) { action in
                        Button {
                            save(active + [action])
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: action.systemImage)
                                    .font(.system(size: 17))
                                    .foregroundStyle(Theme.dim)
                                    .frame(width: 24)
                                Text(action.label)
                                    .foregroundStyle(Theme.text)
                                Spacer()
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Theme.accentText)
                                    .font(.system(size: 18))
                            }
                        }
                    }
                }
            }

            if active != PlayerBarConfig.defaults {
                Section {
                    Button("Сбросить по умолчанию") {
                        save(PlayerBarConfig.defaults)
                    }
                    .foregroundStyle(Theme.accentText)
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Кнопки в плеере")
        .navigationBarTitleDisplayMode(.inline)
    }
}
