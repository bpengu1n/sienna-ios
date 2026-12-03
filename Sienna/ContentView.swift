import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var settings = ShellSettings()
    @StateObject private var webController = WebViewController()
    @ObservedObject private var pushManager = PushNotificationManager.shared
    @State private var showingSettings = false
    @State private var latestSnapshot: DuoSnapshot = .empty
    @State private var wasBackgrounded = false

    private static let shellBackground = Color(red: 0x14 / 255.0, green: 0x11 / 255.0, blue: 0x0F / 255.0)

    var body: some View {
        NavigationStack {
            // Capture the original insets before extending the dashboard into the safe area.
            GeometryReader { safeAreaProxy in
                ZStack {
                    Self.shellBackground
                        .ignoresSafeArea()

                    Group {
                        if #available(iOS 27.1, macOS 27.1, *) {
                            DuoAwareContainer(
                                safeAreaInsets: safeAreaProxy.safeAreaInsets,
                                hasDashboardURL: settings.validatedDashboardURL != nil,
                                onReload: { webController.reload() },
                                onOpenSettings: { showingSettings = true },
                                onSnapshot: { snapshot in
                                    if latestSnapshot != snapshot {
                                        latestSnapshot = snapshot
                                    }
                                }
                            ) { snapshot, hasNativeSideBar in
                                shellContent(snapshot: snapshot, hasNativeSideBar: hasNativeSideBar)
                            }
                        } else {
                            GeometryReader { proxy in
                                let snapshot = DuoSnapshot(
                                    nativeShell: true,
                                    platform: DuoSnapshot.currentPlatformName,
                                    viewport: RectPayload(CGRect(origin: .zero, size: proxy.size)),
                                    safeArea: InsetsPayload(safeAreaProxy.safeAreaInsets),
                                    hinge: nil,
                                    divisionRegions: [],
                                    occlusionRegions: []
                                )
                                shellContent(snapshot: snapshot, hasNativeSideBar: false)
                                    .onChange(of: snapshot) { _, newValue in
                                        latestSnapshot = newValue
                                    }
                                    .onAppear {
                                        latestSnapshot = snapshot
                                    }
                            }
                            #if os(iOS)
                            .toolbarVisibility(.hidden, for: .navigationBar)
                            #endif
                        }
                    }
                    #if os(iOS)
                    .ignoresSafeArea(.container, edges: .vertical)
                    #endif
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingSettings) {
            // A changed URL is loaded by the web view update; an unchanged one needs a reload.
            SettingsSheet(settings: settings, pushManager: pushManager, snapshot: latestSnapshot) { urlChanged in
                if !urlChanged {
                    webController.reload()
                }
                pushManager.syncTokenIfNeeded(dashboardURL: settings.validatedDashboardURL, force: urlChanged)
            }
        }
        #if os(iOS)
        .sheet(item: $webController.externalURL) { item in
            SafariView(url: item.url)
                .ignoresSafeArea()
        }
        #endif
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                wasBackgrounded = true
            case .active:
                pushManager.clearBadge()
                pushManager.refreshAuthorizationStatus()
                if wasBackgrounded {
                    wasBackgrounded = false
                    webController.handleForegroundReturn(
                        dashboardURL: settings.validatedDashboardURL,
                        snapshot: latestSnapshot
                    )
                    pushManager.syncTokenIfNeeded(dashboardURL: settings.validatedDashboardURL)
                }
            default:
                break
            }
        }
        .onChange(of: pushManager.deviceTokenHex) { _, _ in
            pushManager.syncTokenIfNeeded(dashboardURL: settings.validatedDashboardURL)
        }
        .onChange(of: pushManager.pendingDeepLink) { _, deepLink in
            guard let deepLink, let dashboardURL = settings.validatedDashboardURL else { return }
            if let targetURL = pushManager.resolveDeepLink(deepLink, against: dashboardURL) {
                webController.load(targetURL)
            }
            pushManager.pendingDeepLink = nil
        }
        .onAppear {
            settings.certificateSummary = ClientCertificateStore.shared.currentSummary()
            pushManager.clearBadge()
            pushManager.refreshAuthorizationStatus()
            pushManager.syncTokenIfNeeded(dashboardURL: settings.validatedDashboardURL)
        }
    }

    @ViewBuilder
    private func shellContent(snapshot: DuoSnapshot, hasNativeSideBar: Bool) -> some View {
        ZStack(alignment: .trailing) {
            if let url = settings.validatedDashboardURL {
                SiennaWebView(url: url, snapshot: snapshot, controller: webController)

                if webController.clientCertMissing || webController.lastError != nil {
                    errorOverlay
                }
            } else {
                onboardingView(snapshot: snapshot)
            }

            if !hasNativeSideBar && settings.validatedDashboardURL != nil {
                sideControls
            }
        }
    }

    @ViewBuilder
    private var sideControls: some View {
        if settings.controlsExpanded {
            VStack(spacing: 8) {
                Button {
                    webController.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.bordered)
                .clipShape(Circle())
                .accessibilityLabel("Reload Dashboard")

                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(Circle())
                .accessibilityLabel("Shell Settings")

                Button {
                    withAnimation(.snappy) {
                        settings.controlsExpanded = false
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Shell Controls")
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
            )
            .padding(.trailing, 8)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        } else {
            let tabShape = UnevenRoundedRectangle(
                topLeadingRadius: 10,
                bottomLeadingRadius: 10,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0
            )
            Button {
                withAnimation(.snappy) {
                    settings.controlsExpanded = true
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 48)
                    .background(.ultraThinMaterial, in: tabShape)
                    .overlay(
                        tabShape
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show Shell Controls")
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    private var errorOverlay: some View {
        VStack(alignment: .leading, spacing: 8) {
            if webController.clientCertMissing {
                Text("Client Certificate Required")
                    .font(.headline)
                Text("The server requested an mTLS client certificate. Import your .p12 identity in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let error = webController.lastError {
                Text("Connection Error")
                    .font(.headline)
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Open Settings") {
                    showingSettings = true
                }
                .buttonStyle(.borderedProminent)
                Button("Retry") {
                    webController.reload()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func onboardingView(snapshot: DuoSnapshot) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "car.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("Sienna")
                .font(.largeTitle.weight(.bold))
            Text("Configure your dashboard URL and mTLS client certificate to connect.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)

            Button("Configure Connection") {
                showingSettings = true
            }
            .buttonStyle(.borderedProminent)

            if let hinge = snapshot.hinge {
                Text("Duo Hinge: \(hinge.status) · \(hinge.angleDegrees)°")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@available(iOS 27.1, macOS 27.1, *)
private struct DuoAwareContainer<Content: View>: View {
    let safeAreaInsets: EdgeInsets
    let hasDashboardURL: Bool
    let onReload: () -> Void
    let onOpenSettings: () -> Void
    let onSnapshot: (DuoSnapshot) -> Void
    @ViewBuilder let content: (DuoSnapshot, Bool) -> Content
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge
    @State private var hinge: DeviceHinge?

    var body: some View {
        let hasNativeSideBar = toolbarVerticalEdge != nil
        GeometryReader { outerProxy in
            #if os(iOS)
            // On iOS the dashboard fills the screen and receives occlusions through the bridge.
            let topOcclusionInset: CGFloat = 0
            #else
            let topOcclusionInset = Self.topOcclusionInset(in: outerProxy)
            #endif
            GeometryReader { proxy in
                let snapshot = DuoSnapshot.capture(proxy: proxy, safeAreaInsets: safeAreaInsets, hinge: hinge)
                content(snapshot, hasNativeSideBar)
                    .onChange(of: snapshot) { _, newValue in
                        onSnapshot(newValue)
                    }
                    .onAppear {
                        onSnapshot(snapshot)
                    }
            }
            .padding(.top, topOcclusionInset)
        }
        .onHingeChange { _, newContext in
            hinge = newContext.hinge
        }
        #if os(iOS)
        .toolbarVisibility(hasNativeSideBar ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if hasNativeSideBar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if hasDashboardURL {
                        Button {
                            onReload()
                        } label: {
                            Label("Reload Dashboard", systemImage: "arrow.clockwise")
                        }
                    }
                    Button {
                        onOpenSettings()
                    } label: {
                        Label("Shell Settings", systemImage: "gearshape.fill")
                    }
                }
                .axisBehavior(.verticalPreferred)
            }
        }
        #endif
    }

    /// Extra top inset when an active system occlusion region (such as top-right
    /// window/system controls or camera cutout) still intrudes into the safe-area
    /// content bounds.
    private static func topOcclusionInset(in proxy: GeometryProxy) -> CGFloat {
        let bounds = CGRect(origin: .zero, size: proxy.size)
        guard bounds.height > 0 else { return 0 }
        let maxTopBand = bounds.height * 0.25
        var inset: CGFloat = 0
        for region in proxy.reservedRegions(kind: .occlusion) {
            guard region.isActive else { continue }
            let clipped = region.frame.intersection(bounds)
            guard !clipped.isNull, !clipped.isEmpty else { continue }
            if clipped.minY < 60, clipped.maxY <= maxTopBand {
                inset = max(inset, clipped.maxY)
            }
        }
        return inset.rounded(.up)
    }
}
