/*
    word2text
    output.swift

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
import Clicore


extension Word2Text {

    /**
     Output the result of a Text/Markdown to Psion Word conversion.

     FROM 0.4.0

     - Parameters:
        - result:         The result of the conversion operation.
        - settings:       Conversion preferences.
        - sourceFilePath: The path of the source file, for reporting.
     */
    internal static func outputWord(_ result: DataResult, _ job: Conversion, _ settings: Settings) {

        switch result {
            case .failure(let error):
                let errorMessage = "File \(job.sourceFilePath) could not be converted: \(error.localizedDescription)"
                if settings.haltOnFirstError {
                    Stdio.reportErrorAndExit(errorMessage, Int32(error.code.rawValue))
                } else {
                    Stdio.reportWarning(errorMessage)
                }
            case .success(let fileData):
                // Output to a file: generate the name and extension
                let outFilePath = job.outputType == .word3
                ? checkWord3Filename(job.sourceFilePath, settings.word3.fixName)
                : checkWord5Filename(job.sourceFilePath, settings.word5.fixName)
                if FileManager.default.fileExists(atPath: outFilePath) {
                    if !settings.forceWrite {
                        let errorMessage = "File \(outFilePath) already exists -- use `--force` to overwrite"
                        let errCode: ProcessErrorKind = .fileAlreadyExists
                        if settings.haltOnFirstError {
                            Stdio.reportErrorAndExit(errorMessage, Int32(errCode.rawValue))
                        } else {
                            Stdio.reportWarning(errorMessage)
                        }
                        return
                    } else {
                        Stdio.reportWarning("File \(outFilePath) already exists -- overwriting (`--force` flag set)")
                    }
                }

                let outFileURL = URL(fileURLWithPath: outFilePath)
                do {
                    try fileData.write(to: outFileURL)
                    if settings.showInfo {
                        Stdio.report("File \(job.sourceFilePath) converted to \(outFilePath)")
                    }
                } catch {
                    let errorMessage = "File \(outFilePath) could not be written"
                    if settings.haltOnFirstError {
                        Stdio.reportErrorAndExit(errorMessage)
                    } else {
                        Stdio.reportError(errorMessage)
                    }
                }
        }
    }


    /**
     Output the result of a Psion Word to Text/Markdown conversion.

     FROM 0.4.0

     - Parameters:
        - result:         The result of the conversion operation.
        - settings:       Conversion preferences.
        - sourceFilePath: The path of the source file, for reporting.
     */
    internal static func outputText(_ result: StringResult, _ settings: Settings, _ sourceFilePath: String) {

        switch result {
            case .failure(let error):
                let errorMessage = "File \(sourceFilePath) could not be converted: \(error.localizedDescription)"
                if settings.haltOnFirstError {
                    Stdio.reportErrorAndExit(errorMessage, Int32(error.code.rawValue))
                } else {
                    Stdio.reportWarning(errorMessage)
                }
            case .success(let processedText):
                // Report the processed text
                if !settings.outputAsFile {
                    // Output processed text to STDOUT so it's available for piping or redirection
                    if settings.showInfo {
                        Stdio.report("File \(sourceFilePath) converted")
                    }

                    Stdio.output(processedText)
                } else {
                    // Output to a file: generate the name and extension...
                    var outFilePath = (sourceFilePath as NSString).deletingPathExtension
                    outFilePath += settings.outputMarkdown ? ".md" : ".txt"
                    if FileManager.default.fileExists(atPath: outFilePath) && !settings.forceWrite {
                        Stdio.reportWarning("File \(outFilePath) already exists -- use `--force` to overwrite")
                        return
                    }

                    do {
                        try processedText.write(toFile: outFilePath, atomically: true, encoding: .utf8)
                        if settings.showInfo {
                            Stdio.report("File \(sourceFilePath) converted to \(outFilePath)")
                        }
                    } catch {
                        Stdio.reportWarning("File \(outFilePath) could not be written: writing to stdout instead:")
                        Stdio.output(processedText)
                    }
                }
        }
    }


    /**
     Check a proposed output filename meets the Psion 3 specification. Optionally, convert an
     incompatible name to one that is, i.e., up to eight ASCII letters (A-Z) or digits (0-9),
     with no initial digit. Accented letters are converted to their unaccented equivalents.
     A name with no allowed characters becomes `DOCUMENT`.

     FROM 0.5.0

     - Parameters:
        - path: The output file's full path.
        - fixName: Convert the name if `true`, otherwise issue a warning.

     - Returns: A converted name suffixed `.WRD`. The filename will always be uppercase.
     */
    internal static func checkWord3Filename(_ path: String, _ fixName: Bool) -> String {

        var outFileURL = URL(fileURLWithPath: path).deletingPathExtension()
        let sourceName = outFileURL.lastPathComponent
        var name = outFileURL.lastPathComponent.uppercased()
        var lastChange = ""

        // Word 3 filenames may only contain the ASCII letters A-Z and digits 0-9.
        // NOTE `CharacterSet.alphanumerics` and `.decimalDigits` are not used as they
        //      include non-ASCII letters and digits, eg. `É` and `١`
        let isAllowed: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let isDigit: (Character) -> Bool = { $0.isASCII && $0.isNumber }

        if !name.allSatisfy(isAllowed) {
            if fixName {
                // Replace accented letters with their unaccented equivalents, eg. `É` becomes `E`,
                // then remove any remaining disallowed characters
                name = name.folding(options: .diacriticInsensitive, locale: nil).filter(isAllowed)
                lastChange = "removing characters from name"
            } else {
                lastChange = "rename before transferring to your device"
            }

            Stdio.reportWarning("The output filename (\(sourceName)) contains non-alphanumeric characters, which is not allowed by Word 3 -- \(lastChange)")
        }

        if let first = name.first, isDigit(first) {
            if fixName {
                // Remove the leading digits only: digits later in the name are allowed
                name = String(name.drop(while: isDigit))
                lastChange = "removing numbers from start of name"
            } else {
                lastChange = "rename before transferring to your device"
            }

            Stdio.reportWarning("The output filename (\(sourceName)) starts with a number, which is not allowed by Word 3 -- \(lastChange)")
        }

        if name.count > 8 {
            if fixName {
                name = String(name.prefix(8))
                lastChange = "truncating name"
            } else {
                lastChange = "truncate before transferring to your device"
            }

            Stdio.reportWarning("The output filename (\(sourceName)) is longer than the 8.3 format allowed by Word 3 -- \(lastChange)")
        }

        // Fixing may have removed every character, eg. from `2024` or `---`
        if fixName && name.isEmpty {
            name = "DOCUMENT"
            Stdio.reportWarning("The output filename has no characters allowed by Word 3 -- using \(name).WRD")
        }

        outFileURL = outFileURL.deletingLastPathComponent()
        if #available(macOS 13, *) {
            return outFileURL.appending(component: "\(name).WRD", directoryHint: .notDirectory).path
        } else {
            return outFileURL.path + "/\(name).WRD"
        }
    }


    /**
     Check a proposed output filename meets the Psion 5 specification. Optionally, convert an
     incompatible name to one that is, i.e., up to 256 characters, including spaces, but not
     including `/`, `<`, `>`, `:`, `\`, `*` and `?`. Initial digits are pemissible.

     The name is actually a path and includes the drive letter, so the larger the name, the
     less deep it can be nested on the device.

     Note the the device filename entry window only present ~24 characters, so maybe we should
     limit to that. Also note that Word 3 is limited to the 8.3 format, to conversions back and
     forth will likely lose the full scope of a Word 5 filename.

     Psion Series 5mx Manual: "You can use most characters in file and folder names including
     spaces, so it is fine to have folders called, for example, 1997
     Purchase Orders and Invoices. The only characters which cannot
     be used in a file or folder name are / < > : \ * and ?.
     The maximum length of a filename is 256 characters, although note
     that this includes the disk drive letter, and the names of the folders
     within which the file is contained (known as the path). The
     maximum length of a folder name, including the path, is 252
     characters.

     "This will not generally be a problem, although it means that you
     may encounter difficulties if you use very long filenames for files
     which you store in folders which have long names, nested within
     other folders with long names, and so on. If you do exceed the
     maximum allowed length, rename a folder or file to a shorter
     name."

     FROM 0.6.0

     - Parameters:
        - path: The output file's full path.
        - fixName: Convert the name if `true`, otherwise issue a warning.

     - Returns: A converted name.
     */
    internal static func checkWord5Filename(_ path: String, _ fixName: Bool) -> String {

        var outFileURL = URL(fileURLWithPath: path).deletingPathExtension()
        let sourceName = outFileURL.lastPathComponent
        var lastChange = ""

        let disallowed = ["/", "<", ">", ":", "\\", "*", "?"]
        let changedName = disallowed.reduce(sourceName) { result, word in
            result.replacingOccurrences(of: word, with: "_")
        }

        let name = fixName ? changedName : sourceName
        let needsChange = changedName != sourceName

        if needsChange {
            lastChange = fixName
            ? "replacing illegal characters with `_`"
            : "replace illegal characters before transferring file to your Psion 5"
            Stdio.reportWarning("The output filename contains characters disallowed by Word 5 -- \(lastChange)")
        }

        // Return the filename
        outFileURL = outFileURL.deletingLastPathComponent()
        if #available(macOS 13, *) {
            return outFileURL.appending(component: "\(name)", directoryHint: .notDirectory).path
        } else {
            return outFileURL.path + "/\(name)"
        }
    }
}
