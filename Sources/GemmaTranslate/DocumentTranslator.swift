import AppKit
import CoreText
import Foundation
import PDFKit
import Vision

enum DocumentOutputFormat: String, CaseIterable, Identifiable, Codable {
    case matchOriginal = "Match Original"
    case wordDocx = "Word (.docx)"
    case pdf = "PDF (.pdf)"
    case both = "Both (.docx + .pdf)"

    var id: String { rawValue }
}

struct DocumentProgress: Equatable {
    let phase: String
    let completedUnits: Int
    let totalUnits: Int
    let previewText: String

    var fraction: Double {
        guard totalUnits > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedUnits) / Double(totalUnits)))
    }
}

enum DocumentJobState: Equatable {
    case idle
    case ready(sourceURL: URL)
    case translating(sourceURL: URL, progress: DocumentProgress)
    case completed(sourceURL: URL, outputURLs: [URL], previewText: String, durationSeconds: Double)
    case failed(sourceURL: URL, message: String)

    var sourceURL: URL? {
        switch self {
        case .idle: return nil
        case .ready(let u), .translating(let u, _), .completed(let u, _, _, _), .failed(let u, _):
            return u
        }
    }

    var isTranslating: Bool {
        if case .translating = self { return true }
        return false
    }
}

enum DocumentTranslatorError: LocalizedError {
    case unsupportedFormat(String)
    case unreadableDocument(String)
    case emptyDocument
    case toolFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return "Unsupported document format '.\(ext)'. Supported formats: .docx, .doc, .pdf, .rtf, .txt."
        case .unreadableDocument(let msg):
            return "Could not read document: \(msg)"
        case .emptyDocument:
            return "No translatable text was found in this document."
        case .toolFailed(let msg):
            return "Document processing failed: \(msg)"
        }
    }
}

enum DocumentTranslator {
    static let supportedExtensions: Set<String> = ["docx", "doc", "pdf", "rtf", "txt"]

    static func isSupported(url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// Main entry point: translates a Word (.docx/.doc), PDF (.pdf), RTF, or TXT file preserving formatting and layout.
    static func translateDocument(
        sourceURL: URL,
        targetLanguage: TargetLanguage,
        tone: TranslationTone,
        outputFormat: DocumentOutputFormat,
        modelPath: String,
        serverManager: LlamaServerManager,
        onServerStatus: @escaping @Sendable (ServerStatus) -> Void,
        onProgress: @escaping @Sendable (DocumentProgress) -> Void
    ) async throws -> (outputURLs: [URL], preview: String) {
        let ext = sourceURL.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            throw DocumentTranslatorError.unsupportedFormat(ext)
        }

        onProgress(DocumentProgress(phase: "Loading Gemma 4 on Metal GPU…", completedUnits: 0, totalUnits: 1, previewText: ""))
        _ = try await serverManager.ensureRunning(modelPath: modelPath, onStatus: onServerStatus)

        let wantDocx: Bool
        let wantPDF: Bool
        switch outputFormat {
        case .matchOriginal:
            if ext == "pdf" {
                wantDocx = false; wantPDF = true
            } else {
                wantDocx = true; wantPDF = false
            }
        case .wordDocx:
            wantDocx = true; wantPDF = false
        case .pdf:
            wantDocx = false; wantPDF = true
        case .both:
            wantDocx = true; wantPDF = true
        }

        if ext == "docx" || ext == "doc" {
            return try await translateWordDocument(
                sourceURL: sourceURL,
                isLegacyDoc: ext == "doc",
                wantDocx: wantDocx,
                wantPDF: wantPDF,
                targetLanguage: targetLanguage,
                tone: tone,
                modelPath: modelPath,
                serverManager: serverManager,
                onServerStatus: onServerStatus,
                onProgress: onProgress
            )
        } else if ext == "pdf" {
            return try await translatePDFDocument(
                sourceURL: sourceURL,
                wantDocx: wantDocx,
                wantPDF: wantPDF,
                targetLanguage: targetLanguage,
                tone: tone,
                modelPath: modelPath,
                serverManager: serverManager,
                onServerStatus: onServerStatus,
                onProgress: onProgress
            )
        } else {
            return try await translatePlainOrRTFDocument(
                sourceURL: sourceURL,
                wantDocx: wantDocx,
                wantPDF: wantPDF,
                targetLanguage: targetLanguage,
                tone: tone,
                modelPath: modelPath,
                serverManager: serverManager,
                onServerStatus: onServerStatus,
                onProgress: onProgress
            )
        }
    }

    // MARK: - Word (.docx / .doc) Run-Level Format-Preserving XML Translation

    private struct FormattedSpan {
        let styleKey: String
        var tNodes: [XMLElement]
        var text: String
    }

    private struct ParagraphRef {
        let xmlIndex: Int
        let spans: [FormattedSpan]
        let combinedText: String
    }

    private static func translateWordDocument(
        sourceURL: URL,
        isLegacyDoc: Bool,
        wantDocx: Bool,
        wantPDF: Bool,
        targetLanguage: TargetLanguage,
        tone: TranslationTone,
        modelPath: String,
        serverManager: LlamaServerManager,
        onServerStatus: @escaping @Sendable (ServerStatus) -> Void,
        onProgress: @escaping @Sendable (DocumentProgress) -> Void
    ) async throws -> (outputURLs: [URL], preview: String) {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GemmaTranslateDoc-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let docxInputURL: URL
        if isLegacyDoc {
            onProgress(DocumentProgress(phase: "Converting legacy .doc to .docx…", completedUnits: 0, totalUnits: 1, previewText: ""))
            let converted = workDir.appendingPathComponent("converted.docx")
            try runProcess("/usr/bin/textutil", args: ["-convert", "docx", sourceURL.path, "-output", converted.path])
            docxInputURL = converted
        } else {
            docxInputURL = sourceURL
        }

        let unzipDir = workDir.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: unzipDir, withIntermediateDirectories: true)
        onProgress(DocumentProgress(phase: "Extracting Word document structure…", completedUnits: 0, totalUnits: 1, previewText: ""))
        try runProcess("/usr/bin/unzip", args: ["-q", "-o", docxInputURL.path, "-d", unzipDir.path])

        let wordDir = unzipDir.appendingPathComponent("word", isDirectory: true)
        guard fm.fileExists(atPath: wordDir.path) else {
            throw DocumentTranslatorError.unreadableDocument("Missing word/ XML directory inside .docx archive.")
        }

