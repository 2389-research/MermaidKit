import Foundation

/// A human-readable reason `MermaidParser.parse` returned nil (or a note
/// about degraded input) — the answer to "why didn't my diagram render?".
public struct ParseDiagnostic: Hashable, Sendable {
    public enum Severity: String, Hashable, Sendable {
        /// The source cannot produce a diagram.
        case error
        /// The source parses, but something the author wrote was set aside: a
        /// flowchart statement the parser couldn't read (left out of the
        /// diagram), a stray `end`, an unknown direction, a header that only
        /// begins with a type's name. Styling ignored on purpose (`classDef`,
        /// `style`, `click`…) isn't a note — a diagram drawn whole must not
        /// make a host fall back to the source — so it is reported as `.info`,
        /// and only when the host asks (`diagnose(_:includeIgnoredStyling:)`).
        case note
        /// Something the author wrote was dropped on purpose and nothing
        /// structural was lost: styling the renderer doesn't draw (`classDef`,
        /// `class`, `style`, `linkStyle`), whose meaning — a red box marking a
        /// trust boundary, a green path for "done" — a host may want to hint
        /// at. Only `diagnose(_:includeIgnoredStyling: true)` reports these, so
        /// a host that treats a `.note` as "show the source instead" never
        /// sees one unless it asks for them.
        case info
    }

    public let severity: Severity
    /// 1-based line in the original source, or nil when the diagnostic is
    /// about the source as a whole (size caps, empty input).
    public let line: Int?
    public let message: String

    public init(severity: Severity, line: Int?, message: String) {
        self.severity = severity
        self.line = line
        self.message = message
    }
}

extension MermaidParser {

    /// The diagram-type headers `parse` recognizes, in canonical spelling —
    /// the vocabulary "did you mean" suggestions draw from.
    public static let knownHeaders: [String] = [
        "flowchart", "graph", "sequenceDiagram", "pie", "stateDiagram-v2",
        "classDiagram", "erDiagram", "gantt", "timeline", "mindmap",
        "journey", "quadrantChart", "packet-beta", "xychart-beta", "kanban",
        "radar-beta", "treemap-beta", "treeView-beta", "venn-beta", "cynefin-beta", "wardley-beta", "ishikawa-beta", "eventmodeling", "swimlane-beta", "gitGraph", "sankey-beta",
        "requirementDiagram", "zenuml", "C4Context", "architecture-beta",
        "block-beta",
    ]

    /// The header words each dispatched type reads, in the order `parseBody`
    /// tries them, with the name a note calls the type by. A type's own words
    /// include the spellings that carry more on the header line — `pie` for
    /// `pie showData`/`pie title …`, `stateDiagram-v2`, `xychart-beta` — so a
    /// legitimate suffix isn't mistaken for another word. The flowchart family
    /// isn't here: `parseFlowchart` words its own header note.
    private static let headerWords: [(prefix: String, words: [String], readAs: String)] = [
        ("sequenceDiagram", ["sequenceDiagram"], "sequence diagram"),
        ("pie", ["pie"], "pie chart"),
        ("stateDiagram", ["stateDiagram", "stateDiagram-v2"], "state diagram"),
        ("classDiagram", ["classDiagram", "classDiagram-v2"], "class diagram"),
        ("erDiagram", ["erDiagram"], "ER diagram"),
        ("gantt", ["gantt"], "gantt chart"),
        ("timeline", ["timeline"], "timeline"),
        ("mindmap", ["mindmap"], "mindmap"),
        ("journey", ["journey"], "user journey"),
        ("quadrantChart", ["quadrantChart"], "quadrant chart"),
        ("packet", ["packet", "packet-beta"], "packet diagram"),
        ("xychart", ["xychart", "xychart-beta"], "xy chart"),
        ("kanban", ["kanban"], "kanban board"),
        ("radar", ["radar", "radar-beta"], "radar chart"),
        ("treeView", ["treeView", "treeView-beta"], "tree view"),
        ("venn", ["venn", "venn-beta"], "venn diagram"),
        ("cynefin", ["cynefin", "cynefin-beta"], "cynefin diagram"),
        ("ishikawa", ["ishikawa", "ishikawa-beta"], "ishikawa diagram"),
        ("eventmodeling", ["eventmodeling"], "eventmodeling diagram"),
        ("swimlane", ["swimlane", "swimlane-beta"], "swimlane diagram"),
        ("wardley", ["wardley", "wardley-beta"], "wardley map"),
        ("treemap", ["treemap", "treemap-beta"], "treemap"),
        ("gitGraph", ["gitGraph"], "git graph"),
        ("sankey", ["sankey", "sankey-beta"], "sankey diagram"),
        ("requirementDiagram", ["requirementDiagram"], "requirement diagram"),
        ("zenuml", ["zenuml"], "ZenUML sequence"),
        ("C4", ["C4Context", "C4Container", "C4Component", "C4Dynamic", "C4Deployment"], "C4 diagram"),
        ("architecture", ["architecture", "architecture-beta"], "architecture diagram"),
        ("block-beta", ["block-beta"], "block diagram"),
    ]

