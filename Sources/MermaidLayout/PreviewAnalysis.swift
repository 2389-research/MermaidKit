import Foundation

/// A snapshot's parsed candidate, the metadata it carries, the diagnostics the
/// parse earned and the unfinished tail it withheld — what
/// `MermaidParser.analyzePreview(_:)` returns for a host that asks about exactly
/// the text it has right now (see `docs/notes/preview-semantics.md`).
///
/// Both questions a streaming host has are answered from one analysis: *what can
/// I draw right now?* (`diagram`) and *is this what the author wrote?*
/// (`verdict`, `diagnostics`). The host owns the source — it decides when to
/// ask, what to display and when to replace it — so this holds no session, no
/// history and no previous candidate.
public struct PreviewAnalysis: Hashable, Sendable {

    /// What one snapshot's analysis can promise about the source it was given.
    public enum Verdict: String, Hashable, Sendable {
        /// The analysis withheld nothing from the text it was given: the whole
        /// input parsed. A `.note` in `diagnostics` still means the parser set
        /// something aside — for a flowchart, a statement it couldn't read —
        /// so this is a promise about this analysis, not proof that the
        /// author's last statement is finished. Only the host knows when text
        /// stops arriving.
        case complete
        /// A trailing unfinished statement was withheld: `diagram` is the parse
        /// of everything before it — safe to draw, not final — and `pending` is
        /// the tail, expressed against the unmodified input.
        case prefix
        /// No diagram can be drawn from this text. Keep whatever is on screen;
        /// `diagnostics` says why, and names the line the source ends inside
        /// when the dialect can see one.
        case unsafe
    }

    /// The withheld tail: an exact suffix of the analysed input — nothing
    /// trimmed, re-wrapped or synthesized, so a host can keep its own
    /// indentation and show the text as the author wrote it.
    public struct Pending: Hashable, Sendable {
        /// From the unfinished statement's first non-whitespace character to
        /// the end of the input.
        public let text: String
        /// The 1-based line in the unmodified input where `text` starts.
        public let startLine: Int
        /// The UTF-8 offset into the unmodified input where `text` starts.
        public let startUTF8Offset: Int
    }

    public let verdict: Verdict
    /// The parsed candidate. Non-nil exactly when `verdict != .unsafe`.
    public let diagram: MermaidDiagram?
    /// The source's front-matter/accessibility metadata — always what
    /// `MermaidParser.metadata(in:)` reports for the same text, whatever the
    /// verdict, because metadata describes the source and not the diagram.
    public let metadata: DiagramMetadata
    /// For `.complete` and `.prefix`, the notes of the parse that drew
    /// `diagram`, at their original line numbers; for `.unsafe`, why nothing is
    /// drawable and which unfinished statement the source ends inside.
    public let diagnostics: [ParseDiagnostic]
    /// The withheld tail. Non-nil exactly when `verdict == .prefix`.
    public let pending: Pending?
}

extension MermaidParser {

