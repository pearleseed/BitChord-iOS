import BitChordCore
import Foundation

/// Policy and atomic transfer helpers for explicit user-directed single-file export to Files.
///
/// Only permitted, unprotected single-file downloads and imports may be exported. Segmented
/// packages (HLS/DASH), private uploads, and add-on tracks whose source disallows downloads are
/// refused. Exports write into a hidden staging file and rename into a collision-free final name
/// only after every byte lands, so a cancelled or failed export never leaves a partial destination.
public enum FileTransferPolicy {
    /// Why a track cannot be exported to Files.
    public enum ExportDenialReason: String, Hashable, Sendable {
        case missingFile
        case notSingleFile
        case segmented
        case protected
        case sourceNotPermitted
    }

    /// The policy verdict for exporting a local track.
    public enum ExportEligibility: Hashable, Sendable {
        case allowed(fileURL: URL, suggestedFileName: String)
        case denied(ExportDenialReason)

        public var isAllowed: Bool {
            if case .allowed = self { return true }
            return false
        }

        public var fileURL: URL? {
            if case .allowed(let url, _) = self { return url }
            return nil
        }

        public var suggestedFileName: String? {
            if case .allowed(_, let name) = self { return name }
            return nil
        }

        public var denialReason: ExportDenialReason? {
            if case .denied(let reason) = self { return reason }
            return nil
        }
    }

    /// Errors surfaced when writing a single-file export to a destination folder.
    public enum ExportError: Error, Equatable, Sendable {
        case notEligible(ExportDenialReason)
        case destinationNotDirectory
        case copyFailed(String)
    }

    /// File extensions that represent segmented packages or playlists rather than standalone audio.
    private static let nonSingleFileExtensions: Set<String> = ["m3u8", "mpd", "movpkg"]

    /// Whether a file transfer may be exported: requires both a standalone single file and
    /// permission from source/content policy.
    public static func exportable(singleFile: Bool, permitted: Bool) -> Bool {
        singleFile && permitted
    }

    /// Evaluates whether a track file on disk may be exported to Files.
    public static func evaluate(
        fileURL: URL?,
        suggestedFileName: String? = nil,
        isSegmented: Bool = false,
        isProtected: Bool = false,
        isSourcePermitted: Bool = true
    ) -> ExportEligibility {
        guard !isProtected else { return .denied(.protected) }
        guard isSourcePermitted else { return .denied(.sourceNotPermitted) }
        guard !isSegmented else { return .denied(.segmented) }
        guard let fileURL else { return .denied(.missingFile) }

        var isDirectory: ObjCBool = false
        let path = fileURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return .denied(.missingFile)
        }
        let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
        let ext = fileURL.pathExtension.lowercased()
        let isSingleFile =
            !isDirectory.boolValue
            && values?.isRegularFile == true
            && !nonSingleFileExtensions.contains(ext)
            && DownloadStore.fileSize(fileURL) > 0
        guard isSingleFile else { return .denied(.notSingleFile) }
        guard exportable(singleFile: true, permitted: true) else { return .denied(.sourceNotPermitted) }

