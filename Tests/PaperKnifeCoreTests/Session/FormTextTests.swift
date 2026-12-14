import Foundation
import XCTest
@testable import PaperKnifeCore

/// Text drawn by form XObjects, as in PDFs printed to a new PDF, some of which put each whole page
/// in one: PaperKnife reads it, and edits it by moving the form's content onto the page first
/// (FormTextTests.cs).
final class FormTextTests: XCTestCase {
    /// A page that draws `scaledForm` at half size.
    static let scaledPage = "q 0.5 0 0 0.5 100 50 cm /Fm1 Do Q\n"

    /// The text of `scaledForm` as the page draws it: 12 points at (146, 415).
    static let sameTextOnThePage = "BT /F1 12 Tf 146 415 Td (Hello World) Tj ET\n"

    /// The page text of `testReplaceText_OnThePagesOwnText_LeavesItsFormXObjectsAlone`, before a printed form.
    static let pageTextThenForm = "BT /F1 12 Tf 72 760 Td (Page text) Tj ET /Fm1 Do\n"

    /// A page that draws the `twoFormsOnOneLine`.
    static let twoFormsPage = "/Fm1 Do /Fm2 Do\n"

    private static let allPermissions: Int32 = -4

    /// Two forms that draw a word each, on one line, a space apart.
    static let twoFormsOnOneLine = [
        FormXObject("BT /F1 12 Tf 72 700 Td (Hello) Tj ET\n"),
        FormXObject("BT /F1 12 Tf 102.672 700 Td (World) Tj ET\n"),
    ]

    /// "Hello World" at 24 points, moved by the form's matrix.
    static let scaledForm = FormXObject("BT /F1 24 Tf 72 700 Td (Hello World) Tj ET\n", "/Matrix [1 0 0 1 20 30]")

    /// Two forms, one inside the other, each moved and scaled, drawing "Hello World" at 12 points at (151, 370).
    static let nestedForms = [
        FormXObject("q 1 0 0 1 10 10 cm /Fm2 Do Q\n", "/Matrix [1 0 0 1 20 30]"),
        FormXObject("BT /F1 12 Tf 36 300 Td (Hello World) Tj ET\n", "/Matrix [2 0 0 2 0 0]"),
    ]

    /// A form whose /F1 is Helvetica-Bold, while the page's /F1 is Helvetica.
    static let formWithItsOwnF1 = FormXObject("BT /F1 24 Tf 72 700 Td (Hello World) Tj ET\n", resources: "<< /Font << /F1 4 0 R >> >>")

    /// A form, moved down, that leaves two graphics states saved, with its scaling and its color:
    /// PDFium restores both, and the form's move, when the form ends, and on the page all three
    /// must end there too.
    static let formLeavingStatesSaved = FormXObject(
        "q 2 0 0 2 0 0 cm q 0 0 1 rg BT /F1 12 Tf 36 350 Td (Hello World) Tj ET\n", "/Matrix [1 0 0 1 0 -100]")

    func testTextRuns_IncludeTextInFormXObjects_WhereThePageDrawsIt() throws {
        let inForm = try DocumentSession.fromSnapshot(FormPdf.singlePage(Self.scaledPage, Self.scaledForm))
        defer {
            inForm.dispose()
        }

        let onPage = try DocumentSession.fromSnapshot(PdfSnapshot.fromBytes(RawPdf.singlePage(Self.sameTextOnThePage)))
        defer {
            onPage.dispose()
        }

        let runs = try inForm.getTextRuns(0)
        let expectedRuns = try onPage.getTextRuns(0)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(expectedRuns.count, 1)
        let run = try XCTUnwrap(runs.first)
        let expected = try XCTUnwrap(expectedRuns.first)

        XCTAssertEqual(run.text, "Hello World")
        XCTAssertEqual(run.fontSize, expected.fontSize, accuracy: 0.01)
        assertSameBounds(expected.bounds, run.bounds)
        XCTAssertEqual(try inForm.hitTestText(0, 612, 792, 150, 792 - 418)?.text, "Hello World")
    }

    func testTextRuns_KeepTheTextOfTwoFormXObjectsApart() throws {
        // "World" starts a space after "Hello" (2278 + 278 units at 12 points), but in the next form.
        let session = try DocumentSession.fromSnapshot(FormPdf.singlePage(Self.twoFormsPage, Self.twoFormsOnOneLine))
        defer {
            session.dispose()
        }

        XCTAssertEqual(try session.getTextRuns(0).map { $0.text }, ["Hello", "World"])
    }

