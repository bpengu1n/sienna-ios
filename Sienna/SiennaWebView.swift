import SwiftUI
import WebKit

@MainActor
final class WebViewController: ObservableObject {
    weak var webView: WKWebView?
    @Published var isLoading = false
    @Published var lastError: String?
    @Published var clientCertRequested = false
    @Published var clientCertMissing = false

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

        init(controller: WebViewController, dashboardURL: URL) {
            self.controller = controller
            self.dashboardURL = dashboardURL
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