    /// A note for a header whose first word isn't a spelling the dispatched
    /// type reads (`mindmapx`, `pieChart`), or nil when it reads as written.
    /// `parseBody` matches a prefix on purpose — the body usually still draws —
    /// so a host that only parses never loses the diagram, and this is how
    /// `diagnose` tells it the type was a guess.
    private static func unknownHeaderNote(_ header: String, line: Int) -> ParseDiagnostic? {
        let word = String(header.split(whereSeparator: \.isWhitespace).first ?? "")
        guard let type = headerWords.first(where: { word.hasPrefix($0.prefix) }),
              !type.words.contains(word) else { return nil }
        return .init(severity: .note, line: line,
                     message: "unknown header '\(word)'; read as a \(type.readAs)")
    }

    /// Explains a source that `parse` rejects, or, for a source it accepts,
    /// notes what it left out, what it has nothing to draw for, and a header
    /// that only began with a type's name (`.note`s). Deliberately cheap — safe
    /// to call on every parse to build an error UI, a log line, or a host's
    /// "show the source instead" check:
    ///
    /// ```swift
    /// guard let diagram = MermaidParser.parse(source) else {
    ///     let reasons = MermaidParser.diagnose(source)
    ///     // "line 1: unknown diagram type 'flowchar' — did you mean 'flowchart'?"
    /// }
    /// ```
    ///
    /// Styling the renderer ignores on purpose is a separate, opt-in signal:
    /// pass `includeIgnoredStyling: true` to also get a `.info` at each
    /// `classDef`/`class`/`style`/`linkStyle` line the diagram didn't draw, and
    /// at each inline `:::class` binding, so a host can say "styling not
    /// shown" without treating the diagram as one to fall back from.
    public static func diagnose(_ source: String, includeIgnoredStyling: Bool = false) -> [ParseDiagnostic] {
        // Whole-source guards, in the same order parse() applies them.
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return [.init(severity: .error, line: nil, message: "source is empty")]
        }
        guard source.count <= maxTextSize else {
            return [.init(severity: .error, line: nil,
                          message: "source is \(source.count) characters; the cap is \(maxTextSize) (MermaidParser.maxTextSize)")]
        }

        // Normalize Windows line endings once, here and in `parseWithMetadata`
        // (#140): a trailing `\r` defeats dispatch and value parsing alike.
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        // Locate the header: first line that isn't blank or a %% comment.
        let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let headerIndex = rawLines.firstIndex(where: { !$0.isEmpty && !$0.hasPrefix("%%") }) else {
            return [.init(severity: .error, line: nil, message: "source contains only comments/blank lines")]
        }
        let header = rawLines[headerIndex]
        let headerLine = headerIndex + 1
        let headerWord = String(header.split(separator: " ").first ?? "")

        if let diagram = parse(normalized) {
            let notes = notesForParsedSource(normalized)
            guard includeIgnoredStyling else { return notes }
            // Source order, so a host showing the lines reads them in order.
            return (notes + ignoredStylingNotes(diagram, source: normalized)).sorted { ($0.line ?? 0) < ($1.line ?? 0) }
        }

