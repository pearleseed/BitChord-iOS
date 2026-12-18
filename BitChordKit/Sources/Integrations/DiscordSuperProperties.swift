import Foundation

/// The `X-Super-Properties` client fingerprint Discord's own mobile client
/// sends on every request (ports `SuperProperties.kt`).
///
/// The gateway accepts a presence without it, but the REST endpoint that
/// mirrors external artwork treats a request with no client fingerprint as
/// suspicious and starts returning 401s — so cover art silently stops
/// appearing while the rest of the presence keeps working. Sending this makes
/// the call look like what it is impersonating.
///
/// The device UUIDs are generated once per process and cached: rotating them
/// per request is exactly what a real client never does. On iOS the `os`
/// is reported as `"iOS"` with the real system version; `client_version`
/// stays the researched Android constant because the gateway keys behaviour
/// off the build number, not the platform string.
public enum DiscordSuperProperties {
    private static let clientVersion = "314.13 - Stable"
    private static let clientBuildNumber = 314_013
    private static let releaseChannel = "stable"

    public static var userAgent: String {
        "Discord-iOS/\(clientBuildNumber);RNA"
    }

    private static let cachedIDs: (vendor: String, uuid: String, launch: String) = (
        UUID().uuidString, UUID().uuidString, UUID().uuidString
    )

    /// The fingerprint dictionary. `device` / `osVersion` describe the real
    /// iOS device so the value does not rot into a stale Android claim.
    public static func dictionary() -> [String: Any] {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        let device = hardwareModel() ?? "iOS"
        return [
            "os": "iOS",
            "browser": "Discord iOS",
            "device": device,
            "system_locale": Locale.current.identifier,
            "client_version": clientVersion,
            "release_channel": releaseChannel,
            "device_vendor_id": cachedIDs.vendor,
            "client_uuid": cachedIDs.uuid,
            "client_launch_id": cachedIDs.launch,
            "os_version": osVersion,
            "client_build_number": clientBuildNumber,
            "client_event_source": NSNull(),
            "design_id": 0
        ]
    }

    private static func hardwareModel() -> String? {
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &buffer, &size, nil, 0) == 0 else { return nil }
        let model = String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
        return model.isEmpty ? nil : model
    }

    private struct Payload: Encodable {
        let os: String
        let browser: String
        let device: String
        let systemLocale: String
        let clientVersion: String
        let releaseChannel: String
        let deviceVendorId: String
        let clientUuid: String
        let clientLaunchId: String
        let osVersion: String
        let clientBuildNumber: Int
        let clientEventSource: String?
        let designId: Int

        enum CodingKeys: String, CodingKey {
            case os, browser, device
            case systemLocale = "system_locale"
            case clientVersion = "client_version"
            case releaseChannel = "release_channel"
            case deviceVendorId = "device_vendor_id"
            case clientUuid = "client_uuid"
            case clientLaunchId = "client_launch_id"
            case osVersion = "os_version"
            case clientBuildNumber = "client_build_number"
            case clientEventSource = "client_event_source"
            case designId = "design_id"
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(os, forKey: .os)
            try container.encode(browser, forKey: .browser)
            try container.encode(device, forKey: .device)
            try container.encode(systemLocale, forKey: .systemLocale)
            try container.encode(clientVersion, forKey: .clientVersion)
            try container.encode(releaseChannel, forKey: .releaseChannel)
            try container.encode(deviceVendorId, forKey: .deviceVendorId)
            try container.encode(clientUuid, forKey: .clientUuid)
            try container.encode(clientLaunchId, forKey: .clientLaunchId)
            try container.encode(osVersion, forKey: .osVersion)
            try container.encode(clientBuildNumber, forKey: .clientBuildNumber)
            try container.encodeNil(forKey: .clientEventSource)
            try container.encode(designId, forKey: .designId)
        }
    }

    private static let payloadEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    /// The fingerprint as Base64 JSON, for the `X-Super-Properties` header.
    public static func base64() -> String? {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let payload = Payload(
            os: "iOS",
            browser: "Discord iOS",
            device: hardwareModel() ?? "iOS",
            systemLocale: Locale.current.identifier,
            clientVersion: clientVersion,
            releaseChannel: releaseChannel,
            deviceVendorId: cachedIDs.vendor,
            clientUuid: cachedIDs.uuid,
            clientLaunchId: cachedIDs.launch,
            osVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            clientBuildNumber: clientBuildNumber,
            clientEventSource: nil,
            designId: 0
        )
        guard let data = try? payloadEncoder.encode(payload) else { return nil }
        return data.base64EncodedString()
    }

    /// Headers identifying the request as Discord's own mobile client.
    public static func headers(token: String) -> [String: String] {
        var headers = [
            "Authorization": token,
            "User-Agent": userAgent,
            "Content-Type": "application/json"
        ]
        if let superProperties = base64() {
            headers["X-Super-Properties"] = superProperties
        }
        return headers
    }
}
