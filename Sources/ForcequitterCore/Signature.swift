import Foundation
import Security

/// What the code signature of a program on disk says about its maker.
public struct Signature: Sendable {
    /// The entitlement that lets a root process veto what other processes do, signals included.
    static let endpointSecurity = "com.apple.developer.endpoint-security.client"

    public let team: String?
    /// The name on the signing certificate, e.g. "Example Corp".
    public let vendor: String?
    public let isEndpointSecurityClient: Bool

    /// - Parameter path: An executable or a bundle. Returns nil if it is unsigned or unreadable.
    public init?(path: String) {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [CFString: Any] else { return nil }
        team = info[kSecCodeInfoTeamIdentifier] as? String
        isEndpointSecurityClient = (info[kSecCodeInfoEntitlementsDict] as? [String: Any])?[Self.endpointSecurity] as? Bool == true
        vendor = (info[kSecCodeInfoCertificates] as? [SecCertificate])?.first
            .flatMap { SecCertificateCopySubjectSummary($0) as String? }
            .map(Self.vendor(fromCertificate:))
    }

    /// "Developer ID Application: Example Corp (A1B2C3D4E5)" becomes "Example Corp".
    static func vendor(fromCertificate summary: String) -> String {
        var name = summary[...]
        if let colon = name.range(of: ": ") { name = name[colon.upperBound...] }
        if name.hasSuffix(")"), let bracket = name.range(of: " (", options: .backwards) { name = name[..<bracket.lowerBound] }
        return String(name)
    }
}

/// Finds out who stands behind a program that cannot be killed.
public enum Guardian {
    /// The guardian of everything that ships with macOS.
    public static let system = "macOS"

    /// The name to show for a shielded target: macOS for its own software, otherwise the maker of
    /// an Endpoint Security client that carries the same team signature as the target.
    /// Nil if neither applies.
    public static func name(shielding target: Target) -> String? {
        let table = ProcessTable.snapshot()
        guard let victim = table.first(where: { target.contains($0.path) }) else { return nil }
        if Location.isSystem(victim.path) { return system }
        guard let own = Signature(path: victim.path), let team = own.team else { return nil }
        if own.isEndpointSecurityClient { return own.vendor }
        // Endpoint Security clients have to run as root, which keeps the search to a handful of files.
        let candidates = Set(table.lazy.filter { $0.uid == 0 && !Location.isSystem($0.path) }.map(\.path))
        return candidates.lazy.compactMap { Signature(path: $0) }.first { $0.team == team && $0.isEndpointSecurityClient }?.vendor
    }
}