    /// One stateless call over the Mermaid text a host has right now: what can
    /// be drawn from exactly this input, the metadata it carries, and what the
    /// parser set aside or refused.
    ///
    /// A host that is still receiving text asks again on every snapshot;
    /// nothing is remembered between calls, so an append, an edit, a deletion
    /// and a paste need no bookkeeping — the answer is a function of the string
    /// alone. `diagram` is a parsed candidate, never pixels: hand it to
    /// `MermaidRenderer.renderImage(diagram:theme:spacing:metadata:)` or to a
    /// layout engine when the host decides it should be drawn.
    ///
    /// ```swift
    /// func refreshPreview(from text: String) {
    ///     let analysis = MermaidParser.analyzePreview(text)
    ///     if let diagram = analysis.diagram {
    ///         canvas.show(diagram)                     // safe to draw
    ///     }                                            // nil: keep the last frame
    ///     report(analysis.diagnostics)                 // notes, or why not
    ///     caption = analysis.metadata.title ?? analysis.diagram?.titleText
    /// }
    ///
    /// func streamEnded(_ originalSource: String) {     // text stopped arriving
    ///     let settled = MermaidParser.analyzePreview(originalSource)
    ///     // The author's verdict about what they wrote is the whole source's,
    ///     // not the prefix that drew: for `.prefix`, `settled.diagnostics`
    ///     // describe only the drawn prefix and never the withheld tail.
    ///     report(MermaidParser.diagnose(originalSource))
    ///     if let pending = settled.pending { showStillTyping(pending.text) }
    /// }
    /// ```
    ///
    /// What it withholds, and what it doesn't: a flowchart whose source ends
    /// inside a label or a link with no destination (`flowchart TD\nA --> B\nB -->`)
    /// comes back as `.prefix` — `diagram` is the parse of everything before the
    /// tail, so the first edge stays drawable, and `pending` is the tail exactly
    /// as written for the host to show as still arriving. A tail is withheld
    /// only where the flowchart lexer can see that the statement never reached a
    /// boundary; every other dialect gets an ordinary `.complete` or `.unsafe`
    /// and never a `.prefix`, because an unsupported recovery is not proof of
    /// completeness. Nothing is trimmed, re-wrapped or synthesized to make a
    /// tail close.
    public static func analyzePreview(_ source: String) -> PreviewAnalysis {
        // Metadata describes the source and not the diagram, so it is reported
        // even when nothing can be drawn — where `parseWithMetadata` returns nil
        // and loses it. `metadata(in:)` is the entry point that answers "what
        // metadata does this text carry", so it is asked directly: its answer
        // reads the text as written, and a line scan costs little beside the
        // parse below.
        let metadata = metadata(in: source)

        // Whole-input guards, worded exactly as `diagnose` words them: a
        // snapshot past a cap is refused, never truncated into something
        // drawable and never quietly best-efforted.
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return PreviewAnalysis(verdict: .unsafe, diagram: nil, metadata: metadata,
                                   diagnostics: [.init(severity: .error, line: nil,
                                                       message: "source is empty")],
                                   pending: nil)
        }
        guard source.count <= maxTextSize else {
            return PreviewAnalysis(verdict: .unsafe, diagram: nil, metadata: metadata,
                                   diagnostics: [.init(severity: .error, line: nil,
                                                       message: "source is \(source.count) characters; the cap is \(maxTextSize) (MermaidParser.maxTextSize)")],
                                   pending: nil)
        }

