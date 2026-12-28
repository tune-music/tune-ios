import SwiftUI

struct ThemeSettingsScreen: View {
    @ObservedObject private var manager = ThemeManager.shared
    @EnvironmentObject private var player: Player
    @State private var selectedScope: ThemePage? = nil // nil = общая тема

    private var editPage: ThemePage { selectedScope ?? .home }
    private var editConfig: PageThemeConfig { manager.state.config(for: editPage) }
    private var editResolved: ResolvedPageTheme { manager.resolve(editPage) }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 14) {
                    phonePreview
                    scopePicker
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
                .padding(.bottom, 6)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
            }

            themePickerSection
            parametersSection
            effectsSection
            resetSection
        }
        .scrollContentBackground(.hidden)
        .background(Color(manager.resolve(.details).active ? manager.resolve(.details).spec.dimColor : UIColor(Theme.background)).ignoresSafeArea())
        .navigationTitle("Темы оформления")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var phonePreview: some View {
        let previewPage = selectedScope ?? .home
        let resolved = manager.resolve(previewPage)
        return VStack(spacing: 10) {
            ZStack {
                ThemeBackdropView(
                    page: previewPage,
                    isPlaying: player.isPlaying || player.isBuffering
                )
                phoneMockupContent(page: previewPage, resolved: resolved)
                VStack {
                    Capsule()
                        .fill(Color.black)
                        .frame(width: 48, height: 12)
                        .padding(.top, 7)
                    Spacer()
                    Capsule()
                        .fill(resolved.active ? Color.white.opacity(0.55) : Color.secondary.opacity(0.45))
                        .frame(width: 60, height: 3.5)
                        .padding(.bottom, 6)
                }
            }
            .frame(width: 174, height: 354)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(5)
            .background(
                RoundedRectangle(cornerRadius: 31, style: .continuous)
                    .fill(Color(white: 0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 31, style: .continuous)
                            .stroke(Color(white: 0.28), lineWidth: 1.5)
                    )
                    .shadow(color: .black.opacity(0.42), radius: 18, y: 10)
            )
            VStack(spacing: 2) {
                Text("\(previewPage.title) · \(resolved.skin.title)")
                    .font(.scaled(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("Наклоняйте iPhone — параллакс работает вживую")
                    .font(.scaled(size: 12))
                    .foregroundStyle(Theme.dim)
            }
        }
    }

    private var scopePicker: some View {
        ScrollViewReader { _ in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    scopeChip(nil, title: "Общая")
                    ForEach(ThemePage.allCases) { page in
                        scopeChip(page, title: page.title)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .id("themeScopeScroll")
        }
    }

    private func scopeChip(_ scope: ThemePage?, title: String) -> some View {
        let active = selectedScope == scope
        return Button {
            selectedScope = scope
        } label: {
            Text(title)
                .font(.scaled(size: 14, weight: .semibold))
                .foregroundStyle(active ? Color.black : Theme.text)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background {
                    if active {
                        Capsule().fill(Theme.accent)
                    } else {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(
                                Capsule()
                                    .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
                            )
                    }
                }
        }
        .buttonStyle(.plain)
        .id(scope?.rawValue ?? "global")
    }

    private var themePickerSection: some View {
        Section {
            if let page = selectedScope {
                let inheriting = manager.state.config(for: page).skinOverride == nil
                Button {
                    manager.updatePage(page) { $0.skinOverride = nil }
                    player.refreshAudioTapIfNeeded()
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
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.accentText)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            ForEach(TuneSkin.allCases) { skin in
                let isSelected = selectedScope == nil
                    ? manager.state.globalSkin == skin
                    : manager.state.config(for: selectedScope!).skinOverride == skin
                Button {
                    if let page = selectedScope {
                        manager.updatePage(page) { $0.skinOverride = skin }
                    } else {
                        manager.setGlobalSkin(skin)
                    }
                    player.refreshAudioTapIfNeeded()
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
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text(selectedScope == nil ? "Общая тема" : "Тема: \(selectedScope!.title)")
        } footer: {
            Text(selectedScope == nil
                 ? "На главной и в плеере фон ярче, а на поиске, коллекции и в списках — спокойнее. Каждую страницу можно настроить отдельно."
                 : "Настройки действуют только для раздела «\(selectedScope!.title)».")
        }
    }

    private func skinThumbnail(_ skin: TuneSkin) -> some View {
        ZStack {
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
            if let fg = skin.spec.foregroundAsset {
                Image(fg)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: 36, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Theme.text.opacity(0.14), lineWidth: 0.5)
        )
    }

    private var parametersSection: some View {
        Section(selectedScope == nil ? "Параметры главной страницы" : "Параметры · \(editPage.title)") {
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
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                    .font(.scaled(size: 16))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.system(size: 15, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.dim)
            }
            Slider(value: value, in: range)
                .tint(Theme.accentText)
        }
        .padding(.vertical, 2)
    }

    private var effectsSection: some View {
        Section("Эффекты") {
            Toggle(isOn: Binding(
                get: { editConfig.particles },
                set: { v in manager.updatePage(editPage) { $0.particles = v } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(editResolved.spec.particlesLabel)
                        .font(.scaled(size: 16))
                    if !editResolved.spec.particlesSubtitle.isEmpty {
                        Text(editResolved.spec.particlesSubtitle)
                            .font(.scaled(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                }
            }
            .tint(Theme.accentText)

            if editResolved.spec.hasLiveVideo {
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
                        Text(videoStatusText)
                            .font(.scaled(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                }
                .tint(Theme.accentText)
            }

            if editResolved.spec.eyesReactive {
                Toggle(isOn: Binding(
                    get: { editConfig.reactive },
                    set: { v in
                        manager.updatePage(editPage) { $0.reactive = v }
                        if v {
                            player.refreshAudioTapIfNeeded()
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Сияние глаз под музыку")
                            .font(.scaled(size: 16))
                        Text("Пульсация глаз под ритм трека")
                            .font(.scaled(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                }
                .tint(Theme.accentText)
            }

            if editPage == .player {
                Toggle(isOn: Binding(
                    get: { editConfig.overrideVideoCover },
                    set: { v in manager.updatePage(.player) { $0.overrideVideoCover = v } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Поверх видеообложки")
                            .font(.scaled(size: 16))
                        Text("Показывать фон темы даже когда у трека есть видеообложка")
                            .font(.scaled(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                }
                .tint(Theme.accentText)
            }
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
        Section {
            if let page = selectedScope {
                Button("Сбросить страницу «\(page.title)»") {
                    manager.resetPage(page)
                    player.refreshAudioTapIfNeeded()
                }
                .foregroundStyle(Theme.accentText)
            }
            Button("Сбросить все настройки тем", role: .destructive) {
                manager.resetAll()
                player.refreshAudioTapIfNeeded()
            }
        }
    }

    @ViewBuilder
    private func phoneMockupContent(page: ThemePage, resolved: ResolvedPageTheme) -> some View {
        let fg = resolved.active ? Color.white : Theme.text
        let muted = resolved.active ? Color.white.opacity(0.72) : Theme.dim
        let card = Color(resolved.active ? resolved.spec.panelColor : UIColor(Theme.surface)).opacity(resolved.active ? 0.68 : 0.90)
        let accent = Color(resolved.active ? resolved.spec.accentColor : UIColor(Theme.accent))

        VStack(spacing: 0) {
            switch page {
            case .home:
                HStack {
                    Circle().fill(card).frame(width: 18, height: 18)
                    Spacer()
                    Circle().fill(card).frame(width: 18, height: 18)
                }
                Spacer()
                VStack(spacing: 6) {
                    Text("Моя волна")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(fg)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, alignment: .center)
                    Text("Слушать")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(accent, in: Capsule())
                }
                .frame(maxWidth: .infinity, alignment: .center)
                Spacer()
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 8).fill(card).frame(height: 46)
                    RoundedRectangle(cornerRadius: 8).fill(card).frame(height: 46)
                }
                RoundedRectangle(cornerRadius: 8).fill(card).frame(height: 22).padding(.top, 8)
                miniTabBar(active: 0, accent: accent).padding(.top, 5)

            case .search:
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.system(size: 8)).foregroundStyle(muted)
                    Text("Поиск").font(.system(size: 9)).foregroundStyle(muted)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(card, in: Capsule())
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 8).fill(card).frame(height: 50)
                    }
                }
                .padding(.top, 10)
                Spacer()
                miniTabBar(active: 1, accent: accent)

            case .library:
                HStack {
                    Text("Коллекция").font(.system(size: 13, weight: .bold)).foregroundStyle(fg)
                    Spacer()
                }
                RoundedRectangle(cornerRadius: 10).fill(accent.opacity(0.82)).frame(height: 42).padding(.top, 8)
                VStack(spacing: 7) {
                    ForEach(0..<4, id: \.self) { _ in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 5).fill(card).frame(width: 22, height: 22)
                            VStack(alignment: .leading, spacing: 3) {
                                Capsule().fill(fg.opacity(0.65)).frame(width: 68, height: 5)
                                Capsule().fill(muted.opacity(0.55)).frame(width: 44, height: 4)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.top, 9)
                Spacer()
                miniTabBar(active: 2, accent: accent)

            case .details:
                HStack {
                    Circle().fill(card).frame(width: 18, height: 18)
                    Spacer()
                }
                RoundedRectangle(cornerRadius: 12).fill(card).frame(width: 64, height: 64).padding(.top, 12)
                Capsule().fill(accent).frame(width: 58, height: 16).padding(.top, 8)
                VStack(spacing: 8) {
                    ForEach(0..<4, id: \.self) { _ in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 4).fill(card).frame(width: 20, height: 20)
                            VStack(alignment: .leading, spacing: 3) {
                                Capsule().fill(fg.opacity(0.62)).frame(width: 72, height: 5)
                                Capsule().fill(muted.opacity(0.50)).frame(width: 46, height: 4)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.top, 14)
                Spacer()

            case .player:
                HStack {
                    Circle().fill(card).frame(width: 16, height: 16)
                    Spacer()
                    Text("ИГРАЕТ").font(.system(size: 7, weight: .semibold)).foregroundStyle(muted)
                    Spacer()
                    Circle().fill(card).frame(width: 16, height: 16)
                }
                Spacer()
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(card.opacity(0.9))
                    .frame(width: 118, height: 118)
                Spacer()
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(fg.opacity(0.85)).frame(width: 86, height: 6.5)
                    Capsule().fill(muted.opacity(0.70)).frame(width: 54, height: 5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Capsule().fill(Color.white.opacity(0.28)).frame(height: 3).padding(.top, 10)
                HStack(spacing: 16) {
                    Circle().fill(Color.white.opacity(0.35)).frame(width: 12, height: 12)
                    Circle().fill(Color.white).frame(width: 28, height: 28)
                    Circle().fill(Color.white.opacity(0.35)).frame(width: 12, height: 12)
                }
                .padding(.top, 12)
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 26)
        .padding(.bottom, 15)
    }

    private func miniTabBar(active: Int, accent: Color) -> some View {
        HStack {
            ForEach(Array(["house.fill", "magnifyingglass", "heart.fill"].enumerated()), id: \.offset) { idx, symbol in
                Image(systemName: symbol)
                    .font(.system(size: 9))
                    .foregroundStyle(idx == active ? accent : Color.white.opacity(0.55))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 22)
        .background(Color.black.opacity(0.62), in: Capsule())
    }
}
