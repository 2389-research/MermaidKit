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
    /// ```
    ///
    /// What it does not do yet is withhold an unfinished flowchart tail:
    /// `flowchart TD\nA --> B\nB -->` draws the first edge and reports the
    /// half-typed second as a `.note` at its own line, so the earlier prefix is
    /// never handed back as if nothing were missing. The `.prefix` verdict and
    /// the `Pending` tail above are the settled shape of that step; no analysis
    /// returns them yet.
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
        if let diagram = analysis.diagram {
            return PreviewAnalysis(verdict: .complete, diagram: diagram, metadata: metadata,
                                   diagnostics: analysis.notes, pending: nil)
        }
        // Nothing can be drawn: say why, then name the statement the source ends
        // inside at its own line — the error is about the diagram, the note is
        // about the line the author stopped on, and no note an earlier line
        // earned is reworded to say it.
        var diagnostics = rejection(in: normalized, edgesOverCap: analysis.edgesOverCap)
        diagnostics += unfinishedTailNotes(in: analysis.content)
        return PreviewAnalysis(verdict: .unsafe, diagram: nil, metadata: metadata,
                               diagnostics: diagnostics, pending: nil)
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
    static func unfinishedTailNotes(in content: [(text: String, line: Int)]) -> [ParseDiagnostic] {
        guard let statement = unfinishedFlowchartStatement(in: content) else { return [] }
        let written = statement.text.count > 60
            ? String(statement.text.prefix(57)) + "…"
            : statement.text
        return [.init(severity: .note, line: statement.line,
                      message: "unfinished statement '\(written)'; the source ends before it does")]
    }

    /// The statement the source ends inside, with the 1-based line it starts on
    /// — a label it never closed (`A["Ti`, `A -->|lab`, `A -- text`) or a link
    /// with no destination (`A -->`, `A ---`, `A -.->`, `A -->|label|`).
    ///
    /// Nil when the last statement reached a boundary — a statement that stops
    /// anywhere else (`@@@`, `A --> B &`) is one the parser can justify calling
    /// unreadable, not one it can justify calling unfinished — and nil for every
    /// dialect but flowchart, which has no boundary table here.
    static func unfinishedFlowchartStatement(in content: [(text: String, line: Int)]) -> (text: String, line: Int)? {
        guard let header = content.first,
              header.text.hasPrefix("graph") || header.text.hasPrefix("flowchart") else { return nil }
        // The source as the flowchart parsers read it: a line folds into the
        // statement whose label it leaves open, and `;` splits one line into
        // several statements, only the last of which can still be open.
        var statements: [(text: String, line: Int, unclosed: Bool)] = []
        for line in joinedFlowchartLines(content.map(\.text)) {
            let texts = flowchartStatements(line.text)
            for (offset, text) in texts.enumerated() {
                statements.append((text: text, line: content[line.line].line,
                                   unclosed: offset == texts.count - 1 && line.unclosed))
            }
        }
        guard let last = statements.last else { return nil }
        if last.unclosed { return (last.text, last.line) }
        return endsInBareLink(flowchartSyntax(last.text)) ? (last.text, last.line) : nil
    }

    /// Whether a statement's syntax stops at a link with nothing after it — the
    /// destination is the node the link points at, so `A -->`, `A ---`,
    /// `A -.->`, `A --o`, `A ==>` and `A -->|label|` are still waiting for one.
    ///
    /// Read from the masked syntax, so a link written inside a label
    /// (`A["-->"]`) can't pass for one, and following the shapes mermaid's lexer
    /// reads as a whole link: two or more `-`, `=` or `.` with a head (`-->`,
    /// `-.->`, `==o`), or three or more on their own (`---`, `===`, `-.-`).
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
        var head = false
        if end > 0, [">", "x", "o"].contains(syntax[end - 1]) {
            head = true
            end -= 1
        }
        var run = 0
        while end > 0, ["-", "=", "."].contains(syntax[end - 1]) {
            end -= 1
            run += 1
        }
        return run >= 2 && (head || run >= 3)
    }
}
