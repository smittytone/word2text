/*
    word2text
    word2text.swift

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


/**
    Main entry point
 */
@main
struct Word2Text {

    public static func main() async throws {

        // Make sure the signal does not terminate the application
        Stdio.enableCtrlHandler("word2text interrupted -- halting")

        // FROM 0.4.0
        var settings = Settings()
#if os(macOS)
        // Use emoji markers on macOS
        Stdio.settings.useEmoji = true
#endif

        // No arguments? Show Help
        if CommandLine.arguments.count == 1 {
            showHelp()
            Stdio.exitApp()
        }

        // Expand composite flags
        let collatedArguments = Cli.unify(args: CommandLine.arguments)

        // Process the (separated) arguments
        var files: [String] = []
        var argIsAValue = false
        var argCount = 0
        var previousArgument = ""
        for argument in collatedArguments {
            if argIsAValue {
                // Make sure we're not reading in an option rather than a value
                if argument.prefix(1) == "-" {
                    Stdio.reportErrorAndExit("Missing value for \(previousArgument)")
                }

                argIsAValue = false
            } else {
                switch argument {
                    // Operational settings
                    case "-f", "--force":
                        settings.forceWrite = true
                    case "-s", "--stop":
                        settings.haltOnFirstError = true
                    case "--stdout":
                        settings.outputAsFile = false
                    case "-v", "--verbose":
                        settings.showInfo = true
                    // Conversion settings
                    case "-m", "--markdown":
                        settings.outputMarkdown = true
                    case "-5", "--five":
                        settings.outputFive = true
                        settings.outputWord = true
                    case "-3", "--three", "-r", "--reverse":
                        settings.outputThree = true
                        settings.outputWord = true
                    case "-o", "--outer":
                        settings.word3.includeHeaders = true
                        settings.word5.includeHeaders = true
                    case "-c", "--compatiblename":
                        settings.word3.fixName = true
                        settings.word5.fixName = true
                    // App info settings
                    case "-h", "-help", "--help":
                        showHelp()
                        Stdio.exitApp()
                    case "--version":
                        showHeader()
                        Stdio.exitApp()
                    default:
                        if argument.prefix(1) == "-" {
                            Stdio.reportErrorAndExit("Unknown argument: \(argument)")
                        } else {
                            files.append(argument)
                        }
                }

                previousArgument = argument
            }

            argCount += 1

            // Trap commands that come last and therefore have missing args
            if argCount == CommandLine.arguments.count && argIsAValue {
                Stdio.reportErrorAndExit("Missing value for \(argument)")
            }
        }

        // FROM 0.6.0
        // Check that incompatible flags have not been set
        if settings.outputWord && settings.outputMarkdown {
            Stdio.reportErrorAndExit("You cannot convert to Markdown and to Psion Word -- use `-m` or `-3`/`-5` not both or all")
        }

        if settings.outputFive && settings.outputThree {
            Stdio.reportErrorAndExit("You cannot convert to Psion Word 3 and to Word 5 -- use `-3` or `-5` not both")
        }

        // Pre-process the file list looking for directories.
        // We also take the time to rationalise the paths of passed files
        files = processPaths(files, settings.outputWord)
        if files.count == 0 {
            Stdio.reportErrorAndExit("No files passed for conversion")
        }

        // FROM 0.4.0 -- check we have extant files
        files = checkFiles(files)
        if files.count == 0 {
            Stdio.reportErrorAndExit("No valid files passed for conversion")
        }

        // FROM 0.6.0 -- Assemble and check conversion jobs
        settings.jobs = assembleJobs(files, settings)
        dispatchJobs(settings)

        // Convert the file(s) to text/markdown
        //processFiles(settings)

        // All done -- exit gracefully
        Stdio.exitApp()
    }


