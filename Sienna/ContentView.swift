import SwiftUI

struct ContentView: View {
    @StateObject private var settings = ShellSettings()
    @StateObject private var webController = WebViewController()
    @State private var showingSettings = false
    @State private var latestSnapshot: DuoSnapshot = .empty

    private static let shellBackground = Color(red: 0x14 / 255.0, green: 0x11 / 255.0, blue: 0x0F / 255.0)

    var body: some View {
        ZStack {
            Self.shellBackground
                .ignoresSafeArea()

            Group {
                if #available(iOS 27.1, macOS 27.1, *) {
                    DuoAwareContainer(onSnapshot: { snapshot in
                        if latestSnapshot != snapshot {
                            latestSnapshot = snapshot
                        }
                    }) { snapshot in
                        shellContent(snapshot: snapshot)
                    }
                } else {
                    GeometryReader { proxy in
                        let snapshot = DuoSnapshot(
                            nativeShell: true,
                            platform: DuoSnapshot.currentPlatformName,
                            viewport: RectPayload(CGRect(origin: .zero, size: proxy.size)),
                            safeArea: InsetsPayload(proxy.safeAreaInsets),
                            hinge: nil,
                            divisionRegions: [],
                            occlusionRegions: []
                        )
                        shellContent(snapshot: snapshot)
                            .onChange(of: snapshot) { _, newValue in
                                latestSnapshot = newValue
                            }
                            .onAppear {
                                latestSnapshot = snapshot
                            }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingSettings) {
            SettingsSheet(settings: settings, snapshot: latestSnapshot) {
                if let url = settings.validatedDashboardURL {
                    webController.load(url)
                }
            }
        }
        .onAppear {
            if settings.certificateSummary == nil {
                settings.certificateSummary = ClientCertificateStore.shared.currentSummary()
            }
        }
    }

    @ViewBuilder
    private func shellContent(snapshot: DuoSnapshot) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let url = settings.validatedDashboardURL {
                SiennaWebView(url: url, snapshot: snapshot, controller: webController)

                if webController.clientCertMissing || webController.lastError != nil {
                    errorOverlay
                }
            } else {
                onboardingView(snapshot: snapshot)
            }

            floatingControls
        }
    }

    private var floatingControls: some View {
        HStack(spacing: 8) {
            if settings.validatedDashboardURL != nil {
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
            }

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
        }
        .padding(.trailing, 16)
        .padding(.bottom, 12)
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
    let onSnapshot: (DuoSnapshot) -> Void
    @ViewBuilder let content: (DuoSnapshot) -> Content
    @State private var hinge: DeviceHinge?

    var body: some View {
        GeometryReader { outerProxy in
            let topOcclusionInset = Self.topOcclusionInset(in: outerProxy)
            GeometryReader { proxy in
                let snapshot = DuoSnapshot.capture(proxy: proxy, hinge: hinge)
                content(snapshot)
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
