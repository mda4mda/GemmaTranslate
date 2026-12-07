import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            // Modern app identity header
            HStack(spacing: 14) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 48, height: 48)
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text("GemmaTranslate")
                            .font(.system(size: 16, weight: .bold))
                        Text("v1.5.2")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    Text("Private, on-device translation powered by Gemma 4 on Metal")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 30)
            .padding(.bottom, 12)

            Form {
                Section("Double ⌘C Shortcut") {
                    Toggle("Always translate to English on ⌘C ⌘C", isOn: $appState.quickTranslateToEnglish)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Double-press interval")
                            Spacer()
                            Text("\(Int(appState.doubleCopyWindowMs)) ms")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $appState.doubleCopyWindowMs, in: 300...800, step: 50)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(
                                appState.accessibilityGranted
                                    ? "Accessibility granted (instant global ⌘C ⌘C)"
                                    : "Accessibility not granted (clipboard fallback active)",
                                systemImage: appState.accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.circle"
                            )
                            .foregroundStyle(appState.accessibilityGranted ? .green : .orange)
                            .font(.system(size: 12))

                            Spacer()

                            if !appState.accessibilityGranted {
                                Button("Open Accessibility Settings…") {
                                    DoubleCopyMonitor.requestAccessibilityPrompt()
                                }
                                .controlSize(.small)
                            }
                        }

                        if !appState.accessibilityGranted {
                            HStack(spacing: 6) {
                                Text("Enable GemmaTranslate in System Settings → Privacy & Security → Accessibility. If it’s already listed from an older build, remove it (−) and re-add it.")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Reveal App") {
                                    DoubleCopyMonitor.revealAppInFinder()
                                }
                                .controlSize(.mini)
                            }
                        }
                    }
                }

                Section("Finder Right-Click Menu (Word & PDF)") {
                    HStack {
                        Toggle("Enable Finder Quick Action (“Translate Document to English”)", isOn: Binding(
                            get: { appState.quickActionInstalled },
                            set: { appState.setQuickActionInstalled($0) }
                        ))
                    }

                    HStack(spacing: 8) {
                        Label(
                            appState.quickActionInstalled ? "Installed in ~/Library/Services" : "Not installed",
                            systemImage: appState.quickActionInstalled ? "checkmark.circle.fill" : "minus.circle"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(appState.quickActionInstalled ? .green : .secondary)

                        Spacer()

                        Button("Reinstall & Refresh") {
                            appState.setQuickActionInstalled(true)
                        }
                        .controlSize(.small)
                    }

                    Text("Right-click any Word (.docx / .doc) or PDF file in Finder → Quick Actions → Translate Document to English (or Services / Open With).")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if let err = appState.quickActionError {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }

                    Picker("Default document output format", selection: $appState.documentOutputFormat) {
                        ForEach(DocumentOutputFormat.allCases) { fmt in
                            Text(fmt.rawValue).tag(fmt)
                        }
                    }
                }

                Section("Background & System Tray") {
                    Toggle("Show icon in Menu Bar (system tray)", isOn: $appState.showMenuBarIcon)
                    Text("When turned off, GemmaTranslate stays running silently in the background. Press ⌘C twice anywhere or open GemmaTranslate from Spotlight to show it again.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Toggle("Show icon in Dock while window is open", isOn: $appState.showDockIconWhenOpen)

                    Toggle("Launch GemmaTranslate at login", isOn: Binding(
                        get: { appState.launchAtLogin },
                        set: { newValue in
                            appState.setLaunchAtLogin(newValue)
                        }
                    ))
                    if let err = appState.launchAtLoginError {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }
                }

                Section("Local Gemma 4 Models") {
                    // Curated downloadable / switchable models
                    ForEach(DownloadableModel.catalog) { item in
                        let installedPath = ModelLocator.installedPath(for: item)
                        let isActive = installedPath != nil &&
                            URL(fileURLWithPath: appState.modelPath).resolvingSymlinksInPath().path ==
                            URL(fileURLWithPath: installedPath!).resolvingSymlinksInPath().path

                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                    if item.isRecommended {
                                        Text("Recommended")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                                    }
                                }
                                Text("\(item.subtitle) · \(item.approximateSize)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if isActive {
                                Label("Active", systemImage: "checkmark.circle.fill")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.green)
                            } else if let path = installedPath {
                                Button("Use") {
                                    appState.selectModel(path: path)
                                }
                                .controlSize(.small)
                            } else {
                                Button("Download") {
                                    appState.downloadModel(item)
                                }
                                .controlSize(.small)
                                .disabled(appState.downloadState.isDownloading)
                            }
                        }
                    }

                    // Active download progress inside Settings
                    switch appState.downloadState {
                    case .downloading(_, let name, let progress, let downloaded, let total, let bps):
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Downloading \(name)… \(Int(progress * 100))%")
                                    .font(.system(size: 11.5, weight: .medium))
                                Spacer()
                                Button("Cancel") {
                                    appState.cancelModelDownload()
                                }
                                .controlSize(.mini)
                            }
                            ProgressView(value: progress)
                            let dl = ByteCountFormatter.string(fromByteCount: downloaded, countStyle: .file)
                            let tot = total > 0 ? ByteCountFormatter.string(fromByteCount: total, countStyle: .file) : "…"
                            let spd = bps > 0 ? " · \(ByteCountFormatter.string(fromByteCount: Int64(bps), countStyle: .file))/s" : ""
                            Text("\(dl) / \(tot)\(spd)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    case .verifying(let name):
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text("Verifying \(name)…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    case .failed(let msg):
                        Label(msg, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    case .idle:
                        EmptyView()
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Active model path")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(appState.modelPath.isEmpty ? "No model installed yet" : appState.modelPath)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 8) {
                        Button("Auto-Detect Local Model") {
                            _ = appState.autoDetectLocalModel()
                        }
                        .controlSize(.small)

                        Button("Choose .gguf File…") {
                            chooseCustomModel()
                        }
                        .controlSize(.small)

                        Button("Open Models Folder") {
                            try? FileManager.default.createDirectory(at: ModelLocator.appModelsDir, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(ModelLocator.appModelsDir)
                        }
                        .controlSize(.small)
                    }

                    Toggle("Keep Gemma 4 loaded in memory (instant translations)", isOn: $appState.keepModelWarm)

                    if !appState.keepModelWarm {
                        Picker("Unload model after idle", selection: $appState.idleUnloadMinutes) {
                            Text("5 minutes").tag(5)
                            Text("15 minutes").tag(15)
                            Text("30 minutes").tag(30)
                            Text("60 minutes").tag(60)
                        }
                    }
                }

                Section {
                    HStack {
                        Spacer()
                        Button("Quit GemmaTranslate Completely", role: .destructive) {
                            NSApp.terminate(nil)
                        }
                        .controlSize(.small)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 580, height: 660)
    }

    private func chooseCustomModel() {
        let panel = NSOpenPanel()
        panel.title = "Select a GGUF Model File"
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            appState.selectModel(path: url.path)
        }
    }
}
