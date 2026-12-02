import XCTest
@testable import MermaidLayout

final class ParseDiagnosticsTests: XCTestCase {

    func testValidSourceHasNoDiagnostics() {
        XCTAssertEqual(MermaidParser.diagnose("flowchart TD\n A --> B"), [])
        XCTAssertEqual(MermaidParser.diagnose("pie\n \"a\": 1"), [])
    }

    /// A flowchart with nothing to draw parses as an empty chart, as in
    /// mermaid (a header alone, or only comments and `classDef`, `class`,
    /// `linkStyle` or `click` lines), and `diagnose` notes it, so a host can still tell. (A
    /// `style X` line names node `X`, which mermaid draws.) One whose
    /// statements couldn't be read still doesn't parse.
    func testAFlowchartWithNothingToDrawIsEmpty() throws {
        for source in ["graph LR;", "flowchart TD\n  %% only a comment", "flowchart LR\n  click A callback",
                       "flowchart LR\n  classDef hot fill:#f96\n  class A hot"] {
            guard case .flowchart(let chart)? = MermaidParser.parse(source) else {
                return XCTFail("should parse empty: \(source.debugDescription)")
            }
            XCTAssertEqual(chart.nodes.count, 0, source)
            let notes = MermaidParser.diagnose(source)
            XCTAssertEqual(notes.map(\.severity), [.note], source)
            XCTAssertEqual(notes.first?.line, 1, source)
            XCTAssertTrue(notes.first?.message.contains("nothing to draw") == true, "\(notes)")
        }
        guard case .flowchart(let lr)? = MermaidParser.parse("graph LR;") else { return XCTFail() }
        XCTAssertEqual(lr.direction, .leftRight)
        XCTAssertNil(MermaidParser.parse("flowchart LR\n  -->"), "unreadable isn't empty")
        // Nor is a header mermaid doesn't read (it rejects each of these).
        for header in ["graphical", "flowchart LR junk", "flowchart QQ"] {
            XCTAssertNil(MermaidParser.parse(header), header)
        }
        XCTAssertNotNil(MermaidParser.parse("flowchart-elk LR"))
        // A top-level `direction` is noted but loses nothing (mermaid draws
        // these); an empty box is something to draw.
        for source in ["flowchart LR\n  direction TB", "flowchart LR\n  subgraph S\n  end\n  direction TB"] {
            guard case .flowchart(let chart)? = MermaidParser.parse(source) else { return XCTFail(source) }
            XCTAssertEqual(chart.direction, .leftRight, source)
        }
        // A header is split on any whitespace, as mermaid splits it.
        guard case .flowchart(let tabbed)? = MermaidParser.parse("flowchart\tLR\n  A --> B") else { return XCTFail("tab") }
        XCTAssertEqual(tabbed.direction, .leftRight)
        XCTAssertEqual(MermaidParser.diagnose("flowchart\tLR\n  A --> B"), [])
        XCTAssertNotNil(MermaidParser.parse("graph"))
        // With content it still draws, and says what it didn't read.
        XCTAssertEqual(MermaidParser.diagnose("flowchart LR junk\n  A --> B").map(\.line), [1])
        // An empty box is something to draw.
        XCTAssertEqual(MermaidParser.diagnose("flowchart LR\n  subgraph S [Storage]\n  end"), [])
        XCTAssertEqual(MermaidParser.diagnose("flowchart LR\n  -->").first?.severity, .error)
        XCTAssertEqual(MermaidAltText.describe(source: "graph LR;"), "Empty flowchart.")
        XCTAssertEqual(MermaidAltText.describe(source: "flowchart LR\n  subgraph S [Storage]\n  end"),
                       "Flowchart with no nodes, only 1 empty group: Storage.")
        XCTAssertEqual(MermaidAltText.describe(source: "flowchart LR\n  subgraph A\n  end\n  subgraph B\n  end\n  A --> B"),
                       "Flowchart with no nodes, only 2 empty groups and 1 connection: A, B.")
        // A box is content: it draws, and what couldn't be read is noted, as
        // for a chart with nodes.
        let boxed = "flowchart LR\n  subgraph S\n  end\n  linkStyle 0 stroke:red"
        XCTAssertNotNil(MermaidParser.parse(boxed))
        XCTAssertEqual(MermaidParser.diagnose(boxed).map(\.line), [4])
    }

