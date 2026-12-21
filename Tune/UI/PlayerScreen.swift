import AVKit
import Combine
import SwiftUI

/// Сдвиг обложки под пальцем. Отдельный объект, чтобы жест жил на всём экране плеера,
/// а перерисовывалась от него только обложка.
typealias CoverSwipe = TrackDrag

/// Полноэкранный плеер. Показывается в собственном окне (PlayerWindow), которое и двигается
/// под пальцем: здесь только жесты, содержимое при перетаскивании не пересчитывается.
struct PlayerScreen: View {
    private enum DragLock { case horizontal, ignored }

    private final class GestureStateBox {
        var axis: DragLock?
        var origin: CGFloat = 0
    }

    @StateObject private var swipe = CoverSwipe()
    @State private var gestureBox = GestureStateBox()
    /// Текст песни показывается на месте обложки.
    @State private var lyrics = Demo.screen == "lyrics"
    @State private var videoVisible = false
    @State private var horizontalDragging = false

    var body: some View {
        PlayerBody(lyrics: $lyrics, videoVisible: videoVisible, horizontalDragging: horizontalDragging)
            .environmentObject(swipe)
            .background {
                PlayerBackdrop(lyrics: lyrics, videoVisible: $videoVisible)
            }
            .overlay(alignment: .top) {
                ToastView()
            }
            .simultaneousGesture(
                // Вертикальное сворачивание обрабатывает нативный UIPanGestureRecognizer в PlayerWindow;
                // здесь остаётся только горизонтальный свайп для переключения трека.
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        let move = value.translation
                        if gestureBox.axis == nil {
                            if !lyrics && abs(move.width) > abs(move.height) * 1.15 {
                                gestureBox.axis = .horizontal
                                gestureBox.origin = move.width
                            } else if abs(move.height) > abs(move.width) {
                                gestureBox.axis = .ignored
                            }
                        }
                        if gestureBox.axis == .horizontal {
                            if !horizontalDragging { horizontalDragging = true }
                            swipe.move(move.width - gestureBox.origin)
                        }
                    }
                    .onEnded { value in
                        let locked = gestureBox.axis
                        gestureBox.axis = nil
                        if locked == .horizontal {
                            horizontalDragging = false
                            let far = abs(value.translation.width) > 70 || abs(value.predictedEndTranslation.width) > 220
                            let ahead = value.translation.width < 0
                            let flickVelocity = (value.predictedEndTranslation.width - value.translation.width) * 4
                            swipe.release(velocity: flickVelocity) {
                                guard far else { return }
                                if ahead { Player.shared.next() } else { Player.shared.previous() }
                            }
                        }
                    }
            )
    }
}

/// Фон плеера: выбранная тема с многослойным параллаксом или цвет обложки, и видео-оформление трека при наличии.
private struct PlayerBackdrop: View {
    let lyrics: Bool
    @Binding var videoVisible: Bool
    @EnvironmentObject private var player: Player
    @ObservedObject private var themes = ThemeManager.shared
    @AppStorage("playerVideoBackground") private var videoEnabled = true
    @State private var tone = Theme.tone

