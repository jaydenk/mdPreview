import Foundation

/// When the viewer may use colour. `auto` follows the terminal and `NO_COLOR`.
public enum ColourChoice: Sendable, Equatable { case auto, always, never }

/// Where the document comes from.
public enum Input: Sendable, Equatable { case file(URL), standardInput }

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
    public static let version = "0.1.0"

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

        if input == nil, !standardInputIsTerminal { input = .standardInput }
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

    public static let helpText = """
        mdpreview \(version): read a Markdown file in the terminal and tick its task lists.

        Usage:
          mdpreview [options] FILE
          mdpreview -
          command | mdpreview

        Use -, or pipe the document in without naming a file, to read it from standard input.

        Options:
          --color=auto|always|never   When to use colour (default auto). --colour is also accepted.
          --width N                   Wrap text to at most N columns.
          --help, -h                  Show this help.
          --version                   Show the version.

        Keys:
          Tab / Shift-Tab             Next / previous stop (every heading and checkbox)
          ] / [                       Next / previous heading, skipping checkboxes
          Space or Enter              Tick or untick the focused checkbox
          Up / Down, j / k            Scroll a line
          PageUp / PageDown           Scroll a page
          g / G                       Top / bottom
          Left / Right                Scroll a wide table sideways
          /                           Search
          n / N                       Next / previous match
          o                           Headings outline; pick one to jump
          c                           Copy a code block (letters label each one when several show)
          m                           Turn mouse support on or off
          q                           Quit

        """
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
