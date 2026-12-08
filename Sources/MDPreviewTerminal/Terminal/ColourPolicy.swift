/// Whether output uses colour, from `--color` and the environment.
///
/// The order, first match wins (from no-color.org and bixense.com/clicolors, checked
/// 8 December 2026; an empty value counts as unset):
/// 1. `--color=always` or `--color=never`: the command line beats every variable.
/// 2. `NO_COLOR` set: no colour.
/// 3. `CLICOLOR_FORCE` set and not `0`: colour, even when the output is not a terminal.
/// 4. `CLICOLOR` is `0`: no colour.
/// 5. Otherwise the terminal decides: colour only on a terminal whose `TERM` is not `dumb`.
///
/// No colour drops only the foreground colours; bold, dim and the other attributes stay where
/// the output writes attributes at all.
enum ColourPolicy {
    static func usesColour(_ choice: ColourChoice, environment: [String: String], outputIsTerminal: Bool) -> Bool {
        switch choice {
        case .always: return true
        case .never: return false
        case .auto: break
        }
        func value(_ name: String) -> String? {
            guard let value = environment[name], !value.isEmpty else { return nil }
            return value
        }
        if value("NO_COLOR") != nil { return false }
        if let force = value("CLICOLOR_FORCE"), force != "0" { return true }
        if value("CLICOLOR") == "0" { return false }
        return outputIsTerminal && environment["TERM"] != "dumb"
    }
}