    var body: some View {
        let playerTheme = themes.resolve(.player)
        let allowVideo = videoEnabled && !(playerTheme.active && playerTheme.config.overrideVideoCover)
        ZStack {
            if playerTheme.active {
                ThemeBackdropView(
                    page: .player,
                    extraDim: lyrics ? 0.28 : 0,
                    isPlaying: player.isPlaying || player.isBuffering
                )
            } else {
                Color(white: 0.05)
                LinearGradient(colors: [tone, Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
            }
            PlayerVideoBackdropView(
                videoURL: player.current?.backgroundVideoUri.flatMap(URL.init(string:)),
                isPlaying: player.isPlaying || player.isBuffering,
                isEnabled: allowVideo,
                lyricsOpen: lyrics,
                playbackRate: player.sound.speed,
                seekRevision: player.seekRevision,
                positionProvider: { player.livePosition },
                videoVisible: $videoVisible
            )
        }
        .ignoresSafeArea()
        .task(id: "\(player.current?.id ?? "")|\(player.current?.cover ?? "")") {
            let color = await ImageLoader.shared.tone(cover: player.current?.cover, trackId: player.current?.id)
            withAnimation(.easeInOut(duration: 0.4)) { tone = color ?? Theme.tone }
        }
    }
}

/// Обложка: при смене трека новая въезжает с той стороны, куда смахнули.
private struct PlayerCover: View {
    let side: CGFloat
    let dimmedForVideo: Bool
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var swipe: CoverSwipe

    var body: some View {
        TrackPager(style: .cover, track: player.current, drag: swipe)
            .frame(width: side, height: side)
            .scaleEffect(player.isPlaying ? 1 : 0.9)
            .opacity(dimmedForVideo ? 0 : 1)
            .animation(.easeInOut(duration: 0.25), value: dimmedForVideo)
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
            .task(id: player.current?.id) {
                guard !Demo.on, !Connectivity.shared.offline, !Settings.offlineMode,
                      !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
                let decodeSide = ImageLoader.side(for: 360)
                let queue = player.queue
                let current = player.index
                let neighbors = [current - 1, current + 1]
                    .filter { queue.indices.contains($0) }
                    .compactMap { queue[$0].cover }
                for cover in neighbors {
                    if Task.isCancelled { return }
                    _ = await ImageLoader.shared.load(cover, side: decodeSide)
                }
            }
    }
}

/// Содержимое плеера. Входных данных у него нет: экран перерисовывается только от своих
/// источников (плеер, коллекция, загрузки), а не от сдвига под пальцем.
private struct PlayerBody: View {
    @Binding var lyrics: Bool
    let videoVisible: Bool
    let horizontalDragging: Bool
    @Environment(\.closePlayer) private var close
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var downloads: Downloads
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var safeInsets: PlayerSafeInsets
    @ObservedObject private var externalAudio = ExternalAudio.shared
    @AppStorage(PlayerBarConfig.prefKey) private var rawBottomActions = ""
    @AppStorage("streamQuality") private var streamQuality = Settings.streamQuality
    @State private var queue = Demo.screen == "queue"
    @State private var picking: Track?
    @State private var pickingVariant: Track?
    @State private var actions = Demo.screen == "actions"
    @State private var sleep = false
    @State private var sound = false

    var body: some View {
        GeometryReader { geometry in
            let bottomPad = max(safeInsets.bottom, 12) + 8
            let topPad = safeInsets.top + 8
            let usableHeight = max(200, geometry.size.height - topPad - bottomPad)
            let side = max(140, min(geometry.size.width - 48, usableHeight * 0.44))
            VStack(spacing: 0) {
                top
                ZStack {
                    if lyrics, let track = player.current {
                        LyricsPane(track: track, progress: player.progress)
                            .id(track.id)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                            .zIndex(1)
                    } else {
                        PlayerCover(side: side, dimmedForVideo: videoVisible && !horizontalDragging)
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                            .zIndex(0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 10)
                .animation(.spring(response: 0.36, dampingFraction: 0.88), value: lyrics)
                if let track = player.current {
                    titles(track)
                    SeekBar(progress: player.progress, seek: { player.seek(to: $0) }) {
                        statusIcons(track)
                    }
                    .padding(.top, 18)
                    controls
                        .padding(.top, 14)
                    bottom(track)
                        .padding(.top, 22)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, topPad)
            .padding(.bottom, bottomPad)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Пока открыт текст песни, экран не гаснет: его читают, не трогая телефон.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = lyrics }
        .onChange(of: lyrics) { UIApplication.shared.isIdleTimerDisabled = $0 }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .sheet(isPresented: $queue) {
            QueueSheet()
        }
        .sheet(isPresented: $actions) {
            if let track = player.current {
                TrackActionsSheet(
                    track: track,
                    navigate: { route in
                        close()
                        router.push(route)
                    },
                    // Выбор плейлиста открывается, когда этот лист уже закрылся.
                    pick: { track in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { picking = track }
                    },
                    pickVariant: { track in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { pickingVariant = track }
                    })
            }
        }
        .sheet(isPresented: $sleep) {
            SleepSheet()
        }
        .sheet(isPresented: $sound) {
            SoundSheet()
        }
        .sheet(item: $picking) { track in
            PlaylistPicker(track: track)
        }
        .sheet(item: $pickingVariant) { track in
            ExternalVariantsSheet(track: track)
        }
        .onChange(of: player.current == nil) { empty in
            if empty { close() }
        }
        .alert("Tune", isPresented: Binding(get: { player.errorText != nil }, set: { if !$0 { player.errorText = nil } })) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(player.errorText ?? "")
        }
    }

    /// Что за очередь играет: волна, альбом, плейлист.
    private var sourceLabel: String {
        switch player.now.kind {
        case "radio": return "ИГРАЕТ ВОЛНА"
        case "album": return "ИГРАЕТ АЛЬБОМ"
        case "playlist": return "ИГРАЕТ ПЛЕЙЛИСТ"
        case "artist": return "ИГРАЕТ ИСПОЛНИТЕЛЬ"
        default: return "ИГРАЕТ"
        }
    }

    private var top: some View {
        HStack {
            Button {
                close()
            } label: {
                Image(systemName: "chevron.down")
                    .accessibilityLabel("Свернуть плеер")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .glass(in: Circle(), interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            Spacer()
            VStack(spacing: 2) {
                Text(sourceLabel)
                    .font(.scaled(size: 11, weight: .semibold))
                    .kerning(1)
                    .foregroundStyle(.white.opacity(0.6))
                Text(player.contextName)
                    .font(.scaled(size: 14, weight: .semibold))
                    .lineLimit(1)
            }
            Spacer()
            // Меню открывается листом, а не всплывающим окном: всплывающее система
            // прикрепляет к экрану, и его кнопка отставала от плеера при сворачивании.
            Button {
                actions = true
            } label: {
                Image(systemName: "ellipsis")
                    .accessibilityLabel("Ещё")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .glass(in: Circle(), interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
    }

    private func copyTrackTitle(_ track: Track) {
        UIPasteboard.general.string = track.copyLabel
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        session.show("Скопировано")
    }

    private func titles(_ track: Track) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    // Нажатие на название ведёт к альбому, долгое нажатие копирует «Исполнитель — Название».
                    Text(track.fullTitle)
                        .font(.scaled(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard let album = track.albumId else { return }
                            close()
                            router.push(.album(album))
                        }
                        .onLongPressGesture(minimumDuration: 0.45) {
                            copyTrackTitle(track)
                        }
                    TrackMarks(track: track, size: 16, onDark: true)
                }
                // Нажатие на исполнителя ведёт на его страницу, долгое нажатие копирует «Исполнитель — Название».
                Text(track.artists)
                    .font(.scaled(size: 17))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard let artist = track.artistList.first(where: { !$0.id.isEmpty }) else { return }
                        close()
                        router.push(.artist(artist.id, artist.name))
                    }
                    .onLongPressGesture(minimumDuration: 0.45) {
                        copyTrackTitle(track)
                    }
            }
            Spacer(minLength: 8)
            let disliked = session.disliked.contains(track.id)
            Button(action: player.dislikeCurrent) {
                Image(systemName: disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .font(.system(size: 22))
                    .foregroundStyle(disliked ? Theme.accent : Color.white.opacity(0.8))
                    .frame(width: 44, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            TrackFavoriteButton(track: track)
        }
    }

    private var controls: some View {
        HStack {
            Button(action: player.toggleShuffle) {
                Image(systemName: "shuffle")
                    .accessibilityLabel("Перемешать")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(player.shuffle ? Theme.accent : Color.white.opacity(0.6))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(player.isWave)
            .opacity(player.isWave ? 0.35 : 1)
            Spacer()
            SkipButton(symbol: "backward.fill", label: "Назад", step: -5, action: player.previous)
            Spacer()
            Button(action: player.toggle) {
                ZStack {
                    Circle()
                        .fill(Color.white)
                    PlayGlyph(playing: player.isPlaying, size: 30)
                        .foregroundStyle(.black)
                }
                .frame(width: 76, height: 76)
                .overlay {
                    // Пока трек грузится, вокруг кнопки бежит дуга; сам значок не пропадает.
                    if player.isBuffering {
                        BufferRing()
                            .padding(-7)
                    }
                }
            }
            Spacer()
            SkipButton(symbol: "forward.fill", label: "Вперёд", step: 5, action: player.next)
            Spacer()
            Button(action: player.cycleRepeat) {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(player.repeatMode == .off ? Color.white.opacity(0.6) : Theme.accent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(.white)
    }

    private var sleeping: Bool {
        player.sleepAt != nil || player.sleepAfterTrack
    }

    @ViewBuilder
    private func statusIcons(_ track: Track) -> some View {
        let isCatalog = Uncensor.shared.displaysCatalogBadge(for: track)
        let hasUncensor = !isCatalog && (Uncensor.shared.has(track.id) || player.audibleVersion == .uncensored)
        let externalSource = externalAudio.activeSources[track.id]
        let hasSound = player.sound.needsAudioMix || player.sound.speed != 1
        if hasUncensor || externalSource != nil || hasSound || sleeping {
            HStack(spacing: 6) {
                if hasUncensor {
                    let uncensored = player.audibleVersion == .uncensored
                    let canSwitch = track.yandexAvailable != false
                    Button {
                        player.selectVersion(uncensored ? .yandex : .uncensored, for: track)
                    } label: {
                        Image(systemName: uncensored ? "lock.open.fill" : "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(uncensored ? Theme.accent : Color.white.opacity(0.65))
                            .padding(.horizontal, 7)
                            .frame(height: 20)
                            .background(uncensored ? Theme.accent.opacity(0.18) : Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSwitch)
                    .accessibilityLabel(uncensored ? "Версия без цензуры" : "Версия Яндекса")
                }
                if let externalSource {
                    Button {
                        pickingVariant = track
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "globe")
                                .font(.system(size: 10, weight: .semibold))
                            Text(externalSource.shortName)
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Theme.accent.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Источник: \(externalSource.displayName)")
                }
                if hasSound {
                    Button {
                        sound = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 10, weight: .semibold))
                            if abs(player.sound.speed - 1) > 0.001 {
                                Text("\(player.sound.speed.formatted(.number.precision(.fractionLength(0...2))))×")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            }
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Theme.accent.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Настройки звука")
                }
                if sleeping {
                    Button {
                        sleep = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "moon.zzz.fill")
                                .font(.system(size: 10, weight: .semibold))
                            if let sleepAt = player.sleepAt {
                                let mins = max(1, Int(ceil(sleepAt.timeIntervalSinceNow / 60)))
                                Text("\(mins)м")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            } else if player.sleepAfterTrack {
                                Text("1")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            }
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Theme.accent.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Таймер сна")
                }
            }
        }
    }

    private func bottom(_ track: Track) -> some View {
        let items = PlayerBarConfig.parse(rawBottomActions)
        return Group {
            if items.count <= 6 {
                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, action in
                        if index > 0 { Spacer(minLength: 4) }
                        bottomButton(action, track: track)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(items) { action in
                            bottomButton(action, track: track)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
        }
        .buttonStyle(PressStyle())
        .font(.system(size: 21, weight: .medium))
        .foregroundStyle(.white.opacity(0.85))
    }

    @ViewBuilder
    private func bottomButton(_ action: PlayerBottomAction, track: Track) -> some View {
        let soundActive = player.sound.needsAudioMix || player.sound.speed != 1
        switch action {
        case .lyrics:
            Button {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                    lyrics.toggle()
                }
            } label: {
                Image(systemName: "text.quote")
                    .foregroundStyle(lyrics ? Theme.accent : Color.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .background(lyrics ? Color.white.opacity(0.14) : Color.clear, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel(action.label)
        case .output:
            RoutePicker()
                .frame(width: 44, height: 44)
        case .sound:
            Button {
                sound = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(soundActive ? Theme.accent : Color.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .background(soundActive ? Color.white.opacity(0.14) : Color.clear, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel(action.label)
        case .sleep:
            Button {
                sleep = true
            } label: {
                Image(systemName: sleeping ? "moon.zzz.fill" : "moon.zzz")
                    .foregroundStyle(sleeping ? Theme.accent : Color.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .background(sleeping ? Color.white.opacity(0.14) : Color.clear, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel(action.label)
        case .download:
            if let value = downloads.active[track.id] {
                ProgressRing(value: value)
                    .frame(width: 22, height: 22)
                    .frame(width: 44, height: 44)
            } else if downloads.has(track.id) {
                Button {
                    downloads.remove(track.id)
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
            } else {
                Button {
                    downloads.download(track)
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .accessibilityLabel(action.label)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
            }
        case .queue:
            Button {
                queue = true
            } label: {
                Image(systemName: "list.bullet")
                    .accessibilityLabel(action.label)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
        case .playlist:
            Button {
                picking = track
            } label: {
                Image(systemName: "text.badge.plus")
                    .accessibilityLabel(action.label)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
        case .share:
            if let url = track.shareURL {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up")
                        .accessibilityLabel(action.label)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
            } else {
                Button {
                    copyTrackTitle(track)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .accessibilityLabel(action.label)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
            }
        case .speed:
            let speedChanged = abs(player.sound.speed - 1) > 0.001
            Menu {
                ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                    Button {
                        var next = player.sound
                        next.speed = value
                        player.updateSound(next)
                    } label: {
                        let label = "\(value.formatted(.number.precision(.fractionLength(0...2))))×"
                        if abs(player.sound.speed - value) < 0.01 {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            } label: {
                Image(systemName: "gauge.with.needle")
                    .foregroundStyle(speedChanged ? Theme.accent : Color.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .background(speedChanged ? Color.white.opacity(0.14) : Color.clear, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel(action.label)
        case .quality:
            Menu {
                ForEach([("lossless", "Высокое"), ("nq", "Обычное"), ("lq", "Экономное")], id: \.0) { code, title in
                    Button {
                        streamQuality = code
                        Settings.streamQuality = code
                        session.show("Качество: \(title)")
                    } label: {
                        if streamQuality == code {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            } label: {
                Image(systemName: "waveform")
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel(action.label)
        case .like:
            let liked = session.isLiked(track.id)
            Button {
                session.toggleLike(track)
            } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .foregroundStyle(liked ? Theme.accent : Color.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel(action.label)
        case .dislike:
            let disliked = session.disliked.contains(track.id)
            Button(action: player.dislikeCurrent) {
                Image(systemName: disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .foregroundStyle(disliked ? Theme.accent : Color.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel(action.label)
        case .variants:
            let hasSource = externalAudio.activeSources[track.id] != nil
            let canPick = (Settings.externalFallback && !Connectivity.shared.offline && !TuneCatalogID.isSyntheticTrack(track.id)) ||
                ExternalAudio.shared.hasPinnedVariant(track.id)
            Button {
                pickingVariant = track
            } label: {
                Image(systemName: "globe")
                    .foregroundStyle(hasSource ? Theme.accent : Color.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .disabled(!canPick)
            .opacity(canPick ? 1 : 0.35)
            .accessibilityLabel(action.label)
        case .copy:
            Button {
                copyTrackTitle(track)
            } label: {
                Image(systemName: "doc.on.doc")
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel(action.label)
        }
    }
}

/// Дуга, бегущая вокруг кнопки, пока трек грузится. Появляется не сразу: при обычном
/// запуске трек готов раньше, и дуга не успевает мелькнуть.
private struct BufferRing: View {
    @State private var turning = false
    @State private var shown = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.3)
            .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
            .opacity(shown ? 1 : 0)
            .onAppear { turning = true }
            .task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if Task.isCancelled { return }
                withAnimation(.easeIn(duration: 0.2)) { shown = true }
            }
    }
}

/// Кнопка «назад» или «вперёд»: нажатие переключает трек, удержание перематывает.
private struct SkipButton: View {
    let symbol: String
    let label: String
    /// На сколько секунд сдвигать за шаг при удержании.
    let step: Double
    let action: () -> Void

    @State private var pressed = false
    @State private var held = false
    @State private var seeking: Task<Void, Never>?

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 30))
            .frame(width: 60, height: 60)
            .contentShape(Rectangle())
            .scaleEffect(pressed ? 0.86 : 1)
            .opacity(pressed ? 0.7 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: pressed)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        held = false
                        seeking = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            if Task.isCancelled { return }
                            held = true
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            while !Task.isCancelled {
                                let player = Player.shared
                                let limit = max(player.progress.duration - 1, 0)
                                player.seek(to: min(max(player.progress.position + step, 0), limit))
                                try? await Task.sleep(nanoseconds: 220_000_000)
                            }
                        }
                    }
                    .onEnded { _ in
                        seeking?.cancel()
                        seeking = nil
                        pressed = false
                        if !held {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            action()
                        }
                    }
            )
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

/// Действия с играющим треком: лист снизу.
private struct TrackActionsSheet: View {
    let track: Track
    let navigate: (Route) -> Void
    let pick: (Track) -> Void
    let pickVariant: (Track) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            HStack(spacing: 12) {
                CoverView(uri: track.cover, size: 56, corner: 10, trackId: track.id)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.fullTitle)
                        .font(.scaled(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(track.artists)
                        .font(.scaled(size: 14))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 18, leading: 20, bottom: 10, trailing: 20))
            Group {
                Button {
                    dismiss()
                    navigate(.devices)
                } label: {
                    Label("Устройства Яндекс Музыки", systemImage: "hifispeaker.and.homepod")
                }
                TrackMenu(track: track, inPlayer: true, navigate: navigate, pick: pick, onPickVariant: pickVariant, done: { dismiss() })
            }
            .font(.system(size: 17))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .tint(.white)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Таймер сна: лист снизу.
private struct SleepSheet: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss

    private var active: Bool { player.sleepAt != nil || player.sleepAfterTrack }

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 4) {
                Text("Таймер сна")
                    .font(.scaled(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                if let date = player.sleepAt {
                    Text("Музыка остановится в \(date.formatted(date: .omitted, time: .shortened))")
                        .font(.scaled(size: 14))
                        .foregroundStyle(Theme.accent)
                } else if player.sleepAfterTrack {
                    Text("Музыка остановится после этого трека")
                        .font(.scaled(size: 14))
                        .foregroundStyle(Theme.accent)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 18, leading: 20, bottom: 8, trailing: 20))
            Group {
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button {
                        player.setSleep(minutes: minutes)
                        dismiss()
                    } label: {
                        Label("Через \(minutes) минут", systemImage: "timer")
                    }
                }
                Button {
                    player.sleepAfterCurrentTrack()
                    dismiss()
                } label: {
                    Label("После этого трека", systemImage: "music.note")
                }
                if active {
                    Button(role: .destructive) {
                        player.setSleep(minutes: nil)
                        dismiss()
                    } label: {
                        Label("Выключить таймер", systemImage: "xmark.circle")
                    }
                }
            }
            .font(.system(size: 17))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .tint(.white)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

/// Полоса перемотки: тонкая линия, которая утолщается под пальцем.
private struct SeekBar<Status: View>: View {
    @ObservedObject var progress: PlaybackProgress
    let seek: (Double) -> Void
    @ViewBuilder let status: () -> Status
    @State private var drag: Double?
    @AppStorage("playerShowRemaining") private var showRemaining = false

    var body: some View {
        let length = max(progress.duration, 1)
        let value = min(max(drag ?? progress.position, 0), length)
        let rightTime = showRemaining && progress.duration > 0
            ? "-\(timeText(max(0, progress.duration - value)))"
            : timeText(progress.duration)
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(0, width * value / length))
                }
                .frame(height: drag == nil ? 5 : 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            drag = min(max(gesture.location.x / max(width, 1), 0), 1) * length
                        }
                        .onEnded { _ in
                            if let target = drag { seek(target) }
                            drag = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: drag == nil)
            }
            .frame(height: 24)
            .background(SeekTouchMarkerView())
            HStack(spacing: 8) {
                Text(timeText(value))
                Spacer(minLength: 4)
                status()
                Spacer(minLength: 4)
                Button {
                    showRemaining.toggle()
                } label: {
                    Text(rightTime)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(height: 20)
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }
}

/// Пометка области перемотки для UIKit hit-test в PlayerWindow.
private struct SeekTouchMarkerView: UIViewRepresentable {
    func makeUIView(context: Context) -> PlayerSeekTouchMarker { PlayerSeekTouchMarker() }
    func updateUIView(_ uiView: PlayerSeekTouchMarker, context: Context) {}
}

/// Системная кнопка выбора колонки или наушников (AirPlay, Bluetooth).
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor(white: 1, alpha: 0.85)
        view.activeTintColor = UIColor(named: "AccentColor")
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

/// Очередь: нажатие переключает трек, «Изменить» даёт переставлять и убирать треки.
private struct QueueSheet: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var mode = EditMode.inactive
    @State private var saving = false
    @State private var name = ""

    /// Действия со всей очередью: под списком, чтобы были под пальцем.
    private var bar: some View {
        HStack(spacing: 10) {
            Button {
                name = player.contextName.isEmpty ? "Очередь" : player.contextName
                saving = true
            } label: {
                Label("В плейлист", systemImage: "text.badge.plus")
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .glass(in: Capsule(), interactive: true)
                    .contentShape(Capsule())
            }
            Button {
                withAnimation { player.clearUpcoming() }
            } label: {
                Label("Очистить", systemImage: "xmark")
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .glass(in: Capsule(), interactive: true)
                    .contentShape(Capsule())
            }
            .disabled(player.index + 1 >= player.queue.count)
            .opacity(player.index + 1 >= player.queue.count ? 0.4 : 1)
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(player.queue.enumerated()), id: \.offset) { index, track in
                        Button {
                            player.jump(to: index)
                        } label: {
                          VStack(alignment: .leading, spacing: 10) {
                            if index == player.index + 1 {
                                // С этого места начинается то, что ещё не играло.
                                Text(player.isWave ? "Далее в волне" : "Далее")
                                    .font(.scaled(size: 13, weight: .semibold))
                                    .kerning(0.6)
                                    .textCase(.uppercase)
                                    .foregroundStyle(Theme.dim)
                                    .padding(.top, 8)
                            }
                            HStack(spacing: 12) {
                                CoverView(uri: track.cover, size: 46, corner: 8, trackId: track.id)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(track.fullTitle)
                                            .font(.scaled(size: 16, weight: .medium))
                                            .foregroundStyle(index == player.index ? Theme.accent : Color.white)
                                            .lineLimit(1)
                                        TrackMarks(track: track, onDark: true)
                                    }
                                    Text(track.artists)
                                        .font(.scaled(size: 14))
                                        .foregroundStyle(Theme.dim)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if index == player.index {
                                    PlayingBars(playing: player.isPlaying, size: 18, color: Theme.accent)
                                }
                            }
                          }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(index < player.index ? 0.5 : 1)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .deleteDisabled(index == player.index)
                        .id(index)
                    }
                    .onMove { player.moveInQueue(from: $0, to: $1) }
                    .onDelete { player.removeFromQueue($0) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(white: 0.07))
                .environment(\.editMode, $mode)
                .onAppear { proxy.scrollTo(player.index, anchor: .center) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { bar }
            .alert("Сохранить очередь как плейлист", isPresented: $saving) {
                TextField("Название", text: $name)
                Button("Отмена", role: .cancel) {}
                Button("Сохранить") {
                    let tracks = player.queue
                    let title = name
                    Task {
                        if let playlist = await session.createPlaylist(title) {
                            await session.add(tracks, to: playlist)
                        }
                    }
                }
            }
            .navigationTitle(player.contextName.isEmpty ? "Очередь" : player.contextName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(mode == .active ? "Готово" : "Изменить") {
                        withAnimation { mode = mode == .active ? .inactive : .active }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .tint(.white)
    }
}

private struct TrackFavoriteButton: View {
    let track: Track
    @EnvironmentObject private var session: Session

    var body: some View {
        let liked = session.isLiked(track.id)
        Button {
            session.toggleLike(track)
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.system(size: 26))
                .foregroundStyle(liked ? Theme.accent : Color.white)
                .frame(width: 44, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(liked ? "Убрать из «Мне нравится»" : "Добавить в «Мне нравится»")
        .accessibilityAddTraits(liked ? .isSelected : [])
    }
}

/// Текст песни на месте обложки: звучащая строка подсвечена, нажатие на строку перематывает.
private struct LyricsPane: View {
    let track: Track
    let progress: PlaybackProgress
    @ObservedObject private var connectivity = Connectivity.shared
    @State private var lines: [LyricLine]?
    @State private var info: LyricsText?
    @State private var loadFailed = false
    /// Нажали «Повторить»: поиск идёт заново.
    @State private var attempt = 0
    /// Когда текст последний раз листали пальцем: в это время он сам не прокручивается.
    @State private var touched = Date.distantPast
    @State private var recenterTask: Task<Void, Never>?
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static func currentLine(in lines: [LyricLine], at position: Double) -> Int? {
        lines.last { ($0.time ?? .infinity) <= position + 0.25 }?.id
    }

    @State private var active: Int?

    init(track: Track, progress: PlaybackProgress) {
        self.track = track
        self.progress = progress
        if let cached = API.cachedLyrics(for: track, anySource: Connectivity.shared.offline) {
            let timed = cached.lines.filter { $0.time != nil }
            _lines = State(initialValue: cached.lines)
            _info = State(initialValue: cached)
            _active = State(initialValue: Self.currentLine(in: timed, at: progress.position))
        }
    }

    var body: some View {
        Group {
            if let lines {
                if lines.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "text.quote")
                            .font(.system(size: 34))
                        Text(connectivity.offline ? "Нет сохранённого текста" : loadFailed ? "Не удалось загрузить текст" : "Текста нет")
                            .font(.scaled(size: 18, weight: .semibold))
                        Button {
                            attempt += 1
                        } label: {
                            Text("Повторить")
                                .font(.scaled(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                                .frame(height: 36)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(PressStyle())
                        .padding(.top, 6)
                        .disabled(connectivity.offline)
                    }
                    .foregroundStyle(.white.opacity(0.6))
                } else {
                    text(lines)
                }
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(track.id)#\(attempt)#\(ExternalLyrics.settingsKey)#\(connectivity.offline)") {
            recenterTask?.cancel()
            recenterTask = nil
            if attempt == 0 || connectivity.offline,
               let cached = API.cachedLyrics(for: track, anySource: connectivity.offline) {
                show(cached)
                return
            }
            if connectivity.offline {
                lines = nil
                info = nil
                active = nil
                let embedded = await API.embeddedLyrics(for: track.id)
                if Task.isCancelled { return }
                show(embedded)
                return
            }
            lines = nil
            info = nil
            active = nil
            do {
                let found = try await API.shared.lyrics(for: track, forceRefresh: attempt > 0)
                if Task.isCancelled { return }
                show(found)
            } catch {
                if Task.isCancelled { return }
                show(nil, failed: true)
            }
        }
    }

    private func show(_ found: LyricsText?, failed: Bool = false) {
        let resolved = found?.lines ?? []
        let timed = resolved.filter { $0.time != nil }
        let nextActive = Self.currentLine(in: timed, at: progress.position)
        if lines == nil {
            withAnimation(.easeOut(duration: 0.24)) {
                active = nextActive
                info = found
                loadFailed = failed
                lines = resolved
            }
        } else {
            active = nextActive
            info = found
            loadFailed = failed
            lines = resolved
        }
    }

    /// Под текстом, как в Tune Native: авторы и источник, если это не Яндекс.
    @ViewBuilder private var credits: some View {
        if let info {
            VStack(spacing: 6) {
                if let authors = info.authors, !authors.isEmpty {
                    Text("Авторы: \(authors.joined(separator: ", "))")
                        .font(.scaled(size: 14))
                        .foregroundStyle(.white.opacity(0.55))
                }
                if let source = info.source, source != LyricsText.yandex {
                    Text("Текст: \(source)")
                        .font(.scaled(size: 13))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
            .padding(.horizontal, 24)
        }
    }

    private func text(_ lines: [LyricLine]) -> some View {
        let hasTimed = lines.contains { $0.time != nil }
        return GeometryReader { viewport in
            let padding = hasTimed ? max(0, viewport.size.height / 2 - 16) : max(24, viewport.size.height * 0.16)
            scrollText(lines, verticalPadding: padding, viewportSize: viewport.size)
        }
    }

    private func scrollText(_ lines: [LyricLine], verticalPadding: CGFloat, viewportSize: CGSize) -> some View {
        let first = lines.first?.id
        let timed = lines.filter { $0.time != nil }
        let anchor = active ?? first
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    ForEach(lines) { line in
                        let on = timed.isEmpty || line.id == active
                        Text(line.text.isEmpty ? "♪" : line.text)
                            .font(.scaled(size: 24, weight: .bold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity)
                            .opacity(on ? 1 : 0.32)
                            .scaleEffect(on ? 1 : 0.96)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: on)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard let time = line.time else { return }
                                touched = .distantPast
                                recenterTask?.cancel()
                                recenterTask = nil
                                active = line.id
                                Player.shared.seek(to: time)
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) {
                                    proxy.scrollTo(line.id, anchor: .center)
                                }
                            }
                            .id(line.id)
                    }
                    credits
                }
                // Запас сверху и снизу: первая и последняя строки тоже встают по центру.
                .padding(.vertical, verticalPadding)
            }
            .frame(width: viewportSize.width, height: viewportSize.height)
            .clipped()
            // Строки растворяются у верхнего и нижнего края.
            .mask {
                LinearGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14), .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                    startPoint: .top, endPoint: .bottom)
            }
            .onAppear {
                let current = Self.currentLine(in: timed, at: progress.position)
                active = current
                if let current, current != first { proxy.scrollTo(current, anchor: .center) }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 4)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { _ in
                        if recenterTask != nil {
                            recenterTask?.cancel()
                            recenterTask = nil
                        }
                    }
                    .onEnded { _ in
                        guard !timed.isEmpty else { return }
                        touched = Date()
                        recenterTask?.cancel()
                        recenterTask = Task {
                            try? await Task.sleep(nanoseconds: 3_100_000_000)
                            guard !Task.isCancelled, !touching, Date().timeIntervalSince(touched) >= 3,
                                  let line = active ?? first else { return }
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) {
                                proxy.scrollTo(line, anchor: .center)
                            }
                        }
                    }
            )
            .onDisappear {
                recenterTask?.cancel()
                recenterTask = nil
            }
            .onReceive(progress.$position.map { Self.currentLine(in: timed, at: $0) }.removeDuplicates()) { line in
                if active != line { active = line }
            }
            .onChange(of: anchor) { line in
                // Пока текст листают и ещё три секунды после, он не убегает к звучащей строке.
                guard !timed.isEmpty, let line, !touching, Date().timeIntervalSince(touched) > 3 else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) {
                    proxy.scrollTo(line, anchor: .center)
                }
            }
        }
    }
}