    /// A `linkStyle` index must name a link read before it, as in mermaid,
    /// which rejects the chart otherwise. MermaidKit draws the rest and notes
    /// it; a chart with nothing else in it doesn't parse.
    func testALinkStyleNamingNoLinkIsNoted() throws {
        for source in ["flowchart LR\n  linkStyle 0 stroke:red\n  A --> B", "flowchart LR\n  A --> B\n  linkStyle 1 stroke:red",
                       "flowchart LR\n  A --> B\n  linkStyle 0,1 stroke:red", "flowchart LR\n  A --> B\n  linkStyle\t1 stroke:red"] {
            XCTAssertNotNil(MermaidParser.parse(source), source)
            let notes = MermaidParser.diagnose(source)
            XCTAssertEqual(notes.map(\.severity), [.note], source)
            XCTAssertTrue(notes.first?.message.contains("names no link") == true, "\(notes)")
        }
        for source in ["flowchart LR\n  A --> B\n  linkStyle 0 stroke:red", "flowchart LR\n  A --> B & C\n  linkStyle 1 stroke:red",
                       "flowchart LR\n  linkStyle default stroke:red", "flowchart LR\n  A --> B\n  linkStyle 0 interpolate basis"] {
            XCTAssertEqual(MermaidParser.diagnose(source).filter { $0.message.contains("link") }, [], source)
        }
        XCTAssertNil(MermaidParser.parse("graph TD\n  linkStyle 0 stroke:red"))
        // A target that isn't a link's index names none either (mermaid
        // rejects the chart).
        for target in ["nope", "-1", "99999999999999999999", "0,x", "0,"] {
            let source = "flowchart LR\n  A --> B\n  linkStyle \(target) stroke:red"
            XCTAssertEqual(MermaidParser.diagnose(source).map(\.severity), [.note], source)
            XCTAssertNil(MermaidParser.parse("graph TD\n  linkStyle \(target) stroke:red"), target)
        }
    }

    func testEmptySource() {
        let d = MermaidParser.diagnose("   \n \n")
        XCTAssertEqual(d.count, 1)
        XCTAssertEqual(d[0].severity, .error)
        XCTAssertTrue(d[0].message.contains("empty"))
    }

    func testTypoSuggestsNearestHeader() throws {
        let d = try XCTUnwrap(MermaidParser.diagnose("flowchar TD\n A --> B").first)
        XCTAssertEqual(d.line, 1)
        XCTAssertTrue(d.message.contains("did you mean 'flowchart'"), d.message)

        let d2 = try XCTUnwrap(MermaidParser.diagnose("sequenceDigram\n A->>B: hi").first)
        XCTAssertTrue(d2.message.contains("did you mean 'sequenceDiagram'"), d2.message)
    }

    func testUnknownDialectWithoutNearMissGetsPlainError() throws {
        let d = try XCTUnwrap(MermaidParser.diagnose("nonesuchDiagram\n a --> b").first)
        XCTAssertTrue(d.message.contains("unknown diagram type 'nonesuchDiagram'"), d.message)
        XCTAssertFalse(d.message.contains("did you mean"), "a wild string must not be 'corrected'")
    }

    func testHeaderAfterCommentsGetsCorrectLineNumber() throws {
        let d = try XCTUnwrap(MermaidParser.diagnose("%% a comment\n\nflowchar TD").first)
        XCTAssertEqual(d.line, 3)
    }

    // MARK: Header words (#125)

