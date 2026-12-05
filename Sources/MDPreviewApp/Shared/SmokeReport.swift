import Foundation
import MDPreviewCore

/// The smoke test's output: one line of JSON describing the first document's first render.
/// `Scripts/smoke-app.sh` reads it. Nothing here runs unless `MDPREVIEW_APP_SMOKE` is `1`.
enum SmokeReport {
    static let variable = "MDPREVIEW_APP_SMOKE"

    static func isEnabled(environment: [String: String]) -> Bool {
        environment[variable] == "1"
    }

    /// `{"chunks":N,"headings":N,"tasks":N,"theme":"ID"}`, on one line with no trailing newline.
    static func line(chunks: Int, document: Document, themeID: String) -> String {
        "{\"chunks\":\(chunks),\"headings\":\(document.headings.count),"
            + "\"tasks\":\(document.tasks.count),\"theme\":\(quoted(themeID))}"
    }

    /// A JSON string literal. The theme id comes from a file name, so it is escaped properly.
    private static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if scalar.value < 0x20 {
                    result += String(format: "\\u%04x", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }
}
