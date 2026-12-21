/*
    word2text
    word_five_to_document.swift

    Copyright © 2026 Tony Smith. All rights reserved.

    MIT License
    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
*/

import Foundation


extension PsionWord {

    // MARK: - Primary Conversion Functions

    /**
     Entry point to convert a Psion Word 5 file to the internal Document format.

     FROM 0.6.0

     - Parameters:
        - source:   The loaded Word 5 file bytes.
        - settings: The conversion settings.

     - Returns: A Result containing the converted Document (success) or a ProcessError (failure).
     */
    internal static func makeDocumentFromWordFive(_ source: Data, _ settings: Settings) -> DocumentResult {

        // Check minimum file size: sufficient bytes to hold the preamble,
        // i.e., the header and the section table offset bytes
        let wordData = [UInt8](source)
        if wordData.count <= PsionWord3Constants.PreambleLength {
            return .failure(ProcessError(code: .badWord5FileType))
        }

        // Get Key Sections
        // NOTE Header bytes should have already been checked in `getFileType()`
        let sectionTableOffset = getLongValue(wordData[PsionWord5Constants.SectionTableOffset...(PsionWord5Constants.SectionTableOffset + 3)])
        if sectionTableOffset >= wordData.count {
            return .failure(ProcessError(code: .badWord5FileType))
        }

        // The section table is a BListL. The first byte gives the number of longs following.
        // Two longs comprise an ID:Offset pair. Also, check there's room in the file for them
        let sectionTableSizeBytes = wordData[sectionTableOffset]
        if sectionTableOffset + 1 + Int(sectionTableSizeBytes / 2) >= wordData.count {
            return .failure(ProcessError(code: .badWord5FileType))
        }

        if settings.showInfo {
            log("Word 5 Section Table lists \(sectionTableSizeBytes / 2) sections at \(String(format:"0x%08x", sectionTableOffset))")
        }

        // Step through the section table, reading each ID and its offset value and storing them
        var index = sectionTableOffset + 1
        var offsets = PsionWord5RecordOffsets()
        while index < wordData.count {
            let sectionId = getLongValue(wordData[index..<index + 4])
            let sectionType = PsionWord5RecordType(rawValue: UInt32(sectionId)) ?? .unknown
            let sectionOffset = getLongValue(wordData[(index + 4)..<index + 8])
            switch sectionType {
                case .unknown:
                    // The section ID is bad
                    return .failure(ProcessError(code: .badWord5SectionIdent, text: String(format: "%08X", sectionId)))
                case .password:
                    // There's a Password section, so the text is encrypted -- this is not supported
                    return .failure(ProcessError(code: .word5FileEncrypted))
                case .styles:
                    offsets.styles.start = sectionOffset
                case .pageLayout:
                    offsets.styles.end = sectionOffset
                    offsets.pageLayout.start = sectionOffset
                case .text:
                    offsets.pageLayout.end = sectionOffset
                    offsets.text.start = sectionOffset
                case .textFormat:
                    offsets.text.end = sectionOffset
                    offsets.textFormat.start = sectionOffset
                case .appID:
                    offsets.textFormat.end = sectionOffset
                    offsets.appID.start = sectionOffset
                    offsets.appID.end = sectionTableOffset
                default:
                    break
            }

            index += 8

            if settings.showInfo {
                log("  Section \(sectionType.string) found at \(String(format:"0x%08x", sectionOffset))")
            }
        }

        // Assemble the internal document
        var document = Document()
        document.paragraphs = makeParagraphsFromWordFive(wordData[...], offsets, settings.showInfo)
        if document.paragraphs.count == 0 {
            return .failure(ProcessError(code: .badWord5FileType))
        }

        // Append the header and footer, if present and requested
        if settings.word5.includeHeaders {
            let outerText = decodeWordFiveHeaders(wordData[...], offsets, settings.showInfo)
            document.header = outerText[0]
            document.footer = outerText[1]
        }

        return .success(document)
    }


