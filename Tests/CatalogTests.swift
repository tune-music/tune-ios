import Foundation

private func assertCheck(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    if !condition() {
        fputs("FAIL (\(file):\(line)): \(message)\n", stderr)
        exit(1)
    }
}

@main
struct CatalogTests {
    static func main() async throws {
        testSyntheticIDs()
        testCoverURL()
        testSettingsDefaultAndToggle()
        testCatalogMergeSearchAndBadgeRules()
        try testCatalogLibraryRoundtrip()
        testCatalogLibraryStoreVisibilityAndPreservation()
        try testTrackCodableBackwardCompatibility()
        await testExternalLyricsSkipsYandexForSyntheticTrack()
        testSyncWireVectorAndGrammar()
        testSyncShardsAndPartialSafety()
        try testSyncLWWMergesAndLegacyMigration()
        try testSyncHistorySectionAndMerge()
        testTimedMergeChronologicalOrder()
        testAudioAnalyzerAndProfileMoods()
        testWaveV2ContextAndCatalogIsolation()
        testSyntheticWaveSeedResolution()
        testChronologicalHistoryMerge()
        testAudioRevAndCacheTagDetection()
        testCatalogLifecycleRedirectsAndPruning()
        testCrossfadePlanner()
        print("Catalog unit checks passed")
    }

    private static func testSyntheticIDs() {
        assertCheck(TuneCatalogID.isSyntheticTrack("9000000001"), "9000000001 must be synthetic track")
        assertCheck(TuneCatalogID.isSyntheticTrack("9000000123"), "64-bit synthetic track ID must parse")
        assertCheck(!TuneCatalogID.isSyntheticTrack("9000000000"), "Boundary 9000000000 is not synthetic track")
        assertCheck(!TuneCatalogID.isSyntheticTrack("123456"), "Regular Yandex track is not synthetic")
        assertCheck(!TuneCatalogID.isSyntheticTrack("ugc-1"), "UGC ID is not synthetic")

        assertCheck(TuneCatalogID.isSyntheticAlbum("900000001"), "900000001 must be synthetic album")
        assertCheck(!TuneCatalogID.isSyntheticAlbum("900000000"), "Boundary 900000000 is not synthetic album")
        assertCheck(!TuneCatalogID.isSyntheticAlbum("9000000001"), "Track ID must not be synthetic album")

        assertCheck(TuneCatalogID.isSyntheticArtist("90000001"), "90000001 must be synthetic artist")
        assertCheck(!TuneCatalogID.isSyntheticArtist("90000000"), "Boundary 90000000 is not synthetic artist")
        assertCheck(!TuneCatalogID.isSyntheticArtist("900000001"), "Album ID must not be synthetic artist")

        assertCheck(TuneCatalogID.isSyntheticPlaylist("9000001"), "9000001 must be synthetic playlist")
        assertCheck(!TuneCatalogID.isSyntheticPlaylist("9000000"), "Boundary 9000000 is not synthetic playlist")
    }

    private static func testCoverURL() {
        let direct = "https://github.com/tune-music/tune-catalog-data/releases/download/c/cover.jpg"
        assertCheck(Cover.url(direct, side: 400)?.absoluteString == direct, "Full https URL must not be mangled")

        let httpDirect = "http://example.com/cover.png"
        assertCheck(Cover.url(httpDirect, side: 200)?.absoluteString == httpDirect, "Full http URL must not be mangled")

        let yandexTemplate = "avatars.yandex.net/get-music-content/123/abc/%%"
        assertCheck(
            Cover.url(yandexTemplate, side: 400)?.absoluteString == "https://avatars.yandex.net/get-music-content/123/abc/400x400",
            "Yandex template without scheme must expand %% and prepend https://"
        )

        let yandexFull = "https://avatars.yandex.net/get-music-content/123/abc/%%"
        assertCheck(
            Cover.url(yandexFull, side: 800)?.absoluteString == "https://avatars.yandex.net/get-music-content/123/abc/800x800",
            "Yandex template with https:// must expand %%"
        )

        let protocolRelative = "//avatars.yandex.net/get-music-content/123/abc/%%"
        assertCheck(
            Cover.url(protocolRelative, side: 200)?.absoluteString == "https://avatars.yandex.net/get-music-content/123/abc/200x200",
            "Protocol-relative URI must prepend https:"
        )

        assertCheck(Cover.url(nil, side: 200) == nil, "nil cover must return nil")
        assertCheck(Cover.url("   ", side: 200) == nil, "Blank cover must return nil")
    }

    private static func testSettingsDefaultAndToggle() {
        let defaults = UserDefaults.standard
        let hadKey = defaults.object(forKey: "catalog")
        defer {
            if let hadKey {
                defaults.set(hadKey, forKey: "catalog")
            } else {
                defaults.removeObject(forKey: "catalog")
            }
        }

        defaults.removeObject(forKey: "catalog")
        assertCheck(Settings.catalog == true, "Settings.catalog must default to true")
        Settings.catalog = false
        assertCheck(Settings.catalog == false, "Settings.catalog must persist false")
        Settings.catalog = true
        assertCheck(Settings.catalog == true, "Settings.catalog must persist true")
    }

