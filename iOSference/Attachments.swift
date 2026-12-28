import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import UIKit
import Vision

/// Something sent along with a message. Pictures are kept as files next to the chat.
/// For documents only the text the model was given is kept, not the document itself.
struct Attachment: Identifiable, Codable, Hashable {
    enum Kind: String, Codable { case image, document }
    var id = UUID()
    let kind: Kind
    let name: String
    var text: String?
    /// How much of the document the model could read, if not all of it.
    var portion: Double?
}

/// An attachment that has been prepared but not sent yet.
struct DraftAttachment: Identifiable, Sendable {
    enum Content: Sendable {
        case image(Data)
        /// The text, and how much of the document it covers, from 0 to 1.
        case document(String, portion: Double)
    }
    let id = UUID()
    let name: String
    let content: Content

    enum Failure: LocalizedError {
        case unreadable, locked, empty, unsupported

        var errorDescription: String? {
            switch self {
            case .unreadable: "That file couldn't be opened."
            case .locked: "That PDF is protected with a password."
            case .empty: "No text was found in that document."
            case .unsupported: "That kind of file isn't supported. Try a PDF, Word or text file, or a picture."
            }
        }
    }

    /// Shrinks a picture to what the model can use. This also drops its location and other metadata.
    static func image(_ data: Data, name: String) throws -> DraftAttachment {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 1280]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: small).jpegData(compressionQuality: 0.85) else { throw Failure.unreadable }
        return DraftAttachment(name: name, content: .image(jpeg))
    }

    static func file(_ url: URL) throws -> DraftAttachment {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Failure.unreadable }
        if type.conforms(to: .image) { return try image(data, name: name) }
        let read = try DocumentText.read(data, type: type)
        let text = read.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        return DraftAttachment(name: name, content: .document(text, portion: read.portion))
    }
}

/// Gets the text out of a document, on the phone.
enum DocumentText {
    static let word = UTType("org.openxmlformats.wordprocessingml.document") ?? .data
    static let types: [UTType] = [.pdf, word, .rtf, .text, .json, .xml, .image]
    // Far more than fits in the model's context. Reading stops here.
    private static let limit = 60_000

    static func read(_ data: Data, type: UTType) throws -> (text: String, portion: Double) {
        if type.conforms(to: .pdf) { return try pdf(data) }
        if type.conforms(to: word) { return try wordDocument(data) }
        if type.conforms(to: .rtf) {
            guard let text = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) else {
                throw DraftAttachment.Failure.unreadable
            }
            return cut(text.string)
        }
        guard !data.prefix(4096).contains(0) || data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: .windowsCP1252) else {
            throw DraftAttachment.Failure.unsupported
        }
        return cut(text)
    }

    private static func cut(_ text: String) -> (text: String, portion: Double) {
        let start = text.prefix(limit)
        return (String(start), text.isEmpty ? 1 : Double(start.utf8.count) / Double(text.utf8.count))
    }

    private static func pdf(_ data: Data) throws -> (text: String, portion: Double) {
        guard let document = PDFDocument(data: data) else { throw DraftAttachment.Failure.unreadable }
        guard !document.isLocked else { throw DraftAttachment.Failure.locked }
        var text = "", pages = 0
        while pages < document.pageCount, text.utf8.count < limit {
            autoreleasepool {
                defer { pages += 1 }
                guard let page = document.page(at: pages) else { return }
                let written = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                // A page without text is usually a scan.
                text += (written.count > 10 ? written : recognizeText(in: page)) + "\n\n"
            }
        }
        return (text, Double(pages) / Double(max(1, document.pageCount)))
    }

    private static func recognizeText(in page: PDFPage) -> String {
        guard let image = page.thumbnail(of: CGSize(width: 1800, height: 1800), for: .mediaBox).cgImage else { return "" }
        let request = VNRecognizeTextRequest()
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// A .docx file is a zip archive with the text in word/document.xml.
    private static func wordDocument(_ data: Data) throws -> (text: String, portion: Double) {
        guard let xml = Zip.entry("word/document.xml", in: data) else { throw DraftAttachment.Failure.unreadable }
        let reader = WordReader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        guard parser.parse() else { throw DraftAttachment.Failure.unreadable }
        return cut(reader.text)
    }

    private final class WordReader: NSObject, XMLParserDelegate {
        var text = ""
        private var isText = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch name {
            case "w:t": isText = true
            case "w:tab": text += "\t"
            case "w:br", "w:cr": text += "\n"
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { if isText { text += string } }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "w:t": isText = false
            case "w:p": text += "\n"
            default: break
            }
        }
    }
}

/// Reads one file out of a zip archive.
enum Zip {
    static func entry(_ name: String, in archive: Data) -> Data? {
        let bytes = [UInt8](archive)
        func number(_ at: Int, _ size: Int) -> Int? {
            guard at >= 0, at + size <= bytes.count else { return nil }
            return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        // The list of files is found from a record at the very end, before an optional comment.
        guard bytes.count >= 22,
              let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 65_535), by: -1).first(where: { number($0, 4) == 0x0605_4B50 }),
              let count = number(end + 10, 2), var at = number(end + 16, 4) else { return nil }
        for _ in 0..<count {
            guard number(at, 4) == 0x0201_4B50, let method = number(at + 10, 2), let packed = number(at + 20, 4), let size = number(at + 24, 4),
                  let nameLength = number(at + 28, 2), let extra = number(at + 30, 2), let comment = number(at + 32, 2), let local = number(at + 42, 4),
                  at + 46 + nameLength <= bytes.count else { return nil }
            if String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self) == name {
                guard size < 50_000_000, number(local, 4) == 0x0403_4B50, let a = number(local + 26, 2), let b = number(local + 28, 2) else { return nil }
                let start = local + 30 + a + b
                guard start + packed <= bytes.count else { return nil }
                let content = Data(bytes[start..<(start + packed)])
                return method == 0 ? content : method == 8 ? try? (content as NSData).decompressed(using: .zlib) as Data : nil
            }
            at += 46 + nameLength + extra + comment
        }
        return nil
    }
}
