import XCTest
@testable import MermaidLayout

/// #153: the stateless preview snapshot's promise, held at chunk boundaries,
/// across dialects, and on the tricky inputs a stream makes ordinary.
///
/// The behavior these tests describe is settled in
/// `docs/notes/preview-semantics.md` and implemented by
/// `MermaidParser.analyzePreview(_:)`; the focused implementation tests live in
/// `PreviewAnalysisTests`. This suite asks the questions a host asks instead:
/// the same text always yields the same snapshot however it arrived, whatever
/// is drawn is exactly what the older entry points say about the text drawn,
/// and the tail a snapshot withholds is the author's own text at the author's
/// own line.
///
/// It compares snapshots — never update counts, timings or pixels — so it is
/// the same test on every platform: the snapshot is a pure function of the
/// text, and structural equality is the whole check.
final class PreviewSnapshotRegressionTests: XCTestCase {

    // MARK: - Helpers

    private func edges(_ diagram: MermaidDiagram?) -> [String] {
        guard case .flowchart(let chart)? = diagram else { return [] }
        return chart.edges.map { "\($0.from)->\($0.to)" }
    }

    /// The 1-based line the byte at `offset` falls on, counting `\r\n`, `\r`
    /// and `\n` each as one break — what the author sees.
    private func authorLine(containingUTF8Offset offset: Int, of source: String) -> Int {
        var line = 1
        for character in String(decoding: source.utf8.prefix(offset), as: UTF8.self) {
            if character == "\r\n" || character == "\r" || character == "\n" { line += 1 }
        }
        return line
    }

