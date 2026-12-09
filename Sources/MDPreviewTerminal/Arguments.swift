import Foundation

/// When output may use colour. `auto` follows `ColourPolicy`: `NO_COLOR`, `CLICOLOR_FORCE`,
/// `CLICOLOR`, then whether the output is a terminal and `TERM`.
public enum ColourChoice: Sendable, Equatable { case auto, always, never }

/// Where the document comes from.
public enum Input: Sendable, Equatable {
    case file(URL)
    /// Standard input, asked for with `-`. Empty, it is an empty document.
    case standardInput
    /// Standard input, read because no file was named and it is not a terminal
    /// (`cat plan.md | mdpreview`). Empty, it is a usage error: nothing was asked for.
    case impliedStandardInput
}

/// What the command line asks the tool to do.
public enum Command: Sendable, Equatable {
    case view(input: Input, colour: ColourChoice, width: Int?)
    case help, version
}

/// A mistake in the command line, worded for the person who typed it.
public struct UsageError: Error, Equatable {
    public var message: String

    public init(message: String) {
        self.message = message
    }
}

public enum Arguments {
    public static let version = "0.2.0"

    /// The line that follows every usage error on standard error.
    static let usageHint = "Try 'mdpreview --help' for usage."

    private static let widthMessage = "--width needs a whole number of 1 or more"
    private static let colourMessage = "--color must be auto, always or never"

    /// Parses the arguments that follow the program name.
    ///
    /// Options may appear before or after the file. `--` ends option parsing, and a lone `-`
    /// means standard input. `--help`, `-h` and `--version` win as soon as they are met. With no
    /// file, standard input is read when it is not a terminal (`cat plan.md | mdpreview`);
    /// `standardInputIsTerminal` says whether it is, so parsing stays free of input and output.
    public static func parse(_ arguments: [String], standardInputIsTerminal: Bool = true) throws(UsageError) -> Command {
        var colour = ColourChoice.auto
        var width: Int?
        var input: Input?
        var optionsEnded = false
        var remaining = arguments[...]

        func accept(_ newInput: Input) throws(UsageError) {
            guard input == nil else { throw UsageError(message: "only one file can be opened") }
            input = newInput
        }

        while let argument = remaining.popFirst() {
            if optionsEnded {
                try accept(.file(URL(fileURLWithPath: argument)))
            } else if argument == "--" {
                optionsEnded = true
            } else if argument == "-" {
                try accept(.standardInput)
            } else if argument == "--help" || argument == "-h" {
                return .help
            } else if argument == "--version" {
                return .version
            } else if argument == "--width" {
                width = try parseWidth(remaining.popFirst())
            } else if let value = argument.value(afterPrefix: "--width=") {
                width = try parseWidth(value)
            } else if let value = argument.value(afterPrefix: "--color=")
                        ?? argument.value(afterPrefix: "--colour=") {
                colour = try parseColour(value)
            } else if argument == "--color" || argument == "--colour" {
                throw UsageError(message: colourMessage)
            } else if argument.hasPrefix("-") {
                throw UsageError(message: "unknown option \(argument)")
            } else {
                try accept(.file(URL(fileURLWithPath: argument)))
            }
        }

        if input == nil, !standardInputIsTerminal { input = .impliedStandardInput }
        guard let input else { throw UsageError(message: "no file given") }
        return .view(input: input, colour: colour, width: width)
    }

    private static func parseWidth(_ value: String?) throws(UsageError) -> Int {
        guard let value, value.allSatisfy(\.isASCIIDigit), let number = Int(value), number >= 1 else {
            throw UsageError(message: widthMessage)
        }
        return number
    }

    private static func parseColour(_ value: String) throws(UsageError) -> ColourChoice {
        switch value {
        case "auto": .auto
        case "always": .always
        case "never": .never
        default: throw UsageError(message: colourMessage)
        }
    }

    /// What `--help` prints. Every line fits 79 columns; the keys come from `KeyHelp.entries`.
    public static let helpText: String = {
        var lines = [
            "mdpreview \(version): read a Markdown file in the terminal and tick its task lists.",
            "",
            "USAGE",
            "  mdpreview [options] FILE",
            "  mdpreview -",
            "  command | mdpreview",
            "",
            "Use -, or pipe the document in without naming a file, to read it from standard",
            "input. When standard output is not a terminal, the document is printed instead;",
            "without colour, each link is numbered and listed at the end (local files as",
            "paths). Only web and mail links are clickable, where the terminal allows; in",
            "the viewer, l moves to a link and Enter follows it.",
            "",
            "OPTIONS",
            helpRow("--color=auto|always|never", "When to use colour (default auto); also --colour"),
            helpRow("--width N", "Wrap text to at most N columns"),
            helpRow("--help, -h", "Show this help"),
            helpRow("--version", "Show the version"),
            "",
            "KEYS",
        ]
        lines += KeyHelp.entries.map { helpRow($0.keys, $0.action) }
        lines += [
            "",
            "ENVIRONMENT",
            helpRow("NO_COLOR", "Not empty: no colour, unless --color=always"),
            helpRow("CLICOLOR_FORCE", "Set and not 0: colour, printed output included,"),
            helpRow("", "unless NO_COLOR is set or --color=never"),
            helpRow("CLICOLOR", "0: no colour, unless CLICOLOR_FORCE is set or"),
            helpRow("", "--color=always"),
            helpRow("TERM", "dumb: the viewer uses no links, and no colour"),
            helpRow("", "unless --color=always or CLICOLOR_FORCE"),
            helpRow("VISUAL, EDITOR", "The editor e runs (VISUAL first), read by /bin/sh"),
            helpRow("", "as git reads it; the file follows as an argument"),
            helpRow("SSH_TTY, SSH_CONNECTION", "Either not empty: c copies through the terminal"),
            helpRow("", "(OSC 52), not to this Mac's clipboard"),
            helpRow("MDPREVIEW_STATE_DIR", "The folder for terminal-positions.json, where"),
            helpRow("", "the place in each file is remembered; by default"),
            helpRow("", "~/Library/Application Support/mdPreview"),
            "",
            "EXIT STATUS",
            helpRow("0", "Success, also when a pipe's reader stops early"),
            helpRow("64", "The command line is wrong, or names no file"),
            helpRow("", "and standard input is empty"),
            helpRow("66", "The file or standard input cannot be read"),
            helpRow("70", "No terminal to read keys from"),
            helpRow("74", "The output cannot be written"),
            helpRow("128+n", "Ended by signal n (129: the terminal closed)"),
        ]
        return lines.joined(separator: "\n") + "\n"
    }()

    /// One row of `--help`: `term` in a column of 28 cells after a two-space indent, then `text`.
    private static func helpRow(_ term: String, _ text: String) -> String {
        "  " + term + String(repeating: " ", count: max(28 - term.displayWidth, 1)) + text
    }
}

private extension String {
    /// The text after `prefix`, or nil when the string does not start with it.
    func value(afterPrefix prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