    /**
     Construct internal Document Paragraphs from the Word 5 file data.

     FROM 0.6.0

     - Parameters:
        - wordData: Slice of the array of loaded Word 5 file bytes.
        - offsets:  The collection of the file's section offsets.
        - doLog:    Should we emit extra logggine messages?

     - Returns: An array of Paragraphs.
     */
    private static func makeParagraphsFromWordFive(_ wordData: ArraySlice<UInt8>, _ offsets: PsionWord5RecordOffsets, _ doLog: Bool = false) -> [Paragraph] {

        // Get the limits of the sections we're interested in
        let stylesStart = offsets.styles.start
        let stylesEnd = offsets.styles.end
        let textStart = offsets.text.start
        let textEnd = offsets.text.end
        let formatStart = offsets.textFormat.start
        let formatEnd = offsets.textFormat.end

        // DECODE STYLES SECTION
        let (definedFullStyles, _) = decodeWordFiveStyles(wordData[stylesStart..<stylesEnd], doLog)

        // DECODE TEXT LAYOUT SECTION
        // Determine whether the subsequent entries contain style references or not
        let hasStyleReferences = getWordValue(wordData[formatStart...(formatStart + 1)]) != 0
        if doLog {
            log("File has \(hasStyleReferences ? "" : "no ")styles")
        }

        // Get the Paragraph Type List (BListE) records
        var index = formatStart + 2
        let (blockTypes, paraDelta) = decodeWordFiveBlockTypes(wordData[index..<formatEnd], hasStyleReferences, doLog)
        index += paraDelta

        // Get the Paragraph Element list (LListE) records
        let (blocks, elementDelta) = decodeWordFiveBlocks(wordData[index..<formatEnd], hasStyleReferences, doLog)
        index += elementDelta

        // Get the Inline List (LListE) records
        let (inlines, _) = decoodeWordFiveInlines(wordData[index..<formatEnd], hasStyleReferences, doLog)

        // DECODE TEXT SECTION
        // Text is stored as XListB, so decode the X length first
        let (textLength, lengthBytes) = getExtraValue(wordData[textStart...(textStart + 3)])
        guard textLength <= textEnd - textStart else {
            return []
        }

        // Get the text as bytes then convert to a String
        let textBytes = Array(wordData[(textStart + lengthBytes)..<(textStart + lengthBytes + textLength)])

        // Assemble the paragraphs
        var paragraphs: [Paragraph] = []
        var textIndex = 0
        var emphasisStart = 0

        // Iterate over the Style blocks, ie. sections of text with a given paragraph style
        for block in blocks {
            var currentParagraph = Paragraph()

            // If the block type is zero, this appears to indicate the use of emphases
            // NOTE There can ONLY be two or more inline emphases
            if block.type == 0x00 && block.inlineCount > 1 {
                var emphasisCount = 0
                var emphasisIndex = 0
                // Run over the unused emphases (the records are in order)
                for i in emphasisStart..<inlines.count {
                    // For each emphasis within this block (determined by matching character counts)
                    // make a Span for each containg its referenced text...
                    let subblock = inlines[i]
                    let baseBytes = textBytes[(textIndex + emphasisIndex)..<(textIndex + emphasisIndex + subblock.count)]
                    var span = Span()
                    span.text = decodeWordFiveText(baseBytes).trimmingCharacters(in: .newlines)

                    // ...and setting its type according to the emphasis (no emphasis = normal)
                    if let em = subblock.emphasis {
                        span.type = getSpanType(fromWord5Emphasis: em)
                    }

                    print("DEBUG \(span.text) \(index) \(emphasisIndex)")
                    currentParagraph.spans.append(span)

                    // Because there may be further emphasis on the list which will be used by subsequent blocks,
                    // store the index of the next emphasis in the list ready for the next run of emphasized characters.
                    emphasisCount += 1
                    emphasisIndex += subblock.count
                    if emphasisCount >= block.inlineCount {
                        emphasisStart = i + 1
                        break
                    }
                }
            } else {
                // NOTE Do we care about any of this with the possible exception of bullets???
                var styleToApply: PsionWord5Style? = nil
                if let blockType = blockTypes[block.type],
                   let normalFullStyle = definedFullStyles[PsionWord5Constants.NormalStyleID],
                   let definedFullStyle = definedFullStyles[blockType.styleID],
                   let normal = normalFullStyle.style {

                    styleToApply = normal.update(using: definedFullStyle.style ?? normal)
                    if let blockStyle = block.style {
                        styleToApply = styleToApply!.update(using: blockStyle)
                    }
                }

                currentParagraph.word5Style = styleToApply

                // This is unemphasised text, but TODO should be styled. For now just make a plain Span
                var span = Span()
                span.text = decodeWordFiveText(textBytes[textIndex..<(textIndex + block.count)]).trimmingCharacters(in: .whitespacesAndNewlines)

                // Headings 1 through 3 are always defined
                if let blockType = blockTypes[block.type] {
                    if blockType.styleID == 0xFF {
                        currentParagraph.type = .heading(level: 1)
                    } else if blockType.styleID == 0xFE {
                        currentParagraph.type = .heading(level: 2)
                    } else if blockType.styleID == 0xFD {
                        currentParagraph.type = .heading(level: 3)
                    } else {
                        // Some other, non-standard style, so get its type
                        currentParagraph.type = getParagraphType(fromWord5Style: blockType.styleID, using: definedFullStyles)
                    }
                }

                currentParagraph.spans.append(span)
            }

            textIndex += block.count
            paragraphs.append(currentParagraph)
        }

        return paragraphs
    }


    // MARK: - Conversion Helper Functions

