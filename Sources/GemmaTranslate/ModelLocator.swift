import Foundation

struct DownloadableModel: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let filename: String
    let approximateSize: String
    let downloadURL: URL
    let isRecommended: Bool

    static let catalog: [DownloadableModel] = [
        DownloadableModel(
            id: "gemma-4-e4b",
            name: "Gemma 4 E4B",
            subtitle: "Best translation quality · 16 GB+ Mac recommended",
            filename: "gemma-4-E4B-it-UD-Q4_K_XL.gguf",
            approximateSize: "5.1 GB",
            downloadURL: URL(string: "https://huggingface.co/unsloth/gemma-4-E4B-it-GGUF/resolve/main/gemma-4-E4B-it-UD-Q4_K_XL.gguf?download=true")!,
            isRecommended: true
        ),
        DownloadableModel(
            id: "gemma-4-e2b",
            name: "Gemma 4 E2B (Compact)",
            subtitle: "Faster & lighter · Great for 8 GB Macs",
            filename: "gemma-4-E2B-it-UD-Q4_K_XL.gguf",
            approximateSize: "3.2 GB",
            downloadURL: URL(string: "https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/main/gemma-4-E2B-it-UD-Q4_K_XL.gguf?download=true")!,
            isRecommended: false
        )
    ]
}

enum ModelLocator {
    static let appModelsDir: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GemmaTranslate/Models", isDirectory: true)
    }()

    static let defaultRefineModelDir: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.runjuu.refine/Models/models--unsloth--gemma-4-E4B-it-GGUF", isDirectory: true)
    }()

    static let huggingFaceCacheDir: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
    }()

    /// Searches all known local locations (GemmaTranslate's own folder, Refine's folder, Hugging Face cache).
    static func discoverAnyLocalGemmaModel() -> URL? {
        // 1. GemmaTranslate's own Models directory (preferring catalog order: E4B then E2B)
        for item in DownloadableModel.catalog {
            let candidate = appModelsDir.appendingPathComponent(item.filename)
            if isValidLocalModelFile(candidate.path) {
                return candidate
            }
        }
        if let anyInApp = firstGGUF(in: appModelsDir) {
            return anyInApp.resolvingSymlinksInPath()
        }

        // 2. Refine's bundled Gemma 4 E4B model folder
        if let refineModel = discoverRefineGemmaModel() {
            return refineModel
        }

        // 3. Standard Hugging Face cache (~/.cache/huggingface/hub/models--unsloth--gemma-4-*)
        if let hfDirs = try? FileManager.default.contentsOfDirectory(at: huggingFaceCacheDir, includingPropertiesForKeys: nil) {
            for dir in hfDirs where dir.lastPathComponent.lowercased().contains("gemma-4") {
                if let found = discoverGGUF(in: dir) {
                    return found
                }
            }
        }

        return nil
    }

    static func installedPath(for catalogModel: DownloadableModel) -> String? {
        let appCandidate = appModelsDir.appendingPathComponent(catalogModel.filename)
        if isValidLocalModelFile(appCandidate.path) {
            return appCandidate.path
        }
        if catalogModel.id == "gemma-4-e4b", let refine = discoverRefineGemmaModel() {
            return refine.path
        }
        // Check HF cache for matching filename
        if let hfDirs = try? FileManager.default.contentsOfDirectory(at: huggingFaceCacheDir, includingPropertiesForKeys: nil) {
            for dir in hfDirs where dir.lastPathComponent.lowercased().contains("gemma-4") {
                let snaps = dir.appendingPathComponent("snapshots", isDirectory: true)
                if let snapDirs = try? FileManager.default.contentsOfDirectory(at: snaps, includingPropertiesForKeys: nil) {
                    for s in snapDirs {
                        let cand = s.appendingPathComponent(catalogModel.filename)
                        if isValidLocalModelFile(cand.path) {
                            return cand.resolvingSymlinksInPath().path
                        }
                    }
                }
            }
        }
        return nil
    }

    static func discoverRefineGemmaModel() -> URL? {
        discoverGGUF(in: defaultRefineModelDir)
    }

    static func discoverGGUF(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return nil }

        let refMain = directory.appendingPathComponent("refs/main")
        if let hash = try? String(contentsOf: refMain, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !hash.isEmpty {
            let snapDir = directory.appendingPathComponent("snapshots/\(hash)", isDirectory: true)
            if let found = firstGGUF(in: snapDir) {
                return found.resolvingSymlinksInPath()
            }
        }

        let snapshotsDir = directory.appendingPathComponent("snapshots", isDirectory: true)
        if let snaps = try? fm.contentsOfDirectory(at: snapshotsDir, includingPropertiesForKeys: nil) {
            for snap in snaps {
                if let found = firstGGUF(in: snap) {
                    return found.resolvingSymlinksInPath()
                }
            }
        }

        if let found = firstGGUF(in: directory) {
            return found.resolvingSymlinksInPath()
        }

        return nil
    }

    static func isValidLocalModelFile(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: resolved),
           let size = attrs[.size] as? Int64 {
            return size > 50_000_000 // Must be a real model (>50 MB)
        }
        return false
    }

    private static func firstGGUF(in dir: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        return items.first { $0.pathExtension.lowercased() == "gguf" }
    }

    static func displayName(for path: String) -> String {
        guard !path.isEmpty else { return "No model installed" }
        let fm = FileManager.default
        let resolvedTarget = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let snapshotsDir = defaultRefineModelDir.appendingPathComponent("snapshots", isDirectory: true)
        if let snaps = try? fm.contentsOfDirectory(at: snapshotsDir, includingPropertiesForKeys: nil) {
            for snap in snaps {
                if let items = try? fm.contentsOfDirectory(at: snap, includingPropertiesForKeys: nil) {
                    for item in items where item.pathExtension.lowercased() == "gguf" {
                        if item.resolvingSymlinksInPath().path == resolvedTarget {
                            return item.lastPathComponent
                        }
                    }
                }
            }
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func fileSizeString(for path: String) -> String? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved),
              let size = attrs[.size] as? Int64 else {
            return nil
        }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}
