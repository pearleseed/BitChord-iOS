import Downloads
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Single-file audio document exported through iOS Files (`.fileExporter`).
///
/// Reads exact bytes from an eligible local file so embedded tags (title, artist, album, lyrics,
/// and cover artwork) are preserved verbatim.
struct ExportedAudioDocument: FileDocument {
    static let flacType = UTType(filenameExtension: "flac") ?? .audio

    static var readableContentTypes: [UTType] {
        [.mpeg4Audio, flacType, .mp3, .wav, .aiff, .audio]
    }

    let sourceURL: URL
    let suggestedFileName: String
    let contentType: UTType

    init(sourceURL: URL, suggestedFileName: String) {
        self.sourceURL = sourceURL
        self.suggestedFileName = suggestedFileName
        self.contentType = Self.contentType(forExtension: sourceURL.pathExtension)
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadNoPermission)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try makeFileWrapper()
    }

    func makeFileWrapper() throws -> FileWrapper {
        let check = FileTransferPolicy.evaluate(fileURL: sourceURL, suggestedFileName: suggestedFileName)
        guard check.isAllowed else {
            throw FileTransferPolicy.ExportError.notEligible(check.denialReason ?? .missingFile)
        }
        let data = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
        let wrapper = FileWrapper(regularFileWithContents: data)
        wrapper.preferredFilename = suggestedFileName
        return wrapper
    }

    static func contentType(forExtension ext: String) -> UTType {
        switch ext.lowercased() {
        case "m4a", "m4b", "mp4": return .mpeg4Audio
        case "flac": return flacType
        case "mp3": return .mp3
        case "wav": return .wav
        case "aif", "aiff", "aifc": return .aiff
        default: return UTType(filenameExtension: ext.lowercased(), conformingTo: .audio) ?? .audio
        }
    }
}
