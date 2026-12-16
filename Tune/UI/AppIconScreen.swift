import PhotosUI
import SwiftUI
import UIKit

struct AppIconSettingsView: View {
    @StateObject private var manager = AppIconManager.shared
    @EnvironmentObject private var session: Session
    @Environment(\.openURL) private var openURL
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
                    .contextMenu {
                        if let image {
                            Button {
                                Task {
                                    let ok = await manager.saveToPhotos(image)
                                    session.show(ok ? "Сохранено в Фото" : "Нет доступа к Фото")
                                }
                            } label: {
                                Label("Сохранить в Фото", systemImage: "square.and.arrow.down")
                            }
                        }
                        ShareLink(item: manager.imageURL(for: item)) {
                            Label("Поделиться PNG", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            if let url = URL(string: "shortcuts://create-shortcut") {
                                openURL(url)
                            }
                        } label: {
                            Label("Открыть «Команды»", systemImage: "arrow.up.forward.app")
                        }
                        Button(role: .destructive) {
                            manager.deleteCustom(item)
                        } label: {
                            Label("Удалить", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Удалить", role: .destructive) {
                            manager.deleteCustom(item)
                        }
                    }
                }
            } header: {
                Text("Мои иконки")
            } footer: {
                Text("Созданные иконки сохраняются здесь в списке, в формате 1024×1024. На iOS свою картинку можно поставить на рабочий стол через «Команды» («Открыть приложение» → Tune → «На экран Домой»).")
            }
        }
        .navigationTitle("Иконка приложения")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: pickedItem) { item in
            guard let item else { return }
            pickedItem = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let raw = UIImage(data: data) {
                    let prepared = await Task.detached(priority: .userInitiated) {
                        prepareSourceImage(raw, maxSide: 1600)
                    }.value
                    studioImage = IdentifiableImage(image: prepared)
                } else {
                    errorMessage = "Не удалось открыть выбранную картинку"
                }
            }
        }
        .sheet(item: $studioImage) { entry in
            CustomIconStudioSheet(initialSource: entry.image)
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
}

private struct IdentifiableImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

private func prepareSourceImage(_ image: UIImage, maxSide: CGFloat = 1600) -> UIImage {
    let longest = max(image.size.width, image.size.height)
    let scale = longest > maxSide && longest > 0 ? maxSide / longest : 1
    let targetSize = CGSize(
        width: max(1, (image.size.width * scale).rounded()),
        height: max(1, (image.size.height * scale).rounded())
    )
    if scale == 1 && image.imageOrientation == .up {
        return image
    }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
        image.draw(in: CGRect(origin: .zero, size: targetSize))
    }
}

private func rotateImageQuarterTurns(_ image: UIImage, steps: Int) -> UIImage {
    let normalized = ((steps % 4) + 4) % 4
    if normalized == 0 { return image }
    let angle = CGFloat(normalized) * (.pi / 2)
    let newSize = normalized % 2 == 0
        ? image.size
        : CGSize(width: image.size.height, height: image.size.width)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    return UIGraphicsImageRenderer(size: newSize, format: format).image { ctx in
        ctx.cgContext.translateBy(x: newSize.width / 2, y: newSize.height / 2)
        ctx.cgContext.rotate(by: angle)
        image.draw(in: CGRect(x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width, height: image.size.height))
    }
}

