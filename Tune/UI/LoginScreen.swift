import SwiftUI
import WebKit

/// Вход как в официальном клиенте: страница OAuth Яндекса возвращает токен на адрес
/// music-application://desktop/oauth. Пароль видит только страница Яндекса.
struct LoginScreen: View {
    @EnvironmentObject private var session: Session
    @State private var showWeb = false
    @State private var failed = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "slider.vertical.3")
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("Tune")
                .font(.scaled(size: 40, weight: .bold))
            Text("Яндекс Музыка без цензуры\nи с офлайн-библиотекой")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            if session.adding {
                Text("Вход ещё одним аккаунтом")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if failed {
                Text("Войти не получилось. Попробуйте ещё раз.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button {
                failed = false
                showWeb = true
            } label: {
                Text("Войти через Яндекс")
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 24)
            .padding(.bottom, session.adding ? 4 : 32)
            if session.adding {
                Button("Отмена") { session.adding = false }
                    .foregroundStyle(.white)
                    .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $showWeb) {
            NavigationStack {
                LoginWeb { token in
                    showWeb = false
                    if let token {
                        session.login(token: token)
                    } else {
                        failed = true
                    }
                }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Вход в Яндекс")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { showWeb = false }
                    }
                }
            }
        }
    }
}

private struct LoginWeb: UIViewRepresentable {
    private static let clientId = "97fe03033fa34407ac9bcf91d5afed5b"
    private static let redirect = "music-application://desktop/oauth"

    let done: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(done: done)
    }

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .black
        var parts = URLComponents(string: "https://oauth.yandex.ru/authorize")!
        parts.queryItems = [
            URLQueryItem(name: "response_type", value: "token"),
            URLQueryItem(name: "display", value: "popup"),
            URLQueryItem(name: "scope", value: "music:content"),
            URLQueryItem(name: "scope", value: "music:read"),
            URLQueryItem(name: "scope", value: "music:write"),
            URLQueryItem(name: "client_id", value: Self.clientId),
            URLQueryItem(name: "redirect_uri", value: Self.redirect),
            URLQueryItem(name: "state", value: context.coordinator.state),
            URLQueryItem(name: "origin", value: "music_desktop"),
            URLQueryItem(name: "language", value: "ru"),
        ]
        if let url = parts.url {
            view.load(URLRequest(url: url))
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        private let done: (String?) -> Void
        private var finished = false

        init(done: @escaping (String?) -> Void) {
            self.done = done
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url, url.scheme == "music-application" else { return .allow }
            if !finished {
                finished = true
                done(token(in: url.absoluteString))
            }
            return .cancel
        }

        /// Токен из адреса возврата. Чужой state — не наш ответ.
        private func token(in address: String) -> String? {
            guard let hash = address.firstIndex(of: "#") else { return nil }
            var values: [String: String] = [:]
            for pair in address[address.index(after: hash)...].split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
            }
            guard values["state"] == state, let token = values["access_token"], !token.isEmpty else { return nil }
            return token
        }
    }
}

struct VkLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var checkTrigger = 0

    var body: some View {
        NavigationStack {
            VkLoginWeb(checkTrigger: checkTrigger) {
                Session.shared.show("ВКонтакте подключён")
                dismiss()
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Вход во ВКонтакте")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { checkTrigger += 1 }
                }
            }
        }
    }
}

private struct VkLoginWeb: UIViewRepresentable {
    let checkTrigger: Int
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDone: onDone)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .black
        if let url = URL(string: "https://m.vk.ru/") {
            view.load(URLRequest(url: url))
        }
        context.coordinator.startPolling(webView: view)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        if checkTrigger != context.coordinator.lastCheckTrigger {
            context.coordinator.lastCheckTrigger = checkTrigger
            context.coordinator.checkCookies(from: view, manual: true)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private static let domains = [
            "vk.ru", "vk.com", "vk.me", "id.vk.com", "id.vk.ru",
            "login.vk.ru", "login.vk.com", "vkid.ru",
            "mail.ru", "my.mail.ru", "account.mail.ru",
        ]
        private let onDone: () -> Void
        private var finished = false
        private var exchanging = false
        private var lastTriedCookie = ""
        private var pollTask: Task<Void, Never>?
        var lastCheckTrigger = 0

        init(onDone: @escaping () -> Void) {
            self.onDone = onDone
        }

        func startPolling(webView: WKWebView) {
            pollTask?.cancel()
            pollTask = Task { @MainActor [weak self, weak webView] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard let self, let webView, !self.finished, !Task.isCancelled else { break }
                    self.checkCookies(from: webView, manual: false)
                }
            }
        }

        func stopPolling() {
            pollTask?.cancel()
            pollTask = nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            let scheme = url.scheme?.lowercased() ?? ""
            if navigationAction.targetFrame?.isMainFrame != true {
                return (scheme == "https" || scheme == "about") ? .allow : .cancel
            }
            let host = url.host?.lowercased() ?? ""
            guard scheme == "https",
                  Self.domains.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) else {
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            checkCookies(from: webView, manual: false)
        }

        func checkCookies(from webView: WKWebView, manual: Bool) {
            guard !finished else { return }
            if exchanging {
                if manual { Session.shared.show("Проверяем вход…") }
                return
            }
            let currentPath = webView.url?.path ?? ""
            let store = webView.configuration.websiteDataStore.httpCookieStore
            store.getAllCookies { [weak self] cookies in
                Task { @MainActor [weak self] in
                    guard let self, !self.finished, !self.exchanging else { return }
                    var pairs: [String: String] = [:]
                    for cookie in cookies {
                        let domain = cookie.domain.lowercased()
                        if domain.hasSuffix("vk.ru") || domain.hasSuffix("vk.com") || domain.hasSuffix("vkid.ru") {
                            pairs[cookie.name] = cookie.value
                        }
                    }
                    let merged = pairs.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
                    let hasSession = merged.contains("remixsid=") || merged.contains("remixdsid=") || merged.contains("remixnsid=")
                    guard hasSession else {
                        if manual { Session.shared.show("Сначала войдите в аккаунт ВКонтакте") }
                        return
                    }
                    if !manual && merged == self.lastTriedCookie { return }
                    self.lastTriedCookie = merged
                    self.exchanging = true
                    let ok = await ExternalAudio.shared.connectVk(cookie: merged)
                    self.exchanging = false
                    if ok && !self.finished {
                        self.finished = true
                        self.stopPolling()
                        self.onDone()
                    } else if manual || currentPath.contains("/feed") || currentPath.contains("/audio") || currentPath.contains("/menu") {
                        Session.shared.show("Не удалось завершить вход во ВКонтакте, попробуйте ещё раз")
                    }
                }
            }
        }
    }
}
