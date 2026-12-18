import BitChordCore
import Foundation

/// Abstraction over Google Drive's hidden `appDataFolder` REST operations so unit tests can use an
/// offline in-memory fake while production uses ``GoogleDriveAPIClient``.
public protocol DriveAPIClient: Sendable {
    func profile(accessToken: String) async throws -> DriveUserProfile
    func listAll(accessToken: String) async throws -> [DriveFile]
    func put(
        accessToken: String,
        name: String,
        data: Data,
        properties: [String: String],
        existingId: String?
    ) async throws -> DriveFile
    func download(
        accessToken: String,
        id: String,
        expectedBytes: Int64,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> Data
    func delete(accessToken: String, id: String) async throws
}

extension DriveAPIClient {
    public func download(
        accessToken: String,
        id: String,
        expectedBytes: Int64 = 0,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> Data {
        try await download(
            accessToken: accessToken,
            id: id,
            expectedBytes: expectedBytes,
            onProgress: onProgress
        )
    }
}

/// Real `URLSession`-backed Google Drive v3 REST client scoped to `appDataFolder`, matching
/// Android's `DriveApi.kt`.
public final class GoogleDriveAPIClient: DriveAPIClient, Sendable {
    private static let mimeGzip = "application/gzip"
    private static let apiBase = "https://www.googleapis.com/drive/v3"
    private static let uploadBase = "https://www.googleapis.com/upload/drive/v3"
    private static let fields = "id,name,md5Checksum,modifiedTime,size,appProperties"

    private let customSession: URLSession?
    private var session: URLSession { customSession ?? Self.defaultSession }

    public static let defaultSession: URLSession = makeDefaultSession()

    public init(session: URLSession? = nil) {
        self.customSession = session
    }

    public static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }

    public func profile(accessToken: String) async throws -> DriveUserProfile {
        let url = try Self.makeURL(
            "\(Self.apiBase)/about",
            queryItems: [URLQueryItem(name: "fields", value: "user(emailAddress,displayName)")])
        let data = try await execute(authorizedRequest(url: url, token: accessToken))
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DriveAPIError.invalidResponse
        }
        let user = object["user"] as? [String: Any]
        return DriveUserProfile(
            email: user?["emailAddress"] as? String,
            name: user?["displayName"] as? String
        )
    }

    public func listAll(accessToken: String) async throws -> [DriveFile] {
        var files: [DriveFile] = []
        var pageToken: String?
        repeat {
            try Task.checkCancellation()
            var queryItems = [
                URLQueryItem(name: "spaces", value: "appDataFolder"),
                URLQueryItem(name: "q", value: "trashed = false"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(\(Self.fields))"),
                URLQueryItem(name: "pageSize", value: "1000")
            ]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            let url = try Self.makeURL("\(Self.apiBase)/files", queryItems: queryItems)

            let data = try await execute(authorizedRequest(url: url, token: accessToken))
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw DriveAPIError.invalidResponse
            }
            if let rawFiles = object["files"] as? [[String: Any]] {
                files.append(contentsOf: rawFiles.compactMap(Self.parseDriveFile))
            }
            pageToken = (object["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        } while pageToken != nil
        return files
    }

    public func put(
        accessToken: String,
        name: String,
        data: Data,
        properties: [String: String],
        existingId: String?
    ) async throws -> DriveFile {
        var metadata: [String: Any] = [
            "name": name,
            "mimeType": Self.mimeGzip,
            "appProperties": properties
        ]
        if existingId == nil {
            metadata["parents"] = ["appDataFolder"]
        }
        let metadataJSON = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])

        let boundary = "bitchord-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metadataJSON)
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: \(Self.mimeGzip)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let path = existingId.map { "\(Self.uploadBase)/files/\($0)" } ?? "\(Self.uploadBase)/files"
        let url = try Self.makeURL(
            path,
            queryItems: [
                URLQueryItem(name: "uploadType", value: "multipart"),
                URLQueryItem(name: "fields", value: Self.fields)
            ])

        var request = authorizedRequest(url: url, token: accessToken)
        request.httpMethod = existingId == nil ? "POST" : "PATCH"
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let responseData = try await execute(request)
        guard let object = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
            let file = Self.parseDriveFile(object)
        else {
            throw DriveAPIError.invalidResponse
        }
        return file
    }

    public func download(
        accessToken: String,
        id: String,
        expectedBytes: Int64,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> Data {
        let url = try Self.makeURL(
            "\(Self.apiBase)/files/\(id)",
            queryItems: [URLQueryItem(name: "alt", value: "media")])
        onProgress?(0, expectedBytes)
        let data = try await execute(authorizedRequest(url: url, token: accessToken))
        let total = max(expectedBytes, Int64(data.count))
        onProgress?(Int64(data.count), total)
        return data
    }

    public func delete(accessToken: String, id: String) async throws {
        guard let url = URL(string: "\(Self.apiBase)/files/\(id)") else {
            throw DriveAPIError.invalidResponse
        }
        var request = authorizedRequest(url: url, token: accessToken)
        request.httpMethod = "DELETE"
        let (data, response) = try await perform(request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveAPIError.invalidResponse
        }
        if (200..<300).contains(http.statusCode) || http.statusCode == 404 {
            return
        }
        throw Self.mapError(statusCode: http.statusCode, body: data)
    }

    // MARK: - Plumbing

    private static func makeURL(_ base: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(string: base) else {
            throw DriveAPIError.invalidResponse
        }
        if !queryItems.isEmpty { components.queryItems = queryItems }
        guard let url = components.url else {
            throw DriveAPIError.invalidResponse
        }
        return url
    }

    private func authorizedRequest(url: URL, token: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DriveAPIError.networkError(error.localizedDescription)
        }
    }

    private func execute(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await perform(request)
        guard let http = response as? HTTPURLResponse else {
            throw DriveAPIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.mapError(statusCode: http.statusCode, body: data)
        }
        return data
    }

    private static func mapError(statusCode: Int, body: Data) -> DriveAPIError {
        if statusCode == 401 {
            return .unauthorized
        }
        if (500...599).contains(statusCode) {
            return .networkError("Google Drive is having trouble (HTTP \(statusCode))")
        }
        let message = parseErrorMessage(body) ?? "Google Drive said no (HTTP \(statusCode))"
        return .httpError(code: statusCode, message: message)
    }

    private static func parseErrorMessage(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = root["error"] as? [String: Any],
            let message = error["message"] as? String,
            !message.isEmpty
        else { return nil }
        return message
    }

    private static func parseDriveFile(_ object: [String: Any]) -> DriveFile? {
        guard let id = object["id"] as? String, !id.isEmpty else { return nil }
        let name = object["name"] as? String ?? ""
        let md5 = object["md5Checksum"] as? String
        let modifiedAt = object["modifiedTime"] as? String ?? ""
        let sizeBytes: Int64
        if let sizeString = object["size"] as? String, let parsed = Int64(sizeString) {
            sizeBytes = parsed
        } else if let sizeNumber = object["size"] as? NSNumber {
            sizeBytes = sizeNumber.int64Value
        } else {
            sizeBytes = 0
        }
        let rawProps = object["appProperties"] as? [String: Any] ?? [:]
        var properties: [String: String] = [:]
        for (key, value) in rawProps {
            if let string = value as? String {
                properties[key] = string
            }
        }
        return DriveFile(
            id: id,
            name: name,
            md5: md5,
            modifiedAt: modifiedAt,
            sizeBytes: sizeBytes,
            properties: properties
        )
    }
}
