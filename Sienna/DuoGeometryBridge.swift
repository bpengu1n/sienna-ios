import Foundation
import SwiftUI

// Geometry is rounded before comparison and serialization to avoid insignificant updates.
struct RectPayload: Equatable, Codable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        self.x = (rect.origin.x * 100).rounded() / 100
        self.y = (rect.origin.y * 100).rounded() / 100
        self.width = (rect.size.width * 100).rounded() / 100
        self.height = (rect.size.height * 100).rounded() / 100
    }
}

struct InsetsPayload: Equatable, Codable, Sendable {
    let top: Double
    let leading: Double
    let bottom: Double
    let trailing: Double

    init(_ insets: EdgeInsets) {
        self.top = (insets.top * 100).rounded() / 100
        self.leading = (insets.leading * 100).rounded() / 100
        self.bottom = (insets.bottom * 100).rounded() / 100
        self.trailing = (insets.trailing * 100).rounded() / 100
    }
}

struct HingePayload: Equatable, Codable, Sendable {
    let angleDegrees: Double
    let status: String
}

struct ReservedRegionPayload: Equatable, Codable, Sendable {
    let id: String
    let kind: String
    let isActive: Bool
    let frame: RectPayload
    let margins: InsetsPayload
}

// Geometry shared with the dashboard; coordinates are relative to the web view viewport.
struct DuoSnapshot: Equatable, Codable, Sendable {
    let nativeShell: Bool
    let platform: String
    let viewport: RectPayload
    let safeArea: InsetsPayload
    let hinge: HingePayload?
    let divisionRegions: [ReservedRegionPayload]
    let occlusionRegions: [ReservedRegionPayload]

    static var empty: DuoSnapshot {
        DuoSnapshot(
            nativeShell: true,
            platform: currentPlatformName,
            viewport: RectPayload(.zero),
            safeArea: InsetsPayload(EdgeInsets()),
            hinge: nil,
            divisionRegions: [],
            occlusionRegions: []
        )
    }

    static var currentPlatformName: String {
        #if os(iOS)
        return "iOS"
        #elseif os(macOS)
        return "macOS"
        #else
        return "apple"
        #endif
    }

    func jsonString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{\"nativeShell\":true}"
        }
        return string
    }

    /// JavaScript snippet that updates `window.__siennaNative` and dispatches
    /// a `sienna:native-geometry` CustomEvent without violating strict CSP.
    func bridgeJavaScript() -> String {
        let json = jsonString()
        return """
        (function() {
          var payload = \(json);
          window.__siennaNative = payload;
          try {
            window.dispatchEvent(new CustomEvent('sienna:native-geometry', { detail: payload }));
          } catch (_) {}
        })();
        """
    }
}

@available(iOS 27.1, macOS 27.1, *)
extension DuoSnapshot {
    static func capture(proxy: GeometryProxy, safeAreaInsets: EdgeInsets, hinge: DeviceHinge?) -> DuoSnapshot {
        // Include inactive regions so the dashboard can observe their state transitions.
        let divisions = proxy.reservedRegions(kind: .division, options: .includeInactive).map { region in
            ReservedRegionPayload(
                id: String(describing: region.id),
                kind: "division",
                isActive: region.isActive,
                frame: RectPayload(region.frame),
                margins: InsetsPayload(region.margins)
            )
        }
        let occlusions = proxy.reservedRegions(kind: .occlusion, options: .includeInactive).map { region in
            ReservedRegionPayload(
                id: String(describing: region.id),
                kind: "occlusion",
                isActive: region.isActive,
                frame: RectPayload(region.frame),
                margins: InsetsPayload(region.margins)
            )
        }

        let hingePayload: HingePayload? = hinge.map { h in
            let statusName: String
            if h.status == .closed {
                statusName = "closed"
            } else if h.status == .partiallyOpen {
                statusName = "partiallyOpen"
            } else if h.status == .fullyOpen {
                statusName = "fullyOpen"
            } else {
                statusName = String(describing: h.status)
            }
            let roundedAngle = (h.angle.degrees * 10).rounded() / 10
            return HingePayload(angleDegrees: roundedAngle, status: statusName)
        }

        return DuoSnapshot(
            nativeShell: true,
            platform: currentPlatformName,
            viewport: RectPayload(CGRect(origin: .zero, size: proxy.size)),
            safeArea: InsetsPayload(safeAreaInsets),
            hinge: hingePayload,
            divisionRegions: divisions,
            occlusionRegions: occlusions
        )
    }
}
