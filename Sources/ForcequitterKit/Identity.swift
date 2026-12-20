import Foundation
import Security

/// Names shared by the app, the privileged helper and the build.
public enum Identity {
    /// Bundle identifier of the menu bar app.
    public static let app = "ch.jexnator.forcequitter"
    /// Signing identifier, launchd label and Mach service name of the helper.
    public static let helper = "ch.jexnator.forcequitter.helper"

    /// Team identifier of the running binary's signature; nil for ad-hoc builds.
    public static let team: String? = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [CFString: Any])?[kSecCodeInfoTeamIdentifier] as? String,
              // The value ends up inside a requirement string, so accept nothing but the documented alphabet.
              !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return nil }
        return team
    }()

    /// Code requirement for an XPC peer: Apple-issued certificate of our own team, signed under `identifier`.
    /// Returns nil for ad-hoc builds, which therefore cannot use the privileged helper at all.
    public static func requirement(for identifier: String) -> String? {
        team.map { "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\($0)\"" }
    }
}