        let resolvedName = normalizedExportName(preferred: suggestedFileName, fallbackURL: fileURL)
        return .allowed(fileURL: fileURL, suggestedFileName: resolvedName)
    }

    /// Evaluates export eligibility for a library record in `store`.
    public static func evaluate(
        record: SavedTrackRecord,
        in store: DownloadStore,
        isProtected: Bool = false,
        isSourcePermitted: Bool = true
    ) -> ExportEligibility {
        let fileURL = store.url(forRelativePath: record.path)
        let preferred: String?
        if record.origin == .imported {
            preferred = fileURL.lastPathComponent
        } else {
            let ext = fileURL.pathExtension.lowercased()
            let song = Song(videoId: record.videoId, title: record.title, artist: record.artist)
            preferred = ext.isEmpty ? fileURL.lastPathComponent : DownloadStore.fileName(for: song, extension: ext)
        }
        return evaluate(
            fileURL: fileURL,
            suggestedFileName: preferred,
            isSegmented: record.isSegmented,
            isProtected: record.isProtected || isProtected,
            isSourcePermitted: isSourcePermitted
        )
    }

    /// Returns a collision-free file URL inside `directory` without overwriting existing files
    /// (`Name.ext`, `Name (2).ext`, `Name (3).ext`, …).
    public static func destinationURL(in directory: URL, preferredFileName: String) -> URL {
        let ext = (preferredFileName as NSString).pathExtension.lowercased()
        let rawStem = (preferredFileName as NSString).deletingPathExtension
        let cleaned = DownloadStore.sanitise(rawStem)
        let stem = cleaned.isEmpty ? "Track" : String(cleaned.prefix(DownloadStore.maxStemCharacters))
        let fileManager = FileManager.default
        var candidate = directory.appending(
            path: ext.isEmpty ? stem : "\(stem).\(ext)", directoryHint: .notDirectory)
        var counter = 2
        while fileManager.fileExists(atPath: candidate.path(percentEncoded: false)) {
            let numbered = "\(stem) (\(counter))"
            candidate = directory.appending(
                path: ext.isEmpty ? numbered : "\(numbered).\(ext)", directoryHint: .notDirectory)
            counter += 1
        }
        return candidate
    }

    /// Exports an eligible item into `directory` atomically without overwriting existing files.
    public static func export(
        _ eligibility: ExportEligibility,
        toDirectory directory: URL,
        preferredFileName: String? = nil,
        chunkSize: Int = 256 * 1024,
        onChunkWritten: (@Sendable (Int64) async throws -> Void)? = nil
    ) async throws -> URL {
        guard case .allowed(let fileURL, let suggested) = eligibility else {
            throw ExportError.notEligible(eligibility.denialReason ?? .missingFile)
        }
        return try await exportFile(
            from: fileURL,
            toDirectory: directory,
            preferredFileName: preferredFileName ?? suggested,
            chunkSize: chunkSize,
            onChunkWritten: onChunkWritten
        )
    }

    /// Copies a single file into `directory` via a hidden staging file and atomic rename.
    ///
    /// Cancellation or any I/O error removes the staging file immediately and leaves no partial
    /// file at the destination.
    public static func exportFile(
        from sourceURL: URL,
        toDirectory directory: URL,
        preferredFileName: String? = nil,
        chunkSize: Int = 256 * 1024,
        onChunkWritten: (@Sendable (Int64) async throws -> Void)? = nil
    ) async throws -> URL {
        let check = evaluate(fileURL: sourceURL, suggestedFileName: preferredFileName)
        guard case .allowed(_, let resolvedName) = check else {
            throw ExportError.notEligible(check.denialReason ?? .missingFile)
        }
        var isDirectory: ObjCBool = false
        guard
            FileManager.default.fileExists(
                atPath: directory.path(percentEncoded: false), isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw ExportError.destinationNotDirectory
        }

        try Task.checkCancellation()
        let stagingURL = directory.appending(
            path: ".bitchord-export-\(UUID().uuidString).part", directoryHint: .notDirectory)
        let fileManager = FileManager.default
        let safeChunkSize = max(1, chunkSize)

        do {
            guard fileManager.createFile(atPath: stagingURL.path(percentEncoded: false), contents: nil) else {
                throw ExportError.copyFailed("Could not create staging file")
            }
            let reader = try FileHandle(forReadingFrom: sourceURL)
            let writer = try FileHandle(forWritingTo: stagingURL)
            var readerOpen = true
            var writerOpen = true
            defer {
                if readerOpen { try? reader.close() }
                if writerOpen { try? writer.close() }
            }

            var totalWritten: Int64 = 0
            while true {
                try Task.checkCancellation()
                guard let chunk = try reader.read(upToCount: safeChunkSize), !chunk.isEmpty else { break }
                try writer.write(contentsOf: chunk)
                totalWritten += Int64(chunk.count)
                if let onChunkWritten {
                    try await onChunkWritten(totalWritten)
                }
                try Task.checkCancellation()
            }
            try writer.synchronize()
            try writer.close()
            writerOpen = false
            try reader.close()
            readerOpen = false

            try Task.checkCancellation()
            return try commitStagedFile(stagingURL, toDirectory: directory, preferredFileName: resolvedName)
        } catch {
            try? fileManager.removeItem(at: stagingURL)
            if error is CancellationError { throw error }
            if let exportError = error as? ExportError { throw exportError }
            throw ExportError.copyFailed(error.localizedDescription)
        }
    }

    private static func commitStagedFile(
        _ stagingURL: URL, toDirectory directory: URL, preferredFileName: String
    ) throws -> URL {
        let fileManager = FileManager.default
        for _ in 0..<8 {
            let finalURL = destinationURL(in: directory, preferredFileName: preferredFileName)
            do {
                try fileManager.moveItem(at: stagingURL, to: finalURL)
                return finalURL
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw ExportError.copyFailed("Could not claim an unused export filename")
    }

    private static func normalizedExportName(preferred: String?, fallbackURL: URL) -> String {
        let fallbackExt = fallbackURL.pathExtension.lowercased()
        guard let preferred, !preferred.isBlank else {
            return fallbackURL.lastPathComponent
        }
        let ext = (preferred as NSString).pathExtension.lowercased()
        let rawStem = (preferred as NSString).deletingPathExtension
        let cleaned = DownloadStore.sanitise(rawStem)
        let stem = cleaned.isEmpty ? "Track" : String(cleaned.prefix(DownloadStore.maxStemCharacters))
        let chosenExt = ext.isEmpty ? fallbackExt : ext
        return chosenExt.isEmpty ? stem : "\(stem).\(chosenExt)"
    }
}
