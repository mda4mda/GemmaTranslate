import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var appState: AppState

    var body: some View {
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
                        Button("Grant Access…") {
                            DoubleCopyMonitor.requestAccessibilityPrompt()
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Background & System Tray") {
                Toggle("Show icon in Menu Bar (system tray)", isOn: $appState.showMenuBarIcon)
                Text("When turned off, GemmaTranslate stays running silently in the background. Press ⌘C twice anywhere or open GemmaTranslate from Spotlight to show it again.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Toggle("Show icon in Dock while window is open", isOn: $appState.showDockIconWhenOpen)

                HStack {
                    Toggle("Launch GemmaTranslate at login", isOn: Binding(
                        get: { appState.launchAtLogin },
                        set: { newValue in
                            appState.setLaunchAtLogin(newValue)
                        }
                    ))
                }
                if let err = appState.launchAtLoginError {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
            }

            Section("Local Gemma 4 Model") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(ModelLocator.displayName(for: appState.modelPath))
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        if let size = ModelLocator.fileSizeString(for: appState.modelPath) {
                            Text(size)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(appState.modelPath)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                HStack(spacing: 8) {
                    Button("Auto-Detect Refine Model") {
                        if let found = ModelLocator.discoverRefineGemmaModel() {
                            appState.modelPath = found.path
                            appState.unloadModel()
                        }
                    }
                    .controlSize(.small)

                    Button("Choose .gguf File…") {
                        chooseCustomModel()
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
        .frame(width: 540, height: 520)
    }

    private func chooseCustomModel() {
        let panel = NSOpenPanel()
        panel.title = "Select a GGUF Model File"
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            appState.modelPath = url.path
            appState.unloadModel()
        }
    }
}