    private static func testCatalogMergeSearchAndBadgeRules() {
        let fckRoot: [String: Any] = [
            "sources": [[
                "tracks": [
                    "1": ["title": "Из Fck"],
                    "2": ["title": "Только Fck"]
                ],
                "tracksStorages": [[
                    "urlTemplate": "https://fck.org/%%.mp3",
                    "trackIds": [1, 2]
                ]]
            ]]
        ]

        let catalogRoot: [String: Any] = [
            "sources": [[
                "tracks": [
                    "1": ["title": "Из Tune"],
                    "555": ["title": "Родной трек в дополненном альбоме"],
                    "9000000001": [
                        "title": "Камен",
                        "artists": [["id": 90000001, "name": "Ёжик"]],
                        "durationMs": 186000
                    ]
                ],
                "albums": [
                    "900000001": [
                        "title": "Первый альбом",
                        "coverUri": "https://cdn.example.org/album.jpg",
                        "artists": [["id": 90000001, "name": "Ёжик"]],
                        "volumes": [["555", "9000000001"]]
                    ]
                ],
                "artists": [
                    "90000001": ["name": "Ёжик", "description": "Инди"]
                ],
                "playlists": [
                    "9000001": [
                        "title": "Подборка дня",
                        "coverUri": "https://cdn.example.org/playlist.jpg",
                        "tracks": ["9000000001"]
                    ]
                ],
                "artistsInsertions": [
                    "90000001": ["tracks": ["9000000001"], "albums": ["900000001"]],
                    "100": ["tracks": ["9000000001"], "albums": ["900000001"]]
                ],
                "tracksStorages": [[
                    "urlTemplate": "https://github.com/tune-music/tune-catalog-data/releases/download/audio-1/%%.mp3",
                    "tracks": [
                        "1": ["url": "1", "durationMs": 1000],
                        "9000000001": ["url": "9000000001", "durationMs": 186000]
                    ]
                ]]
            ]]
        ]

        let merged = CatalogIndex.parseMerged(catalog: catalogRoot, fck: fckRoot)
        assertCheck(merged.tracks["1"]?["title"] as? String == "Из Tune", "Catalog metadata must override FckCensor")
        assertCheck(
            merged.files["1"] == "https://github.com/tune-music/tune-catalog-data/releases/download/audio-1/1.mp3",
            "Catalog audio stream must override FckCensor"
        )
        assertCheck(merged.files["2"] == "https://fck.org/2.mp3", "FckCensor-only audio must stay available")
        assertCheck(merged.files["555"] == nil, "Track 555 without storage must have no file")
        assertCheck(
            merged.tracks["9000000001"]?["coverUri"] as? String == "https://cdn.example.org/album.jpg",
            "Catalog track without coverUri must inherit full https album cover"
        )
        assertCheck(
            merged.inserts["100"]?.tracks == ["9000000001"] && merged.inserts["100"]?.albums == ["900000001"],
            "artistsInsertions must preserve synthetic track and album IDs"
        )

        let state = CatalogState()
        let initialVersion = state.version
        state.setFck(fckRoot)
        state.setCatalog(catalogRoot)
        assertCheck(state.version > initialVersion, "CatalogState version must increment on updates")

        // Критичное правило значков: «T» — только при наличии файла в catalogList.files,
        // замок — только у FckCensor и НЕ у треков каталога Tune.
        assertCheck(state.isCatalogTrack("9000000001", catalogEnabled: true), "Synthetic catalog track with file must be catalog track")
        assertCheck(!state.hasFckCensor("9000000001", uncensorEnabled: true, catalogEnabled: true), "Catalog track must not have FckCensor badge")
        assertCheck(state.isCatalogTrack("1", catalogEnabled: true), "Overridden track in catalog files must have T badge")
        assertCheck(!state.hasFckCensor("1", uncensorEnabled: true, catalogEnabled: true), "FckCensor badge must exclude catalog tracks")
        assertCheck(!state.isCatalogTrack("555", catalogEnabled: true), "Native Yandex track in supplemented album must NOT get T badge")
        assertCheck(!state.hasFckCensor("555", uncensorEnabled: true, catalogEnabled: true), "Track 555 must not get FckCensor badge")
        assertCheck(!state.isCatalogTrack("2", catalogEnabled: true), "FckCensor-only track must not get T badge")
        assertCheck(state.hasFckCensor("2", uncensorEnabled: true, catalogEnabled: true), "FckCensor-only track must get FckCensor badge")

        // Поиск по каталогу (треки, альбомы, исполнители, плейлисты) при включенном каталоге.
        let hits = state.search("камен", tracks: true, albums: true, artists: true, playlists: true, uncensorEnabled: true, catalogEnabled: true)
        assertCheck(hits.tracks.count == 1 && hits.tracks[0]["id"].idText == "9000000001", "Track search must find synthetic track")
        assertCheck(state.search("ежик", tracks: true, albums: true, artists: true, playlists: true, uncensorEnabled: true, catalogEnabled: true).artists.count == 1, "Artist search must find synthetic artist")
        assertCheck(state.search("первый", tracks: true, albums: true, artists: true, playlists: true, uncensorEnabled: true, catalogEnabled: true).albums.count == 1, "Album search must find synthetic album")
        assertCheck(state.search("подборка", tracks: true, albums: true, artists: true, playlists: true, uncensorEnabled: true, catalogEnabled: true).playlists.count == 1, "Playlist search must find synthetic playlist")

        // Независимые переключатели: Каталог выключен, Без цензуры включено.
        assertCheck(!state.isCatalogTrack("1", catalogEnabled: false), "T badge must turn off when catalog is disabled")
        assertCheck(state.hasFckCensor("1", uncensorEnabled: true, catalogEnabled: false), "FckCensor badge must appear for shared track when catalog is disabled")
        let disabledHits = state.search("камен", tracks: true, albums: true, artists: true, playlists: true, uncensorEnabled: true, catalogEnabled: false)
        assertCheck(disabledHits.tracks.isEmpty && disabledHits.artists.isEmpty && disabledHits.playlists.isEmpty, "Catalog search must be empty when catalog is disabled")

        // Независимые переключатели: Без цензуры выключено, Каталог включён.
        assertCheck(state.isCatalogTrack("1", catalogEnabled: true), "Catalog track must stay enabled when uncensor is off")
        assertCheck(!state.hasFckCensor("2", uncensorEnabled: false, catalogEnabled: true), "FckCensor track must be hidden when uncensor is off")
        assertCheck(state.search("камен", tracks: true, albums: true, artists: true, playlists: true, uncensorEnabled: false, catalogEnabled: true).tracks.count == 1, "Catalog search must still work when uncensor is off")

        // Обе настройки выключены.
        assertCheck(state.current(uncensorEnabled: false, catalogEnabled: false) == nil, "Merged list must be nil when both toggles are off")

        // Синтетический исполнитель и плейлист.
        let artist = state.catalogArtist("90000001", uncensorEnabled: true, catalogEnabled: true)
        assertCheck(artist?.json["name"].string == "Ёжик", "Synthetic artist name mismatch")
        assertCheck(artist?.trackIDs == ["9000000001"], "Synthetic artist tracks mismatch")
        assertCheck(artist?.albumIDs == ["900000001"], "Synthetic artist albums mismatch")

        let playlist = state.catalogPlaylist("9000001", catalogEnabled: true)
        assertCheck(playlist?.trackIDs == ["9000000001"], "Synthetic playlist tracks mismatch")

        // Дополненный альбом Яндекса: проверка порядка volumes (родной трек + синтетический)
        // и отсутствия значка «T» у родного трека Яндекса внутри того же диска.
        let supplementedRoot: [String: Any] = [
            "sources": [[
                "tracks": [
                    "555": ["title": "Родной трек"],
                    "9000000002": ["title": "Доп. трек", "durationMs": 120000]
                ],
                "albums": [
                    "777": [
                        "title": "Альбом Яндекса",
                        "volumes": [["555", "9000000002"]]
                    ]
                ],
                "tracksStorages": [[
                    "urlTemplate": "https://cdn.example.org/%%.mp3",
                    "trackIds": ["9000000002"]
                ]]
            ]]
        ]
        let suppState = CatalogState()
        suppState.setCatalog(supplementedRoot)
        let suppAlbum = suppState.catalogAlbum("777", uncensorEnabled: true, catalogEnabled: true)
        assertCheck(suppAlbum?["title"].string == "Альбом Яндекса", "Supplemented album metadata must be returned")
        let disk = suppState.volumes(album: "777", uncensorEnabled: true, catalogEnabled: true)?.first ?? []
        assertCheck(disk == ["555", "9000000002"], "Supplemented album volumes must preserve native + synthetic order")
        assertCheck(!suppState.isCatalogTrack("555", catalogEnabled: true), "Native track inside supplemented album must NOT have T badge")
        assertCheck(suppState.isCatalogTrack("9000000002", catalogEnabled: true), "Inserted catalog track with file must have T badge")
    }

    private static func testCatalogLibraryStoreVisibilityAndPreservation() {
        let defaults = UserDefaults.standard
        let prevCatalog = defaults.object(forKey: "catalog")
        defer {
            if let prevCatalog { defaults.set(prevCatalog, forKey: "catalog") }
            else { defaults.removeObject(forKey: "catalog") }
        }
        let uid = "test-catalog-store-\(UUID().uuidString)"
        let store = CatalogLibraryStore.shared
        store.load(uid: uid)
        defer {
            store.clearInMemory()
            Storage.remove("catalog-library-\(Storage.hash(uid)).json")
        }

        Settings.catalog = true
        store.setTrackLiked("9000000001", true)
        store.setTrackDisliked("9000000002", true)
        store.setAlbumLiked("900000001", true)
        store.setArtistLiked("90000001", true)
        store.setArtistDisliked("90000002", true)
        store.setPlaylistLiked("9000001", true)
        store.addPlaylistTracks(["9000000001"], owner: uid, kind: "10")

        assertCheck(store.likedTracks == ["9000000001"], "Store must return likedTracks when enabled")
        assertCheck(store.playlistTracks(owner: uid, kind: "10") == ["9000000001"], "Store must return playlistTracks when enabled")

        Settings.catalog = false
        assertCheck(store.likedTracks.isEmpty, "Store must hide likedTracks when catalog disabled")
        assertCheck(store.dislikedTracks.isEmpty, "Store must hide dislikedTracks when catalog disabled")
        assertCheck(store.likedAlbums.isEmpty, "Store must hide likedAlbums when catalog disabled")
        assertCheck(store.likedArtists.isEmpty, "Store must hide likedArtists when catalog disabled")
        assertCheck(store.dislikedArtists.isEmpty, "Store must hide dislikedArtists when catalog disabled")
        assertCheck(store.likedPlaylists.isEmpty, "Store must hide likedPlaylists when catalog disabled")
        assertCheck(store.playlistTracks(owner: uid, kind: "10").isEmpty, "Store must hide playlistTracks when catalog disabled")

        Settings.catalog = true
        store.load(uid: uid)
        assertCheck(store.likedTracks == ["9000000001"], "Persisted likedTracks must be preserved on re-enable")
        assertCheck(store.dislikedTracks == ["9000000002"], "Persisted dislikedTracks must be preserved")
        assertCheck(store.likedAlbums == ["900000001"], "Persisted likedAlbums must be preserved")
        assertCheck(store.likedArtists == ["90000001"], "Persisted likedArtists must be preserved")
        assertCheck(store.dislikedArtists == ["90000002"], "Persisted dislikedArtists must be preserved")
        assertCheck(store.likedPlaylists == ["9000001"], "Persisted likedPlaylists must be preserved")
        assertCheck(store.playlistTracks(owner: uid, kind: "10") == ["9000000001"], "Persisted playlistTracks must be preserved")
    }