        // The header was recognized but the parse still failed: either the
        // flowchart edge cap, or a body the type parser couldn't use.
        if knownHeaders.contains(where: { header.hasPrefix(commonPrefixKey($0)) }) {
            if header.hasPrefix("graph") || header.hasPrefix("flowchart") {
                // Distinguish the edge cap from an empty/broken body.
                let statements = joinedFlowchartLines(rawLines.filter { !$0.isEmpty && !$0.hasPrefix("%%") })
                    .flatMap { flowchartStatements($0.text) }
                if let first = statements.first,
                   let chart = parseFlowchart(header: first, body: Array(statements.dropFirst())),
                   chart.edges.count > maxEdges {
                    return [.init(severity: .error, line: nil,
                                  message: "flowchart has \(chart.edges.count) edges; the cap is \(maxEdges) (MermaidParser.maxEdges)")]
                }
            }
            return [.init(severity: .error, line: headerLine,
                          message: "recognized '\(headerWord)' but the body produced no usable content — check the type's core syntax")]
        }

        // Unknown header — suggest the nearest known one.
        if let suggestion = nearestHeader(to: headerWord) {
            return [.init(severity: .error, line: headerLine,
                          message: "unknown diagram type '\(headerWord)' — did you mean '\(suggestion)'?")]
        }
        return [.init(severity: .error, line: headerLine,
                      message: "unknown diagram type '\(headerWord)'")]
    }

    /// A `.note` for each statement a flowchart that parses set aside, and for
    /// each statement an unquoted `[` or `(` folded the lines after it into, at
    /// the line the statement starts on; for a pie chart, one per slice mermaid
    /// rejects but the chart still draws around (a negative value); for any
    /// other type, one for a header whose word isn't a spelling of the type it
    /// dispatched to.
    private static func notesForParsedSource(_ source: String) -> [ParseDiagnostic] {
        let body = contentLines(source)
        guard let header = body.first else { return [] }
        if header.text.hasPrefix("pie") {
            var notes: [ParseDiagnostic] = []
            _ = parsePie(header: header.text, body: body.dropFirst().map(\.text)) { index, reason in
                notes.append(.init(severity: .note, line: body[index + 1].line, message: reason))
            }
            // The header's own note comes first: it is on the line above.
            return (unknownHeaderNote(header.text, line: header.line).map { [$0] } ?? []) + notes
        }
        guard header.text.hasPrefix("graph") || header.text.hasPrefix("flowchart") else {
            return unknownHeaderNote(header.text, line: header.line).map { [$0] } ?? []
        }

        // Each statement, with the line it starts on and whether an unquoted
        // opener folded the lines after it into its label.
        let statements: [(text: String, line: Int, foldedUnquoted: Bool)] =
            joinedFlowchartLines(body.map(\.text)).flatMap { statement in
                flowchartStatements(statement.text).enumerated().map { offset, text in
                    (text: text, line: body[statement.line].line,
                     foldedUnquoted: offset == 0 && statement.foldedUnquoted)
                }
            }
        guard let first = statements.first else { return [] }

        // Each note with the statement it's about, so they come back in source
        // order.
        var notes: [(order: Int, note: ParseDiagnostic)] = []
        // An unquoted `[` or `(` left open reads the next line as its label, as
        // mermaid does (`A[one` then `continues]` is one node). An author who
        // meant two statements can't tell from the diagram — one node whose
        // label swallowed the next line, `one` newline `B[two` — so the line is
        // named and they can look.
        for (index, statement) in statements.enumerated() where statement.foldedUnquoted {
            notes.append((index, .init(
                severity: .note, line: statement.line,
                message: "an unquoted '[' or '(' was left open, so the next line was read as text; check nothing was swallowed")))
        }
        let chart = parseFlowchart(header: first.text, body: statements.dropFirst().map(\.text)) { index, reason in
            notes.append((index, .init(severity: .note, line: statements[index + 1].line, message: reason)))
        }
        if let chart, chart.nodes.isEmpty, chart.subgraphs.isEmpty {
            notes.append((Int.max, .init(severity: .note, line: first.line,
                                         message: "the flowchart has no nodes, so there's nothing to draw; it renders empty")))
        }
        return notes.sorted { $0.order < $1.order }.map(\.note)
    }

    /// The source's body lines as the parsers see them — front matter and the
    /// `accTitle:`/`accDescr:` statements stripped, blanks and `%%` comments
    /// dropped, each trimmed — with its 1-based line in the source.
    private static func contentLines(_ source: String) -> [(text: String, line: Int)] {
        strippingMetadata(from: source).lines
            .map { (text: $0.text.trimmingCharacters(in: .whitespaces), line: $0.line) }
            .filter { !$0.text.isEmpty && !$0.text.hasPrefix("%%") }
    }

    /// A `.info` at each line whose styling the renderer drops on purpose, in
    /// source order — the opt-in half of `diagnose`. Only the statements the
    /// type's parser actually skips as styling: the theme draws every node the
    /// same, so a host that wants to say "the colours aren't shown" has no
    /// other way to tell that the source asked for them.
    private static func ignoredStylingNotes(_ diagram: MermaidDiagram, source: String) -> [ParseDiagnostic] {
        // A styling keyword, and whether the type's parser requires it to end
        // where it does (`style A …`) or skips any statement only BEGINNING
        // with it — block's and venn's tests are bare prefixes, so `styleset
        // fill:red` is dropped there too, and the scan says so.
        let keywords: [(text: String, wholeWord: Bool)]
        // Flowchart and treemap strip an inline `:::className` binding out of
        // wherever it lands in a statement (`A --> B:::hot`), so it is never a
        // statement-initial keyword and gets its own test.
        let inlineClass: Bool
        switch diagram {
        case .flowchart:
            keywords = [("classDef", true), ("class", true), ("style", true), ("linkStyle", true)]
            inlineClass = true
        case .block:
            keywords = [("classDef", false), ("class", true), ("style", false)]
            inlineClass = false
        case .treemap:
            keywords = [("classDef", true), ("class", true)]
            inlineClass = true
        case .venn:
            keywords = [("style", false), ("classDef", true), ("class", true)]
            inlineClass = false
        default: return []
        }

        let lines = contentLines(source)
        // A flowchart's `;`-joined statements are styling one at a time
        // (`A --> B; classDef hot fill:#f96`), so it reads them as the parser
        // does; the other types are one statement per line.
        let statements: [(text: String, line: Int)]
        if case .flowchart = diagram {
            statements = joinedFlowchartLines(lines.map(\.text)).flatMap { statement in
                flowchartStatements(statement.text).map { (text: $0, line: lines[statement.line].line) }
            }
        } else {
            statements = lines
        }

        return statements.compactMap { statement in
            if let keyword = keywords.first(where: {
                $0.wholeWord ? startsWithKeyword(statement.text, $0.text) : statement.text.hasPrefix($0.text)
            }) {
                return ParseDiagnostic(
                    severity: .info, line: statement.line,
                    message: "'\(keyword.text)' styling is ignored; the theme draws the diagram in its own colours")
            }
            guard inlineClass, statement.text.contains(":::") else { return nil }
            return ParseDiagnostic(
                severity: .info, line: statement.line,
                message: "an inline ':::class' binding is ignored; the theme draws the diagram in its own colours")
        }
    }

    /// The prefix `parse` actually matches for a canonical header ("pie"
    /// matches "pie showData", "C4Context" is matched via "C4"…).
    private static func commonPrefixKey(_ canonical: String) -> String {
        if canonical.hasPrefix("C4") { return "C4" }
        if canonical == "stateDiagram-v2" { return "stateDiagram" }
        // block-beta is matched by parse() in FULL (a bare "block" is not a
        // recognized header), unlike the other -beta types which match on
        // their stem.
        if canonical == "block-beta" { return "block-beta" }
        if let dash = canonical.firstIndex(of: "-") { return String(canonical[..<dash]) }
        return canonical
    }

    /// Case-insensitive nearest known header within a small edit distance —
    /// generous enough for typos, strict enough not to "correct" arbitrary text.
    private static func nearestHeader(to word: String) -> String? {
        guard !word.isEmpty else { return nil }
        var best: (header: String, distance: Int)?
        for header in knownHeaders {
            let d = editDistance(word.lowercased(), header.lowercased())
            if best == nil || d < best!.distance { best = (header, d) }
        }
        guard let best, best.distance <= max(2, word.count / 4) else { return nil }
        return best.header
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a.utf8), b = Array(b.utf8)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                current[j] = min(previous[j] + 1, current[j - 1] + 1, substitution)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
