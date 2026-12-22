import Foundation
import SwiftUI
import UIKit
import PencilKit
import Vision

// Handwriting recognition and PDF generation run locally on the device.

struct ExportedNotebookPDF: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

enum NotebookHandwritingRecognizer {
    enum RecognitionError: LocalizedError {
        case noImage

        var errorDescription: String? {
            switch self {
            case .noImage: return "На странице пока нет рукописных штрихов."
            }
        }
    }

    static func recognize(_ drawing: PKDrawing, languages: [String]) async throws -> String {
        let bounds = drawing.bounds.insetBy(dx: -12, dy: -12)
        guard !bounds.isNull, !bounds.isEmpty else { return "" }
        let image = drawing.image(from: bounds, scale: 2)
        guard let cgImage = image.cgImage else { throw RecognitionError.noImage }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.usesLanguageCorrection = true
                    request.recognitionLanguages = languages
                    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                    try handler.perform([request])

                    let observations = (request.results ?? []).sorted {
                        if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.018 {
                            return $0.boundingBox.midY > $1.boundingBox.midY
                        }
                        return $0.boundingBox.minX < $1.boundingBox.minX
                    }
                    let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                    continuation.resume(returning: lines.joined(separator: "\n"))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

@MainActor
enum NotebookPDFExporter {
    static func export(
        notebook: Notebook,
        store: NotebookStore,
        languages: [String]
    ) async throws -> URL {
        let pageSize = CGSize(width: 595.28, height: 841.89)
        let pageRect = CGRect(origin: .zero, size: pageSize)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)

        var pages: [(NotebookPage, PKDrawing, String)] = []
        for page in notebook.pages {
            let drawing = store.drawing(notebookID: notebook.id, pageID: page.id)
            var recognized = page.recognizedText
            if recognized.isEmpty && !drawing.strokes.isEmpty {
                recognized = (try? await NotebookHandwritingRecognizer.recognize(
                    drawing,
                    languages: languages
                )) ?? ""
                if !recognized.isEmpty, store.drawing(notebookID: notebook.id, pageID: page.id) == drawing {
                    store.saveRecognizedText(recognized, in: notebook.id, pageID: page.id)
                }
            }
            pages.append((page, drawing, recognized))
        }

        let data = renderer.pdfData { context in
            for (page, drawing, recognized) in pages {
                context.beginPage()
                let size = sheetSize(drawing)
                let source = CGRect(origin: .zero, size: size)
                let scale = min(pageRect.width / size.width, pageRect.height / size.height)
                context.cgContext.saveGState()
                context.cgContext.scaleBy(x: scale, y: scale)
                drawPaper(page.paperStyle, in: context.cgContext, rect: source)
                if !drawing.strokes.isEmpty {
                    autoreleasepool {
                        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                            drawing.image(from: source, scale: min(2, 3000 / max(size.width, size.height))).draw(in: source)
                        }
                    }
                }
                context.cgContext.restoreGState()

                // Invisible PDF text keeps handwriting searchable in compatible PDF readers.
                if !recognized.isEmpty, let cg = UIGraphicsGetCurrentContext() {
                    cg.saveGState()
                    cg.setTextDrawingMode(.invisible)
                    (recognized as NSString).draw(
                        at: CGPoint(x: 3, y: 3),
                        withAttributes: [
                            .font: UIFont.systemFont(ofSize: 1),
                            .foregroundColor: UIColor.black
                        ]
                    )
                    cg.restoreGState()
                }
            }
        }

        let safeTitle = notebook.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let fileName = "\(safeTitle.isEmpty ? "Конспект" : safeTitle).pdf"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "-" + fileName)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func sheetSize(_ drawing: PKDrawing) -> CGSize {
        let bounds = drawing.bounds
        return CGSize(width: max(840, bounds.isNull ? 0 : ceil(bounds.maxX)),
                      height: max(1188, bounds.isNull ? 0 : ceil(bounds.maxY)))
    }

    static func drawPaper(_ style: String, in context: CGContext, rect: CGRect) {
        context.saveGState()
        context.setFillColor(UIColor.white.cgColor)
        context.fill(rect)
        let base = UIColor(red: 0.78, green: 0.81, blue: 0.84, alpha: 0.72)
        context.setStrokeColor(base.cgColor)
        context.setLineWidth(0.45)

        switch style {
        case "ruled":
            for y in stride(from: 28.0, through: rect.height, by: 28.0) {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: rect.width, y: y))
            }
            context.strokePath()
        case "grid":
            for x in stride(from: 24.0, through: rect.width, by: 24.0) {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: rect.height))
            }
            for y in stride(from: 24.0, through: rect.height, by: 24.0) {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: rect.width, y: y))
            }
            context.strokePath()
        case "dots":
            context.setFillColor(base.cgColor)
            for x in stride(from: 12.0, through: rect.width, by: 24.0) {
                for y in stride(from: 12.0, through: rect.height, by: 24.0) {
                    context.fillEllipse(in: CGRect(x: x, y: y, width: 1.8, height: 1.8))
                }
            }
        case "millimeter":
            for x in stride(from: 10.0, through: rect.width, by: 10.0) {
                let alpha: CGFloat = x.truncatingRemainder(dividingBy: 50) == 0 ? 0.72 : 0.32
                context.setStrokeColor(UIColor(red: 0.78, green: 0.81, blue: 0.84, alpha: alpha).cgColor)
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: rect.height))
            }
            for y in stride(from: 10.0, through: rect.height, by: 10.0) {
                let alpha: CGFloat = y.truncatingRemainder(dividingBy: 50) == 0 ? 0.72 : 0.32
                context.setStrokeColor(UIColor(red: 0.78, green: 0.81, blue: 0.84, alpha: alpha).cgColor)
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: rect.width, y: y))
            }
            context.strokePath()
        default:
            break
        }
        context.restoreGState()
    }
}

struct NotebookPDFShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