    /**
     Convert paths into absolutes, resolving passed directory paths
     as we go.

     - Parameters:
        - paths:   An array of paths as passed via the command line.
        - toPsion: Are we converting to .WRD not from it? Default: `false`.

     - Returns: An array of absolute paths to `WRD` files.
     */
    internal static func processPaths(_ paths: [String], _ toPsion: Bool = false) -> [String] {

        //let supportedExtensions = toPsion ? ["TEXT", "TXT", "MD", "MARKDOWN", "MDOWN"] : ["", "WRD"]
        var validFiles: [String] = []
        for path in paths {
            let absolutePath = Path.getFullPath(path)
            if Path.doesPathReferenceDirectory(absolutePath) {
                // `absolutePath` references a directory so get the file list from it
                let directoryURL = URL(fileURLWithPath: absolutePath, isDirectory: true)
                let directoryContentsEnumerator = FileManager.default.enumerator(at: directoryURL,
                                                                                 includingPropertiesForKeys: [.isDirectoryKey],
                                                                                 options: [.skipsHiddenFiles])
                while let fileURL = directoryContentsEnumerator?.nextObject() as? URL {
                    // Subdirectories are enumerated anyway, so skip their own entries
                    guard (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else { continue }
                    validFiles.append(fileURL.path)
                }
            } else {
                let name = URL(fileURLWithPath: absolutePath).lastPathComponent
                guard !name.hasPrefix(".") else { continue }
                validFiles.append(absolutePath)
            }
        }

        return validFiles
    }


    /**
     Check the existence of each file in a list of paths.

     FROM 0.4.0

     - Parameters:
        - files: Array of paths to check.

     - Returns: An array of extant files. Empty on error.
     */
    private static func checkFiles(_ files: [String]) -> [String] {

        var validFiles: [String] = []
        for file in files {
            if FileManager.default.fileExists(atPath: file) {
                validFiles.append(file)
            } else {
                Stdio.reportError("File \(file) cannot be located -- it will be ignored")
            }
        }

        return validFiles
    }


    /**
     Build a list of conversion-job tasks, each listing the source file path, its type
     aned the type of the conversion target.

     It's here that jobs are also approved: the input file type is matched against
     (a) the direction of the user as given by a -m/-r/-3/-5 flag indicating the type of conversion, and
     (b) the validity of the input file's type.

     Source:    W5      W3      MD      T
     Output:    T       T       E       E       No flag, i.e., text output
                MD      MD      E       E       -m for Markdown output
                W3      E       W3      W3      -r for reverse (DEPRECATED, used as a proxy for -3)
                W3      E       W3      W3      -3 for Word 3 output
                E       W5      W5      W5      -5 for Word 5 output

     E = Error -- source file will be ignored and a warning issued.

     - Parameters:
        - files:    The list of source files to convert.
        - settings: The conversion parameters.

     - Returns: An array of conversion jobs.
     */
    private static func assembleJobs(_ files: [String], _ settings: Settings) -> [Conversion] {

        var jobs: [Conversion] = []
        for file in files {
            // Prepare a conversion task
            var job = Conversion()
            job.sourceFilePath = file

            // Use the source file to establish its type
            job.inputType = getFileType(file)
            if job.inputType == .unsupported {
                // The current file lacks either a Word 5 header/can't be accessed
                // o lacks a known filename extension
                if settings.haltOnFirstError {
                    Stdio.reportErrorAndExit("File \(file) is not of an expected type")
                } else {
                    Stdio.reportError("File \(file) is not of an expected type and will be ignored")
                    continue
                }
            }

            // Set the output type based on the user-supplied generic conversion data.
            // This comes from the flags, not the type of input file
            if settings.outputWord {
                job.outputType = settings.outputFive ? .word5 : .word3
            } else {
                job.outputType = settings.outputMarkdown ? .markdown : .plainText
            }

            // Approve or reject the job by mathing input to output requirement.
            // For example, if W5 and W3 files are input, BOTH only be converted if the user
            // has chosen plain text or Markdown output.
            // If the user has chosen W5 output, only the W3 file will be converted
            // Check we're not being asked to convert to self, e.g., Word 3 to Word 3
            if job.outputType == job.inputType {
                Stdio.reportWarning("File \(file) is already the requested type so it will be ignored")
                continue
            }

            // Block unsupported text to/from Markdown conversions
            if !permittedConversion(job) {
                Stdio.reportWarning("File \(file) of type \(job.inputType.string()) cannot be converted to \(job.outputType.string()) so it will be ignored")
                continue
            }

            // Add the job to the list
            jobs.append(job)
        }

        return jobs
    }


    /**
     Determine a file's content type. This will usually be a conversion source file.
     The check looks at the filename extension if there is one. If not, it examines the
     first 16-bytes of the to look for a Psion Word 5 header sequence.

     FROM 0.6.0

     - Parameters:
        - path: The source file's absolute path.

     - Returns: The file's content type, or `.unsupported` on error or an illegal file.
     */
    private static func getFileType(_ path: String) -> ContentType {

        var type: ContentType = .plainText

        // Get the filename extension, if it has one
        let extn = (path as NSString).pathExtension.uppercased()
        if extn.isEmpty {
            // Possible Psion 5 file -- check the file signature by loading its first 16 bytes
            let fileURL = URL(fileURLWithPath: path)
            guard let wordFileHandle = try? FileHandle(forReadingFrom: fileURL) else { return .unsupported }
            defer { try? wordFileHandle.close() }
            guard let data = try? wordFileHandle.read(upToCount: PsionWord5Constants.HeaderLength) else { return .unsupported }

            // Compare the loaded header bytes to the stored values
            for (index, byte) in data.bytes.enumerated() {
                // NOTE Edge-case: file is plain text or something else but has no filename extension.
                //      Plain text unlikely to pass this check: too many sub-0x20 values for Ascii.
                guard byte == PsionWord5Constants.HeaderBytes[index] else { return .unsupported }
            }

            return .word5
        } else {
            // Compare the retrieved filename extension to the list of permissible ones
            guard ["TEXT", "TXT", "MD", "MARKDOWN", "MDOWN", "WRD"].contains(extn) else { return .unsupported }

            // Look at the extension to determine the type (default is plain text)
            if extn.hasPrefix("M") {
                type = .markdown
            } else if extn.hasPrefix("W") {
                type = .word3
            }
        }

        return type
    }


    /**
     Determine whether a given conversion is permitted.

     FROM 0.6.0

     - Parameters:
        - job: The conversion job.

     - Returns: `true` if the conversion is permitted, otherwise `false`.
     */
    internal static func permittedConversion(_ job: Conversion) -> Bool {

        let allowed: [UInt8] = [
            ContentType.word5.rawValue | ContentType.markdown.rawValue, ContentType.word5.rawValue | ContentType.plainText.rawValue,
            ContentType.word3.rawValue | ContentType.markdown.rawValue, ContentType.word3.rawValue | ContentType.plainText.rawValue,
            ContentType.word5.rawValue | ContentType.word3.rawValue
        ]

        let match = job.inputType.rawValue | job.outputType.rawValue
        return allowed.contains(match)
    }


    /**
     Process a sequence of conversion jobs.

     NOTE Each job should have been approved by this point, in `assembleJbos()`.

     FROM 0.6.0
     
     - Parameters:
        - settings: The processing preferences.
     */
     private static func dispatchJobs(_ settings: Settings) {

        for job in settings.jobs {
            switch Path.getFileData(job.sourceFilePath) {
                case .failure(let error):
                    // Could not retrieve the file
                    Stdio.reportError(error.localizedDescription)
                case .success(let filedata):
                    // Got the source file data
                    guard !filedata.isEmpty else {
                        outputText(.failure(ProcessError(code:.fileEmpty)), settings, job.sourceFilePath)
                        continue
                    }

                    switch job.outputType {
                        case .markdown, .plainText:
                            // Convert Word 3 or Word 5 to Markdown or plain text
                            let result = job.inputType == .word5
                            ? PsionWord.decodeWordFive(using: filedata, settings)
                            : PsionWord.decodeWordThree(using: filedata, settings)
                            outputText(result, settings, job.sourceFilePath)
                        case .word3, .word5:
                            // Convert Markdown or plain text to Word 3 or Word 5
                            // First get text from the source file date
                            guard let sourceText = String(bytes: filedata, encoding: .utf8) else {
                                outputWord(.failure(ProcessError(code:.fileNotUTF8)), job, settings)
                                continue
                            }

                            let result = job.outputType == .word3
                            ? PsionWord.encodeWord3(using: sourceText, ofType: job.inputType, settings)
                            : PsionWord.encodeWord5(using: sourceText, ofType: job.inputType, settings)
                            outputWord(result, job, settings)
                        default:
                            outputText(.failure(ProcessError(code:.badConversionSource)), settings, job.sourceFilePath)
                    }
            }
        }
    }


    /**

     REMOVE PRIOR TO RELEASE

     Process a sequence of Psion WRD or Text/Markdown files.

     - Parameters:
        - settings: The processing preferences.

    private static func processFiles(_ settings: Settings) {

        for filepath in settings.files {
            switch Path.getFileData(filepath) {
                case .failure(let error):
                    Stdio.reportError(error.localizedDescription)
                case .success(let filedata):
                    if settings.outputWord {
                        // Convert text or Markdown to WRD
                        guard let sourceText = String(bytes: filedata, encoding: .utf8) else {
                            outputWord(.failure(ProcessError(code:.fileNotUTF8)), settings, filepath)
                            continue
                        }

                        // FROM 0.5.0 -- Check file extension
                        let sourceType: ContentType = (filepath as NSString).pathExtension.uppercased().hasPrefix("T") ? .plainText : .markdown

                        let result: DataResult = !filedata.isEmpty
                        ? PsionWord.encodeWord3(using: sourceText, ofType: sourceType, settings)
                        : .failure(ProcessError(code: .fileEmpty))
                        outputWord(result, settings, filepath)
                    } else {
                        // Convert WRD to text or Markdown
                        let result: StringResult = !filedata.isEmpty
                        ? PsionWord.decodeWordThree(using: filedata, settings)
                        : .failure(ProcessError(code: .fileEmpty))
                        outputText(result, settings, filepath)
                    }
            }
        }
    }
     */



}
