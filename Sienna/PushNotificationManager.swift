import Foundation
import SwiftUI
import UserNotifications
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct PushDeepLink: Identifiable, Equatable {
    let id = UUID()
    /// Relative path/hash (e.g. "/#inbox") or absolute same-origin URL string.
    let target: String
}

enum PushRegistrationState: Equatable {
    case idle
    case registering
    case registered(Date)
    case endpointUnavailable
    case failed(String)

    var label: String {
        switch self {
        case .idle:
            return "Not synced"
        case .registering:
            return "Syncing…"
        case .registered:
            return "Synced"
        case .endpointUnavailable:
            return "Token ready (server endpoint not enabled yet)"
        case .failed(let message):
            return "Sync failed: \(message)"
        }
    }
}

@MainActor
final class PushNotificationManager: NSObject, ObservableObject {
    static let shared = PushNotificationManager()

    private enum Keys {
        static let deviceTokenHex = "sienna.apns.deviceTokenHex"
        static let lastSyncedKey = "sienna.apns.lastSyncedKey"
    }

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var deviceTokenHex: String?
    @Published private(set) var registrationState: PushRegistrationState = .idle
    @Published private(set) var lastError: String?
    @Published var pendingDeepLink: PushDeepLink?

    private var lastSyncedCompositeKey: String?

    private override init() {
        super.init()
        self.deviceTokenHex = UserDefaults.standard.string(forKey: Keys.deviceTokenHex)
        self.lastSyncedCompositeKey = UserDefaults.standard.string(forKey: Keys.lastSyncedKey)
    }

    static var apnsEnvironment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    static var platformName: String {
        #if os(iOS)
        return "ios"
        #elseif os(macOS)
        return "macos"
        #else
        return "unknown"
        #endif
    }

    var authorizationLabel: String {
        switch authorizationStatus {
        case .notDetermined: return "Not Requested"
        case .denied: return "Denied"
        case .authorized: return "Enabled"
        case .provisional: return "Provisional"
        case .ephemeral: return "Ephemeral"
        @unknown default: return "Unknown"
        }
    }

    var truncatedToken: String? {
        guard let token = deviceTokenHex, token.count > 16 else { return deviceTokenHex }
        return "\(token.prefix(8))…\(token.suffix(8))"
    }

    func configureDelegate() {
        UNUserNotificationCenter.current().delegate = self
    }

    func refreshAuthorizationStatus() {
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            self.authorizationStatus = settings.authorizationStatus
            if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                self.registerForRemoteNotifications()
            }
        }
    }

    func requestAuthorizationAndRegister() {
        lastError = nil
        Task {
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(
                    options: [.alert, .badge, .sound]
                )
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                self.authorizationStatus = settings.authorizationStatus
                if granted {
                    self.registerForRemoteNotifications()
                }
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    func registerForRemoteNotifications() {
        #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
        #elseif os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }

    func didRegister(deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        deviceTokenHex = hex
        lastError = nil
        UserDefaults.standard.set(hex, forKey: Keys.deviceTokenHex)
    }

    func didFailToRegister(error: Error) {
        lastError = error.localizedDescription
    }

    func clearBadge() {
        if #available(iOS 16.0, macOS 13.0, *) {
            Task {
                try? await UNUserNotificationCenter.current().setBadgeCount(0)
            }
        }
    }

    func syncTokenIfNeeded(dashboardURL: URL?, force: Bool = false) {
        guard let dashboardURL, let token = deviceTokenHex, !token.isEmpty else { return }
        let compositeKey = "\(dashboardURL.absoluteString)|\(token)|\(Self.apnsEnvironment)"
        if !force, lastSyncedCompositeKey == compositeKey, case .registered = registrationState {
            return
        }
        Task {
            await performTokenSync(dashboardURL: dashboardURL, token: token, compositeKey: compositeKey)
        }
    }

    func resolveDeepLink(_ deepLink: PushDeepLink, against dashboardURL: URL) -> URL? {
        let raw = deepLink.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("#") {
            var components = URLComponents(url: dashboardURL, resolvingAgainstBaseURL: false)
            components?.fragment = String(raw.dropFirst())
            return components?.url
        }
        if raw.hasPrefix("/") {
            return URL(string: raw, relativeTo: dashboardURL)?.absoluteURL
        }
        guard let candidate = URL(string: raw),
              candidate.scheme?.lowercased() == dashboardURL.scheme?.lowercased(),
              candidate.host?.lowercased() == dashboardURL.host?.lowercased(),
              (candidate.port ?? Self.defaultPort(for: candidate.scheme)) == (dashboardURL.port ?? Self.defaultPort(for: dashboardURL.scheme)) else {
            return nil
        }
        return candidate
    }

    private static func defaultPort(for scheme: String?) -> Int? {
        switch scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    private func performTokenSync(dashboardURL: URL, token: String, compositeKey: String) async {
        guard let endpoint = URL(string: "/api/push/register", relativeTo: dashboardURL)?.absoluteURL else {
            registrationState = .failed("Invalid dashboard URL")
            return
        }

        registrationState = .registering
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let bundleID = Bundle.main.bundleIdentifier ?? "com.bpengu1n.sienna"
        #if os(iOS)
        let deviceName = UIDevice.current.name
        #elseif os(macOS)
        let deviceName = Host.current().localizedName ?? "Mac"
        #else
        let deviceName = "Apple Device"
        #endif

        let payload: [String: String] = [
            "token": token,
            "bundle_id": bundleID,
            "platform": Self.platformName,
            "environment": Self.apnsEnvironment,
            "device_name": deviceName
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])
        } catch {
            registrationState = .failed(error.localizedDescription)
            return
        }

        let credential = ClientCertificateStore.shared.loadCredential()
        let delegate = MTLSSessionDelegate(dashboardURL: dashboardURL, credential: credential)
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                registrationState = .failed("Unexpected response")
                return
            }
            switch http.statusCode {
            case 200...299:
                lastSyncedCompositeKey = compositeKey
                UserDefaults.standard.set(compositeKey, forKey: Keys.lastSyncedKey)
                registrationState = .registered(Date())
            case 404, 405, 501:
                registrationState = .endpointUnavailable
            default:
                registrationState = .failed("HTTP \(http.statusCode)")
            }
        } catch {
            registrationState = .failed(error.localizedDescription)
        }
    }

    private func handleNotificationTarget(_ target: String?) {
        clearBadge()
        if let target,
           !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pendingDeepLink = PushDeepLink(target: target)
        }
    }
}

extension PushNotificationManager: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound, .badge])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let target = (userInfo["url"] as? String)
            ?? (userInfo["path"] as? String)
            ?? (userInfo["hash"] as? String)
        Task { @MainActor in
            self.handleNotificationTarget(target)
        }
        completionHandler()
    }
}

private final class MTLSSessionDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let expectedHost: String?
    private let expectedPort: Int?
    private let credential: URLCredential?

    init(dashboardURL: URL, credential: URLCredential?) {
        self.expectedHost = dashboardURL.host?.lowercased()
        let scheme = dashboardURL.scheme?.lowercased()
        self.expectedPort = dashboardURL.port ?? (scheme == "https" ? 443 : (scheme == "http" ? 80 : nil))
        self.credential = credential
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let space = challenge.protectionSpace
        guard let expectedHost,
              space.host.lowercased() == expectedHost,
              (expectedPort == nil || space.port == expectedPort),
              let credential else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, credential)
    }
}
