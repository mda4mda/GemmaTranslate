import Foundation

enum ModelLocator {
    static let defaultRefineModelDir: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.runjuu.refine/Models/models--unsloth--gemma-4-E4B-it-GGUF", isDirectory: true)
    }()

    /// Resolves the best .gguf file inside the Refine Gemma 4 folder (following symlinks).
    static func discoverRefineGemmaModel() -> URL? {
        discoverGGUF(in: defaultRefineModelDir)
    }

    static func discoverGGUF(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return nil }

        // 1. Check HuggingFace-style refs/main -> snapshots/<hash>/*.gguf
        let refMain = directory.appendingPathComponent("refs/main")
        if let hash = try? String(contentsOf: refMain, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !hash.isEmpty {
            let snapDir = directory.appendingPathComponent("snapshots/\(hash)", isDirectory: true)
            if let found = firstGGUF(in: snapDir) {
                return found.resolvingSymlinksInPath()
            }
        }

        // 2. Scan snapshots/*/*.gguf
        let snapshotsDir = directory.appendingPathComponent("snapshots", isDirectory: true)
        if let snaps = try? fm.contentsOfDirectory(at: snapshotsDir, includingPropertiesForKeys: nil) {
            for snap in snaps {
                if let found = firstGGUF(in: snap) {
                    return found.resolvingSymlinksInPath()
                }
            }
        }

        // 3. Direct .gguf in directory
        if let found = firstGGUF(in: directory) {
            return found.resolvingSymlinksInPath()
        }

        return nil
    }

    private static func firstGGUF(in dir: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        return items.first { $0.pathExtension.lowercased() == "gguf" }
    }

    /// Friendly display name (prefers symlink filename if inside snapshots so user sees gemma-4-E4B-it-UD-Q4_K_XL.gguf).
    static func displayName(for path: String) -> String {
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