        let xmlFiles: [URL] = (try? fm.contentsOfDirectory(at: wordDir, includingPropertiesForKeys: nil))?
            .filter { url in
                let name = url.lastPathComponent.lowercased()
                return name == "document.xml" ||
                       (name.hasPrefix("header") && name.hasSuffix(".xml")) ||
                       (name.hasPrefix("footer") && name.hasSuffix(".xml")) ||
                       name == "footnotes.xml" ||
                       name == "endnotes.xml"
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []

        var xmlDocs: [(url: URL, doc: XMLDocument)] = []
        var paragraphs: [ParagraphRef] = []

        for xmlURL in xmlFiles {
            guard let doc = try? XMLDocument(contentsOf: xmlURL, options: [.nodePreserveAll]) else { continue }
            let docIdx = xmlDocs.count
            xmlDocs.append((xmlURL, doc))

            guard let pNodes = try? doc.nodes(forXPath: "//*[local-name()='p']") else { continue }
            for case let pElem as XMLElement in pNodes {
                let spans = extractFormattedSpans(inParagraph: pElem)
                guard !spans.isEmpty else { continue }
                let combined = spans.map(\.text).joined()
                let trimmed = combined.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, containsLetters(trimmed) else { continue }
                paragraphs.append(ParagraphRef(xmlIndex: docIdx, spans: spans, combinedText: combined))
            }
        }

        guard !paragraphs.isEmpty else {
            throw DocumentTranslatorError.emptyDocument
        }

        var previewLines: [String] = []

        for (idx, p) in paragraphs.enumerated() {
            try Task.checkCancellation()
            onProgress(DocumentProgress(
                phase: "Translating paragraph \(idx + 1) of \(paragraphs.count) (preserving styles)…",
                completedUnits: idx,
                totalUnits: paragraphs.count,
                previewText: previewLines.joined(separator: "\n\n")
            ))

            let plainPreview: String
            if p.spans.count == 1 || p.spans.count > 10 {
                // Uniform formatting (or ultra-fragmented spans): translate whole paragraph cleanly
                let translated = try await translateChunk(
                    text: p.combinedText,
                    targetLanguage: targetLanguage,
                    tone: tone,
                    modelPath: modelPath,
                    serverManager: serverManager,
                    onServerStatus: onServerStatus
                )
                applyFallbackTranslation(translated, to: p)
                plainPreview = translated
            } else {
                // Multi-style paragraph (e.g., bold heading lead-in + regular body + italic emphasis):
                // Tag each distinct formatted span <r0>...</r0><r1>...</r1> so Gemma 4 preserves inline formatting!
                var taggedInput = ""
                for (sIdx, span) in p.spans.enumerated() {
                    taggedInput += "<r\(sIdx)>\(span.text)</r\(sIdx)>"
                }

                let taggedTranslated = try await translateTaggedInlineChunk(
                    taggedText: taggedInput,
                    spanCount: p.spans.count,
                    targetLanguage: targetLanguage,
                    tone: tone,
                    modelPath: modelPath,
                    serverManager: serverManager,
                    onServerStatus: onServerStatus
                )

                if let parsedSpans = parseTaggedSpans(taggedTranslated, expectedCount: p.spans.count) {
                    var combinedOut = ""
                    for (sIdx, span) in p.spans.enumerated() {
                        let outText = parsedSpans[sIdx]
                        setSpanText(span, text: outText)
                        combinedOut += outText
                    }
                    plainPreview = combinedOut.trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    // Fallback: strip any stray tags and apply to dominant body span so a bold prefix never bolds the whole paragraph
                    let cleaned = stripInlineSpanTags(taggedTranslated).trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalClean = cleaned.isEmpty
                        ? try await translateChunk(
                            text: p.combinedText,
                            targetLanguage: targetLanguage,
                            tone: tone,
                            modelPath: modelPath,
                            serverManager: serverManager,
                            onServerStatus: onServerStatus
                        )
                        : cleaned
                    applyFallbackTranslation(finalClean, to: p)
                    plainPreview = finalClean
                }
            }

            if previewLines.count < 30 && !plainPreview.isEmpty {
                previewLines.append(plainPreview)
            }
        }

        onProgress(DocumentProgress(
            phase: "Saving formatted document…",
            completedUnits: paragraphs.count,
            totalUnits: paragraphs.count,
            previewText: previewLines.joined(separator: "\n\n")
        ))

        for item in xmlDocs {
            let data = item.doc.xmlData(options: [.nodePreserveAll])
            try data.write(to: item.url, options: .atomic)
        }

        // Build translated .docx (either final destination or temp file for rich PDF conversion)
        let tempDocx = workDir.appendingPathComponent("translated.docx")
        try zipDirectoryContents(unzipDir, to: tempDocx)

        var outputs: [URL] = []

        if wantDocx {
            let outDocx = uniqueOutputURL(near: sourceURL, targetLanguage: targetLanguage, ext: "docx")
            if fm.fileExists(atPath: outDocx.path) { try fm.removeItem(at: outDocx) }
            try fm.copyItem(at: tempDocx, to: outDocx)
            outputs.append(outDocx)
        }

        if wantPDF {
            let outPDF = uniqueOutputURL(near: sourceURL, targetLanguage: targetLanguage, ext: "pdf")
            try renderAttributedDocxToPDF(docxURL: tempDocx, title: sourceURL.deletingPathExtension().lastPathComponent, outputURL: outPDF)
            outputs.append(outPDF)
        }

        return (outputs, previewLines.joined(separator: "\n\n"))
    }

    /// Groups consecutive <w:t> elements within a <w:p> by their parent <w:r>'s visual formatting (<w:rPr>).
    private static func extractFormattedSpans(inParagraph pElem: XMLElement) -> [FormattedSpan] {
        var spans: [FormattedSpan] = []

        func visit(_ node: XMLNode, currentStyleKey: String) {
            for child in node.children ?? [] {
                guard let elem = child as? XMLElement else { continue }
                let lname = elem.localName ?? elem.name ?? ""
                if lname == "p" {
                    // Nested paragraph inside a drawing/textbox will be visited independently
                    continue
                }
                if lname == "r" {
                    let rPrKey = runFormattingKey(forRun: elem)
                    visit(elem, currentStyleKey: rPrKey)
                } else if lname == "t" {
                    let str = elem.stringValue ?? ""
                    if let lastIdx = spans.indices.last, spans[lastIdx].styleKey == currentStyleKey {
                        spans[lastIdx].tNodes.append(elem)
                        spans[lastIdx].text += str
                    } else {
                        spans.append(FormattedSpan(styleKey: currentStyleKey, tNodes: [elem], text: str))
                    }
                } else if lname == "tab" || lname == "br" {
                    // Break span continuity across tabs/line breaks so layout elements stay anchored
                    if let lastIdx = spans.indices.last {
                        spans[lastIdx] = FormattedSpan(
                            styleKey: spans[lastIdx].styleKey + "#break",
                            tNodes: spans[lastIdx].tNodes,
                            text: spans[lastIdx].text
                        )
                    }
                } else {
                    visit(elem, currentStyleKey: currentStyleKey)
                }
            }
        }

        visit(pElem, currentStyleKey: "")
        return spans.filter { !$0.tNodes.isEmpty }
    }

    private static func runFormattingKey(forRun rElem: XMLElement) -> String {
        guard let rPr = (rElem.children ?? []).compactMap({ $0 as? XMLElement }).first(where: { ($0.localName ?? $0.name) == "rPr" }) else {
            return "default"
        }
        // Normalize visual properties while ignoring spellcheck/lang/rsid noise
        let ignored: Set<String> = ["lang", "noProof", "rPrChange"]
        let parts = (rPr.children ?? []).compactMap { child -> String? in
            guard let el = child as? XMLElement else { return nil }
            let name = el.localName ?? el.name ?? ""
            if ignored.contains(name) { return nil }
            return el.xmlString
        }
        return parts.isEmpty ? "default" : parts.joined(separator: "|")
    }

    private static func setSpanText(_ span: FormattedSpan, text: String) {
        guard let firstT = span.tNodes.first else { return }
        firstT.stringValue = text
        if firstT.attribute(forName: "xml:space") == nil,
           let attr = XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as? XMLNode {
            firstT.addAttribute(attr)
        }
        for extra in span.tNodes.dropFirst() {
            extra.stringValue = ""
        }
    }

    private static func applyFallbackTranslation(_ translated: String, to paragraph: ParagraphRef) {
        let leadingWS = paragraph.combinedText.prefix(while: { $0 == " " || $0 == "\t" })
        let trailingWS = paragraph.combinedText.reversed().prefix(while: { $0 == " " || $0 == "\t" }).reversed()
        let finalText = String(leadingWS) + translated + String(trailingWS)

        // Pick the longest span as the dominant body style (avoids turning a whole paragraph bold if only a short label was bold)
        let dominantIdx = paragraph.spans.enumerated().max(by: { $0.element.text.count < $1.element.text.count })?.offset ?? 0
        for (idx, span) in paragraph.spans.enumerated() {
            if idx == dominantIdx {
                setSpanText(span, text: finalText)
            } else {
                setSpanText(span, text: "")
            }
        }
    }

    private static func parseTaggedSpans(_ output: String, expectedCount: Int) -> [String]? {
        var results: [String] = []
        results.reserveCapacity(expectedCount)
        for i in 0..<expectedCount {
            let openTag = "<r\(i)>"
            let closeTag = "</r\(i)>"
            guard let openRange = output.range(of: openTag),
                  let closeRange = output.range(of: closeTag, range: openRange.upperBound..<output.endIndex) else {
                return nil
            }
            results.append(String(output[openRange.upperBound..<closeRange.lowerBound]))
        }
        return results
    }

