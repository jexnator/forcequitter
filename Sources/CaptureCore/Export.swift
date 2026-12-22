import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Captures as files: every picture goes to disk the moment it is taken, so the app never keeps
/// more than small previews in memory.
public enum Export {
    private static let prefix = "Capture "
    private static let reel = "Recording "

    /// The folder captures go to. Inside Pictures, which an app may write to without asking.
    public static var folder: URL {
        (FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser)
            .appending(path: "Forcequitter", directoryHint: .isDirectory)
    }

    /// "Capture 2026-12-20 at 17.50.12": sorts by time in any file list and needs no escaping.
    static func name(at date: Date, in zone: TimeZone = .current, prefix: String = prefix) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return prefix + format.string(from: date)
    }

    /// Where the next recording goes: "Recording 2026-12-20 at 17.50.12.mp4", with a number
    /// if that second is taken, as it is when several displays are recorded at once.
    /// - Parameter taken: Names given out in this very moment whose files do not exist yet.
    public static func movie(in folder: URL = folder, at date: Date = Date(), besides taken: [URL] = []) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = name(at: date, prefix: reel)
        for copy in 1...99 {
            let url = folder.appending(path: copy == 1 ? "\(name).mp4" : "\(name) \(copy).mp4")
            if !taken.contains(url), !FileManager.default.fileExists(atPath: url.path) { return url }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// The picture as PNG, marked with its density so that it opens at the size it had on screen.
    public static func png(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        let density = 72 * max(scale, 1)
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: density, kCGImagePropertyDPIHeight: density] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The name to offer for a capture taken at a moment, without its ending: one that is
    /// free in the folder, with a number if that second is taken.
    public static func title(at date: Date = Date(), in folder: URL) -> String {
        let name = name(at: date)
        return (1...99).lazy.map { $0 == 1 ? name : "\(name) \($0)" }
            .first { !FileManager.default.fileExists(atPath: folder.appending(path: $0 + ".png").path) } ?? name
    }

    /// Writes the picture to the very file the user named. What was there is replaced: the
    /// dialog that named it has asked.
    public static func write(_ image: CGImage, scale: CGFloat, to url: URL) throws {
        guard let data = png(image, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
    }

    /// Writes the picture into the folder and returns where it went. Never overwrites: a second
    /// capture within the same second gets a number.
    public static func save(_ image: CGImage, scale: CGFloat, to folder: URL = folder, at date: Date = Date()) throws -> URL {
        guard let data = png(image, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = name(at: date)
        for copy in 1...99 {
            let url = folder.appending(path: copy == 1 ? "\(name).png" : "\(name) \(copy).png")
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// The newest captures in the folder, newest first.
    public static func recent(in folder: URL = folder, limit: Int = 12) -> [URL] {
        newest(in: folder, prefix: prefix, kind: "png", limit: limit)
    }

    /// The newest recordings in the folder, newest first.
    public static func recordings(in folder: URL = folder, limit: Int = 12) -> [URL] {
        newest(in: folder, prefix: reel, kind: "mp4", limit: limit)
    }

    private static func newest(in folder: URL, prefix: String, kind: String, limit: Int) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        // The name carries the time, so sorting by name is sorting by age. Captures of the same
        // second are told apart by the number after it.
        let stamped = files.compactMap { url -> (url: URL, moment: String, copy: Int)? in
            let stem = url.deletingPathExtension().lastPathComponent, length = prefix.count + 22
            guard url.pathExtension == kind, stem.hasPrefix(prefix), stem.count >= length else { return nil }
            let rest = stem.dropFirst(length).trimmingCharacters(in: .whitespaces)
            guard rest.isEmpty || Int(rest) != nil else { return nil }
            return (url, String(stem.prefix(length)), Int(rest) ?? 1)
        }
        return Array(stamped.sorted { ($0.moment, $0.copy) > ($1.moment, $1.copy) }.map(\.url).prefix(limit))
    }

    /// The whole picture with its density, for editing and pinning.
    public static func load(_ url: URL) -> Shot? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let density = properties?[kCGImagePropertyDPIWidth] as? Double ?? 72
        return Shot(image: image, scale: max((density / 72).rounded(), 1))
    }

    /// What a list says about a capture besides its picture.
    public struct Facts: Equatable, Sendable {
        public let date: Date?
        public let bytes: Int64?
        /// Width and height in pixels; nil for a recording, or where the file does not say.
        public let pixels: CGSize?
        /// How long a recording is; nil for a picture, or where the file does not say.
        public var seconds: TimeInterval?

        public init(date: Date?, bytes: Int64?, pixels: CGSize?, seconds: TimeInterval? = nil) {
            self.date = date
            self.bytes = bytes
            self.pixels = pixels
            self.seconds = seconds
        }
    }

    /// When a file was made and how large it is, read from its header: nothing is decoded.
    public static func facts(of url: URL) -> Facts {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
        var pixels: CGSize?
        if url.pathExtension.lowercased() == "png", let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int {
            pixels = CGSize(width: width, height: height)
        }
        return Facts(date: values?.creationDate, bytes: values?.fileSize.map(Int64.init), pixels: pixels)
    }

    /// How long a recording is, and a small picture out of it. Not the very first one: that is
    /// often still the moment before anything happened.
    public static func reel(of url: URL, side: Int) async -> (seconds: TimeInterval, poster: CGImage?)? {
        let asset = AVURLAsset(url: url)
        guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: side, height: side)
        generator.appliesPreferredTrackTransform = true
        // Whatever whole picture lies nearest will do, and is the cheapest to get at.
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.positiveInfinity, .positiveInfinity)
        return (seconds, (try? await generator.image(at: CMTime(seconds: min(seconds / 3, 2), preferredTimescale: 600)).image).map(packed))
    }

    /// A small preview, decoded straight to that size without ever holding the full picture. It is
    /// kept compressed, so that a page full of them can stay in memory.
    public static func thumbnail(of url: URL, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(packed)
    }

    private static func packed(_ image: CGImage) -> CGImage {
        let isKeptPacked = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let data = png(image, scale: 1), let source = CGImageSourceCreateWithData(data as CFData, isKeptPacked) else { return image }
        return CGImageSourceCreateImageAtIndex(source, 0, isKeptPacked) ?? image
    }
}
