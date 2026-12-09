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

    case wordStatus                     = 0x43020010
    case wordStyles                     = 0x04010010
    case pageLayout                     = 0x05010010
    case text                           = 0x06010019
    case textLayout                     = 0x43010010    // May not be present
    case appID                          = 0x89000010
    case password                       = 0xCD000010    // May not be present
}