        let normalized = normalizedLineEndings(source)
        let analysis = sourceAnalysis(normalized)
        // An unfinished flowchart tail is withheld, not reported as an error:
        // the candidate is the parse of everything before it, and the tail is
        // handed back as the exact suffix of the source the host is still
        // typing. One shorter prefix is analysed — the one the tail starts at —
        // never every prefix on the way. A prefix that draws nothing leaves the
        // snapshot unsafe, so a cap it trips is reported rather than hidden.
        // The prefix is tried even when the full parse tripped `maxEdges`: a
        // withheld tail can carry an edge of its own (`Z --> Q["open` still
        // reads `Z --> Q`), so an over-cap full parse doesn't imply an over-cap
        // prefix. Finding the tail re-lexes the flowchart, so it is located
        // once, here, and the note at the bottom is handed it.
        let tail = unfinishedFlowchartStatement(in: analysis.content)
        if let tail {
            // `written` ends where the tail begins, so its last line's start is
            // the column the tail starts at — a `;`-separated statement begins
            // mid-line, and an unfinished label on its own line at column 0.
            let written = String(normalized.prefix(tail.offset))
            let column = written.count - (written.lastIndex(of: "\n").map {
                written.distance(from: written.startIndex, to: $0) + 1
            } ?? 0)
            let drawn = sourceAnalysis(written)
            guard let diagram = drawn.diagram else {
                // The tail is known, so the full parse's diagram is not a
                // complete answer for this text: it can draw an edge the
                // unfinished statement carries (`A --> B & C["open` keeps
                // `A --> B`). What the author wrote before that statement drew
                // nothing, and refusing it is the honest verdict — the error
                // says why nothing before the tail is drawable, the note names
                // the line the author stopped on. When the prefix holds nothing
                // at all (the header itself is unfinished) the reason is the
                // whole text's: "only comments/blank lines" would describe a
                // prefix nobody wrote.
                var diagnostics = written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? rejection(in: normalized, edgesOverCap: analysis.edgesOverCap)
                    : rejection(in: written, edgesOverCap: drawn.edgesOverCap)
                diagnostics += unfinishedTailNotes(tail)
                return PreviewAnalysis(verdict: .unsafe, diagram: nil, metadata: metadata,
                                       diagnostics: diagnostics, pending: nil)
            }
            let start = sourceIndex(line: tail.line, column: column, in: source)
            let pending = PreviewAnalysis.Pending(
                text: String(source[start...]), startLine: tail.line,
                startUTF8Offset: source.utf8.distance(from: source.startIndex, to: start))
            return PreviewAnalysis(verdict: .prefix, diagram: diagram, metadata: metadata,
                                   diagnostics: drawn.notes, pending: pending)
        }
        if let diagram = analysis.diagram {
            return PreviewAnalysis(verdict: .complete, diagram: diagram, metadata: metadata,
                                   diagnostics: analysis.notes, pending: nil)
        }
        // Nothing can be drawn and no tail is in sight: say why, in `diagnose`'s
        // own words for this exact source.
        return PreviewAnalysis(verdict: .unsafe, diagram: nil, metadata: metadata,
                               diagnostics: rejection(in: normalized, edgesOverCap: analysis.edgesOverCap),
                               pending: nil)
    }

    /// A `.note` naming the statement the source ends inside, for a snapshot
    /// that drew nothing. The `.error` beside it says why no diagram can be
    /// drawn; this says which line the author stopped on, in the dialect that
    /// can see it.
    ///
    /// Only flowchart claims a boundary it can see. Every other dialect drops a
    /// half-written last statement without a diagnostic and has no boundary
    /// table, so nothing is claimed about its tail: an unsupported recovery is
    /// not proof of completeness.
    ///
    /// Takes the tail `analyzePreview` already located, nil included, so a
    /// snapshot that drew nothing doesn't re-lex the flowchart to find it again.
    static func unfinishedTailNotes(_ statement: (text: String, line: Int, offset: Int)?) -> [ParseDiagnostic] {
        guard let statement else { return [] }
        let written = statement.text.count > 60
            ? String(statement.text.prefix(57)) + "…"
            : statement.text
        return [.init(severity: .note, line: statement.line,
                      message: "unfinished statement '\(written)'; the source ends before it does")]
    }

    /// The statement the source ends inside, with the 1-based line it starts on
    /// and the character offset into the analysed source where its text begins
    /// — a label it never closed (`A["Ti`, `A -->|lab`, `A -- text`) or a link
    /// with no destination (`A -->`, `A ---`, `A -.->`, `A -->|label|`).
    ///
    /// Nil when the last statement reached a boundary — a statement that stops
    /// anywhere else (`@@@`, `A --> B &`) is one the parser can justify calling
    /// unreadable, not one it can justify calling unfinished — and nil for every
    /// dialect but flowchart, which has no boundary table here.
    static func unfinishedFlowchartStatement(in content: [(text: String, line: Int, offset: Int)])
        -> (text: String, line: Int, offset: Int)? {
        guard let header = content.first,
              header.text.hasPrefix("graph") || header.text.hasPrefix("flowchart") else { return nil }
        // The source as the flowchart parsers read it: a line folds into the
        // statement whose label it leaves open, and `;` splits one line into
        // several statements, only the last of which can still be open. Only
        // that last statement can be the tail, so only it is mapped back to the
        // line and column the author sees.
        var last: (text: String, line: Int, offset: Int, unclosed: Bool)?
        for line in joinedFlowchartLines(content.map(\.text)) {
            let texts = flowchartStatements(line.text)
            guard let text = texts.last else { continue }
            // Where the last statement starts in the joined text: one cursor
            // advances from each earlier statement's end, so the scan is a
            // single forward pass over the joined line rather than a rescan
            // from its start for every statement — a label folded across many
            // lines can close into a line that carries many statements.
            var cursor = line.text.startIndex
            var position = 0
            for earlier in texts.dropLast() {
                guard let found = line.text.range(of: earlier, range: cursor..<line.text.endIndex)
                else { break }
                position += line.text.distance(from: cursor, to: found.lowerBound) + earlier.count
                cursor = found.upperBound
            }
            if let found = line.text.range(of: text, range: cursor..<line.text.endIndex) {
                position += line.text.distance(from: cursor, to: found.lowerBound)
            }
            // The `\n`s the lexer joined across, so a position in the joined
            // text lands on the source line it was written on.
            let breaks = line.text.enumerated().compactMap { $0.element == "\n" ? $0.offset : nil }
            let folded = breaks.prefix(while: { $0 < position }).count
            let physical = content[line.line + folded]
            let column = folded == 0 ? position : position - (breaks[folded - 1] + 1)
            last = (text, physical.line, physical.offset + column, line.unclosed)
        }
        guard let last else { return nil }
        // Joining sees delimiters in trailing comments (`A --> B; %% [`).
        // Confirm the opener survives statement splitting before withholding it.
        if last.unclosed, joinedFlowchartLines([last.text]).first?.unclosed == true {
            return (last.text, last.line, last.offset)
        }
        return endsInBareLink(flowchartSyntax(last.text))
            ? (last.text, last.line, last.offset) : nil
    }

    /// The index in the source as written of the tail's first character: the
    /// normalized text keeps a line's characters, so the same line and column
    /// point at the same character in `source` — a CRLF source only loses a
    /// `\r` that no column reaches.
    private static func sourceIndex(line: Int, column: Int, in source: String) -> String.Index {
        var index = source.startIndex
        var current = 1
        // `\r\n` is one Character in Swift, and one line break here, as it is
        // for `normalizedLineEndings`.
        let breaks: Set<Character> = ["\r\n", "\r", "\n"]
        while current < line, index < source.endIndex {
            let character = source[index]
            index = source.index(after: index)
            if breaks.contains(character) { current += 1 }
        }
        var remaining = column
        while remaining > 0, index < source.endIndex,
              !breaks.contains(source[index]) {
            index = source.index(after: index)
            remaining -= 1
        }
        return index
    }

    /// Whether a statement's syntax stops at a link with nothing after it — the
    /// destination is the node the link points at, so `A -->`, `A ---`,
    /// `A -.->`, `A --o`, `A ==>`, `A ~~~` and `A -->|label|` are still waiting
    /// for one.
    ///
    /// Read from the masked syntax, so a link written inside a label
    /// (`A["-->"]`) can't pass for one, and following the shapes the parser's
    /// own `linkPattern` reads as a whole link: solid (`--`, `---`, `--x`),
    /// thick (`==`, `===`, `==>`), dotted (`-.-`, `-.->`, `-..->`) and
    /// invisible (`~~~`). A run of link characters that is none of those —
    /// `..-`, `-=-` — is malformed rather than unfinished, so it is left to the
    /// diagnosis the parser already has for it.
    private static func endsInBareLink(_ syntax: [Character]) -> Bool {
        var end = syntax.count
        func trimTrailingBlanks() {
            while end > 0, syntax[end - 1] == " " || syntax[end - 1] == "\t" { end -= 1 }
        }
        trimTrailingBlanks()
        // `A -->|label|`: the label is masked, so its delimiters are the last
        // two `|`s in the syntax and no destination follows the second.
        if end > 0, syntax[end - 1] == "|" {
            var open = end - 1
            while open > 0, syntax[open - 1] != "|" { open -= 1 }
            guard open > 0 else { return false }
            end = open - 1
            trimTrailingBlanks()
        }
        // Invisible links have no arrowhead and require at least three tildes.
        if end >= 3, syntax[(end - 3)..<end].allSatisfy({ $0 == "~" }) { return true }
        var head = false
        if end > 0, [">", "x", "o"].contains(syntax[end - 1]) {
            head = true
            end -= 1
        }
        let bodyEnd = end
        while end > 0, ["-", "=", "."].contains(syntax[end - 1]) { end -= 1 }
        let body = syntax[end..<bodyEnd]
        guard !body.isEmpty else { return false }
        let marks = Set(body)
        // Solid and thick bodies are one repeated character: two or more with a
        // head (`-->`, `==o`), three or more without (`---`, `===`).
        if marks == ["-"] || marks == ["="] {
            return head ? body.count >= 2 : body.count >= 3
        }
        // Dotted is the one body that mixes marks, and it opens with a `-`: one
        // or more dots between two of them (`-.-`, `-..->`). A run like `..-`
        // is not a link the parser reads, so it isn't a link waiting either.
        return body.count >= 3 && marks == ["-", "."]
            && body.first == "-" && body.last == "-"
            && body.dropFirst().dropLast().allSatisfy { $0 == "." }
    }
}
