import Foundation

enum ModelDownloadState: Equatable {
    case idle
    case downloading(
        modelID: String,
        modelName: String,
        progress: Double,
        downloadedBytes: Int64,
        totalBytes: Int64,
        bytesPerSecond: Double
    )
    case verifying(modelName: String)
    case failed(String)

    var isDownloading: Bool {
        switch self {
        case .downloading, .verifying: return true
        default: return false
        }
    }
}

final class ModelDownloader: NSObject, URLSessionDownloadDelegate {
    private var session: URLSession?
    private var activeTask: URLSessionDownloadTask?
    private var activeModel: DownloadableModel?
    private var lastSampleTime: TimeInterval = 0
    private var lastSampleBytes: Int64 = 0
    private var smoothedSpeed: Double = 0

    var onStateChange: (@Sendable (ModelDownloadState) -> Void)?
    var onCompleted: (@Sendable (URL) -> Void)?

    func startDownload(model: DownloadableModel) {
        cancel()

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: ModelLocator.appModelsDir, withIntermediateDirectories: true)
        } catch {
            onStateChange?(.failed("Could not create Models folder: \(error.localizedDescription)"))
            return
        }

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 4 // Up to 4h for slow links
        let sess = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = sess
        self.activeModel = model
        self.lastSampleTime = ProcessInfo.processInfo.systemUptime
        self.lastSampleBytes = 0
        self.smoothedSpeed = 0

        onStateChange?(.downloading(
            modelID: model.id,
            modelName: model.name,
            progress: 0,
            downloadedBytes: 0,
            totalBytes: 0,
            bytesPerSecond: 0
        ))

        let task = sess.downloadTask(with: model.downloadURL)
        self.activeTask = task
        task.resume()
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        session?.invalidateAndCancel()
        session = nil
        activeModel = nil
        onStateChange?(.idle)
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let model = activeModel else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - lastSampleTime
        if dt >= 0.35 || totalBytesWritten == totalBytesExpectedToWrite {
            let instantSpeed = dt > 0 ? Double(totalBytesWritten - lastSampleBytes) / dt : 0
            smoothedSpeed = smoothedSpeed == 0 ? instantSpeed : (smoothedSpeed * 0.7 + instantSpeed * 0.3)
            lastSampleTime = now
            lastSampleBytes = totalBytesWritten

            let progress = totalBytesExpectedToWrite > 0
                ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
                : 0

            onStateChange?(.downloading(
                modelID: model.id,
                modelName: model.name,
                progress: progress,
                downloadedBytes: totalBytesWritten,
                totalBytes: totalBytesExpectedToWrite,
                bytesPerSecond: smoothedSpeed
            ))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let model = activeModel else { return }

        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            onStateChange?(.failed("Download server returned HTTP \(http.statusCode)."))
            cleanupSession()
            return
        }

        onStateChange?(.verifying(modelName: model.name))

        // Verify GGUF magic header ("GGUF") so we never install an HTML error page
        do {
            let handle = try FileHandle(forReadingFrom: location)
            let header = try handle.read(upToCount: 4)
            try handle.close()
            guard header == Data("GGUF".utf8) else {
                onStateChange?(.failed("Downloaded file is not a valid GGUF model."))
                cleanupSession()
                return
            }

            let fm = FileManager.default
            try fm.createDirectory(at: ModelLocator.appModelsDir, withIntermediateDirectories: true)
            let destURL = ModelLocator.appModelsDir.appendingPathComponent(model.filename)
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.moveItem(at: location, to: destURL)

            cleanupSession()
            onStateChange?(.idle)
            onCompleted?(destURL)
        } catch {
            onStateChange?(.failed("Failed to save model: \(error.localizedDescription)"))
            cleanupSession()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            onStateChange?(.idle)
        } else {
            onStateChange?(.failed(error.localizedDescription))
        }
        cleanupSession()
    }

    private func cleanupSession() {
        activeTask = nil
        activeModel = nil
        session?.finishTasksAndInvalidate()
        session = nil
    }
}
