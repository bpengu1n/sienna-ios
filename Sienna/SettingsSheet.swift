import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct SettingsSheet: View {
    @ObservedObject var settings: ShellSettings
    @ObservedObject var pushManager: PushNotificationManager
    let snapshot: DuoSnapshot
    let onSaveAndReload: (Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var urlDraft: String = ""
    @State private var showingFileImporter = false
    @State private var pendingPKCS12Data: Data?
    @State private var showingPassphrasePrompt = false
    @State private var passphrase = ""
    @State private var importError: String?
    @State private var importSuccess: String?
    @State private var copiedToken = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Dashboard") {
                    TextField("https://your-sienna-host:port/", text: $urlDraft)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif

                    if !urlDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       URL(string: urlDraft.trimmingCharacters(in: .whitespacesAndNewlines))?.host == nil {
                        Text("Enter a full https:// URL.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("Client Certificate (mTLS)") {
                    if let summary = settings.certificateSummary {
                        LabeledContent("Imported", value: summary)
                        Button("Remove Certificate", role: .destructive) {
                            ClientCertificateStore.shared.removeIdentity()
                            settings.certificateSummary = nil
                            importSuccess = nil
                            importError = nil
                        }
                    } else {
                        Text("No client certificate imported yet.")
                            .foregroundStyle(.secondary)
                    }

                    Button("Import .p12 / .pfx Certificate…") {
                        importError = nil
                        importSuccess = nil
                        showingFileImporter = true
                    }

                    if let importSuccess {
                        Text(importSuccess)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    if let importError {
                        Text(importError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Toggle("Show Side Controls", isOn: $settings.controlsExpanded)
                } header: {
                    Text("Shell Controls")
                } footer: {
                    Text("When iOS provides a native vertical side bar, Reload and Settings appear there automatically. Otherwise, tap the slim tab on the right edge to show or hide them.")
                }

                Section {
                    LabeledContent("Permission", value: pushManager.authorizationLabel)

                    if pushManager.authorizationStatus == .notDetermined {
                        Button("Enable Push Notifications") {
                            pushManager.requestAuthorizationAndRegister()
                        }
                    } else if pushManager.authorizationStatus == .denied {
                        #if os(iOS)
                        Button("Open iOS Notification Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        #endif
                    }

                    if let truncated = pushManager.truncatedToken, let fullToken = pushManager.deviceTokenHex {
                        LabeledContent("APNs Token", value: truncated)
                            .font(.caption.monospaced())
                        LabeledContent("Environment", value: PushNotificationManager.apnsEnvironment)
                        LabeledContent("Server Sync", value: pushManager.registrationState.label)

                        HStack {
                            Button(copiedToken ? "Copied Token" : "Copy APNs Token") {
                                #if os(iOS)
                                UIPasteboard.general.string = fullToken
                                #elseif os(macOS)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(fullToken, forType: .string)
                                #endif
                                copiedToken = true
                            }
                            Spacer()
                            if let dashboardURL = settings.validatedDashboardURL {
                                Button("Sync Now") {
                                    pushManager.syncTokenIfNeeded(dashboardURL: dashboardURL, force: true)
                                }
                            }
                        }
                    }

                    if let pushError = pushManager.lastError {
                        Text(pushError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Push Notifications (APNs)")
                } footer: {
                    Text("Device tokens are registered only with your configured Sienna dashboard over mTLS.")
                }

                Section("Duo Bridge Diagnostics") {
                    LabeledContent("Viewport", value: "\(Int(snapshot.viewport.width)) × \(Int(snapshot.viewport.height)) pt")
                    if let hinge = snapshot.hinge {
                        LabeledContent("Hinge", value: "\(hinge.status) (\(hinge.angleDegrees)°)")
                    } else {
                        LabeledContent("Hinge", value: "Unavailable")
                    }
                    LabeledContent("Division Regions", value: "\(snapshot.divisionRegions.count) (\(snapshot.divisionRegions.filter(\.isActive).count) active)")
                    LabeledContent("Occlusion Regions", value: "\(snapshot.occlusionRegions.count) (\(snapshot.occlusionRegions.filter(\.isActive).count) active)")
                }
            }
            .navigationTitle("Sienna Shell")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let previousURL = settings.validatedDashboardURL
                        settings.dashboardURLString = urlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSaveAndReload(previousURL != settings.validatedDashboardURL)
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            urlDraft = settings.dashboardURLString
            settings.certificateSummary = ClientCertificateStore.shared.currentSummary()
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.pkcs12],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let fileURL = urls.first else { return }
                // File importer URLs can require access to an external security-scoped resource.
                let scoped = fileURL.startAccessingSecurityScopedResource()
                defer {
                    if scoped { fileURL.stopAccessingSecurityScopedResource() }
                }
                do {
                    pendingPKCS12Data = try Data(contentsOf: fileURL)
                    passphrase = ""
                    showingPassphrasePrompt = true
                } catch {
                    importError = "Could not read file: \(error.localizedDescription)"
                }
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
        .alert("Certificate Passphrase", isPresented: $showingPassphrasePrompt) {
            SecureField("Passphrase", text: $passphrase)
            Button("Cancel", role: .cancel) {
                pendingPKCS12Data = nil
                passphrase = ""
            }
            Button("Import") {
                guard let data = pendingPKCS12Data else { return }
                do {
                    let summary = try ClientCertificateStore.shared.importPKCS12(data: data, passphrase: passphrase)
                    settings.certificateSummary = summary
                    importSuccess = "Imported: \(summary)"
                    importError = nil
                } catch {
                    importError = error.localizedDescription
                }
                // Do not retain the imported file or passphrase in view state after the attempt.
                pendingPKCS12Data = nil
                passphrase = ""
            }
        } message: {
            Text("Enter the export passphrase for your PKCS#12 (.p12) client identity.")
        }
    }
}
