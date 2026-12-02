import Foundation

extension MermaidParser {

    /// The words that begin a radar statement. mermaid's radar grammar is a
    /// langium grammar, so a statement ends where the next one's keyword
    /// begins — and none of these is a legal axis name there (#137).
    private static let radarStatementKeywords: Set<String> =
        ["title", "axis", "curve", "max", "min", "ticks"]

    /// Parses `radar` body statements: `axis k1["Label"], k2`, curves
    /// (`curve name["Label"]{k1: 10, k2: 20}`), and `max` / `min` / `ticks`
    /// directives (defaults 100 / 0 / 5). Curve values are re-aligned to axis
    /// order, with unscored axes falling to `min`. Nil without at least one
    /// axis and one curve.
    static func parseRadar(body: [String]) -> RadarChart? {
        var title: String?
        var axes: [RadarChart.Axis] = []
        var rawCurves: [(label: String, byKey: [String: Double], positional: [Double])] = []
        var maxValue = 100.0, minValue = 0.0, ticks = 5

        /// `KEY["Label"]` or bare `KEY` → (key, label).
        func axisDef(_ token: String) -> RadarChart.Axis? {
            let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            if let open = t.firstIndex(of: "["), let close = t.lastIndex(of: "]"), open < close {
                let key = String(t[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
                let label = t[t.index(after: open)..<close]
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                return RadarChart.Axis(key: key, label: label.isEmpty ? key : label)
            }
            return RadarChart.Axis(key: t, label: t)
        }

        for statement in radarStatements(body) {
            let keyword = String(statement.prefix { !$0.isWhitespace })
            let argument = String(statement.dropFirst(keyword.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            switch keyword {
            case "title":
                if !argument.isEmpty { title = argument }
            case "axis":
                // Multiple axis lines are the documented way to wrap long axis
                // lists; assignment silently kept only the last.
                axes += splitTopLevel(argument, separator: ",").compactMap(axisDef)
            case "curve":
                let label: String
                if let open = argument.firstIndex(of: "["), let close = argument.firstIndex(of: "]"),
                   open < close {
                    label = String(argument[argument.index(after: open)..<close])
                        .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                } else {
                    label = String(argument.prefix { $0 != "{" })
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                var byKey: [String: Double] = [:]
                var positional: [Double] = []
                if let open = argument.firstIndex(of: "{"), let close = argument.lastIndex(of: "}"),
                   open < close {
                    for pair in argument[argument.index(after: open)..<close].split(separator: ",") {
                        let kv = pair.split(separator: ":", maxSplits: 1)
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        if kv.count == 2, let v = MermaidParser.finiteDouble(kv[1]) {
                            byKey[kv[0]] = v
                        } else if kv.count == 1, let v = MermaidParser.finiteDouble(kv[0]) {
                            // Positional form `curve a{1, 2, 3}` — the docs'
                            // primary syntax; values map to axes in order.
                            positional.append(v)
                        }
                    }
                }
                rawCurves.append((label, byKey, positional))
            case "max":
                maxValue = MermaidParser.finiteDouble(argument) ?? maxValue
            case "min":
                minValue = MermaidParser.finiteDouble(argument) ?? minValue
            case "ticks":
                // Clamped: layout draws one ring polygon per tick, so an
                // unbounded count is a render-time hang.
                if let t = Int(argument) {
                    ticks = min(max(t, 1), 100)
                }
            default:
                break
            }
        }

        guard !axes.isEmpty, !rawCurves.isEmpty else { return nil }
        // Align each curve's values to the axis order; positional values map
        // to axes by index (short lists pad with the minimum).
        let curves = rawCurves.map { raw in
            RadarChart.Curve(label: raw.label, values: axes.enumerated().map { index, axis in
                raw.byKey[axis.key]
                    ?? (index < raw.positional.count ? raw.positional[index] : minValue)
            })
        }
        // Data above the default ceiling would clip; grow the ceiling to the
        // data (mermaid does the same when max is unset).
        let dataMax = curves.flatMap(\.values).max() ?? maxValue
        let ceiling = max(maxValue, dataMax)
        return RadarChart(title: title, axes: axes, curves: curves,
                          maxValue: ceiling, minValue: minValue, ticks: max(ticks, 1))
    }

    /// A radar body read the way mermaid's grammar reads it: a stream of
    /// keyword statements, not one per line. A newline is only a separator
    /// there, so `curve a{1, 2} curve b{3, 4}` is TWO curves and a curve may
    /// span lines — the per-line reader kept the first curve and dropped (or
    /// worse, mangled) the rest (#137). A statement ends where the next
    /// statement's keyword begins at the top level: not inside an axis label's
    /// `[…]`, a curve's `{…}`, or a quoted string.
    ///
    /// `title` is the one line-scoped statement — its text runs to the end of
    /// its line, as mermaid's `TEXT` token does. So `title T axis a, b` titles
    /// the chart "T axis a, b" and declares no axis.
    static func radarStatements(_ body: [String]) -> [String] {
        let chars = Array(body.joined(separator: "\n"))
        var statements: [String] = []
        var current = ""
        var depth = 0
        var inQuote = false
        var i = 0

        func flush() {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { statements.append(text) }
            current = ""
        }

        /// The word starting at or after `index`, looking past any whitespace
        /// (newlines included, since they're whitespace to the grammar).
        func word(at index: Int) -> String? {
            var j = index
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            var w = ""
            while j < chars.count, !chars[j].isWhitespace,
                  chars[j] != "{", chars[j] != "[", chars[j] != "," {
                w.append(chars[j]); j += 1
            }
            return w.isEmpty ? nil : w
        }

        /// Whether the statement being read is a `title` (whose text runs to
        /// the end of its line).
        var readingTitle: Bool {
            String(current.drop { $0.isWhitespace }.prefix { !$0.isWhitespace }) == "title"
        }

        while i < chars.count {
            let ch = chars[i]
            if inQuote {
                // An unbalanced quote must not swallow the rest of the body:
                // at top level a newline terminates the quote (the statement
                // ends at its line, as the line-based parser read it).
                if ch == "\n", depth == 0 {
                    inQuote = false
                    flush()
                    i += 1
                    continue
                }
                current.append(ch)
                if ch == "\"" { inQuote = false }
                i += 1
                continue
            }
            if ch == "\"" {
                inQuote = true
                current.append(ch)
                i += 1
                continue
            }
            if depth == 0, ch == "%", i + 1 < chars.count, chars[i + 1] == "%" {
                // A `%%` comment runs to the end of its line; dropping it keeps
                // a keyword it mentions from reading as a statement.
                while i < chars.count, chars[i] != "\n" { i += 1 }
                continue
            }
            if ch == "{" || ch == "[" {
                depth += 1
                current.append(ch)
                i += 1
                continue
            }
            if ch == "}" || ch == "]" {
                depth = Swift.max(0, depth - 1)
                current.append(ch)
                i += 1
                // A statement may end flush against the next one's keyword
                // (`curve a{1, 2}curve b{3, 4}`, which mermaid reads as two
                // curves), so a group's close is a boundary candidate too.
                if depth == 0, let next = word(at: i), radarStatementKeywords.contains(next) {
                    flush()
                }
                continue
            }
            if depth == 0, ch == ",",
               let next = word(at: i + 1), radarStatementKeywords.contains(next) {
                // Mermaid's lexer treats a keyword after a top-level comma as
                // the next statement (`curve x{1,2},curve y{3}` = two curves).
                flush()
                i += 1
                continue
            }
            if ch.isWhitespace, depth == 0,
               let next = word(at: i), radarStatementKeywords.contains(next) {
                if readingTitle {
                    // Swallow the rest of the title's line, then end it.
                    while i < chars.count, chars[i] != "\n" {
                        current.append(chars[i]); i += 1
                    }
                    flush()
                    i += 1
                } else {
                    flush()
                    i += 1
                }
                continue
            }
            current.append(ch)
            i += 1
        }
        flush()
        return statements
    }

    /// Splits on `separator` but not inside `[]` or `{}` (so axis labels and
    /// curve value maps aren't cut in half).
    static func splitTopLevel(_ text: String, separator: Character) -> [String] {
        var out: [String] = []
        var depth = 0
        var current = ""
        for ch in text {
            if ch == "[" || ch == "{" { depth += 1 }
            else if ch == "]" || ch == "}" { depth = Swift.max(0, depth - 1) }
            if ch == separator, depth == 0 {
                out.append(current); current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(current) }
        return out
    }
}