    func testReplaceText_InFormXObject_MovesItsContentOntoThePage_InOneStep() throws {
        let session = try DocumentSession.fromSnapshot(FormPdf.singlePage(FormPdf.printedPage, FormPdf.printedForm))
        defer {
            session.dispose()
        }

        let original = session.currentSnapshot
        let other = try find(session, "This line must not move")

        let result = try session.replaceText(0, find(session, "Hello World").objectIndex, "Hello PaperKnife")

        XCTAssertEqual(result.status, .applied, result.message)
        XCTAssertEqual(result.details, [FormUnwrap.movedDetail])
        XCTAssertEqual(result.textRun?.text, "Hello PaperKnife")
        XCTAssertTrue(session.currentSnapshot.span.starts(with: original.span))
        XCTAssertFalse(try pageContent(session, 0).ordinalContains("/Fm1 Do"))
        XCTAssertEqual(try find(session, "This line must not move").bounds, other.bounds)

        XCTAssertTrue(try session.undo())
        XCTAssertTrue(original === session.currentSnapshot)
        XCTAssertFalse(session.isModified)
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(try session.redo())
        XCTAssertEqual(try find(session, "Hello PaperKnife").text, "Hello PaperKnife")
    }

    func testReplaceText_InNestedFormXObjects_Applies() throws {
        let session = try DocumentSession.fromSnapshot(FormPdf.singlePage(Self.scaledPage, Self.nestedForms))
        defer {
            session.dispose()
        }

        let before = try find(session, "Hello World")

        // No letter of either text goes below the baseline, so the bottoms show where the baselines are.
        let result = try session.replaceText(0, before.objectIndex, "Hello Nested World")

        XCTAssertEqual(result.status, .applied, result.message)
        let run = try XCTUnwrap(result.textRun)
        XCTAssertEqual(run.fontSize, before.fontSize, accuracy: 0.01)
        XCTAssertEqual(run.bounds.left, before.bounds.left, accuracy: 0.01)
        XCTAssertEqual(run.bounds.bottom, before.bounds.bottom, accuracy: 0.01)
    }

    func testReplaceText_InFormXObjectSharedWithAnotherPage_LeavesTheOtherPageAlone() throws {
        let session = try DocumentSession.fromSnapshot(FormPdf.build([FormPdf.printedPage, FormPdf.printedPage], FormPdf.printedForm))
        defer {
            session.dispose()
        }

        let otherPage = try session.getTextRuns(1)

        let result = try session.replaceText(0, find(session, "Hello World").objectIndex, "Hello PaperKnife")

        XCTAssertEqual(result.status, .applied, result.message)
        XCTAssertEqual(try session.getTextRuns(1), otherPage)
        XCTAssertTrue(try pageContent(session, 1).ordinalContains("/Fm1 Do"))
    }

    func testReplaceText_InFormXObject_KeepsTheFormsOwnResources() throws {
        let session = try DocumentSession.fromSnapshot(FormPdf.singlePage(Self.pageTextThenForm, Self.formWithItsOwnF1))
        defer {
            session.dispose()
        }

        let result = try session.replaceText(0, find(session, "Hello World").objectIndex, "Hello PaperKnife")

        XCTAssertEqual(result.status, .applied, result.message)
        XCTAssertEqual(result.textRun?.fontName, "Helvetica-Bold")
        XCTAssertEqual(try find(session, "Page text").fontName, "Helvetica")
    }

    func testReplaceText_InFormXObjectThatLeavesStatesSaved_KeepsTheRestOfThePage() throws {
        let session = try DocumentSession.fromSnapshot(
            FormPdf.singlePage("/Fm1 Do BT /F1 12 Tf 72 100 Td (After the form) Tj ET\n", Self.formLeavingStatesSaved))
        defer {
            session.dispose()
        }

        let after = try find(session, "After the form")

        let result = try session.replaceText(0, find(session, "Hello World").objectIndex, "Hello PaperKnife")

        XCTAssertEqual(result.status, .applied, result.message)
        XCTAssertEqual(try find(session, "After the form").bounds, after.bounds)
    }

    func testReplaceText_InFormXObject_ThroughPdfiumsPageRewrite_Applies() throws {
        let session = try DocumentSession.fromSnapshot(FormPdf.singlePage(FormPdf.printedPage, FormXObject(RawPdf.baseContent)))
        defer {
            session.dispose()
        }

        session.useContentEditing = false
        let original = session.currentSnapshot

        let result = try session.replaceText(0, find(session, "Hello World").objectIndex, "Hello PaperKnife")

        XCTAssertEqual(result.status, .applied, result.message)
        XCTAssertEqual(result.details, [FormUnwrap.movedDetail])
        XCTAssertTrue(try session.undo())
        XCTAssertTrue(original === session.currentSnapshot)
    }