    /**
     Map a Psion Word 5 style to a paragraph type.

     FROM 0.6.0

     - Parameters:
        - fromWord5Style:    A style code, e.g., `0xFA`.
        - definedFullStyles: The decoded array of Word 5 (full) styles.

     - Returns: The matching ParagraphType. Unrecognised codes, including user-defined
                styles, are treated as body text.
     */
    private static func getParagraphType(fromWord5Style styleID: Int, using definedFullStyles: [Int: PsionWord5FullStyle]) -> ParagraphType {

        if let definedFullStyle = definedFullStyles[styleID] {
            let name = definedFullStyle.name.uppercased()

            // Bulleted lists, levels 1-6
            if name.hasPrefix("BULLET") {
                if let style = definedFullStyle.style {
                    if style.bullets.count > 0 {
                        let bullet = style.bullets[0]
                        // Don't use .leftIndent alone: need to calculate level as a fraction of the distance
                        // e.g,. leftIndent = 0, indent = 0, leftIndent = 567, indent = 1, etc
                        let indent = style.leftIndent / PsionWord5Constants.OneCentimetreInTwips
                        return .bulletItem(level: indent, bullet: bullet.bullet.first)
                    }
                }

                return .bulletItem(level: 0, bullet: "\u{00B7}".first)
            }

            // Numbered lists, levels 1-6
            if name.hasPrefix("NUMBERED") {
                if let style = definedFullStyle.style {
                    let indent = style.leftIndent / 567
                    return .bulletItem(level: indent, bullet: nil)
                }

                return .bulletItem(level: 0, bullet: nil)
            }

            // Look for our stock HA-HF, which map to levels 1-6
            if name.hasPrefix("HEADING "), let last = name.unicodeScalars.last, ("1"..."6").contains(last) {
                return .heading(level: Int(last.value) - Int(("1" as Unicode.Scalar).value) + 1)
            }

        }

        // Assume this as a baseline
        return .body
    }


    /**
     Convert a PsionWord5Emphasis object into an internal SpanType.

     FROM 0.6.0

     - Parameters:
        - emphasis: A PsionWord5Emphasis record.

     - Returns: The equivalent SpanType.
     */
    internal static func getSpanType(fromWord5Emphasis emphasis: PsionWord5Emphasis) -> SpanType {

        var spanType = SpanType()
        if emphasis.bold { spanType.insert(.bold) }
        if emphasis.italic { spanType.insert(.italic) }
        return spanType
    }


    // MARK: - Word 5 Data Decoders

    /**
     Decode a Word 5 Styles section.

     FROM 0.6.0

     - Parameters:
        - data:  A slice of the loaded file bytes.
        - doLog: Should log messages be emitted.

     - Returns: A dictionary of Word 5 Styles plus the number of file bytes used to encode them.
     */
    private static func decodeWordFiveStyles(_ data: ArraySlice<UInt8>, _ doLog: Bool) -> ([Int: PsionWord5FullStyle], Int) {

        var index = data.startIndex
        var styles: [Int: PsionWord5FullStyle] = [:]

        // Get the Normal Style (always ID 0x00)
        var normal = PsionWord5FullStyle()
        normal.id = PsionWord5Constants.NormalStyleID

        // Decode the Style Code list (LListB) byte count
        let (style, styleDelta) = decodeWordFiveStyle(data[index..<data.endIndex], doLog)
        normal.style = style
        index += styleDelta

        // Decode the Emphasis Code list (LListB) byte count
        let (emphasis, emphasisDelta) = decodeWordFiveEmphasis(data[index..<data.endIndex], doLog)
        normal.emphasis = emphasis
        index += emphasisDelta

        // Get the hotkey -- we (currently) don't care about this
        normal.hotkey = getLongValue(data[index...(index + 3)]).asciiString
        index += 4

        // Record the style
        styles[normal.id] = normal

        // Get the other styles' Hotkeys
        // Agaim, we (currently) don't care about this
        var hotkeys: [String] = []
        let keyCount = Int(data[index])
        index += 1
        for _ in 0..<keyCount {
            let key = getLongValue(data[index...(index + 3)])
            hotkeys.append(key != 0 ? key.asciiString : "")
            index += 4
        }

        // Get the Other Styles
        let styleCount = Int(data[index])
        index += 1

        if doLog {
            log("\(styleCount) defined Styles plus Normal detected:")
        }

        if doLog && keyCount != styleCount {
            warning("    Hotkey and defined-style count mismatch (\(keyCount):\(styleCount)")
        }

        var baseID = 0xFF
        for _ in 0..<styleCount {
            var style = PsionWord5FullStyle()
            let startIndex = index

            // Get the name
            let (name, nameDelta) = getStringValue(data[index..<data.endIndex])
            index += nameDelta
            style.name = name
            style.id = baseID
            style.hotkey = hotkeys[0xFF - baseID]
            baseID -= 1

            // Get the Type
            let type = getLongValue(data[index...(index + 3)])
            index += 4
            style.isRemovable = type != PsionWord5Constants.NonRemovableStyleType

            // Get the outline level -- we (currently) don't care about this
            style.outlineLevel = getLongValue(data[index...(index + 3)])
            index += 4

            // Get the Emphasis Code list (LListB) byte count
            let (semphasis, semphasisDelta) = decodeWordFiveEmphasis(data[index..<data.endIndex], doLog)
            style.emphasis = semphasis
            index += semphasisDelta

            // Get the Style Code list (LListB) byte count
            let (sstyle, sstyleDelta) = decodeWordFiveStyle(data[index..<data.endIndex], doLog)
            style.style = sstyle
            index += sstyleDelta

            // Record the style
            styles[style.id] = style

            if doLog {
                log("  Style found: \(style.name), ID: \(String(format: "0x%02X", style.id)) at \(String(format: "0x%08X", startIndex))")
            }
        }

        // The Other Styles sub-section always ends in `0xFF`
        let testByte = data[index]
        if doLog && testByte != 0xFF {
            warning("  The Other Styles sub-section did not end in the expected 0xFF -- file may be damaged")
        }

        return (styles, index - data.startIndex)
    }


