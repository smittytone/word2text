/*
    word2text
    entities_word5.swift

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


/**
 Word 3-specific settings

 FROM 0.5.0
 */
public struct Word5Settings {

    public var includeHeaders: Bool         = false
    public var fixName: Bool                = false                 // if `true`, convert source text filename to Psion compatible one

    public init() { }
}


/*
    The record (aka section) types in a Word 5 file. Not all are always present,
    but the order is expected to be maintained.

    The values are byte-order correct rather than value correct.
 */
public enum PsionWord5RecordType: UInt32 {

    case status                         = 0x10000243
    case styles                         = 0x10000104
    case pageLayout                     = 0x10000105
    case text                           = 0x10000106
    case textFormat                     = 0x10000143    // May not be present
    case appID                          = 0x10000089
    case password                       = 0x100000CD    // May not be present
    case unknown                        = 0xFFFFFFFF    // Should not be present

    public var string: String {
        switch self {
            case .status:
                return "Status"
            case .styles:
                return "Styles"
            case .pageLayout:
                return "Page Layout"
            case .text:
                return "Text"
            case .textFormat:
                return "Text Format"
            case .appID:
                return "App ID"
            case .password:
                return "Encryption Password"
            case .unknown:
                return "Unknown"
        }
    }
}


public struct PsionWord5RecordOffsets {

    var text: ByteRange                    = ByteRange()
    var textFormat: ByteRange              = ByteRange()
    var pageLayout: ByteRange              = ByteRange()
    var appID: ByteRange                   = ByteRange()
    var styles: ByteRange                  = ByteRange()

    public init() { }
}


public struct ByteRange {

    var start: Int                      = 0
    var end: Int                        = 0         // Last byte index + 1

    public init() { }
}


public struct PsionWord5BlockType {

    var type: Int                           = -1
    var style: PsionWord5Style?             = nil
    var emphasis: PsionWord5Emphasis?       = nil
    var styleID: Int                        = -1                // If the parent structure indicates
}


public struct PsionWord5Block {

    var count: Int                          = 0                 // The number of characters in the block
    var type: Int                           = 0                 // A PsionWord5BlockType indicator: the block's Type
    var styleID: Int                        = -1                // Used IF the parent structure indicates it has styles and type == 0
    var inlineCount: Int                    = 0                 // Used IF type == 0
    var style: PsionWord5Style?             = nil               // Used IF type == 0
    var emphasis: PsionWord5Emphasis?       = nil
}


public struct PsionWord5FullStyle {

    var id: Int                             = -1
    var name: String                        = ""
    var outlineLevel: Int                   = 0
    var isRemovable: Bool                   = true
    var style: PsionWord5Style?             = nil
    var emphasis: PsionWord5Emphasis?       = nil
    var hotkey: String                      = ""
}


public struct PsionWord5Style {

    var backgroundColour: String            = "000000"
    var leftIndent                          = 0
    var rightIndent                         = 0
    var firstIndent                         = 0
    var alignment: PsionWord5Alignment      = .left
    var vertical: PsionWord5Alignment       = .verticalTop
    var lineSpacing                         = 0
    var lineSpacingIsExact: Bool            = false
    var before                              = 0
    var after                               = 0
    var keepOnPage: Bool                    = false
    var keepTogether: Bool                  = false
    var nextPage: Bool                      = false
    var allowWidows: Bool                   = true
    var wrapSheetData: Bool                 = false
    var tabInterval                         = 8
    var tabs: [PsionWord5Tab]               = []
    var borders: PsionWord5Border           = PsionWord5Border()
    var bullets: [PsionWord5Bullet]         = []