    /// #125: `parseBody` dispatches on a prefix, so `mindmapx` draws as a
    /// mindmap and `pieChart` as a pie. The body still draws, and `diagnose`
    /// says the type was a guess, as it does for a flowchart's near miss
    /// (`graphics LR`).
    func testHeaderThatOnlyBeginsWithAKnownTypeNameIsNoted() throws {
        let mindmapx = "mindmapx\n  root((Client))\n    API\n    DB"
        XCTAssertNotNil(MermaidParser.parse(mindmapx))
        let mapNote = try XCTUnwrap(MermaidParser.diagnose(mindmapx).first)
        XCTAssertEqual(MermaidParser.diagnose(mindmapx).map(\.severity), [.note])
        XCTAssertEqual(mapNote.line, 1)
        XCTAssertEqual(mapNote.message, "unknown header 'mindmapx'; read as a mindmap")

        let pieChart = "pieChart\n  \"API\" : 60\n  \"DB\" : 40"
        XCTAssertNotNil(MermaidParser.parse(pieChart))
        let pieNote = try XCTUnwrap(MermaidParser.diagnose(pieChart).first)
        XCTAssertEqual(MermaidParser.diagnose(pieChart).map(\.severity), [.note])
        XCTAssertEqual(pieNote.line, 1)
        XCTAssertEqual(pieNote.message, "unknown header 'pieChart'; read as a pie chart")

        // The comment/front-matter lines above the header don't move the line.
        XCTAssertEqual(MermaidParser.diagnose("---\ntitle: T\n---\n%% note\nsequenceDiagramX\n  A->>B: hi").map(\.line), [5])
    }

    /// #125: some headers carry more than the type's name on the header line
    /// (`pie showData`, `pie title …`) and some are a longer spelling of it
    /// (`stateDiagram-v2`, `xychart-beta`, `C4Container`). The check is on
    /// where the header's first word ends, so each of these reads without a
    /// note.
    func testLegitimateHeaderSpellingsGetNoNote() {
        for source in ["pie showData\n  \"a\" : 1", "pie title Pets\n  \"a\" : 1",
                       "stateDiagram\n  A --> B", "stateDiagram-v2\n  A --> B",
                       "C4Context\n  Person(a, \"A\")", "C4Container\n  Person(a, \"A\")",
                       "C4Component\n  Person(a, \"A\")", "C4Dynamic\n  Person(a, \"A\")",
                       "C4Deployment\n  Person(a, \"A\")",
                       "xychart-beta\n  bar [1, 2]", "packet-beta\n  0-7: \"A\"",
                       "radar-beta\n  axis a, b\n  curve x{1, 2}", "treemap-beta\n  \"Root\"\n    \"Leaf\": 1",
                       "block-beta\n  a[\"A\"]", "mindmap\n  root((R))", "sankey-beta\n  a,b,1"] {
            XCTAssertNotNil(MermaidParser.parse(source), source)
            XCTAssertEqual(MermaidParser.diagnose(source), [], source)
        }
    }

    /// #125: a flowchart's near miss already reads this way; the other types
    /// now say the same thing, and nothing else is corrected by guesswork.
    func testHeaderNearMissesReadLikeAFlowcharts() {
        XCTAssertEqual(MermaidParser.diagnose("graphics LR\n  Client --> API").map(\.message),
                       ["unknown header 'graphics'; read as a flowchart"])
        XCTAssertEqual(MermaidParser.diagnose("gitGraphx\n  commit").map(\.message),
                       ["unknown header 'gitGraphx'; read as a git graph"])
        // A header that isn't a type at all stays an error, not a note.
        XCTAssertEqual(MermaidParser.diagnose("nonesuchDiagram\n  a").map(\.severity), [.error])
    }

    func testOversizeSourceNamesTheCap() throws {
        let big = "flowchart TD\n" + String(repeating: " a --> b\n", count: 10_000)
        let d = try XCTUnwrap(MermaidParser.diagnose(big).first)
        XCTAssertTrue(d.message.contains("\(MermaidParser.maxTextSize)"), d.message)
    }

    func testEdgeCapNamesTheCap() throws {
        var flow = "flowchart TD\n"
        for i in 0..<600 { flow += " n\(i) --> n\(i + 1)\n" }
        let d = try XCTUnwrap(MermaidParser.diagnose(flow).first)
        XCTAssertTrue(d.message.contains("\(MermaidParser.maxEdges)"), d.message)
        XCTAssertTrue(d.message.contains("601") || d.message.contains("600"), d.message)
    }