    func testFindTextRun_AcrossUndoAndRedoOfAnEditInAForm_FindsTheEditedLine() throws {
        let session = try DocumentSession.fromSnapshot(FormPdf.singlePage(FormPdf.printedPage, FormPdf.printedForm))
        defer {
            session.dispose()
        }

        let edited = try XCTUnwrap(session.replaceText(0, find(session, "This line must not move").objectIndex, "This line moved").textRun)

        // Moving the form onto the page numbered its objects anew: the edited line's index now names another line.
        XCTAssertTrue(try session.undo())
        XCTAssertNotEqual(try session.getTextRun(0, edited.objectIndex)?.text, "This line must not move")
        let original = try session.findTextRun(0, edited)
        XCTAssertEqual(original?.text, "This line must not move")

        XCTAssertTrue(try session.redo())
        XCTAssertEqual(try session.findTextRun(0, XCTUnwrap(original))?.text, "This line moved")
    }

    func testReplaceText_OnThePagesOwnText_LeavesItsFormXObjectsAlone() throws {
        let session = try DocumentSession.fromSnapshot(FormPdf.singlePage(Self.pageTextThenForm, FormPdf.printedForm))
        defer {
            session.dispose()
        }

        let inForm = try find(session, "Hello World")

        let result = try session.replaceText(0, find(session, "Page text").objectIndex, "Page text, edited")

        XCTAssertEqual(result.status, .applied, result.message)
        XCTAssertEqual(result.details, [])
        XCTAssertTrue(try pageContent(session, 0).ordinalContains("/Fm1 Do"))
        XCTAssertEqual(try find(session, "Hello World"), inForm)
    }

    func testReplaceText_InFormXObjectPaperKnifeCannotTakeApart_IsRefused() throws {
        // The C# theory's rows: the form's entries, its content, and the refusal.
        let rows: [(entries: String, content: String, message: String)] = [
            ("/Group << /S /Transparency >>", RawPdf.baseContent, FormUnwrap.unsupportedMessage),
            ("/OC << /Type /OCG /Name (Layer) >>", RawPdf.baseContent, FormUnwrap.unsupportedMessage),
            ("/StructParents 0", RawPdf.baseContent, FormUnwrap.unsupportedMessage),
            ("", "Q " + RawPdf.baseContent, FormUnwrap.unreadableMessage), // restores a state it didn't save
            ("", "/Span BMC " + RawPdf.baseContent, FormUnwrap.unreadableMessage), // leaves marked content open
        ]
        for (entries, content, message) in rows {
            let session = try DocumentSession.fromSnapshot(FormPdf.singlePage(FormPdf.printedPage, FormXObject(content, entries)))
            defer {
                session.dispose()
            }

            let original = session.currentSnapshot
            let version = session.version

            let result = try session.replaceText(0, find(session, "Hello World").objectIndex, "Hello PaperKnife")

            try assertRefused(session, original, version, result, message, "\(entries) \(content.prefix(10))")
        }
    }

    func testReplaceText_InFormXObjectOfEncryptedPdf_IsRefused() throws {
        let session = try DocumentSession.fromSnapshot(EncryptedPdf.singlePage("/Fm1 Do\n", Self.allPermissions, 3, form: RawPdf.baseContent))
        defer {
            session.dispose()
        }

        let original = session.currentSnapshot
        let version = session.version

        let result = try session.replaceText(0, find(session, "Hello World").objectIndex, "Hello PaperKnife")

        try assertRefused(session, original, version, result, FormUnwrap.encryptedMessage, "encrypted")
    }