    /**
     Decode the Text Format section's list of Block Types. These bind Blocks to
     Word 5 Full Styles.

     FROM 0.6.0

     - Parameters:
        - data:     A slice of the loaded file bytes.
        - isStyled: Does the Type contain Style information?
        - doLog:    Should log messages be issued?

     - Returns: A dictionary of type number: Block type data and the number of bytes consumed, or `-1` on error.
     */
     private static func decodeWordFiveBlockTypes(_ data: ArraySlice<UInt8>, _ isStyled: Bool, _ doLog: Bool) -> ([Int: PsionWord5BlockType], Int) {

        // Get the Block Type list (BListE) record count
        let blockTypeCount = data[data.startIndex]
        guard blockTypeCount > 0 else { return ([:], -1) }
        if doLog {
            log("\(blockTypeCount) Block Types detected:")
        }

        // Iterate over the Block Type records
        var index = data.startIndex + 1
        var blockTypes: [Int: PsionWord5BlockType] = [:]
        for _ in 0..<blockTypeCount {
            let startIndex = index
            var blockType = PsionWord5BlockType()
            blockType.type = getLongValue(data[index...(index + 3)])
            index += 4

            // Get the Style Code list (LListB) byte count
            let (style, styleDelta) = decodeWordFiveStyle(data[index..<data.endIndex], doLog)
            blockType.style = style
            index += styleDelta

            // Get the Style ID (B) if present
            if isStyled {
                blockType.styleID = Int(data[index])
                index += 1
            }

            // Get the Emphasis Code list (LListB) byte count
            let (emphasis, emphasisDelta) = decodeWordFiveEmphasis(data[index..<data.endIndex], doLog)
            blockType.emphasis = emphasis
            index += emphasisDelta

            blockTypes[blockType.type] = blockType
            if doLog {
                log("  Block Type \(blockType.type) with Style ID: \(blockType.styleID != -1 ? String(format:"0x%02X", blockType.styleID): "none") found at \(String(format:"0x%04x", startIndex))")
            }
        }

        return (blockTypes, index - data.startIndex)
    }


    /**
     Convert a Text Format section's list of Blocks. These are mappings of Styles to character ranges
     (expressed as counts -- we have have to keep a tally).

     We use the standard PsionWord5Block, settings its `style` value according to the embedded
     emphasis information, if present. As yet we don't do anything with embedded objects.

     FROM 0.6.0

     - Parameters:
        - data:     A slice of the loaded file bytes.
        - isStyled: Does the Type contain Style information?
        - doLog:    Should log messages be issued?

     - Returns: An array of Block objecvts and the number of bytes consumed, or `-1` on error.
     */
     private static func decodeWordFiveBlocks(_ data: ArraySlice<UInt8>, _ isStyled: Bool, _ doLog: Bool) -> ([PsionWord5Block], Int) {

        // Get the Block list (LListE) element count
        var index = data.startIndex
        let blockCount = getLongValue(data[index...(index + 3)])
        index += 4
        if doLog {
            log("\(blockCount) Blocks detected:")
        }

        var blocks: [PsionWord5Block] = []
        var charCount = 0
        for _ in 0..<blockCount {
            let startIndex = index
            var block = PsionWord5Block()

            // Get the paragraph's character count (L)
            block.count = getLongValue(data[index...(index + 3)])
            charCount += block.count
            index += 4

            // Get the paragraph's type (B)
            block.type = Int(data[index])
            index += 1

            if block.type == 0x00 {
                // Get the Style Code list (LListB) byte count
                let (style, styleDelta) = decodeWordFiveStyle(data[index..<data.endIndex], doLog)
                block.style = style
                index += styleDelta

                // Get the word style ID (B) if present
                if isStyled {
                    // Get the W
                    block.styleID = Int(data[index])
                    index += 1
                }

                // Get the number of Inline entities (L)
                block.inlineCount = getLongValue(data[index...(index + 3)])
                index += 4
            }

            blocks.append(block)
            if doLog {
                log("  Block of Type: \(block.type), Characters: \(block.count) at \(String(format: "0x%08x", startIndex))")
            }
        }

        print("DEBUG TOTAL CHARS: \(charCount)") // REMOVE BEFORE RELEASE
        return (blocks, index - data.startIndex)
    }


