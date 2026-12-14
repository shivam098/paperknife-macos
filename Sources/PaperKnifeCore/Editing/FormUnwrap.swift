import CPDFium

/// A page with the content of one of its form XObjects moved onto it, or why that can't be done.
final class FormUnwrapResult {
    init(_ candidate: [UInt8]?, _ problem: String?) {
        self.candidate = candidate
        self.problem = problem
    }

    let candidate: [UInt8]?

    let problem: String?
}

/// Moves the content of a form XObject a page draws onto the page itself, so that the text in it
/// can be edited like the page's own text (see `DocumentSession`). Some programs put a whole page
/// into one form XObject, for example when they print a PDF to a new PDF. The operation that draws
/// the form becomes the form's content, drawn as PDFium draws the form: in the form's matrix,
/// clipped to its bounding box, in a graphics state of its own. The form's resources join the
/// page's, renamed where the page already uses a name for something else. The page gets a content
/// stream and resources of its own, appended as an incremental update, so other pages and the form
/// itself stay as they were. The result must then look and read exactly as before.
enum FormUnwrap {
    static let unreadableMessage =
        "PaperKnife can't read the block of content this text is part of (a form XObject) with certainty, so it can't edit this text."

    static let unsupportedMessage =
        "This text is part of a block of content (a form XObject) that PaperKnife can't take apart yet, because it uses transparency, layers, accessibility tags or content from another file, so it can't edit this text."

    static let encryptedMessage =
        "This text is part of a block of content (a form XObject), which PaperKnife can't take apart in encrypted PDFs yet, so it can't edit this text."

    static let noRoomMessage =
        "This text is part of a block of content (a form XObject) that PaperKnife would have to take apart, and the PDF has too many objects for that."

    static let changedMessage =
        "PaperKnife couldn't take apart the block of content this text is part of (a form XObject) without changing the page, so it can't edit this text."

    /// A detail of an applied edit of text that was in a form XObject.
    static let movedDetail =
        "This text was part of a block of content (a form XObject), so PaperKnife first moved that block onto the page itself, checking that the page still looked and read exactly the same."

    // The kinds of resources content refers to by name (ISO 32000-1, 7.8.3).
    private static let categories = ["ExtGState", "ColorSpace", "Pattern", "Shading", "XObject", "Font", "Properties"]

