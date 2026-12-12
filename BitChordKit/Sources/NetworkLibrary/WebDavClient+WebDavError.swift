import BitChordCore
import Foundation
import os

// MARK: - Ranged reads for streaming

/// Why a WebDAV operation failed. The message is user-presentable.
public struct WebDavError: Error, LocalizedError, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension WebDavClient {
    /// Length and type for one file: HEAD first, falling back to a
    /// one-byte range read when the server won't answer HEAD (some
    /// servers only speak GET).
    public func audioContentInfo(fileURL: String, credentials: WebDavCredentials) async throws -> RemoteContentInfo {
        guard let url = URL(string: fileURL) else { throw WebDavError("Bad URL: \(fileURL)") }
        var head = URLRequest(url: url)
        head.httpMethod = "HEAD"
        if let auth = credentials.authHeader {
            head.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        if let info = try? await contentInfoFromHead(head, fileURL: fileURL) {
            return info
        }
        // Fallback: `bytes=0-0` answers the total in Content-Range.
        let probe = try await getRange(url: url, range: 0..<1, credentials: credentials)
        if let range = probe.response.value(forHTTPHeaderField: "Content-Range"),
            let total = range.split(separator: "/").last.flatMap({ Int64($0) })
        {
            return RemoteContentInfo(
                contentLength: total,
                mimeType: probe.response.mimeType ?? RemoteMimeTypes.mimeType(forFileName: fileURL),
                fileExtension: String(fileURL.split(separator: ".").last?.lowercased() ?? "")
            )
        }
        // Servers that ignore Range answer 200 with the whole file; only
        // the first byte was kept, but the length is still unknown.
        throw WebDavError("No length for \(fileURL)")
    }

    private func contentInfoFromHead(_ request: URLRequest, fileURL: String) async throws -> RemoteContentInfo {
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw WebDavError("Info failed")
        }
        var length: Int64?
        if let raw = http.value(forHTTPHeaderField: "Content-Length"), let parsed = Int64(raw) {
            length = parsed
        }
        guard let length else { throw WebDavError("No length for \(fileURL)") }
        return RemoteContentInfo(
            contentLength: length,
            mimeType: http.mimeType ?? RemoteMimeTypes.mimeType(forFileName: fileURL),
            fileExtension: String(fileURL.split(separator: ".").last?.lowercased() ?? "")
        )
    }

    /// The bytes in `range`, through a Range GET. Servers that ignore Range
    /// answer 200 with the whole file; the read is sliced down rather than
    /// failing, because a cover at the front is still reachable that way.
    public func readRange(fileURL: String, range: Range<Int64>, credentials: WebDavCredentials) async throws -> Data {
        guard let url = URL(string: fileURL) else { throw WebDavError("Bad URL: \(fileURL)") }
        guard !range.isEmpty else { return Data() }
        let probe = try await getRange(url: url, range: range, credentials: credentials)
        if probe.response.statusCode == 206 { return probe.data }
        // 200 without range support: only the front is usable.
        guard range.lowerBound == 0 else { return Data() }
        return probe.data.prefix(Int(range.count))
    }

    private func getRange(url: URL, range: Range<Int64>, credentials: WebDavCredentials) async throws -> (
        data: Data, response: HTTPURLResponse
    ) {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        if let auth = credentials.authHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebDavError("Bad response") }
        guard http.statusCode == 206 || http.statusCode == 200 else {
            throw WebDavError("Range read failed with \(http.statusCode)")
        }
        return (data, http)
    }
}

// MARK: - Multistatus XML

/// Namespace-tolerant `multistatus` parser: matches elements by local name,
/// so `d:`, `D:` and default-namespace answers all parse.
final class MultistatusParser: NSObject, XMLParserDelegate, @unchecked Sendable {
    let dirUrl: String
    var entries: [WebDavClient.Entry] = []

    private var inResponse = false
    private var elementStack: [String] = []
    private var text = ""
    var href = ""
    var displayName = ""
    var contentType: String?
    private var hasCollection = false

    init(dirUrl: String) {
        self.dirUrl = dirUrl
    }

    func parse(_ data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = self
        return parser.parse()
    }

    static func local(_ elementName: String, _ qualifiedName: String?) -> String {
        if !elementName.isEmpty { return elementName.lowercased() }
        return (qualifiedName?.split(separator: ":").last.map(String.init) ?? "").lowercased()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = Self.local(elementName, qName)
        elementStack.append(name)
        text = ""
        if name == "response" {
            inResponse = true
            href = ""
            displayName = ""
            contentType = nil
            hasCollection = false
        } else if name == "collection", inResponse {
            hasCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = Self.local(elementName, qName)
        if inResponse {
            switch name {
            case "href": href = text.trimmingCharacters(in: .whitespacesAndNewlines)
            case "displayname": displayName = text.trimmingCharacters(in: .whitespacesAndNewlines)
            case "getcontenttype":
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                contentType = value.isEmpty ? nil : value
            case "response":
                inResponse = false
                let url = WebDavClient.resolveHref(baseUrl: dirUrl, href: href)
                guard !href.isEmpty, !isSameUrl(url, dirUrl) else { break }
                let name = displayName.isEmpty ? decodedName(url) : displayName
                entries.append(
                    WebDavClient.Entry(
                        url: url,
                        displayName: name,
                        isCollection: hasCollection,
                        contentType: contentType
                    ))
            default: break
            }
        }
        if !elementStack.isEmpty { elementStack.removeLast() }
        text = ""
    }

    private func isSameUrl(_ left: String, _ right: String) -> Bool {
        func norm(_ value: String) -> String {
            var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            while trimmed.hasSuffix("/") { trimmed = String(trimmed.dropLast()) }
            return trimmed.lowercased()
        }
        return norm(left) == norm(right)
    }

    private func decodedName(_ url: String) -> String {
        var trimmed = url
        while trimmed.hasSuffix("/") { trimmed = String(trimmed.dropLast()) }
        let last = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        return last.removingPercentEncoding ?? last
    }
}
