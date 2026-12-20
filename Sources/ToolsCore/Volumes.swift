import Foundation

/// A mounted volume that can be taken away: an external disk, a card, a disk image, a network share.
public struct Volume: Identifiable, Equatable, Sendable {
    public let url: URL
    public let name: String

    public var id: URL { url }

    public init(url: URL, name: String) {
        self.url = url
        self.name = name
    }

    /// What is mounted right now and is not part of the Mac itself.
    public static func removable() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey, .volumeLocalizedNameKey]
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return mounted.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), isRemovable(internal: values.volumeIsInternal, ejectable: values.volumeIsEjectable,
                                                                                        removable: values.volumeIsRemovable, local: values.volumeIsLocal)
            else { return nil }
            return Volume(url: url, name: values.volumeLocalizedName ?? url.lastPathComponent)
        }
    }

    /// The startup disk and its siblings stay. Everything macOS itself would offer to eject goes,
    /// and so does what is mounted over the network.
    static func isRemovable(internal isInternal: Bool?, ejectable: Bool?, removable: Bool?, local: Bool?) -> Bool {
        if local == false { return true }
        return ejectable == true || removable == true || isInternal == false
    }
}