    func testRecognizedHeaderEmptyBody() throws {
        let d = try XCTUnwrap(MermaidParser.diagnose("gitGraph\n \n").first)
        XCTAssertTrue(d.message.contains("recognized 'gitGraph'"), d.message)
    }

    // MARK: Notes on a flowchart that parses

    /// A statement the flowchart parser can't read is left out of the diagram,
    /// and `diagnose` says so at its line, so a host can tell a diagram that
    /// rendered whole from one with parts missing.
    func testSetAsideStatementsAreNoted() {
        let source = "flowchart LR\n  A --> B\n  this is not mermaid\n  end\n  B --> C"
        XCTAssertNotNil(MermaidParser.parse(source))
        let notes = MermaidParser.diagnose(source)
        XCTAssertEqual(notes.map(\.severity), [.note, .note])
        XCTAssertEqual(notes.map(\.line), [3, 4])
        XCTAssertTrue(notes[0].message.contains("this is not mermaid"), notes[0].message)
        XCTAssertTrue(notes[1].message.contains("end"), notes[1].message)
    }

    /// A line folded into a label an unquoted `[` or `(` left open is noted at
    /// the line the statement starts on: `A[one` then `B[two]` is one node
    /// labeled `one` newline `B[two`, and a host would otherwise never learn
    /// that `B` and its statement went missing. Mermaid reads the fold the same
    /// way (`A[one` then `continues]` is one node too), so the note names the
    /// line rather than changing the drawing.
    func testAnUnquotedBracketLeftOpenIsNoted() {
        let mangled = "flowchart TD\n  A[one\n  B[two]\n  C --> D"
        // Lenient on purpose: mermaid rejects this chart outright.
        guard case .flowchart(let chart)? = MermaidParser.parse(mangled) else { return XCTFail("parse failed") }
        XCTAssertEqual(chart.nodes.map(\.label), ["one\nB[two", "C", "D"])
        let notes = MermaidParser.diagnose(mangled)
        XCTAssertEqual(notes.map(\.severity), [.note])
        XCTAssertEqual(notes.map(\.line), [2])
        XCTAssertTrue(notes.first?.message.contains("unquoted") == true, notes.first?.message ?? "")
        XCTAssertTrue(notes.first?.message.contains("swallowed") == true, notes.first?.message ?? "")

        // A label the author did mean to wrap is drawn whole, as mermaid draws
        // it, and noted all the same: nothing in the source says which it was.
        let wrapped = "flowchart TD\n  A(one\n  continues) --> B"
        XCTAssertEqual(MermaidParser.diagnose(wrapped).map(\.line), [2])
        // A quote, a `|` or `@{` reads on without a word, as before.
        for source in ["flowchart TD\n  A[\"one\n  two\"] --> B", "flowchart TD\n  A -->|one\n  two| B",
                       "flowchart TD\n  A@{ shape: rect\n  } --> B", "flowchart TD\n  A -- one\n  two --> B"] {
            XCTAssertEqual(MermaidParser.diagnose(source), [], source)
        }
    }

    /// Directions the parser doesn't know fall back, and are noted.
    func testUnknownDirectionsAreNoted() {
        let notes = MermaidParser.diagnose("flowchart XY\n  A --> B\n  subgraph S\n    direction QQ\n    C\n  end")
        XCTAssertEqual(notes.map(\.line), [1, 4])
        XCTAssertTrue(notes[0].message.contains("XY"), notes[0].message)
        XCTAssertTrue(notes[1].message.contains("QQ"), notes[1].message)
    }

    /// Styling is ignored on purpose (the theme draws every node alike), so
    /// it isn't noted: a host that treats a `.note` as "show the source
    /// instead" must not fall back on a diagram that drew whole.
    func testIgnoredStylingIsNotNoted() {
        XCTAssertEqual(MermaidParser.diagnose("""
            flowchart LR
              classDef hot fill:#f96
              A --> B:::hot
              class B hot
              style A fill:#fff
              linkStyle 0 stroke:red
              click A "https://example.com"
            """), [])
    }

