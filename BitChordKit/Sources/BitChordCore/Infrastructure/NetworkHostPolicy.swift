import Foundation

/// Host-origin and local/private IP classification for transport security and SSRF guards.
public enum NetworkHostPolicy {
    /// Returns true if `rawHost` refers to localhost, `.local` mDNS, or an RFC1918 / loopback /
    /// link-local / unique-local IP address. Safe to check before permitting local-network HTTP
    /// (WebDAV, Listen Together) or blocking SSRF targets from untrusted scripts.
    public static func isLocalNetworkHost(_ rawHost: String) -> Bool {
        let host = normalizedHost(rawHost)
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        if let ipv4 = parseIPv4(host) {
            return isLocalOrPrivateIPv4(ipv4)
        }
        return isLocalOrPrivateIPv6(host)
    }

    /// Returns true if `rawHost` is an address that untrusted remote scripts must never reach
    /// (everything in ``isLocalNetworkHost(_:)`` plus unspecified `0.0.0.0` / `::`).
    public static func isBlockedSSRFHost(_ rawHost: String) -> Bool {
        let host = normalizedHost(rawHost)
        guard !host.isEmpty else { return true }
        if isLocalNetworkHost(host) { return true }
        if host == "0.0.0.0" || host == "::" || host == "0:0:0:0:0:0:0:0" { return true }
        return false
    }

    /// True when two URLs share the same scheme, host (case-insensitive), and effective port.
    public static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lScheme = lhs.scheme?.lowercased(),
            let rScheme = rhs.scheme?.lowercased(),
            lScheme == rScheme,
            let lHost = lhs.host?.lowercased(),
            let rHost = rhs.host?.lowercased(),
            lHost == rHost
        else { return false }
        return effectivePort(for: lhs, scheme: lScheme) == effectivePort(for: rhs, scheme: rScheme)
    }

    private static func effectivePort(for url: URL, scheme: String) -> Int? {
        if let port = url.port { return port }
        switch scheme {
        case "http", "ws": return 80
        case "https", "wss": return 443
        default: return nil
        }
    }

    private static func normalizedHost(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zone = host.firstIndex(of: "%") {
            host = String(host[..<zone])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    private static func parseIPv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), let value = UInt8(part) else { return nil }
            octets.append(value)
        }
        return octets
    }

    private static func isLocalOrPrivateIPv4(_ ip: [UInt8]) -> Bool {
        guard ip.count == 4 else { return false }
        switch (ip[0], ip[1]) {
        case (127, _): return true // Loopback 127.0.0.0/8
        case (10, _): return true // RFC1918 10.0.0.0/8
        case (172, 16...31): return true // RFC1918 172.16.0.0/12
        case (192, 168): return true // RFC1918 192.168.0.0/16
        case (169, 254): return true // Link-local / cloud metadata 169.254.0.0/16
        case (100, 64...127): return true // CGNAT 100.64.0.0/10
        case (0, _): return true // "This" network 0.0.0.0/8
        default: return false
        }
    }

    private static func isLocalOrPrivateIPv6(_ host: String) -> Bool {
        guard host.contains(":") else { return false }
        if host == "::1" || host == "0:0:0:0:0:0:0:1" { return true }
        // IPv4-mapped IPv6 (e.g. ::ffff:127.0.0.1 or ::ffff:7f00:1)
        if host.hasPrefix("::ffff:") {
            let suffix = String(host.dropFirst("::ffff:".count))
            if let ipv4 = parseIPv4(suffix) {
                return isLocalOrPrivateIPv4(ipv4)
            }
            let hexParts = suffix.split(separator: ":")
            if hexParts.count == 2,
                let hi = UInt16(hexParts[0], radix: 16),
                let lo = UInt16(hexParts[1], radix: 16)
            {
                return isLocalOrPrivateIPv4([UInt8(hi >> 8), UInt8(hi & 0xFF), UInt8(lo >> 8), UInt8(lo & 0xFF)])
            }
        }
        let firstGroup = host.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if let value = UInt16(firstGroup, radix: 16) {
            if (value & 0xFE00) == 0xFC00 { return true } // fc00::/7 Unique local
            if (value & 0xFFC0) == 0xFE80 { return true } // fe80::/10 Link-local
        }
        return false
    }
}