    /// - Parameters:
    ///   - objectTypes: The types of the objects the page draws itself, as PDFium reads them.
    ///   - formIndex: The form XObject's index among them.
    static func unwrap(_ file: PdfFile, _ page: PdfPageNode, _ objectTypes: [Int32], _ formIndex: Int) throws -> FormUnwrapResult {
        if file.size > PdfFile.maxObjectNumber {
            return problem(noRoomMessage)
        }

        guard let streams = try file.getContentStreams(page.dict) else {
            return problem(unreadableMessage)
        }

        // PDFium joins a page's content streams with one space.
        var content: [UInt8] = []
        for reference in streams {
            guard let stream = try file.getObject(reference.number) as? CosStream, let data = try file.decodeStream(stream),
                content.count + data.count <= StreamFilters.maxDecodedLength else {
                return problem(unreadableMessage)
            }

            content += data
            content.append(UInt8(ascii: " "))
        }

        guard let ops = ContentParser.parse(content) else {
            return problem(unreadableMessage)
        }

        // PDFium makes a form object of every operation that draws a form XObject, in order.
        let xobjects = try file.resolveDict(page.resources?["XObject"])
        var draws: [(op: ContentOp, form: CosStream)] = []
        for op in ops where op.operator == "Do" && op.operands.count == 1 {
            if let name = op.operands[0] as? CosName, let xobject = try file.resolve(xobjects?[name.value]) as? CosStream,
                try file.resolveName(xobject.dict["Subtype"]) == "Form" {
                draws.append((op, xobject))
            }
        }

        let forms = objectTypes.filter { $0 == FPDF_PAGEOBJ_FORM }.count
        if formIndex < 0 || formIndex >= objectTypes.count || objectTypes[formIndex] != FPDF_PAGEOBJ_FORM || draws.count != forms {
            return problem(unreadableMessage)
        }

        // A transparency group is drawn as a whole, optional content can be hidden, and a form that
        // is in the structure tree or refers to another file is a unit; on the page, none of it would be.
        let (draw, form) = draws[objectTypes.prefix(formIndex).filter { $0 == FPDF_PAGEOBJ_FORM }.count]
        let dict = form.dict
        if dict["Group"] != nil || dict["OC"] != nil || dict["Ref"] != nil || dict["StructParents"] != nil || dict["StructParent"] != nil {
            return problem(unsupportedMessage)
        }

        let boxNumbers = try numbers(file, dict["BBox"], 4)
        let matrixNumbers: [CosNumber]? = try dict["Matrix"] == nil ? [] : numbers(file, dict["Matrix"], 6)
        guard let box = boxNumbers, let matrix = matrixNumbers, var formContent = try file.decodeStream(form),
            let formOps = ContentParser.parse(formContent), let leftOpen = openStates(formOps) else {
            return problem(unreadableMessage)
        }

        var own: CosDict?
        if let entry = dict["Resources"] {
            own = try file.resolveDict(entry)
        }

        let (resources, renames) = try mergeResources(file, page.resources, own)
        if !renames.isEmpty {
            guard let renamed = try rename(formContent, formOps, renames) else {
                return problem(unreadableMessage)
            }

            formContent = renamed
        }

        // Line breaks around the form's content keep its first and last tokens apart from the page's.
        var before = "\nq "
        if !matrix.isEmpty {
            before += matrix.map { $0.raw }.joined(separator: " ") + " cm "
        }

        let (x0, y0, x1, y1) = (box[0].raw, box[1].raw, box[2].raw, box[3].raw)
        before += "\(x0) \(y0) m \(x1) \(y0) l \(x1) \(y1) l \(x0) \(y1) l h W n\n"
        var after = "\n"
        for _ in 0..<leftOpen {
            after += "Q\n"
        }

        after += "Q\n"
        var output: [UInt8] = []
        output.reserveCapacity(content.count + formContent.count + before.utf16.count + after.utf16.count)
        output += content[0..<draw.start]
        output += Latin1.bytes(before)
        output += formContent
        output += Latin1.bytes(after)
        output += content[draw.end...]

        let number = file.size
        var pageEntries = OrderedDictionary(page.dict.entries.map { ($0.key, $0.value) })
        pageEntries["Contents"] = CosRef(number, 0)
        pageEntries["Resources"] = CosDict(resources)
        let candidate = try IncrementalUpdate.append(
            file,
            [StreamUpdate(number, 0, output), ValueUpdate(page.number, page.generation, CosDict(pageEntries))])
        return FormUnwrapResult(candidate, nil)
    }

    /// How many graphics states the content leaves saved, which PDFium restores when the form ends;
    /// nil when it restores one it didn't save, or ends marked content it didn't begin, or leaves a
    /// text object or marked content open: on the page, that would reach into the page's own content.
    private static func openStates(_ ops: [ContentOp]) -> Int? {
        var depth = 0
        var marks = 0
        var inText = false
        for op in ops {
            switch op.operator {
            case "q":
                depth += 1
            case "Q":
                if depth == 0 {
                    return nil
                }

                depth -= 1
            case "BMC", "BDC":
                marks += 1
            case "EMC":
                if marks == 0 {
                    return nil
                }

                marks -= 1
            case "BT":
                if inText {
                    return nil
                }

                inText = true
            case "ET":
                if !inText {
                    return nil
                }

                inText = false
            default:
                break
            }
        }

        return inText || marks != 0 ? nil : depth
    }

    /// A resource's kind and name, as content names it.
    private struct ResourceName: Hashable {
        let category: String

        let name: String
    }

