import Darwin

/// Looks up functions that macOS ships without declaring them. Everything undocumented the app
/// touches goes through here, so a symbol that disappears in a future macOS is a nil in one place
/// and a lower tier for one feature, never a crash and never a link error.
enum Dynamic {
    /// - Parameter image: Path of the framework binary. It resolves from the shared cache even
    ///   though no such file exists on disk.
    static func function<Signature>(_ name: String, in image: String, as type: Signature.Type) -> Signature? {
        guard let handle = dlopen(image, RTLD_LAZY), let address = dlsym(handle, name) else { return nil }
        return unsafeBitCast(address, to: type)
    }
}
