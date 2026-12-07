import AppKit
import Foundation
import NaturalLanguage
import ServiceManagement

@MainActor
final class AppState: ObservableObject {
    @Published var sourceText: String = ""
    @Published var translatedText: String = ""
    @Published var detectedLanguage: String?
    @Published var targetLanguage: TargetLanguage {
        didSet {
            UserDefaults.standard.set(targetLanguage.rawValue, forKey: Keys.targetLanguage)
            if !suppressAutoTranslate && !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                translateCurrentText()
            }
        }
    }
    @Published var quickTranslateToEnglish: Bool {
        didSet { UserDefaults.standard.set(quickTranslateToEnglish, forKey: Keys.quickTranslateToEnglish) }
    }
    @Published var tone: TranslationTone {
        didSet {
            UserDefaults.standard.set(tone.rawValue, forKey: Keys.tone)
            if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                translateCurrentText()
            }
        }
    }
    @Published var modelPath: String {
        didSet { UserDefaults.standard.set(modelPath, forKey: Keys.modelPath) }
    }
    @Published var keepModelWarm: Bool {
        didSet {
            UserDefaults.standard.set(keepModelWarm, forKey: Keys.keepModelWarm)
            scheduleIdleUnloadIfNeeded()
        }
    }
    @Published var idleUnloadMinutes: Int {
        didSet {
            UserDefaults.standard.set(idleUnloadMinutes, forKey: Keys.idleUnloadMinutes)
            scheduleIdleUnloadIfNeeded()
        }
    }
    @Published var isPinned: Bool {
        didSet {
            UserDefaults.standard.set(isPinned, forKey: Keys.isPinned)
            onPinnedChanged?(isPinned)
        }
    }
    @Published var doubleCopyWindowMs: Double {
        didSet {
            UserDefaults.standard.set(doubleCopyWindowMs, forKey: Keys.doubleCopyWindowMs)
            doubleCopyMonitor.doubleCopyWindow = doubleCopyWindowMs / 1000.0
        }
    }
    @Published var showMenuBarIcon: Bool {
        didSet {
            UserDefaults.standard.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon)
            onMenuBarVisibilityChanged?(showMenuBarIcon)
        }
    }
    @Published var showDockIconWhenOpen: Bool {
        didSet {
            UserDefaults.standard.set(showDockIconWhenOpen, forKey: Keys.showDockIconWhenOpen)
            onDockIconPolicyChanged?(showDockIconWhenOpen)
        }
    }

    @Published var isTranslating: Bool = false
    @Published var serverStatus: ServerStatus = .stopped
    @Published var errorMessage: String?
    @Published var lastDurationSeconds: Double?
    @Published var lastTokensPerSecond: Double?
    @Published var copiedToastVisible: Bool = false
    @Published var accessibilityGranted: Bool = DoubleCopyMonitor.isAccessibilityTrusted()
    @Published var showHistory: Bool = false
    @Published var history: [TranslationHistoryItem] = []
    @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @Published var launchAtLoginError: String?
    @Published var downloadState: ModelDownloadState = .idle
    @Published var selectedSetupModelID: String = DownloadableModel.catalog.first?.id ?? "gemma-4-e4b"
    @Published var documentJob: DocumentJobState = .idle
    @Published var documentOutputFormat: DocumentOutputFormat {
        didSet { UserDefaults.standard.set(documentOutputFormat.rawValue, forKey: Keys.documentOutputFormat) }
    }
    @Published var quickActionInstalled: Bool = QuickActionInstaller.isInstalled
    @Published var quickActionError: String?

    let serverManager = LlamaServerManager()
    let doubleCopyMonitor = DoubleCopyMonitor()
    let modelDownloader = ModelDownloader()

    var onRequestShowWindow: (() -> Void)?
    var onRequestHideWindow: (() -> Void)?
    var onPinnedChanged: ((Bool) -> Void)?
    var onMenuBarVisibilityChanged: ((Bool) -> Void)?
    var onDockIconPolicyChanged: ((Bool) -> Void)?

    private var activeTranslationTask: Task<Void, Never>?
    private var activeDocumentTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var idleUnloadTimer: Timer?
    private var toastTask: Task<Void, Never>?
    private var suppressAutoTranslate: Bool = false

    private enum Keys {
        static let targetLanguage = "targetLanguage"
        static let quickTranslateToEnglish = "quickTranslateToEnglish"
        static let tone = "translationTone"
        static let modelPath = "modelPath"
        static let keepModelWarm = "keepModelWarm"
        static let idleUnloadMinutes = "idleUnloadMinutes"
        static let isPinned = "isPinned"
        static let doubleCopyWindowMs = "doubleCopyWindowMs"
        static let history = "translationHistory"
        static let showMenuBarIcon = "showMenuBarIcon"
        static let showDockIconWhenOpen = "showDockIconWhenOpen"
        static let documentOutputFormat = "documentOutputFormat"
        static let quickActionSchemaVersion = "quickActionSchemaVersion"
    }

    init() {
        let defaults = UserDefaults.standard

        if let rawLang = defaults.string(forKey: Keys.targetLanguage),
           let parsed = TargetLanguage(rawValue: rawLang) {
            self.targetLanguage = parsed
        } else {
            self.targetLanguage = .english
        }

        if defaults.object(forKey: Keys.quickTranslateToEnglish) != nil {
            self.quickTranslateToEnglish = defaults.bool(forKey: Keys.quickTranslateToEnglish)
        } else {
            self.quickTranslateToEnglish = true
        }

        if let rawTone = defaults.string(forKey: Keys.tone),
           let parsed = TranslationTone(rawValue: rawTone) {
            self.tone = parsed
        } else {
            self.tone = .natural
        }

        if let savedModel = defaults.string(forKey: Keys.modelPath),
           ModelLocator.isValidLocalModelFile(savedModel) {
            self.modelPath = savedModel
        } else if let discovered = ModelLocator.discoverAnyLocalGemmaModel() {
            self.modelPath = discovered.path
        } else {
            self.modelPath = ""
        }

        if defaults.object(forKey: Keys.keepModelWarm) != nil {
            self.keepModelWarm = defaults.bool(forKey: Keys.keepModelWarm)
        } else {
            self.keepModelWarm = true
        }

        let savedIdle = defaults.integer(forKey: Keys.idleUnloadMinutes)
        self.idleUnloadMinutes = savedIdle > 0 ? savedIdle : 15

        if defaults.object(forKey: Keys.isPinned) != nil {
            self.isPinned = defaults.bool(forKey: Keys.isPinned)
        } else {
            self.isPinned = false
        }

        let savedWin = defaults.double(forKey: Keys.doubleCopyWindowMs)
        self.doubleCopyWindowMs = savedWin >= 200 ? savedWin : 550

        if defaults.object(forKey: Keys.showMenuBarIcon) != nil {
            self.showMenuBarIcon = defaults.bool(forKey: Keys.showMenuBarIcon)
        } else {
            self.showMenuBarIcon = true
        }

        if defaults.object(forKey: Keys.showDockIconWhenOpen) != nil {
            self.showDockIconWhenOpen = defaults.bool(forKey: Keys.showDockIconWhenOpen)
        } else {
            self.showDockIconWhenOpen = false
        }

        if let rawFmt = defaults.string(forKey: Keys.documentOutputFormat),
           let parsedFmt = DocumentOutputFormat(rawValue: rawFmt) {
            self.documentOutputFormat = parsedFmt
        } else {
            self.documentOutputFormat = .matchOriginal
        }

        if let histData = defaults.data(forKey: Keys.history),
           let decoded = try? JSONDecoder().decode([TranslationHistoryItem].self, from: histData) {
            self.history = decoded
        }

        setupMonitor()
        setupDownloader()

        // Auto-install or repair the Finder Quick Action when schema version increases
        let installedSchema = defaults.integer(forKey: Keys.quickActionSchemaVersion)
        if installedSchema < QuickActionInstaller.currentSchemaVersion {
            defaults.set(QuickActionInstaller.currentSchemaVersion, forKey: Keys.quickActionSchemaVersion)
            _ = try? QuickActionInstaller.install()
            self.quickActionInstalled = QuickActionInstaller.isInstalled
        }
    }

    private func setupDownloader() {
        modelDownloader.onStateChange = { [weak self] newState in
            Task { @MainActor [weak self] in
                self?.downloadState = newState
            }
        }
        modelDownloader.onCompleted = { [weak self] savedURL in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.selectModel(path: savedURL.path)
                if !self.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.translateCurrentText()
                }
            }
        }
    }

    func downloadModel(_ model: DownloadableModel) {
        modelDownloader.startDownload(model: model)
    }

    func cancelModelDownload() {
        modelDownloader.cancel()
    }

    func selectModel(path: String) {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard ModelLocator.isValidLocalModelFile(resolved) else { return }
        if modelPath != resolved {
            unloadModel()
            modelPath = resolved
        }
        errorMessage = nil
        warmUpModelIfAvailable()
    }

    func autoDetectLocalModel() -> Bool {
        if let found = ModelLocator.discoverAnyLocalGemmaModel() {
            selectModel(path: found.path)
            return true
        }
        return false
    }

    private func setupMonitor() {
        doubleCopyMonitor.doubleCopyWindow = doubleCopyWindowMs / 1000.0
        doubleCopyMonitor.onAccessibilityChanged = { [weak self] granted in
            self?.accessibilityGranted = granted
        }
        doubleCopyMonitor.onDoubleCopy = { [weak self] copiedText in
            self?.handleDoubleCopy(text: copiedText)
        }
        doubleCopyMonitor.start()
    }

    func warmUpModelIfAvailable() {
        guard keepModelWarm, modelExists else { return }
        let path = modelPath
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.serverManager.ensureRunning(modelPath: path) { [weak self] status in
                Task { @MainActor [weak self] in
                    self?.serverStatus = status
                }
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = enabled
        } catch {
            launchAtLoginError = "Move GemmaTranslate.app to /Applications to enable Launch at Login."
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    var modelExists: Bool {
        ModelLocator.isValidLocalModelFile(modelPath)
    }

    func handleDoubleCopy(text: String) {
        if !documentJob.isTranslating {
            documentJob = .idle
        }
        if quickTranslateToEnglish && targetLanguage != .english {
            suppressAutoTranslate = true
            targetLanguage = .english
            suppressAutoTranslate = false
        }
        sourceText = text
        detectLanguage(for: text)
        onRequestShowWindow?()
        translateCurrentText()
    }

    // MARK: - Document Translation (Word / PDF)

    func handleIncomingDocument(url: URL, autoStart: Bool = true) {
        guard DocumentTranslator.isSupported(url: url) else {
            documentJob = .failed(sourceURL: url, message: DocumentTranslatorError.unsupportedFormat(url.pathExtension).localizedDescription)
            onRequestShowWindow?()
            return
        }

        if quickTranslateToEnglish && targetLanguage != .english {
            suppressAutoTranslate = true
            targetLanguage = .english
            suppressAutoTranslate = false
        }

        activeDocumentTask?.cancel()
        documentJob = .ready(sourceURL: url)
        onRequestShowWindow?()

        if autoStart && modelExists {
            startDocumentTranslation()
        }
    }

    func startDocumentTranslation() {
        guard let url = documentJob.sourceURL else { return }
        if !modelExists, let found = ModelLocator.discoverAnyLocalGemmaModel() {
            modelPath = found.path
        }
        guard modelExists else { return }

        activeDocumentTask?.cancel()
        idleUnloadTimer?.invalidate()

        let chosenTarget = targetLanguage
        let chosenTone = tone
        let chosenFormat = documentOutputFormat
        let currentModelPath = modelPath
        let startTime = Date()

        documentJob = .translating(
            sourceURL: url,
            progress: DocumentProgress(phase: "Preparing document…", completedUnits: 0, totalUnits: 1, previewText: "")
        )

        activeDocumentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await DocumentTranslator.translateDocument(
                    sourceURL: url,
                    targetLanguage: chosenTarget,
                    tone: chosenTone,
                    outputFormat: chosenFormat,
                    modelPath: currentModelPath,
                    serverManager: self.serverManager,
                    onServerStatus: { [weak self] status in
                        Task { @MainActor [weak self] in
                            self?.serverStatus = status
                        }
                    },
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.documentJob = .translating(sourceURL: url, progress: progress)
                        }
                    }
                )
                if Task.isCancelled { return }
                let elapsed = Date().timeIntervalSince(startTime)
                self.documentJob = .completed(
                    sourceURL: url,
                    outputURLs: result.outputURLs,
                    previewText: result.preview,
                    durationSeconds: elapsed
                )
                self.scheduleIdleUnloadIfNeeded()
            } catch is CancellationError {
                self.documentJob = .ready(sourceURL: url)
            } catch {
                self.documentJob = .failed(sourceURL: url, message: error.localizedDescription)
            }
        }
    }

    func cancelDocumentTranslation() {
        activeDocumentTask?.cancel()
        activeDocumentTask = nil
        if let url = documentJob.sourceURL {
            documentJob = .ready(sourceURL: url)
        }
    }

    func dismissDocumentMode() {
        activeDocumentTask?.cancel()
        activeDocumentTask = nil
        documentJob = .idle
    }

    func setQuickActionInstalled(_ enabled: Bool) {
        quickActionError = nil
        do {
            if enabled {
                try QuickActionInstaller.install()
            } else {
                try QuickActionInstaller.uninstall()
            }
            quickActionInstalled = QuickActionInstaller.isInstalled
        } catch {
            quickActionError = error.localizedDescription
            quickActionInstalled = QuickActionInstaller.isInstalled
        }
    }

    func translateClipboardNow() {
        guard let text = DoubleCopyMonitor.readPasteboardText() else {
            onRequestShowWindow?()
            return
        }
        handleDoubleCopy(text: text)
    }

    func sourceTextEdited(_ newText: String) {
        detectLanguage(for: newText)
        debounceTask?.cancel()
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            activeTranslationTask?.cancel()
            translatedText = ""
            isTranslating = false
            errorMessage = nil
            return
        }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            self?.translateCurrentText()
        }
    }

    func detectLanguage(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else {
            detectedLanguage = nil
            return
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        if let lang = recognizer.dominantLanguage {
            let localized = Locale.current.localizedString(forLanguageCode: lang.rawValue)
            detectedLanguage = localized?.capitalized ?? lang.rawValue.uppercased()
        } else {
            detectedLanguage = nil
        }
    }

    func translateCurrentText() {
        debounceTask?.cancel()
        activeTranslationTask?.cancel()

        let text = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            translatedText = ""
            errorMessage = nil
            isTranslating = false
            return
        }

        // Re-discover local Gemma model automatically if current path is missing
        if !modelExists, let found = ModelLocator.discoverAnyLocalGemmaModel() {
            modelPath = found.path
        }

        guard modelExists else {
            isTranslating = false
            return
        }

        detectLanguage(for: text)
        isTranslating = true
        errorMessage = nil
        translatedText = ""
        lastDurationSeconds = nil
        lastTokensPerSecond = nil
        idleUnloadTimer?.invalidate()

        let chosenTarget = targetLanguage
        let chosenTone = tone
        let currentModelPath = modelPath
        let detected = detectedLanguage
        let startTime = Date()

        activeTranslationTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.serverManager.streamTranslation(
                text: text,
                targetLanguage: chosenTarget,
                tone: chosenTone,
                modelPath: currentModelPath
            ) { [weak self] status in
                Task { @MainActor [weak self] in
                    self?.serverStatus = status
                }
            }

            do {
                var accumulated = ""
                var latestTPS: Double?
                for try await chunk in stream {
                    if Task.isCancelled { return }
                    if !chunk.delta.isEmpty {
                        accumulated += chunk.delta
                        self.translatedText = accumulated
                    }
                    if let tps = chunk.tokensPerSecond {
                        latestTPS = tps
                    }
                }

                if Task.isCancelled { return }
                let finalResult = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
                self.translatedText = finalResult
                self.lastDurationSeconds = Date().timeIntervalSince(startTime)
                self.lastTokensPerSecond = latestTPS
                self.isTranslating = false
                self.scheduleIdleUnloadIfNeeded()

                if !finalResult.isEmpty {
                    self.recordHistory(
                        source: text,
                        translated: finalResult,
                        detected: detected,
                        target: chosenTarget,
                        tone: chosenTone
                    )
                }
            } catch {
                if Task.isCancelled { return }
                self.isTranslating = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func copyTranslation(andHide: Bool = false) {
        let text = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        doubleCopyMonitor.markInternalPasteboardWrite()

        copiedToastVisible = true
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.copiedToastVisible = false
        }

        if andHide {
            onRequestHideWindow?()
        }
    }

    func swapSourceAndTranslation() {
        let currentOut = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentOut.isEmpty else { return }
        sourceText = currentOut
        translatedText = ""
        detectLanguage(for: currentOut)
        translateCurrentText()
    }

    func clearAll() {
        debounceTask?.cancel()
        activeTranslationTask?.cancel()
        sourceText = ""
        translatedText = ""
        detectedLanguage = nil
        errorMessage = nil
        isTranslating = false
        lastDurationSeconds = nil
        lastTokensPerSecond = nil
    }

    func unloadModel() {
        activeTranslationTask?.cancel()
        isTranslating = false
        idleUnloadTimer?.invalidate()
        Task {
            await serverManager.stop()
            serverStatus = .stopped
        }
    }

    func shutdown() {
        activeDocumentTask?.cancel()
        modelDownloader.cancel()
        doubleCopyMonitor.stop()
        idleUnloadTimer?.invalidate()
        activeTranslationTask?.cancel()
        let sem = DispatchSemaphore(value: 0)
        Task.detached { [serverManager] in
            await serverManager.stop()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 2.5)
    }

    func restoreHistoryItem(_ item: TranslationHistoryItem) {
        suppressAutoTranslate = true
        sourceText = item.sourceText
        translatedText = item.translatedText
        detectedLanguage = item.detectedLanguage
        targetLanguage = item.targetLanguage
        suppressAutoTranslate = false
        showHistory = false
    }

    func clearHistory() {
        history.removeAll()
        UserDefaults.standard.removeObject(forKey: Keys.history)
    }

    private func recordHistory(
        source: String,
        translated: String,
        detected: String?,
        target: TargetLanguage,
        tone: TranslationTone
    ) {
        if let first = history.first,
           first.sourceText == source && first.targetLanguage == target && first.tone == tone {
            return
        }
        let item = TranslationHistoryItem(
            sourceText: source,
            translatedText: translated,
            detectedLanguage: detected,
            targetLanguage: target,
            tone: tone
        )
        history.insert(item, at: 0)
        if history.count > 25 {
            history.removeLast(history.count - 25)
        }
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: Keys.history)
        }
    }

    private func scheduleIdleUnloadIfNeeded() {
        idleUnloadTimer?.invalidate()
        idleUnloadTimer = nil
        guard !keepModelWarm, idleUnloadMinutes > 0 else { return }
        let interval = TimeInterval(idleUnloadMinutes * 60)
        idleUnloadTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isTranslating else { return }
                self.unloadModel()
            }
        }
    }
}