    private static func stripInlineSpanTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"</?r\d+>"#, with: "", options: .regularExpression)
    }

    private static func translateTaggedInlineChunk(
        taggedText: String,
        spanCount: Int,
        targetLanguage: TargetLanguage,
        tone: TranslationTone,
        modelPath: String,
        serverManager: LlamaServerManager,
        onServerStatus: @escaping @Sendable (ServerStatus) -> Void
    ) async throws -> String {
        let activePort = try await serverManager.ensureRunning(modelPath: modelPath, onStatus: onServerStatus)
        guard let url = URL(string: "http://127.0.0.1:\(activePort)/v1/chat/completions") else {
            throw LlamaServerError.requestFailed("Invalid local endpoint URL.")
        }

        let tagList = (0..<spanCount).map { "<r\($0)>...</r\($0)>" }.joined(separator: ", ")
        let systemPrompt = """
        You are an expert document translator. Translate the user's text into \(targetLanguage.rawValue).
        \(tone.promptInstruction)
        The input uses inline formatting tags (\(tagList)) to mark bold, italic, or styled spans inside a paragraph.
        You MUST keep every exact tag \(tagList) in your output wrapping the corresponding translated span, preserving spaces around tags.
        Output ONLY the tagged translated paragraph with no explanations or markdown.
        """

        return try await sendSingleCompletion(url: url, systemPrompt: systemPrompt, userText: taggedText)
    }

    // MARK: - PDF In-Place Visual Layout-Preserving Translation

    private struct PDFLineBox {
        let rect: CGRect
        let text: String
        let fontName: String
        let fontSize: CGFloat
        let isBold: Bool
        let isItalic: Bool
        let textColor: NSColor
    }

    private struct PDFTextBlock {
        var rect: CGRect
        var lines: [PDFLineBox]
        var text: String
        var fontName: String
        var fontSize: CGFloat
        var isBold: Bool
        var isItalic: Bool
        var textColor: NSColor
        var alignment: CTTextAlignment
    }

    private static func translatePDFDocument(
        sourceURL: URL,
        wantDocx: Bool,
        wantPDF: Bool,
        targetLanguage: TargetLanguage,
        tone: TranslationTone,
        modelPath: String,
        serverManager: LlamaServerManager,
        onServerStatus: @escaping @Sendable (ServerStatus) -> Void,
        onProgress: @escaping @Sendable (DocumentProgress) -> Void
    ) async throws -> (outputURLs: [URL], preview: String) {
        guard let pdfDoc = PDFDocument(url: sourceURL) else {
            throw DocumentTranslatorError.unreadableDocument("Unable to open PDF file.")
        }
        let pageCount = pdfDoc.pageCount
        guard pageCount > 0 else {
            throw DocumentTranslatorError.emptyDocument
        }

        onProgress(DocumentProgress(phase: "Analyzing layout of \(pageCount) PDF page(s)…", completedUnits: 0, totalUnits: pageCount, previewText: ""))

        var pageBlocks: [[PDFTextBlock]] = []
        var totalBlocks = 0

        for pageIdx in 0..<pageCount {
            try Task.checkCancellation()
            guard let page = pdfDoc.page(at: pageIdx) else {
                pageBlocks.append([])
                continue
            }

            let cropBox = page.bounds(for: .cropBox)
            var lines = extractStyledLinesFromPDFPage(page, cropBox: cropBox)

            // Scanned PDF fallback via Apple Vision OCR (preserving exact bounding boxes!)
            if lines.isEmpty {
                onProgress(DocumentProgress(
                    phase: "Running Vision OCR on scanned page \(pageIdx + 1) of \(pageCount)…",
                    completedUnits: pageIdx,
                    totalUnits: pageCount,
                    previewText: ""
                ))
                lines = recognizeStyledLinesOnPDFPage(page, cropBox: cropBox)
            }

            let bitmap = renderPDFPageToRGBA(page, cropBox: cropBox)
            let blocks = groupLinesIntoLayoutBlocks(lines, pageWidth: cropBox.width, cropBox: cropBox, bitmap: bitmap)
            pageBlocks.append(blocks)
            totalBlocks += blocks.count
        }

        guard totalBlocks > 0 else {
            throw DocumentTranslatorError.emptyDocument
        }

        // Translate every layout block while tracking progress
        var translatedByPage: [[(block: PDFTextBlock, translated: String)]] = []
        var completed = 0
        var previewLines: [String] = []

        for (pageIdx, blocks) in pageBlocks.enumerated() {
            var pageResults: [(block: PDFTextBlock, translated: String)] = []
            for block in blocks {
                try Task.checkCancellation()
                onProgress(DocumentProgress(
                    phase: "Translating page \(pageIdx + 1)/\(pageCount) · block \(completed + 1)/\(totalBlocks)…",
                    completedUnits: completed,
                    totalUnits: totalBlocks,
                    previewText: previewLines.joined(separator: "\n\n")
                ))

                let out: String
                if containsLetters(block.text) {
                    out = try await translatePDFBlock(
                        text: block.text,
                        isShortCell: block.lines.count == 1 && block.text.count <= 40,
                        targetLanguage: targetLanguage,
                        tone: tone,
                        modelPath: modelPath,
                        serverManager: serverManager,
                        onServerStatus: onServerStatus
                    )
                } else {
                    out = block.text
                }
                pageResults.append((block, out))
                completed += 1
                if previewLines.count < 30 && !out.isEmpty {
                    previewLines.append(out)
                }
            }
            translatedByPage.append(pageResults)
        }

        onProgress(DocumentProgress(
            phase: "Rendering layout-preserved document…",
            completedUnits: totalBlocks,
            totalUnits: totalBlocks,
            previewText: previewLines.joined(separator: "\n\n")
        ))

        var outputs: [URL] = []
        let title = sourceURL.deletingPathExtension().lastPathComponent

        if wantPDF {
            let outPDF = uniqueOutputURL(near: sourceURL, targetLanguage: targetLanguage, ext: "pdf")
            try renderInPlaceTranslatedPDF(
                originalDoc: pdfDoc,
                translatedPages: translatedByPage,
                title: title,
                outputURL: outPDF
            )
            outputs.append(outPDF)
        }

        if wantDocx {
            let outDocx = uniqueOutputURL(near: sourceURL, targetLanguage: targetLanguage, ext: "docx")
            try buildRichDocxFromPDFBlocks(pages: translatedByPage, outputURL: outDocx)
            outputs.append(outDocx)
        }

        return (outputs, previewLines.joined(separator: "\n\n"))
    }

    private static func extractStyledLinesFromPDFPage(_ page: PDFPage, cropBox: CGRect) -> [PDFLineBox] {
        guard let fullSelection = page.selection(for: cropBox) else { return [] }
        let lineSelections = fullSelection.selectionsByLine()
        var results: [PDFLineBox] = []

        for sel in lineSelections {
            guard let rawStr = sel.string else { continue }
            let trimmed = rawStr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let rect = sel.bounds(for: page)
            guard rect.width > 2 && rect.height > 2 else { continue }

            // Extract font name, size, weight, and foreground color from PDFSelection's attributedString
            var fontName = "Helvetica Neue"
            var fontSize = max(7.0, min(rect.height * 0.82, 48.0))
            var isBold = false
            var isItalic = false
            var textColor = NSColor(calibratedWhite: 0.1, alpha: 1.0)

            if let attr = sel.attributedString, attr.length > 0 {
                // Sample the longest run in this line for accurate typography
                var bestLen = 0
                attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, range, _ in
                    if range.length > bestLen {
                        bestLen = range.length
                        if let font = attrs[.font] as? NSFont {
                            fontName = font.familyName ?? font.fontName
                            if font.pointSize > 4 {
                                fontSize = font.pointSize
                            }
                            let traits = NSFontManager.shared.traits(of: font)
                            let lowerName = font.fontName.lowercased()
                            isBold = traits.contains(.boldFontMask) || lowerName.contains("bold") || lowerName.contains("semibold") || lowerName.contains("heavy") || lowerName.contains("black")
                            isItalic = traits.contains(.italicFontMask) || lowerName.contains("italic") || lowerName.contains("oblique")
                        }
                        if let col = attrs[.foregroundColor] as? NSColor {
                            textColor = col
                        }
                    }
                }
            }

            results.append(PDFLineBox(
                rect: rect,
                text: trimmed,
                fontName: fontName,
                fontSize: fontSize,
                isBold: isBold,
                isItalic: isItalic,
                textColor: textColor
            ))
        }

        // Sort top-to-bottom (higher Y first in PDF coords), then left-to-right
        results.sort { a, b in
            if abs(a.rect.midY - b.rect.midY) > min(a.rect.height, b.rect.height) * 0.45 {
                return a.rect.midY > b.rect.midY
            }
            return a.rect.minX < b.rect.minX
        }
        return results
    }

    private static func recognizeStyledLinesOnPDFPage(_ page: PDFPage, cropBox: CGRect) -> [PDFLineBox] {
        guard let cgImage = renderPDFPageToCGImage(page, cropBox: cropBox, scale: 2.0) else { return [] }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        guard let observations = request.results, !observations.isEmpty else { return [] }

        var results: [PDFLineBox] = []
        let heights = observations.map { $0.boundingBox.height * cropBox.height }.sorted()
        let medianLineH = heights.isEmpty ? 12.0 : heights[heights.count / 2]

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let bb = obs.boundingBox
            let rect = CGRect(
                x: cropBox.origin.x + bb.origin.x * cropBox.width,
                y: cropBox.origin.y + bb.origin.y * cropBox.height,
                width: bb.width * cropBox.width,
                height: bb.height * cropBox.height
            )
            // Smooth OCR line height variance: keep body/table lines uniform and reserve large/bold styling for genuine headings (>1.55x median)
            let isLargeHeading = rect.height > medianLineH * 1.55
            let effectiveH: CGFloat = isLargeHeading ? rect.height : min(rect.height, medianLineH * 1.12)
            let estSize = isLargeHeading
                ? max(12.0, min(effectiveH * 0.76, 38.0))
                : max(7.8, min(medianLineH * 0.72, 11.5))
            results.append(PDFLineBox(
                rect: rect,
                text: trimmed,
                fontName: "Helvetica Neue",
                fontSize: estSize,
                isBold: isLargeHeading,
                isItalic: false,
                textColor: NSColor(calibratedWhite: 0.1, alpha: 1.0)
            ))
        }

        results.sort { a, b in
            if abs(a.rect.midY - b.rect.midY) > min(a.rect.height, b.rect.height) * 0.45 {
                return a.rect.midY > b.rect.midY
            }
            return a.rect.minX < b.rect.minX
        }
        return results
    }

    /// Detects whether a horizontal ruling line (solid, gray, or dotted table divider) lies between two vertically adjacent lines.
    private static func hasHorizontalRuleBetween(
        upper: CGRect,
        lower: CGRect,
        cropBox: CGRect,
        bitmap: PageRGBA?
    ) -> Bool {
        guard let bmp = bitmap else { return false }
        let xStart = max(0, min(bmp.width - 1, Int(min(upper.minX, lower.minX) - cropBox.origin.x)))
        let xEnd = max(0, min(bmp.width - 1, Int(max(upper.maxX, lower.maxX) - cropBox.origin.x)))
        let spanW = xEnd - xStart
        guard spanW >= 12 else { return false }

        // Convert PDF Y band [lower.maxY .. upper.minY] to bitmap top-down Y rows
        let yTopPDF = upper.minY
        let yBotPDF = lower.maxY
        guard yTopPDF > yBotPDF + 1.0 else { return false }

        let rowTop = max(0, min(bmp.height - 1, bmp.height - 1 - Int(yTopPDF - cropBox.origin.y)))
        let rowBot = max(0, min(bmp.height - 1, bmp.height - 1 - Int(yBotPDF - cropBox.origin.y)))
        guard rowBot >= rowTop else { return false }

        for row in rowTop...rowBot {
            var darkCount = 0
            for x in xStart...xEnd {
                let idx = (row * bmp.width + x) * 4
                guard idx + 2 < bmp.data.count else { continue }
                let lum = (Int(bmp.data[idx]) + Int(bmp.data[idx + 1]) + Int(bmp.data[idx + 2])) / 3
                if lum < 232 {
                    darkCount += 1
                }
            }
            // Even dotted/faint gray table lines hit >= 32% of pixels across the cell span
            if Double(darkCount) / Double(spanW + 1) >= 0.32 {
                return true
            }
        }
        return false
    }

    /// Scans left/right in the bitmap from a text rect to find the nearest vertical table border line (if any).
    private static func findHorizontalCellBounds(
        for rect: CGRect,
        cropBox: CGRect,
        bitmap: PageRGBA?,
        allBlocks: [PDFTextBlock],
        currentIndex: Int
    ) -> (minX: CGFloat, maxX: CGFloat) {
        // Start with constraints from neighboring text blocks on the same vertical band
        var leftLimit = cropBox.minX + 16.0
        var rightLimit = cropBox.maxX - 16.0

        for (i, other) in allBlocks.enumerated() where i != currentIndex {
            let yOverlap = min(other.rect.maxY, rect.maxY) - max(other.rect.minY, rect.minY)
            guard yOverlap > 0 else { continue }
            if other.rect.maxX <= rect.minX + 2.0 {
                leftLimit = max(leftLimit, other.rect.maxX + 6.0)
            }
            if other.rect.minX >= rect.maxX - 2.0 {
                rightLimit = min(rightLimit, other.rect.minX - 6.0)
            }
        }

        // Also clamp at vertical table border lines in the page bitmap so text never crosses into adjacent columns
        if let bmp = bitmap {
            let yTop = max(0, min(bmp.height - 1, bmp.height - 1 - Int(rect.maxY - cropBox.origin.y)))
            let yBot = max(0, min(bmp.height - 1, bmp.height - 1 - Int(rect.minY - cropBox.origin.y)))
            let rowSpan = max(1, yBot - yTop + 1)
            let scanYTop = max(0, yTop - 4)
            let scanYBot = min(bmp.height - 1, yBot + 4)
            let totalRows = max(1, scanYBot - scanYTop + 1)

            func isVerticalRule(atX px: Int) -> Bool {
                guard px >= 0 && px < bmp.width else { return false }
                var dark = 0
                for row in scanYTop...scanYBot {
                    let idx = (row * bmp.width + px) * 4
                    guard idx + 2 < bmp.data.count else { continue }
                    let lum = (Int(bmp.data[idx]) + Int(bmp.data[idx + 1]) + Int(bmp.data[idx + 2])) / 3
                    if lum < 240 { dark += 1 }
                }
                return Double(dark) / Double(max(rowSpan, totalRows)) >= 0.30
            }

            let startRight = max(0, min(bmp.width - 1, Int(rect.maxX - cropBox.origin.x) + 3))
            let maxRightPx = max(startRight, min(bmp.width - 1, Int(rightLimit - cropBox.origin.x)))
            if startRight < maxRightPx {
                for px in startRight...maxRightPx {
                    if isVerticalRule(atX: px) {
                        rightLimit = min(rightLimit, cropBox.origin.x + CGFloat(px) - 4.0)
                        break
                    }
                }
            }

            let startLeft = max(0, min(bmp.width - 1, Int(rect.minX - cropBox.origin.x) - 3))
            let minLeftPx = min(startLeft, max(0, Int(leftLimit - cropBox.origin.x)))
            if startLeft > minLeftPx {
                for px in stride(from: startLeft, through: minLeftPx, by: -1) {
                    if isVerticalRule(atX: px) {
                        leftLimit = max(leftLimit, cropBox.origin.x + CGFloat(px) + 4.0)
                        break
                    }
                }
            }
        }

        // Never shrink smaller than the original text rect itself
        let finalMinX = min(rect.minX, leftLimit)
        let finalMaxX = max(rect.maxX, rightLimit)
        return (finalMinX, finalMaxX)
    }

    /// Groups visually adjacent lines belonging to the same paragraph/column/table cell without crossing table lines,
    /// paragraph gaps, or neighboring columns.
    private static func groupLinesIntoLayoutBlocks(
        _ lines: [PDFLineBox],
        pageWidth: CGFloat,
        cropBox: CGRect,
        bitmap: PageRGBA?
    ) -> [PDFTextBlock] {
        guard !lines.isEmpty else { return [] }
        var blocks: [PDFTextBlock] = []
        var lineAssignedBlock = [Int](repeating: -1, count: lines.count)

        for (lineIdx, line) in lines.enumerated() {
            var mergedIndex: Int?

            for i in stride(from: blocks.count - 1, through: max(0, blocks.count - 8), by: -1) {
                let candidate = blocks[i]
                guard let lastLine = candidate.lines.last else { continue }

                // Must be directly below the previous line with tight within-paragraph leading (not a paragraph gap)
                let verticalGap = lastLine.rect.minY - line.rect.maxY
                let refHeight = max(lastLine.rect.height, line.rect.height)
                guard verticalGap >= -refHeight * 0.25 && verticalGap <= refHeight * 0.58 else { continue }

                // Font size & weight must be compatible (keep headings separate from body!)
                guard abs(lastLine.fontSize - line.fontSize) <= 1.8 && lastLine.isBold == line.isBold else { continue }

                // Horizontal alignment: left-aligned (within 18pt) or centered together, with X overlap
                let leftAligned = abs(lastLine.rect.minX - line.rect.minX) <= 18.0
                let centerAligned = abs(lastLine.rect.midX - line.rect.midX) <= 14.0
                let xOverlap = min(lastLine.rect.maxX, line.rect.maxX) - max(lastLine.rect.minX, line.rect.minX)
                guard (leftAligned || centerAligned) && xOverlap > 0 else { continue }

                // Do NOT merge if there is a horizontal table border / ruling line between them!
                if hasHorizontalRuleBetween(upper: lastLine.rect, lower: line.rect, cropBox: cropBox, bitmap: bitmap) {
                    continue
                }

                // Do NOT merge if the previous line clearly ended a paragraph (short line ending with period/colon/semicolon)
                let blockMaxW = candidate.rect.width
                let lastWasShortParagraphEnd = (lastLine.rect.width < blockMaxW * 0.78) &&
                    (lastLine.text.hasSuffix(".") || lastLine.text.hasSuffix(":") || lastLine.text.hasSuffix(";") || lastLine.text.hasSuffix("?"))
                if lastWasShortParagraphEnd { continue }

                // Do NOT merge new list items, numbered clauses, or table row labels
                let startsNewItem = line.text.hasPrefix("•") || line.text.hasPrefix("- ") ||
                    line.text.range(of: #"^(\([a-z0-9]+\)|[A-Z]\.\s|\d+[\.\)]\s|Point\s+\d+|Extension\s+\d+|Article\s+\d+|Section\s+\d+)"#, options: [.regularExpression, .caseInsensitive]) != nil
                if startsNewItem { continue }

                // Do NOT merge if the expanded union rect would overlap or swallow ANY other line on the page!
                let proposedUnion = candidate.rect.union(line.rect)
                var collidesWithOther = false
                for (otherIdx, otherLine) in lines.enumerated() where otherIdx != lineIdx && lineAssignedBlock[otherIdx] != i {
                    if proposedUnion.intersects(otherLine.rect.insetBy(dx: 1.0, dy: 1.0)) {
                        collidesWithOther = true
                        break
                    }
                }
                if collidesWithOther { continue }

                if candidate.text.count + line.text.count > 1200 { continue }

                mergedIndex = i
                break
            }

            if let idx = mergedIndex {
                blocks[idx].lines.append(line)
                blocks[idx].rect = blocks[idx].rect.union(line.rect)
                lineAssignedBlock[lineIdx] = idx
                if blocks[idx].text.hasSuffix("-") && !blocks[idx].text.hasSuffix(" -") {
                    blocks[idx].text = String(blocks[idx].text.dropLast()) + line.text
                } else {
                    blocks[idx].text += " " + line.text
                }
            } else {
                lineAssignedBlock[lineIdx] = blocks.count
                blocks.append(PDFTextBlock(
                    rect: line.rect,
                    lines: [line],
                    text: line.text,
                    fontName: line.fontName,
                    fontSize: line.fontSize,
                    isBold: line.isBold,
                    isItalic: line.isItalic,
                    textColor: line.textColor,
                    alignment: .left
                ))
            }
        }

        // Infer alignment for each block (centered vs right vs left)
        for i in blocks.indices {
            let b = blocks[i]
            if b.lines.count >= 2 {
                let leftSpread = (b.lines.map(\.rect.minX).max() ?? 0) - (b.lines.map(\.rect.minX).min() ?? 0)
                let centerSpread = (b.lines.map(\.rect.midX).max() ?? 0) - (b.lines.map(\.rect.midX).min() ?? 0)
                let rightSpread = (b.lines.map(\.rect.maxX).max() ?? 0) - (b.lines.map(\.rect.maxX).min() ?? 0)
                if centerSpread < leftSpread && centerSpread < 10 {
                    blocks[i].alignment = .center
                } else if rightSpread < leftSpread && rightSpread < 10 {
                    blocks[i].alignment = .right
                }
            } else if abs(b.rect.midX - pageWidth / 2.0) < 18.0 && b.rect.width < pageWidth * 0.65 {
                blocks[i].alignment = .center
            }
        }

        return blocks
    }

    /// Checks whether a block actually changed in translation (leaves logos, numbers, and identical brand names untouched!).
    private static func needsVisualReplacement(original: String, translated: String) -> Bool {
        let a = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else { return false }
        if a.caseInsensitiveCompare(b) == .orderedSame { return false }
        let normA = a.lowercased().filter { $0.isLetter || $0.isNumber }
        let normB = b.lowercased().filter { $0.isLetter || $0.isNumber }
        return normA != normB
    }

    /// Renders a layout-preserved translated PDF by drawing each original page intact, masking ONLY blocks whose text
    /// actually changed, and typesetting translated English text cleanly inside strict cell/column boundaries!
    private static func renderInPlaceTranslatedPDF(
        originalDoc: PDFDocument,
        translatedPages: [[(block: PDFTextBlock, translated: String)]],
        title: String,
        outputURL: URL
    ) throws {
        guard let firstPage = originalDoc.page(at: 0) else {
            throw DocumentTranslatorError.emptyDocument
        }
        var defaultBox = firstPage.bounds(for: .cropBox)
        defaultBox.origin = .zero

        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, [
            kCGPDFContextTitle as String: "\(title) (English)",
            kCGPDFContextCreator as String: "GemmaTranslate"
        ] as CFDictionary) else {
            throw DocumentTranslatorError.toolFailed("Could not create PDF context at \(outputURL.path).")
        }

        for pageIdx in 0..<originalDoc.pageCount {
            guard let page = originalDoc.page(at: pageIdx) else { continue }
            let cropBox = page.bounds(for: .cropBox)
            var pageMediaBox = CGRect(origin: .zero, size: cropBox.size)
            let pageInfo: [CFString: Any] = [
                kCGPDFContextMediaBox: Data(bytes: &pageMediaBox, count: MemoryLayout<CGRect>.size)
            ]
            ctx.beginPDFPage(pageInfo as CFDictionary)
            ctx.saveGState()

            ctx.translateBy(x: -cropBox.origin.x, y: -cropBox.origin.y)

            // 1. Draw the EXACT original PDF page (logos, images, table grids, shaded boxes, signatures!)
            page.draw(with: .cropBox, to: ctx)

            let items = pageIdx < translatedPages.count ? translatedPages[pageIdx] : []
            if !items.isEmpty {
                let bitmap = renderPDFPageToRGBA(page, cropBox: cropBox)
                let allBlocks = items.map(\.block)

                // 2. Mask ONLY original text regions whose text actually changed (leaves logos & numbers untouched!)
                for (block, translated) in items {
                    guard needsVisualReplacement(original: block.text, translated: translated) else { continue }
                    let bgColor = sampleBackgroundColor(around: block.rect, cropBox: cropBox, bitmap: bitmap)
                    ctx.setFillColor(bgColor.cgColor)
                    for line in block.lines {
                        let padRect = line.rect.insetBy(dx: -1.2, dy: -1.0).intersection(cropBox)
                        ctx.fill(padRect)
                    }
                    if block.lines.count > 1 {
                        let innerRect = block.rect.insetBy(dx: -0.5, dy: -0.5).intersection(cropBox)
                        ctx.fill(innerRect)
                    }
                }

                // 3. Draw translated English text strictly inside its cell/column boundaries with anti-wrap & auto-fit sizing!
                for (idx, item) in items.enumerated() {
                    let block = item.block
                    let translated = item.translated
                    guard needsVisualReplacement(original: block.text, translated: translated) else { continue }

                    // Find safe horizontal cell bounds (never crossing vertical table rules or adjacent columns)
                    let cellX = findHorizontalCellBounds(
                        for: block.rect,
                        cropBox: cropBox,
                        bitmap: bitmap,
                        allBlocks: allBlocks,
                        currentIndex: idx
                    )

                    // For single-line cells/labels, allow modest horizontal expansion into empty cell space (capped at +48pt)
                    // so words like "None" / "Extended" / "Page 1 of 36" never break mid-word.
                    // For multi-line paragraphs, NEVER expand past the paragraph's original right margin!
                    let drawMinX: CGFloat
                    let drawMaxX: CGFloat
                    if block.lines.count == 1 {
                        if block.alignment == .center {
                            let availHalf = min(block.rect.midX - cellX.minX, cellX.maxX - block.rect.midX)
                            let cappedHalf = min(max(block.rect.width / 2.0, availHalf), block.rect.width / 2.0 + 36.0)
                            drawMinX = max(cellX.minX, block.rect.midX - cappedHalf)
                            drawMaxX = min(cellX.maxX, block.rect.midX + cappedHalf)
                        } else if block.alignment == .right {
                            drawMinX = max(cellX.minX, block.rect.minX - 48.0)
                            drawMaxX = min(cellX.maxX, block.rect.maxX + 2.0)
                        } else {
                            drawMinX = max(cellX.minX, block.rect.minX - 1.0)
                            drawMaxX = min(cellX.maxX, block.rect.maxX + 48.0)
                        }
                    } else {
                        drawMinX = max(cellX.minX, block.rect.minX - 1.0)
                        drawMaxX = min(cellX.maxX, block.rect.maxX + 3.0)
                    }

                    // Compute strict vertical floor (never cross ANY block below or overlapping below!)
                    var minYFloor = items.enumerated()
                        .filter { $0.offset != idx && $0.element.block.rect.midY < block.rect.midY }
                        .filter { min($0.element.block.rect.maxX, drawMaxX) > max($0.element.block.rect.minX, drawMinX) }
                        .map { $0.element.block.rect.maxY + 2.0 }
                        .max() ?? (cropBox.minY + 12.0)

                    // Also stop at any horizontal table line below this block!
                    if let bmp = bitmap {
                        let startRow = max(0, min(bmp.height - 1, bmp.height - 1 - Int(block.rect.minY - cropBox.origin.y) + 2))
                        let maxRow = min(bmp.height - 1, bmp.height - 1 - Int(minYFloor - cropBox.origin.y))
                        let x0 = max(0, min(bmp.width - 1, Int(drawMinX - cropBox.origin.x)))
                        let x1 = max(x0, min(bmp.width - 1, Int(drawMaxX - cropBox.origin.x)))
                        let wSpan = max(1, x1 - x0 + 1)
                        if startRow < maxRow {
                            for row in startRow...maxRow {
                                var dark = 0
                                for x in x0...x1 {
                                    let pIdx = (row * bmp.width + x) * 4
                                    guard pIdx + 2 < bmp.data.count else { continue }
                                    let lum = (Int(bmp.data[pIdx]) + Int(bmp.data[pIdx + 1]) + Int(bmp.data[pIdx + 2])) / 3
                                    if lum < 232 { dark += 1 }
                                }
                                if Double(dark) / Double(wSpan) >= 0.32 {
                                    let rulePDFY = cropBox.origin.y + CGFloat(bmp.height - 1 - row)
                                    minYFloor = max(minYFloor, rulePDFY + 2.5)
                                    break
                                }
                            }
                        }
                    }

                    let clampedMinY = min(block.rect.maxY - 8.0, max(block.rect.minY - 1.0, minYFloor))
                    let preferredRect = CGRect(
                        x: drawMinX,
                        y: clampedMinY,
                        width: max(18.0, drawMaxX - drawMinX),
                        height: max(8.0, (block.rect.maxY + 1.0) - clampedMinY)
                    ).intersection(cropBox)

                    let extraDown = max(0, min(10.0, preferredRect.minY - minYFloor))
                    let expandedRect = CGRect(
                        x: preferredRect.minX,
                        y: preferredRect.minY - extraDown,
                        width: preferredRect.width,
                        height: preferredRect.height + extraDown
                    ).intersection(cropBox)

                    drawFittedText(
                        translated,
                        in: expandedRect,
                        preferredRect: preferredRect,
                        block: block,
                        context: ctx
                    )
                }
            }

            ctx.restoreGState()
            ctx.endPDFPage()
        }

        ctx.closePDF()
    }

    private static func drawFittedText(
        _ text: String,
        in maxRect: CGRect,
        preferredRect: CGRect,
        block: PDFTextBlock,
        context: CGContext
    ) {
        let baseSize = max(7.0, block.fontSize)
        let minSize = max(5.5, baseSize * 0.52)
        let longestWord = text.split(whereSeparator: { $0.isWhitespace }).map(String.init).max(by: { $0.count < $1.count }) ?? text

        func makeAttributed(size: CGFloat, lineHeightMultiple: CGFloat) -> NSAttributedString {
            let font = resolveMatchingFont(name: block.fontName, size: size, isBold: block.isBold, isItalic: block.isItalic)
            let pStyle = NSMutableParagraphStyle()
            pStyle.lineHeightMultiple = lineHeightMultiple
            pStyle.lineBreakMode = .byWordWrapping
            switch block.alignment {
            case .center: pStyle.alignment = .center
            case .right: pStyle.alignment = .right
            default: pStyle.alignment = .left
            }
            return NSAttributedString(string: text, attributes: [
                .font: font,
                .foregroundColor: block.textColor,
                .paragraphStyle: pStyle
            ])
        }

        func wordFitsWidth(_ word: String, font: NSFont, width: CGFloat) -> Bool {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [.font: font]))
            let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            return w <= width + 0.5
        }

        var chosenAttr = makeAttributed(size: baseSize, lineHeightMultiple: 1.05)
        var chosenRect = preferredRect

        let candidateSizes: [(CGFloat, CGFloat, CGRect)] = {
            var list: [(CGFloat, CGFloat, CGRect)] = [
                (baseSize, 1.05, preferredRect),
                (baseSize, 1.00, maxRect)
            ]
            var s = baseSize - 0.5
            while s >= minSize {
                list.append((s, 0.98, maxRect))
                s -= 0.5
            }
            list.append((minSize, 0.92, maxRect))
            return list
        }()

        for (sz, lhm, targetRect) in candidateSizes {
            let font = resolveMatchingFont(name: block.fontName, size: sz, isBold: block.isBold, isItalic: block.isItalic)
            // Prevent ugly mid-word breaks (like "nothin / gness") by ensuring the longest word fits!
            if !wordFitsWidth(longestWord, font: font, width: targetRect.width) && sz > minSize {
                continue
            }

            let attr = makeAttributed(size: sz, lineHeightMultiple: lhm)
            let setter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
            var fitRange = CFRange(location: 0, length: 0)
            let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                setter,
                CFRange(location: 0, length: attr.length),
                nil,
                CGSize(width: targetRect.width, height: targetRect.height),
                &fitRange
            )
            chosenAttr = attr
            chosenRect = targetRect
            if fitRange.length >= attr.length && suggested.height <= targetRect.height + 1.0 {
                break
            }
        }

        let framesetter = CTFramesetterCreateWithAttributedString(chosenAttr as CFAttributedString)
        let path = CGPath(rect: chosenRect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        context.saveGState()
        CTFrameDraw(frame, context)
        context.restoreGState()
    }

    private static func resolveMatchingFont(name: String, size: CGFloat, isBold: Bool, isItalic: Bool) -> NSFont {
        let lower = name.lowercased()
        let baseFamily: String
        if lower.contains("times") || lower.contains("georgia") || lower.contains("garamond") || lower.contains("serif") || lower.contains("cambria") || lower.contains("palatino") {
            baseFamily = "Times New Roman"
        } else if lower.contains("courier") || lower.contains("mono") || lower.contains("menlo") || lower.contains("consolas") {
            baseFamily = "Menlo"
        } else {
            baseFamily = "Helvetica Neue"
        }

        var traits: NSFontTraitMask = []
        if isBold { traits.insert(.boldFontMask) }
        if isItalic { traits.insert(.italicFontMask) }

        if let matched = NSFontManager.shared.font(withFamily: baseFamily, traits: traits, weight: isBold ? 9 : 5, size: size) {
            return matched
        }
        return isBold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
    }

    // MARK: - Background Color Sampling for Seamless PDF Text Replacement

    private struct PageRGBA {
        let data: [UInt8]
        let width: Int
        let height: Int
    }

    private static func renderPDFPageToCGImage(_ page: PDFPage, cropBox: CGRect, scale: CGFloat) -> CGImage? {
        let width = max(1, Int(cropBox.width * scale))
        let height = max(1, Int(cropBox.height * scale))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -cropBox.origin.x, y: -cropBox.origin.y)
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
    }

    private static func renderPDFPageToRGBA(_ page: PDFPage, cropBox: CGRect) -> PageRGBA? {
        let width = max(1, Int(cropBox.width))
        let height = max(1, Int(cropBox.height))
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ok = pixels.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let ptr = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: ptr,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.translateBy(x: -cropBox.origin.x, y: -cropBox.origin.y)
            page.draw(with: .cropBox, to: ctx)
            return true
        }
        return ok ? PageRGBA(data: pixels, width: width, height: height) : nil
    }

    /// Samples border pixels just outside a text block to match white, gray, or colored table/header backgrounds.
    private static func sampleBackgroundColor(around rect: CGRect, cropBox: CGRect, bitmap: PageRGBA?) -> NSColor {
        guard let bmp = bitmap else { return .white }
        let x0 = max(0, min(bmp.width - 1, Int(rect.minX - cropBox.origin.x) - 2))
        let x1 = max(0, min(bmp.width - 1, Int(rect.maxX - cropBox.origin.x) + 2))
        // Note: CGContext bitmap row 0 is TOP of page (y = cropBox.maxY)
        let yTop = max(0, min(bmp.height - 1, bmp.height - 1 - Int(rect.maxY - cropBox.origin.y) - 2))
        let yBot = max(0, min(bmp.height - 1, bmp.height - 1 - Int(rect.minY - cropBox.origin.y) + 2))

        var rs: [UInt8] = []
        var gs: [UInt8] = []
        var bs: [UInt8] = []

        func sample(_ x: Int, _ y: Int) {
            let idx = (y * bmp.width + x) * 4
            guard idx >= 0 && idx + 2 < bmp.data.count else { return }
            rs.append(bmp.data[idx])
            gs.append(bmp.data[idx + 1])
            bs.append(bmp.data[idx + 2])
        }

        let stepX = max(1, (x1 - x0) / 8)
        var x = x0
        while x <= x1 {
            sample(x, yTop)
            sample(x, yBot)
            x += stepX
        }
        let stepY = max(1, (yBot - yTop) / 4)
        var y = yTop
        while y <= yBot {
            sample(x0, y)
            sample(x1, y)
            y += stepY
        }

        guard !rs.isEmpty else { return .white }
        rs.sort(); gs.sort(); bs.sort()
        // Use 85th percentile to ignore dark ink or dotted table border lines near the text box
        let p85 = min(rs.count - 1, Int(Double(rs.count) * 0.85))
        let r = rs[p85], g = gs[p85], b = bs[p85]
        // Snap near-white scanned paper cleanly to pure white so no gray smudge rectangles appear
        let spread = max(r, max(g, b)) - min(r, min(g, b))
        if r >= 234 && g >= 234 && b >= 234 && spread <= 10 {
            return .white
        }
        return NSColor(
            calibratedRed: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: 1.0
        )
    }

    // MARK: - Rich DOCX -> PDF Renderer (Preserves Fonts, Bold, Italic, Colors from Translated DOCX)

    private static func renderAttributedDocxToPDF(docxURL: URL, title: String, outputURL: URL) throws {
        let attr: NSAttributedString
        if let loaded = try? NSAttributedString(
            url: docxURL,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil
        ), loaded.length > 0 {
            attr = loaded
        } else {
            throw DocumentTranslatorError.toolFailed("Could not load formatted Word document for PDF export.")
        }

        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(outputURL as CFURL, mediaBox: &mediaBox, [
            kCGPDFContextTitle as String: "\(title) (English)",
            kCGPDFContextCreator as String: "GemmaTranslate"
        ] as CFDictionary) else {
            throw DocumentTranslatorError.toolFailed("Could not create PDF context.")
        }

        let contentRect = CGRect(x: 54, y: 54, width: mediaBox.width - 108, height: mediaBox.height - 108)
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        var charIndex = 0
        while charIndex < attr.length {
            ctx.beginPDFPage(nil)
            let path = CGPath(rect: contentRect, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: charIndex, length: 0), path, nil)
            CTFrameDraw(frame, ctx)
            let visible = CTFrameGetVisibleStringRange(frame)
            ctx.endPDFPage()
            if visible.length == 0 { break }
            charIndex += visible.length
        }
        ctx.closePDF()
    }

    // MARK: - Rich PDF -> DOCX Builder (Preserves Bold, Italic, Font Sizes, Colors & Page Breaks)

    private static func buildRichDocxFromPDFBlocks(
        pages: [[(block: PDFTextBlock, translated: String)]],
        outputURL: URL
    ) throws {
        var bodyXML = ""
        for (pageIdx, items) in pages.enumerated() {
            if pageIdx > 0 {
                bodyXML += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>\n"
            }
            for (block, translated) in items {
                let escaped = xmlEscape(translated)
                let halfPts = max(14, min(72, Int((block.fontSize * 2.0).rounded())))
                let boldTag = block.isBold ? "<w:b/>" : ""
                let italicTag = block.isItalic ? "<w:i/>" : ""
                let alignTag: String = {
                    switch block.alignment {
                    case .center: return "<w:jc w:val=\"center\"/>"
                    case .right: return "<w:jc w:val=\"right\"/>"
                    default: return ""
                    }
                }()
                let colorHex = hexRGB(block.textColor)
                let colorTag = colorHex != "000000" ? "<w:color w:val=\"\(colorHex)\"/>" : ""
                bodyXML += """
                <w:p><w:pPr>\(alignTag)<w:spacing w:after="140"/></w:pPr><w:r><w:rPr>\(boldTag)\(italicTag)\(colorTag)<w:sz w:val="\(halfPts)"/><w:szCs w:val="\(halfPts)"/></w:rPr><w:t xml:space="preserve">\(escaped)</w:t></w:r></w:p>\n
                """
            }
        }
        try writeSimpleDocxPackage(bodyXML: bodyXML, outputURL: outputURL)
    }

    // MARK: - Plain Text / RTF

    private static func translatePlainOrRTFDocument(
        sourceURL: URL,
        wantDocx: Bool,
        wantPDF: Bool,
        targetLanguage: TargetLanguage,
        tone: TranslationTone,
        modelPath: String,
        serverManager: LlamaServerManager,
        onServerStatus: @escaping @Sendable (ServerStatus) -> Void,
        onProgress: @escaping @Sendable (DocumentProgress) -> Void
    ) async throws -> (outputURLs: [URL], preview: String) {
        let rawText: String
        if sourceURL.pathExtension.lowercased() == "rtf" {
            let data = try Data(contentsOf: sourceURL)
            if let attr = NSAttributedString(rtf: data, documentAttributes: nil) {
                rawText = attr.string
            } else {
                throw DocumentTranslatorError.unreadableDocument("Unable to decode RTF document.")
            }
        } else {
            rawText = try String(contentsOf: sourceURL, encoding: .utf8)
        }

        let paras = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !paras.isEmpty else { throw DocumentTranslatorError.emptyDocument }

        var translated: [String] = []
        for (i, para) in paras.enumerated() {
            try Task.checkCancellation()
            onProgress(DocumentProgress(
                phase: "Translating paragraph \(i + 1) of \(paras.count)…",
                completedUnits: i,
                totalUnits: paras.count,
                previewText: translated.prefix(30).joined(separator: "\n\n")
            ))
            let t = containsLetters(para)
                ? try await translateChunk(
                    text: para,
                    targetLanguage: targetLanguage,
                    tone: tone,
                    modelPath: modelPath,
                    serverManager: serverManager,
                    onServerStatus: onServerStatus
                )
                : para
            translated.append(t)
        }

        var outputs: [URL] = []
        let title = sourceURL.deletingPathExtension().lastPathComponent
        let bodyXML = translated.map { "<w:p><w:r><w:t xml:space=\"preserve\">\(xmlEscape($0))</w:t></w:r></w:p>\n" }.joined()
        let fm = FileManager.default
        let tempDocx = fm.temporaryDirectory.appendingPathComponent("GemmaPlain-\(UUID().uuidString).docx")
        defer { try? fm.removeItem(at: tempDocx) }
        try writeSimpleDocxPackage(bodyXML: bodyXML, outputURL: tempDocx)

        if wantDocx {
            let outDocx = uniqueOutputURL(near: sourceURL, targetLanguage: targetLanguage, ext: "docx")
            try fm.copyItem(at: tempDocx, to: outDocx)
            outputs.append(outDocx)
        }
        if wantPDF {
            let outPDF = uniqueOutputURL(near: sourceURL, targetLanguage: targetLanguage, ext: "pdf")
            try renderAttributedDocxToPDF(docxURL: tempDocx, title: title, outputURL: outPDF)
            outputs.append(outPDF)
        }
        return (outputs, translated.prefix(30).joined(separator: "\n\n"))
    }

    // MARK: - Core Gemma 4 Chunk Translator

    private static func translatePDFBlock(
        text: String,
        isShortCell: Bool,
        targetLanguage: TargetLanguage,
        tone: TranslationTone,
        modelPath: String,
        serverManager: LlamaServerManager,
        onServerStatus: @escaping @Sendable (ServerStatus) -> Void
    ) async throws -> String {
        let activePort = try await serverManager.ensureRunning(modelPath: modelPath, onStatus: onServerStatus)
        guard let url = URL(string: "http://127.0.0.1:\(activePort)/v1/chat/completions") else {
            throw LlamaServerError.requestFailed("Invalid local endpoint URL.")
        }
        let cellGuidance = isShortCell
            ? "This is a short table cell, label, or heading—use standard, concise business/legal terminology (e.g., 'néant' -> 'None', 'Couvertes' -> 'Covered', 'Etendues' -> 'Extended') that fits neatly in compact space. Keep brand names, company names, addresses, dates, and policy/ID numbers unchanged."
            : "Preserve legal/business terminology, proper names, addresses, dates, currency amounts, and numbers accurately while keeping length concise so it fits the original layout cleanly."
        let systemPrompt = """
        You are an expert legal and business document translator like DeepL. Translate the user's text accurately into \(targetLanguage.rawValue).
        \(tone.promptInstruction)
        \(cellGuidance)
        Output ONLY the translated text with no explanations, quotes, or commentary.
        """
        return try await sendSingleCompletion(url: url, systemPrompt: systemPrompt, userText: text)
    }

    private static func translateChunk(
        text: String,
        targetLanguage: TargetLanguage,
        tone: TranslationTone,
        modelPath: String,
        serverManager: LlamaServerManager,
        onServerStatus: @escaping @Sendable (ServerStatus) -> Void
    ) async throws -> String {
        let activePort = try await serverManager.ensureRunning(modelPath: modelPath, onStatus: onServerStatus)
        guard let url = URL(string: "http://127.0.0.1:\(activePort)/v1/chat/completions") else {
            throw LlamaServerError.requestFailed("Invalid local endpoint URL.")
        }
        let systemPrompt = """
        You are an expert translator like DeepL. Translate the user's text accurately into \(targetLanguage.rawValue).
        \(tone.promptInstruction)
        Preserve numbers, dates, legal/technical terminology, URLs, and proper names accurately.
        Output ONLY the translated text with no explanations, quotes, or commentary.
        """
        return try await sendSingleCompletion(url: url, systemPrompt: systemPrompt, userText: text)
    }

    private static func sendSingleCompletion(url: URL, systemPrompt: String, userText: String) async throws -> String {
        let payload: [String: Any] = [
            "model": "gemma-4",
            "stream": false,
            "temperature": 0.1,
            "top_p": 0.9,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userText]
            ]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 180
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw LlamaServerError.requestFailed("HTTP \(code)")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first,
              let msg = first["message"] as? [String: Any],
              let content = msg["content"] as? String else {
            throw LlamaServerError.requestFailed("Unexpected JSON response from local model.")
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - OOXML & Shell Helpers

    private static func writeSimpleDocxPackage(bodyXML: String, outputURL: URL) throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GemmaTranslateDocxGen-\(UUID().uuidString)", isDirectory: true)
        let relsDir = workDir.appendingPathComponent("_rels", isDirectory: true)
        let wordDir = workDir.appendingPathComponent("word", isDirectory: true)
        let wordRelsDir = wordDir.appendingPathComponent("_rels", isDirectory: true)
        try fm.createDirectory(at: relsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: wordRelsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        </Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        let wordRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """
        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:docDefaults>
            <w:rPrDefault>
              <w:rPr>
                <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/>
                <w:sz w:val="22"/>
                <w:szCs w:val="22"/>
              </w:rPr>
            </w:rPrDefault>
            <w:pPrDefault>
              <w:pPr>
                <w:spacing w:after="140" w:line="264" w:lineRule="auto"/>
              </w:pPr>
            </w:pPrDefault>
          </w:docDefaults>
        </w:styles>
        """
        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            \(bodyXML)
            <w:sectPr>
              <w:pgSz w:w="12240" w:h="15840"/>
              <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/>
            </w:sectPr>
          </w:body>
        </w:document>
        """

        try contentTypes.write(to: workDir.appendingPathComponent("[Content_Types].xml"), atomically: true, encoding: .utf8)
        try rootRels.write(to: relsDir.appendingPathComponent(".rels"), atomically: true, encoding: .utf8)
        try wordRels.write(to: wordRelsDir.appendingPathComponent("document.xml.rels"), atomically: true, encoding: .utf8)
        try stylesXML.write(to: wordDir.appendingPathComponent("styles.xml"), atomically: true, encoding: .utf8)
        try documentXML.write(to: wordDir.appendingPathComponent("document.xml"), atomically: true, encoding: .utf8)

        try zipDirectoryContents(workDir, to: outputURL)
    }

    private static func zipDirectoryContents(_ dir: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = dir
        proc.arguments = ["-r", "-q", destination.path, "."]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8) ?? "zip exited with \(proc.terminationStatus)"
            throw DocumentTranslatorError.toolFailed(errMsg)
        }
    }

    private static func runProcess(_ executable: String, args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8) ?? "Process exited with \(proc.terminationStatus)"
            throw DocumentTranslatorError.toolFailed(errMsg)
        }
    }

    private static func uniqueOutputURL(near sourceURL: URL, targetLanguage: TargetLanguage, ext: String) -> URL {
        let dir = sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let langTag = targetLanguage.rawValue
        let fm = FileManager.default

        var candidate = dir.appendingPathComponent("\(stem) (\(langTag)).\(ext)")
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem) (\(langTag) \(counter)).\(ext)")
            counter += 1
        }
        return candidate
    }

    private static func containsLetters(_ text: String) -> Bool {
        text.rangeOfCharacter(from: .letters) != nil
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func hexRGB(_ color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "000000" }
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}
