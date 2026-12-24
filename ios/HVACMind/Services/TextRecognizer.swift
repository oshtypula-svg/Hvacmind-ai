import UIKit
import Vision
import HVACMindCore

/// On-device text recognition (Apple Vision). Images never leave the phone for OCR.
enum TextRecognizer {
    static func recognize(_ image: UIImage) async throws -> [RecognizedLine] {
        guard let cgImage = image.cgImage else { return [] }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        let task = Task.detached(priority: .userInitiated) { () throws -> [RecognizedLine] in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false // model and serial numbers are not words
            try VNImageRequestHandler(cgImage: cgImage, orientation: orientation).perform([request])
            let observations = request.results ?? []
            // Top-to-bottom reading order (Vision's origin is bottom-left).
            return observations
                .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                .compactMap { obs in
                    obs.topCandidates(1).first.map { RecognizedLine($0.string, confidence: Double($0.confidence)) }
                }
        }
        return try await task.value
    }
}

private extension CGImagePropertyOrientation {
    init(_ o: UIImage.Orientation) {
        switch o {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