    // MARK: Ignored styling (#126)

    /// #126: a host that wants to say "styling not shown" opts in, and gets a
    /// `.info` at each styling line the renderer dropped — separate from the
    /// `.note`s, so it can filter by severity and never confuse dropped colour
    /// with dropped content.
    func testIgnoredStylingIsReportedWhenAskedFor() {
        let source = """
        flowchart LR
          Client --> API --> DB
          classDef external fill:#fdd,stroke:#c00,stroke-dasharray: 5 5
          class Client external
          style DB fill:#dfd,stroke:#090
          linkStyle 0 stroke:#c00
        """
        XCTAssertEqual(MermaidParser.diagnose(source), [])
        let infos = MermaidParser.diagnose(source, includeIgnoredStyling: true)
        XCTAssertEqual(infos.map(\.severity), [.info, .info, .info, .info])
        XCTAssertEqual(infos.map(\.line), [3, 4, 5, 6])
        XCTAssertEqual(infos.map(\.message), [
            "'classDef' styling is ignored; the theme draws the diagram in its own colours",
            "'class' styling is ignored; the theme draws the diagram in its own colours",
            "'style' styling is ignored; the theme draws the diagram in its own colours",
            "'linkStyle' styling is ignored; the theme draws the diagram in its own colours",
        ])

        // Nothing to ignore, nothing to say.
        XCTAssertEqual(MermaidParser.diagnose("flowchart LR\n  A --> B", includeIgnoredStyling: true), [])
        // `click` is behaviour, not styling: it isn't one of these lines.
        XCTAssertEqual(MermaidParser.diagnose("flowchart LR\n  A --> B\n  click A cb", includeIgnoredStyling: true), [])
    }

    /// #126: a `;`-joined styling statement is reported at its line, as the
    /// flowchart parser reads it, and the opt-in list stays in source order
    /// beside the notes a host may already be showing.
    func testIgnoredStylingIsReportedPerStatementInSourceOrder() {
        let joined = "flowchart LR\n  A --> B; classDef hot fill:#f96\n  class A hot"
        XCTAssertEqual(MermaidParser.diagnose(joined, includeIgnoredStyling: true).map(\.line), [2, 3])

        let mixed = "flowchart LR\n  classDef hot fill:#f96\n  A --> B\n  ???\n  class B hot"
        let all = MermaidParser.diagnose(mixed, includeIgnoredStyling: true)
        XCTAssertEqual(all.map(\.severity), [.info, .note, .info])
        XCTAssertEqual(all.map(\.line), [2, 4, 5])
        // The default reading is unchanged: only the note.
        XCTAssertEqual(MermaidParser.diagnose(mixed).map(\.severity), [.note])
        XCTAssertEqual(MermaidParser.diagnose(mixed).map(\.line), [4])
    }

    /// #126: the other types that read `classDef`-like lines skip them as
    /// styling too, so the opt-in signal covers them as well — including the
    /// prefix-only tests block and venn use (`styleset …` is dropped there).
    func testIgnoredStylingIsReportedForBlockTreemapAndVenn() {
        let block = "block-beta\n  columns 2\n  a[\"A\"] b[\"B\"]\n  classDef hot fill:#f96\n  class a hot\n  style b fill:#fff\n  styleset fill:red"
        XCTAssertNotNil(MermaidParser.parse(block))
        XCTAssertEqual(MermaidParser.diagnose(block), [])
        XCTAssertEqual(MermaidParser.diagnose(block, includeIgnoredStyling: true).map(\.line), [4, 5, 6, 7])

        let treemap = "treemap-beta\n  \"Root\"\n    \"Leaf\": 1\n  classDef hot fill:#f00\n  class Leaf hot"
        XCTAssertNotNil(MermaidParser.parse(treemap))
        XCTAssertEqual(MermaidParser.diagnose(treemap), [])
        XCTAssertEqual(MermaidParser.diagnose(treemap, includeIgnoredStyling: true).map(\.line), [4, 5])

        // Venn drops `classDef`/`class` lines as it does `style`, and its
        // `style` test is a bare prefix.
        let venn = "venn-beta\n  set A\n  set B\n  style A fill:#f00\n  styleset fill:#f00\n  classDef hot fill:#f00\n  class A hot"
        XCTAssertNotNil(MermaidParser.parse(venn))
        XCTAssertEqual(MermaidParser.diagnose(venn), [])
        XCTAssertEqual(MermaidParser.diagnose(venn, includeIgnoredStyling: true).map(\.line), [4, 5, 6, 7])
    }

