import Foundation

nonisolated enum MailImportBatch {
    struct Input: Sendable {
        let location: String
        let result: Result<Data, any Error>
    }

    @concurrent
    static func read(_ urls: [URL]) async -> [Input] {
        urls.flatMap { url -> [Input] in
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            do {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { return [] }
                if values.isDirectory == true { return try readFolder(url, location: url.lastPathComponent) }
                guard values.isRegularFile == true else { return [] }
                switch url.pathExtension.lowercased() {
                case "eml": return [readMessage(url, location: url.lastPathComponent)]
                case "zip": return try readZIP(url)
                default: return []
                }
            } catch {
                return [Input(location: url.lastPathComponent, result: .failure(error))]
            }
        }
    }

    private static func readMessage(_ url: URL, location: String) -> Input {
        Input(location: location, result: Result { try Data(contentsOf: url) })
    }

    private static func readFolder(_ folder: URL, location: String) throws -> [Input] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var issues: [Input] = []
        guard let files = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in
                issues.append(Input(location: location + "/" + url.lastPathComponent, result: .failure(error)))
                return true
            }
        ) else {
            throw CocoaError(.fileReadUnknown)
        }
        let rootCount = folder.standardizedFileURL.pathComponents.count
        var messages: [(url: URL, path: String)] = []
        for case let url as URL in files {
            guard url.pathExtension.lowercased() == "eml" else { continue }
            let path = location + "/" + url.standardizedFileURL.pathComponents.dropFirst(rootCount).joined(separator: "/")
            do {
                let values = try url.resourceValues(forKeys: keys)
                if values.isRegularFile == true, values.isSymbolicLink != true {
                    messages.append((url, path))
                }
            } catch {
                issues.append(Input(location: path, result: .failure(error)))
            }
        }
        return messages.sorted { $0.path < $1.path }.map { readMessage($0.url, location: $0.path) } + issues
    }

    private static func readZIP(_ url: URL) throws -> [Input] {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appending(path: "Qaqeibo-mail-" + UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }

        let archive = work.appending(path: "source.zip")
        let extracted = work.appending(path: "messages", directoryHint: .isDirectory)
        // The child process only needs access to the app's temporary directory.
        try fm.copyItem(at: url, to: archive)
        try fm.createDirectory(at: extracted, withIntermediateDirectories: false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        // Keep bsdtar's default protections against parent traversal and symlink escapes.
        process.arguments = ["-xf", archive.path, "-C", extracted.path, "--safe-writes",
                             "--no-same-permissions", "--no-same-owner", "--no-xattrs",
                             "--no-mac-metadata", "--exclude", "__MACOSX", "--include", "*.[eE][mM][lL]"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        var inputs = try readFolder(extracted, location: url.lastPathComponent)
        if process.terminationStatus != 0 {
            inputs.append(Input(location: url.lastPathComponent, result: .failure(ArchiveReadError())))
        }
        return inputs
    }

    private struct ArchiveReadError: LocalizedError {
        var errorDescription: String? { "ZIP内のファイルを展開できませんでした。破損やパスワード保護がないか確認してください。" }
    }
}