    /**
     Convert a Text Format section's list of Inline entities. These may be emphases (type `0`) or
     embedded objects (type `1`).

     We use the standard PsionWord5Block, settings its `emphasis` value according to the embedded
     emphasis information, if present. As yet we don't do anything with embedded objects.

     FROM 0.6.0

     - Parameters:
        - data:     A slice of the loaded file bytes.
        - isStyled: Does the Type contain Style information?
        - doLog:    Should log messages be issued?

     - Returns: An array of Block objects and the number of bytes consumed, or `-1` on error.
     */
     private static func decoodeWordFiveInlines(_ data: ArraySlice<UInt8>, _ isStyled: Bool, _ doLog: Bool) -> ([PsionWord5Block], Int){

        // Get the Inline entity list (LListE) item count
        var index = data.startIndex
        let inlineCount = getLongValue(data[index...(index + 3)])
        index += 4
        if doLog {
            log("\(inlineCount) Inline entities detected:")
        }

        var blocks: [PsionWord5Block] = []
        var debugCharCount = 0
        for _ in 0..<inlineCount {
            let startIndex = index
            var block = PsionWord5Block()

            // Get the inline object type (B)
            block.type = Int(data[index])
            index += 1

            block.count = getLongValue(data[index...(index + 3)])
            index += 4
            debugCharCount += block.count

            // Get the Emphasis list (LListB) byte count
            let (emphasis, emphasisDelta) = decodeWordFiveEmphasis(data[index..<data.endIndex], doLog)
            block.emphasis = emphasis
            index += emphasisDelta

            // Embedded object geometry -- ATM these are not used
            if block.type == 1 {
                let id = getLongValue(data[index...(index + 3)])
                index += 4
                let offset = getLongValue(data[index...(index + 3)])
                index += 4
                let hlength = getLongValue(data[index...(index + 3)])
                index += 4
                let vlength = getLongValue(data[index...(index + 3)])
                index += 4
            }

            blocks.append(block)
            if doLog {
                log("  Inline entity of type: \(block.type == 0x01 ? "Embedded Object" : "Emphasis"), characters: \(block.count) at \(String(format: "0x%08x", startIndex))")
            }
        }

        print("DEBUG TEXT COUNT: \(debugCharCount)")
        return (blocks, index - data.startIndex)
    }


    /**
     Parse the Word 5 file bytes' Page Layout section to gather the document
     header and footer. UNFINISHED

     FROM 0.6.0

     - Parameters:
        - data:    A slice of the loaded file bytes.
        - offsets: A structure holding the Word 5 section offsets.

     - Returns: An array of internal Paragraph objects contain the header and footer.

     */
    private static func decodeWordFiveHeaders(_ data: ArraySlice<UInt8>, _ offsets: PsionWord5RecordOffsets, _ doLog: Bool = false) -> [Paragraph] {

        var headers: [Paragraph] = []
        // Set the index to the start of the Header and Footer record
        var index = data.startIndex + offsets.pageLayout.start + PsionWord5Constants.HeaderRecordPageLayoutOffset
        for _ in 0..<2 {
            if data[index] == 0x01 {
                // There is header/footer text.
                // Move past next five bytes
                index += 5

                // Get the base style...
                let baseStyle: PsionWord5Style
                let (style, styleDelta) = decodeWordFiveStyle(data[index..<data.endIndex], doLog)
                index += styleDelta
                if let s = style {
                    baseStyle = s
                } else {
                    baseStyle = PsionWord5Style()
                }

                // and the base emphasis...
                let baseEmphasis: PsionWord5Emphasis
                let (emphasis, emphasisDelta) = decodeWordFiveEmphasis(data[index..<data.endIndex], doLog)
                index += emphasisDelta
                if let e = emphasis {
                    baseEmphasis = e
                } else {
                    baseEmphasis = PsionWord5Emphasis()
                }

                // Get the ID of the TextEd sub-section
                if getLongValue(data[index...(index + 3)]) != 0x1000005C {
                    // Failed the TextEd sub-section ID check
                    headers.append(Paragraph())
                    continue
                }

                // Get the Jump-table entries
                // We don't care about the first two, so we jump forward
                // to get the offset of a Text Format section that may
                // indicate header/footer format customisation
                index += 20
                if getLongValue(data[index...(index + 3)]) != 0x10000066 {
                    // Failed the Text Replacement sub-section ID check
                    headers.append(Paragraph())
                    continue
                }

                index += 4
                let textFormatOffset = getLongValue(data[index...(index + 3)])
                index += 4

                // At the TextEd sub-section Text. It's an XListB
                let (textByteCount, lengthDelta) = getExtraValue(data[index...(index + 3)])
                index += lengthDelta
                var para = Paragraph()
                var span = Span()
                span.text = decodeWordFiveText(data[index..<(index + textByteCount)])

                /*
                if textFormatOffset != 0x00000000 {
                    // There is further formatting to apply...
                    // ...but not yet
                }
                 */

                para.spans.append(span)
                headers.append(para)
            } else {
                headers.append(Paragraph())
            }
        }

        return headers
    }


    /**
     Gather Style Code bytes into a PsionWord5Style record.

     FROM 0.6.0

     - Parameters:
        - data:  A slice of the loaded file bytes.
        - doLog: Should log messages be issued?

     - Returns: A style record and the number of bytes the source data occupied,
                or `nil` and `4` if there is no style record.

     */
    private static func decodeWordFiveStyle(_ data: ArraySlice<UInt8>, _ doLog: Bool = false) -> (PsionWord5Style?, Int) {

        // Get the Style Code list (LListB) byte count
        var index = data.startIndex
        let codeListBytes = getLongValue(data[index...(index + 3)])
        index += 4

        if codeListBytes > 0 {
            var style = PsionWord5Style()
            let endIndex = index + codeListBytes
            while index < endIndex {
                let codeBytes = decodeWordFiveStyleCodes(data[index..<data.endIndex], &style)
                if codeBytes == -1 {
                    if doLog {
                        warning("    Bad Style Code detected at \(String(format:"%04x", index))")
                    }
                    break
                }

                index += codeBytes
            }

            return (style, index - data.startIndex)
        }

        // NO STYLE
        return (nil, 4)
    }


