import CoreGraphics
import Foundation
import Vision

/// Reads the text in a picture, on this Mac and without sending anything anywhere.
public enum TextReader {
    /// The lines found, from top to bottom. Empty if there is nothing to read.
    public static func read(_ image: CGImage) async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.automaticallyDetectsLanguage = true
                guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return continuation.resume(returning: []) }
                // Vision counts from the bottom left; reading order is from the top.
                let lines = (request.results ?? []).sorted { lhs, rhs in
                    abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > min(lhs.boundingBox.height, rhs.boundingBox.height) / 2
                        ? lhs.boundingBox.midY > rhs.boundingBox.midY : lhs.boundingBox.minX < rhs.boundingBox.minX
                }
                continuation.resume(returning: lines.compactMap { $0.topCandidates(1).first?.string })
            }
        }
    }
}