    /// Every promise one snapshot makes about exactly this text, checked
    /// against the entry points a host could have called instead. A snapshot
    /// never stands on its own evidence: what it says is drawn has to be
    /// `parse` of the text actually drawn, and what it says about that text has
    /// to be `diagnose` of it.
    private func assertSnapshotStandsAlone(
        _ source: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let analysis = MermaidParser.analyzePreview(source)
        let label = source.debugDescription

        XCTAssertEqual(analysis.metadata, MermaidParser.metadata(in: source),
                       "\(label): metadata always describes the source", file: file, line: line)
        XCTAssertEqual(analysis.verdict == .unsafe, analysis.diagram == nil,
                       "\(label): no diagram exactly when nothing is safe", file: file, line: line)
        XCTAssertEqual(analysis.verdict == .prefix, analysis.pending != nil,
                       "\(label): a tail exactly when the verdict withholds one", file: file, line: line)
        XCTAssertFalse(analysis.diagnostics.contains { $0.severity == .info },
                       "\(label): ignored styling stays diagnose's opt-in", file: file, line: line)

        switch analysis.verdict {
        case .complete:
            XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(source),
                           "\(label): a complete snapshot is diagnose's own words", file: file, line: line)
            XCTAssertEqual(analysis.diagram, MermaidParser.parse(source),
                           "\(label): a complete snapshot is parse's own diagram", file: file, line: line)
        case .prefix:
            guard let pending = analysis.pending else { return }
            let start = source.utf8.index(source.utf8.startIndex,
                                          offsetBy: pending.startUTF8Offset)
            let drawn = String(decoding: source.utf8[..<start], as: UTF8.self)
            XCTAssertEqual(String(decoding: source.utf8[start...], as: UTF8.self), pending.text,
                           "\(label): the tail is the source's suffix byte for byte", file: file, line: line)
            XCTAssertEqual(source.utf8.count,
                           pending.startUTF8Offset + pending.text.utf8.count,
                           "\(label): nothing is trimmed off the end", file: file, line: line)
            XCTAssertEqual(pending.startLine,
                           authorLine(containingUTF8Offset: pending.startUTF8Offset, of: source),
                           "\(label): the tail starts on the line the author sees", file: file, line: line)
            XCTAssertFalse(pending.text.isEmpty, "\(label): an empty tail is not a tail", file: file, line: line)
            XCTAssertFalse(pending.text.first?.isWhitespace ?? true,
                           "\(label): a tail starts at its first non-whitespace character",
                           file: file, line: line)
            XCTAssertEqual(analysis.diagram, MermaidParser.parse(drawn),
                           "\(label): the candidate is the parse of the text actually drawn",
                           file: file, line: line)
            XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(drawn),
                           "\(label): the notes are diagnose's notes for the text actually drawn",
                           file: file, line: line)
        case .unsafe:
            XCTAssertTrue(analysis.diagnostics.contains { $0.severity == .error },
                          "\(label): an unsafe snapshot says why nothing is drawable", file: file, line: line)
        }
    }

    /// The text a host holds after each chunk arrives. The chunks must spell
    /// the source exactly, so a grouping can never test text nobody wrote.
    private func accumulatedTexts(
        _ chunks: [String], spelling source: String,
        file: StaticString = #filePath, line: UInt = #line
    ) -> [String] {
        XCTAssertEqual(chunks.joined(), source, "the chunks do not spell the source",
                       file: file, line: line)
        var text = ""
        return chunks.map { text += $0; return text }
    }

    /// The same source cut into equal pieces, as the text after each piece.
    private func accumulatedTexts(_ source: String, every size: Int) -> [String] {
        stride(from: size, to: source.count, by: size).map { String(source.prefix($0)) } + [source]
    }

    /// The text after each character — every boundary the text has.
    private func accumulatedTextsByCharacter(_ source: String) -> [String] {
        (1...source.count).map { String(source.prefix($0)) }
    }

    private func fixtureRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/diagrams")
    }

    /// Every supported family, one complete source each.
    private func familyFixtures() throws -> [(name: String, source: String)] {
        try FileManager.default.contentsOfDirectory(atPath: fixtureRoot().path)
            .filter { $0.hasSuffix(".mmd") }
            .sorted()
            .map { name in
                (name: name, source: try String(
                    contentsOf: fixtureRoot().appendingPathComponent(name), encoding: .utf8))
            }
    }

    // MARK: - Replaying the epic's release-check stream

    /// #147/#148's stream — `flowchart TD\nA --> B\n` + `B -->` + ` C\n` — cut
    /// every way a transport might cut it. The snapshots must be equal for
    /// equal text: a host that hands over three chunks and a host that hands
    /// over one see the same answer for the same source, and the milestones are
    /// pinned: the earlier preview survives, the second edge appears when its
    /// destination arrives, and the final snapshot is the ordinary full
    /// analysis.
    func testTheReleaseCheckStreamIsTheSameFromEveryChunkGrouping() throws {
        let source = "flowchart TD\nA --> B\nB --> C\n"
        let authoredChunks = ["flowchart TD\nA --> B\n", "B -->", " C\n"]
        let lineByLine = source.components(separatedBy: "\n").dropLast().map { $0 + "\n" }
        let groupings: [(name: String, texts: [String])] = [
            ("whole", [source]),
            ("the three authored chunks", accumulatedTexts(authoredChunks, spelling: source)),
            ("line by line", accumulatedTexts(lineByLine, spelling: source)),
            ("eight characters at a time", accumulatedTexts(source, every: 8)),
            ("one character at a time", accumulatedTextsByCharacter(source)),
        ]

        var seen: [String: PreviewAnalysis] = [:]
        for grouping in groupings {
            for text in grouping.texts {
                assertSnapshotStandsAlone(text)
                let snapshot = MermaidParser.analyzePreview(text)
                if let earlier = seen[text] {
                    XCTAssertEqual(snapshot, earlier,
                                   "\(grouping.name): the same text gave two snapshots: \(text.debugDescription)")
                } else {
                    seen[text] = snapshot
                }
            }
            XCTAssertEqual(grouping.texts.last, source, "\(grouping.name): the stream ends at the source")
        }

        let firstLine = "flowchart TD\nA --> B\n"
        let typing = firstLine + "B -->"
        XCTAssertEqual(MermaidParser.analyzePreview(firstLine).verdict, .complete)
        XCTAssertEqual(edges(MermaidParser.analyzePreview(firstLine).diagram), ["A->B"])

        let typingSnapshot = try XCTUnwrap(seen[typing], "the typing snapshot is in every grouping's walk")
        XCTAssertEqual(typingSnapshot.verdict, .prefix)
        XCTAssertEqual(edges(typingSnapshot.diagram), ["A->B"], "the earlier preview survives")
        XCTAssertEqual(try XCTUnwrap(typingSnapshot.pending), .init(text: "B -->", startLine: 3,
                                                                   startUTF8Offset: firstLine.utf8.count))
        XCTAssertEqual(typingSnapshot.diagnostics, [])

        let final = try XCTUnwrap(seen[source])
        XCTAssertEqual(final.verdict, .complete)
        XCTAssertEqual(edges(final.diagram), ["A->B", "B->C"])
        XCTAssertEqual(final.diagnostics, MermaidParser.diagnose(source))
        XCTAssertNil(final.pending)
    }

    /// Every single-character boundary of the release-check stream. Nothing the
    /// host already drew ever disappears on the way to the destination — the
    /// first edge is drawn from the moment its line completes and stays — and
    /// each snapshot stands alone against the entry points.
    func testOneCharacterChunksKeepTheEarlierPreviewDrawable() throws {
        let source = "flowchart TD\nA --> B\nB --> C\n"
        let firstEdgeComplete = "flowchart TD\nA --> B"

        var drawnEdges: [String] = []
        var drawablePrefixes: [String] = []
        for text in accumulatedTextsByCharacter(source) {
            assertSnapshotStandsAlone(text)
            let snapshot = MermaidParser.analyzePreview(text)
            guard let diagram = snapshot.diagram else { continue }
            drawablePrefixes.append(text)
            let drawn = edges(diagram)
            XCTAssertEqual(Array(drawn.prefix(drawnEdges.count)), drawnEdges,
                           "\(text.debugDescription): the earlier preview was replaced, not extended")
            drawnEdges = drawn
        }

        // The header alone already draws an empty chart; the first edge shows up
        // the moment its line is complete, and its text is drawable from then on.
        XCTAssertEqual(drawablePrefixes.first, "flowchart")
        XCTAssertTrue(drawablePrefixes.contains(firstEdgeComplete))
        for text in drawablePrefixes where text.hasPrefix(firstEdgeComplete) {
            XCTAssertEqual(edges(MermaidParser.analyzePreview(text).diagram).first, "A->B",
                           "\(text.debugDescription): the completed edge stayed drawn")
        }
        XCTAssertEqual(drawnEdges, ["A->B", "B->C"])

        // Mid-typing, the half-written line is neither drawn nor called wrong:
        // the snapshot withholds it, and no note pretends the earlier edges are
        // the answer for today's text.
        let typing = "flowchart TD\nA --> B\nB -->"
        let typingSnapshot = MermaidParser.analyzePreview(typing)
        XCTAssertEqual(typingSnapshot.verdict, .prefix)
        XCTAssertEqual(typingSnapshot.diagnostics, [])
        XCTAssertEqual(edges(typingSnapshot.diagram), ["A->B"])
    }

    /// A CRLF source whose `\r` and `\n` land in different chunks: the break is
    /// one line to the author however it is delivered, so the tail keeps its
    /// line and the candidate is the same parse of the same text.
    func testACRLFSplitAcrossChunksKeepsTheSameSnapshots() throws {
        let source = "flowchart TD\r\nA --> B\r\nB --> C\r\n"
        let chunks = ["flowchart TD\r", "\nA --> B\r", "\nB -->", " C\r", "\n"]
        let texts = accumulatedTexts(chunks, spelling: source)
        for text in texts { assertSnapshotStandsAlone(text) }

        // A chunk that stops between the CR and the LF is still one break.
        let afterCR = try XCTUnwrap(texts.first)
        XCTAssertEqual(MermaidParser.analyzePreview(afterCR).verdict, .complete)

        let typing = texts[2]
        XCTAssertEqual(typing, "flowchart TD\r\nA --> B\r\nB -->")
        XCTAssertEqual(typing.filter(\.isNewline).count, 2,
                       "two breaks: the first CRLF pair was split by a chunk boundary")
        let typingSnapshot = MermaidParser.analyzePreview(typing)
        XCTAssertEqual(typingSnapshot.verdict, .prefix)
        XCTAssertEqual(edges(typingSnapshot.diagram), ["A->B"])
        let drawn = "flowchart TD\r\nA --> B\r\n"
        XCTAssertEqual(try XCTUnwrap(typingSnapshot.pending),
                       .init(text: "B -->", startLine: 3, startUTF8Offset: drawn.utf8.count))

        let final = try XCTUnwrap(texts.last)
        XCTAssertEqual(edges(MermaidParser.analyzePreview(final).diagram), ["A->B", "B->C"])
        XCTAssertEqual(edges(MermaidParser.analyzePreview(source.replacingOccurrences(of: "\r\n", with: "\n")).diagram),
                       ["A->B", "B->C"], "the LF twin draws the same chart")
    }

    /// Multi-byte text in labels and node ids: the tail's offset is a UTF-8
    /// offset into the original text (not a character count), and the line is
    /// the author's line, so a host can slice its own buffer.
    func testUnicodeChunksKeepByteOffsetsAndOriginalLineNumbers() throws {
        let source = "flowchart TD\nA[\"节点🚀e\u{0301}\"] --> B\n节点 --> C\nB -->"
        for text in accumulatedTextsByCharacter(source) { assertSnapshotStandsAlone(text) }

        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .prefix)
        let pending = try XCTUnwrap(analysis.pending)
        let drawn = "flowchart TD\nA[\"节点🚀e\u{0301}\"] --> B\n节点 --> C\n"
        XCTAssertEqual(pending.text, "B -->")
        XCTAssertEqual(pending.startLine, 4)
        XCTAssertEqual(pending.startUTF8Offset, drawn.utf8.count)
        XCTAssertGreaterThan(pending.startUTF8Offset, drawn.count,
                             "the offset counts bytes, not characters")
        XCTAssertEqual(edges(analysis.diagram), ["A->B", "节点->C"])

        // The same text without its final line is a complete snapshot of the
        // same candidate: withholding changes the verdict, not the drawing.
        let completeText = String(drawn.dropLast())
        let complete = MermaidParser.analyzePreview(completeText)
        XCTAssertEqual(complete.verdict, .complete)
        XCTAssertEqual(complete.diagram, analysis.diagram)
    }

    /// The author's last line arrives without a terminator and the stream is
    /// simply over: that snapshot is the finished one, not a tail.
    func testAFinalLineWithoutANewlineIsTheSameCompleteResult() {
        let withNewline = "flowchart TD\nA --> B\nB --> C\n"
        let without = "flowchart TD\nA --> B\nB --> C"
        for text in accumulatedTextsByCharacter(withNewline) + accumulatedTextsByCharacter(without) {
            assertSnapshotStandsAlone(text)
        }
        let a = MermaidParser.analyzePreview(withNewline)
        let b = MermaidParser.analyzePreview(without)
        XCTAssertEqual(a.verdict, .complete)
        XCTAssertEqual(b.verdict, .complete)
        XCTAssertEqual(a.diagram, b.diagram)
        XCTAssertEqual(a.diagnostics, b.diagnostics)
        XCTAssertNil(b.pending)
    }

    /// An append is only one way text changes. Backspacing every chunk back to
    /// nothing and replacing a statement must return the snapshots of those
    /// earlier texts — nothing was remembered to make it work.
    func testDeletionAndReplacementReturnTheEarlierSnapshots() {
        let full = "flowchart TD\nA --> B\nB --> C\n"
        let forward = Dictionary(uniqueKeysWithValues: ([""] + accumulatedTextsByCharacter(full)).map {
            ($0, MermaidParser.analyzePreview($0))
        })

        var text = full
        while !text.isEmpty {
            text = String(text.dropLast())
            XCTAssertEqual(MermaidParser.analyzePreview(text), forward[text],
                           "deleting back to \(text.debugDescription) is a fresh analysis of it")
        }
        XCTAssertEqual(MermaidParser.analyzePreview("").verdict, .unsafe)

        // Backspacing out of a half-written edge: the tail shortens with the
        // text, then the line is gone and the snapshot draws the earlier edge.
        let typed = "flowchart TD\nA --> B\nB -->"
        XCTAssertEqual(MermaidParser.analyzePreview(typed).pending?.text, "B -->")
        let halfway = String(typed.dropLast())
        XCTAssertEqual(MermaidParser.analyzePreview(halfway).verdict, .prefix)
        XCTAssertEqual(MermaidParser.analyzePreview(halfway).pending?.text, "B --")
        let erased = String(typed.dropLast(3))
        XCTAssertNil(MermaidParser.analyzePreview(erased).pending)
        XCTAssertEqual(MermaidParser.analyzePreview(erased).verdict, .complete)
        XCTAssertEqual(edges(MermaidParser.analyzePreview(erased).diagram), ["A->B"])

        let replaced = full.replacingOccurrences(of: "B --> C", with: "A --> C")
        XCTAssertEqual(edges(MermaidParser.analyzePreview(replaced).diagram), ["A->B", "A->C"])
        XCTAssertNil(MermaidParser.analyzePreview(replaced).pending)

        let headerTypo = full.replacingOccurrences(of: "flowchart TD", with: "flowchar TD")
        let typoSnapshot = MermaidParser.analyzePreview(headerTypo)
        XCTAssertEqual(typoSnapshot.verdict, .unsafe)
        XCTAssertNil(typoSnapshot.pending)
        XCTAssertEqual(typoSnapshot.diagnostics,
                       [.init(severity: .error, line: 1,
                              message: "unknown diagram type 'flowchar' — did you mean 'flowchart'?")])
    }

    // MARK: - Every supported family

    /// The whole of each family's fixture is a complete snapshot that agrees
    /// with the entry points that came before it: one model, the metadata the
    /// source promises, and diagnose's notes. Thirty families, one test, no
    /// pixel goldens.
    func testEveryFamilyFixtureIsACompleteSnapshotOfItsWholeSource() throws {
        let fixtures = try familyFixtures()
        XCTAssertEqual(fixtures.count, 30, "the fixture set is one source per supported family")
        for fixture in fixtures {
            assertSnapshotStandsAlone(fixture.source)
            let analysis = MermaidParser.analyzePreview(fixture.source)
            XCTAssertEqual(analysis.verdict, .complete, fixture.name)
            XCTAssertNil(analysis.pending, fixture.name)
            let parsed = try XCTUnwrap(MermaidParser.parseWithMetadata(fixture.source), fixture.name)
            XCTAssertEqual(analysis.diagram, parsed.diagram, fixture.name)
            XCTAssertEqual(analysis.metadata, parsed.metadata, fixture.name)
            XCTAssertEqual(analysis.metadata, MermaidParser.metadata(in: fixture.source), fixture.name)
            XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(fixture.source), fixture.name)
        }
    }

    /// The same fixtures delivered as a stream, a few lines at a time. Every
    /// boundary is a legal snapshot of the text so far, and the last one is the
    /// whole file's snapshot — so no dialect's snapshot depends on how the text
    /// was cut.
    func testEveryFamilyFixtureReplaysLineByLineWithoutSurprises() throws {
        for fixture in try familyFixtures() {
            let lines = fixture.source.components(separatedBy: "\n")
            var text = ""
            var boundaries = 0
            for (index, line) in lines.enumerated() {
                text += index == 0 ? line : "\n" + line
                guard index % 4 == 0 || index == lines.count - 1 else { continue }
                assertSnapshotStandsAlone(text)
                boundaries += 1
            }
            XCTAssertGreaterThan(boundaries, 1, fixture.name)
            XCTAssertEqual(MermaidParser.analyzePreview(text), MermaidParser.analyzePreview(fixture.source),
                           "\(fixture.name): the last boundary is the whole source")
        }
    }

    /// A source that stops in the middle of a statement: flowchart withholds
    /// the tail and keeps the candidate; every other family drops the line the
    /// way it always has and claims no tail, because it has no boundary table
    /// to justify one. Metadata survives both.
    func testOnlyFlowchartClaimsATailWhenAFixtureStopsMidStatement() throws {
        for fixture in try familyFixtures() {
            let withTail = fixture.source.hasSuffix("\n")
                ? fixture.source + "X -->" : fixture.source + "\nX -->"
            assertSnapshotStandsAlone(withTail)
            let analysis = MermaidParser.analyzePreview(withTail)
            let header = fixture.source.components(separatedBy: "\n")
                .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
            let isFlowchart = header.hasPrefix("flowchart") || header.hasPrefix("graph")
            if isFlowchart {
                XCTAssertEqual(analysis.verdict, .prefix, fixture.name)
                XCTAssertEqual(analysis.diagram, MermaidParser.parse(fixture.source), fixture.name)
                XCTAssertEqual(try XCTUnwrap(analysis.pending, fixture.name),
                               .init(text: "X -->",
                                     startLine: authorLine(
                                        containingUTF8Offset: fixture.source.utf8.count, of: withTail),
                                     startUTF8Offset: fixture.source.utf8.count),
                               fixture.name)
            } else {
                XCTAssertNotEqual(analysis.verdict, .prefix, fixture.name)
                XCTAssertNil(analysis.pending, fixture.name)
                XCTAssertFalse(analysis.diagnostics.contains { $0.message.contains("unfinished statement") },
                               "\(fixture.name): a dialect without boundaries claims no tail")
                XCTAssertEqual(analysis.diagram, MermaidParser.parse(withTail), fixture.name)
                XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(withTail), fixture.name)
            }
        }
    }

    // MARK: - No candidate, partial candidate, and the original text

    /// What a host sees with nothing to draw, with an empty candidate, and with
    /// a candidate plus a tail: the verdict, the text actually drawn, and the
    /// tail as the author wrote it — line and offset included.
    func testNoCandidateAndPartialCandidateSnapshots() {
        struct Expectation {
            let source: String
            let verdict: PreviewAnalysis.Verdict
            /// The text the snapshot stands behind: the source itself unless a
            /// tail was withheld, in which case the part before it.
            let drawn: String
            let pending: PreviewAnalysis.Pending?
        }
        let header = "flowchart TD\n"
        let expectations: [Expectation] = [
            Expectation(source: "", verdict: .unsafe, drawn: "", pending: nil),
            Expectation(source: "   \n\n\t", verdict: .unsafe, drawn: "   \n\n\t", pending: nil),
            Expectation(source: "%% only a comment\n", verdict: .unsafe, drawn: "%% only a comment\n", pending: nil),
            Expectation(source: "flowchar TD\nA --> B\n", verdict: .unsafe,
                        drawn: "flowchar TD\nA --> B\n", pending: nil),
            Expectation(source: "flowchart TD\n@@@\n", verdict: .unsafe,
                        drawn: "flowchart TD\n@@@\n", pending: nil),
            // The header alone is a drawable empty chart, not a failure.
            Expectation(source: header, verdict: .complete, drawn: header, pending: nil),
            // The first edge started: the candidate is empty and the edge
            // being typed is withheld.
            Expectation(source: header + "A -->", verdict: .prefix, drawn: header,
                        pending: .init(text: "A -->", startLine: 2, startUTF8Offset: header.utf8.count)),
            // Candidate plus tail, where the candidate already has an edge.
            Expectation(source: header + "A --> B\nB -->|", verdict: .prefix, drawn: header + "A --> B\n",
                        pending: .init(text: "B -->|", startLine: 3,
                                       startUTF8Offset: (header + "A --> B\n").utf8.count)),
            // A quote that swallowed earlier statements: everything from the
            // opener's line is withheld, so the candidate is the header.
            Expectation(source: header + "A[\"Hello] --> B\nB -->", verdict: .prefix, drawn: header,
                        pending: .init(text: "A[\"Hello] --> B\nB -->", startLine: 2,
                                       startUTF8Offset: header.utf8.count)),
            // A tail on the header's own line starts mid-line.
            Expectation(source: "flowchart TD; B -->", verdict: .prefix, drawn: "flowchart TD; ",
                        pending: .init(text: "B -->", startLine: 1,
                                       startUTF8Offset: "flowchart TD; ".utf8.count)),
            // Trailing blank lines after the tail belong to the tail: the
            // suffix is the source's, untrimmed.
            Expectation(source: header + "A --> B\nB -->\n\n", verdict: .prefix,
                        drawn: header + "A --> B\n",
                        pending: .init(text: "B -->\n\n", startLine: 3,
                                       startUTF8Offset: (header + "A --> B\n").utf8.count)),
        ]

        for expectation in expectations {
            assertSnapshotStandsAlone(expectation.source)
            let analysis = MermaidParser.analyzePreview(expectation.source)
            XCTAssertEqual(analysis.verdict, expectation.verdict, expectation.source.debugDescription)
            XCTAssertEqual(analysis.pending, expectation.pending, expectation.source.debugDescription)
            let drawn = String(decoding: expectation.source.utf8
                .prefix(analysis.pending?.startUTF8Offset ?? expectation.source.utf8.count), as: UTF8.self)
            XCTAssertEqual(drawn, expectation.drawn, expectation.source.debugDescription)
            XCTAssertEqual(analysis.diagram, MermaidParser.parse(expectation.drawn),
                           expectation.source.debugDescription)
        }

        // An empty candidate is still a candidate: the header-only note stands
        // beside the withheld tail, at the header's own line.
        let partial = MermaidParser.analyzePreview(header + "A -->")
        XCTAssertEqual(edges(partial.diagram), [])
        XCTAssertEqual(partial.diagnostics,
                       [.init(severity: .note, line: 1,
                              message: "the flowchart has no nodes, so there's nothing to draw; it renders empty")])
    }

    /// Text that stops on something wrong rather than unfinished reports the
    /// real final diagnostics for the real input: no invented tail, no earlier
    /// prefix passed off as the answer, and the malformed line named where the
    /// author wrote it.
    func testAnInvalidFinalLineReportsTheRealInputNotAPreview() throws {
        let malformed = "flowchart TD\nA --> B\nB --> C\n@@@"
        let analysis = MermaidParser.analyzePreview(malformed)
        XCTAssertEqual(analysis.verdict, .complete)
        XCTAssertNil(analysis.pending)
        XCTAssertEqual(edges(analysis.diagram), ["A->B", "B->C"])
        XCTAssertEqual(analysis.diagnostics, [
            .init(severity: .note, line: 4, message: "couldn't read '@@@'; left out of the diagram"),
        ])

        // A typo inside a link is a typo, not a destination still arriving.
        let typo = "flowchart TD\nA --> B\nB ->"
        let typoAnalysis = MermaidParser.analyzePreview(typo)
        XCTAssertEqual(typoAnalysis.verdict, .complete)
        XCTAssertNil(typoAnalysis.pending)
        XCTAssertEqual(edges(typoAnalysis.diagram), ["A->B"])
        XCTAssertEqual(typoAnalysis.diagnostics, [
            .init(severity: .note, line: 3, message: "couldn't read 'B ->'; left out of the diagram"),
        ])

        // A type name stranded in the body is set aside at its own line, exactly
        // where diagnose sets it aside, and it does not become a tail.
        let badHeader = "flowchart TD\nA --> B\n@@@\nflowchar TD"
        let headerAnalysis = MermaidParser.analyzePreview(badHeader)
        XCTAssertEqual(headerAnalysis.verdict, .complete)
        XCTAssertNil(headerAnalysis.pending)
        XCTAssertEqual(headerAnalysis.diagnostics, MermaidParser.diagnose(badHeader))
        XCTAssertEqual(headerAnalysis.diagnostics.map(\.line), [3, 4])
        XCTAssertTrue(try XCTUnwrap(headerAnalysis.diagnostics.last).message
            .hasPrefix("couldn't read 'flowchar TD'"))
    }

    /// Nested and multiline input: the tail starts at the statement the source
    /// ends inside — inside a subgraph, after a label the author wrapped across
    /// lines, or on a `;`-separated statement sharing a line — and the
    /// documented limitations stay limitations, not promises.
    func testNestedAndMultilineInputKeepsTheTailOnItsOwnLine() throws {
        let nested = "flowchart TD\nsubgraph S\n  subgraph T\n    A --> B\n  end\n  B -->"
        let nestedAnalysis = MermaidParser.analyzePreview(nested)
        XCTAssertEqual(nestedAnalysis.verdict, .prefix)
        XCTAssertEqual(edges(nestedAnalysis.diagram), ["A->B"])
        XCTAssertEqual(try XCTUnwrap(nestedAnalysis.pending).text, "B -->")
        XCTAssertEqual(try XCTUnwrap(nestedAnalysis.pending).startLine, 6)

        for (source, tail, tailLine) in [
            ("flowchart TD\nA[\"one\ntwo\"] --> B\nB -->", "B -->", 4),
            ("flowchart TD\nA[\"one\r\ntwo\"] --> B\r\nB -->", "B -->", 4),
            ("flowchart TD\nA[\"a; b\"] --> B; B -->", "B -->", 2),
            ("flowchart TD\nA[\"one\n%% note\ntwo\"] --> B\nB -->", "B -->", 5),
            ("graph LR; A --> B; B -->", "B -->", 1),
        ] {
            assertSnapshotStandsAlone(source)
            let analysis = MermaidParser.analyzePreview(source)
            XCTAssertEqual(analysis.verdict, .prefix, source.debugDescription)
            XCTAssertEqual(edges(analysis.diagram), ["A->B"], source.debugDescription)
            let pending = try XCTUnwrap(analysis.pending, source.debugDescription)
            XCTAssertEqual(pending.text, tail, source.debugDescription)
            XCTAssertEqual(pending.startLine, tailLine, source.debugDescription)
        }

        // Recorded limitations of this milestone, pinned so a later change is
        // visible: an unclosed `subgraph` looks complete, and an unclosed
        // `accDescr {` block swallows the body into metadata.
        let openBlock = "flowchart TD\nA --> B\nsubgraph\nA --> B"
        XCTAssertEqual(MermaidParser.analyzePreview(openBlock).verdict, .complete)
        XCTAssertNil(MermaidParser.analyzePreview(openBlock).pending)

        let openAccessibility = "flowchart TD\naccDescr {\nA --> B\nB -->"
        let accessibilityAnalysis = MermaidParser.analyzePreview(openAccessibility)
        XCTAssertEqual(accessibilityAnalysis.verdict, .complete)
        XCTAssertNil(accessibilityAnalysis.pending)
        XCTAssertEqual(accessibilityAnalysis.metadata.accessibilityDescription?.contains("A --> B"), true,
                       "recorded limitation: the open block swallowed the body into metadata")
        XCTAssertEqual(edges(accessibilityAnalysis.diagram), [])
    }

    /// Ignored styling before the tail changes nothing the snapshot promises:
    /// the styling is still reported by `diagnose(includeIgnoredStyling:)` for
    /// the text drawn, and never becomes an `.info` in a snapshot.
    func testIgnoredStylingNeverReachesASnapshot() throws {
        let source = "flowchart TD\nclassDef hot fill:#f96\nA --> B\nclass A hot\nB -->"
        assertSnapshotStandsAlone(source)
        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .prefix)
        let pending = try XCTUnwrap(analysis.pending)
        let drawn = String(decoding: source.utf8.prefix(pending.startUTF8Offset), as: UTF8.self)
        XCTAssertEqual(drawn, "flowchart TD\nclassDef hot fill:#f96\nA --> B\nclass A hot\n")
        XCTAssertEqual(analysis.diagnostics, MermaidParser.diagnose(drawn))
        XCTAssertEqual(MermaidParser.diagnose(drawn, includeIgnoredStyling: true)
            .filter { $0.severity == .info }.map(\.line), [2, 4],
                       "the styling the candidate ignored is still reportable")
        XCTAssertFalse(analysis.diagnostics.contains { $0.severity == .info })
    }

    /// The resource caps are refused at the stream boundary they are refused
    /// everywhere: one character past `maxTextSize` and one edge past
    /// `maxEdges` are `.unsafe` with the cap's own words, and the edge that
    /// crossed the cap never comes back as a truncated preview.
    func testResourceCapsAreRefusedAtTheStreamBoundary() {
        let base = "flowchart TD\nA --> B\n"
        let atCap = base + "%%" + String(repeating: "x", count: MermaidParser.maxTextSize - base.count - 2)
        XCTAssertEqual(atCap.count, MermaidParser.maxTextSize)
        XCTAssertEqual(MermaidParser.analyzePreview(atCap).verdict, .complete)

        let overCap = atCap + "x"
        let overCapAnalysis = MermaidParser.analyzePreview(overCap)
        XCTAssertEqual(overCapAnalysis.verdict, .unsafe)
        XCTAssertNil(overCapAnalysis.diagram)
        XCTAssertEqual(overCapAnalysis.diagnostics,
                       [.init(severity: .error, line: nil,
                              message: "source is \(overCap.count) characters; the cap is \(MermaidParser.maxTextSize) (MermaidParser.maxTextSize)")])

        let atEdgeCap = "flowchart TD\n"
            + (0..<MermaidParser.maxEdges).map { "A --> B\($0)" }.joined(separator: "\n")
        let atEdgeCapAnalysis = MermaidParser.analyzePreview(atEdgeCap)
        XCTAssertEqual(atEdgeCapAnalysis.verdict, .complete)
        XCTAssertEqual(edges(atEdgeCapAnalysis.diagram).count, MermaidParser.maxEdges)

        let overEdgeCap = atEdgeCap + "\nA --> B\(MermaidParser.maxEdges)"
        let overEdgeCapAnalysis = MermaidParser.analyzePreview(overEdgeCap)
        XCTAssertEqual(overEdgeCapAnalysis.verdict, .unsafe)
        XCTAssertNil(overEdgeCapAnalysis.diagram)
        XCTAssertEqual(overEdgeCapAnalysis.diagnostics.map(\.severity), [.error])

        // A tail on top of a refused source is named, never shown as a preview.
        let wideWithTail = overEdgeCap + "\nZ -->"
        let wideAnalysis = MermaidParser.analyzePreview(wideWithTail)
        XCTAssertEqual(wideAnalysis.verdict, .unsafe)
        XCTAssertNil(wideAnalysis.pending)
        XCTAssertEqual(wideAnalysis.diagnostics.map(\.severity), [.error, .note])
        XCTAssertEqual(wideAnalysis.diagnostics.last?.line, MermaidParser.maxEdges + 3)
    }

    /// A withheld tail can carry an edge the full text is over the cap for, so
    /// the prefix is analysed even when the full parse tripped `maxEdges`. The
    /// tail `Z --> Q & R["open` still reads `Z --> Q`: the full parse keeps that
    /// edge and sets the unclosed `R` aside, so the source is one edge past the
    /// cap exactly as `diagnose` says, while the prefix before the tail — the
    /// whole drawable chart — is exactly at it. Skipping that prefix because the
    /// full parse failed would refuse a snapshot that has something to draw.
    func testATailOverTheEdgeCapStillYieldsItsDrawablePrefix() throws {
        let atCap = "flowchart TD\n"
            + (0..<MermaidParser.maxEdges).map { "A --> B\($0)" }.joined(separator: "\n")

        // The tail's edge is real: closed, it is a source one edge over the cap
        // and nothing at all is drawable.
        let closedTail = atCap + "\nZ --> Q[\"open\"]"
        let closedAnalysis = MermaidParser.analyzePreview(closedTail)
        XCTAssertEqual(closedAnalysis.verdict, .unsafe)
        XCTAssertEqual(closedAnalysis.diagnostics.first?.message,
                       "flowchart has \(MermaidParser.maxEdges + 1) edges; the cap is \(MermaidParser.maxEdges) (MermaidParser.maxEdges)")

        // Unfinished, that same edge is withheld with the statement it belongs
        // to: the full parse of the unfinished input keeps `Z --> Q` and sets
        // the unclosed `R` aside, so it is one edge over the cap — the cap error
        // the stream-end report has to carry — and the chart under the tail
        // still draws.
        let source = atCap + "\nZ --> Q & R[\"open\nmore"
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.message), [
            "flowchart has \(MermaidParser.maxEdges + 1) edges; the cap is \(MermaidParser.maxEdges) (MermaidParser.maxEdges)",
        ])
        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .prefix)
        XCTAssertEqual(edges(analysis.diagram).count, MermaidParser.maxEdges)
        let pending = try XCTUnwrap(analysis.pending)
        XCTAssertEqual(pending.text, "Z --> Q & R[\"open\nmore")
        XCTAssertEqual(pending.startLine, MermaidParser.maxEdges + 2)
    }

    /// A trailing comment between two statements is a comment: the unfinished
    /// statement after it is still the snapshot's tail at its own line, and what
    /// the comment's delimiters can't do is fold the next line into the
    /// statement before them.
    func testATrailingCommentDoesNotHideTheNextUnfinishedStatement() throws {
        let source = "flowchart TD\nA --> B; %% [\nB --> C\nC -->"
        assertSnapshotStandsAlone(source)

        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .prefix)
        XCTAssertEqual(edges(analysis.diagram), ["A->B", "B->C"])
        XCTAssertEqual(try XCTUnwrap(analysis.pending).startLine, 4)
    }

    /// A known tail whose prefix draws nothing keeps the earlier frame and says
    /// why: the full parse can still draw the edge the unfinished statement
    /// carries, and presenting that whole diagram as `.complete` would show
    /// text the author hasn't finished.
    func testATailOverNothingDrawableSaysWhyInsteadOfDrawingTheWholeParse() throws {
        let source = "flowchart TD\n@@@\nA --> B & C[\"open"
        assertSnapshotStandsAlone(source)

        let analysis = MermaidParser.analyzePreview(source)
        XCTAssertEqual(analysis.verdict, .unsafe)
        XCTAssertNil(analysis.diagram)
        XCTAssertEqual(analysis.diagnostics.map(\.severity), [.error, .note])
        XCTAssertEqual(try XCTUnwrap(analysis.diagnostics.last).line, 3)
    }
}
