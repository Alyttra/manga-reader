import SwiftUI
import WebKit

/// Opens a site in an in-app browser so the user can pass its "checking your browser" page
/// (Cloudflare and similar). The cookies it earns are then shared with the app's own requests.
struct SiteBrowserView: View {
    let source: SourceID
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var syncing = false

    var body: some View {
        NavigationStack {
            WebViewContainer(url: url, title: $title)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(title.isEmpty ? SourceRegistry.name(source) : title)
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top) {
                    Text("If you see a check or captcha, complete it. Once the site's normal page shows, tap Done.")
                        .font(.footnote)
                        .frame(maxWidth: .infinity)
                        .padding(8)
                        .background(.thinMaterial)
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            syncing = true
                            Task {
                                await CookieBridge.copyWebCookiesToApp()
                                dismiss()
                            }
                        }
                        .disabled(syncing)
                    }
                }
        }
    }
}

enum CookieBridge {
    @MainActor
    static func copyWebCookiesToApp() async {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        for c in cookies { HTTPCookieStorage.shared.setCookie(c) }
    }
}

private struct WebViewContainer: UIViewRepresentable {
    let url: URL
    @Binding var title: String

    func makeCoordinator() -> Coordinator { Coordinator(title: $title) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: config)
        // Use the same browser identity as the app's own requests, so the earned cookies are accepted.
        web.customUserAgent = HTTP.safariUA
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        var title: Binding<String>
        init(title: Binding<String>) { self.title = title }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            title.wrappedValue = webView.title ?? ""
            Task { await CookieBridge.copyWebCookiesToApp() }
        }
    }
}
