import Foundation

/// Client-side attachment rules. The backend re-validates everything (type, size, hash);
/// these checks exist so users get immediate feedback and we never upload junk.
public struct AttachmentPolicy: Sendable, Equatable {
    public var maxImageBytes: Int
    public var maxPDFBytes: Int
    public var maxAttachmentsPerMessage: Int
    /// Long-edge pixel limit for images after compression.
    public var maxImageDimension: Int
    public var jpegQuality: Double

    public static let `default` = AttachmentPolicy(
        maxImageBytes: 10 * 1024 * 1024,
        maxPDFBytes: 25 * 1024 * 1024,
        maxAttachmentsPerMessage: 6,
        maxImageDimension: 2048,
        jpegQuality: 0.8
    )

    public init(maxImageBytes: Int, maxPDFBytes: Int, maxAttachmentsPerMessage: Int, maxImageDimension: Int, jpegQuality: Double) {
        self.maxImageBytes = maxImageBytes
        self.maxPDFBytes = maxPDFBytes
        self.maxAttachmentsPerMessage = maxAttachmentsPerMessage
        self.maxImageDimension = maxImageDimension
        self.jpegQuality = jpegQuality
    }

    public enum Violation: Error, Equatable, LocalizedError, Sendable {
        case unsupportedType(String)
        case tooLarge(kind: AttachmentKind, bytes: Int, limit: Int)
        case tooMany(limit: Int)
        case empty
        case notAValidPDF

        public var errorDescription: String? {
            switch self {
            case .unsupportedType(let t): "This file type (\(t)) isn't supported. Use a photo or a PDF."
            case .tooLarge(let kind, let bytes, let limit):
                "This \(kind == .pdf ? "PDF" : "image") is \(Self.mb(bytes)). The limit is \(Self.mb(limit))."
            case .tooMany(let limit): "You can attach up to \(limit) files per message."
            case .empty: "The file is empty."
            case .notAValidPDF: "This file isn't a readable PDF."
            }
        }

        static func mb(_ bytes: Int) -> String {
            String(format: "%.1f MB", Double(bytes) / 1_048_576)
        }
    }

    public static let supportedMimeTypes: [String: AttachmentKind] = [
        "image/jpeg": .image,
        "image/png": .image,
        "image/heic": .image,
        "application/pdf": .pdf,
    ]

    /// Validates one attachment's type and size. `existingCount` is how many are already attached.
    public func validate(mimeType: String, byteSize: Int, existingCount: Int) -> Result<AttachmentKind, Violation> {
        guard existingCount < maxAttachmentsPerMessage else { return .failure(.tooMany(limit: maxAttachmentsPerMessage)) }
        guard let kind = Self.supportedMimeTypes[mimeType.lowercased()] else { return .failure(.unsupportedType(mimeType)) }
        guard byteSize > 0 else { return .failure(.empty) }
        let limit = kind == .pdf ? maxPDFBytes : maxImageBytes
        guard byteSize <= limit else { return .failure(.tooLarge(kind: kind, bytes: byteSize, limit: limit)) }
        return .success(kind)
    }

    /// Target pixel size preserving aspect ratio so the long edge is at most `maxImageDimension`.
    public func targetSize(width: Double, height: Double) -> (width: Double, height: Double) {
        let longEdge = max(width, height)
        guard longEdge > Double(maxImageDimension), longEdge > 0 else { return (width, height) }
        let scale = Double(maxImageDimension) / longEdge
        return ((width * scale).rounded(), (height * scale).rounded())
    }

    /// Checks the `%PDF-` magic header, independent of file extension.
    public static func looksLikePDF(_ data: Data) -> Bool {
        data.prefix(5) == Data("%PDF-".utf8)
    }
}
