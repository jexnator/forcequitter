import AVFoundation
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// What to record: a display or a part of one, with or without what the Mac plays.
public struct Take: Equatable, Sendable {
    public var target: Target
    public var hasSound: Bool

    public init(_ target: Target, hasSound: Bool = false) {
        self.target = target
        self.hasSound = hasSound
    }
}

/// A recording that is under way.
public protocol Tape: Sendable {
    /// Ends it and finishes the file. Returns how many seconds it holds, or nil if nothing usable
    /// was written; the file is gone then.
    func stop() async -> TimeInterval?
}

/// Records the screen into a file.
public protocol Recording: Sendable {
    /// Starts a recording, or throws what kept it from starting, in words that can be shown.
    /// - Parameter onEnd: Called if the recording ends by itself: the display was unplugged, or
    ///   the user ended it from the menu bar of macOS. The file still has to be finished with `stop()`.
    func start(_ take: Take, to url: URL, onEnd: @escaping @Sendable () -> Void) async throws -> any Tape
}

/// Why a recording did not start.
public struct RecordingFailure: LocalizedError, Equatable {
    public let reason: String

    public init(_ reason: String) {
        self.reason = reason
    }

    public var errorDescription: String? { reason }
}

/// The numbers of a recording, apart from the machinery.
public enum Movie {
    /// The largest picture the H.264 encoder takes on every Mac. A larger display is recorded
    /// at this size, which every player on every system can show.
    static let limit = CGSize(width: 4096, height: 2304)

    /// The size of the movie for an area of that many pixels: never larger than the encoder
    /// takes, the same proportions, and even numbers, which the format demands.
    public static func size(for pixels: CGSize) -> (width: Int, height: Int) {
        guard pixels.width > 0, pixels.height > 0 else { return (2, 2) }
        let shrink = min(1, limit.width / pixels.width, limit.height / pixels.height)
        func even(_ value: CGFloat) -> Int { max(2, Int((value * shrink / 2).rounded(.down)) * 2) }
        return (even(pixels.width), even(pixels.height))
    }

    /// Bits per second: enough for sharp text at sixty pictures a second, and no more.
    public static func bitRate(width: Int, height: Int) -> Int {
        max(2_000_000, width * height * 3)
    }

    /// "0:42", "12:05", "1:02:09".
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds)), minutes = total / 60 % 60, rest = String(format: "%02d", total % 60)
        return total >= 3600 ? "\(total / 3600):" + String(format: "%02d", minutes) + ":\(rest)" : "\(minutes):\(rest)"
    }
}

/// The real thing: ScreenCaptureKit hands over the pictures, AVFoundation writes the file.
public struct ScreenRecorder: Recording {
    public init() {}

    public func start(_ take: Take, to url: URL, onEnd: @escaping @Sendable () -> Void) async throws -> any Tape {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let id: CGDirectDisplayID, area: CGRect?
        switch take.target {
        case .display(let display): (id, area) = (display, nil)
        case .area(let rect, let display): (id, area) = (display, rect)
        case .window: throw RecordingFailure("A single window cannot be recorded.")
        }
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw RecordingFailure("That display is no longer connected.") }
        // The panel and whatever else this app shows stay out of the recording.
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        var size = display.frame.size
        if let area {
            let part = area.standardized.intersection(display.frame)
            guard part.width >= 16, part.height >= 16 else { throw RecordingFailure("That frame is too small for a movie.") }
            // The source rectangle counts from the display's own top left corner.
            configuration.sourceRect = part.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            size = part.size
        }
        let scale = CGFloat(filter.pointPixelScale)
        let pixels = Movie.size(for: CGSize(width: size.width * scale, height: size.height * scale))
        configuration.width = pixels.width
        configuration.height = pixels.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.showsCursor = true
        configuration.queueDepth = 6
        configuration.capturesAudio = take.hasSound
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        let tape = try ScreenTape(url: url, width: pixels.width, height: pixels.height, hasSound: take.hasSound, onEnd: onEnd)
        try await tape.begin(filter, configuration)
        return tape
    }
}

/// One recording: the stream of pictures and sound on one side, the file on the other. All of
/// its state is touched on its own queue only.
final class ScreenTape: NSObject, Tape, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "ch.jexnator.forcequitter.recorder")
    private let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let sound: AVAssetWriterInput?
    private let onEnd: @Sendable () -> Void
    private var stream: SCStream?
    /// When the first and the latest picture were taken, on the stream's clock.
    private var first: CMTime?
    private var latest: CMTime?
    private var isOver = false

    init(url: URL, width: Int, height: Int, hasSound: Bool, onEnd: @escaping @Sendable () -> Void) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        self.url = url
        self.writer = writer
        self.onEnd = onEnd
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Movie.bitRate(width: width, height: height), AVVideoExpectedSourceFrameRateKey: 60,
                                              AVVideoMaxKeyFrameIntervalKey: 120, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        video.expectsMediaDataInRealTime = true
        sound = hasSound ? AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000,
        ]) : nil
        sound?.expectsMediaDataInRealTime = true
        guard writer.canAdd(video), sound.map(writer.canAdd) != false else { throw RecordingFailure("This Mac cannot write a movie of \(width) by \(height) pixels.") }
        writer.add(video)
        if let sound { writer.add(sound) }
        // The index at the front: the file plays while it still loads.
        writer.shouldOptimizeForNetworkUse = true
        super.init()
    }

    /// Opens the file. The first picture that arrives sets the beginning of the movie.
    func open() throws {
        guard writer.startWriting() else { throw writer.error ?? RecordingFailure("The file could not be opened for writing.") }
    }

    func begin(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration) async throws {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if sound != nil { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
            try open()
            try await stream.startCapture()
        } catch {
            // Nothing is left behind of a recording that never began.
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        queue.sync { self.stream = stream }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        take(buffer, of: type)
    }

    /// Writes one picture or one piece of sound. Called on the tape's queue.
    func take(_ buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isOver, buffer.isValid, writer.status == .writing else { return }
        switch type {
        case .screen:
            // A screen that stands still sends frames without a picture: only whole ones count.
            guard let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let status = (info[.status] as? Int).flatMap(SCFrameStatus.init), status == .complete else { return }
            let time = buffer.presentationTimeStamp
            if first == nil {
                writer.startSession(atSourceTime: time)
                first = time
            }
            if video.isReadyForMoreMediaData, video.append(buffer) { latest = time }
        case .audio:
            // Sound from before the first picture has nothing to go with.
            guard first != nil, let sound, sound.isReadyForMoreMediaData else { return }
            sound.append(buffer)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { [self] in
            guard !isOver else { return }
            onEnd()
        }
    }

    func stop() async -> TimeInterval? {
        let stream = queue.sync { self.stream }
        try? await stream?.stopCapture()
        // The clock the pictures were stamped with, to stamp the end with it as well.
        let clock = stream?.synchronizationClock ?? CMClockGetHostTimeClock()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !isOver else { return continuation.resume(returning: nil) }
                isOver = true
                guard let first, writer.status == .writing else {
                    // Not one picture came: there is no movie, and no file is left behind.
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: url)
                    return continuation.resume(returning: nil)
                }
                // The last picture stays until the moment of the stop: a screen that stood still
                // at the end is in the movie for as long as it stood.
                let end = max(CMClockGetTime(clock), latest ?? first)
                writer.endSession(atSourceTime: end)
                video.markAsFinished()
                sound?.markAsFinished()
                writer.finishWriting { [self] in
                    continuation.resume(returning: writer.status == .completed ? end.seconds - first.seconds : nil)
                }
            }
        }
    }
}
