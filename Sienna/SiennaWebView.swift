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
        Coordinator(controller: controller)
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
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            webView.load(URLRequest(url: url))
        }
        if context.coordinator.lastSnapshot != snapshot {
            context.coordinator.lastSnapshot = snapshot
            controller.pushSnapshot(snapshot)
        }
    }
}
#elseif os(macOS)
struct SiennaWebView: NSViewRepresentable {
    let url: URL
    let snapshot: DuoSnapshot
    @ObservedObject var controller: WebViewController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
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
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            webView.load(URLRequest(url: url))
        }
        if context.coordinator.lastSnapshot != snapshot {
            context.coordinator.lastSnapshot = snapshot
            controller.pushSnapshot(snapshot)
        }
    }
}
#endif

@MainActor
private func makeWebViewConfiguration(initialSnapshot: DuoSnapshot) -> WKWebViewConfiguration {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .default()
    let script = WKUserScript(
        source: initialSnapshot.bridgeJavaScript(),
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true
    )
    config.userContentController.addUserScript(script)
    return config
}

extension SiennaWebView {
    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let controller: WebViewController
        var loadedURL: URL?
        var lastSnapshot: DuoSnapshot?

        init(controller: WebViewController) {
            self.controller = controller
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            controller.isLoading = true
            controller.lastError = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            controller.isLoading = false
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
