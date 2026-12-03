import Foundation

public enum SDKInfo {
    public static let name = "bunny-stream-ios"
    public static let version = "1.0.0"
    public static let userAgentHeaderField = "User-Agent"

    /// `<platform UA> bunny-stream-ios/<version> (<device type>; <OS> <OS version>; <device model>) [<integrator>/<version>]`,
    /// e.g. `MyApp/42 CFNetwork/1568.100.1 Darwin/24.0.0 bunny-stream-ios/1.0.0 (mobile; iOS 18.1; iPhone15,2)`.
    public static var userAgent: String {
        state.userAgent
    }

    public static func configureIntegrator(name: String?, version: String?) {
        state.configure(name: name, version: version)
    }

    static func makeUserAgent(
        platformUserAgent: String?,
        deviceType: String,
        operatingSystem: String? = nil,
        deviceModel: String? = nil,
        integrator: String?
    ) -> String {
        let details = [deviceType, operatingSystem, deviceModel]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: "; ")
        return [platformUserAgent, "\(name)/\(version) (\(details))", integrator]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let state = UserAgentState()
}

private final class UserAgentState: @unchecked Sendable {
    private let lock = NSLock()
    private var integrator: String?
    private let platformUserAgent = PlatformInfo.defaultUserAgent
    private let deviceType = PlatformInfo.deviceType
    private let operatingSystem = PlatformInfo.operatingSystem
    private let deviceModel = PlatformInfo.deviceModel

    var userAgent: String {
        lock.lock()
        defer { lock.unlock() }
        return SDKInfo.makeUserAgent(
            platformUserAgent: platformUserAgent,
            deviceType: deviceType,
            operatingSystem: operatingSystem,
            deviceModel: deviceModel,
            integrator: integrator
        )
    }

    func configure(name: String?, version: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard let name = normalized(name) else {
            integrator = nil
            return
        }
        integrator = normalized(version).map { "\(name)/\($0)" } ?? name
    }

    private func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized.replacingOccurrences(of: " ", with: "-")
    }
}

enum PlatformInfo {
    /// Rebuilds the User-Agent URLSession would send by default (`<App>/<build> CFNetwork/<ver> Darwin/<ver>`),
    /// since setting the header explicitly replaces it.
    static var defaultUserAgent: String {
        let info = Bundle.main.infoDictionary
        let appName = (info?["CFBundleName"] as? String) ?? (info?["CFBundleExecutable"] as? String)
        let appVersion = info?["CFBundleVersion"] as? String
        let cfNetworkVersion = Bundle(identifier: "com.apple.CFNetwork")?
            .infoDictionary?["CFBundleShortVersionString"] as? String

        var components: [String] = []
        if let appName = appName?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), !appName.isEmpty {
            components.append(appVersion.map { "\(appName)/\($0)" } ?? appName)
        }
        if let cfNetworkVersion {
            components.append("CFNetwork/\(cfNetworkVersion)")
        }
        if let darwinVersion = systemInfo(\.release) {
            components.append("Darwin/\(darwinVersion)")
        }
        return components.joined(separator: " ")
    }

    /// `mobile`, `tablet`, `tv` or `desktop`. Derived from the hardware model so it can be read off the main thread.
    static var deviceType: String {
        #if os(tvOS)
        return "tv"
        #elseif os(macOS)
        return "desktop"
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp {
            return "desktop"
        }
        return deviceType(forModel: hardwareModel)
        #endif
    }

    /// OS name and version, e.g. `iOS 18.1`. Read from `ProcessInfo` so it works off the main thread.
    static var operatingSystem: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let versionString = version.patchVersion > 0
            ? "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
            : "\(version.majorVersion).\(version.minorVersion)"
        return "\(operatingSystemName) \(versionString)"
    }

    private static var operatingSystemName: String {
        #if os(tvOS)
        return "tvOS"
        #elseif os(visionOS)
        return "visionOS"
        #elseif os(macOS) || targetEnvironment(macCatalyst)
        return "macOS"
        #else
        return ProcessInfo.processInfo.isiOSAppOnMac ? "macOS" : "iOS"
        #endif
    }

    /// Hardware model identifier, e.g. `iPhone15,2`, `iPad14,5` or `Mac14,2`; `nil` if unavailable.
    static var deviceModel: String? {
        #if os(macOS) || targetEnvironment(macCatalyst)
        return macModel
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac { return macModel }
        let model = hardwareModel
        return model.isEmpty ? nil : model
        #endif
    }

    /// `uname` reports only the architecture on a Mac, so read the model from sysctl.
    private static var macModel: String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        let model = String(cString: buffer)
        return model.isEmpty ? nil : model
    }

    static func deviceType(forModel model: String) -> String {
        if model.hasPrefix("iPad") { return "tablet" }
        if model.hasPrefix("AppleTV") { return "tv" }
        return "mobile"
    }

    private static var hardwareModel: String {
        // On the simulator `uname` reports the host architecture (e.g. `arm64`).
        ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? systemInfo(\.machine) ?? ""
    }

    private static func systemInfo<T>(_ keyPath: KeyPath<utsname, T>) -> String? {
        var systemInfo = utsname()
        guard uname(&systemInfo) == 0 else { return nil }
        let value = withUnsafeBytes(of: systemInfo[keyPath: keyPath]) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return value.isEmpty ? nil : value
    }
}
