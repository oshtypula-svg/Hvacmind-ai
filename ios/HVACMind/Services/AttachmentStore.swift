import Foundation
import UIKit
import PDFKit
import HVACMindCore

/// An attachment that has been processed and written to private storage but not yet sent.
struct PendingAttachment: Identifiable, Equatable {
    let id: UUID
    let kind: AttachmentKind
    let mimeType: String
    let byteSize: Int
    let fileName: String
    let displayName: String
    let pixelWidth: Int?
    let pixelHeight: Int?
    let pageCount: Int?
}

/// Stores attachment files in Application Support/Attachments with complete file protection.
/// Images are downscaled and re-encoded as JPEG, which drops EXIF/GPS metadata.
final class AttachmentStore: @unchecked Sendable {
    let directory: URL
    let policy: AttachmentPolicy

    init(directory: URL? = nil, policy: AttachmentPolicy = .default) {
        let base = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Attachments", isDirectory: true)
        self.directory = base
        self.policy = policy
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableBase = base
        try? mutableBase.setResourceValues(values)
    }

    func url(for fileName: String) -> URL {
        directory.appendingPathComponent(fileName, isDirectory: false)
    }

    /// Downscale + JPEG re-encode (strips metadata), validate, and write.
    func addImage(_ image: UIImage, existingCount: Int) throws -> PendingAttachment {
        let pixelW = Double(image.size.width * image.scale)
        let pixelH = Double(image.size.height * image.scale)
        let target = policy.targetSize(width: pixelW, height: pixelH)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: target.width, height: target.height), format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: target.width, height: target.height))
        }
        guard let data = rendered.jpegData(compressionQuality: policy.jpegQuality) else {
            throw AttachmentPolicy.Violation.empty
        }
        _ = try policy.validate(mimeType: "image/jpeg", byteSize: data.count, existingCount: existingCount).get()
        let id = UUID()
        let fileName = "\(id.uuidString).jpg"
        try data.write(to: url(for: fileName), options: [.atomic, .completeFileProtection])
        return PendingAttachment(id: id, kind: .image, mimeType: "image/jpeg", byteSize: data.count, fileName: fileName,
                                 displayName: "Photo", pixelWidth: Int(target.width), pixelHeight: Int(target.height), pageCount: nil)
    }

    /// Copies a user-picked PDF (security-scoped URL from the document picker) after validating it.
    func addPDF(from source: URL, existingCount: Int) throws -> PendingAttachment {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        _ = try policy.validate(mimeType: "application/pdf", byteSize: data.count, existingCount: existingCount).get()
        guard AttachmentPolicy.looksLikePDF(data), let doc = PDFDocument(data: data) else {
            throw AttachmentPolicy.Violation.notAValidPDF
        }
        let id = UUID()
        let fileName = "\(id.uuidString).pdf"
        try data.write(to: url(for: fileName), options: [.atomic, .completeFileProtection])
        return PendingAttachment(id: id, kind: .pdf, mimeType: "application/pdf", byteSize: data.count, fileName: fileName,
                                 displayName: source.lastPathComponent, pixelWidth: nil, pixelHeight: nil, pageCount: doc.pageCount)
    }

    func delete(fileName: String) {
        try? FileManager.default.removeItem(at: url(for: fileName))
    }

    func image(fileName: String) -> UIImage? {
        UIImage(contentsOfFile: url(for: fileName).path)
    }
}
