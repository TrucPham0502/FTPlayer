import Foundation

/// URLSession follows the system HTTP proxy by itself; FFmpeg only accepts an
/// explicit `http_proxy` option. This resolves the same setting for FFmpeg.
/// PAC and SOCKS proxies are not resolved, because FFmpeg needs a fixed HTTP proxy.
enum SystemHTTPProxy {
    /// Backs `FTPlayer.usesSystemProxy`; read by network and demux workers.
    @Atomic static var isAllowed = FTPlayerSDKConfiguration.Network.systemProxyEnabledByDefault

    /// URLSession uses the system proxy unless it is given an empty proxy dictionary.
    static func configure(_ configuration: URLSessionConfiguration) {
        if !isAllowed { configuration.connectionProxyDictionary = [:] }
    }

    static var isEnabled: Bool {
        guard isAllowed, let settings = systemSettings else { return false }
        // CFNetwork publishes no iOS constant for the HTTPS key.
        return ["HTTPEnable", "HTTPSEnable"].contains { (settings[$0] as? NSNumber)?.boolValue == true }
    }

    /// The `http://host:port` proxy for a remote URL, or nil for a direct connection.
    static func address(for url: URL) -> String? { isAllowed ? address(for: url, settings: systemSettings) : nil }

    static func address(for url: URL, settings: [String: Any]?) -> String? {
        guard let settings, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let target = url.host, !["127.0.0.1", "localhost", "::1"].contains(target.lowercased()) else { return nil }
        let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings as CFDictionary).takeRetainedValue() as? [[String: Any]]
        guard let proxy = proxies?.first, let type = proxy[kCFProxyTypeKey as String] as? String,
              [kCFProxyTypeHTTP as String, kCFProxyTypeHTTPS as String].contains(type),
              let host = proxy[kCFProxyHostNameKey as String] as? String, !host.isEmpty,
              let port = proxy[kCFProxyPortNumberKey as String] as? NSNumber else { return nil }
        return "http://\(host.contains(":") ? "[\(host)]" : host):\(port.intValue)"
    }

    private static var systemSettings: [String: Any]? { readSettings() }
    /// Replaced by tests, which cannot change the device's proxy.
    @Atomic static var readSettings: () -> [String: Any]? = {
        CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]
    }
}
