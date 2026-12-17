/*
    word2text
    word_to_document.swift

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

    /**
     Build a Document from a loaded Psion Word 3 or 5 file.
     Dispatcher for the format-specific converter functions.

     - Parameters:
        - source:     The loaded Word 3 or 5 file bytes.
        - sourceType: The type of Psion Word file.
        - settings:   The conversion settings.

     - Returns: A Result containing the converted Document (success) or a ProcessError (failure).
     */
    internal static func makeDocument(from source: Data, ofType sourceType: ContentType, _ settings: Settings) -> DocumentResult {

        switch sourceType {
            case .word3:
                return makeDocumentFromWordThree(source, settings)
            case .word5:
                return makeDocumentFromWordFive(source, settings)
            default:
                return .failure(ProcessError(code: .badConversionSource))
        }
    }


    // MARK: - Primary Conversion Functions

    /**
     Convert a Psion Word 3 file to internal Document format.

     - Parameters:
        - source:     The loaded Word 3 file bytes.
        - settings:   The conversion settings.

     - Returns: A Result containing the converted Document (success) or a ProcessError (failure).
     */
    private static func makeDocumentFromWordThree(_ source: Data, _ settings: Settings) -> DocumentResult {

        let wordData = [UInt8](source)
        var byteIndex = PsionWord3Constants.HeaderLength
        var textBytes: [UInt8] = []
        var outerText: [String] = ["", ""]
        var styles: [String:PsionWord3Style] = [:]
        var emphases: [String:PsionWord3Style] = [:]
        var blocks: [PsionWord3FormatBlock] = []
        var document = Document()

        // Check minimum file size: enough bytes to at least check the preamble
        if wordData.count < PsionWord3Constants.PreambleLength {
            return .failure(ProcessError(code: .badWord3FileType))
        }

        // Check the data preamble (C String of up to 15 chars plus `NUL`)
        let preamble = String(decoding: wordData[0..<PsionWord3Constants.PreambleBytesLastIndex], as: UTF8.self)
        if preamble != "PSIONWPDATAFILE" || wordData.count < PsionWord3Constants.HeaderLength {
            // TODO Report actual file type
            return .failure(ProcessError(code: .badWord3FileType))
        }

        // Check for encrypted files: look at file bytes 16 and 17
        // NOTE We can't handle these yet as the decode algorithm remains unknown
        if getWordValue(wordData[PsionWord3Constants.EncryptionBytesFirstIndex..<PsionWord3Constants.EncryptionBytesLastIndex]) == PsionWord3Constants.EncryptionMarker {
            return .failure(ProcessError(code: .word3FileEncrypted))
        }

        // Iterate over the file's bytes to extract the records
        var recordCounter: UInt16 = 0
        while byteIndex < wordData.count - PsionWord3Constants.RecordHeaderLength {
            // Get the 16-bit record type and 16-bit data length
            let rawRecordType = getWordValue(wordData[byteIndex..<byteIndex + 2])
            let recordType = PsionWord3RecordType(rawValue: rawRecordType) ?? .unknown
            let recordDataLength = getWordValue(wordData[byteIndex + 2..<byteIndex + 4])

            // Move index to start of record
            byteIndex += PsionWord3Constants.RecordHeaderLength

            // Make sure the whole record is present: a truncated file may end part-way through one
            guard byteIndex + recordDataLength <= wordData.count else {
                var error = ProcessError(code: .badWord3FileTruncated)
                error.text = "Word file is truncated (record at \(String(format: "0x%04x", arguments: [byteIndex - PsionWord3Constants.RecordHeaderLength])) needs \(recordDataLength) bytes, but only \(wordData.count - byteIndex) remain)"
                return .failure(error)
            }

            if settings.showInfo && recordType != .unknown {
                let recordTypeName = PsionWord3Constants.RecordTypes[recordType.rawValue - 1]
                log("Record of type \(recordTypeName) found at offset \(String(format: "0x%04x", arguments: [byteIndex - PsionWord3Constants.RecordHeaderLength])). Size: \(recordDataLength) bytes")
            }

            // Process the current record
            switch recordType {
                case .fileInfo:
                    // We don't care about this beyond its size
                    if recordDataLength != PsionWord3Constants.FileInfoRecordLength {
                        var error = ProcessError(code: .badWord3RecordLengthFileInfo)
                        error.text = "Bad file info record size (\(recordDataLength) not \(PsionWord3Constants.FileInfoRecordLength) bytes)"
                        return .failure(error)
                    }
                case .printerConfig:
                    // We don't care about this beyond its size
                    if recordDataLength != PsionWord3Constants.PrinterConfigRecordLength {
                        var error = ProcessError(code: .badWord3RecordLengthPrinterConfig)
                        error.text = "Bad printer config record size (\(recordDataLength) not \(PsionWord3Constants.PrinterConfigRecordLength) bytes)"
                        return .failure(error)
                    }
                case .printerDriver:
                    // We don't care about this
                    break
                case .headerText:
                    fallthrough
                case .footerText:
                    // Index in strings store is 0 for header, 1 for footer
                    let index = recordType.rawValue - PsionWord3RecordType.headerText.rawValue
                    outerText[index] = decodeWord3OuterText(wordData[byteIndex..<byteIndex + recordDataLength], index == 0, settings)
                case .styleDefinition:
                    // Check the fixed size
                    if recordDataLength != PsionWord3Constants.StyleRecordLength {
                        var error = ProcessError(code: .badWord3RecordLengthStyleDefinition)
                        error.text = "Bad style definition record size (\(recordDataLength) not \(PsionWord3Constants.StyleRecordLength) bytes)"
                        return .failure(error)
                    }

                    let style = decodeWord3Style(wordData[byteIndex..<byteIndex + PsionWord3Constants.StyleRecordLength], true, settings)
                    styles[style.code] = style
                case .emphasisDefinition:
                    // Check the fixed size
                    if recordDataLength != PsionWord3Constants.EmphasisRecordLength {
                        var error = ProcessError(code: .badWord3RecordLengthEmphasisDefinition)
                        error.text = "Bad emphasis definition record size (\(recordDataLength)) not \(PsionWord3Constants.EmphasisRecordLength) bytes"
                        return .failure(error)
                    }

                    let emphasis = decodeWord3Style(wordData[byteIndex..<byteIndex + PsionWord3Constants.EmphasisRecordLength], false, settings)
                    emphases[emphasis.code] = emphasis
                case .bodyText:
                    // Keep the raw CP 850 bytes: they are decoded per span in `makeParagraphs()`.
                    // NOTE No bytes are removed or replaced here, so the block ranges remain valid
                    textBytes = Array(wordData[byteIndex..<byteIndex + recordDataLength])
                    if settings.showInfo {
                        log("  Body text length \(textBytes.count) byte\(textBytes.count == 1 ? "" : "s")")
                    }
                case .blockInfo:
                    blocks = decodeWord3StyleBlocks(wordData[byteIndex..<wordData.endIndex], textBytes.count, settings)
                    // Set each block's style and emphasis according to the codes.
                    // NOTE We loop this way so we don't change copy-on-write array members.
                    for index in blocks.indices {
                        blocks[index].style = styles[blocks[index].styleCode]
                        blocks[index].emphasis = emphases[blocks[index].emphasisCode]
                    }
                case .unknown:
                    var error = ProcessError(code: .badWord3RecordType)
                    error.text = "Bad Word file record type \(rawRecordType) at \(String(format: "0x%04x", arguments: [byteIndex - PsionWord3Constants.RecordHeaderLength]))"
                    return .failure(error)
            }

            recordCounter |= (1 << recordType.rawValue)
            byteIndex += recordDataLength
        }

        // Check we have at least one of every record
        if recordCounter != PsionWord3Constants.RecordTotal {
            // Processing ended, but without a complete set of records
            return .failure(ProcessError(code: .badWord3FileMissingRecords))
        }

        // Assemble the Document from the decoded text, blocks, styles and emphases
        document.paragraphs = makeParagraphs(textBytes, blocks)

        // Add the header and foot if requested to do so
        if settings.word3.includeHeaders {
            document.header = Paragraph(spans: [Span(text: outerText[0])])
            document.footer = Paragraph(spans: [Span(text: outerText[1])])
        }

        return .success(document)
    }


    /**
     Convert a Psion Word 5 file to internal Document format.

     FROM 0.6.0

     - Parameters:
        - source:     The loaded Word 5 file bytes.
        - settings:   The conversion settings.

     - Returns: A Result containing the converted Document (success) or a ProcessError (failure).
     */
    private static func makeDocumentFromWordFive(_ source: Data, _ settings: Settings) -> DocumentResult {

        let wordData = [UInt8](source)

        // Check minimum file size: enough bytes to at least check the preamble
        if wordData.count <= PsionWord3Constants.PreambleLength {
            return .failure(ProcessError(code: .badWord5FileType))
        }

        // Get Key Sections
        // NOTE Header should have already been validated - it's how we know we have a Word 5 file
        let sectionTableOffset = getLongValue(wordData[PsionWord5Constants.SectionTableOffset..<PsionWord5Constants.SectionTableOffset + 4])
        if sectionTableOffset >= wordData.count {
            return .failure(ProcessError(code: .badWord5FileType))
        }

        // Get the number of ID:Offset pairs, and check there's room in the file
        // for the full section table
        let sectionPairsCount = wordData[sectionTableOffset]
        if sectionTableOffset + 1 + Int(Int(sectionPairsCount / 2) ) >= wordData.count {
            return .failure(ProcessError(code: .badWord5FileType))
        }
        if settings.showInfo {
            log("Word 5 Section Table lists \(sectionPairsCount / 2) sections at \(String(format:"0x%08x", sectionTableOffset))")
        }

        // Step through the section table, reading each ID and its offset value and storing them
        var index = sectionTableOffset + 1
        var offsets = PsionWord5RecordOffsets()
        while index < wordData.count {
            let sectionId = getLongValue(wordData[index..<index + 4])
            let sectionType = PsionWord5RecordType(rawValue: UInt32(sectionId)) ?? .password
            if sectionType == .password {
                // There's a Password section, so the text is encrypted -- this is not supported
                return .failure(ProcessError(code: .word5FileEncrypted))
            }

            let sectionOffset = getLongValue(wordData[(index + 4)..<index + 8])
            switch sectionType {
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

        let (definedStyle, value) = decodeWord5Styles(wordData[offsets.styles.start..<offsets.styles.end], settings.showInfo)

        // Assemble the internal document
        var document = Document()
        document.paragraphs = makeParagraphsFive(wordData[...], offsets, settings.showInfo)
        if document.paragraphs.count == 0 {
            return .failure(ProcessError(code: .badWord5FileType))
        }

        // Append the header and footer, if present and requested
        if settings.word5.includeHeaders {
            let outerText = decodeWord5Headers(wordData[...], offsets, settings.showInfo)
            document.header = outerText[0]
            document.footer = outerText[1]
        }

        return .success(document)
    }


    // MARK: - Conversion Helper Functions

    /**
     Convert Word Blocks into a sequence of Paragraphs.
     Paragraphs map to Word paragraphs, i.e., text of a given style, ending in `0`.
     Paragraphs contain Spans, i.e., text of a given emphasis within a paragraph.
     Word Blocks are text units of a given style and emphasis, so 1 Span = 1 Block, 1 Paragraph = x Blocks

     FROM 0.5.0

     - Parameters:
        - rawText: The body text as raw CP 850 bytes, unmodified from the file.
        - blocks:  The block formatting data extracted from the document.

     - Returns: The document's paragraphs, with their text decoded to Unicode.
     */
    private static func makeParagraphs(_ rawText: [UInt8], _ blocks: [PsionWord3FormatBlock]) -> [Paragraph] {

        var paragraphs: [Paragraph] = []
        var currentParagraph = Paragraph()
        for block in blocks {
            // Check block size (negative size/extends beyond the raw text bytes)
            guard block.startIndex <= block.endIndex && block.endIndex < rawText.count else { continue }

            // Get a span's text, minus the `0` paragraph separator if the block ends a paragraph
            let isParagraphEnd = rawText[block.endIndex] == PsionWord3Constants.ParagraphMarker
            let spanBytes = isParagraphEnd ? rawText[block.startIndex..<block.endIndex] : rawText[block.startIndex...block.endIndex]
            var span = Span()
            span.text = decodeWord3Text(spanBytes)

            if let emphasis = block.emphasis {
                if emphasis.bold {
                    span.type.insert(.bold)
                }

                if emphasis.italic {
                    span.type.insert(.italic)
                }

                if emphasis.subScript {
                    span.type.insert(.subScript)
                }

                if emphasis.superScript {
                    span.type.insert(.superScript)
                }

                if emphasis.underlined {
                    span.type.insert(.underline)
                }
            }

            currentParagraph.spans.append(span)

            if currentParagraph.spans.count == 1 {
                // A paragraph's style is set by its first block
                currentParagraph.type = paragraphType(fromWord3StyleCode: block.styleCode)
                currentParagraph.word3Style = block.style
            }

            if isParagraphEnd {
                // Store the current para and prep the next one
                paragraphs.append(removeListMarker(from: currentParagraph))
                currentParagraph = Paragraph()
            }
        }

        // Catch a final paragraph that lacks a Psion Word end-of-para marker
        if !currentParagraph.spans.isEmpty {
            paragraphs.append(removeListMarker(from: currentParagraph))
        }

        return paragraphs
    }


    /**
     Remove the bullet or number that Word 3 list items carry as part of their text,
     eg. `·<TAB>` or `12.<TAB>`, and record it in the paragraph's type instead.

     The marker may be split across spans, eg. if only the number is bold, so it is
     located in the paragraph's combined text then removed span by span. Paragraphs
     that aren't list items, or which have no marker, are returned unchanged.

     FROM 0.5.0

     - Parameters:
        - paragraph: The paragraph to process.

     - Returns: The paragraph without its list marker.
     */
    private static func removeListMarker(from paragraph: Paragraph) -> Paragraph {

        let text = Array(paragraph.spans.map { $0.text }.joined())
        var markerLength = 0
        var result = paragraph

        switch paragraph.type {
            case .bulletItem(let level, _):
                // A bullet is any single non-alphanumeric, non-space character followed by a tab
                guard text.count >= 2, text[1] == "\t" else {
                    return paragraph
                }
                let bullet = text[0]
                guard !bullet.isLetter && !bullet.isNumber && !bullet.isWhitespace else {
                    return paragraph
                }
                result.type = .bulletItem(level: level, bullet: bullet)
                markerLength = 2
            case .numberItem(let level, _):
                // A number is one or more digits, then `.` or `)`, then a tab or space
                let digits = text.prefix(while: { $0.isASCII && $0.isNumber })
                guard !digits.isEmpty, text.count >= digits.count + 2, text[digits.count] == "." || text[digits.count] == ")",
                        text[digits.count + 1] == "\t" || text[digits.count + 1] == " ", let number = Int(String(digits)) else {
                    return paragraph
                }
                result.type = .numberItem(level: level, number: number)
                markerLength = digits.count + 2
            case .body, .heading:
                return paragraph
        }

        // Remove the marker's characters from the leading span(s), dropping any left empty
        var spans: [Span] = []
        for var span in result.spans {
            if markerLength > 0 {
                let removed = min(markerLength, span.text.count)
                span.text = String(span.text.dropFirst(removed))
                markerLength -= removed
                if span.text.isEmpty {
                    continue
                }
            }

            spans.append(span)
        }

        result.spans = spans
        return result
    }


    static func makeParagraphsFive(_ wordData: ArraySlice<UInt8>, _ offsets: PsionWord5RecordOffsets, _ doLog: Bool = false) -> [Paragraph] {

        // Get the section limits
        //let stylesStart = offsets.styles.start
        //let stylesEnd = offsets.styles.end
        let textStart = offsets.text.start
        let textEnd = offsets.text.end
        let layoutStart = offsets.textFormat.start
        let layoutEnd = offsets.textFormat.end

        // DECODE TEXT LAYOUT SECTION
        // Determine whether the subsequent entries contain style references or not
        let hasStyles = getWordValue(wordData[layoutStart...(layoutStart + 1)]) != 0

        // Get the Paragraph Type List (BListE) records
        var index = layoutStart + 2
        let (paragraphTypes, paraDelta) = decodeWord5BlockTypes(wordData[index..<layoutEnd], hasStyles, doLog)
        index += paraDelta

        // Get the Paragraph Element list (LListE) records
        let (wordParagraphs, elementDelta) = decodeWord5Blocks(wordData[index..<layoutEnd], hasStyles, doLog)
        index += elementDelta

        // Get the Inline List (LListE) records
        let (inlines, _) = decoodeWord5Inlines(wordData[index..<layoutEnd], hasStyles, doLog)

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
        for block in wordParagraphs {
            var currentParagraph = Paragraph()

            // If the block type is zero (TBD) this appears to indicate the use of emphases
            // NOTE There can ONLY be two or more
            if block.type == 0 && block.inlineCount > 1 {
                var emphasisCount = 0
                var emphasisIndex = 0
                // Run over the unused emphases (the records are in order)
                for i in emphasisStart..<inlines.count {
                    // For each emphasis within this block (determined by matching character counts)
                    // make a Span for each containg its referenced text...
                    let subblock = inlines[i]
                    let baseBytes = textBytes[(textIndex + emphasisIndex)..<(textIndex + emphasisIndex + subblock.count)]
                    var span = Span()
                    span.text = decodeWord5Text(baseBytes).trimmingCharacters(in: .newlines)

                    // ...and setting its type according to the emphasis (no emphasis = normal)
                    if let e = subblock.emphasis {
                        span.type = getSpanType(e)
                    }

                    print("DEBUG \(span.text) \(index) \(emphasisIndex)")
                    currentParagraph.spans.append(span)

                    // Because there may be further emphasis on the list which are for subsequent blocks,
                    // store the index of the next emphasis in the list ready for the next run of
                    // emphasized characters.
                    emphasisCount += 1
                    emphasisIndex += subblock.count
                    if emphasisCount >= block.inlineCount {
                        emphasisStart = i + 1
                        break
                    }
                }
            } else {
                // This is unemphasised text, but TODO should be styled. For now just make a plain Span
                var span = Span()
                span.text = decodeWord5Text(textBytes[textIndex..<(textIndex + block.count)]).trimmingCharacters(in: .whitespacesAndNewlines)

                // Assume defined styles for now
                if let style = paragraphTypes[block.type] {
                    if style.styleID == 0xFF {
                        currentParagraph.type = .heading(level: 1)
                    } else if style.styleID == 0xFE {
                        currentParagraph.type = .heading(level: 2)
                    } else if style.styleID == 0xFD {
                        currentParagraph.type = .heading(level: 3)
                    }
                }

                currentParagraph.spans.append(span)
            }

            textIndex += block.count
            paragraphs.append(currentParagraph)
        }

        return paragraphs
    }


    // MARK: - Word 3 Data Decoders

    /**
     Map a Psion Word 3 style code to a paragraph type.

     FROM 0.5.0

     - Parameters:
        - styleCode: A two-character Word 3 style code, eg. `HA` or `B2`.

     - Returns: The matching ParagraphType. Unrecognised codes, including user-defined
                styles, are treated as body text.
     */
    private static func paragraphType(fromWord3StyleCode styleCode: String) -> ParagraphType {

        // Bulleted and numbered lists, levels 1-6
        if let list = PsionWord3Constants.listInfo(styleCode) {
            return list.isBullet ? .bulletItem(level: list.level, bullet: nil) : .numberItem(level: list.level, number: nil)
        }

        // Headings A-F map to levels 1-6
        if styleCode.count == 2 && styleCode.hasPrefix("H"), let last = styleCode.unicodeScalars.last, ("A"..."F").contains(last) {
            return .heading(level: Int(last.value) - Int(("A" as Unicode.Scalar).value) + 1)
        }

        return .body
    }


    /**
     Parse a Psion Word Style or Emphasis record.

     - Parameters:
        - data:     A slice of the word file bytes.
        - isStyle: `true` if the record holds a Style; `false` if it is an Emphasis.
        - settings: File conversion parameters.

     - Returns: A PsionWord3Style containing the record's information.
     */
    internal static func decodeWord3Style(_ data: ArraySlice<UInt8>, _ isStyle: Bool, _ settings: Settings) -> PsionWord3Style {

        var style = PsionWord3Style()

        // Code and name
        let index = data.startIndex
        style.code = String(bytes: data[index..<index + 2], encoding: .windowsCP1252) ?? ""
        style.name = String(decoding: data[index + 2..<index + 18], as: UTF8.self)
        // Find the first nul, if present
        if let range: Range<String.Index> = style.name.range(of: "\0") {
            style.name = String(style.name[..<range.lowerBound])
        }

        if style.name.isEmpty {
            style.name = "Unknown"
        }

        // NOTE Many of these properties are irrelevant to text or even Markdown output, so
        //      I may remove unneeded properties at a later time. Do not rely on their presence!

        // Type
        style.isStyle = ((data[index + 18] & 0x01) == 0)
        style.isUndeletable = ((data[index + 18] & 0x02) > 0)
        style.isDefault = ((data[index + 18] & 0x04) > 0)

        // Font type and size
        style.fontCode = getWordValue(data[index + 20..<index + 22])
        style.fontSize = getWordValue(data[index + 24..<index + 26])

        // Textual properties
        style.underlined = ((data[index + 22] & 0x01) > 0)
        style.bold = ((data[index + 22] & 0x02) > 0)
        style.italic = ((data[index + 22] & 0x04) > 0)
        style.superScript = ((data[index + 22] & 0x08) > 0)
        style.subScript = ((data[index + 22] & 0x10) > 0)

        // Property inheritance
        style.inheritUnderline = ((data[index + 26] & 0x01) > 0)
        style.inheritBold = ((data[index + 26] & 0x02) > 0)
        style.inheritItalic = ((data[index + 26] & 0x04) > 0)
        style.inheritSuperScript = ((data[index + 26] & 0x08) > 0)
        style.inheritSubScript = ((data[index + 26] & 0x10) > 0)

        // The following properties apply to Styles only so exit if it's an Emphasis
        if !style.isStyle {
            if settings.showInfo {
                log("  Emphasis code: \(style.code) (\(style.name))")
            }

            return style
        }

        // Indents
        style.leftIndent = getWordValue(data[index + 28..<index + 30])
        style.rightIndent = getWordValue(data[index + 30..<index + 32])
        style.firstIdent = getWordValue(data[index + 32..<index + 34])

        // Text alignment
        let alignValue: Int = getWordValue(data[index + 34..<index + 36])
        style.alignment = PsionWord3TextAlignment(rawValue: alignValue) ?? .left

        // Spacing values
        style.lineSpacing = getWordValue(data[index + 36..<index + 38])
        style.spaceAbovePara = getWordValue(data[index + 38..<index + 40])
        style.spaceBelowPara = getWordValue(data[index + 40..<index + 42])
        style.spacing.set(data[index + 42])

        // Outline level
        style.outlineLevel = getWordValue(data[index + 44..<index + 46])

        // Tabs
        let tabCount: Int = getWordValue(data[index + 46..<index + 48])
        if tabCount > 0 {
            var tabIndex: Int = index + 48
            for _ in 0..<tabCount {
                style.tabPositions.append(getWordValue(data[tabIndex..<tabIndex + 2]))
                let tabType: Int = getWordValue(data[tabIndex + 2..<tabIndex + 4])
                style.tabTypes.append(PsionWord3TabType(rawValue: tabType) ?? .left)
                tabIndex += 4
            }
        }

        if settings.showInfo {
            log("  Style code: \(style.code) (\(style.name))")
        }

        return style
    }


    /**
     Parse a Psion Word block styling record and extract the formatting blocks.

     - Parameters:
        - data:       A slice of the Word file bytes containing the block formatting data.
        - textLength: The number of bytes in the corresponding body text.
        - settings:   File conversion parameters.

     - Returns: An array of internal style records.
     */
    internal static func decodeWord3StyleBlocks(_ data: ArraySlice<UInt8>, _ textLength: Int, _ settings: Settings) -> [PsionWord3FormatBlock] {

        var blocks: [PsionWord3FormatBlock] = []
        var recordIndex = data.startIndex
        var textIndex = 0

        // FROM 0.5.0
        // Prepare the format string for log output
        let format = "%0\(String(textLength).count)ld"

        // Stop when the text is used up, or when there isn't a whole block unit left to read
        while textIndex < textLength && recordIndex + PsionWord3Constants.BlockUnitLength <= data.endIndex {
            let blockLength = getWordValue(data[recordIndex..<recordIndex + 2])
            let styleCode = decodeWord3Text(data[recordIndex + 2..<recordIndex + 4])
            let emphasisCode = decodeWord3Text(data[recordIndex + 4..<recordIndex + 6])
            recordIndex += PsionWord3Constants.BlockUnitLength

            // Skip empty blocks: they cover no text
            guard blockLength > 0 else {
                continue
            }

            // NOTE The loop condition and the guard ensure that, for every block,
            //      0 <= startIndex <= endIndex <= textLength - 1
            var block = PsionWord3FormatBlock()
            block.styleCode = styleCode
            block.emphasisCode = emphasisCode
            block.startIndex = textIndex
            block.endIndex = min(textIndex + blockLength, textLength) - 1
            blocks.append(block)

            if settings.showInfo {
                let start = String(format: format, arguments: [block.startIndex])
                let end = String(format: format, arguments: [block.endIndex])
                log("  Text bytes range \(start)-\(end) has style code \(styleCode) and emphasis code \(emphasisCode)")
            }

            textIndex += blockLength
        }

        return blocks
    }


    /**
     Decode Psion Word text bytes (CP 850, plus Word's special characters) as a string.
     The inverse of `encodeWord3Text()`.

     Each byte becomes exactly one Unicode scalar -- nothing is dropped -- so character
     positions in the result match byte positions in the source, eg. for block ranges.

     - Parameters:
        - bytes: The bytes to decode.

     - Returns: The decoded string.
     */
    private static func decodeWord3Text(_ bytes: ArraySlice<UInt8>) -> String {

        var scalars = String.UnicodeScalarView()
        for byte in bytes {
            switch byte {
                case 0:
                    // Paragraph separator
                    scalars.append("\n")
                case 7:
                    // Unbreakable hyphen
                    scalars.append("\u{2011}")
                case 14:
                    // Soft hyphen
                    scalars.append("\u{00AD}")
                case 15:
                    // Unbreakable space
                    scalars.append("\u{00A0}")
                case 0x80...0xFF:
                    scalars.append(cp850UpperHalf[Int(byte) - 0x80])
                default:
                    // 0x00-0x7F match their Unicode values
                    scalars.append(Unicode.Scalar(byte))
            }
        }

        return String(scalars)
    }


    /**
     Decode a header or footer record's text.

     - Parameters:
        - data:     A slice of the Word 3 file bytes containing the whole record, including its `NUL` terminator.
        - isHeader: `true` if the record is the header; `false` if it is the footer.
        - settings: File conversion parameters.

     - Returns: The text as a string.
     */
    internal static func decodeWord3OuterText(_ data: ArraySlice<UInt8>, _ isHeader: Bool, _ settings: Settings) -> String {

        // Remove the C String NUL terminator, if present
        let textBytes = data.last == 0 ? data.dropLast() : data
        let outerText = decodeWord3Text(textBytes).trimmingCharacters(in: .whitespacesAndNewlines)

        if settings.showInfo {
            log("  \(isHeader ? "Header" : "Footer") text length \(textBytes.count) byte\(textBytes.count == 1 ? "" : "s")")
        }

        // String is empty (NUL only)?
        return outerText.isEmpty ? (isHeader ? "No header" : "No footer") : outerText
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
    private static func decodeWord5Styles(_ data: ArraySlice<UInt8>, _ doLog: Bool) -> ([Int: PsionWord5FullStyle], Int) {

        var index = data.startIndex
        var styles: [Int: PsionWord5FullStyle] = [:]

        // Get the Normal Style (always ID 0x00)
        var normal = PsionWord5FullStyle()
        normal.id = 0x00

        // Get the Style Code list (LListB) byte count
        let (style, styleDelta) = getWord5Style(data[index..<data.endIndex], doLog)
        normal.style = style
        index += styleDelta

        // Get the Emphasis Code list (LListB) byte count
        let (emphasis, emphasisDelta) = getWord5Emphasis(data[index..<data.endIndex], doLog)
        normal.emphasis = emphasis
        index += emphasisDelta

        normal.hotkey = getLongValue(data[index...(index + 3)]).asciiString
        index += 4

        styles[normal.id] = normal

        // Get the Hotkeys
        // Ignore for now
        var hotkeys: [String] = []
        let keyCount = Int(data[index])
        index += 1
        for _ in 0..<keyCount {
            let key = getLongValue(data[index...(index + 3)])
            hotkeys.append(key != 0 ? key.asciiString : "")
            index += 4
        }

        // Get Other Styles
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

            // Get the outline level
            style.outlineLevel = getLongValue(data[index...(index + 3)])
            index += 4

            // Get the Emphasis Code list (LListB) byte count
            let (semphasis, semphasisDelta) = getWord5Emphasis(data[index..<data.endIndex], doLog)
            style.emphasis = semphasis
            index += semphasisDelta

            // Get the Style Code list (LListB) byte count
            let (sstyle, sstyleDelta) = getWord5Style(data[index..<data.endIndex], doLog)
            style.style = sstyle
            index += sstyleDelta

            styles[style.id] = style

            if doLog {
                log("  Style found: \(style.name), ID: \(String(format: "0x%02X", style.id)) at \(String(format: "0x%08X", startIndex))")
            }
        }

        let testByte = data[index]
        print("DEBUG: TAIL BYTE: \(String(format: "0x%02X", testByte))")
        return (styles, index - data.startIndex)
    }


    /**
     Decode the Text Format section's Block Types sub-section/.

     FROM 0.6.0

     - Parameters:
        - data:     A slice of the loaded file bytes.
        - isStyled: Does the Type contain Style information?
        - doLog:    Should log messages be issued?

     - Returns: A dictionary of type number: Block type data and the number of bytes consumed, or `-1` on error.
     */
     private static func decodeWord5BlockTypes(_ data: ArraySlice<UInt8>, _ isStyled: Bool, _ doLog: Bool) -> ([Int: PsionWord5BlockType], Int) {

        // Get the Block Type list (BListE) record count
        let paraTypeCount = data[data.startIndex]
        guard paraTypeCount > 0 else { return ([:], -1) }
        if doLog {
            log("\(paraTypeCount) Block Types detected:")
        }

        // Iterate over the Block Type records
        var index = data.startIndex + 1
        var paraTypes: [Int: PsionWord5BlockType] = [:]
        for _ in 0..<paraTypeCount {
            let startIndex = index
            var paraType = PsionWord5BlockType()
            paraType.type = getLongValue(data[index...(index + 3)])
            index += 4

            // Get the Style Code list (LListB) byte count
            let (style, styleDelta) = getWord5Style(data[index..<data.endIndex], doLog)
            paraType.style = style
            index += styleDelta

            // Get the Style ID (B) if present
            if isStyled {
                paraType.styleID = Int(data[index])
                index += 1
            }

            // Get the Emphasis Code list (LListB) byte count
            let (emphasis, emphasisDelta) = getWord5Emphasis(data[index..<data.endIndex], doLog)
            paraType.emphasis = emphasis
            index += emphasisDelta

            paraTypes[paraType.type] = paraType
            if doLog {
                log("  Block Type \(paraType.type) with Style ID: \(paraType.styleID != -1 ? String(format:"0x%02X", paraType.styleID): "none") found at \(String(format:"0x%04x", startIndex))")
            }
        }

        return (paraTypes, index - data.startIndex)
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
     private static func decodeWord5Blocks(_ data: ArraySlice<UInt8>, _ isStyled: Bool, _ doLog: Bool) -> ([PsionWord5Block], Int) {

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
                let (style, styleDelta) = getWord5Style(data[index..<data.endIndex], doLog)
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

        print("DEBUG TOTAL CHARS: \(charCount)")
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
     private static func decoodeWord5Inlines(_ data: ArraySlice<UInt8>, _ isStyled: Bool, _ doLog: Bool) -> ([PsionWord5Block], Int){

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
            let (emphasis, emphasisDelta) = getWord5Emphasis(data[index..<data.endIndex], doLog)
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


    private static func decodeWord5Headers(_ data: ArraySlice<UInt8>, _ offsets: PsionWord5RecordOffsets, _ doLog: Bool = false) -> [Paragraph] {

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
                let (style, styleDelta) = getWord5Style(data[index..<data.endIndex], doLog)
                index += styleDelta
                if let s = style {
                    baseStyle = s
                } else {
                    baseStyle = PsionWord5Style()
                }

                // and the base emphasis...
                let baseEmphasis: PsionWord5Emphasis
                let (emphasis, emphasisDelta) = getWord5Emphasis(data[index..<data.endIndex], doLog)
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
                span.text = decodeWord5Text(data[index..<(index + textByteCount)])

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
    private static func getWord5Style(_ data: ArraySlice<UInt8>, _ doLog: Bool = false) -> (PsionWord5Style?, Int) {

        // Get the Style Code list (LListB) byte count
        var index = data.startIndex
        let codeListBytes = getLongValue(data[index...(index + 3)])
        index += 4

        if codeListBytes > 0 {
            var style = PsionWord5Style()
            let endIndex = index + codeListBytes
            while index < endIndex {
                let codeBytes = decodeWord5StyleBytes(data[index..<data.endIndex], &style)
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
                or `nil` and `4` if there is no style record.

     */
    private static func getWord5Emphasis(_ data: ArraySlice<UInt8>, _ doLog: Bool = false) -> (PsionWord5Emphasis?, Int) {

        // Get the Emphasis Code list (LListB) byte count
        var index = data.startIndex
        let codeListBytes = getLongValue(data[index...(index + 3)])
        index += 4

        if codeListBytes > 0 {
            var emphasis = PsionWord5Emphasis()
            let endIndex = index + codeListBytes
            while index < endIndex {
                let codeBytes = decodeWord5EmphasisBytes(data[index..<data.endIndex], &emphasis)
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
     Always return 1 + the anount of data read
     */
    internal static func decodeWord5StyleBytes(_ data: ArraySlice<UInt8>, _ para: inout PsionWord5Style) -> Int {

        // First read the code
        switch data[data.startIndex] {
            // Now read the data bytes according to type
            case 1:
                para.backgroundColour = String(format: "%02X%02X%02X", data.startIndex + 1, data.startIndex + 2, data.startIndex + 3)
                return 4
            case 2:
                para.leftIndent = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 3:
                para.rightIndent = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 4:
                para.firstIndent = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 5:
                para.alignment = PsionWord5Alignment(rawValue: data[data.startIndex + 1]) ?? .left
                return 2
            case 6:
                para.vertical = PsionWord5Alignment(rawValue: data[data.startIndex + 1] + 4) ?? .verticalTop
                return 2
            case 7:
                para.lineSpacing = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 8:
                para.lineSpacingIsExact = data[data.startIndex + 1] == 0x01
                return 2
            case 9:
                para.before = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 10:
                para.after = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 11:
                para.keepOnPage = data[data.startIndex + 1] == 0x01
                return 2
            case 12:
                para.keepTogether = data[data.startIndex + 1] == 0x01
                return 2
            case 13:
                para.nextPage = data[data.startIndex + 1] == 0x01
                return 2
            case 14:
                para.allowWidows = data[data.startIndex + 1] == 0x01
                return 2
            case 15:
                para.wrapSheetData = data[data.startIndex + 1] == 0x01
                return 2
            case 16:
                var border = para.borders
                border.textOffset = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 17:
                var border = para.borders
                border.top = decodeBorder(data[(data.startIndex + 1)...(data.startIndex + 9)])
                return 10
            case 18:
                var border = para.borders
                border.bottom = decodeBorder(data[(data.startIndex + 1)...(data.startIndex + 9)])
                return 10
            case 19:
                var border = para.borders
                border.left = decodeBorder(data[(data.startIndex + 1)...(data.startIndex + 9)])
                return 10
            case 20:
                var border = para.borders
                border.right = decodeBorder(data[(data.startIndex + 1)...(data.startIndex + 9)])
                return 10
            case 21:
                // Bullet record (BListB)
                let (bullet, byteCount) = decodeBullet(data[(data.startIndex + 1)..<data.endIndex])
                para.bullets.append(bullet)
                return byteCount + 1
            case 22:
                para.tabInterval = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
                return 5
            case 23:
                para.tabs.append(decodeTab(data[(data.startIndex + 1)...(data.startIndex + 5)]))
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
    internal static func decodeWord5EmphasisBytes(_ data: ArraySlice<UInt8>, _ emphasis: inout PsionWord5Emphasis) -> Int {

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
                let (font, delta) = decodeFont(data[(data.startIndex + 1)..<data.endIndex])
                emphasis.font = font
                return delta + 1
            default:
                break
        }

        // ERROR
        return -1
    }


    private static func decodeBorder(_ data: ArraySlice<UInt8>) -> PsionWord5Line {

        var line = PsionWord5Line()
        line.type = PsionWord5LineType(rawValue: data[data.startIndex]) ?? .none
        line.thickness = getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])
        line.colour = String(format: "%02X%02X%02X", data.startIndex + 5, data.startIndex + 6, data.startIndex + 7)
        return line
    }


    /**
     A Bullet description is a «BListB». The complete structure is given below,
     including the initial length byte excluding the initial type byte 15.

         Offset    Data        Description
         0000    B            Size of the remainder of this section in bytes
         0001    L «Size»    Font size of bullet in points
         0005    B            Character used for bullet in «ASCII»
         0006    B            Indent after bullet on (01) or off (00)
         0007    3B «Color»    Color of bullet
         000A     «Font»        Font from which the bullet is taken (always Swiss?)

     The combination of indents and bullets is somewhat involved. If Indent After Bullet is off,
     everything works as expected: the bullet is located at the first line indent,
     and the text starts right after it. If it is on, the bullet is located at the minmum of
     first line indent and left indent; the text (including the first line) is located at the
     maximum of first line indent and left indent.
     */
    private static func decodeBullet(_ data: ArraySlice<UInt8>) -> (PsionWord5Bullet, Int) {

        let recordBytes = Int(data[data.startIndex])
        var bullet = PsionWord5Bullet()
        bullet.fontSize = Double(getLongValue(data[(data.startIndex + 1)...(data.startIndex + 4)])) / PsionWord5Constants.FontSizeDivisor
        bullet.bullet = Int(data[data.startIndex + 5]).asciiString
        bullet.postIndent = data[data.startIndex + 6] != 0
        bullet.colour = String(format: "%02X%02X%02X", data.startIndex + 7, data.startIndex + 8, data.startIndex + 9)
        let (font, _) = decodeFont(data[(data.startIndex + 10)..<data.endIndex])
        bullet.font = font
        return (bullet, recordBytes + 1)
    }


    private static func decodeTab(_ data: ArraySlice<UInt8>) -> PsionWord5Tab {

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
    private static func decodeFont(_ data: ArraySlice<UInt8>) -> (PsionWord5Font, Int) {

        let nameCount = Int(data[data.startIndex])
        let code = data[data.startIndex + nameCount]
        return (PsionWord5Font(rawValue: code) ?? .swiss, nameCount + 1)
    }


    /**
     Decode Psion Word text bytes.

     Each byte becomes exactly one Unicode scalar -- nothing is dropped -- so character
     positions in the result match byte positions in the source, eg. for block ranges.

     - Parameters:
        - bytes: The bytes to decode.

     - Returns: The decoded string.
     */
    private static func decodeWord5Text(_ bytes: ArraySlice<UInt8>) -> String {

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



    /**
     Convert a PsionWord5Emphasis object into an internal SpanType.

     - Parameters:
        - emphasis: A PsionWord5Emphasis record.

     - Returns: The equivalent SpanType.
     */
    internal static func getSpanType(_ emphasis: PsionWord5Emphasis) -> SpanType {

        var spanType = SpanType()
        if emphasis.bold { spanType.insert(.bold) }
        if emphasis.italic { spanType.insert(.italic) }
        return spanType
    }


    // MARK: - Value Decoders

    /**
     Read a 16-bit little endian value from the Word file byte store.

     - Parameters:
        - data:  Two-byte slice of the word file bytes.

     - Returns: The value as an (unsigned) integer, or -1 on error.
     */
    internal static func getWordValue(_ data: ArraySlice<UInt8>) -> Int {

        // Make sure data slice is correctly dimensioned
        if data.isEmpty || data.count == 1 {
            return -1
        }

        return Int(data[data.startIndex]) + (Int(data[data.startIndex + 1]) << 8)
    }


    /**
     Read a 32-bit little endian value from the Word file byte store.

     - Parameters:
        - data:  Four-byte slice of the word file bytes.

     - Returns: The value as an (unsigned) integer, or -1 on error.
     */
    internal static func getLongValue(_ data: ArraySlice<UInt8>) -> Int {

        // Make sure data slice is correctly dimensioned
        if data.isEmpty || data.count < 4 {
            return -1
        }

        return Int(data[data.startIndex]) + (Int(data[data.startIndex + 1]) << 8) + (Int(data[data.startIndex + 2]) << 16) + (Int(data[data.startIndex + 3]) << 24)
    }


    /**
     Decode an eXtra-encoded length value.
     First byte of stored 1-, 2- or 4-byte number indicates the number of bytes used to
     store the length value. Get a byte, word or long accordingly and decode it to the
     actual length value:

     Length described        Indicator length       Value of indicator    How to recognize
     00000000 - 0000007F     B                      2 * length            First byte & 01 == 00
     00000080 - 00003FFF     W                      4 * length + 1        First byte & 03 == 01
     00004000 - 1FFFFFFF     L                      8 * length + 3        First byte & 07 == 03

     FROM 0.6.0

     - Parameters:
        - data:   Slice of four bytes contain at least a one-byte length enconding.

     - Returns: A tuple comprising the length value and the number of bytes used to encode it.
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

     Length described        Length of indicator        Value of indicator        How to recognize
     00000000 - 0000003F        B                            4 * length + 2        First byte & 03 == 02
     00000080 - 00001FFF        W                            8 * length + 5        First byte & 07 == 05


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


    internal static func getStringValue(_ data: ArraySlice<UInt8>) -> (String, Int) {

        var index = data.startIndex
        let (stringSize, length) = getSpecialValue(data[index...(index + 1)])
        index += length
        guard length != -1 else { return ("", -1) }
        guard index + stringSize <= data.endIndex else { return ("", -1) }

        // Get the text as bytes then convert to a String
        return (decodeWord5Text(data[index..<(index + stringSize)]), index + stringSize - data.startIndex)
    }

}
