import Foundation
import SwiftUI

@MainActor
final class ShellSettings: ObservableObject {
    private enum Keys {
        static let dashboardURL = "sienna.dashboardURL"
        static let certificateSummary = "sienna.certificateSummary"
        static let controlsExpanded = "sienna.controlsExpanded"
    }

    @Published var dashboardURLString: String {
        didSet {
            UserDefaults.standard.set(dashboardURLString, forKey: Keys.dashboardURL)
        }
    }

    // This is display metadata only; the credential itself remains in Keychain.
    @Published var certificateSummary: String? {
        didSet {
            UserDefaults.standard.set(certificateSummary, forKey: Keys.certificateSummary)
        }
    }

    @Published var controlsExpanded: Bool {
        didSet {
            UserDefaults.standard.set(controlsExpanded, forKey: Keys.controlsExpanded)
        }
    }

    init() {
        self.dashboardURLString = UserDefaults.standard.string(forKey: Keys.dashboardURL) ?? ""
        self.certificateSummary = UserDefaults.standard.string(forKey: Keys.certificateSummary)
        self.controlsExpanded = UserDefaults.standard.bool(forKey: Keys.controlsExpanded)
    }

    var validatedDashboardURL: URL? {
        let trimmed = dashboardURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            return nil
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        guard url.host != nil else {
            return nil
        }
        return url
    }
}