    private static func testCatalogLibraryRoundtrip() throws {
        var lib = CatalogLibrary()
        lib.setTrackLiked("9000000001", true)
        lib.setTrackLiked("9000000002", true)
        assertCheck(lib.likedTracks == ["9000000002", "9000000001"], "Track likes should insert newest first")
        lib.setTrackDisliked("9000000002", true)
        assertCheck(lib.likedTracks == ["9000000001"], "Disliking a liked track must remove its like")
        assertCheck(lib.dislikedTracks == ["9000000002"], "Disliked track must be recorded")

        lib.setArtistLiked("90000001", true)
        lib.setArtistDisliked("90000001", true)
        assertCheck(lib.likedArtists.isEmpty && lib.dislikedArtists == ["90000001"], "Disliking artist must clear artist like")

        lib.setAlbumLiked("900000001", true)
        lib.setPlaylistLiked("9000001", true)

        let added = lib.addPlaylistTracks(["9000000001", "9000000002"], to: "user:1")
        assertCheck(added == 2, "Should report 2 newly added playlist tracks")
        assertCheck(lib.playlistTracks["user:1"] == ["9000000001", "9000000002"], "Playlist tracks order mismatch")

        lib.movePlaylistTrack("9000000002", in: "user:1", before: "9000000001")
        assertCheck(lib.playlistTracks["user:1"] == ["9000000002", "9000000001"], "Playlist reorder before target failed")

        let removed = lib.removePlaylistTrack("9000000001", from: "user:1")
        assertCheck(removed && lib.playlistTracks["user:1"] == ["9000000002"], "Playlist remove failed")

        lib.setPin("album:900000001", pinned: true)

        let encoded = try JSONEncoder().encode(lib)
        let decoded = try JSONDecoder().decode(CatalogLibrary.self, from: encoded)
        assertCheck(decoded == lib, "CatalogLibrary Codable roundtrip must preserve all fields")
    }

