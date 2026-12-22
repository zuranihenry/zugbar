import Foundation

/// Shortens open-data stop names to how DB writes them:
/// "Halle (Saale) Hauptbahnhof" → "Halle (Saale) Hbf", "Altstadt, Bahnhof" → "Altstadt".
public enum StationName {
    public static func tidy(_ name: String) -> String {
        var result = name
        result = replace(#"(?<=\S)[ ,/]*\b(Hauptbahnhof|Hbf\.?)(?=$|[ /(])"#, in: result, with: " Hbf")
        result = replace(#"(?<=\S)[ ,/]*\b(Bahnhof|Bhf\.?|Bf\.?)(?=$|[ /(])"#, in: result, with: " ")
        result = replace(#"\s{2,}"#, in: result, with: " ")
        result = result.trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? name : result
    }

    /// Whether two feeds name the same station: "Nürnberg Hauptbahnhof" and "Nürnberg Hbf", or "S+U Berlin
    /// Hauptbahnhof" as the timetable data has it and "Berlin Hbf" as DB does.
    public static func same(_ a: String, _ b: String) -> Bool {
        comparable(a) == comparable(b)
    }

    /// What the spellings of one station have in common; not for showing.
    private static func comparable(_ name: String) -> String {
        var result = tidy(name)
        // Berlin and Brandenburg: "S Südkreuz Bhf (Berlin)", "S+U Berlin Hauptbahnhof".
        result = replace(#"^(?:S\+U|S|U) (.+?) \((.+)\)$"#, in: result, with: "$2 $1")
        result = replace(#"^(?:S\+U|S|U) "#, in: result, with: "")
        // DB shortens "Fernbahnhof" and "(Main)", and joins the city and a part of it with a hyphen.
        result = replace(#"(Fern|Regional)bf\.?$"#, in: result, with: "$1bahnhof")
        result = result.replacingOccurrences(of: "(M)", with: "(Main)").replacingOccurrences(of: "-", with: "")
        return Transitous.normalize(result)
    }

    /// Some feeds name a platform without its city, e.g. "Hauptbahnhof (oben)" for Stuttgart Hbf.
    public static func lacksCity(_ name: String) -> Bool {
        let first = name.split(whereSeparator: { $0 == " " || $0 == "(" || $0 == "," }).first.map(String.init) ?? name
        return ["Hauptbahnhof", "Hbf", "Hauptbf", "Hauptbf.", "Bahnhof", "Bf"].contains(first)
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template
        )
    }
}
