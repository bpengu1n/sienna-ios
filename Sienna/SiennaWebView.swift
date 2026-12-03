import SwiftUI
import WebKit
#if os(iOS)
import SafariServices
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct PresentedURL: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

@MainActor
final class WebViewController: ObservableObject {
    weak var webView: WKWebView?
    @Published var isLoading = false
    @Published var lastError: String?
    @Published var clientCertRequested = false
    @Published var clientCertMissing = false
    @Published var externalURL: PresentedURL?

    func reload() {
        lastError = nil
        clientCertMissing = false
        webView?.reload()
    }

    func load(_ url: URL) {
        lastError = nil
        clientCertMissing = false
        webView?.load(URLRequest(url: url))
    }

    func pushSnapshot(_ snapshot: DuoSnapshot) {
        guard let webView else { return }
        webView.evaluateJavaScript(snapshot.bridgeJavaScript(), completionHandler: nil)
    }

    func handleForegroundReturn(dashboardURL: URL?, snapshot: DuoSnapshot) {
        guard let webView else { return }
        if webView.url == nil, let dashboardURL {
            load(dashboardURL)
        } else {
            pushSnapshot(snapshot)
        }
    }
}

#if os(iOS)
struct SiennaWebView: UIViewRepresentable {
    let url: URL
    let snapshot: DuoSnapshot
    @ObservedObject var controller: WebViewController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, dashboardURL: url)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = makeWebViewConfiguration(initialSnapshot: snapshot)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        controller.webView = webView
        context.coordinator.loadedURL = url
        context.coordinator.lastSnapshot = snapshot
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        controller.webView = webView
        context.coordinator.dashboardURL = url
        if context.coordinator.lastSnapshot != snapshot {
            context.coordinator.lastSnapshot = snapshot
            updateGeometryScript(snapshot, in: webView.configuration.userContentController)
            controller.pushSnapshot(snapshot)
        }
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            webView.load(URLRequest(url: url))
        }
    }
}
#elseif os(macOS)
struct SiennaWebView: NSViewRepresentable {
    let url: URL
    let snapshot: DuoSnapshot
    @ObservedObject var controller: WebViewController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, dashboardURL: url)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = makeWebViewConfiguration(initialSnapshot: snapshot)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        controller.webView = webView
        context.coordinator.loadedURL = url
        context.coordinator.lastSnapshot = snapshot
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        controller.webView = webView
        context.coordinator.dashboardURL = url
        if context.coordinator.lastSnapshot != snapshot {
            context.coordinator.lastSnapshot = snapshot
            updateGeometryScript(snapshot, in: webView.configuration.userContentController)
            controller.pushSnapshot(snapshot)
        }
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            webView.load(URLRequest(url: url))
        }
    }
}
#endif

@MainActor
private func makeWebViewConfiguration(initialSnapshot: DuoSnapshot) -> WKWebViewConfiguration {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .default()
    updateGeometryScript(initialSnapshot, in: config.userContentController)
    return config
}

@MainActor
private func updateGeometryScript(_ snapshot: DuoSnapshot, in controller: WKUserContentController) {
    // Keep future navigations current; the live page is updated separately via evaluateJavaScript.
    // This controller currently owns only the geometry script.
    controller.removeAllUserScripts()
    let script = WKUserScript(
        source: snapshot.bridgeJavaScript(),
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true
    )
    controller.addUserScript(script)
}

extension SiennaWebView {
    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let controller: WebViewController
        var dashboardURL: URL
        var loadedURL: URL?
        var lastSnapshot: DuoSnapshot?
        private var lastTerminationDate: Date?
        private var rapidTerminationCount = 0

        init(controller: WebViewController, dashboardURL: URL) {
            self.controller = controller
            self.dashboardURL = dashboardURL
        }

        private static func defaultPort(for scheme: String?) -> Int? {
            switch scheme?.lowercased() {
            case "https": return 443
            case "http": return 80
            default: return nil
            }
        }

        private func isSameOrigin(_ url: URL) -> Bool {
            guard let scheme = url.scheme?.lowercased(),
                  let dashScheme = dashboardURL.scheme?.lowercased(),
                  scheme == dashScheme,
                  let host = url.host?.lowercased(),
                  let dashHost = dashboardURL.host?.lowercased(),
                  host == dashHost else {
                return false
            }
            let port = url.port ?? Self.defaultPort(for: scheme)
            let dashPort = dashboardURL.port ?? Self.defaultPort(for: dashScheme)
            return port == dashPort
        }

        private func openExternal(_ url: URL) {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" {
                #if os(iOS)
                controller.externalURL = PresentedURL(url: url)
                #elseif os(macOS)
                NSWorkspace.shared.open(url)
                #endif
            } else if !scheme.isEmpty,
                      scheme != "about",
                      scheme != "blob",
                      scheme != "data",
                      scheme != "javascript" {
                #if os(iOS)
                UIApplication.shared.open(url)
                #elseif os(macOS)
                NSWorkspace.shared.open(url)
                #endif
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            // Handle target="_blank" / window.open links instead of dropping them.
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                if isSameOrigin(url) {
                    webView.load(navigationAction.request)
                } else {
                    openExternal(url)
                }
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "about" || scheme == "blob" || scheme == "data" {
                decisionHandler(.allow)
                return
            }
            // Always hand off non-HTTP schemes (mailto:, tel:, sms:, etc.) to the OS.
            if scheme != "http" && scheme != "https" {
                openExternal(url)
                decisionHandler(.cancel)
                return
            }
            // Allow same-origin and subframe navigations inside WKWebView.
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if !isMainFrame || isSameOrigin(url) {
                decisionHandler(.allow)
                return
            }
            // Route off-origin main-frame links (dealer sites, stickers, etc.) to in-app Safari.
            openExternal(url)
            decisionHandler(.cancel)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            let now = Date()
            if let last = lastTerminationDate, now.timeIntervalSince(last) < 10 {
                rapidTerminationCount += 1
            } else {
                rapidTerminationCount = 1
            }
            lastTerminationDate = now

            if rapidTerminationCount <= 2 {
                controller.lastError = nil
                webView.reload()
            } else {
                controller.isLoading = false
                controller.lastError = "Web content process terminated repeatedly. Tap Retry to reload."
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            controller.isLoading = true
            controller.lastError = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            controller.isLoading = false
            // Deliver changes that arrived while the new document was loading.
            if let lastSnapshot {
                controller.pushSnapshot(lastSnapshot)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            controller.isLoading = false
            handleNavigationError(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            controller.isLoading = false
            handleNavigationError(error)
        }

        private func handleNavigationError(_ error: Error) {
            let nsError = error as NSError
            // Replacing a navigation cancels the previous request and is not a connection error.
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            controller.lastError = error.localizedDescription
        }

        func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate {
                // Redirects or embedded resources must not receive the dashboard identity.
                let space = challenge.protectionSpace
                guard dashboardURL.scheme?.lowercased() == "https",
                      space.host.lowercased() == dashboardURL.host?.lowercased(),
                      space.port == (dashboardURL.port ?? 443),
                      space.protocol?.lowercased() == "https" else {
                    completionHandler(.rejectProtectionSpace, nil)
                    return
                }
                controller.clientCertRequested = true
                if let credential = ClientCertificateStore.shared.loadCredential() {
                    controller.clientCertMissing = false
                    completionHandler(.useCredential, credential)
                } else {
                    controller.clientCertMissing = true
                    completionHandler(.performDefaultHandling, nil)
                }
                return
            }
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

#if os(iOS)
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        vc.dismissButtonStyle = .done
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
#endif