    public func update(using style: PsionWord5Style) -> PsionWord5Style {

        var newStyle = self
        if newStyle.backgroundColour != style.backgroundColour { newStyle.backgroundColour = style.backgroundColour }
        if newStyle.leftIndent != style.leftIndent { newStyle.leftIndent = style.leftIndent }
        if newStyle.rightIndent != style.rightIndent { newStyle.rightIndent = style.rightIndent }
        if newStyle.firstIndent != style.firstIndent { newStyle.firstIndent = style.firstIndent }
        if newStyle.alignment != style.alignment { newStyle.alignment = style.alignment }
        if newStyle.vertical != style.vertical { newStyle.vertical = style.vertical }
        if newStyle.lineSpacing != style.lineSpacing { newStyle.lineSpacing = style.lineSpacing }
        if newStyle.lineSpacingIsExact != style.lineSpacingIsExact { newStyle.lineSpacingIsExact = style.lineSpacingIsExact }
        if newStyle.before != style.before { newStyle.before = style.before }
        if newStyle.after != style.after { newStyle.after = style.after }
        if newStyle.keepOnPage != style.keepOnPage { newStyle.keepOnPage = style.keepOnPage }
        if newStyle.keepTogether != style.keepTogether { newStyle.keepTogether = style.keepTogether }
        if newStyle.nextPage != style.nextPage { newStyle.nextPage = style.nextPage }
        if newStyle.allowWidows != style.allowWidows { newStyle.allowWidows = style.allowWidows }
        if newStyle.wrapSheetData != style.wrapSheetData { newStyle.wrapSheetData = style.wrapSheetData }
        if newStyle.tabInterval != style.tabInterval { newStyle.tabInterval = style.tabInterval }
        // NOTE This is possibly wrong, and we should really do a deep comparison
        newStyle.tabs = style.tabs
        newStyle.borders = style.borders
        newStyle.bullets = style.bullets
        return newStyle
    }
}


public struct PsionWord5Emphasis {

    var something: Bool                     = false             // ?
    var colour: String                      = "000000"
    var backgroundColour: String            = "000000"          // May NOT be background...
    var reverseText: Bool                   = false             // ?
    var fontSize: Double                    = 12.0
    var italic: Bool                        = false
    var bold: Bool                          = false
    var baseline: PsionWord5TabBaseline     = .none
    var underline: Bool                     = false
    var strikethrough: Bool                 = false
    var font: PsionWord5Font                = .swiss
    var unknown: Bool                       = false             // ?
    var unknown5MX: Bool                    = false             // ?

    public func update(using emphasis: PsionWord5Emphasis) -> PsionWord5Emphasis {

        var newEmphasis = self
        if newEmphasis.colour != emphasis.colour { newEmphasis.colour = emphasis.colour }
        if newEmphasis.backgroundColour != emphasis.backgroundColour { newEmphasis.backgroundColour = emphasis.backgroundColour }
        if newEmphasis.italic != emphasis.italic { newEmphasis.italic = emphasis.italic }
        if newEmphasis.bold != emphasis.bold { newEmphasis.bold = emphasis.bold }
        if newEmphasis.underline != emphasis.underline { newEmphasis.underline = emphasis.underline }
        if newEmphasis.strikethrough != emphasis.strikethrough { newEmphasis.strikethrough = emphasis.strikethrough }
        if newEmphasis.baseline != emphasis.baseline { newEmphasis.baseline = emphasis.baseline }
        return newEmphasis
    }
}


public struct PsionWord5Bullet {

    var fontSize: Double                    = 12.0
    var bullet: String                      = "\u{00B7}"
    var postIndent: Bool                    = true
    var colour: String                      = "000000"
    var font: PsionWord5Font                = .swiss
}


public struct PsionWord5Tab {

    var type: PsionWord5TabType             = .left
    var indent                              = 0
}


public struct PsionWord5Border {

    var textOffset                          = 0
    var top: PsionWord5Line                 = PsionWord5Line()
    var bottom: PsionWord5Line              = PsionWord5Line()
    var left: PsionWord5Line                = PsionWord5Line()
    var right: PsionWord5Line               = PsionWord5Line()

}


public struct PsionWord5Line {

    var type: PsionWord5LineType            = .none
    var thickness: Int                      = 1
    var colour: String                      = "000000"
    var unknown: UInt8                      = 0                 // Final byte of record, see Docs
}


public enum PsionWord5Alignment: UInt8 {

    case left                               = 0
    case centre                             = 1
    case right                              = 2
    case justified                          = 3
    case verticalTop                        = 4
    case verticalCentre                     = 5
    case verticalBottom                     = 6
}


public enum PsionWord5LineType: UInt8 {

    case none                               = 0
    case solidSingle                        = 1
    case solidDouble                        = 2
    case dot                                = 3
    case dash                               = 4
    case dotDash                            = 5
    case dotDotDash                         = 6
}


public enum PsionWord5Font: UInt8 {

    case swiss                              = 0
    case arial                              = 1
    case courier                            = 2
    case times                              = 3
 }


public enum PsionWord5TabType: UInt8 {

    case left                               = 1
    case centre                             = 2
    case right                              = 3
}


public enum PsionWord5TabBaseline: UInt8 {

    case none                               = 0
    case superscript                        = 1
    case `subscript`                        = 2
}