    private static func testTrackCodableBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "id": "123",
          "title": "Track",
          "artists": "Artist",
          "artistList": [{"id": "10", "name": "Artist"}],
          "durationMs": 180000,
          "albumTitle": "Album",
          "explicit": false,
          "hasLyrics": false,
          "unavailable": false,
          "uncensored": false
        }
        """
        let legacyTrack = try JSONDecoder().decode(Track.self, from: Data(legacyJSON.utf8))
        assertCheck(legacyTrack.catalog == nil && !legacyTrack.isCatalog, "Legacy Track JSON must decode with isCatalog == false")

        let catalogJSON = """
        {
          "id": "9000000001",
          "title": "Камен",
          "artists": "Ёжик",
          "artistList": [{"id": "90000001", "name": "Ёжик"}],
          "durationMs": 186000,
          "albumTitle": "Первый альбом",
          "explicit": false,
          "hasLyrics": false,
          "unavailable": false,
          "uncensored": false,
          "catalog": true
        }
        """
        let catalogTrack = try JSONDecoder().decode(Track.self, from: Data(catalogJSON.utf8))
        assertCheck(catalogTrack.isCatalog && !catalogTrack.isPrivate, "Synthetic catalog track must have isCatalog == true and isPrivate == false")
    }

    private static func testExternalLyricsSkipsYandexForSyntheticTrack() async {
        let synthetic = Track(
            id: "9000000001",
            title: "Камен",
            version: nil,
            artists: "Ёжик",
            artistList: [ArtistRef(id: "90000001", name: "Ёжик")],
            durationMs: 186_000,
            cover: nil,
            albumId: "900000001",
            albumTitle: "Первый альбом",
            explicit: false,
            hasLyrics: false,
            unavailable: false,
            uncensored: false,
            batch: nil,
            loudness: nil,
            peak: nil,
            fade: nil,
            mixFade: nil,
            ugc: false,
            catalog: true
        )
        let opts = ExternalLyrics.Options(external: true, always: false, lrclib: true, netease: true, neteaseFirst: false, mirror: "")
        var yandexCalled = false
        var lrclibCalled = false
        let (result, complete) = await ExternalLyrics.find(
            synthetic,
            options: opts,
            yandex: { _ in
                yandexCalled = true
                return LyricsText(lines: [], authors: nil, source: LyricsText.yandex)
            },
            lrclib: { _ in
                lrclibCalled = true
                return LyricsText(lines: [LyricLine(id: 0, time: 1.0, text: "Строка")], authors: nil, source: "LRCLIB")
            },
            netease: { _ in nil }
        )
        assertCheck(!yandexCalled, "Yandex lyrics API must not be called for synthetic catalog track")
        assertCheck(lrclibCalled && complete && result.source == "LRCLIB", "External LRCLIB must run for synthetic catalog track")
    }

    private static func testSyncWireVectorAndGrammar() {
        let ts: Int64 = 1_795_795_000
        var lib = CatalogLibrary()
        lib.setTrackLiked("9000000046", true, now: ts)
        lib.setAlbumLiked("900000001", true, now: ts)
        lib.setArtistLiked("90000002", true, now: ts)
        lib.addPlaylistTracks(["9000000046", "9000000004"], to: "1005", atEnd: true, now: ts)

        let encoded = TuneSyncCodec.encode(lib, now: ts)
        assertCheck(
            encoded == "L:+1a@1l17w8;A:+1@1l17w8;R:+2@1l17w8;P:1005@1l17w8=1a.4",
            "Shared tune-sync:v1 test vector mismatch: got \(encoded)"
        )

        let decoded = TuneSyncCodec.decode(encoded, uid: "555")
        assertCheck(decoded != nil, "Encoded shared vector must decode cleanly")
        assertCheck(decoded?.likedTracks == ["9000000046"], "Decoded likedTracks mismatch")
        assertCheck(decoded?.likedAlbums == ["900000001"], "Decoded likedAlbums mismatch")
        assertCheck(decoded?.likedArtists == ["90000002"], "Decoded likedArtists mismatch")
        assertCheck(decoded?.playlistTracks["555:1005"] == ["9000000046", "9000000004"], "Decoded playlistTracks with uid prefix mismatch")

        // Пин несинтетического плейлиста + 30-дневная очистка tombstones.
        var full = CatalogLibrary()
        full.setPin("album:900000001", pinned: true, now: ts)
        full.setPin("playlist:555:1005", pinned: true, now: ts)
        full.setTrackLiked("9000000001", true, now: ts)
        full.setTrackLiked("9000000002", false, now: ts - 2_592_001)
        full.setTrackLiked("9000000003", false, now: ts - 2_592_000)

        let prunedPayload = TuneSyncCodec.encode(full, now: ts)
        assertCheck(!prunedPayload.contains("-2@"), "Tombstone older than 30 days must be pruned")
        assertCheck(prunedPayload.contains("-3@"), "Tombstone at exactly 30 days must be kept")
        assertCheck(prunedPayload.contains("N:") && prunedPayload.contains("+album:1@") && prunedPayload.contains("+playlist:~555:1005@"), "Pins encoding mismatch: \(prunedPayload)")

        let decodedPins = TuneSyncCodec.decode(prunedPayload)
        assertCheck(Set(decodedPins?.pins ?? []) == Set(["album:900000001", "playlist:555:1005"]), "Pins roundtrip failed")
    }

    private static func testSyncShardsAndPartialSafety() {
        let baseTs: Int64 = 1_795_795_000
        var big = CatalogLibrary()
        for i in 1...60 {
            big.setTrackLiked("\(9_000_000_000 + i)", true, now: baseTs + Int64(i))
            big.setAlbumLiked("\(900_000_000 + i)", true, now: baseTs + Int64(i))
        }
        let payload = TuneSyncCodec.encode(big, uid: "1", now: baseTs + 100)
        assertCheck(payload.utf16.count > 900, "Payload must be large enough to require multi-shard split")

        let specs = TuneSyncCodec.buildShards(payload: payload)
        assertCheck(specs.count >= 3, "Expected >= 3 shards, got \(specs.count)")
        assertCheck(specs[0].title == "Tune Sync", "Shard 0 title must be Tune Sync")
        assertCheck(specs[1].title == "Tune Sync 2", "Shard 1 title must be Tune Sync 2")
        for spec in specs {
            assertCheck(spec.description.utf16.count <= 490, "Shard \(spec.index) exceeded 490 UTF-16 chars: \(spec.description.utf16.count)")
            assertCheck(spec.description.unicodeScalars.count <= 490, "Shard \(spec.index) exceeded 490 Unicode scalars")
        }

        let playlists = specs.map {
            Playlist(owner: "1", kind: "\(2000 + $0.index)", title: $0.title, count: 0, cover: nil, description: $0.description, customCover: true)
        }
        let parsed = TuneSyncCodec.parseRemoteShards(playlists, uid: "1")
        if case .ready(let libs, let dup, _) = parsed {
            assertCheck(!dup && libs.count == 1, "Shards must reassemble cleanly without false duplicate flag")
            assertCheck(libs[0].likedTracks.count == 60 && libs[0].likedAlbums.count == 60, "Reassembled library counts mismatch")
        } else {
            assertCheck(false, "Expected .ready from valid shards")
        }

        let missingPart2 = playlists.filter { $0.title != "Tune Sync 2" }
        if case .incomplete = TuneSyncCodec.parseRemoteShards(missingPart2, uid: "1") {
            // Expected
        } else {
            assertCheck(false, "Missing shard must return .incomplete")
        }

        // Дубликат 1/1 от гонки первого создания не должен терять данные второго устройства.
        let pA = Playlist(owner: "1", kind: "1001", title: "Tune Sync", count: 0, cover: nil, description: "\(TuneSyncCodec.shardHeader(index: 0))\n\n[tune-sync:v1:1/1:L:+1@1l17w8]", customCover: true)
        let pB = Playlist(owner: "1", kind: "1002", title: "Tune Sync", count: 0, cover: nil, description: "\(TuneSyncCodec.shardHeader(index: 0))\n\n[tune-sync:v1:1/1:L:+2@1l17w9]", customCover: true)
        if case .ready(let dupLibs, let dupDetected, let cleanup) = TuneSyncCodec.parseRemoteShards([pB, pA], uid: "1") {
            assertCheck(dupDetected && cleanup && dupLibs.count == 2, "Duplicate 1/1 shards must flag cleanup and return both payloads")
        } else {
            assertCheck(false, "Expected .ready for duplicate 1/1 shards")
        }
    }

    private static func testSyncLWWMergesAndLegacyMigration() throws {
        var devA = CatalogLibrary()
        devA.setTrackLiked("9000000001", true, now: 1_795_795_010)
        devA.setTrackLiked("9000000003", true, now: 1_795_795_011)
        devA.addPlaylistTracks(["9000000001"], to: "1:1005", atEnd: true, now: 1_795_795_010)

        var devB = CatalogLibrary()
        devB.setTrackLiked("9000000002", true, now: 1_795_795_012)
        devB.setTrackLiked("9000000003", false, now: 1_795_795_015)
        devB.clearPlaylist("1:1005", now: 1_795_795_020)

        let res = CatalogLibrary.merge(local: devA, remote: devB, now: 1_795_795_030)
        assertCheck(res.changedLocal, "Merge must report changedLocal")
        assertCheck(res.merged.likedTracks == ["9000000002", "9000000001"], "LWW merge result mismatch: \(res.merged.likedTracks)")
        assertCheck(res.merged.playlistTracks["1:1005"] == nil, "Cleared remote playlist with newer ts must clear local")

        assertCheck(TuneSyncCodec.isSyncPlaylist(title: "Tune Sync", description: nil), "Tune Sync title must be detected")
        assertCheck(TuneSyncCodec.isSyncPlaylist(title: "Tune Sync 2", description: nil), "Tune Sync 2 must be detected")
        assertCheck(TuneSyncCodec.isSyncPlaylist(title: "Tune Sync 12", description: nil) == false, "Regex allows [2-9]\\d*, Tune Sync 12 starts with 1 without envelope")
        assertCheck(TuneSyncCodec.isSyncPlaylist(title: "Переименованный", description: "Текст\n\n[tune-sync:v1:1/1:]"), "Envelope marker must detect renamed sync playlist")
        assertCheck(!TuneSyncCodec.isSyncPlaylist(title: "Tune Sync 1", description: nil), "Tune Sync 1 must not match")
        assertCheck(!TuneSyncCodec.isSyncPlaylist(title: "Любимое", description: nil), "Normal playlist must not match")

        // Наследуемый JSON без *Meta полей должен мигрировать с ts = now - index.
        let legacyStoreJSON = """
        {
          "likedTracks": ["9000000009", "9000000005"],
          "playlistTracks": {"1:50": ["9000000009"]}
        }
        """
        var legacy = try JSONDecoder().decode(CatalogLibrary.self, from: Data(legacyStoreJSON.utf8))
        let didMigrate = legacy.ensureMigrated(now: 1_795_795_100)
        assertCheck(didMigrate, "Legacy CatalogLibrary must migrate untimestamped items")
        assertCheck(legacy.likedTracksMeta["9000000009"]?.ts == 1_795_795_100 && legacy.likedTracksMeta["9000000005"]?.ts == 1_795_795_099, "Migrated order timestamps must preserve array order")
        assertCheck(legacy.playlistMeta["1:50"] == 1_795_795_100, "Migrated playlist timestamp must be set")

        // Обратная совместимость Playlist (старый JSON и 5-аргументный инициализатор).
        let legacyPlaylist = Playlist(owner: "1", kind: "2", title: "Mix", count: 3, cover: nil)
        assertCheck(legacyPlaylist.description == nil && legacyPlaylist.customCover == nil, "5-arg Playlist init must work cleanly")
        let decodedPlaylist = try JSONDecoder().decode(Playlist.self, from: Data("{\"owner\":\"1\",\"kind\":\"2\",\"title\":\"Mix\",\"count\":3}".utf8))
        assertCheck(decodedPlaylist == legacyPlaylist, "Legacy Playlist JSON decode must match")
    }

    private static func testSyncHistorySectionAndMerge() throws {
        let ts: Int64 = 1_795_795_000
        var lib = CatalogLibrary()
        assertCheck(!lib.hasActiveData, "Empty CatalogLibrary must not have active data")
        lib.recordHistory("9000000046", now: ts - 10)
        lib.recordHistory("555", now: ts)
        assertCheck(lib.hasActiveData, "History-only CatalogLibrary must report hasActiveData")

        let wire = TuneSyncCodec.encode(lib, uid: "42", now: ts)
        assertCheck(wire == "H:~555@1l17w8,1a@1l17vy", "History wire vector mismatch: \(wire)")

        let decoded = TuneSyncCodec.decode(wire, uid: "42")
        assertCheck(decoded?.historyEntries.map(\.id) == ["555", "9000000046"], "Decoded history IDs mismatch")
        assertCheck(decoded?.history["555"] == ts && decoded?.history["9000000046"] == ts - 10, "Decoded history timestamps mismatch")

        // Forward-compatible unknown section must not fail decoding.
        let withUnknown = TuneSyncCodec.decode("\(wire);Z:future123", uid: "42")
        assertCheck(withUnknown?.history["555"] == ts, "Unknown future section must be ignored safely")

        var older = CatalogLibrary()
        older.recordHistory("9000000046", now: ts - 5)
        older.recordHistory("555", now: ts - 100)
        let merged = CatalogLibrary.merge(local: older, remote: lib, now: ts)
        assertCheck(merged.changedLocal, "History merge with newer remote timestamp must report changedLocal")
        assertCheck(merged.merged.history["555"] == ts && merged.merged.history["9000000046"] == ts - 5, "History merge must keep max timestamp per track")

        var capped = CatalogLibrary()
        for i in 1...120 {
            capped.recordHistory("\(9_000_000_000 + i)", now: ts + Int64(i))
        }
        assertCheck(capped.historyEntries.count == TuneSyncCodec.maxHistoryEntries, "History must cap at 100 entries")
        assertCheck(capped.historyEntries.first?.id == "9000000120" && capped.historyEntries.last?.id == "9000000021", "History cap must keep newest 100 entries")

        let codableRoundtrip = try JSONDecoder().decode(CatalogLibrary.self, from: JSONEncoder().encode(capped))
        assertCheck(codableRoundtrip == capped, "CatalogLibrary Codable roundtrip must preserve history")

        // Раздел T: время прослушивания треков Яндекса для кросс-девайсной истории.
        var rtLib = CatalogLibrary()
        assertCheck(rtLib.recordRemotePlayTime("100", now: ts - 10) && rtLib.recordRemotePlayTime("200", now: ts), "Remote play time recording failed")
        assertCheck(rtLib.hasActiveData, "Remote play times alone must report hasActiveData")
        let rtWire = TuneSyncCodec.encode(rtLib, uid: "42", now: ts)
        assertCheck(rtWire == "T:~200@1l17w8,~100@1l17vy", "Remote play times wire mismatch: \(rtWire)")
        let rtDecoded = TuneSyncCodec.decode(rtWire, uid: "42")
        assertCheck(rtDecoded?.remotePlayTimes == ["200": ts, "100": ts - 10], "Decoded remotePlayTimes mismatch")

        var rtOther = CatalogLibrary()
        rtOther.recordRemotePlayTime("200", now: ts - 50)
        rtOther.recordRemotePlayTime("300", now: ts + 5)
        let rtMerged = CatalogLibrary.merge(local: rtOther, remote: rtLib, now: ts)
        assertCheck(rtMerged.changedLocal && rtMerged.merged.remotePlayTimes["200"] == ts && rtMerged.merged.remotePlayTimes["300"] == ts + 5, "Merged remotePlayTimes mismatch")

        var rtCapped = CatalogLibrary()
        for i in 1...40 {
            rtCapped.recordRemotePlayTime("\(10_000 + i)", now: ts + Int64(i))
        }
        assertCheck(rtCapped.remotePlayTimes.count == TuneSyncCodec.maxRemotePlayTimes, "remotePlayTimes must cap at 25")
        assertCheck(rtCapped.remotePlayTimes["10040"] != nil && rtCapped.remotePlayTimes["10016"] != nil && rtCapped.remotePlayTimes["10015"] == nil, "remotePlayTimes cap must keep newest 25")
        let rtCodable = try JSONDecoder().decode(CatalogLibrary.self, from: JSONEncoder().encode(rtCapped))
        assertCheck(rtCodable.remotePlayTimes == rtCapped.remotePlayTimes, "CatalogLibrary Codable roundtrip must preserve remotePlayTimes")
    }

    private static func testTimedMergeChronologicalOrder() {
        let localLikes = [("9001", Date(timeIntervalSince1970: 2000)), ("9002", Date(timeIntervalSince1970: 1000))]
        let remoteLikes: [(item: String, date: Date?)] = [
            ("1", Date(timeIntervalSince1970: 3000)),
            ("2", Date(timeIntervalSince1970: 1500)),
            ("3", Date(timeIntervalSince1970: 500)),
        ]
        let merged = CatalogMerge.mergeTimedDesc(
            local: localLikes.map { (item: $0.0, date: Optional($0.1)) },
            remote: remoteLikes.map { (item: $0.item, date: $0.date) },
            id: { $0 }
        )
        assertCheck(merged == ["1", "9001", "2", "9002", "3"], "Timed likes merge order mismatch: \(merged)")

        let ascPlaylist = CatalogMerge.mergeTimedPlaylist(
            local: [(item: "9001", date: Date(timeIntervalSince1970: 2500))],
            remote: [
                (item: "10", date: Date(timeIntervalSince1970: 1000)),
                (item: "20", date: Date(timeIntervalSince1970: 2000)),
                (item: "30", date: Date(timeIntervalSince1970: 3000)),
            ],
            forceDesc: false,
            id: { $0 }
        )
        assertCheck(ascPlaylist == ["10", "20", "9001", "30"], "Ascending playlist merge mismatch: \(ascPlaylist)")

        let likesPlaylist = CatalogMerge.mergeTimedPlaylist(
            local: [(item: "9001", date: Date(timeIntervalSince1970: 2500))],
            remote: [
                (item: "30", date: Date(timeIntervalSince1970: 3000)),
                (item: "20", date: Date(timeIntervalSince1970: 2000)),
                (item: "10", date: Date(timeIntervalSince1970: 1000)),
            ],
            forceDesc: true,
            id: { $0 }
        )
        assertCheck(likesPlaylist == ["30", "9001", "20", "10"], "Likes playlist merge mismatch: \(likesPlaylist)")
    }

    private static func testAudioAnalyzerAndProfileMoods() {
        let sr = 16_000
        let calm = StreamingAudioAnalyzer(channels: 1, sampleRate: sr)
        for i in 0..<(12 * sr) {
            calm.pushSample(0.05 * sinf(2.0 * Float.pi * 330.0 * Float(i) / Float(sr)))
        }
        guard let calmProf = calm.finalizeProfile() else {
            assertCheck(false, "Expected valid calm AudioProfile")
            return
        }
        assertCheck(calmProf.bass < 0.40, "Expected low bass for calm tone, got \(calmProf.bass)")
        assertCheck(calmProf.mood == .calm || calmProf.mood == .sad, "Expected calm/sad mood, got \(calmProf.mood)")

        let heavy = StreamingAudioAnalyzer(channels: 1, sampleRate: sr)
        for i in 0..<(12 * sr) {
            let s = 0.65 * sinf(2.0 * Float.pi * 65.0 * Float(i) / Float(sr))
                + 0.15 * sinf(2.0 * Float.pi * 3200.0 * Float(i) / Float(sr))
            heavy.pushSample(min(1, max(-1, s)))
        }
        guard let heavyProf = heavy.finalizeProfile() else {
            assertCheck(false, "Expected valid heavy AudioProfile")
            return
        }
        assertCheck(heavyProf.bass > 0.50, "Expected heavy bass, got \(heavyProf.bass)")
        assertCheck(heavyProf.vocal != nil, "Expected v2 vocal score")
        assertCheck(heavyProf.timbre?.count == 12, "Expected 12-band v2 timbre vector, got \(heavyProf.timbre?.count ?? 0)")

        let vec = [Float](repeating: 0.288, count: 12)
        let parsed = AudioProfile(json: [
            "v": 2,
            "energy": 0.25,
            "bass": 0.20,
            "brightness": 0.30,
            "tempo": 84,
            "pulse": 0.25,
            "mood": "sad",
            "vocal": 0.65,
            "timbre": vec
        ])
        assertCheck(parsed?.mood == .sad && parsed?.bass == 0.20, "AudioProfile JSON parse mismatch")
        assertCheck(parsed?.vocal == 0.65 && parsed?.timbre?.count == 12, "AudioProfile v2 vocal/timbre JSON parse mismatch")
        if let parsed, let sim = parsed.timbreSimilarity(to: parsed) {
            assertCheck(sim > 0.99, "Self timbre similarity must be ~1.0, got \(sim)")
        } else {
            assertCheck(false, "Expected non-nil timbreSimilarity")
        }
        let avg = AudioProfile.average([calmProf, heavyProf])
        assertCheck(avg?.vocal != nil && avg?.timbre?.count == 12, "AudioProfile.average must preserve vocal and 12-band timbre")
    }

    private static func testWaveV2ContextAndCatalogIsolation() {
        let root: [String: Any] = [
            "sources": [[
                "tracks": [
                    "9000000002": [
                        "title": "Фанк",
                        "genres": ["local-indie"],
                        "language": "russian",
                        "year": 2012,
                        "similarArtists": ["5399221"],
                        "audioProfile": [
                            "v": 2,
                            "energy": 0.666,
                            "bass": 0.779,
                            "brightness": 0.405,
                            "tempo": 126.3,
                            "pulse": 0.467,
                            "mood": "active",
                            "vocal": 0.916,
                            "timbre": [0.3, 0.4, 0.2, 0.3, 0.1, -0.1, -0.2, -0.2, -0.1, -0.1, -0.3, -0.5]
                        ]
                    ],
                    "29863097": [
                        "title": "Black Siemens",
                        "audioProfile": [
                            "energy": 0.8,
                            "bass": 0.8,
                            "brightness": 0.5,
                            "tempo": 130,
                            "pulse": 0.6
                        ]
                    ]
                ],
                "tracksStorages": [[
                    "urlTemplate": "https://cdn.example.org/%%.mp3",
                    "trackIds": ["9000000002", "29863097"]
                ]]
            ]]
        ]
        let state = CatalogState()
        state.setCatalog(root)
        let waveIDs = state.catalogWaveTrackIDs(catalogEnabled: true)
        assertCheck(waveIDs == ["9000000002"], "catalogWaveTrackIDs must include only synthetic IDs, got \(waveIDs)")
        assertCheck(state.catalogAudioProfile("29863097", catalogEnabled: true) == nil, "Real Yandex replacement must never return catalog audioProfile")
        let prof = state.catalogAudioProfile("9000000002", catalogEnabled: true)
        assertCheck(prof?.timbre?.count == 12 && prof?.vocal != nil, "Synthetic track must load v2 audioProfile")

        let recentTrack = Track(
            id: "100",
            title: "Wave",
            version: nil,
            artists: "Artist",
            artistList: [ArtistRef(id: "453589", name: "Artist")],
            durationMs: 180_000,
            cover: nil,
            albumId: nil,
            albumTitle: "",
            explicit: false,
            hasLyrics: false,
            unavailable: false,
            uncensored: false,
            batch: nil,
            loudness: nil,
            peak: nil,
            fade: nil,
            mixFade: nil,
            ugc: false,
            genres: ["rusrock"],
            waveBpm: 128,
            waveEnergy: 0.70
        )
        let ctx = WaveContext.fromSeeds(
            ["genre:rusrock", "settingLanguage:without-words", "epoch:twenty-tens"],
            recentProfiles: prof.map { [$0] } ?? [],
            recentTracks: [recentTrack],
            repelledArtists: ["pharaoh"],
            repelledGenres: ["rusrap"]
        )
        assertCheck(!ctx.blockedWave && ctx.targetLanguage == .instrumental, "without-words must map to .instrumental without blocking wave")
        assertCheck(ctx.targetGenres.contains("rusrock"), "Expected genre:rusrock seed")
        assertCheck(ctx.targetEpoch == 2010...2019, "Expected 2010...2019 epoch")
        assertCheck(ctx.recentGenres["rusrock"] != nil && abs((ctx.yandexEnergy ?? 0) - 0.70) < 0.01 && ctx.yandexBpm == 128, "Recent Yandex trackParameters mismatch")
        assertCheck(ctx.repelledArtists.contains("pharaoh") && ctx.repelledGenres.contains("rusrap"), "Repelled state mismatch")
        assertCheck(waveGenreFamily("local-indie") == "rock", "Expected local-indie to map to rock family")
    }

    private static func testSyntheticWaveSeedResolution() {
        let fckRoot: [String: Any] = [
            "sources": [[
                "tracks": ["9000000002": ["title": "Old"]],
                "tracksStorages": [[
                    "urlTemplate": "https://fck.example.org/%%.mp3",
                    "trackIds": ["9000000002"]
                ]]
            ]]
        ]
        let catRoot: [String: Any] = [
            "sources": [[
                "tracks": [
                    "9000000002": [
                        "title": "Real Artist Synthetic",
                        "artists": [["id": 453589, "name": "Валентин Стрыкало"]],
                        "similarArtists": ["5399221", "6721519", "2419090", "6371054"],
                        "genres": ["local-indie"],
                        "language": "russian",
                        "audioProfile": ["energy": 0.35, "bass": 0.25, "brightness": 0.3, "tempo": 92, "pulse": 0.3, "mood": "sad"]
                    ],
                    "9000000003": [
                        "title": "Similar Artist Synthetic",
                        "artists": [["id": 90000001, "name": "Syn Artist"]],
                        "similarArtists": ["5399221", "6721519"]
                    ],
                    "9000000004": [
                        "title": "Genre Only Synthetic",
                        "artists": [["id": 90000001, "name": "Syn Artist"]],
                        "genres": ["local-indie"],
                        "language": "russian",
                        "audioProfile": ["energy": 0.85, "bass": 0.75, "brightness": 0.55, "tempo": 128, "pulse": 0.72, "mood": "active"]
                    ]
                ],
                "albums": [
                    "900000001": [
                        "title": "Syn Album",
                        "artists": [["id": 90000001, "name": "Syn Artist"]],
                        "volumes": [["9000000004"]]
                    ]
                ],
                "artists": [
                    "90000001": ["name": "Syn Artist"]
                ],
                "artistsInsertions": [
                    "90000001": ["tracks": ["9000000003"], "albums": ["900000001"]]
                ],
                "tracksStorages": [[
                    "urlTemplate": "https://cat.example.org/%%.mp3",
                    "trackIds": ["9000000002", "9000000003", "9000000004"]
                ]]
            ]]
        ]
        let state = CatalogState()
        state.setFck(fckRoot)
        state.setCatalog(catRoot)

        let t1 = state.resolveWaveSeeds(["track:9000000002"], uncensorEnabled: true, catalogEnabled: true, randomInt: { _ in 0 })
        assertCheck(
            t1.synthetic
                && t1.yandexSeeds.contains("artist:453589")
                && t1.yandexSeeds.contains("settingMoodEnergy:sad")
                && t1.yandexSeeds.contains("settingLanguage:russian")
                && t1.yandexSeeds.filter { $0.hasPrefix("artist:") }.count == 3
                && t1.simpleSeeds == ["artist:453589"]
                && t1.excludedTrackIDs == ["9000000002"]
                && (t1.targetEnergy ?? 0) > 0.3,
            "Track with real artist + mood/similar mismatch: \(t1)"
        )

        let t2 = state.resolveWaveSeeds(["track:9000000003"], uncensorEnabled: true, catalogEnabled: true, randomInt: { _ in 0 })
        assertCheck(
            t2.synthetic && t2.yandexSeeds.contains("artist:5399221") && t2.excludedTrackIDs == ["9000000003"],
            "Track with similarArtists mismatch: \(t2)"
        )

        let t3 = state.resolveWaveSeeds(["track:9000000004"], uncensorEnabled: true, catalogEnabled: true, randomInt: { _ in 0 })
        assertCheck(
            t3.synthetic
                && t3.yandexSeeds.contains("genre:local-indie")
                && t3.yandexSeeds.contains("settingMoodEnergy:active")
                && t3.yandexSeeds.contains("settingLanguage:russian")
                && t3.fallbackSeeds.contains("user:onyourwave"),
            "Genre + active mood seeds mismatch: \(t3)"
        )

        let alb = state.resolveWaveSeeds(["album:900000001"], uncensorEnabled: true, catalogEnabled: true, randomInt: { _ in 0 })
        assertCheck(alb.synthetic && alb.yandexSeeds.contains("genre:local-indie") && alb.excludedTrackIDs.isEmpty, "Synthetic album seed mismatch: \(alb)")

        let art = state.resolveWaveSeeds(["artist:90000001"], uncensorEnabled: true, catalogEnabled: true, randomInt: { _ in 0 })
        assertCheck(art.synthetic && art.yandexSeeds.contains("artist:5399221") && art.excludedTrackIDs.isEmpty, "Synthetic artist seed mismatch: \(art)")

        let real = state.resolveWaveSeeds(["track:12345"], uncensorEnabled: true, catalogEnabled: true)
        assertCheck(!real.synthetic && real.yandexSeeds == ["track:12345"] && real.excludedTrackIDs.isEmpty, "Real seed must pass through unchanged")

        func makeTrack(_ id: String, artistID: String, energy: Double) -> Track {
            var tr = Track(
                id: id, title: id, version: nil, artists: artistID,
                artistList: [ArtistRef(id: artistID, name: artistID)],
                durationMs: 180_000, cover: nil, albumId: nil, albumTitle: "",
                explicit: false, hasLyrics: false, unavailable: false, uncensored: false,
                batch: nil, loudness: nil, peak: nil, fade: nil, mixFade: nil, ugc: false
            )
            tr.waveEnergy = energy
            return tr
        }
        let shaped = CatalogIndex.shapeSyntheticWaveTracks(
            [
                makeTrack("9000000002", artistID: "1", energy: 0.35),
                makeTrack("101", artistID: "10", energy: 0.90),
                makeTrack("102", artistID: "20", energy: 0.34),
                makeTrack("103", artistID: "20", energy: 0.36),
                makeTrack("104", artistID: "30", energy: 0.37),
            ],
            targetEnergy: 0.35,
            targetBpm: nil,
            excludedIDs: ["9000000002"],
            jitter: { 0.0 }
        )
        assertCheck(
            !shaped.contains { $0.id == "9000000002" }
                && shaped.count == 4
                && shaped[0].id == "102"
                && shaped[1].artistList.first?.id != shaped[0].artistList.first?.id,
            "Shaped wave tracks mismatch: \(shaped.map(\.id))"
        )

        let canon = state.canonicalAudioURL("9000000002", uncensorEnabled: true, catalogEnabled: true)
        assertCheck(canon == "https://cat.example.org/9000000002.mp3", "Catalog URL must override FckCensor URL, got \(canon ?? "nil")")
    }

    private static func testChronologicalHistoryMerge() {
        let tz = TimeZone(secondsFromGMT: 5 * 3600)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let baseTs = Int64(cal.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 1, minute: 0))!.timeIntervalSince1970)
        // Каталог 00:50 (+05), Яндекс "200" 01:10 (+05), Яндекс "100" сверху от "200" на другой платформе (серверная дата ещё 28 MSK).
        let merged = CatalogHistoryMerge.merge(
            remote: [
                ("100", "2026-11-28", "Поиск"),
                ("200", "2026-11-28", "Поиск"),
                ("300", "2026-11-27", "Моя волна"),
            ],
            catalog: [("9000000046", baseTs - 600), ("9000000099", baseTs - 190_000)],
            remoteTimes: ["200": baseTs + 600],
            limit: 10,
            catalogSource: "Каталог Tune",
            timeZone: tz
        )
        assertCheck(merged.map(\.id) == ["100", "200", "9000000046", "300", "9000000099"], "History order mismatch: \(merged.map(\.id))")
        assertCheck(merged[0].date == "2026-11-29" && merged[1].date == "2026-11-29", "Local post-midnight tracks must align to today")

        let manyCat = (1...10).map { (String(format: "90000000%02d", $0), baseTs + Int64($0)) }
        let home = CatalogHistoryMerge.merge(
            remote: (1...8).map { (String(1000 + $0), "2026-11-28", "Моя волна") },
            catalog: manyCat,
            remoteTimes: ["1001": baseTs + 100],
            limit: 8,
            catalogSource: nil,
            timeZone: tz
        )
        assertCheck(home.count == 8 && home.first?.id == "1001" && home.contains { !$0.id.hasPrefix("900000") }, "Home merge balance mismatch")

        // Подменённый трек 555 из H: должен подтянуть 100 на "2026-11-29" без дубликата и с реальным источником.
        let replacedMerged = CatalogHistoryMerge.merge(
            remote: [("100", "2026-11-28", "Поиск"), ("555", "2026-11-28", "Поиск")],
            catalog: [("555", baseTs + 120), ("9000000046", baseTs)],
            limit: 10,
            catalogSource: "Каталог Tune",
            timeZone: tz
        )
        assertCheck(replacedMerged.map(\.id) == ["100", "555", "9000000046"], "Replaced track dedup/carry mismatch: \(replacedMerged.map(\.id))")
        assertCheck(replacedMerged[0].date == "2026-11-29" && replacedMerged[1].date == "2026-11-29" && replacedMerged[1].source == "Поиск", "Replaced track must shift remote block to today without Catalog duplicate")

        // Для одного и того же дня без точных меток Яндекс идёт перед каталогом (>=).
        let tied = CatalogHistoryMerge.merge(
            remote: [("100", "2026-11-28", "Поиск")],
            catalog: [("9000000046", baseTs - 7200)],
            limit: 10,
            catalogSource: "Каталог Tune",
            timeZone: tz
        )
        assertCheck(tied.map(\.id) == ["100", "9000000046"], "Same-day untimed remote track must precede catalog track")

        // Локальные прослушивания из Моей волны и Каталога сохраняют свой источник при слиянии.
        let localMerged = CatalogHistoryMerge.merge(
            remote: [("100", "2026-11-28", "Поиск")],
            catalog: [("200", baseTs + 120), ("9000000046", baseTs + 60)],
            limit: 10,
            catalogSource: "Каталог Tune",
            timeZone: tz,
            localSources: ["200": "Моя волна", "9000000046": "Каталог Tune"]
        )
        assertCheck(localMerged.map(\.id) == ["200", "9000000046", "100"], "Local sources order mismatch: \(localMerged.map(\.id))")
        assertCheck(localMerged[0].source == "Моя волна" && localMerged[1].source == "Каталог Tune" && localMerged[2].source == "Поиск", "Local sources labels mismatch")

        // Повторное прослушивание трека из коллекции должно подниматься выше более старого трека из волны.
        let replayedMerged = CatalogHistoryMerge.merge(
            remote: [("W", "2026-11-29", "Моя волна"), ("A", "2026-11-29", "Мне нравится")],
            catalog: [("A", baseTs + 300), ("W", baseTs)],
            remoteTimes: ["W": baseTs, "A": baseTs + 300],
            limit: 10,
            catalogSource: "Каталог Tune",
            timeZone: tz,
            localSources: ["A": "Мне нравится", "W": "Моя волна"]
        )
        assertCheck(replayedMerged.map(\.id) == ["A", "W"], "Replayed collection track must appear above older wave track: \(replayedMerged.map(\.id))")
        assertCheck(replayedMerged[0].source == "Мне нравится", "Replayed collection track source mismatch")
    }

    private static func testAudioRevAndCacheTagDetection() {
        let state = CatalogState()
        let rootV1: [String: Any] = [
            "sources": [[
                "tracks": ["9000000048": ["title": "Zatoichi", "durationMs": 196_545]],
                "tracksStorages": [[
                    "urlTemplate": "https://cat.example.org/%%.mp3",
                    "tracks": [
                        "9000000048": ["url": "9000000048", "durationMs": 196_545, "rev": "rev-zatoichi"]
                    ]
                ]]
            ]]
        ]
        state.setCatalog(rootV1)
        assertCheck(state.canonicalAudioRev("9000000048", uncensorEnabled: true, catalogEnabled: true) == "rev-zatoichi", "audioRev must be parsed")
        assertCheck(state.canonicalAudioDurationMs("9000000048", uncensorEnabled: true, catalogEnabled: true) == 196_545, "audioDurationMs must be parsed")
        let tagV1 = state.audioCacheTag("9000000048", uncensorEnabled: true, catalogEnabled: true)
        assertCheck(!tagV1.isEmpty, "audioCacheTag must be non-empty")

        let rootV2: [String: Any] = [
            "sources": [[
                "tracks": ["9000000048": ["title": "erdtree", "durationMs": 90_419]],
                "tracksStorages": [[
                    "urlTemplate": "https://cat.example.org/%%.mp3",
                    "tracks": [
                        "9000000048": ["url": "9000000048", "durationMs": 90_419, "rev": "rev-erdtree"]
                    ]
                ]]
            ]]
        ]
        state.setCatalog(rootV2)
        assertCheck(state.canonicalAudioRev("9000000048", uncensorEnabled: true, catalogEnabled: true) == "rev-erdtree", "Updated audioRev must be parsed")
        assertCheck(state.canonicalAudioDurationMs("9000000048", uncensorEnabled: true, catalogEnabled: true) == 90_419, "Updated audioDurationMs must be parsed")
        let tagV2 = state.audioCacheTag("9000000048", uncensorEnabled: true, catalogEnabled: true)
        assertCheck(tagV1 != tagV2, "audioCacheTag must change when rev or duration changes under the same URL")
    }

    private static func testCatalogLifecycleRedirectsAndPruning() {
        let root: [String: Any] = [
            "trackRedirects": [
                "9000000051": "29863102",
                "9000000050": "29863097",
                "9000000099": "9000000100"
            ],
            "sources": [[
                "tracks": ["9000000050": ["title": "Крипипасты"]],
                "albums": ["900000007": ["title": "Альбом", "volumes": [["9000000050"]]]],
                "artists": ["90000001": ["name": "Исполнитель"]],
                "playlists": ["9000001": ["title": "Плейлист", "tracks": ["9000000050"]]],
                "tracksStorages": [[
                    "urlTemplate": "https://cat.example.org/%%.mp3",
                    "tracks": ["9000000050": ["url": "9000000050", "durationMs": 136_803]]
                ]]
            ]]
        ]
        let parsed = CatalogIndex.parseSingle(root)
        assertCheck(parsed.trackRedirects == ["9000000051": "29863102"], "Unexpected trackRedirects: \(parsed.trackRedirects)")

        var lib = CatalogLibrary()
        lib.setTrackLiked("9000000051", true, now: 1_750_000_000)
        lib.setTrackLiked("9000000050", true, now: 1_750_000_000)
        lib.setTrackLiked("9000000099", true, now: 1_750_000_000)
        lib.setAlbumLiked("900000999", true, now: 1_750_000_000)
        lib.setArtistLiked("90000099", true, now: 1_750_000_000)
        lib.setPlaylistLiked("9000999", true, now: 1_750_000_000)
        lib.addPlaylistTracks(["9000000051", "9000000099", "9000000050"], to: "u:3", now: 1_750_000_000)
        lib.setPin("track:9000000099", pinned: true, now: 1_750_000_000)
        lib.recordHistory("9000000099", now: 1_750_000_000)

        let res = lib.reconcileWithCatalog(
            activeTracks: Set(parsed.tracks.keys).union(parsed.files.keys),
            activeAlbums: Set(parsed.albums.keys),
            activeArtists: Set(parsed.artists.keys),
            activePlaylists: Set(parsed.playlists.keys),
            redirects: parsed.trackRedirects,
            now: 1_750_000_100
        )
        assertCheck(res.changed, "reconcileWithCatalog must report changes")
        assertCheck(res.redirectedYandexLikes == ["29863102"], "Expected Yandex redirect like")
        assertCheck(res.redirectedYandexPlaylistTracks["u:3"] == ["29863102"], "Expected Yandex playlist track redirect")
        assertCheck(lib.likedTracks == ["9000000050"], "Only active synthetic track should remain liked")
        assertCheck(lib.likedTracksMeta["9000000051"]?.active == false, "Tombstone required for redirected track")
        assertCheck(lib.likedTracksMeta["9000000099"]?.active == false, "Tombstone required for deleted track")
        assertCheck(lib.likedAlbums.isEmpty && lib.likedArtists.isEmpty && lib.likedPlaylists.isEmpty && lib.pins.isEmpty && lib.history.isEmpty, "Dead synthetic items must be pruned")
        assertCheck(lib.playlistTracks["u:3"] == ["9000000050"], "Playlist should only keep active track")
    }

    private static func testCrossfadePlanner() {
        func makeFadeTrack(
            id: String,
            durationMs: Int = 180_000,
            fade: FadePoints? = nil,
            mixFade: FadePoints? = nil,
            mediaType: String? = "music"
        ) -> Track {
            Track(
                id: id,
                title: "Track \(id)",
                version: nil,
                artists: "Artist",
                artistList: [],
                durationMs: durationMs,
                cover: nil,
                albumId: nil,
                albumTitle: "",
                explicit: false,
                hasLyrics: false,
                unavailable: false,
                uncensored: false,
                batch: nil,
                loudness: nil,
                peak: nil,
                fade: fade,
                mixFade: mixFade,
                ugc: false,
                mediaType: mediaType
            )
        }
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }
        func checkWindow(_ w: FadeWindow?, _ outStart: Double, _ outEnd: Double, _ inStart: Double, _ inEnd: Double, _ label: String) {
            guard let w else {
                assertCheck(false, "\(label): expected FadeWindow, got nil")
                return
            }
            assertCheck(
                close(w.outStart, outStart) && close(w.outEnd, outEnd) && close(w.inStart, inStart) && close(w.inEnd, inEnd),
                "\(label): got \(w), expected (\(outStart), \(outEnd), \(inStart), \(inEnd))"
            )
        }

        let a = makeFadeTrack(id: "1", durationMs: 180_000)
        let b = makeFadeTrack(id: "2", durationMs: 200_000)
        assertCheck(CrossfadePlanner.window(current: a, next: b, currentDuration: 180, nextDuration: 200, setting: 0, mix: false) == nil, "Off setting must return nil")
        assertCheck(CrossfadePlanner.window(current: makeFadeTrack(id: "s", durationMs: 25_000), next: b, currentDuration: 25, nextDuration: 200, setting: 5, mix: false) == nil, "Short current must return nil")
        assertCheck(CrossfadePlanner.window(current: a, next: makeFadeTrack(id: "s2", durationMs: 25_000), currentDuration: 180, nextDuration: 25, setting: -1, mix: false) == nil, "Short next must return nil")
        assertCheck(CrossfadePlanner.window(current: makeFadeTrack(id: "p", mediaType: "podcast_episode"), next: b, currentDuration: 180, nextDuration: 200, setting: -1, mix: false) == nil, "Podcast must return nil")

        let aTrail = makeFadeTrack(id: "3", durationMs: 180_000, fade: FadePoints(inStart: 0, inStop: 1.0, outStart: 173.0, outStop: 177.0))
        let bLead = makeFadeTrack(id: "4", durationMs: 200_000, fade: FadePoints(inStart: 1.2, inStop: 3.0, outStart: 195.0, outStop: 200.0))
        checkWindow(CrossfadePlanner.window(current: aTrail, next: bLead, currentDuration: 180, nextDuration: 200, setting: 5, mix: false), 172.0, 177.0, 1.2, 6.2, "Manual silence trim")

        checkWindow(CrossfadePlanner.window(current: a, next: b, currentDuration: 180, nextDuration: 200, setting: -1, mix: false), 176.0, 180.0, 0.0, 4.0, "Auto unmarked 4s")

        let coldOut = makeFadeTrack(id: "5", durationMs: 180_000, fade: FadePoints(inStart: 0, inStop: 0.2, outStart: 178.6, outStop: 179.0))
        let coldIn = makeFadeTrack(id: "6", durationMs: 200_000, fade: FadePoints(inStart: 0.5, inStop: 0.7, outStart: 196.0, outStop: 200.0))
        checkWindow(CrossfadePlanner.window(current: coldOut, next: coldIn, currentDuration: 180, nextDuration: 200, setting: -1, mix: false), 178.6, 179.0, 0.5, 0.9, "Cold out + cold in")

        let longOut = makeFadeTrack(id: "7", durationMs: 180_000, fade: FadePoints(inStart: 0, inStop: 0.5, outStart: 160.0, outStop: 174.0))
        checkWindow(CrossfadePlanner.window(current: longOut, next: coldIn, currentDuration: 180, nextDuration: 200, setting: -1, mix: false), 172.5, 174.0, 0.5, 1.0, "Long out + punchy in")

        let slowIn = makeFadeTrack(id: "8", durationMs: 200_000, fade: FadePoints(inStart: 0.3, inStop: 4.3, outStart: 196.0, outStop: 200.0))
        checkWindow(CrossfadePlanner.window(current: coldOut, next: slowIn, currentDuration: 180, nextDuration: 200, setting: -1, mix: false), 178.6, 179.0, 0.3, 1.7, "Cold out + slow in")

        let longIn = makeFadeTrack(id: "9", durationMs: 200_000, fade: FadePoints(inStart: 0.2, inStop: 8.2, outStart: 196.0, outStop: 200.0))
        checkWindow(CrossfadePlanner.window(current: longOut, next: longIn, currentDuration: 180, nextDuration: 200, setting: -1, mix: false), 168.0, 174.0, 0.2, 6.2, "Long out + long in")

        let mixA = makeFadeTrack(id: "10", durationMs: 200_000, mixFade: FadePoints(inStart: 0, inStop: 5.0, outStart: 185.0, outStop: 195.0))
        let mixB = makeFadeTrack(id: "11", durationMs: 210_000, mixFade: FadePoints(inStart: 3.0, inStop: 11.0, outStart: 195.0, outStop: 205.0))
        checkWindow(CrossfadePlanner.window(current: mixA, next: mixB, currentDuration: 200, nextDuration: 210, setting: -1, mix: true), 185.0, 195.0, 3.0, 11.0, "Mix wave")

        let mixBShort = makeFadeTrack(id: "12", durationMs: 210_000, mixFade: FadePoints(inStart: 2.0, inStop: 2.3, outStart: 195.0, outStop: 205.0))
        checkWindow(CrossfadePlanner.window(current: mixA, next: mixBShort, currentDuration: 200, nextDuration: 210, setting: -1, mix: true), 185.0, 195.0, 2.0, 12.0, "Mix wave short in fallback")

        let replacedCurrent = makeFadeTrack(
            id: "ext1",
            durationMs: 88_000,
            fade: FadePoints(inStart: 0.0, inStop: 1.0, outStart: 82.0, outStop: 86.5),
            mixFade: FadePoints(inStart: 0.0, inStop: 1.0, outStart: 80.0, outStop: 85.0)
        )
        let nextTrack = makeFadeTrack(
            id: "next1",
            durationMs: 120_000,
            fade: FadePoints(inStart: 0.2, inStop: 2.2, outStart: 115.0, outStop: 119.0)
        )
        checkWindow(CrossfadePlanner.window(current: replacedCurrent, next: nextTrack, currentDuration: 98, nextDuration: 120, setting: 5, mix: false), 93.0, 98.0, 0.2, 5.2, "Duration mismatch manual uses 98s")
        checkWindow(CrossfadePlanner.window(current: replacedCurrent, next: nextTrack, currentDuration: 98, nextDuration: 120, setting: -1, mix: false), 94.8, 98.0, 0.2, 2.2, "Duration mismatch auto uses 98s")
        checkWindow(CrossfadePlanner.window(current: replacedCurrent, next: nextTrack, currentDuration: 98, nextDuration: 120, setting: -1, mix: true), 94.8, 98.0, 0.2, 2.2, "Duration mismatch mix uses 98s")
        checkWindow(CrossfadePlanner.window(current: replacedCurrent, next: nextTrack, currentDuration: 88, nextDuration: 120, setting: -1, mix: false, ignoreCurrentFade: true, ignoreNextFade: true), 84.0, 88.0, 0.0, 4.0, "ignoreCurrentFade/ignoreNextFade")
    }
}
