import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Lightweight ObservableObject for hover/animation states
@MainActor
final class UIHoverModel: ObservableObject {
    @Published var hoveredButton: String?
    @Published var hoveredHistoryID: UUID?
    @Published var swapSpinAngle: Double = 0
}

struct TranslatorView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var ui: UIHoverModel
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    private static let accentGradient = LinearGradient(
        colors: [
            Color(red: 0.16, green: 0.44, blue: 0.96),
            Color(red: 0.30, green: 0.32, blue: 0.94)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    private var wordCount: Int {
        appState.sourceText.split { $0.isWhitespace || $0.isNewline }.count
    }

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .underWindowBackground, blendingMode: .behindWindow)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .padding(.top, 10)
                    .padding(.bottom, 10)
                    .padding(.horizontal, 16)

                HStack(spacing: 12) {
                    if appState.showHistory && appState.modelExists && appState.documentJob == .idle {
                        historySidebar
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    if !appState.modelExists {
                        missingModelSetupCard
                    } else if appState.documentJob != .idle {
                        documentTranslationCard
                    } else {
                        cardsCanvas
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    handleFileDrop(providers)
                }

                footerBar
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
            }
        }
        .frame(minWidth: 800, minHeight: 420)
    }

    // MARK: - Modern Floating Header Bar

    private var headerBar: some View {
        HStack(spacing: 10) {
            // Clearance for macOS traffic lights
            Spacer().frame(width: 62)

            // Unified Language Switcher Capsule
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkle")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                    Text(appState.detectedLanguage ?? "Auto-detect")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.leading, 11)
                .padding(.trailing, 6)
                .padding(.vertical, 5)

                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) {
                        ui.swapSpinAngle += 180
                    }
                    appState.swapSourceAndTranslation()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(ui.swapSpinAngle))
                        .frame(width: 24, height: 24)
                        .background(
                            Circle()
                                .fill(ui.hoveredButton == "swap" ? Color.primary.opacity(0.09) : Color.primary.opacity(0.04))
                        )
                }
                .buttonStyle(.plain)
                .onHover { ui.hoveredButton = $0 ? "swap" : nil }
                .disabled(appState.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Move translation to source")

                Picker("Target", selection: $appState.targetLanguage) {
                    ForEach(TargetLanguage.allCases) { lang in
                        Text(lang.rawValue).tag(lang)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .buttonStyle(.borderless)
                .font(.system(size: 12.5, weight: .semibold))
                .fixedSize(horizontal: true, vertical: false)
                .padding(.trailing, 8)
                .help("Target translation language")
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.06), radius: 4, y: 1)

            Spacer(minLength: 12)

            // Sleek Segmented Tone Selector (single-line, never wraps)
            HStack(spacing: 3) {
                ForEach(TranslationTone.allCases) { t in
                    let selected = appState.tone == t
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            appState.tone = t
                        }
                    } label: {
                        Text(t.rawValue)
                            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white : .secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background {
                                if selected {
                                    Capsule(style: .continuous)
                                        .fill(Self.accentGradient)
                                } else if ui.hoveredButton == "tone-\(t.rawValue)" {
                                    Capsule(style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .onHover { ui.hoveredButton = $0 ? "tone-\(t.rawValue)" : nil }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(3)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
            )

            // Icon Action Cluster
            HStack(spacing: 4) {
                toolbarIconButton(
                    id: "doc",
                    systemName: "doc.text.magnifyingglass",
                    isActive: appState.documentJob != .idle,
                    help: "Translate a Word (.docx/.doc) or PDF document (⌘O)"
                ) {
                    chooseDocumentToTranslate()
                }

                toolbarIconButton(
                    id: "history",
                    systemName: "clock.arrow.circlepath",
                    isActive: appState.showHistory,
                    help: "Toggle translation history"
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        appState.showHistory.toggle()
                    }
                }

                toolbarIconButton(
                    id: "pin",
                    systemName: appState.isPinned ? "pin.fill" : "pin",
                    isActive: appState.isPinned,
                    help: appState.isPinned ? "Pinned on top (click to unpin)" : "Pin window above other apps"
                ) {
                    appState.isPinned.toggle()
                }

                toolbarIconButton(
                    id: "settings",
                    systemName: "gearshape",
                    isActive: false,
                    help: "Settings (⌘,)"
                ) {
                    onOpenSettings()
                }
            }
        }
    }

    private func toolbarIconButton(
        id: String,
        systemName: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            isActive
                                ? Color.accentColor.opacity(0.14)
                                : (ui.hoveredButton == id ? Color.primary.opacity(0.08) : Color.clear)
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { ui.hoveredButton = $0 ? id : nil }
        .help(help)
    }

    // MARK: - Two-Card Split Canvas

    private var cardsCanvas: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 12
            let cardWidth = max(240, (geo.size.width - spacing) / 2)
            HStack(spacing: spacing) {
                sourceCard
                    .frame(width: cardWidth)
                translationCard
                    .frame(width: cardWidth)
            }
        }
    }

    private var sourceCard: some View {
        VStack(spacing: 0) {
            // Card top bar
            HStack(spacing: 6) {
                Text("ORIGINAL")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.tertiary)

                if let detected = appState.detectedLanguage {
                    Text(detected)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }

                Spacer()

                if !appState.sourceText.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            appState.clearAll()
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(Color.primary.opacity(ui.hoveredButton == "clear" ? 0.10 : 0.05), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .onHover { ui.hoveredButton = $0 ? "clear" : nil }
                    .help("Clear text")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            // Editable Source Text
            ZStack(alignment: .topLeading) {
                TextEditor(text: Binding(
                    get: { appState.sourceText },
                    set: { newVal in
                        appState.sourceText = newVal
                        appState.sourceTextEdited(newVal)
                    }
                ))
                .font(.system(size: 15, weight: .regular))
                .lineSpacing(4.5)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)

                if appState.sourceText.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Press ⌘C twice anywhere to translate")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.tertiary)
                        Text("Or paste / type text directly here…")
                            .font(.system(size: 13))
                            .foregroundStyle(.quaternary)
                    }
                    .padding(.horizontal, 17)
                    .padding(.vertical, 6)
                    .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Bottom action bar
            HStack(spacing: 8) {
                Text(appState.sourceText.isEmpty ? "Ready" : "\(appState.sourceText.count) chars · \(wordCount) words")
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
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(ui.hoveredButton == "paste" ? 0.09 : 0.04))
                        )
                }
                .buttonStyle(.plain)
                .onHover { ui.hoveredButton = $0 ? "paste" : nil }

                Button {
                    appState.translateCurrentText()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("Translate")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Self.accentGradient)
                            .opacity(appState.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1.0)
                    )
                }
                .buttonStyle(.plain)
                .keyboardShortcut("t", modifiers: .command)
                .disabled(appState.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Translate now (⌘T)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.02))
        }
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.76))
        )
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.07), radius: 10, y: 3)
    }

    private var translationCard: some View {
        VStack(spacing: 0) {
            // Card top bar
            HStack(spacing: 6) {
                Text("TRANSLATION")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.tertiary)

                Text(appState.targetLanguage.rawValue)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())

                if appState.isTranslating {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                        Text(appState.serverStatus == .starting ? "Loading model" : "Streaming")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.10), in: Capsule())
                }

                Spacer()

                Button {
                    appState.translateCurrentText()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(ui.hoveredButton == "regen" ? 0.10 : 0.04), in: Circle())
                }
                .buttonStyle(.plain)
                .onHover { ui.hoveredButton = $0 ? "regen" : nil }
                .disabled(appState.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isTranslating)
                .help("Re-translate")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            // Output area
            ZStack(alignment: .topLeading) {
                if let error = appState.errorMessage {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Translation Error", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button("Retry") {
                            appState.translateCurrentText()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(16)
                } else if appState.translatedText.isEmpty && appState.isTranslating {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach([0.92, 0.78, 0.56], id: \.self) { frac in
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                                .frame(height: 14)
                                .frame(maxWidth: .infinity)
                                .scaleEffect(x: frac, y: 1.0, anchor: .leading)
                        }
                        Text(appState.serverStatus == .starting
                             ? "Warming up Gemma 4 E4B on Metal GPU…"
                             : "Translating to \(appState.targetLanguage.rawValue)…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                } else if appState.translatedText.isEmpty {
                    Text("Your translation will appear here")
                        .font(.system(size: 15))
                        .foregroundStyle(.quaternary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                } else {
                    ScrollView {
                        Text(appState.translatedText)
                            .font(.system(size: 15, weight: .regular))
                            .lineSpacing(4.5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Bottom action bar
            HStack(spacing: 8) {
                if appState.copiedToastVisible {
                    Label("Copied to Clipboard", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.12), in: Capsule())
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                } else if let secs = appState.lastDurationSeconds {
                    let tpsText = appState.lastTokensPerSecond.map { String(format: " · %.0f tok/s", $0) } ?? ""
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(Color.accentColor.opacity(0.8))
                        Text(String(format: "%.1fs%@", secs, tpsText))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.045), in: Capsule())
                }

                Spacer()

                let hasOutput = !appState.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                Button {
                    appState.copyTranslation(andHide: false)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(hasOutput ? .primary : .tertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(ui.hoveredButton == "copy" && hasOutput ? 0.11 : 0.06))
                        )
                }
                .buttonStyle(.plain)
                .onHover { ui.hoveredButton = $0 ? "copy" : nil }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!hasOutput)
                .help("Copy translation (⌘↩)")

                Button {
                    appState.copyTranslation(andHide: true)
                } label: {
                    Text("Copy & Close")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Self.accentGradient)
                                .opacity(hasOutput ? 1.0 : 0.45)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!hasOutput)
                .help("Copy translation and dismiss window (⇧⌘↩)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.025))
            .animation(.easeInOut(duration: 0.16), value: appState.copiedToastVisible)
        }
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.84))
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color.accentColor.opacity(0.035))
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(
                    appState.isTranslating
                        ? Color.accentColor.opacity(0.35)
                        : Color.primary.opacity(0.09),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(0.07), radius: 10, y: 3)
    }

    // MARK: - Modern History Sidebar

    private var historySidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("RECENT")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.tertiary)
                Spacer()
                if !appState.history.isEmpty {
                    Button("Clear") {
                        appState.clearHistory()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            if appState.history.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "clock")
                        .font(.system(size: 20))
                        .foregroundStyle(.quaternary)
                    Text("No history yet")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(appState.history) { item in
                            Button {
                                appState.restoreHistoryItem(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.sourceText)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(item.translatedText)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    HStack {
                                        Text("\(item.detectedLanguage ?? "Auto") → \(item.targetLanguage.rawValue)")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(.tertiary)
                                        Spacer()
                                    }
                                    .padding(.top, 1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(
                                            ui.hoveredHistoryID == item.id
                                                ? Color.accentColor.opacity(0.10)
                                                : Color.primary.opacity(0.04)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .onHover { ui.hoveredHistoryID = $0 ? item.id : nil }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(width: 215)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.68))
        )
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Document Translation Card (Word & PDF)

    private var documentTranslationCard: some View {
        VStack(spacing: 0) {
            if let sourceURL = appState.documentJob.sourceURL {
                // Header strip for the active document
                HStack(spacing: 12) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: sourceURL.path))
                        .resizable()
                        .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(sourceURL.lastPathComponent)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(sourceURL.pathExtension.uppercased())
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        Text(sourceURL.deletingLastPathComponent().path)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Text("Output:")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Picker("Output Format", selection: $appState.documentOutputFormat) {
                            ForEach(DocumentOutputFormat.allCases) { fmt in
                                Text(fmt.rawValue).tag(fmt)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(appState.documentJob.isTranslating)
                    }

                    Button {
                        appState.dismissDocumentMode()
                    } label: {
                        Label("Text Mode", systemImage: "text.alignleft")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Return to text translation")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

                Divider()

                // Body based on DocumentJobState
                switch appState.documentJob {
                case .ready:
                    VStack(spacing: 14) {
                        Spacer()
                        Text("Ready to translate and convert this document into \(appState.targetLanguage.rawValue).")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                        Text("The translated file will be saved next to the original without overwriting it.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Button {
                            appState.startDocumentTranslation()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                Text("Translate Document")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(Capsule(style: .continuous).fill(Self.accentGradient))
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(20)

                case .translating(_, let progress):
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(progress.phase)
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text("\(Int(progress.fraction * 100))%")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Button("Cancel") {
                                appState.cancelDocumentTranslation()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        ProgressView(value: progress.fraction)
                            .progressViewStyle(.linear)

                        if !progress.previewText.isEmpty {
                            Text("LIVE PREVIEW")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.8)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 4)
                            ScrollView {
                                Text(progress.previewText)
                                    .font(.system(size: 13.5))
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                            }
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            Spacer()
                        }
                    }
                    .padding(18)

                case .completed(_, let outputURLs, let previewText, let duration):
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Document Translated to \(appState.targetLanguage.rawValue)")
                                    .font(.system(size: 14, weight: .semibold))
                                Text(String(format: "Completed in %.1f seconds · Saved alongside the original file", duration))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Re-translate") {
                                appState.startDocumentTranslation()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        VStack(spacing: 6) {
                            ForEach(outputURLs, id: \.self) { outURL in
                                HStack(spacing: 10) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: outURL.path))
                                        .resizable()
                                        .frame(width: 22, height: 22)
                                    Text(outURL.lastPathComponent)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Button("Reveal in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([outURL])
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)

                                    Button("Open") {
                                        NSWorkspace.shared.open(outURL)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.green.opacity(0.22), lineWidth: 1)
                                )
                            }
                        }

                        if !previewText.isEmpty {
                            Text("PREVIEW")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.8)
                                .foregroundStyle(.tertiary)
                            ScrollView {
                                Text(previewText)
                                    .font(.system(size: 13.5))
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                            }
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .padding(18)

                case .failed(_, let message):
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Document Translation Failed", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.orange)
                        Text(message)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        HStack(spacing: 10) {
                            Button("Retry") {
                                appState.startDocumentTranslation()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            Button("Back to Text") {
                                appState.dismissDocumentMode()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                    .padding(18)

                case .idle:
                    EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.84))
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    private func chooseDocumentToTranslate() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Word Document or PDF to Translate"
        panel.allowedContentTypes = [
            .pdf,
            UTType(filenameExtension: "docx") ?? .data,
            UTType(filenameExtension: "doc") ?? .data,
            .rtf,
            .plainText
        ]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            appState.handleIncomingDocument(url: url, autoStart: true)
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let direct = item as? URL {
                        url = direct
                    }
                    if let url {
                        Task { @MainActor in
                            appState.handleIncomingDocument(url: url, autoStart: true)
                        }
                    }
                }
                return true
            }
        }
        return false
    }

    // MARK: - Missing Model Setup / Downloader Card

    private var missingModelSetupCard: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 4)

            HStack(spacing: 12) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 44, height: 44)
                        .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Download Gemma 4 to Start Translating")
                        .font(.system(size: 17, weight: .bold))
                    Text("GemmaTranslate runs 100% locally on Apple Silicon Metal—no account or API key required.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)

            VStack(spacing: 8) {
                ForEach(DownloadableModel.catalog) { model in
                    let isSelected = appState.selectedSetupModelID == model.id
                    Button {
                        appState.selectedSetupModelID = model.id
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16))
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(model.name)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    if model.isRecommended {
                                        Text("Recommended")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                                    }
                                }
                                Text(model.subtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Text(model.approximateSize)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(appState.downloadState.isDownloading)
                }
            }
            .frame(maxWidth: 560)

            downloadActionSection
                .frame(maxWidth: 560)

            Spacer(minLength: 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.82))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    @ViewBuilder
    private var downloadActionSection: some View {
        switch appState.downloadState {
        case .downloading(_, let modelName, let progress, let downloaded, let total, let bps):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Downloading \(modelName)…")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text("\(Int(progress * 100))%")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                }
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                HStack {
                    let dlStr = ByteCountFormatter.string(fromByteCount: downloaded, countStyle: .file)
                    let totStr = total > 0 ? ByteCountFormatter.string(fromByteCount: total, countStyle: .file) : "…"
                    let speedStr = bps > 0 ? " · \(ByteCountFormatter.string(fromByteCount: Int64(bps), countStyle: .file))/s" : ""
                    Text("\(dlStr) of \(totStr)\(speedStr)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Button("Cancel") {
                        appState.cancelModelDownload()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        case .verifying(let modelName):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Verifying and installing \(modelName)…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                setupDownloadButtons
            }

        case .idle:
            setupDownloadButtons
        }
    }

    private var setupDownloadButtons: some View {
        HStack(spacing: 10) {
            Button {
                if let chosen = DownloadableModel.catalog.first(where: { $0.id == appState.selectedSetupModelID }) ?? DownloadableModel.catalog.first {
                    appState.downloadModel(chosen)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 13))
                    Text("Download & Install Model")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Capsule(style: .continuous).fill(Self.accentGradient))
            }
            .buttonStyle(.plain)

            Button("Choose Existing .gguf…") {
                let panel = NSOpenPanel()
                panel.title = "Select a GGUF Model File"
                panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
                panel.allowsMultipleSelection = false
                panel.canChooseDirectories = false
                if panel.runModal() == .OK, let url = panel.url {
                    appState.selectModel(path: url.path)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Spacer()
        }
    }

    // MARK: - Subtle Glass Footer Bar

    private var footerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                statusDot
                Text(appState.serverStatus.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("·")
                    .foregroundStyle(.quaternary)
                Text("Metal GPU")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                Text("·")
                    .foregroundStyle(.quaternary)
                Text(ModelLocator.displayName(for: appState.modelPath))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.045), in: Capsule())

            Spacer()

            if !appState.accessibilityGranted {
                Button {
                    DoubleCopyMonitor.requestAccessibilityPrompt()
                } label: {
                    Label("Enable Accessibility", systemImage: "hand.raised.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("⌘C twice already works via clipboard fallback; granting Accessibility makes global detection even faster.")
            }

            if !appState.showMenuBarIcon {
                Button("Show Tray Icon") {
                    appState.showMenuBarIcon = true
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: Capsule())
                .help("Restore GemmaTranslate icon in the menu bar")
            }

            if appState.serverStatus == .ready {
                Button("Unload") {
                    appState.unloadModel()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: Capsule())
                .help("Free model memory until next translation")
            } else if appState.serverStatus == .stopped {
                Button("Warm Up") {
                    appState.warmUpModelIfAvailable()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.10), in: Capsule())
            }

            Text("⌘C⌘C · Esc")
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundStyle(.quaternary)
        }
    }

    @ViewBuilder
    private var statusDot: some View {
        switch appState.serverStatus {
        case .ready:
            Circle()
                .fill(Color.green)
                .frame(width: 7, height: 7)
                .shadow(color: .green.opacity(0.65), radius: 3)
        case .starting:
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.7)
        case .stopped:
            Circle()
                .fill(Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
        case .error:
            Circle()
                .fill(Color.red)
                .frame(width: 7, height: 7)
                .shadow(color: .red.opacity(0.55), radius: 3)
        }
    }
}