    /// #126: an inline `:::class` binding styles a node without opening a
    /// statement of its own (`A --> B:::hot`), so it is reported where it is
    /// written, at the line the statement starts on.
    func testInlineClassBindingsAreReportedAsIgnoredStyling() {
        let flowchart = "flowchart LR\n  Client --> API:::hot\n  API --> DB"
        XCTAssertNotNil(MermaidParser.parse(flowchart))
        XCTAssertEqual(MermaidParser.diagnose(flowchart), [])
        let infos = MermaidParser.diagnose(flowchart, includeIgnoredStyling: true)
        XCTAssertEqual(infos.map(\.severity), [.info])
        XCTAssertEqual(infos.map(\.line), [2])
        XCTAssertEqual(infos.first?.message,
                       "an inline ':::class' binding is ignored; the theme draws the diagram in its own colours")

        let treemap = "treemap-beta\n  \"Root\"\n    \"Leaf\": 1:::urgent"
        XCTAssertNotNil(MermaidParser.parse(treemap))
        XCTAssertEqual(MermaidParser.diagnose(treemap, includeIgnoredStyling: true).map(\.line), [3])
    }

    /// #126: a source `parse` rejects has no styling list — the error is the
    /// whole answer, however the caller asks.
    func testIgnoredStylingSignalNeedsAParsingSource() {
        let broken = "flowchar TD\n  classDef hot fill:#f96"
        XCTAssertEqual(MermaidParser.diagnose(broken, includeIgnoredStyling: true),
                       MermaidParser.diagnose(broken))
        XCTAssertEqual(MermaidParser.diagnose(broken, includeIgnoredStyling: true).map(\.severity), [.error])
    }

    /// Lines keep their numbers in the source past front matter, `acc…`
    /// statements and `;`-joined statements.
    func testNoteLinesCountTheWholeSource() {
        let source = "---\ntitle: T\n---\nflowchart LR\n  accTitle: a title\n  A --> B; ??? nope; B --> C\n  !!!"
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.line), [6, 7])
        XCTAssertEqual(MermaidParser.diagnose("flowchart LR\n  A --> B; %% a comment"), [])
    }

    /// A line is found by its place in the source, not its text: a body line
    /// that repeats a line of an `accDescr` block is noted where it is.
    func testNoteLinesSurviveRepeatedText() {
        let source = "flowchart LR\n  accDescr {\n  ???\n  }\n  ???\n  A --> B"
        XCTAssertEqual(MermaidParser.diagnose(source).map(\.line), [5])
    }

    /// An `&` fan endpoint that isn't a node is left out, and noted.
    func testUnreadFanEndpointsAreNoted() {
        let notes = MermaidParser.diagnose("flowchart LR\n  A & ??? --> B")
        XCTAssertEqual(notes.map(\.line), [2])
        XCTAssertTrue(notes.first?.message.contains("???") == true, notes.first?.message ?? "")
    }

    /// A top-level `direction` changes nothing (the header sets the flow), as
    /// in mermaid, and says so; an unknown one is noted as unknown.
    func testTopLevelDirectionsAreNoted() {
        let notes = MermaidParser.diagnose("flowchart TD\n  direction LR\n  direction QQ\n  A --> B")
        XCTAssertEqual(notes.map(\.line), [2, 3])
        guard notes.count == 2 else { return }
        XCTAssertTrue(notes[0].message.contains("no effect"), notes[0].message)
        XCTAssertTrue(notes[1].message.contains("unknown direction 'QQ'"), notes[1].message)
    }
}