    /// The page's resources with the form's added: where the page uses one of the form's names for
    /// something else, the form's resource gets a new name, which `renames` gives. A form without
    /// resources of its own uses the page's.
    private static func mergeResources(
        _ file: PdfFile, _ pageResources: CosDict?, _ formResources: CosDict?
    ) throws -> (resources: OrderedDictionary<String, CosObject>, renames: [ResourceName: String]) {
        var resources = OrderedDictionary((pageResources?.entries ?? OrderedDictionary()).map { ($0.key, $0.value) })
        var renames: [ResourceName: String] = [:]
        guard let formResources else {
            return (resources, renames)
        }

        for category in categories {
            guard let formNames = try file.resolveDict(formResources[category]) else {
                continue
            }

            let pageNames = try file.resolveDict(pageResources?[category])
            var names = OrderedDictionary((pageNames?.entries ?? OrderedDictionary()).map { ($0.key, $0.value) })
            for (name, value) in formNames.entries {
                guard let existing = names[name] else {
                    names[name] = value
                    continue
                }

                if try !sameObject(existing, value) {
                    var n = 1
                    var newName: String
                    repeat {
                        newName = "\(name)_\(n)"
                        n += 1
                    } while names.contains(key: newName) || formNames[newName] != nil

                    names[newName] = value
                    renames[ResourceName(category: category, name: name)] = newName
                }
            }

            resources[category] = CosDict(names)
        }

        if !resources.contains(key: "ProcSet"), let procSet = formResources["ProcSet"] {
            resources["ProcSet"] = procSet
        }

        return (resources, renames)
    }

    private static func sameObject(_ a: CosObject, _ b: CosObject) throws -> Bool {
        if let x = a as? CosRef, let y = b as? CosRef {
            return x.number == y.number && x.generation == y.generation
        }

        if a is CosRef || b is CosRef {
            return false
        }

        return try CosWriter.toText(a).ordinalEquals(CosWriter.toText(b))
    }

    /// The content with the renamed resources' new names; nil when an inline image might name a
    /// renamed color space, as PaperKnife doesn't rewrite inline images.
    private static func rename(_ content: [UInt8], _ ops: [ContentOp], _ renames: [ResourceName: String]) throws -> [UInt8]? {
        let colorSpaces = renames.keys.contains { $0.category == "ColorSpace" }
        var output: [UInt8] = []
        var position = 0
        for op in ops {
            if op.operator == "BI" && colorSpaces {
                return nil
            }

            var operands: [CosObject]?
            for (index, category) in resourceOperands(op) {
                if index >= 0 && index < op.operands.count, let name = op.operands[index] as? CosName,
                    let newName = renames[ResourceName(category: category, name: name.value)] {
                    if operands == nil {
                        operands = op.operands
                    }

                    operands![index] = CosName(newName)
                }
            }

            guard let renamedOperands = operands else {
                continue
            }

            var text = ""
            for operand in renamedOperands {
                try CosWriter.write(&text, operand)
                text += " "
            }

            text += op.operator

            // MemoryStream.Write refuses a negative count.
            guard op.start >= position else {
                throw DotNetThrows.spanOutOfRange()
            }

            output += content[position..<op.start]
            output += Latin1.bytes(text)
            position = op.end
        }

        output += content[position...]
        return output
    }

    /// The operands of an operation that name a resource, and the kind of resource each names.
    private static func resourceOperands(_ op: ContentOp) -> [(index: Int, category: String)] {
        switch op.operator {
        case "Tf":
            return [(0, "Font")]
        case "Do":
            return [(0, "XObject")]
        case "gs":
            return [(0, "ExtGState")]
        case "CS", "cs":
            return [(0, "ColorSpace")]
        case "SCN", "scn":
            return [(op.operands.count - 1, "Pattern")]
        case "sh":
            return [(0, "Shading")]
        case "BDC", "DP":
            return [(1, "Properties")]
        default:
            return []
        }
    }

    /// The numbers of an array of exactly `count` numbers, or nil.
    private static func numbers(_ file: PdfFile, _ value: CosObject?, _ count: Int) throws -> [CosNumber]? {
        guard let array = try file.resolveArray(value), array.count == count else {
            return nil
        }

        var numbers: [CosNumber] = []
        for i in 0..<count {
            guard let number = try file.resolve(array.items[i]) as? CosNumber else {
                return nil
            }

            numbers.append(number)
        }

        return numbers
    }

    private static func problem(_ message: String) -> FormUnwrapResult { FormUnwrapResult(nil, message) }
}
