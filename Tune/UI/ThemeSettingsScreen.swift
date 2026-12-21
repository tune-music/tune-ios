import SwiftUI

struct ThemeSettingsScreen: View {
    @ObservedObject private var manager = ThemeManager.shared
    @EnvironmentObject private var player: Player
    @State private var selectedScope: ThemePage? = nil // nil = общая тема

    private var editPage: ThemePage { selectedScope ?? .home }
    private var editConfig: PageThemeConfig { manager.state.config(for: editPage) }
    private var editResolved: ResolvedPageTheme { manager.resolve(editPage) }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                previewCard
                scopePicker
                themeListSection
                slidersSection
                effectsSection
                resetSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .themedScreenBackground(.details)
        .navigationTitle("Темы оформления")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var previewCard: some View {
        let previewPage = selectedScope ?? .home
        let resolved = manager.resolve(previewPage)
        return ZStack(alignment: .bottomLeading) {
            ThemeBackdropView(
                page: previewPage,
                isPlaying: player.isPlaying || player.isBuffering
            )
            VStack(alignment: .leading, spacing: 6) {
                Text(selectedScope?.title ?? "Главная · предпросмотр")
                    .font(.scaled(size: 12, weight: .semibold))
                    .foregroundStyle(resolved.active ? Color.white.opacity(0.78) : Theme.dim)
                Text(resolved.skin.title)
                    .font(.scaled(size: 20, weight: .bold))
                    .foregroundStyle(resolved.active ? Color.white : Theme.text)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(resolved.spec.accentColor))
                        .frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Моя волна")
                            .font(.scaled(size: 14, weight: .semibold))
                            .foregroundStyle(resolved.active ? Color.white : Theme.text)
                        Text("Наклоняйте iPhone для параллакса")
                            .font(.scaled(size: 12))
                            .foregroundStyle(resolved.active ? Color.white.opacity(0.72) : Theme.dim)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    Color(resolved.active ? resolved.spec.panelColor : UIColor(Theme.raised)).opacity(0.74),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .padding(14)
        }
        .frame(height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
        )
    }

