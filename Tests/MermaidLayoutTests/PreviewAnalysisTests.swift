import XCTest
@testable import MermaidLayout

/// #151/#152: `MermaidParser.analyzePreview(_:)` — one stateless pass that
/// answers "what can I draw from exactly this text, what did the parser set
/// aside, and which trailing statement did it withhold" for a host that may
/// still be typing. The semantics it implements are pinned in
/// `docs/notes/preview-semantics.md`; the behavior it must not disturb is
/// pinned by `PreviewSemanticsCharacterizationTests`.
final class PreviewAnalysisTests: XCTestCase {

    /// Sources that draw something, and withhold nothing. Unfinished flowchart
    /// tails are not among them: those are `.prefix` (see `pendingFixtures`).
    private let drawingFixtures: [String] = [
        "flowchart TD\nA --> B\n",
        "flowchart TD\nA --> B\nB --> C",
        "flowchart TD\n",
        "flowchart TD\n%% a comment\nA --> B\nclassDef hot fill:#f96\nclass A hot\n",
        "---\ntitle: Hello\n---\nflowchart TD\nA --> B\n",
        "flowchart TD\naccTitle: Acc\nA --> B\n",
        "flowchart TD\r\nA --> B\r\n",
        "sequenceDiagram\nparticipant A\nA->>B: hi\n",
        "classDiagram\nclass A\nA <|-- B\n",
        "pie title T\n\"a\": 1\n\"b\": 2\n",
        "pie\n\"a\": 1\n\"b\": -2\n",
        "mindmap\n  root\n    child\n",
        "block-beta\n  columns 2\n  a b\n",
    ]

    /// Sources that end inside a flowchart statement the lexer can see has not
    /// reached a boundary: `.prefix`, with the tail handed back as an exact
    /// suffix of the input.
    private let pendingFixtures: [String] = [
        "flowchart TD\nA --> B\nB -->",
        "flowchart TD\nA --> B\nB -->\n",
        "flowchart TD\nA -->",
        "flowchart TD\nA --> B\nB --> C\nB -->|",
        "flowchart TD\nA[\"Ti",
        "flowchart TD\nA -->|lab",
        "flowchart TD\nA -- text",
        "flowchart TD\nA[\"Hello] --> B\nB -->",
        "---\ntitle: Hello\n---\nflowchart TD\nA --> B\nB -->",
        "flowchart TD\naccTitle: Acc\nA --> B\nB -->",
        "flowchart TD\r\nA --> B\r\nB -->",
        "flowchart TD\n  A --> B\n  B -->",
        "flowchart TD\nA --> B; B -->",
        "flowchart TD\nA --> B; %% [\nB -->",
        "flowchart TD\nA --> B\n%% a comment\nB -->",
        "flowchart TD\nA --> B\n\nB -->",
        "flowchart TD\nA[\"one\n\ntwo\"] --> B\nB -->",
        "flowchart TD\nA[\"节点\"] --> B; 节点 -->",
    ]

    /// Sources nothing can be drawn from, whose diagnostics are exactly
    /// `diagnose`'s — no unfinished flowchart tail among them.
    private let rejectedFixtures: [String] = [
        "",
        "   \n\n\t",
        "%% only a comment\n",
        "flowchar TD\nA --> B\n",
        "flowchart TD\n@@@\n",
        "sequenceDiagram\n",
        String(repeating: "flowchart TD\n", count: 5_000),
        "flowchart TD\n" + (0...MermaidParser.maxEdges).map { "A --> B\($0)" }.joined(separator: "\n"),
    ]

    /// The 1-based line the byte at `offset` falls on, counting `\r\n`, `\r`
    /// and `\n` each as one break — what the author sees.
    private func line(containingUTF8Offset offset: Int, of source: String) -> Int {
        var line = 1
        for character in String(decoding: source.utf8.prefix(offset), as: UTF8.self) {
            if character == "\r\n" || character == "\r" || character == "\n" { line += 1 }
        }
        return line
    }