    /**
     Gather Emphasis Code bytes into a PsionWord5Emphasis record.

     FROM 0.6.0

     - Parameters:
        - data:  A slice of the loaded file bytes.
        - doLog: Should log messages be issued?

     - Returns: An emphasis record and the number of bytes the source data occupied,
                or `nil` and `4` if there is no emphasis record.

     */
    private static func decodeWordFiveEmphasis(_ data: ArraySlice<UInt8>, _ doLog: Bool = false) -> (PsionWord5Emphasis?, Int) {

        // Get the Emphasis Code list (LListB) byte count
        var index = data.startIndex
        let codeListBytes = getLongValue(data[index...(index + 3)])
        index += 4

        if codeListBytes > 0 {
            var emphasis = PsionWord5Emphasis()
            let endIndex = index + codeListBytes
            while index < endIndex {
                let codeBytes = decodeWordFiveEmphasisCodes(data[index..<data.endIndex], &emphasis)
                if codeBytes == -1 {
                    if doLog {
                        warning("    Bad Emphasis Code detected at \(String(format:"0x%04x", index))")
                    }
                    break
                }

                index += codeBytes
            }

            return (emphasis, index - data.startIndex)
        }

        // NO EMPHASIS
        return (nil, 4)
    }


    /**
     Append a style record element to an existing PsionWord5Style instance.
     The first byte is the element type, the following n bytes are the emphasis data,
     where n depends solely on the type.

     FROM 0.6.0

     - Parameters:
        - data:  A slice of the loaded Word 5 file bytes.
        - style: A pointer to the PsionWord5Style instance to be updated.

     - Returns: The number of bytes consumed: the type byte + data size, or `-1` on error.
     */
    private static func decodeWordFiveStyleCodes(_ data: ArraySlice<UInt8>, _ style: inout PsionWord5Style) -> Int {

        // First read the code
        switch data[data.startIndex] {
            // Now read the data bytes according to type
            case 1:
                style.backgroundColour = String(format: "%02X%02X%02X", data.startIndex + 1, data.startIndex + 2, data.startIndex + 3)
                return 4
            case 2:
                style.leftIndent = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 3:
                style.rightIndent = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 4:
                style.firstIndent = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 5:
                style.alignment = PsionWord5Alignment(rawValue: data[data.startIndex + 1]) ?? .left
                return 2
            case 6:
                style.vertical = PsionWord5Alignment(rawValue: data[data.startIndex + 1] + 4) ?? .verticalTop
                return 2
            case 7:
                style.lineSpacing = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 8:
                style.lineSpacingIsExact = data[data.startIndex + 1] == 0x01
                return 2
            case 9:
                style.before = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 10:
                style.after = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 11:
                style.keepOnPage = data[data.startIndex + 1] == 0x01
                return 2
            case 12:
                style.keepTogether = data[data.startIndex + 1] == 0x01
                return 2
            case 13:
                style.nextPage = data[data.startIndex + 1] == 0x01
                return 2
            case 14:
                style.allowWidows = data[data.startIndex + 1] == 0x01
                return 2
            case 15:
                style.wrapSheetData = data[data.startIndex + 1] == 0x01
                return 2
            case 16:
                var border = style.borders
                border.textOffset = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 17:
                var border = style.borders
                border.top = decodeWordFiveBorder(data[(data.startIndex + 1)...(data.startIndex + 9)])
                return 10
            case 18:
                var border = style.borders
                border.bottom = decodeWordFiveBorder(data[(data.startIndex + 1)...(data.startIndex + 9)])
                return 10
            case 19:
                var border = style.borders
                border.left = decodeWordFiveBorder(data[(data.startIndex + 1)...(data.startIndex + 9)])
                return 10
            case 20:
                var border = style.borders
                border.right = decodeWordFiveBorder(data[(data.startIndex + 1)...(data.startIndex + 9)])
                return 10
            case 21:
                // Bullet record (BListB)
                let (bullet, byteCount) = decodeWordFiveBullet(data[(data.startIndex + 1)..<data.endIndex])
                style.bullets.append(bullet)
                return byteCount + 1
            case 22:
                style.tabInterval = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 23:
                style.tabs.append(decodeWordFiveTab(data[(data.startIndex + 1)...(data.startIndex + 5)]))
                return 6
            default:
                break
        }

        // ERROR
        return -1
    }


