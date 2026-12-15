import XCTest
@testable import MermaidLayout

/// #151: `MermaidParser.analyzePreview(_:)` — one stateless pass that answers
/// "what can I draw from exactly this text, and what did the parser set aside"
/// for a host that may still be typing. The semantics it implements are pinned
/// in `docs/notes/preview-semantics.md`; the behavior it must not disturb is
/// pinned by `PreviewSemanticsCharacterizationTests`.
final class PreviewAnalysisTests: XCTestCase {

    /// Sources that draw something. The dangling ones keep a `.note` (they are
    /// `.complete` for now — see `testDanglingTailIsNotedButNotYetWithheld`).
    private let drawingFixtures: [String] = [
        "flowchart TD\nA --> B\n",
        "flowchart TD\nA --> B\nB --> C",
        "flowchart TD\nA --> B\nB -->",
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
        for source in drawingFixtures + rejectedFixtures {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertEqual(analysis.verdict == .unsafe, analysis.diagram == nil, source)
            XCTAssertEqual(analysis.verdict == .prefix, analysis.pending != nil, source)
            XCTAssertEqual(analysis.verdict == .complete,
                           analysis.diagram != nil && analysis.pending == nil, source)
            XCTAssertEqual(analysis.metadata, MermaidParser.metadata(in: source), source)
        }
    }

    // MARK: The #148 release-check stream, through the snapshot

    func testTheReleaseCheckStreamDrawsEachChunkAsItArrives() throws {
        let first = "flowchart TD\nA --> B\n"
        let full = first + "B -->" + " C\n"

        let firstSnapshot = MermaidParser.analyzePreview(first)
        XCTAssertEqual(firstSnapshot.verdict, .complete)
        XCTAssertEqual(edges(firstSnapshot.diagram), ["A->B"])
        XCTAssertEqual(firstSnapshot.diagnostics, [])

        let fullSnapshot = MermaidParser.analyzePreview(full)
        XCTAssertEqual(fullSnapshot.verdict, .complete)
        XCTAssertEqual(edges(fullSnapshot.diagram), ["A->B", "B->C"])
        XCTAssertEqual(fullSnapshot.diagnostics, [])
    }

    /// The half-typed second edge keeps the first on screen and says so: the
    /// earlier prefix comes back with a `.note` at the line still arriving, never
    /// as a clean diagram. Withholding the tail is the next step of this
    /// milestone; this pins what a host sees until then.
    func testDanglingTailIsNotedButNotYetWithheld() throws {
        for source in ["flowchart TD\nA --> B\nB -->", "flowchart TD\nA --> B\nB -->\n"] {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertEqual(analysis.verdict, .complete, source)
            XCTAssertEqual(edges(analysis.diagram), ["A->B"], source)
            XCTAssertEqual(analysis.diagnostics, [
                .init(severity: .note, line: 3,
                      message: "couldn't read 'B -->'; left out of the diagram"),
            ], source)
            XCTAssertNil(analysis.pending, source)
        }
    }

    /// A note keeps the line number the author sees, behind front matter and
    /// beside a stripped `accTitle:`.
    func testNotesKeepTheirOriginalLineNumbers() {
        let frontMatter = "---\ntitle: Hello\n---\nflowchart TD\nA --> B\nB -->"
        let analysis = MermaidParser.analyzePreview(frontMatter)
        XCTAssertEqual(analysis.metadata.title, "Hello")
        XCTAssertEqual(analysis.diagnostics.map(\.line), [6])
        XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(frontMatter))

