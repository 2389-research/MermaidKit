import XCTest
@testable import MermaidLayout

/// #149: pins the parser behavior that `docs/notes/preview-semantics.md`
/// builds on. These are characterization tests — they lock what `parse`,
/// `parseWithMetadata`, `metadata(in:)` and `diagnose` do today, including the
/// gaps the preview milestone (#151/#152) must close deliberately. They add no
/// API and assert no behavior the parser does not already have.
final class PreviewSemanticsCharacterizationTests: XCTestCase {

    private let firstChunk = "flowchart TD\nA --> B\n"
    private let secondChunk = "B -->"
    private let thirdChunk = " C\n"

    private func flowchart(_ source: String) -> Flowchart? {
        guard case .flowchart(let chart)? = MermaidParser.parse(source) else { return nil }
        return chart
    }

    private func sequenceDiagram(_ source: String) -> SequenceDiagram? {
        guard case .sequence(let diagram)? = MermaidParser.parse(source) else { return nil }
        return diagram
    }

    private func pieChart(_ source: String) -> PieChart? {
        guard case .pie(let chart)? = MermaidParser.parse(source) else { return nil }
        return chart
    }

    private func classDiagram(_ source: String) -> ClassDiagram? {
        guard case .classDiagram(let diagram)? = MermaidParser.parse(source) else { return nil }
        return diagram
    }

    private func edges(_ chart: Flowchart) -> [String] {
        chart.edges.map { "\($0.from)->\($0.to)" }
    }

    // MARK: The #148 release-check stream

    func testFirstChunkParsesOneEdgeAndNoDiagnostics() throws {
        let chart = try XCTUnwrap(flowchart(firstChunk))
        XCTAssertEqual(chart.direction, .topDown)
        XCTAssertEqual(chart.nodes.map(\.id), ["A", "B"])
        XCTAssertEqual(edges(chart), ["A->B"])
        XCTAssertEqual(MermaidParser.diagnose(firstChunk), [])
        XCTAssertTrue(MermaidParser.metadata(in: firstChunk).isEmpty)
    }

    /// The second chunk ends mid-edge. Today the earlier edge survives, the
    /// dangling edge is dropped, and one plain note names its line. A trailing
    /// newline changes nothing.
    func testSecondChunkKeepsTheFirstEdgeAndDropsTheDanglingEdgeWithANote() throws {
        for source in [firstChunk + secondChunk, firstChunk + secondChunk + "\n"] {
            let chart = try XCTUnwrap(flowchart(source), source)
            XCTAssertEqual(chart.nodes.map(\.id), ["A", "B"], source)
            XCTAssertEqual(edges(chart), ["A->B"], source)
            XCTAssertEqual(MermaidParser.diagnose(source), [
                .init(severity: .note, line: 3,
                      message: "couldn't read 'B -->'; left out of the diagram"),
            ], source)
            XCTAssertTrue(MermaidParser.metadata(in: source).isEmpty, source)
        }
    }

    func testThirdChunkAddsTheSecondEdgeAndClearsTheDiagnostic() throws {
        let complete = firstChunk + secondChunk + thirdChunk
        let chart = try XCTUnwrap(flowchart(complete))
        XCTAssertEqual(chart.nodes.map(\.id), ["A", "B", "C"])
        XCTAssertEqual(edges(chart), ["A->B", "B->C"])
        XCTAssertEqual(MermaidParser.diagnose(complete), [])
        XCTAssertTrue(MermaidParser.metadata(in: complete).isEmpty)
    }

    /// The release check's third chunk ends with `\n`; the same source without
    /// that final newline must parse identically, so "did the last line arrive
    /// whole" is not decided by a trailing byte.
    func testFinalSourceWithoutATrailingNewlineParsesLikeOneWithIt() throws {
        let withNewline = firstChunk + secondChunk + thirdChunk
        let withoutNewline = String(withNewline.dropLast())
        XCTAssertEqual(MermaidParser.parse(withNewline), MermaidParser.parse(withoutNewline))
        XCTAssertEqual(MermaidParser.diagnose(withoutNewline), [])
        let chart = try XCTUnwrap(flowchart(withoutNewline))
        XCTAssertEqual(edges(chart), ["A->B", "B->C"])
    }

