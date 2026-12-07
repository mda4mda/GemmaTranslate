import AppKit
import SwiftUI

struct TranslatorView: View {
    @ObservedObject var appState: AppState
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            HStack(spacing: 0) {
                if appState.showHistory {
                    historySidebar
                    Divider()
                }
                mainSplitPanes
            }

            Divider()
            footerBar
        }
        .frame(minWidth: 640, minHeight: 360)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 10) {
            // Leave comfortable space for macOS traffic lights
            Spacer().frame(width: 64)

            // Source language indicator
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(appState.detectedLanguage.map { "\($0) (detected)" } ?? "Auto-detect")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))

            // Swap button
            Button {
                appState.swapSourceAndTranslation()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)
            .disabled(appState.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Move translation to source")

            // Target language picker
            Picker("Target", selection: $appState.targetLanguage) {
                ForEach(TargetLanguage.allCases) { lang in
                    Text(lang.rawValue).tag(lang)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 165)
            .help("Target translation language")

            Spacer()

            // Tone selector (DeepL style)
            Picker("Tone", selection: $appState.tone) {
                ForEach(TranslationTone.allCases) { t in
                    Text(t.rawValue).tag(t)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 105)
            .help("Translation tone")

            // History toggle
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    appState.showHistory.toggle()
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13))
                    .foregroundStyle(appState.showHistory ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help("Toggle translation history")

            // Pin window on top
            Button {
                appState.isPinned.toggle()
            } label: {
                Image(systemName: appState.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12.5))
                    .foregroundStyle(appState.isPinned ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(appState.isPinned ? "Pinned on top (click to unpin)" : "Pin window above other apps")

            // Settings
            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Settings (⌘,)")
        }
        .padding(.trailing, 14)
        .padding(.vertical, 9)
        .background(.bar)
    }

    // MARK: - Split Panes

    private var mainSplitPanes: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                sourcePane
                    .frame(width: geo.size.width * 0.5)
                Divider()
                translationPane
                    .frame(width: geo.size.width * 0.5)
            }
        }
    }

    private var sourcePane: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: Binding(
                    get: { appState.sourceText },
                    set: { newVal in
                        appState.sourceText = newVal
                        appState.sourceTextEdited(newVal)
                    }
                ))
                .font(.system(size: 14.5))
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                if appState.sourceText.isEmpty {
                    Text("Press ⌘C twice anywhere to translate to English, or paste / type text here…")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 17)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Source bottom controls
            HStack(spacing: 10) {
                Text("\(appState.sourceText.count) chars")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()

                Spacer()

                Button {
                    if let pasted = DoubleCopyMonitor.readPasteboardText() {
                        appState.sourceText = pasted
                        appState.translateCurrentText()
                    }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)

                if !appState.sourceText.isEmpty {
                    Button {
                        appState.clearAll()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Clear text")
                }

                Button {
                    appState.translateCurrentText()
                } label: {
                    Text("Translate")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut("t", modifiers: .command)
                .disabled(appState.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.02))
        }
    }

    private var translationPane: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                Color(nsColor: .textBackgroundColor).opacity(0.45)

                if let error = appState.errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Translation Error", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button("Retry") {
                            appState.translateCurrentText()
                        }
                        .controlSize(.small)
                    }
                    .padding(16)
                } else if appState.translatedText.isEmpty && appState.isTranslating {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(appState.serverStatus == .starting
                                 ? "Loading Gemma 4 E4B onto Metal GPU…"
                                 : "Translating to \(appState.targetLanguage.rawValue)…")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                } else if appState.translatedText.isEmpty {
                    Text("Translation will appear here")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                        .padding(16)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(appState.translatedText)
                                .font(.system(size: 14.5))
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if appState.isTranslating {
                                ProgressView()
                                    .controlSize(.mini)
                                    .padding(.top, 6)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Translation bottom controls
            HStack(spacing: 10) {
                if appState.copiedToastVisible {
                    Label("Copied", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.green)
                        .transition(.opacity)
                } else if let secs = appState.lastDurationSeconds {
                    let tpsText = appState.lastTokensPerSecond.map { String(format: " · %.0f tok/s", $0) } ?? ""
                    Text(String(format: "%.1fs%@", secs, tpsText))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }

                Spacer()

                Button {
                    appState.translateCurrentText()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(appState.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isTranslating)
                .help("Re-translate")

                Button {
                    appState.copyTranslation(andHide: false)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(appState.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Copy translation (⌘↩)")

                Button {
                    appState.copyTranslation(andHide: true)
                } label: {
                    Text("Copy & Close")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(appState.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Copy translation and dismiss window (⇧⌘↩)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03))
            .animation(.easeInOut(duration: 0.15), value: appState.copiedToastVisible)
        }
    }

    // MARK: - History Sidebar

    private var historySidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Recent")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !appState.history.isEmpty {
                    Button("Clear") {
                        appState.clearHistory()
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            if appState.history.isEmpty {
                VStack {
                    Spacer()
                    Text("No history yet")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(appState.history) { item in
                            Button {
                                appState.restoreHistoryItem(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.sourceText)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(item.translatedText)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text("\(item.detectedLanguage ?? "Auto") → \(item.targetLanguage.rawValue)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(8)
                }
            }
        }
        .frame(width: 210)
        .background(Color.primary.opacity(0.02))
    }

    // MARK: - Footer Bar

    private var footerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                statusDot
                Text(appState.serverStatus.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("·")
                    .foregroundStyle(.quaternary)
                Text(ModelLocator.displayName(for: appState.modelPath))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if !appState.accessibilityGranted {
                Button {
                    DoubleCopyMonitor.requestAccessibilityPrompt()
                } label: {
                    Label("Enable Accessibility", systemImage: "hand.raised")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.orange)
                .help("⌘C twice already works via clipboard fallback; granting Accessibility makes global shortcut detection even faster.")
            }

            if !appState.showMenuBarIcon {
                Button("Show Tray Icon") {
                    appState.showMenuBarIcon = true
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help("Restore GemmaTranslate icon in the menu bar")
            }

            if appState.serverStatus == .ready {
                Button("Unload") {
                    appState.unloadModel()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help("Free model memory until next translation")
            } else if appState.serverStatus == .stopped {
                Button("Load Model") {
                    appState.warmUpModelIfAvailable()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            Text("Esc to close")
                .font(.system(size: 10.5))
                .foregroundStyle(.quaternary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }

    @ViewBuilder
    private var statusDot: some View {
        switch appState.serverStatus {
        case .ready:
            Circle()
                .fill(Color.green)
                .frame(width: 7, height: 7)
        case .starting:
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.75)
        case .stopped:
            Circle()
                .fill(Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
        case .error:
            Circle()
                .fill(Color.red)
                .frame(width: 7, height: 7)
        }
    }
}