    /// Not in FormTextTests.cs: the documents these tests build are those of the corpus's cases,
    /// byte for byte, so the tests read and edit the same files as PaperKnife for Windows' tests.
    func testDocuments_AreTheCorpusDocuments() throws {
        let noChangesNoCopying: Int32 = -60
        let documents: [(id: String, build: () throws -> PdfSnapshot)] = [
            ("forms-text-read-where-drawn", { try FormPdf.singlePage(Self.scaledPage, Self.scaledForm) }),
            ("forms-text-drawn-on-the-page", { try PdfSnapshot.fromBytes(RawPdf.singlePage(Self.sameTextOnThePage)) }),
            ("forms-runs-kept-apart", { try FormPdf.singlePage(Self.twoFormsPage, Self.twoFormsOnOneLine) }),
            ("forms-edit-printed-page", { try FormPdf.singlePage(FormPdf.printedPage, FormPdf.printedForm) }),
            ("forms-edit-nested", { try FormPdf.singlePage(Self.scaledPage, Self.nestedForms) }),
            ("forms-edit-shared-with-another-page", { try FormPdf.build([FormPdf.printedPage, FormPdf.printedPage], FormPdf.printedForm) }),
            ("forms-edit-own-resources", { try FormPdf.singlePage(Self.pageTextThenForm, Self.formWithItsOwnF1) }),
            ("forms-edit-states-left-saved", {
                try FormPdf.singlePage("/Fm1 Do BT /F1 12 Tf 72 100 Td (After the form) Tj ET\n", Self.formLeavingStatesSaved)
            }),
            ("forms-edit-pdfium-rewrite", { try FormPdf.singlePage(FormPdf.printedPage, FormXObject(RawPdf.baseContent)) }),
            ("forms-edit-undo-redo-renumbers", { try FormPdf.singlePage(FormPdf.printedPage, FormPdf.printedForm) }),
            ("forms-page-text-leaves-forms-alone", { try FormPdf.singlePage(Self.pageTextThenForm, FormPdf.printedForm) }),
            ("forms-refused-transparency-group", {
                try FormPdf.singlePage(FormPdf.printedPage, FormXObject(RawPdf.baseContent, "/Group << /S /Transparency >>"))
            }),
            ("forms-refused-optional-content", {
                try FormPdf.singlePage(FormPdf.printedPage, FormXObject(RawPdf.baseContent, "/OC << /Type /OCG /Name (Layer) >>"))
            }),
            ("forms-refused-structure", { try FormPdf.singlePage(FormPdf.printedPage, FormXObject(RawPdf.baseContent, "/StructParents 0")) }),
            ("forms-refused-state-not-saved", { try FormPdf.singlePage(FormPdf.printedPage, FormXObject("Q " + RawPdf.baseContent)) }),
            ("forms-refused-marked-content-left-open", {
                try FormPdf.singlePage(FormPdf.printedPage, FormXObject("/Span BMC " + RawPdf.baseContent))
            }),
            ("forms-refused-encrypted", { try EncryptedPdf.singlePage("/Fm1 Do\n", Self.allPermissions, 3, form: RawPdf.baseContent) }),

            // EncryptedPdf without a form writes what it wrote before it could add one.
            ("permissions-text-edits-refused", { try EncryptedPdf.singlePage(RawPdf.baseContent, noChangesNoCopying, 3) }),
            ("permissions-rotate-revision-2", { try EncryptedPdf.singlePage(RawPdf.baseContent, noChangesNoCopying, 2) }),
            ("permissions-edit-stays-encrypted", { try EncryptedPdf.singlePage(RawPdf.baseContent, Self.allPermissions, 3) }),
        ]

        let corpus = SyntaxTestSupport.repositoryRoot.appendingPathComponent("conformance")
        for (id, build) in documents {
            let file = corpus.appendingPathComponent("cases").appendingPathComponent("\(id).json")
            let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            let document = try XCTUnwrap(stored?["document"] as? String, id)
            let expected = try Data(contentsOf: corpus.appendingPathComponent(document))
            let built = try build()
            XCTAssertEqual(Data(built.span), expected, "\(id) doesn't build \(document)")
        }
    }

    /// The edit was refused and left the document exactly as it was.
    private func assertRefused(
        _ session: DocumentSession, _ original: PdfSnapshot, _ version: Int, _ result: EditResult, _ message: String, _ label: String
    ) throws {
        XCTAssertEqual(result.status, .rejected, label)
        XCTAssertEqual(result.rejection, .pageNotEditable, label)
        XCTAssertEqual(result.message, message, label)
        XCTAssertTrue(original === session.currentSnapshot, label)
        XCTAssertEqual(session.version, version, label)
        XCTAssertFalse(session.canUndo, label)
        XCTAssertTrue(try session.getTextRuns(0).contains { $0.text == "Hello World" }, label)
    }

    private func assertSameBounds(_ expected: PdfRect, _ actual: PdfRect) {
        XCTAssertEqual(actual.left, expected.left, accuracy: 0.01)
        XCTAssertEqual(actual.bottom, expected.bottom, accuracy: 0.01)
        XCTAssertEqual(actual.right, expected.right, accuracy: 0.01)
        XCTAssertEqual(actual.top, expected.top, accuracy: 0.01)
    }

    /// A page's content, decoded.
    private func pageContent(_ session: DocumentSession, _ page: Int) throws -> String {
        let file = try XCTUnwrap(PdfFile.tryOpen(session.currentSnapshot.memory))
        let content = try XCTUnwrap(ContentPage.tryLoad(file, XCTUnwrap(file.getPages()), page))
        return Latin1.string(content.content)
    }

    /// The one run on the first page whose text is equivalent to `text`.
    private func find(_ session: DocumentSession, _ text: String) throws -> PdfTextRun {
        let matches = try session.getTextRuns(0).filter { TextEquivalence.areEquivalent($0.text, text) }
        XCTAssertEqual(matches.count, 1, "\(matches.count) runs read “\(text)”.")
        return try XCTUnwrap(matches.first)
    }
}