    private func edges(_ diagram: MermaidDiagram?) -> [String] {
        guard case .flowchart(let chart)? = diagram else { return [] }
        return chart.edges.map { "\($0.from)->\($0.to)" }
    }

    // MARK: Parity with the entry points that came before

    /// For a source that draws, the snapshot is the three older answers in one
    /// pass: `parseWithMetadata`'s diagram and metadata, `diagnose`'s notes.
    func testADrawableSnapshotMatchesParseWithMetadataAndDiagnose() throws {
        for source in drawingFixtures {
            let analysis = MermaidParser.analyzePreview(source)
            let parsed = try XCTUnwrap(MermaidParser.parseWithMetadata(source), source)
            XCTAssertEqual(analysis.verdict, .complete, source)
            XCTAssertEqual(analysis.diagram, parsed.diagram, source)
            XCTAssertEqual(analysis.metadata, parsed.metadata, source)
            XCTAssertEqual(analysis.metadata, MermaidParser.metadata(in: source), source)
            XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(source), source)
            XCTAssertNil(analysis.pending, source)
            XCTAssertEqual(analysis, MermaidParser.analyzePreview(source), "\(source): no memory between calls")
        }
    }

    /// For a source that draws nothing, the snapshot's diagnostics are the
    /// words `diagnose` already used — the caps, the empty source, the
    /// recognized-but-empty body, the unknown header and its suggestion.
    func testARejectedSnapshotMatchesDiagnose() {
        for source in rejectedFixtures {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertEqual(analysis.verdict, .unsafe, source)
            XCTAssertNil(analysis.diagram, source)
            XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(source), source)
            XCTAssertNil(analysis.pending, source)
        }
    }

    /// The ignored-styling report stays `diagnose`'s opt-in: a snapshot never
    /// carries a `.info`, and asking for styling elsewhere changes nothing it
    /// said.
    func testIgnoredStylingStaysDiagnosesOptIn() {
        for source in drawingFixtures + rejectedFixtures {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertFalse(analysis.diagnostics.contains { $0.severity == .info }, source)
            XCTAssertEqual(MermaidParser.diagnose(source),
                           analysis.diagnostics.filter { $0.severity != .info }, source)
            XCTAssertEqual(MermaidParser.diagnose(source, includeIgnoredStyling: true)
                .filter { $0.severity != .info },
                           MermaidParser.diagnose(source), source)
        }
    }

    /// The invariants the design settles, over every fixture: no diagram exactly
    /// when nothing is safe, a diagram whenever a verdict draws, and no tail
    /// without the verdict that withholds one.
    func testVerdictDiagramAndPendingAlwaysAgree() {
        for source in drawingFixtures + pendingFixtures + rejectedFixtures {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertEqual(analysis.verdict == .unsafe, analysis.diagram == nil, source)
            XCTAssertEqual(analysis.verdict == .prefix, analysis.pending != nil, source)
            XCTAssertEqual(analysis.verdict == .complete,
                           analysis.diagram != nil && analysis.pending == nil, source)
            XCTAssertEqual(analysis.metadata, MermaidParser.metadata(in: source), source)
        }
    }

    /// `pending.text` is the source's suffix byte for byte: nothing trimmed,
    /// re-wrapped or synthesized, so a host can keep its own indentation and
    /// show the tail as the author wrote it.
    func testPendingIsAnExactSuffixOfTheInput() throws {
        for source in pendingFixtures {
            let pending = try XCTUnwrap(MermaidParser.analyzePreview(source).pending, source)
            let start = source.utf8.index(source.utf8.startIndex, offsetBy: pending.startUTF8Offset)
            XCTAssertEqual(String(decoding: source.utf8[start...], as: UTF8.self), pending.text, source)
            XCTAssertEqual(source.utf8.count,
                           pending.startUTF8Offset + pending.text.utf8.count, source)
            XCTAssertEqual(pending.startLine, line(containingUTF8Offset: pending.startUTF8Offset, of: source),
                           source)
            XCTAssertFalse(pending.text.isEmpty, source)
            XCTAssertFalse(pending.text.first!.isWhitespace,
                           "\(source): a tail starts at its first non-whitespace character")
        }
    }

    // MARK: The #148 release-check stream, through the snapshot

    /// The epic's release check, chunk by chunk: `flowchart TD\nA --> B\n` + `B -->`
    /// + ` C\n`. The earlier preview survives the partial update, the second edge
    /// appears when its destination arrives, and the final path is the ordinary
    /// full analysis of the whole text.
    func testTheReleaseCheckStreamDrawsEachChunkAsItArrives() throws {
        let first = "flowchart TD\nA --> B\n"
        let typing = first + "B -->"
        let full = typing + " C\n"

        let firstSnapshot = MermaidParser.analyzePreview(first)
        XCTAssertEqual(firstSnapshot.verdict, .complete)
        XCTAssertEqual(edges(firstSnapshot.diagram), ["A->B"])
        XCTAssertEqual(firstSnapshot.diagnostics, [])

        let typingSnapshot = MermaidParser.analyzePreview(typing)
        XCTAssertEqual(typingSnapshot.verdict, .prefix)
        XCTAssertEqual(edges(typingSnapshot.diagram), ["A->B"], "the earlier preview survives")
        XCTAssertEqual(typingSnapshot.diagnostics, [])
        let pending = try XCTUnwrap(typingSnapshot.pending)
        XCTAssertEqual(pending.text, "B -->")
        XCTAssertEqual(pending.startLine, 3)

        let fullSnapshot = MermaidParser.analyzePreview(full)
        XCTAssertEqual(fullSnapshot.verdict, .complete)
        XCTAssertEqual(edges(fullSnapshot.diagram), ["A->B", "B->C"])
        XCTAssertEqual(fullSnapshot.diagnostics, [])
        XCTAssertNil(fullSnapshot.pending)
    }

    /// The half-typed second edge keeps the first drawable and hands the tail
    /// back unchanged: the prefix never comes back as a successful result for
    /// the text as it stands.
    func testADanglingTailIsWithheldWithTheEarlierEdges() throws {
        for source in ["flowchart TD\nA --> B\nB -->", "flowchart TD\nA --> B\nB -->\n"] {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertEqual(analysis.verdict, .prefix, source)
            XCTAssertEqual(edges(analysis.diagram), ["A->B"], source)
            XCTAssertEqual(analysis.diagnostics, [], source)
            let pending = try XCTUnwrap(analysis.pending, source)
            XCTAssertEqual(pending.text, source.hasSuffix("\n") ? "B -->\n" : "B -->", source)
            XCTAssertEqual(pending.startLine, 3, source)
            XCTAssertEqual(pending.startUTF8Offset, "flowchart TD\nA --> B\n".utf8.count, source)
        }
    }

    /// The tail keeps the line and column the author sees, behind front matter
    /// and beside a stripped `accTitle:`.
    func testTheTailKeepsItsOriginalLineNumber() throws {
        let frontMatter = "---\ntitle: Hello\n---\nflowchart TD\nA --> B\nB -->"
        let analysis = MermaidParser.analyzePreview(frontMatter)
        XCTAssertEqual(analysis.metadata.title, "Hello")
        XCTAssertEqual(edges(analysis.diagram), ["A->B"])
        XCTAssertEqual(try XCTUnwrap(analysis.pending).startLine, 6)
        XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose("---\ntitle: Hello\n---\nflowchart TD\nA --> B\n"))

        let accessibility = "flowchart TD\naccTitle: Acc\nA --> B\nB -->"
        let withTitle = MermaidParser.analyzePreview(accessibility)
        XCTAssertEqual(withTitle.metadata.accessibilityTitle, "Acc")
        XCTAssertEqual(try XCTUnwrap(withTitle.pending).startLine, 4)
        XCTAssertEqual(edges(withTitle.diagram), ["A->B"])
    }

    /// The final source's last line arrives complete without a terminator, so
    /// "did the last line finish" is never decided by a trailing byte.
    func testACompleteLastLineWithoutANewlineIsDrawable() {
        let analysis = MermaidParser.analyzePreview("flowchart TD\nA --> B\nB --> C")
        XCTAssertEqual(analysis.verdict, .complete)
        XCTAssertEqual(edges(analysis.diagram), ["A->B", "B->C"])
        XCTAssertEqual(analysis.diagnostics, [])
    }

    /// A malformed final line is not a tail: it is unreadable rather than
    /// unfinished, so the earlier edges stand and the line is named exactly as
    /// `diagnose` names it.
    func testAMalformedFinalLineKeepsTheLastGoodEdges() {
        let source = "flowchart TD\nA --> B\nB --> C\n@@@"
        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .complete)
        XCTAssertEqual(edges(analysis.diagram), ["A->B", "B->C"])
        XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(source))
        XCTAssertEqual(analysis.diagnostics.map(\.line), [4])
        XCTAssertNil(analysis.pending)
    }

    // MARK: Withholding the statement the source ends inside

    /// Nothing can be drawn and the line the author stopped on is named beside
    /// the reason: a cap the prefix trips is reported, never hidden behind a
    /// truncated preview.
    func testAnUnsafeSnapshotNamesTheUnfinishedStatementBesideTheReason() {
        let wide = "flowchart TD\n"
            + (0...MermaidParser.maxEdges).map { "A --> B\($0)" }.joined(separator: "\n") + "\nA -->"
        let analysis = MermaidParser.analyzePreview(wide)
        XCTAssertEqual(analysis.verdict, .unsafe)
        XCTAssertNil(analysis.diagram)
        XCTAssertNil(analysis.pending)
        XCTAssertEqual(analysis.diagnostics.map(\.severity), [.error, .note])
        XCTAssertEqual(analysis.diagnostics[0].message,
                       "flowchart has \(MermaidParser.maxEdges + 1) edges; the cap is \(MermaidParser.maxEdges) (MermaidParser.maxEdges)")
        XCTAssertEqual(analysis.diagnostics[1], .init(
            severity: .note, line: MermaidParser.maxEdges + 3,
            message: "unfinished statement 'A -->'; the source ends before it does"))
    }

    func testCommentDelimitersCannotHideAnEdge() {
        for comment in ["[", "\"", "A -->|"] {
            let result = MermaidParser.analyzePreview("flowchart TD\nA --> B; %% \(comment)")
            XCTAssertEqual(result.verdict, .complete, comment)
            XCTAssertEqual(edges(result.diagram), ["A->B"], comment)
            XCTAssertNil(result.pending)
        }
    }

    func testInvisibleLinkWaitsForDestination() {
        let source = "flowchart TD\nA --> B\nB ~~~~"
        XCTAssertEqual(MermaidParser.analyzePreview(source).pending?.text, "B ~~~~")
        let finished = MermaidParser.analyzePreview(source + " C")
        XCTAssertEqual(finished.verdict, .complete)
        XCTAssertEqual(edges(finished.diagram), ["A->B", "B->C"])
    }

    /// A comment after a real `;` boundary is a comment, not label text: the
    /// `[`, `"` or `|` it carries can't fold the line after it into the
    /// statement before it, so the statement after the comment is still
    /// reported as the tail it is.
    func testATrailingCommentCannotHideTheNextUnfinishedStatement() throws {
        for comment in ["[", "\"", "A -->|"] {
            let source = "flowchart TD\nA --> B; %% \(comment)\nB -->"
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertEqual(analysis.verdict, .prefix, comment)
            XCTAssertEqual(edges(analysis.diagram), ["A->B"], comment)
            let pending = try XCTUnwrap(analysis.pending, comment)
            XCTAssertEqual(pending.text, "B -->", comment)
            XCTAssertEqual(pending.startLine, 3, comment)
            XCTAssertEqual(pending.startUTF8Offset,
                           "flowchart TD\nA --> B; %% \(comment)\n".utf8.count, comment)
        }
    }

    /// A tail over a prefix that draws nothing is `.unsafe`, never `.complete`:
    /// the full parse can still draw the edge the unfinished statement carries
    /// (`A --> B & C["open` keeps `A --> B`), so presenting it whole would show
    /// text the author hasn't finished. The prefix's refusal is reported, and
    /// the line the author stopped on is named beside it.
    func testATailOverNothingDrawableIsUnsafe() {
        let source = "flowchart TD\n@@@\nA --> B & C[\"open"
        XCTAssertNotNil(MermaidParser.parse(source), "the full parse draws the unfinished statement's edge")

        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .unsafe)
        XCTAssertNil(analysis.diagram)
        XCTAssertNil(analysis.pending)
        XCTAssertEqual(analysis.diagnostics.map(\.severity), [.error, .note])
        XCTAssertEqual(analysis.diagnostics.first,
                       MermaidParser.diagnose("flowchart TD\n@@@\n").first,
                       "the error is about the prefix that would have been drawn")
        XCTAssertEqual(analysis.diagnostics.last?.line, 3)
        XCTAssertEqual(analysis.diagnostics.last?.message.contains("unfinished statement"), true)
    }

    /// An unfinished header has no text before its tail, so the reason it can't
    /// be drawn is the whole source's — the same words `diagnose` uses — beside
    /// the note naming the line the author stopped on.
    func testAnUnfinishedHeaderIsUnsafeWithTheWholeSourcesReason() {
        for source in ["flowchart TD[\"open", "flowchart TD -->"] {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertEqual(analysis.verdict, .unsafe, source)
            XCTAssertNil(analysis.diagram, source)
            XCTAssertNil(analysis.pending, source)
            XCTAssertEqual(analysis.diagnostics.map(\.severity), [.error, .note], source)
            XCTAssertEqual(analysis.diagnostics.first, MermaidParser.diagnose(source).first, source)
            XCTAssertEqual(analysis.diagnostics.last?.line, 1, source)
        }
    }

    /// A link suffix is matched against the connector forms the parser reads:
    /// a dotted link opens with a `-`, so `B ..-` is malformed rather than
    /// unfinished and keeps the note the parser already gives it, while every
    /// form the parser does read is still withheld as a tail.
    func testAMalformedLinkSuffixIsNotAwaitingADestination() {
        let source = "flowchart TD\nA --> B\nB ..-"
        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .complete)
        XCTAssertNil(analysis.pending)
        XCTAssertEqual(edges(analysis.diagram), ["A->B"])
        XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(source))
        XCTAssertFalse(analysis.diagnostics.isEmpty, "the malformed statement is still reported")

        for tail in ["B -.-", "B -.->", "B -..->", "B --x", "B ==o"] {
            XCTAssertEqual(MermaidParser.analyzePreview("flowchart TD\nA --> B\n\(tail)").pending?.text,
                           tail, tail)
        }
    }

    /// The tail of a folded line is mapped from its last statement alone: the
    /// label folds across lines and many `;`-separated statements close on the
    /// line it ends on. The tail is still the author's own text on the line the
    /// author wrote it on, found in one forward pass over the joined line.
    func testAFoldedLabelsLastStatementKeepsItsOwnLineAndColumn() throws {
        let fan = (1...40).map { "X\($0) --> Y\($0)" }.joined(separator: "; ")
        let source = "flowchart TD\nA[\"one\ntwo\nthree\"] --> B; \(fan); Z -->"

        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .prefix)
        XCTAssertEqual(edges(analysis.diagram).count, 41, "A->B and the 40 fan edges")
        let pending = try XCTUnwrap(analysis.pending)
        XCTAssertEqual(pending.text, "Z -->")
        XCTAssertEqual(pending.startLine, 4)
        XCTAssertEqual(pending.startUTF8Offset, source.utf8.count - "Z -->".utf8.count)
    }

    /// Every shape of unfinished link and label the flowchart lexer can see is
    /// withheld from the line its statement starts on: the header alone is the
    /// candidate, and the tail is the text the author wrote from there on.
    func testEveryUnfinishedFlowchartTailIsWithheldAtItsOwnLine() throws {
        let tails = ["A -->", "A ---", "A -.->", "A --o", "A ==>", "A ~~~", "A -->|label|",
                     "A & -->", "A[\"Ti", "A -- text", "A -->|lab"]
        for tail in tails {
            let analysis = MermaidParser.analyzePreview("flowchart TD\n\(tail)")
            XCTAssertEqual(analysis.verdict, .prefix, tail)
            XCTAssertEqual(edges(analysis.diagram), [], tail)
            let pending = try XCTUnwrap(analysis.pending, tail)
            XCTAssertEqual(pending.text, tail, tail)
            XCTAssertEqual(pending.startLine, 2, tail)
            XCTAssertEqual(pending.startUTF8Offset, "flowchart TD\n".utf8.count, tail)
            XCTAssertEqual(analysis.diagnostics, [
                .init(severity: .note, line: 1,
                      message: "the flowchart has no nodes, so there's nothing to draw; it renders empty"),
            ], tail)
        }
    }

    /// An unclosed label that swallowed earlier statements is one unfinished
    /// statement from the opener's line: everything before it — here just the
    /// header — is the candidate.
    func testAnUnclosedLabelWithholdsFromItsOpeningLine() throws {
        let analysis = MermaidParser.analyzePreview("flowchart TD\nA[\"Hello] --> B\nB -->")
        XCTAssertEqual(analysis.verdict, .prefix)
        XCTAssertEqual(edges(analysis.diagram), [])
        let pending = try XCTUnwrap(analysis.pending)
        XCTAssertEqual(pending.text, "A[\"Hello] --> B\nB -->")
        XCTAssertEqual(pending.startLine, 2)
        XCTAssertEqual(pending.startUTF8Offset, "flowchart TD\n".utf8.count)
    }

    /// A statement that is unreadable rather than unfinished is not withheld:
    /// the parser can justify "wrong" and cannot justify "unfinished", and an
    /// empty `&` endpoint reads the same as a typo.
    func testAnUnreadableStatementIsNotWithheldAsATail() {
        for source in ["flowchart TD\n@@@\n", "flowchart TD\nA --> B &\n", "flowchart TD\nend"] {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertNil(analysis.pending, "\(source): \(analysis.diagnostics)")
            XCTAssertFalse(analysis.diagnostics.contains { $0.message.contains("unfinished statement") },
                           "\(source): \(analysis.diagnostics)")
        }
    }

    /// A `;`-separated statement is withheld on its own, from the character it
    /// starts at on the physical line it shares with the statements before it.
    func testASemicolonSeparatedTailIsWithheldMidLine() throws {
        let analysis = MermaidParser.analyzePreview("flowchart TD; B -->")
        XCTAssertEqual(analysis.verdict, .prefix)
        XCTAssertEqual(edges(analysis.diagram), [])
        let pending = try XCTUnwrap(analysis.pending)
        XCTAssertEqual(pending.text, "B -->")
        XCTAssertEqual(pending.startLine, 1)
        XCTAssertEqual(pending.startUTF8Offset, "flowchart TD; ".utf8.count)
    }

    /// A `;` inside a label is a label's character, not a statement boundary: it
    /// neither splits the label off the candidate nor moves where the tail
    /// starts.
    func testASemicolonInsideALabelIsNotAStatementBoundary() throws {
        let analysis = MermaidParser.analyzePreview("flowchart TD\nA[\"a; b\"] --> B; B -->")
        XCTAssertEqual(analysis.verdict, .prefix)
        XCTAssertEqual(edges(analysis.diagram), ["A->B"])
        let pending = try XCTUnwrap(analysis.pending)
        XCTAssertEqual(pending.text, "B -->")
        XCTAssertEqual(pending.startLine, 2)
        XCTAssertEqual(pending.startUTF8Offset, "flowchart TD\nA[\"a; b\"] --> B; ".utf8.count)
    }

    /// A label a line leaves open folds the next line into one statement, as
    /// mermaid reads it, so a tail after a folded label starts after it.
    func testATailAfterAFoldedLabelStartsAfterIt() throws {
        let analysis = MermaidParser.analyzePreview("flowchart TD\nA[\"one\ntwo\"] --> B\nB -->")
        XCTAssertEqual(analysis.verdict, .prefix)
        XCTAssertEqual(edges(analysis.diagram), ["A->B"])
        XCTAssertEqual(try XCTUnwrap(analysis.pending).text, "B -->")
        XCTAssertEqual(try XCTUnwrap(analysis.pending).startLine, 4)
    }

    /// An unclosed block is not withheld: a `subgraph` without its `end` is a
    /// documented limitation of this milestone, not a promise, and calling it a
    /// tail would be a guess about a boundary the lexer does not read.
    func testAnUnclosedBlockIsNotWithheld() throws {
        let source = "flowchart TD\n  subgraph S\n    A --> B"
        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .complete)
        XCTAssertNil(analysis.pending)
        XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(source))
    }

    /// Dialects without a boundary table claim no tail: their half-written last
    /// statement is dropped silently, exactly as it is today, and the snapshot
    /// reports what the parse drew without inventing a pending suffix.
    func testDialectsWithoutBoundariesClaimNoTail() {
        let sources = ["sequenceDiagram\nparticipant A\nA->>B: hi\nB->>",
                       "pie title T\n\"a\": 1\n\"b\": ",
                       "classDiagram\nclass A\nA <|-- B\nB <|--"]
        for source in sources {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertEqual(analysis.verdict, .complete, source)
            XCTAssertNotNil(analysis.diagram, source)
            XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(source), source)
            XCTAssertFalse(analysis.diagnostics.contains { $0.message.contains("unfinished statement") },
                           source)
        }
    }

    /// Metadata describes the source, so it survives a body nothing can be drawn
    /// from — the gap `parseWithMetadata` has and this call closes — whether the
    /// body is wrong or still arriving.
    func testMetadataSurvivesABodyThatDrawsNothing() {
        let sources = ["---\ntitle: T\n---\nflowchart TD\n@@@",
                       "---\ntitle: T\n---\nflowchart TD\nA --"]
        for source in sources {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertNotEqual(analysis.verdict, .complete, source)
            XCTAssertNil(MermaidParser.parseWithMetadata(source), source)
            XCTAssertEqual(analysis.metadata.title, "T", source)
            XCTAssertEqual(analysis.metadata, MermaidParser.metadata(in: source), source)
        }
    }

    /// `metadata` is what `metadata(in:)` reports for the same text, even where
    /// the two existing entry points disagree: a CRLF front-matter fence closes
    /// with `---\r`, which `metadata(in:)` reads as written and
    /// `parseWithMetadata` reads normalized. Hosts get the `metadata(in:)` value
    /// here — the settled contract — and the divergence stays on record rather
    /// than being settled by a second opinion in this call.
    func testMetadataFollowsMetadataInAcrossACRLFFrontMatterFence() {
        let source = "---\r\ntitle: T\r\n---\r\nflowchart TD\r\nA --> B\r\n"
        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .complete)
        XCTAssertEqual(analysis.metadata, MermaidParser.metadata(in: source))
        XCTAssertNil(analysis.metadata.title, "as written: the closing fence keeps its \\r")
        XCTAssertEqual(MermaidParser.parseWithMetadata(source)?.metadata.title, "T",
                       "the normalized parse still finds it")
    }

    // MARK: Limits are refused, never truncated

    func testASnapshotPastTheInputCapsIsRefusedNotTruncated() {
        let oversized = "flowchart TD\n" + String(repeating: "A --> B\n", count: 7_000)
        let analysis = MermaidParser.analyzePreview(oversized)
        XCTAssertEqual(analysis.verdict, .unsafe)
        XCTAssertNil(analysis.diagram)
        XCTAssertEqual(analysis.diagnostics.map(\.severity), [.error])
        XCTAssertEqual(analysis.diagnostics[0].message,
                       "source is \(oversized.count) characters; the cap is \(MermaidParser.maxTextSize) (MermaidParser.maxTextSize)")

        let wide = "flowchart TD\n" + (0...MermaidParser.maxEdges).map { "A --> B\($0)" }.joined(separator: "\n")
        let capped = MermaidParser.analyzePreview(wide)
        XCTAssertEqual(capped.verdict, .unsafe)
        XCTAssertNil(capped.diagram)
        XCTAssertEqual(capped.diagnostics.map(\.severity), [.error])
        XCTAssertEqual(capped.diagnostics[0].message,
                       "flowchart has \(MermaidParser.maxEdges + 1) edges; the cap is \(MermaidParser.maxEdges) (MermaidParser.maxEdges)")
    }

    // MARK: One pass, and no state

    private func chartParses(_ work: () -> Void) -> Int {
        var count = 0
        MermaidParser.chartParseHook = { count += 1 }
        defer { MermaidParser.chartParseHook = nil }
        work()
        return count
    }

    /// A snapshot costs one chart parse, not two: the notes come out of the
    /// parse that drew the diagram instead of a second one that re-reads it. A
    /// count, never a wall clock.
    func testASnapshotParsesItsChartOnce() {
        let sources = ["flowchart TD\nA --> B\nB --> C\n",
                       "flowchart TD\nA --> B\n@@@\n",
                       "pie\n\"a\": 1\n\"b\": -2\n"]
        for source in sources {
            XCTAssertEqual(chartParses { _ = MermaidParser.analyzePreview(source) }, 1, source)
        }
    }

    /// The same is true of `diagnose`, whose notes used to cost a second parse
    /// of the chart.
    func testDiagnoseParsesItsChartOnce() {
        for source in ["flowchart TD\nA --> B\nB -->\n", "pie\n\"a\": 1\n\"b\": 2\n"] {
            XCTAssertEqual(chartParses { _ = MermaidParser.diagnose(source) }, 1, source)
        }
    }

    /// A snapshot with a tail analyses exactly one shorter prefix — the one the
    /// tail starts at — so the cost is one parse of the full text and one of the
    /// prefix, however many complete statements come before the tail.
    func testATailAnalysesOnePrefixNotEveryOne() {
        let source = "flowchart TD\nA --> B\nB --> C\nC --> D\nD -->"
        XCTAssertEqual(MermaidParser.analyzePreview(source).pending?.text, "D -->")
        XCTAssertEqual(chartParses { _ = MermaidParser.analyzePreview(source) }, 2, source)
    }

    /// Every call is a fresh analysis of the text it is handed: an append, an
    /// edit, a deletion and a paste are reflected immediately, and no earlier
    /// request can color a later one.
    func testEverySnapshotIsAFreshAnalysisOfItsOwnText() {
        let first = "flowchart TD\nA --> B\n"
        let appended = first + "B --> C\n"
        let typed = first + "B -->"
        let edited = "flowchart TD\nA --> D\n"
        let deleted = "flowchart TD\n"
        let pasted = "flowchart TD\nA --> B\nB --> C\nC[\"one"

        let firstSnapshot = MermaidParser.analyzePreview(first)
        XCTAssertEqual(edges(MermaidParser.analyzePreview(appended).diagram), ["A->B", "B->C"])
        XCTAssertEqual(edges(MermaidParser.analyzePreview(typed).diagram), ["A->B"])
        XCTAssertEqual(MermaidParser.analyzePreview(typed).pending?.text, "B -->")
        XCTAssertEqual(edges(MermaidParser.analyzePreview(edited).diagram), ["A->D"])
        XCTAssertEqual(edges(MermaidParser.analyzePreview(deleted).diagram), [])
        XCTAssertEqual(edges(MermaidParser.analyzePreview(pasted).diagram), ["A->B", "B->C"])
        XCTAssertEqual(MermaidParser.analyzePreview(pasted).pending?.text, "C[\"one")
        XCTAssertEqual(MermaidParser.analyzePreview(pasted).pending?.startLine, 4)
        XCTAssertEqual(MermaidParser.analyzePreview(first), firstSnapshot,
                       "a later request does not color an earlier text")
        XCTAssertEqual(MermaidParser.analyzePreview(deleted), MermaidParser.analyzePreview(deleted))
    }
}