    /**
     Append an emphasis record element to an existing PsionWord5Emphasis instance.
     The first byte is the element type, the following n bytes are the emphasis data,
     where n depends solely on the type.

     FROM 0.6.0

     - Parameters:
        - data:     A slice of the loaded file bytes.
        - emphasis: A pointer to the PsionWord5Emphasis instance to be updated.

     - Returns: The number of bytes consumed: the type byte + data size, or `-1` on error.
     */
    private static func decodeWordFiveEmphasisCodes(_ data: ArraySlice<UInt8>, _ emphasis: inout PsionWord5Emphasis) -> Int {

        switch data[data.startIndex] {
            case 24, 35, 36:
                // We don't care about these (see the Docs for their values)
                return 2
            case 25:
                emphasis.colour = String(format: "%02X%02X%02X", data[data.startIndex + 1], data[data.startIndex + 2], data[data.startIndex + 3])
                return 4
            case 26:
                // We don't care about this (see the Docs for its value)
                return 4
            case 27:
                emphasis.reverseText = data[data.startIndex + 1] != 0
                return 2
            case 28:
                emphasis.fontSize = Double(getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])) / PsionWord5Constants.FontSizeDivisor
                return 5
            case 29:
                emphasis.italic = data[data.startIndex + 1] != 0
                return 2
            case 30:
                emphasis.bold = data[data.startIndex + 1] != 0
                return 2
            case 31:
                emphasis.baseline = PsionWord5TabBaseline(rawValue: data[data.startIndex + 1]) ?? .none
                return 2
            case 32:
                emphasis.underline = data[data.startIndex + 1] != 0
                return 2
            case 33:
                emphasis.strikethrough = data[data.startIndex + 1] != 0
                return 2
            case 34:
                let (font, delta) = decodeWordFiveFont(data[(data.startIndex + 1)..<data.endIndex])
                emphasis.font = font
                return delta + 1
            default:
                break
        }

        // ERROR
        return -1
    }


    /**
     Convert a Psion Word 5 border record into a word2text structure.

     FROM 0.6.0

     - Parameters:
        - data: A slice of bytes from the loaded Word 5 file.

     - Returns: A line object.
     */
    private static func decodeWordFiveBorder(_ data: ArraySlice<UInt8>) -> PsionWord5Line {

        var line = PsionWord5Line()
        line.type = PsionWord5LineType(rawValue: data[data.startIndex]) ?? .none
        line.thickness = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
        line.colour = String(format: "%02X%02X%02X", data.startIndex + 5, data.startIndex + 6, data.startIndex + 7)
        return line
    }


    /**
     Convert a Psion Word 5 bullet record into a word2text structure.

     FROM 0.6.0

     - Parameters:
        - data: A slice of bytes from the loaded Word 5 file.

     - Returns: A bullet object and the number of bytes its Word 5 record consumes.
     */
    private static func decodeWordFiveBullet(_ data: ArraySlice<UInt8>) -> (PsionWord5Bullet, Int) {

        let recordBytes = Int(data[data.startIndex])
        var bullet = PsionWord5Bullet()
        bullet.fontSize = Double(getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])) / PsionWord5Constants.FontSizeDivisor
        bullet.bullet = Int(data[data.startIndex + 5]).asciiString
        bullet.postIndent = data[data.startIndex + 6] != 0
        bullet.colour = String(format: "%02X%02X%02X", data.startIndex + 7, data.startIndex + 8, data.startIndex + 9)
        let (font, _) = decodeWordFiveFont(data[(data.startIndex + 10)..<data.endIndex])
        bullet.font = font
        return (bullet, recordBytes + 1)
    }


    /**
     Convert a (fixed size) Psion Word 5 tab record into a word2text structure.

     FROM 0.6.0

     - Parameters:
        - data: A slice of bytes from the loaded Word 5 file.

     - Returns: A tab object.
     */
    private static func decodeWordFiveTab(_ data: ArraySlice<UInt8>) -> PsionWord5Tab {

        var tab = PsionWord5Tab()
        tab.indent = getLongValue(data[data.startIndex...(data.startIndex + 3)])
        tab.type = PsionWord5TabType(rawValue: data[data.startIndex + 4]) ?? .left
        return tab
    }


    /**
     Get the font type from the font record. We largely don't care about the font,
     but we do need to determine the (variable) number of bytes it comprises.

     FROM 0.6.0

     - Parameters:
        - data:     A slice of the loaded file bytes.

     - Returns: A PsionWord5Font value and the number of bytes consumed.
     */
    private static func decodeWordFiveFont(_ data: ArraySlice<UInt8>) -> (PsionWord5Font, Int) {

        let nameCount = Int(data[data.startIndex])
        let code = data[data.startIndex + nameCount]
        return (PsionWord5Font(rawValue: code) ?? .swiss, nameCount + 1)
    }


    /**
     Decode Psion Word text bytes.

     FROM 0.6.0

     - Parameters:
        - bytes: The bytes to decode.

     - Returns: The decoded string.
     */
    private static func decodeWordFiveText(_ bytes: ArraySlice<UInt8>) -> String {

        var scalars = String.UnicodeScalarView()
        for byte in bytes {
            switch byte {
                case 0x06:
                    // Paragraph separator
                    scalars.append("\n")
                case 0x07:
                    // New line -- replace with a space
                    scalars.append(" ")
                case 0x8:
                    // Hard page -- replace with two CRs for now
                    scalars.append("\n")
                    scalars.append("\n")
                case 0x09:
                    // Tab
                    scalars.append("\t")
                case 0x0A:
                    // Unbreakable tab
                    scalars.append(" ")
                    scalars.append(" ")
                    scalars.append(" ")
                    scalars.append(" ")
                case 0x0B:
                    // Hard hyphen
                    scalars.append("-")
                case 0x0C:
                    // Soft hyphen
                    scalars.append("\u{00AD}")
                case 0x0F, 0x10:
                    // Unbreakable space
                    scalars.append("\u{00A0}")
                default:
                    // 0x00-0x7F match their Unicode values
                    scalars.append(Unicode.Scalar(byte))
            }
        }

        return String(scalars)
    }


    // MARK: - Value Decoders

    /**
     Read a 16-bit little endian value from the Word 3 or 5 file bytes.

     - Parameters:
        - data: A slice of 2 bytes from the loaded Word 5 file.

     - Returns: The value as an integer, or -1 on error.
     */
    internal static func getWordValue(_ data: ArraySlice<UInt8>) -> Int {

        // Make sure data slice is correctly dimensioned
        if data.isEmpty || data.count == 1 {
            return -1
        }

        return Int(data[data.startIndex]) + (Int(data[data.startIndex + 1]) << 8)
    }


    /**
     Read a 32-bit little endian value from the Word 5 file bytes.

     - Parameters:
        - data: A slice of 4 bytes from the loaded Word 5 file.

     - Returns: The value as an integer, or -1 on error.
     */
    internal static func getLongValue(_ data: ArraySlice<UInt8>) -> Int {

        // Make sure data slice is correctly dimensioned
        if data.isEmpty || data.count < 4 {
            return -1
        }

        return Int(data[data.startIndex]) + (Int(data[data.startIndex + 1]) << 8) + (Int(data[data.startIndex + 2]) << 16) + (Int(data[data.startIndex + 3]) << 24)
    }


    /**
     Decode a Word 5 eXtra-encoded length value. Consumes 1, 2 or 4 bytes.

     Length described        Indicator length       Value of indicator    How to recognize
     00000000 - 0000007F     B                      2 * length            First byte & 01 == 00
     00000080 - 00003FFF     W                      4 * length + 1        First byte & 03 == 01
     00004000 - 1FFFFFFF     L                      8 * length + 3        First byte & 07 == 03

     FROM 0.6.0

     - Parameters:
        - data: A slice of 4 bytes from the loaded Word 5 file.

     - Returns: The encoded value and the number of file bytes used to record it,
                or `-1` and `-1` on error.
     */
    internal static func getExtraValue(_ data: ArraySlice<UInt8>) -> (Int, Int) {

        let first = data[data.startIndex]
        if first & 0x01 == 0x00 {
            // Byte indicates length
            return (Int(first) / 2, 1)
        } else if first & 0x03 == 0x01 {
            // Word indicates length
            let indicator = getWordValue(data[(data.startIndex)...(data.startIndex + 1)])
            return ((indicator - 1) / 4, 2)
        } else if first & 0x07 == 0x03 {
            // Long indicates length
            let indicator = getLongValue(data[(data.startIndex)...(data.startIndex + 3)])
            return ((indicator - 1) / 8, 4)
        }

        // ERROR
        return (-1, -1)
    }


    /**
     Decode a Word 5 Special-encoded value. Consumes 1 or 2 bytes.

     Length described        Length of indicator    Value of indicator      How to recognize
     00000000 - 0000003F     B                      4 * length + 2          First byte & 03 == 02
     00000080 - 00001FFF     W                      8 * length + 5          First byte & 07 == 05

     FROM 0.6.0

     - Parameters:
        - data: A slice of 2 bytes from the loaded Word 5 file.

     - Returns: The encoded value and the number of file bytes used to record it,
                or `-1` and `-1` on error.
     */
    internal static func getSpecialValue(_ data: ArraySlice<UInt8>) -> (Int, Int) {

        let first = data[data.startIndex]
        if first & 0x03 == 0x02 {
            // Byte indicates length
            let indicator = Int(first)
            return ((indicator - 2) / 4, 1)
        } else if first & 0x07 == 0x05 {
            // Word indicates length
            let indicator = getWordValue(data[(data.startIndex)...(data.startIndex + 1)])
            return ((indicator - 5) / 8, 2)
        }

        // ERROR
        return (-1, -1)
    }


    /**
     Convert a sequence of text bytes to a modern string, decoding Psion characters.
     Strings are SListBs.

     FROM 0.6.0

     - Parameters:
        - data: A slice of bytes from the loaded Word 5 file.

     - Returns: The string and the number of file bytes used to record it,
                or an empty string and `-1` on error.
     */
    internal static func getStringValue(_ data: ArraySlice<UInt8>) -> (String, Int) {

        var index = data.startIndex

        // Get the 1-2 byte Special-encoded string length
        let (stringSize, length) = getSpecialValue(data[index...(index + 1)])
        index += length
        guard length != -1 else { return ("", -1) }
        guard index + stringSize <= data.endIndex else { return ("", -1) }

        // Get the string itself
        return (decodeWordFiveText(data[index..<(index + stringSize)]), index + stringSize - data.startIndex)
    }

}