        let accessibility = "flowchart TD\naccTitle: Acc\nA --> B\nB -->"
        let withoutTitle = MermaidParser.analyzePreview(accessibility)
        XCTAssertEqual(withoutTitle.metadata.accessibilityTitle, "Acc")
        XCTAssertEqual(withoutTitle.diagnostics.map(\.line), [4])
    }

    /// The final source's last line arrives complete without a terminator, so
    /// "did the last line finish" is never decided by a trailing byte.
    func testACompleteLastLineWithoutANewlineIsDrawable() {
        let analysis = MermaidParser.analyzePreview("flowchart TD\nA --> B\nB --> C")
        XCTAssertEqual(analysis.verdict, .complete)
        XCTAssertEqual(edges(analysis.diagram), ["A->B", "B->C"])
        XCTAssertEqual(analysis.diagnostics, [])
    }

    /// A malformed final line is not a tail: the earlier edges stand and the
    /// line is named as unreadable, exactly as `diagnose` names it.
    func testAMalformedFinalLineKeepsTheLastGoodEdges() {
        let analysis = MermaidParser.analyzePreview("flowchart TD\nA --> B\nB --> C\nB -->|")
        XCTAssertEqual(edges(analysis.diagram), ["A->B", "B->C"])
        XCTAssertEqual(analysis.diagnostics, [
            .init(severity: .note, line: 4,
                  message: "couldn't read 'B -->|'; left out of the diagram"),
        ])
    }

    // MARK: Naming the statement the source ends inside

    /// Nothing drawable, and the line the author stopped on is named beside the
    /// error — the cliff `diagnose` alone leaves (a header-line error that never
    /// mentions the unfinished statement).
    func testAnUnsafeSnapshotNamesTheUnfinishedStatementAtItsOwnLine() {
        let analysis = MermaidParser.analyzePreview("flowchart TD\nA -->")
        XCTAssertEqual(analysis.verdict, .unsafe)
        XCTAssertNil(analysis.diagram)
        XCTAssertEqual(analysis.diagnostics.count, 2)
        XCTAssertEqual(analysis.diagnostics[0], MermaidParser.diagnose("flowchart TD\nA -->")[0])
        XCTAssertEqual(analysis.diagnostics[0].severity, .error)
        XCTAssertEqual(analysis.diagnostics[1], .init(
            severity: .note, line: 2,
            message: "unfinished statement 'A -->'; the source ends before it does"))
    }

    /// Every shape of unfinished link and label the flowchart lexer can see is
    /// named at the line it starts on, not at the header.
    func testEveryUnfinishedFlowchartTailIsNamedAtItsOwnLine() {
        let tails = ["A -->", "A ---", "A -.->", "A --o", "A ==>", "A -->|label|",
                     "A & -->", "A[\"Ti", "A -- text", "A -->|lab"]
        for tail in tails {
            let analysis = MermaidParser.analyzePreview("flowchart TD\n\(tail)")
            XCTAssertEqual(analysis.verdict, .unsafe, tail)
            XCTAssertEqual(analysis.diagnostics.count, 2, tail)
            XCTAssertEqual(analysis.diagnostics[0].severity, .error, tail)
            XCTAssertEqual(analysis.diagnostics[1].line, 2, tail)
            XCTAssertEqual(analysis.diagnostics[1].severity, .note, tail)
            XCTAssertTrue(analysis.diagnostics[1].message.contains("unfinished statement"),
                          "\(tail): \(analysis.diagnostics[1].message)")
        }
    }

    /// An unclosed label that swallowed earlier statements is one unfinished
    /// statement from the opener's line, the same rule the design settles for a
    /// withheld tail.
    func testAnUnclosedLabelIsNamedFromItsOpeningLine() {
        let analysis = MermaidParser.analyzePreview("flowchart TD\nA[\"Hello] --> B\nB -->")
        XCTAssertEqual(analysis.verdict, .unsafe)
        XCTAssertEqual(analysis.diagnostics.map(\.line), [1, 2])
        XCTAssertEqual(analysis.diagnostics[1].message,
                       "unfinished statement 'A[\"Hello] --> B\nB -->'; the source ends before it does")
    }

    /// A statement that is unreadable rather than unfinished is not named as a
    /// tail: the parser can justify "wrong" and cannot justify "unfinished", and
    /// an empty `&` endpoint reads the same as a typo.
    func testAnUnreadableStatementIsNotNamedAsUnfinished() {
        for source in ["flowchart TD\n@@@\n", "flowchart TD\nA --> B &\n", "flowchart TD\nend"] {
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertFalse(analysis.diagnostics.contains { $0.message.contains("unfinished statement") },
                           "\(source): \(analysis.diagnostics)")
        }
    }

    /// A `;`-separated statement is named on its own, at the physical line it
    /// shares with the statements before it.
    func testASemicolonSeparatedTailIsNamedAsItsOwnStatement() {
        let analysis = MermaidParser.analyzePreview("flowchart TD; B -->")
        XCTAssertEqual(analysis.verdict, .unsafe)
        XCTAssertEqual(analysis.diagnostics.last, .init(
            severity: .note, line: 1,
            message: "unfinished statement 'B -->'; the source ends before it does"))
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
    /// from — the gap `parseWithMetadata` has and this call closes.
    func testMetadataSurvivesABodyThatDrawsNothing() {
        let source = "---\ntitle: T\n---\nflowchart TD\nA --"
        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .unsafe)
        XCTAssertNil(MermaidParser.parseWithMetadata(source))
        XCTAssertEqual(analysis.metadata.title, "T")
        XCTAssertEqual(analysis.metadata, MermaidParser.metadata(in: source))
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

    /// Every call is a fresh analysis of the text it is handed: an append, an
    /// edit, a deletion and a paste are reflected immediately, and no earlier
    /// request can color a later one.
    func testEverySnapshotIsAFreshAnalysisOfItsOwnText() {
        let first = "flowchart TD\nA --> B\n"
        let appended = first + "B --> C\n"
        let edited = "flowchart TD\nA --> D\n"
        let deleted = "flowchart TD\n"

        let firstSnapshot = MermaidParser.analyzePreview(first)
        XCTAssertEqual(edges(MermaidParser.analyzePreview(appended).diagram), ["A->B", "B->C"])
        XCTAssertEqual(edges(MermaidParser.analyzePreview(edited).diagram), ["A->D"])
        XCTAssertEqual(edges(MermaidParser.analyzePreview(deleted).diagram), [])
        XCTAssertEqual(MermaidParser.analyzePreview(first), firstSnapshot)
        XCTAssertEqual(MermaidParser.analyzePreview(deleted), MermaidParser.analyzePreview(deleted))
    }
}
