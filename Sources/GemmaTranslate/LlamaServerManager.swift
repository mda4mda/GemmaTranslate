import Foundation
import Darwin

enum TargetLanguage: String, CaseIterable, Identifiable, Codable {
    case english = "English"
    case spanish = "Spanish"
    case french = "French"
    case german = "German"
    case italian = "Italian"
    case portuguese = "Portuguese"
    case dutch = "Dutch"
    case japanese = "Japanese"
    case chineseSimplified = "Chinese (Simplified)"
    case chineseTraditional = "Chinese (Traditional)"
    case korean = "Korean"
    case russian = "Russian"
    case arabic = "Arabic"
    case polish = "Polish"
    case swedish = "Swedish"
    case turkish = "Turkish"
    case hindi = "Hindi"
    case vietnamese = "Vietnamese"

    var id: String { rawValue }
}

enum TranslationTone: String, CaseIterable, Identifiable, Codable {
    case natural = "Natural"
    case formal = "Formal"
    case casual = "Casual"
    case concise = "Concise"

    var id: String { rawValue }

    var promptInstruction: String {
        switch self {
        case .natural:
            return "Use natural, idiomatic phrasing faithful to the original tone and meaning."
        case .formal:
            return "Use a polished, professional, and formal tone suitable for business or academic writing."
        case .casual:
            return "Use a relaxed, conversational, and friendly tone."
        case .concise:
            return "Use clear, concise, and direct phrasing without unnecessary words."
        }
    }
}

struct TranslationHistoryItem: Identifiable, Codable, Equatable {
    let id: UUID
    let timestamp: Date
    let sourceText: String
    let translatedText: String
    let detectedLanguage: String?
    let targetLanguage: TargetLanguage
    let tone: TranslationTone

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        sourceText: String,
        translatedText: String,
        detectedLanguage: String?,
        targetLanguage: TargetLanguage,
        tone: TranslationTone
    ) {
        self.id = id
        self.timestamp = timestamp
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.detectedLanguage = detectedLanguage
        self.targetLanguage = targetLanguage
        self.tone = tone
    }
}

enum ServerStatus: Equatable {
    case stopped
    case starting
    case ready
    case error(String)

    var label: String {
        switch self {
        case .stopped: return "Standby"
        case .starting: return "Loading Gemma 4…"
        case .ready: return "Gemma 4 E4B Ready"
        case .error(let msg): return "Error: \(msg)"
        }
    }
}

struct StreamChunk {
    let delta: String
    let tokensPerSecond: Double?
}

enum LlamaServerError: LocalizedError {
    case binaryNotFound
    case modelNotFound(String)
    case startupFailed(String)
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "Could not find llama-server inside GemmaTranslate.app or Homebrew."
        case .modelNotFound(let path):
            return "Gemma 4 GGUF model not found at \(path)."
        case .startupFailed(let detail):
            return "Failed to start Gemma 4 engine: \(detail)"
        case .requestFailed(let detail):
            return "Translation request failed: \(detail)"
        }
    }
}