    private var scopePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                scopeChip(nil, title: "Общая")
                ForEach(ThemePage.allCases) { page in
                    scopeChip(page, title: page.title)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func scopeChip(_ scope: ThemePage?, title: String) -> some View {
        let active = selectedScope == scope
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedScope = scope
            }
        } label: {
            Text(title)
                .font(.scaled(size: 14, weight: .semibold))
                .foregroundStyle(active ? Color.black : Theme.text)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(active ? Theme.accent : Theme.surface.opacity(0.82), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var themeListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(selectedScope == nil ? "Общая тема" : "Тема: \(selectedScope!.title)")
                .font(.scaled(size: 13, weight: .semibold))
                .foregroundStyle(Theme.dim)
                .padding(.horizontal, 6)

            VStack(spacing: 0) {
                if let page = selectedScope {
                    let inheriting = manager.state.config(for: page).skinOverride == nil
                    Button {
                        manager.updatePage(page) { $0.skinOverride = nil }
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Как общая (\(manager.state.globalSkin.title))")
                                    .font(.scaled(size: 16, weight: inheriting ? .semibold : .regular))
                                    .foregroundStyle(Theme.text)
                                Text("Следовать общему выбору темы")
                                    .font(.scaled(size: 12))
                                    .foregroundStyle(Theme.dim)
                            }
                            Spacer()
                            if inheriting {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Theme.accentText)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 14)
                }

                ForEach(Array(TuneSkin.allCases.enumerated()), id: \.element.id) { index, skin in
                    let isSelected = selectedScope == nil
                        ? manager.state.globalSkin == skin
                        : manager.state.config(for: selectedScope!).skinOverride == skin
                    Button {
                        if let page = selectedScope {
                            manager.updatePage(page) { $0.skinOverride = skin }
                        } else {
                            manager.setGlobalSkin(skin)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            skinThumbnail(skin)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(Color(skin.spec.accentColor))
                                        .frame(width: 8, height: 8)
                                    Text(skin.title)
                                        .font(.scaled(size: 16, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                }
                                Text(skin.subtitle)
                                    .font(.scaled(size: 12))
                                    .foregroundStyle(Theme.dim)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 6)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Theme.accentText)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < TuneSkin.allCases.count - 1 {
                        Divider().padding(.leading, 78)
                    }
                }
            }
            .background(Theme.surface.opacity(0.76), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Text(selectedScope == nil
                 ? "На главной и в плеере фон ярче, а на поиске, коллекции и в списках — спокойнее. Каждую страницу можно настроить отдельно."
                 : "Настройки действуют только для раздела «\(selectedScope!.title)».")
                .font(.scaled(size: 12))
                .foregroundStyle(Theme.dim)
                .padding(.horizontal, 6)
        }
    }

    private func skinThumbnail(_ skin: TuneSkin) -> some View {
        Group {
            if let asset = skin.spec.posterAsset {
                Image(asset)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: [Color(white: 0.22), Color(white: 0.06)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .frame(width: 52, height: 38)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var slidersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(selectedScope == nil ? "Параметры главной страницы" : "Параметры · \(editPage.title)")
                .font(.scaled(size: 13, weight: .semibold))
                .foregroundStyle(Theme.dim)
                .padding(.horizontal, 6)

            VStack(spacing: 14) {
                sliderRow("Выраженность фона", value: Binding(
                    get: { editConfig.intensity },
                    set: { v in manager.updatePage(editPage) { $0.intensity = v } }
                ), range: 0...1)
                sliderRow("Затемнение", value: Binding(
                    get: { editConfig.dim },
                    set: { v in manager.updatePage(editPage) { $0.dim = v } }
                ), range: 0...0.95)
                sliderRow("Размытие фона", value: Binding(
                    get: { editConfig.blur },
                    set: { v in manager.updatePage(editPage) { $0.blur = v } }
                ), range: 0...1)
                sliderRow("Глубина параллакса", value: Binding(
                    get: { editConfig.parallax },
                    set: { v in manager.updatePage(editPage) { $0.parallax = v } }
                ), range: 0...1)
            }
            .padding(14)
            .background(Theme.surface.opacity(0.76), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.scaled(size: 15))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.dim)
            }
            Slider(value: value, in: range)
                .tint(Theme.accentText)
        }
    }

    private var effectsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Эффекты")
                .font(.scaled(size: 13, weight: .semibold))
                .foregroundStyle(Theme.dim)
                .padding(.horizontal, 6)

            VStack(spacing: 0) {
                Toggle(isOn: Binding(
                    get: { editConfig.particles },
                    set: { v in manager.updatePage(editPage) { $0.particles = v } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(editResolved.spec.particlesLabel)
                            .font(.scaled(size: 16))
                            .foregroundStyle(Theme.text)
                        if !editResolved.spec.particlesSubtitle.isEmpty {
                            Text(editResolved.spec.particlesSubtitle)
                                .font(.scaled(size: 12))
                                .foregroundStyle(Theme.dim)
                        }
                    }
                }
                .tint(Theme.accentText)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                if editResolved.spec.hasLiveVideo {
                    Divider().padding(.leading, 14)
                    Toggle(isOn: Binding(
                        get: { editConfig.liveVideo },
                        set: { enabled in
                            manager.updatePage(editPage) { $0.liveVideo = enabled }
                            if enabled && !manager.isAquariumVideoReady {
                                manager.ensureAquariumVideo()
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Живой видеофон")
                                .font(.scaled(size: 16))
                                .foregroundStyle(Theme.text)
                            Text(videoStatusText)
                                .font(.scaled(size: 12))
                                .foregroundStyle(Theme.dim)
                        }
                    }
                    .tint(Theme.accentText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }

                if editResolved.spec.eyesReactive {
                    Divider().padding(.leading, 14)
                    Toggle(isOn: Binding(
                        get: { editConfig.reactive },
                        set: { v in manager.updatePage(editPage) { $0.reactive = v } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Сияние глаз под музыку")
                                .font(.scaled(size: 16))
                                .foregroundStyle(Theme.text)
                            Text("Пульсация глаз и луны во время воспроизведения")
                                .font(.scaled(size: 12))
                                .foregroundStyle(Theme.dim)
                        }
                    }
                    .tint(Theme.accentText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }

                if editPage == .player {
                    Divider().padding(.leading, 14)
                    Toggle(isOn: Binding(
                        get: { editConfig.overrideVideoCover },
                        set: { v in manager.updatePage(.player) { $0.overrideVideoCover = v } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Поверх видеообложки")
                                .font(.scaled(size: 16))
                                .foregroundStyle(Theme.text)
                            Text("Показывать фон темы даже когда у трека есть видеообложка")
                                .font(.scaled(size: 12))
                                .foregroundStyle(Theme.dim)
                        }
                    }
                    .tint(Theme.accentText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }
            .background(Theme.surface.opacity(0.76), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var videoStatusText: String {
        switch manager.aquariumVideoState {
        case .ready: return "Видео Aquarium загружено"
        case .downloading(let pct): return "Скачивается: \(pct)%"
        case .failed(let msg): return msg
        case .idle: return "Догружается один раз при включении"
        }
    }

    private var resetSection: some View {
        VStack(spacing: 0) {
            if let page = selectedScope {
                Button {
                    manager.resetPage(page)
                } label: {
                    HStack {
                        Text("Сбросить страницу «\(page.title)»")
                            .font(.scaled(size: 16))
                            .foregroundStyle(Theme.accentText)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 14)
            }
            Button(role: .destructive) {
                manager.resetAll()
            } label: {
                HStack {
                    Text("Сбросить все настройки тем")
                        .font(.scaled(size: 16))
                        .foregroundStyle(Color.red)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
        }
        .background(Theme.surface.opacity(0.76), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
