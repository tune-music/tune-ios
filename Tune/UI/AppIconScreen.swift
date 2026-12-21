import SwiftUI

struct AppIconSettingsView: View {
    @StateObject private var manager = AppIconManager.shared
    @EnvironmentObject private var session: Session
    @State private var errorMessage: String?

    var body: some View {
        Form {
            ForEach(AppIconGroup.allCases) { group in
                let items = BuiltinAppIcon.allCases.filter { $0.group == group }
                Section {
                    ForEach(items) { icon in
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
                    Text(group.title)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .themedScreenBackground(.details)
        .navigationTitle("Иконка приложения")
        .navigationBarTitleDisplayMode(.inline)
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
                session.show("Иконка «\(icon.displayTitle)» установлена")
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}
