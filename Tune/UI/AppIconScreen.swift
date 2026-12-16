import PhotosUI
import SwiftUI
import UIKit

struct AppIconSettingsView: View {
    @StateObject private var manager = AppIconManager.shared
    @EnvironmentObject private var session: Session
    @State private var pickedItem: PhotosPickerItem?
    @State private var studioImage: IdentifiableImage?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                ForEach(BuiltinAppIcon.allCases) { icon in
                    Button {
                        applyIcon(icon)
                    } label: {
                        HStack(spacing: 14) {
                            Image(icon.previewAsset)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Theme.text.opacity(0.12), lineWidth: 0.5)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(icon.title)
                                    .font(.scaled(size: 16, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                                Text(icon.subtitle)
                                    .font(.scaled(size: 13))
                                    .foregroundStyle(Theme.dim)
                            }
                            Spacer()
                            if manager.current == icon {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Theme.accentText)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Встроенные иконки")
            }

            Section {
                PhotosPicker(selection: $pickedItem, matching: .images) {
                    Label("Создать из картинки", systemImage: "photo.badge.plus")
                        .foregroundStyle(Theme.accentText)
                }

                ForEach(manager.customIcons) { item in
                    let image = manager.loadImage(for: item)
                    HStack(spacing: 12) {
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Theme.raised)
                                .frame(width: 48, height: 48)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label)
                                .font(.scaled(size: 15, weight: .medium))
                                .foregroundStyle(Theme.text)
                            Text("Нажмите, чтобы сохранить в Фото")
                                .font(.scaled(size: 12))
                                .foregroundStyle(Theme.dim)
                        }
                        Spacer()
                        ShareLink(item: manager.imageURL(for: item)) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 16))
                                .foregroundStyle(Theme.dim)
                        }
                        .buttonStyle(.plain)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard let image else { return }
                        Task {
                            let ok = await manager.saveToPhotos(image)
                            session.show(ok ? "Сохранено в Фото" : "Нет доступа к Фото")
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Удалить", role: .destructive) {
                            manager.deleteCustom(item)
                        }
                    }
                }
            } header: {
                Text("Своя иконка")
            } footer: {
                Text("Загрузите картинку, обрежьте нужную часть и выберите стиль — Tune сделает готовую иконку 1024×1024. На iOS свою картинку можно поставить на экран через приложение «Команды» («Открыть приложение» → Tune → «На экран Домой»).")
            }
        }
        .navigationTitle("Иконка приложения")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: pickedItem) { item in
            guard let item else { return }
            pickedItem = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    studioImage = IdentifiableImage(image: normalizedOrientation(image))
                } else {
                    errorMessage = "Не удалось открыть выбранную картинку"
                }
            }
        }
        .sheet(item: $studioImage) { entry in
            CustomIconStudioSheet(source: entry.image)
        }
        .alert("Иконка приложения", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func applyIcon(_ icon: BuiltinAppIcon) {
        Task {
            do {
                try await manager.apply(icon)
                session.show("Иконка «\(icon.title)» установлена")
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func normalizedOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}

private struct IdentifiableImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct CustomIconStudioSheet: View {
    let source: UIImage

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var session: Session
    @StateObject private var manager = AppIconManager.shared

    @State private var rotationSteps = 0
    @State private var zoom: CGFloat = 1.0
    @State private var lastZoom: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var dragging = false

    @State private var options = CustomIconOptions()
    @State private var iconLabel = "Tune"
    @State private var previewImage: UIImage?
    @State private var exportURL: URL?
    @State private var saving = false

    private let cropBoxSide: CGFloat = 240

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        cropperCanvas
                        HStack(spacing: 10) {
                            Button {
                                rotationSteps = (rotationSteps + 1) % 4
                                offset = .zero
                                lastOffset = .zero
                                refreshPreview()
                            } label: {
                                Label("Повернуть", systemImage: "rotate.right")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 34)
                                    .background(Theme.text.opacity(0.1), in: Capsule())
                            }
                            Button {
                                rotationSteps = 0
                                zoom = 1
                                lastZoom = 1
                                offset = .zero
                                lastOffset = .zero
                                refreshPreview()
                            } label: {
                                Label("Сброс", systemImage: "arrow.counterclockwise")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 34)
                                    .background(Theme.text.opacity(0.1), in: Capsule())
                            }
                        }
                        .buttonStyle(.plain)
                        Slider(value: $zoom, in: 1...5) {
                            Text("Масштаб")
                        } onEditingChanged: { editing in
                            if !editing {
                                lastZoom = zoom
                                clampOffset()
                                refreshPreview()
                            }
                        }
                        .tint(Theme.accentText)
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text("Область обрезки")
                }

                Section {
                    HStack(spacing: 18) {
                        if let previewImage {
                            Image(uiImage: previewImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 78, height: 78)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                        } else {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Theme.raised)
                                .frame(width: 78, height: 78)
                        }
                        VStack(spacing: 6) {
                            if let previewImage {
                                Image(uiImage: previewImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            }
                            Text(iconLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Tune" : iconLabel)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.dim)
                                .lineLimit(1)
                        }
                        .padding(10)
                        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 4)
                } header: {
                    Text("Предпросмотр")
                }

                Section("Обработка и фон") {
                    Picker("Стиль", selection: $options.style) {
                        ForEach(CustomIconStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Фон", selection: $options.backdrop) {
                        ForEach(CustomIconBackdrop.allCases) { backdrop in
                            Text(backdrop.title).tag(backdrop)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("Улучшить чёткость и цвета", isOn: $options.enhance)
                        .tint(Theme.accentText)

                    HStack {
                        Text("Объект")
                        Slider(value: $options.contentScale, in: 0.62...1.0)
                            .tint(Theme.accentText)
                    }

                    TextField("Название ярлыка", text: $iconLabel)
                }

                Section {
                    Button {
                        saveIcon(toPhotos: true)
                    } label: {
                        Label(saving ? "Сохранение…" : "Сохранить в Фото", systemImage: "square.and.arrow.down")
                            .foregroundStyle(Theme.accentText)
                    }
                    .disabled(saving)

                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("Поделиться PNG", systemImage: "square.and.arrow.up")
                        }
                    }

                    Button {
                        if let url = URL(string: "shortcuts://create-shortcut") {
                            openURL(url)
                        }
                    } label: {
                        Label("Открыть «Команды»", systemImage: "arrow.up.forward.app")
                    }
                } footer: {
                    Text("1. Сохраните иконку в Фото.\n2. Откройте «Команды» → «+» → «Открыть приложение» → выберите Tune.\n3. Нажмите «Поделиться» → «На экран Домой» и выберите сохранённую картинку.")
                }
            }
            .navigationTitle("Своя иконка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .onAppear { refreshPreview() }
            .onChange(of: options) { _ in refreshPreview() }
            .onChange(of: zoom) { _ in clampOffset() }
        }
    }

    private var cropperCanvas: some View {
        let oriented = orientedImage(source, steps: rotationSteps)
        let imgW = max(oriented.size.width, 1)
        let imgH = max(oriented.size.height, 1)
        let baseScale = cropBoxSide / min(imgW, imgH)
        let displayW = imgW * baseScale * zoom
        let displayH = imgH * baseScale * zoom

        return ZStack {
            Color(white: 0.08)
            Image(uiImage: oriented)
                .resizable()
                .frame(width: displayW, height: displayH)
                .offset(offset)

            Color.black.opacity(0.55)
                .reverseSquircleMask(side: cropBoxSide, radius: cropBoxSide * 0.22)
                .allowsHitTesting(false)

            RoundedRectangle(cornerRadius: cropBoxSide * 0.22, style: .continuous)
                .stroke(Color.white.opacity(0.85), lineWidth: 2)
                .frame(width: cropBoxSide, height: cropBoxSide)
                .allowsHitTesting(false)

            if dragging {
                Path { path in
                    let third = cropBoxSide / 3
                    for i in 1...2 {
                        let p = CGFloat(i) * third
                        path.move(to: CGPoint(x: p, y: 0))
                        path.addLine(to: CGPoint(x: p, y: cropBoxSide))
                        path.move(to: CGPoint(x: 0, y: p))
                        path.addLine(to: CGPoint(x: cropBoxSide, y: p))
                    }
                }
                .stroke(Color.white.opacity(0.35), lineWidth: 1)
                .frame(width: cropBoxSide, height: cropBoxSide)
                .allowsHitTesting(false)
            }
        }
        .frame(height: 280)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .gesture(
            DragGesture()
                .onChanged { value in
                    dragging = true
                    offset = CGSize(
                        width: lastOffset.width + value.translation.width,
                        height: lastOffset.height + value.translation.height
                    )
                    clampOffset()
                }
                .onEnded { _ in
                    dragging = false
                    clampOffset()
                    lastOffset = offset
                    refreshPreview()
                }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    zoom = min(max(lastZoom * value, 1), 5)
                    clampOffset()
                }
                .onEnded { _ in
                    lastZoom = zoom
                    clampOffset()
                    refreshPreview()
                }
        )
    }

    private func clampOffset() {
        let oriented = orientedImage(source, steps: rotationSteps)
        let imgW = max(oriented.size.width, 1)
        let imgH = max(oriented.size.height, 1)
        let baseScale = cropBoxSide / min(imgW, imgH)
        let displayW = imgW * baseScale * zoom
        let displayH = imgH * baseScale * zoom
        let maxX = max(0, (displayW - cropBoxSide) * 0.5)
        let maxY = max(0, (displayH - cropBoxSide) * 0.5)
        offset.width = min(max(offset.width, -maxX), maxX)
        offset.height = min(max(offset.height, -maxY), maxY)
    }

    private func extractCropped(sidePx: Int) -> UIImage {
        let oriented = orientedImage(source, steps: rotationSteps)
        let imgW = max(oriented.size.width, 1)
        let imgH = max(oriented.size.height, 1)
        let baseScale = cropBoxSide / min(imgW, imgH)
        let totalScale = baseScale * zoom
        let outScale = CGFloat(sidePx) / cropBoxSide

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: sidePx, height: sidePx), format: format).image { ctx in
            let drawW = imgW * totalScale * outScale
            let drawH = imgH * totalScale * outScale
            let drawX = (CGFloat(sidePx) - drawW) * 0.5 + offset.width * outScale
            let drawY = (CGFloat(sidePx) - drawH) * 0.5 + offset.height * outScale
            oriented.draw(in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        }
    }

    private func refreshPreview() {
        let cropped = extractCropped(sidePx: 512)
        let currentOptions = options
        Task.detached(priority: .userInitiated) {
            let rendered = CustomIconProcessor.render(source: cropped, options: currentOptions, sizePx: 512)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tune-custom-icon.png")
            if let data = rendered.pngData() {
                try? data.write(to: tmp, options: .atomic)
            }
            await MainActor.run {
                previewImage = rendered
                exportURL = tmp
            }
        }
    }

    private func saveIcon(toPhotos: Bool) {
        saving = true
        let cropped = extractCropped(sidePx: 1024)
        let currentOptions = options
        let label = iconLabel
        Task {
            let rendered = await Task.detached(priority: .userInitiated) {
                CustomIconProcessor.render(source: cropped, options: currentOptions, sizePx: 1024)
            }.value
            manager.saveCustom(label: label, image: rendered)
            if toPhotos {
                let ok = await manager.saveToPhotos(rendered)
                session.show(ok ? "Иконка 1024×1024 сохранена в Фото" : "Сохранено в Tune (нет доступа к Фото)")
            }
            saving = false
        }
    }

    private func orientedImage(_ image: UIImage, steps: Int) -> UIImage {
        let normalized = steps % 4
        if normalized == 0 { return image }
        let angle = CGFloat(normalized) * (.pi / 2)
        let newSize = normalized % 2 == 0
            ? image.size
            : CGSize(width: image.size.height, height: image.size.width)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { ctx in
            ctx.cgContext.translateBy(x: newSize.width / 2, y: newSize.height / 2)
            ctx.cgContext.rotate(by: angle)
            image.draw(in: CGRect(x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width, height: image.size.height))
        }
    }
}

private extension View {
    func reverseSquircleMask(side: CGFloat, radius: CGFloat) -> some View {
        mask(
            Rectangle()
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .frame(width: side, height: side)
                        .blendMode(.destinationOut)
                )
                .compositingGroup()
        )
    }
}