actor LlamaServerManager {
    private var process: Process?
    private var port: UInt16 = 0
    private var loadedModelPath: String?
    private var stderrLines: [String] = []
    private var startupTask: Task<UInt16, Error>?

    static func locateServerBinary() -> URL? {
        let fm = FileManager.default
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/llama-server")
        if fm.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        for candidate in ["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server"] {
            if fm.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    var isRunning: Bool {
        process?.isRunning == true
    }

    func ensureRunning(
        modelPath: String,
        onStatus: @escaping @Sendable (ServerStatus) -> Void
    ) async throws -> UInt16 {
        let resolvedPath = URL(fileURLWithPath: modelPath).resolvingSymlinksInPath().path
        guard FileManager.default.fileExists(atPath: resolvedPath) else {
            throw LlamaServerError.modelNotFound(modelPath)
        }

        if let proc = process, proc.isRunning, loadedModelPath == resolvedPath, port != 0 {
            if await checkHealth(port: port) {
                onStatus(.ready)
                return port
            }
        }

        if let existingTask = startupTask, loadedModelPath == resolvedPath {
            return try await existingTask.value
        }

        stop()

        guard let binaryURL = Self.locateServerBinary() else {
            throw LlamaServerError.binaryNotFound
        }

        loadedModelPath = resolvedPath
        onStatus(.starting)

        let task = Task<UInt16, Error> {
            let chosenPort = Self.findFreePort()
            let proc = Process()
            proc.executableURL = binaryURL
            proc.arguments = [
                "-m", resolvedPath,
                "--host", "127.0.0.1",
                "--port", String(chosenPort),
                "-ngl", "99",
                "-c", "8192",
                "-np", "1",
                "--reasoning", "off",
                "--reasoning-budget", "0",
                "--flash-attn", "auto",
                "--no-webui"
            ]

            // Ensure bundled dylibs and ggml Metal/CPU backend plugins resolve cleanly
            var env = ProcessInfo.processInfo.environment
            let helperDir = binaryURL.deletingLastPathComponent().path
            env["DYLD_LIBRARY_PATH"] = helperDir
            env["GGML_BACKEND_SEARCH_PATH"] = helperDir
            proc.environment = env

            let errPipe = Pipe()
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe

            var capturedTail: [String] = []
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let str = String(data: data, encoding: .utf8) else { return }
                let lines = str.split(separator: "\n").map(String.init)
                capturedTail.append(contentsOf: lines)
                if capturedTail.count > 40 {
                    capturedTail.removeFirst(capturedTail.count - 40)
                }
            }

            try proc.run()
            self.setProcess(proc, port: chosenPort)

            // Wait up to 45s for model to finish loading onto Metal GPU
            for _ in 0..<180 {
                try Task.checkCancellation()
                if !proc.isRunning {
                    let snippet = capturedTail.suffix(6).joined(separator: "\n")
                    throw LlamaServerError.startupFailed("Server exited (\(proc.terminationStatus)). \(snippet)")
                }
                if await self.checkHealth(port: chosenPort) {
                    onStatus(.ready)
                    return chosenPort
                }
                try await Task.sleep(nanoseconds: 250_000_000)
            }

            proc.terminate()
            throw LlamaServerError.startupFailed("Timed out waiting for Gemma 4 to load.")
        }

        startupTask = task
        do {
            let readyPort = try await task.value
            startupTask = nil
            return readyPort
        } catch {
            startupTask = nil
            onStatus(.error(error.localizedDescription))
            throw error
        }
    }

    private func setProcess(_ proc: Process, port: UInt16) {
        self.process = proc
        self.port = port
    }

    func stop() {
        startupTask?.cancel()
        startupTask = nil
        if let proc = process {
            if proc.isRunning {
                proc.terminate()
                // Brief grace period then SIGKILL if needed
                let deadline = Date().addingTimeInterval(1.5)
                while proc.isRunning && Date() < deadline {
                    usleep(50_000)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
        }
        process = nil
        port = 0
        loadedModelPath = nil
    }

    nonisolated func forceTerminateSync() {
        // Fallback cleanup hook if needed; primary stop is invoked synchronously on app quit
    }

    private func checkHealth(port: UInt16) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.0
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return false }
            if let str = String(data: data, encoding: .utf8), str.contains("ok") {
                return true
            }
            return true
        } catch {
            return false
        }
    }

    func streamTranslation(
        text: String,
        targetLanguage: TargetLanguage,
        tone: TranslationTone,
        modelPath: String,
        onStatus: @escaping @Sendable (ServerStatus) -> Void
    ) -> AsyncThrowingStream<StreamChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let activePort = try await self.ensureRunning(modelPath: modelPath, onStatus: onStatus)
                    guard let url = URL(string: "http://127.0.0.1:\(activePort)/v1/chat/completions") else {
                        throw LlamaServerError.requestFailed("Invalid local endpoint URL.")
                    }

                    let systemPrompt = """
                    You are an expert translator like DeepL. Translate the user's text accurately into \(targetLanguage.rawValue).
                    \(tone.promptInstruction)
                    Preserve original paragraph breaks, bullet points, markdown, inline code, URLs, and proper names where appropriate.
                    If the text is already in \(targetLanguage.rawValue), refine it lightly into clean, natural \(targetLanguage.rawValue) while preserving its exact meaning.
                    Output ONLY the translated text. Never add explanations, notes, language labels, or surrounding quotation marks.
                    """

                    let payload: [String: Any] = [
                        "model": "gemma-4",
                        "stream": true,
                        "temperature": 0.1,
                        "top_p": 0.9,
                        "messages": [
                            ["role": "system", "content": systemPrompt],
                            ["role": "user", "content": text]
                        ]
                    ]

                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.timeoutInterval = 180
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                        throw LlamaServerError.requestFailed("HTTP \(code)")
                    }

                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data: ") else { continue }
                        let jsonStr = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                        if jsonStr == "[DONE]" {
                            break
                        }
                        guard let data = jsonStr.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                            continue
                        }

                        var tps: Double?
                        if let timings = obj["timings"] as? [String: Any],
                           let pps = timings["predicted_per_second"] as? Double {
                            tps = pps
                        }

                        if let choices = obj["choices"] as? [[String: Any]],
                           let first = choices.first,
                           let delta = first["delta"] as? [String: Any],
                           let content = delta["content"] as? String,
                           !content.isEmpty {
                            continuation.yield(StreamChunk(delta: content, tokensPerSecond: tps))
                        } else if let tps {
                            continuation.yield(StreamChunk(delta: "", tokensPerSecond: tps))
                        }
                    }

                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func findFreePort() -> UInt16 {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return 18492 }
        defer { close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return 18492 }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(sock, $0, &len)
            }
        }
        guard nameResult == 0 else { return 18492 }
        return UInt16(bigEndian: boundAddr.sin_port)
    }
}