struct CustomIconStudioSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var session: Session
    @StateObject private var manager = AppIconManager.shared

    @State private var currentSource: UIImage
    @State private var orientedSource: UIImage
    @State private var replacementItem: PhotosPickerItem?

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
    @State private var previewTask: Task<Void, Never>?
    @State private var saving = false

    private let cropBoxSide: CGFloat = 224

    init(initialSource: UIImage) {
        _currentSource = State(initialValue: initialSource)
        _orientedSource = State(initialValue: initialSource)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        cropperCanvas
                        HStack(spacing: 8) {
                            Button {
                                applyRotation((rotationSteps + 1) % 4)
                            } label: {
                                Label("Повернуть", systemImage: "rotate.right")
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(Theme.text.opacity(0.1), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                resetCrop()
                            } label: {
                                Label("Сброс", systemImage: "arrow.counterclockwise")
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(Theme.text.opacity(0.1), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            PhotosPicker(selection: $replacementItem, matching: .images) {
                                Label("Фото", systemImage: "photo")
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(Theme.text.opacity(0.1), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        HStack(spacing: 10) {
                            Text("Масштаб")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.dim)
                            Slider(value: $zoom, in: 1...5, onEditingChanged: { editing in
                                if !editing {
                                    lastZoom = zoom
                                    clampOffset()
                                    schedulePreview(delayMs: 0)
                                }
                            })
                            .tint(Theme.accentText)
                        }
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
                        Slider(value: $options.contentScale, in: 0.62...1.0, onEditingChanged: { editing in
                            if !editing {
                                schedulePreview(delayMs: 0)
                            }
                        })
                        .tint(Theme.accentText)
                    }

                    TextField("Название ярлыка", text: $iconLabel)
                }

                Section {
                    Button {
                        saveIcon(toPhotos: false, dismissAfter: true)
                    } label: {
                        Label(saving ? "Сохранение…" : "Сохранить в список", systemImage: "checkmark.circle.fill")
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.accentText)
                    }
                    .disabled(saving)

                    Button {
                        saveIcon(toPhotos: true, dismissAfter: false)
                    } label: {
                        Label("Сохранить в Фото", systemImage: "square.and.arrow.down")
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
                    Text("Нажмите «Сохранить в список», чтобы иконка всегда оставалась в «Мои иконки» в Tune, или сразу экспортируйте её в Фото.")
                }
            }
            .navigationTitle("Своя иконка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .onAppear { schedulePreview(delayMs: 0) }
            .onDisappear { previewTask?.cancel() }
            .onChange(of: options.style) { _ in schedulePreview(delayMs: 0) }
            .onChange(of: options.backdrop) { _ in schedulePreview(delayMs: 0) }
            .onChange(of: options.enhance) { _ in schedulePreview(delayMs: 0) }
            .onChange(of: options.contentScale) { _ in schedulePreview(delayMs: 70) }
            .onChange(of: zoom) { _ in
                clampOffset()
                schedulePreview(delayMs: 70)
            }
            .onChange(of: replacementItem) { item in
                guard let item else { return }
                replacementItem = nil
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let raw = UIImage(data: data) {
                        let prepared = await Task.detached(priority: .userInitiated) {
                            prepareSourceImage(raw, maxSide: 1600)
                        }.value
                        currentSource = prepared
                        orientedSource = prepared
                        rotationSteps = 0
                        zoom = 1
                        lastZoom = 1
                        offset = .zero
                        lastOffset = .zero
                        schedulePreview(delayMs: 0)
                    } else {
                        session.show("Не удалось открыть выбранную картинку")
                    }
                }
            }
        }
    }

    private var cropperCanvas: some View {
        let imgW = max(orientedSource.size.width, 1)
        let imgH = max(orientedSource.size.height, 1)
        let baseScale = cropBoxSide / min(imgW, imgH)
        let displayW = imgW * baseScale * zoom
        let displayH = imgH * baseScale * zoom

        // Keep fixed-size Color container as layout root so zooming Image inside .overlay never widens the Form row.
        return Color(white: 0.08)
            .frame(maxWidth: .infinity)
            .frame(height: 268)
            .overlay {
                Image(uiImage: orientedSource)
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
                        schedulePreview(delayMs: 0)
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
                        schedulePreview(delayMs: 0)
                    }
            )
    }

    private func applyRotation(_ steps: Int) {
        rotationSteps = steps
        offset = .zero
        lastOffset = .zero
        let src = currentSource
        Task {
            let rotated = await Task.detached(priority: .userInitiated) {
                rotateImageQuarterTurns(src, steps: steps)
            }.value
            orientedSource = rotated
            clampOffset()
            schedulePreview(delayMs: 0)
        }
    }

    private func resetCrop() {
        rotationSteps = 0
        zoom = 1
        lastZoom = 1
        offset = .zero
        lastOffset = .zero
        orientedSource = currentSource
        schedulePreview(delayMs: 0)
    }

    private func clampOffset() {
        let imgW = max(orientedSource.size.width, 1)
        let imgH = max(orientedSource.size.height, 1)
        let baseScale = cropBoxSide / min(imgW, imgH)
        let displayW = imgW * baseScale * zoom
        let displayH = imgH * baseScale * zoom
        let maxX = max(0, (displayW - cropBoxSide) * 0.5)
        let maxY = max(0, (displayH - cropBoxSide) * 0.5)
        let clampedW = min(max(offset.width, -maxX), maxX)
        let clampedH = min(max(offset.height, -maxY), maxY)
        if offset.width != clampedW || offset.height != clampedH {
            offset = CGSize(width: clampedW, height: clampedH)
        }
    }

    private func extractCropped(sidePx: Int) -> UIImage {
        let oriented = orientedSource
        let imgW = max(oriented.size.width, 1)
        let imgH = max(oriented.size.height, 1)
        let baseScale = cropBoxSide / min(imgW, imgH)
        let totalScale = baseScale * zoom
        let outScale = CGFloat(sidePx) / cropBoxSide

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: sidePx, height: sidePx), format: format).image { _ in
            let drawW = imgW * totalScale * outScale
            let drawH = imgH * totalScale * outScale
            let drawX = (CGFloat(sidePx) - drawW) * 0.5 + offset.width * outScale
            let drawY = (CGFloat(sidePx) - drawH) * 0.5 + offset.height * outScale
            oriented.draw(in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        }
    }

    private func schedulePreview(delayMs: UInt64) {
        previewTask?.cancel()
        previewTask = Task {
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                if Task.isCancelled { return }
            }
            let cropped = extractCropped(sidePx: 512)
            let currentOptions = options
            let rendered = await Task.detached(priority: .userInitiated) {
                CustomIconProcessor.render(source: cropped, options: currentOptions, sizePx: 512)
            }.value
            if Task.isCancelled { return }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tune-custom-icon.png")
            await Task.detached(priority: .utility) {
                if let data = rendered.pngData() {
                    try? data.write(to: tmp, options: .atomic)
                }
            }.value
            if Task.isCancelled { return }
            previewImage = rendered
            exportURL = tmp
        }
    }

    private func saveIcon(toPhotos: Bool, dismissAfter: Bool) {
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
                session.show(ok ? "Иконка 1024×1024 сохранена в список и Фото" : "Сохранено в список (нет доступа к Фото)")
            } else {
                session.show("Иконка сохранена в список")
            }
            saving = false
            if dismissAfter {
                dismiss()
            }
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
