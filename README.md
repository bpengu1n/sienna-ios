# Sienna iOS Shell

Thin native SwiftUI + `WKWebView` shell for the Sienna dashboard, with runtime mTLS client certificate support and an iOS 27.1+ iPhone Duo geometry/hinge bridge.

## Features (v1)

- **Runtime dashboard URL** — no private URLs or credentials are committed to this repository.
- **mTLS client certificate import** — import a PKCS#12 (`.p12` / `.pfx`) identity via the Settings sheet into the app's Keychain (`SecPKCS12Import`) and answer `WKNavigationDelegate` client-certificate challenges automatically.
- **iOS 27.1+ Duo Bridge** — reads `GeometryProxy.reservedRegions(kind:options:)` (`.division` + `.occlusion`, including inactive regions) and `.onHingeChange`, exposing live geometry to the web app via `window.__siennaNative` and the `sienna:native-geometry` `CustomEvent`.

## JS Bridge Contract

The shell injects `window.__siennaNative` at document start and dispatches `sienna:native-geometry` whenever viewport, safe area, reserved regions, or hinge state change:

```json
{
  "nativeShell": true,
  "platform": "iOS",
  "viewport": { "x": 0, "y": 0, "width": 867, "height": 669 },
  "safeArea": { "top": 0, "leading": 0, "bottom": 34, "trailing": 0 },
  "hinge": { "angleDegrees": 180.0, "status": "fullyOpen" },
  "divisionRegions": [],
  "occlusionRegions": []
}
```

## Running in Xcode

1. Clone this repository on your Mac and open `Sienna.xcodeproj` in Xcode 27.2+.
2. Select your signing team under **Signing & Capabilities**.
3. Run on an iPhone Duo simulator (Device Hub) or your physical device.
4. Tap the gear button to enter your Sienna dashboard URL and import your `.p12` client certificate.

## Push Notifications (APNs)

- `Sienna/Sienna.entitlements` enables `aps-environment` for iOS builds.
- When notification permission is granted in Settings, the shell registers with APNs and POSTs the hex device token over mTLS to `<dashboard-origin>/api/push/register` with JSON `{ token, bundle_id, platform, environment, device_name }`.
- Tapping a notification with a `url`, `path`, or `hash` key in `userInfo` navigates `WKWebView` to that same-origin destination and clears the app badge.
