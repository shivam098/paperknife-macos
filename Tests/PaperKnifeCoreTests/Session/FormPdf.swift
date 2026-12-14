@testable import PaperKnifeCore

/// A form XObject of a `FormPdf` document.
struct FormXObject {
    /// What it draws.
    let content: String

    /// More entries of its dictionary, such as /Matrix or /Group.
    let entries: String

    /// Its /Resources; by default the font /F1 and, by name, the forms after it.
    let resources: String?

    /// Its bounding box, which clips what it draws.
    let bBox: String

    init(_ content: String, _ entries: String = "", resources: String? = nil, bBox: String = "0 0 612 792") {
        self.content = content
        self.entries = entries
        self.resources = resources
        self.bBox = bBox
    }
}

/// Hand-written PDFs (Latin-1) that draw text in form XObjects, as PDFs printed to a new PDF do:
/// some programs put each whole page in one. Pages name the forms /Fm1, /Fm2 and so on, in the
/// order given, and have the fonts /F1, Helvetica, and /F2, Helvetica-Bold. Fonts that aren't
/// embedded are drawn with whatever font each system substitutes; Helvetica's substitutes are close
/// enough everywhere for the conformance corpus, while Android draws Courier with taller letters.
enum FormPdf {
    /// A page as PDFium writes one it puts in a form XObject: an empty text object, then the form.
    static let printedPage = "q BT 36 806.4 Td ET Q q 1 0 0 1 0 0 cm /Fm1 Do Q\n"

    /// The form of `printedPage`: `RawPdf.baseContent`, and a red box its bounding box cuts in half.
    static let printedForm = FormXObject(RawPdf.baseContent + "0.86 0.16 0.16 rg 300 300 200 100 re f\n", bBox: "0 0 400 792")

    static func singlePage(_ content: String, _ forms: FormXObject...) throws -> PdfSnapshot { try build([content], forms) }

    static func singlePage(_ content: String, _ forms: [FormXObject]) throws -> PdfSnapshot { try build([content], forms) }

    static func build(_ pages: [String], _ forms: FormXObject...) throws -> PdfSnapshot { try build(pages, forms) }

    static func build(_ pages: [String], _ forms: [FormXObject]) throws -> PdfSnapshot {
        // Objects 1 to 4 are the catalog, the page tree and the fonts; the forms follow, then the pages.
        let firstForm = 5
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>",
        ]

        func names(_ first: Int) -> String { (first..<forms.count).map { "/Fm\($0 + 1) \(firstForm + $0) 0 R" }.joined(separator: " ") }
        for i in 0..<forms.count {
            let form = forms[i]
            let resources = form.resources ?? "<< /Font << /F1 3 0 R >> /XObject << \(names(i + 1)) >> >>"
            objects.append(
                "<< /Type /XObject /Subtype /Form /BBox [\(form.bBox)] \(form.entries) /Resources \(resources) "
                    + "/Length \(Latin1.bytes(form.content).count) >>\nstream\n\(form.content)\nendstream")
        }

        var kids: [Int] = []
        for content in pages {
            kids.append(objects.count + 1)
            objects.append(
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents \(objects.count + 2) 0 R "
                    + "/Resources << /Font << /F1 3 0 R /F2 4 0 R >> /XObject << \(names(0)) >> >> >>")
            objects.append(RawPdf.stream(content))
        }

        objects[1] = "<< /Type /Pages /Kids [\(kids.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(kids.count) >>"
        return try PdfSnapshot.fromBytes(RawPdf.writeWithTable(objects))
    }
}
