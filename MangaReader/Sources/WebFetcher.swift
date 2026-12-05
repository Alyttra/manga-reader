import UIKit
import WebKit

/// Loads a page in a hidden in-app browser and returns its HTML. Used automatically when a site
/// blocks the app's plain requests (HTTP 403/503 browser checks), since a real browser engine
/// can usually pass those checks on its own.
@MainActor
final class WebFetcher {
    static let shared = WebFetcher()

    private var web: WKWebView?
    private var tail: Task<Void, Never>?

    /// Loads are done one at a time through a single hidden web view.
    func html(_ url: URL) async throws -> String {
        let previous = tail
        let task = Task { @MainActor () async throws -> String in
            await previous?.value
            return try await self.load(url)
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        web.customUserAgent = HTTP.safariUA
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        // Web views run more reliably when attached to a window, even if invisible.
        if let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            window.insertSubview(web, at: 0)
        }
        self.web = web
        return web
    }

    private func isChallenge(_ title: String, _ html: String) -> Bool {
        let t = title.lowercased()
        if t.contains("just a moment") || t.contains("attention required") || t.contains("checking your browser")
            || t.contains("ddos-guard") || t.contains("please wait") { return true }
        return html.contains("challenge-platform") && html.count < 30_000
    }

    private func load(_ url: URL) async throws -> String {
        let web = self.web ?? makeWebView()
        web.load(URLRequest(url: url))
        let deadline = Date().addingTimeInterval(30)
        try await Task.sleep(for: .milliseconds(700))
        while Date() < deadline {
            if !web.isLoading {
                let title = ((try? await web.evaluateJavaScript("document.title")) as? String) ?? ""
                let html = ((try? await web.evaluateJavaScript("document.documentElement.outerHTML")) as? String) ?? ""
                if !html.isEmpty && !isChallenge(title, html) {
                    await CookieBridge.copyWebCookiesToApp()
                    return html
                }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        web.stopLoading()
        throw HTTPError.status(403, url.host ?? "site")
    }
}