    /// A destination must arrive on the link's own line: a newline after
    /// `B -->` ends that statement, so the next line is a separate node. This
    /// is why the third chunk is `" C\n"`, not `"\n C\n"`.
    func testDanglingDestinationOnTheNextLineIsASeparateNodeNotAnEdge() throws {
        let source = firstChunk + secondChunk + "\n C"
        let chart = try XCTUnwrap(flowchart(source))
        XCTAssertEqual(chart.nodes.map(\.id), ["A", "B", "C"])
        XCTAssertEqual(edges(chart), ["A->B"])
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.line), [3])
    }

    // MARK: Unfinished tails the lexer can see

    /// Every shape of an unfinished link ends the same way today: the whole
    /// statement is dropped, the earlier edges stand, and one plain `.note`
    /// names the line. A host cannot yet tell "still arriving" from "wrong".
    func testUnfinishedLinkStatementsAreAllDroppedWithOneNote() throws {
        let tails = [
            "B -->", "B --> ", "B-->", "B -.->", "B ---", "B --o", "B ===",
            "B -->|lab", "B -->|label|", "B -- text", "A & -->", "B & C -->",
        ]
        for tail in tails {
            let source = firstChunk + tail
            let chart = try XCTUnwrap(flowchart(source), tail)
            XCTAssertEqual(edges(chart), ["A->B"], tail)
            let note = try XCTUnwrap(MermaidParser.diagnose(source).first, tail)
            XCTAssertEqual(MermaidParser.diagnose(source).count, 1, tail)
            XCTAssertEqual(note.severity, .note, tail)
            XCTAssertEqual(note.line, 3, tail)
            XCTAssertTrue(note.message.contains("left out of the diagram"), "\(tail): \(note.message)")
        }
    }

    func testMalformedFinalLineKeepsTheLastGoodEdgesAndNamesItsLine() throws {
        let source = firstChunk + secondChunk + thirdChunk + "B -->|"
        let chart = try XCTUnwrap(flowchart(source))
        XCTAssertEqual(chart.nodes.map(\.id), ["A", "B", "C"])
        XCTAssertEqual(edges(chart), ["A->B", "B->C"])
        XCTAssertEqual(MermaidParser.diagnose(source), [
            .init(severity: .note, line: 4,
                  message: "couldn't read 'B -->|'; left out of the diagram"),
        ])
    }

    /// An unreadable statement and a dangling edge are both plain notes at
    /// their own lines. The design note moves the second into `pending` (a
    /// prefix) while leaving the first verbatim.
    func testAnUnrelatedNoteAndADanglingEdgeNoteAreIndistinguishableToday() throws {
        let source = firstChunk + "@@@\n" + secondChunk
        let chart = try XCTUnwrap(flowchart(source))
        XCTAssertEqual(edges(chart), ["A->B"])
        XCTAssertEqual(MermaidParser.diagnose(source), [
            .init(severity: .note, line: 3,
                  message: "couldn't read '@@@'; left out of the diagram"),
            .init(severity: .note, line: 4,
                  message: "couldn't read 'B -->'; left out of the diagram"),
        ])
    }

    // MARK: Incomplete labels and blocks

    /// With nothing else to draw, an unfinished line fails the whole parse and
    /// the only diagnostic points at the header, not at the line in progress.
    /// The design note replaces this cliff with `.prefix` + `pending`.
    func testUnfinishedStatementAsTheOnlyBodyContentFailsTheWholeParse() {
        for source in ["flowchart TD\nA -->\n", "flowchart TD\nA -->", "flowchart TD\nA -->\nB -->"] {
            XCTAssertNil(MermaidParser.parse(source), source)
            XCTAssertEqual(MermaidParser.diagnose(source).count, 1, source)
            let error = MermaidParser.diagnose(source)[0]
            XCTAssertEqual(error.severity, .error, source)
            XCTAssertEqual(error.line, 1, source)
            XCTAssertTrue(error.message.contains("produced no usable content"), source)
        }
    }

    /// The header alone still parses as an empty chart with a line-1 note, so
    /// the cliff above sits between "just the header" and "the first edge
    /// started".
    func testHeaderOnlyParsesAsAnEmptyChartUntilTheFirstEdgeStarts() throws {
        let chart = try XCTUnwrap(flowchart("flowchart TD\n"))
        XCTAssertEqual(chart.nodes.count, 0)
        XCTAssertEqual(chart.edges.count, 0)
        let note = try XCTUnwrap(MermaidParser.diagnose("flowchart TD\n").first)
        XCTAssertEqual(note.severity, .note)
        XCTAssertEqual(note.line, 1)
        XCTAssertTrue(note.message.contains("nothing to draw"), note.message)
    }

    /// An unclosed quoted label swallows the lines after it and fails the whole
    /// parse; the diagnostic names the header, not line 2.
    func testUnclosedQuoteSwallowsFollowingLinesAndFailsTheParse() {
        let source = "flowchart TD\nA[\"Hello] --> B\nB -->"
        XCTAssertNil(MermaidParser.parse(source))
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.severity), [.error])
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.line), [1])
    }

    /// An unclosed quoted label that is the last statement is one dropped
    /// statement at its own line, not a whole-parse failure.
    func testUnclosedQuotedLabelAtTheEndIsOneDroppedStatement() throws {
        let source = "flowchart TD\nA --> B\nB[\"hello"
        let chart = try XCTUnwrap(flowchart(source))
        XCTAssertEqual(edges(chart), ["A->B"])
        XCTAssertEqual(MermaidParser.diagnose(source), [
            .init(severity: .note, line: 3,
                  message: "couldn't read 'B[\"hello'; left out of the diagram"),
        ])
    }

    /// An unquoted `[` folds exactly one following line into the statement and
    /// reports both at the opening line; the folded line is not drawn.
    func testUnclosedPlainBracketFoldsTheNextLineIntoOneStatement() throws {
        let source = "flowchart TD\nA --> B\nB[Label\nC --> D"
        let chart = try XCTUnwrap(flowchart(source))
        XCTAssertEqual(chart.nodes.map(\.id), ["A", "B"])
        XCTAssertEqual(edges(chart), ["A->B"])
        let notes = MermaidParser.diagnose(source)
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(notes.map(\.line), [3, 3])
        XCTAssertTrue(notes[0].message.contains("B[Label\nC --> D"), notes[0].message)
        XCTAssertTrue(notes[1].message.contains("unquoted '[' or '(' was left open"),
                      notes[1].message)
    }

    /// An unclosed `accDescr {` block swallows the body into metadata: the
    /// chart is empty and the note says so.
    func testUnclosedAccessibilityBlockSwallowsTheDiagramBody() throws {
        let source = "flowchart TD\naccDescr {\nA --> B"
        let parsed = try XCTUnwrap(MermaidParser.parseWithMetadata(source))
        guard case .flowchart(let chart) = parsed.diagram else {
            return XCTFail("expected a flowchart")
        }
        XCTAssertEqual(chart.nodes.count, 0)
        XCTAssertEqual(parsed.metadata.accessibilityDescription, "A --> B")
        let notes = MermaidParser.diagnose(source)
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes[0].severity, .note)
        XCTAssertEqual(notes[0].line, 1)
        XCTAssertTrue(notes[0].message.contains("nothing to draw"), notes[0].message)
    }

    /// An open `subgraph` block is tolerated and returned in the model with no
    /// diagnostic, so a block prefix currently looks complete.
    func testOpenSubgraphIsToleratedWithoutADiagnostic() throws {
        for (source, label) in [("flowchart TD\nA --> B\nsubgraph S", "S"),
                                ("flowchart TD\nA --> B\nsubgraph", "")] {
            let chart = try XCTUnwrap(flowchart(source), source)
            XCTAssertEqual(chart.subgraphs.map(\.label), [label], source)
            XCTAssertEqual(MermaidParser.diagnose(source), [], source)
        }
    }

    // MARK: Punctuation, comments and line endings

    func testSemicolonSeparatedStatementsShareThePhysicalLineNumber() throws {
        let dangling = "flowchart TD; A --> B; B -->"
        let chart = try XCTUnwrap(flowchart(dangling))
        XCTAssertEqual(edges(chart), ["A->B"])
        XCTAssertEqual(MermaidParser.diagnose(dangling), [
            .init(severity: .note, line: 1,
                  message: "couldn't read 'B -->'; left out of the diagram"),
        ])

        let complete = "flowchart TD; A --> B; B --> C"
        let completeChart = try XCTUnwrap(flowchart(complete))
        XCTAssertEqual(edges(completeChart), ["A->B", "B->C"])
        XCTAssertEqual(MermaidParser.diagnose(complete), [])
    }

    func testCommentsAndBlankLinesDoNotMoveTheDanglingLineNumber() throws {
        for source in ["flowchart TD\n%% a comment\nA --> B\nB -->",
                       "flowchart TD\nA --> B\n\nB -->"] {
            let chart = try XCTUnwrap(flowchart(source), source)
            XCTAssertEqual(edges(chart), ["A->B"], source)
            XCTAssertEqual(MermaidParser.diagnose(source).map(\.line), [4], source)
        }
        let commented = firstChunk + "%% trailing comment"
        XCTAssertEqual(edges(try XCTUnwrap(flowchart(commented))), ["A->B"])
        XCTAssertEqual(MermaidParser.diagnose(commented), [])
    }

    func testCRLFAndLFSourcesParseTheSame() throws {
        let lfDangling = firstChunk + secondChunk
        let crlfDangling = "flowchart TD\r\nA --> B\r\nB -->"
        XCTAssertEqual(MermaidParser.parse(lfDangling), MermaidParser.parse(crlfDangling))
        XCTAssertEqual(MermaidParser.diagnose(crlfDangling), [
            .init(severity: .note, line: 3,
                  message: "couldn't read 'B -->'; left out of the diagram"),
        ])

        let lfComplete = firstChunk + secondChunk + thirdChunk
        let crlfComplete = "flowchart TD\r\nA --> B\r\nB --> C\r\n"
        XCTAssertEqual(MermaidParser.parse(lfComplete), MermaidParser.parse(crlfComplete))
        XCTAssertEqual(MermaidParser.diagnose(crlfComplete), [])
    }

    func testQuotedLabelsDoNotDisturbTheDanglingLineNumber() throws {
        for source in ["flowchart TD\nA --> B\nB[\"say \\\"hi\\\"\"] --> C\nC -->",
                       "flowchart TD\nA --> B\nB['it''s] --> C\nC -->"] {
            let chart = try XCTUnwrap(flowchart(source), source)
            XCTAssertEqual(chart.nodes.map(\.id), ["A", "B", "C"], source)
            XCTAssertEqual(edges(chart), ["A->B", "B->C"], source)
            XCTAssertEqual(MermaidParser.diagnose(source).map(\.line), [4], source)
            XCTAssertTrue(MermaidParser.diagnose(source)[0].message.contains("'C -->'"),
                          source)
        }
    }

    // MARK: Metadata

    /// An unclosed front-matter fence is not a header, invents no title, and
    /// yields no diagram.
    func testUnclosedFrontMatterFenceHasNoTitleAndNoDiagram() {
        let source = "---\ntitle: Hel"
        XCTAssertNil(MermaidParser.parseWithMetadata(source)?.diagram)
        XCTAssertNil(MermaidParser.metadata(in: source).title)
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.severity), [.error])
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.line), [1])
        XCTAssertTrue(MermaidParser.diagnose(source)[0].message.contains("unknown diagram type '---'"))
    }

    /// A closed fence keeps its title while a dangling edge is noted at its
    /// original line, and both parse APIs report the same metadata.
    func testClosedFrontMatterTitleSurvivesADanglingEdgeAtItsOriginalLine() throws {
        let source = "---\ntitle: Hello\n---\nflowchart TD\nA --> B\nB -->"
        let parsed = try XCTUnwrap(MermaidParser.parseWithMetadata(source))
        XCTAssertEqual(parsed.metadata.title, "Hello")
        XCTAssertEqual(MermaidParser.metadata(in: source).title, "Hello")
        guard case .flowchart(let chart) = parsed.diagram else {
            return XCTFail("expected a flowchart")
        }
        XCTAssertEqual(edges(chart), ["A->B"])
        XCTAssertEqual(MermaidParser.diagnose(source), [
            .init(severity: .note, line: 6,
                  message: "couldn't read 'B -->'; left out of the diagram"),
        ])
    }

    /// `accTitle:` is stripped before the dialect sees the body, and the
    /// dangling line keeps its original number.
    func testAccessibilityStatementIsStrippedWithoutShiftingLineNumbers() throws {
        let source = "flowchart TD\naccTitle: Acc\nA --> B\nB -->"
        let parsed = try XCTUnwrap(MermaidParser.parseWithMetadata(source))
        XCTAssertEqual(parsed.metadata.accessibilityTitle, "Acc")
        guard case .flowchart(let chart) = parsed.diagram else {
            return XCTFail("expected a flowchart")
        }
        XCTAssertEqual(edges(chart), ["A->B"])
        XCTAssertEqual(MermaidParser.diagnose(source), [
            .init(severity: .note, line: 4,
                  message: "couldn't read 'B -->'; left out of the diagram"),
        ])
    }

    /// `parseWithMetadata` drops metadata when the body fails; `metadata(in:)`
    /// keeps it. This is the metadata gap `analyzePreview` must close.
    func testMetadataInSurvivesABodyFailureThatParseWithMetadataDiscards() {
        let source = "---\ntitle: T\n---\nflowchart TD\nA --"
        XCTAssertNil(MermaidParser.parseWithMetadata(source)?.diagram)
        XCTAssertEqual(MermaidParser.metadata(in: source).title, "T")
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.severity), [.error])
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.line), [1])
    }

    // MARK: Dialects without boundary knowledge

    /// Sequence, pie and class drop a half-written final statement silently:
    /// the complete statements parse, and `diagnose` reports nothing. The
    /// design note's conservative fallback invents no recovery for these.
    func testDialectsWithoutBoundariesDropTheIncompleteFinalStatementSilently() throws {
        let sequenceSource = "sequenceDiagram\nparticipant A\nA->>B: hi\nB->>"
        let sequence = try XCTUnwrap(sequenceDiagram(sequenceSource))
        XCTAssertEqual(sequence.messages.map { "\($0.from)->\($0.to):\($0.text)" },
                       ["A->B:hi"])
        XCTAssertEqual(MermaidParser.diagnose(sequenceSource), [])

        let pieSource = "pie title T\n\"a\": 1\n\"b\": "
        let pie = try XCTUnwrap(pieChart(pieSource))
        XCTAssertEqual(pie.slices.map(\.label), ["a"])
        XCTAssertEqual(pie.title, "T")
        XCTAssertEqual(MermaidParser.diagnose(pieSource), [])

        let classSource = "classDiagram\nclass A\nA <|-- B\nB <|--"
        let classResult = try XCTUnwrap(classDiagram(classSource))
        XCTAssertEqual(classResult.classes.map(\.name), ["A", "B"])
        XCTAssertEqual(classResult.relations.map { "\($0.from)->\($0.to)" }, ["B->A"])
        XCTAssertEqual(MermaidParser.diagnose(classSource), [])
    }

    /// A pie title is dialect content, not front-matter metadata. An unclosed
    /// quote is kept literally rather than repaired.
    func testIncompletePieTitleIsNotRepairedAndIsNotFrontMatter() throws {
        let source = "pie title \"Hello\n\"a\": 1"
        let chart = try XCTUnwrap(pieChart(source))
        XCTAssertEqual(chart.title, "\"Hello")
        XCTAssertNil(MermaidParser.metadata(in: source).title)
        XCTAssertEqual(MermaidParser.diagnose(source), [])

        let bareTitle = try XCTUnwrap(pieChart("pie title\n\"a\": 1"))
        XCTAssertNil(bareTitle.title)
    }
}
