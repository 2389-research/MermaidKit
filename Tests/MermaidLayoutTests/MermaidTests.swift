import XCTest
@testable import MermaidLayout

final class MermaidParserTests: XCTestCase {

    func testFlowchartNodesAndEdges() {
        let diagram = MermaidParser.parse("""
        graph TD
            A[Open file] --> B{Changed?}
            B -->|yes| C(Re-parse)
            B -->|no| D((Done))
            C -.-> D
        """)
        guard case .flowchart(let chart) = diagram else { return XCTFail("expected flowchart") }
        XCTAssertEqual(chart.direction, .topDown)
        XCTAssertEqual(chart.nodes.map(\.id), ["A", "B", "C", "D"])
        XCTAssertEqual(chart.nodes[0].label, "Open file")
        XCTAssertEqual(chart.nodes[1].shape, .diamond)
        XCTAssertEqual(chart.nodes[2].shape, .rounded)
        XCTAssertEqual(chart.nodes[3].shape, .circle)
        XCTAssertEqual(chart.edges.count, 4)
        XCTAssertEqual(chart.edges[1].label, "yes")
        XCTAssertTrue(chart.edges[3].dashed)
    }

    func testFlowchartCylinderShape() {
        // `A[(label)]` is a database cylinder, not a rectangle whose label is
        // the literal "(label)".
        let diagram = MermaidParser.parse("flowchart TD\n  A[(Store)] --> B[Done]")
        guard case .flowchart(let chart) = diagram else { return XCTFail("expected flowchart") }
        XCTAssertEqual(chart.nodes[0].shape, .cylinder)
        XCTAssertEqual(chart.nodes[0].label, "Store")
        XCTAssertEqual(chart.nodes[1].shape, .rectangle)
    }

    func testFlowchartLeftRight() {
        let diagram = MermaidParser.parse("flowchart LR\n  A --> B")
        guard case .flowchart(let chart) = diagram else { return XCTFail("expected flowchart") }
        XCTAssertEqual(chart.direction, .leftRight)
    }

    /// #123: a `"…"` edge label's quotes delimit it — mermaid draws the text
    /// without them, as it does a node's. Every link form the issue lists.
    func testFlowchartQuotedEdgeLabelsLoseTheirQuotes() {
        guard case .flowchart(let chart)? = MermaidParser.parse("""
        flowchart LR
          Client -- "sends request" --> API
          API <-- "reads and writes" --> DB
          API -->|"enqueue job"| Queue
          Queue -. "retry" .-> API
          API == "bulk load" ==> Cache
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(chart.edges.map { "\($0.from)->\($0.to)" },
                       ["Client->API", "API->DB", "API->Queue", "Queue->API", "API->Cache"])
        XCTAssertEqual(chart.edges.map(\.label),
                       ["sends request", "reads and writes", "enqueue job", "retry", "bulk load"])
    }

    /// #124: a quoted label may span lines, so the line break is a label line
    /// break and the statement it sits in (with its edge) survives whole.
    func testFlowchartQuotedNodeLabelSpansLines() {
        guard case .flowchart(let chart)? = MermaidParser.parse("""
        flowchart TD
          A["API Gateway
          rate limits, auth"] --> B[Worker]
          B --> C["DB"]
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(chart.nodes.map(\.label), ["API Gateway\nrate limits, auth", "Worker", "DB"])
        XCTAssertEqual(chart.edges.map { "\($0.from)->\($0.to)" }, ["A->B", "B->C"])
    }

    /// #124: inline edge text needs no padding — `--text-->` and `-- text-->`
    /// are the labelled link `-- text -->` is.
    func testFlowchartInlineEdgeTextNeedsNoSpaces() {
        guard case .flowchart(let chart)? = MermaidParser.parse("""
        flowchart LR
          Client --request--> API
          API -- query--> DB
          API -- enqueue --> Queue
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(chart.edges.map { "\($0.from)->\($0.to)" },
                       ["Client->API", "API->DB", "API->Queue"])
        XCTAssertEqual(chart.edges.map(\.label), ["request", "query", "enqueue"])
    }

    /// #124: a subgraph title that spans lines is read whole instead of drawn
    /// as the source's first half (`Backend["Backend`).
    func testFlowchartSubgraphTitleSpansLines() {
        guard case .flowchart(let chart)? = MermaidParser.parse("""
        flowchart LR
          subgraph Backend["Backend
          internal only"]
            API --> DB
          end
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(chart.subgraphs.map(\.label), ["Backend\ninternal only"])
        XCTAssertEqual(chart.subgraphs.first?.nodeIDs, ["API", "DB"])
    }

    /// #124: an edge label that spans lines is one label — nothing is set
    /// aside, so the chart parses instead of failing on an empty body.
    func testFlowchartQuotedEdgeLabelSpansLines() {
        let source = """
        flowchart LR
          Client -- "sends
          request" --> API
        """
        guard case .flowchart(let chart)? = MermaidParser.parse(source) else { return XCTFail("parse failed") }
        XCTAssertEqual(chart.edges.map { "\($0.from)->\($0.to)" }, ["Client->API"])
        XCTAssertEqual(chart.edges.first?.label, "sends\nrequest")
        XCTAssertEqual(MermaidParser.diagnose(source).filter { $0.severity == .note }.count, 0)
    }

    func testSequenceDiagram() {
        let diagram = MermaidParser.parse("""
        sequenceDiagram
            participant A as Alice
            participant B as Bob
            A->>B: Hello
            B-->>A: Hi back
        """)
        guard case .sequence(let seq) = diagram else { return XCTFail("expected sequence") }
        XCTAssertEqual(seq.participants.map(\.label), ["Alice", "Bob"])
        XCTAssertEqual(seq.messages.count, 2)
        XCTAssertEqual(seq.messages[0].text, "Hello")
        XCTAssertFalse(seq.messages[0].dashed)
        XCTAssertTrue(seq.messages[1].dashed)
    }

    func testSequenceImplicitParticipants() {
        let diagram = MermaidParser.parse("sequenceDiagram\n  Client->>Server: GET /")
        guard case .sequence(let seq) = diagram else { return XCTFail("expected sequence") }
        XCTAssertEqual(seq.participants.map(\.id), ["Client", "Server"])
    }

    func testPie() {
        let diagram = MermaidParser.parse("""
        pie title Languages
            "Swift" : 70
            "C" : 20
            "Other" : 10
        """)
        guard case .pie(let pie) = diagram else { return XCTFail("expected pie") }
        XCTAssertEqual(pie.title, "Languages")
        XCTAssertEqual(pie.slices.count, 3)
        XCTAssertEqual(pie.slices[0].label, "Swift")
        XCTAssertEqual(pie.slices[0].value, 70)
    }

    func testTimelineParsing() {
        let diagram = MermaidParser.parse("""
        timeline
            title Social History
            2002 : LinkedIn
            2004 : Facebook : Google
            section Modern
                2007 : iPhone
                2010 : Instagram
        """)
        guard case .timeline(let timeline) = diagram else { return XCTFail("expected timeline") }
        XCTAssertEqual(timeline.title, "Social History")
        XCTAssertEqual(timeline.periods.count, 4)
        XCTAssertEqual(timeline.periods[0].label, "2002")
        XCTAssertEqual(timeline.periods[0].events, ["LinkedIn"])
        // Multiple colon-separated events on one period.
        XCTAssertEqual(timeline.periods[1].events, ["Facebook", "Google"])
        // Section applies to periods declared after it, not before.
        XCTAssertEqual(timeline.periods[0].section, "")
        XCTAssertEqual(timeline.periods[2].section, "Modern")
        XCTAssertEqual(timeline.sections, ["Modern"])
    }

    func testTimelineContinuationLinesAddEvents() {
        // A line starting with ":" carries more events for the period above it.
        let diagram = MermaidParser.parse("""
        timeline
            2004 : Markdown introduced
                 : Plain-text authoring
            2014 : CommonMark begins
        """)
        guard case .timeline(let timeline) = diagram else { return XCTFail("expected timeline") }
        XCTAssertEqual(timeline.periods.count, 2)
        XCTAssertEqual(timeline.periods[0].events, ["Markdown introduced", "Plain-text authoring"])
        XCTAssertEqual(timeline.periods[1].events, ["CommonMark begins"])
    }

    func testTimelineWithoutPeriodsReturnsNil() {
        XCTAssertNil(MermaidParser.parse("timeline\n    title Empty"))
    }

    func testMindmapParsingByIndentation() {
        let diagram = MermaidParser.parse("""
        mindmap
          root((Markdown))
            Origins
              CommonMark
            Tools
              Typora
              Obsidian
        """)
        guard case .mindmap(let mindmap) = diagram else { return XCTFail("expected mindmap") }
        // Shape wrapper stripped to label text.
        XCTAssertEqual(mindmap.root.label, "Markdown")
        XCTAssertEqual(mindmap.root.children.map(\.label), ["Origins", "Tools"])
        // Deeper indentation nests under the right parent.
        XCTAssertEqual(mindmap.root.children[0].children.map(\.label), ["CommonMark"])
        XCTAssertEqual(mindmap.root.children[1].children.map(\.label), ["Typora", "Obsidian"])
    }

    func testMindmapShapeStripping() {
        XCTAssertEqual(MermaidParser.mindmapLabel("id[Square]"), "Square")
        XCTAssertEqual(MermaidParser.mindmapLabel("((Circle))"), "Circle")
        XCTAssertEqual(MermaidParser.mindmapLabel("{{Hexagon}}"), "Hexagon")
        XCTAssertEqual(MermaidParser.mindmapLabel("Plain text"), "Plain text")
    }

    func testMindmapEmptyReturnsNil() {
        XCTAssertNil(MermaidParser.parse("mindmap\n"))
    }

    /// #125: a header that only begins with a type's name still parses as that
    /// type — the dispatch is a prefix match, so the diagram isn't lost — and
    /// `diagnose` names the guess (see `ParseDiagnosticsTests`).
    func testHeaderThatOnlyBeginsWithAKnownTypeNameParsesAsThatType() {
        guard case .mindmap(let mindmap)? = MermaidParser.parse("""
        mindmapx
          root((Client))
            API
            DB
        """) else { return XCTFail("expected mindmap") }
        XCTAssertEqual(mindmap.root.label, "Client")
        XCTAssertEqual(mindmap.root.children.map(\.label), ["API", "DB"])

        guard case .pie(let pie)? = MermaidParser.parse("""
        pieChart
          "API" : 60
          "DB" : 40
        """) else { return XCTFail("expected pie") }
        XCTAssertEqual(pie.slices.map(\.label), ["API", "DB"])
        XCTAssertEqual(pie.slices.map(\.value), [60, 40])
    }

    func testJourneyParsing() {
        let diagram = MermaidParser.parse("""
        journey
            title My Day
            section Morning
              Wake up: 3: Me
              Coffee: 5: Me, Cat
            section Work
              Standup: 2: Team
        """)
        guard case .journey(let journey) = diagram else { return XCTFail("expected journey") }
        XCTAssertEqual(journey.title, "My Day")
        XCTAssertEqual(journey.tasks.count, 3)
        XCTAssertEqual(journey.tasks[0].label, "Wake up")
        XCTAssertEqual(journey.tasks[0].score, 3)
        XCTAssertEqual(journey.tasks[1].actors, ["Me", "Cat"])
        XCTAssertEqual(journey.tasks[2].section, "Work")
        XCTAssertEqual(journey.sections, ["Morning", "Work"])
    }

    func testJourneyClampsScoreAndHandlesMissingActors() {
        let diagram = MermaidParser.parse("""
        journey
          Overjoyed: 9: A
          Silent: 4
        """)
        guard case .journey(let journey) = diagram else { return XCTFail("expected journey") }
        XCTAssertEqual(journey.tasks[0].score, 5, "out-of-range score clamps to 5")
        XCTAssertEqual(journey.tasks[1].actors, [], "no actors is allowed")
    }

    func testQuadrantParsing() {
        let diagram = MermaidParser.parse("""
        quadrantChart
            title Risk Matrix
            x-axis Low complexity --> High complexity
            y-axis Low impact --> High impact
            quadrant-1 High leverage
            quadrant-3 Easy cleanup
            "Tables": [0.35, 0.70]
            "Mermaid": [0.74, 0.78]
        """)
        guard case .quadrant(let q) = diagram else { return XCTFail("expected quadrant") }
        XCTAssertEqual(q.title, "Risk Matrix")
        XCTAssertEqual(q.xAxisLeft, "Low complexity")
        XCTAssertEqual(q.xAxisRight, "High complexity")
        XCTAssertEqual(q.yAxisTop, "High impact")
        XCTAssertEqual(q.quadrants[0], "High leverage")     // q1
        XCTAssertNil(q.quadrants[1])                         // q2 unset
        XCTAssertEqual(q.quadrants[2], "Easy cleanup")      // q3
        XCTAssertEqual(q.points.count, 2)
        XCTAssertEqual(q.points[0].label, "Tables")
        XCTAssertEqual(q.points[0].x, 0.35, accuracy: 0.001)
        XCTAssertEqual(q.points[0].y, 0.70, accuracy: 0.001)
    }

    func testQuadrantClampsCoordinates() {
        let diagram = MermaidParser.parse("""
        quadrantChart
            "Over": [1.4, -0.2]
        """)
        guard case .quadrant(let q) = diagram else { return XCTFail("expected quadrant") }
        XCTAssertEqual(q.points[0].x, 1.0, accuracy: 0.001)
        XCTAssertEqual(q.points[0].y, 0.0, accuracy: 0.001)
    }

    func testPacketParsing() {
        let diagram = MermaidParser.parse("""
        packet-beta
            title IPv4-ish
            0-3: "Version"
            4-7: "IHL"
            16-31: "Total Length"
            48: "Flag"
        """)
        guard case .packet(let packet) = diagram else { return XCTFail("expected packet") }
        XCTAssertEqual(packet.title, "IPv4-ish")
        XCTAssertEqual(packet.fields.count, 4)
        XCTAssertEqual(packet.fields[0].startBit, 0)
        XCTAssertEqual(packet.fields[0].endBit, 3)
        XCTAssertEqual(packet.fields[2].label, "Total Length")
        // Single-bit field: start == end.
        XCTAssertEqual(packet.fields[3].startBit, 48)
        XCTAssertEqual(packet.fields[3].endBit, 48)
    }

    func testXYChartParsing() {
        let diagram = MermaidParser.parse("""
        xychart-beta
            title "Timing by size"
            x-axis ["1 KB", "10 KB", "50 KB"]
            y-axis "Milliseconds" 0 --> 1200
            bar [4, 18, 82]
            line [3, 12, 44]
        """)
        guard case .xychart(let chart) = diagram else { return XCTFail("expected xychart") }
        XCTAssertEqual(chart.title, "Timing by size")
        XCTAssertEqual(chart.categories, ["1 KB", "10 KB", "50 KB"])
        XCTAssertEqual(chart.yAxisTitle, "Milliseconds")
        XCTAssertEqual(chart.yMin, 0)
        XCTAssertEqual(chart.yMax, 1200)
        XCTAssertEqual(chart.series.count, 2)
        XCTAssertEqual(chart.series[0].kind, .bar)
        XCTAssertEqual(chart.series[0].values, [4, 18, 82])
        XCTAssertEqual(chart.series[1].kind, .line)
    }

    func testXYChartPointLabelsAndDefaultCategories() {
        let diagram = MermaidParser.parse("""
        xychart-beta
            line [10:"baseline", 8, 3:"rc"]
        """)
        guard case .xychart(let chart) = diagram else { return XCTFail("expected xychart") }
        // `value:"label"` keeps the number; categories default to indices.
        XCTAssertEqual(chart.series[0].values, [10, 8, 3])
        XCTAssertEqual(chart.categories, ["1", "2", "3"])
    }

    func testKanbanParsing() {
        let diagram = MermaidParser.parse("""
        kanban
            backlog[Backlog]
                task1[Add diagrams]@{ assigned: 'QA', ticket: MD-101, priority: 'High' }
                task2[Add math]@{ ticket: MD-102 }
            doing[In Progress]
                task3[Run diff]@{ ticket: MD-103 }
            done[Done]
        """)
        guard case .kanban(let board) = diagram else { return XCTFail("expected kanban") }
        XCTAssertEqual(board.columns.map(\.title), ["Backlog", "In Progress", "Done"])
        XCTAssertEqual(board.columns[0].cards.count, 2)
        XCTAssertEqual(board.columns[0].cards[0].text, "Add diagrams")
        XCTAssertEqual(board.columns[0].cards[0].ticket, "MD-101")
        XCTAssertEqual(board.columns[0].cards[0].priority, "High")
        XCTAssertEqual(board.columns[2].cards.count, 0)
    }

    func testRadarParsing() {
        let diagram = MermaidParser.parse("""
        radar-beta
            title Capability Radar
            axis CM["CommonMark"], GFM["GFM"], DIA["Diagrams"]
            curve base["Baseline"]{CM: 90, GFM: 65, DIA: 10}
            curve ext["Extended"]{CM: 92, DIA: 74, GFM: 82}
            max 100
            min 0
            ticks 4
        """)
        guard case .radar(let radar) = diagram else { return XCTFail("expected radar") }
        XCTAssertEqual(radar.title, "Capability Radar")
        XCTAssertEqual(radar.axes.map(\.key), ["CM", "GFM", "DIA"])
        XCTAssertEqual(radar.axes[0].label, "CommonMark")
        XCTAssertEqual(radar.curves.count, 2)
        XCTAssertEqual(radar.curves[0].label, "Baseline")
        // Values align to axis order regardless of key order in the source.
        XCTAssertEqual(radar.curves[0].values, [90, 65, 10])
        XCTAssertEqual(radar.curves[1].values, [92, 82, 74])
        XCTAssertEqual(radar.maxValue, 100)
        XCTAssertEqual(radar.ticks, 4)
    }

    func testTreemapParsing() {
        let diagram = MermaidParser.parse("""
        treemap-beta
            "Root"
                "CommonMark": 32
                "GFM"
                    "Tables": 7
                    "Task Lists": 4
                "Edge Cases": 12
        """)
        guard case .treemap(let treemap) = diagram else { return XCTFail("expected treemap") }
        XCTAssertEqual(treemap.root.label, "Root")
        XCTAssertEqual(treemap.root.children.map(\.label), ["CommonMark", "GFM", "Edge Cases"])
        // Internal node value = sum of children (7 + 4 = 11).
        let gfm = treemap.root.children.first { $0.label == "GFM" }!
        XCTAssertEqual(gfm.value, 11)
        XCTAssertEqual(gfm.children.count, 2)
        // Root value = 32 + 11 + 12 = 55.
        XCTAssertEqual(treemap.root.value, 55)
    }

    func testGitGraphParsing() {
        let diagram = MermaidParser.parse("""
        gitGraph
            commit id: "init"
            branch gfm
            checkout gfm
            commit id: "tables"
            checkout main
            merge gfm tag: "v0.2"
        """)
        guard case .gitGraph(let graph) = diagram else { return XCTFail("expected gitGraph") }
        XCTAssertEqual(graph.branches, ["main", "gfm"])
        XCTAssertEqual(graph.commits.count, 3)
        XCTAssertEqual(graph.commits[0].id, "init")
        XCTAssertEqual(graph.commits[0].branch, "main")
        // "tables" is on gfm, parented to init.
        XCTAssertEqual(graph.commits[1].branch, "gfm")
        XCTAssertEqual(graph.commits[1].parents, [0])
        // The merge commit is on main with two parents (main head + gfm head).
        let merge = graph.commits[2]
        XCTAssertTrue(merge.isMerge)
        XCTAssertEqual(merge.branch, "main")
        XCTAssertEqual(Set(merge.parents), [0, 1])
        XCTAssertEqual(merge.tag, "v0.2")
    }

    func testUnsupportedTypeReturnsNil() {
        XCTAssertNil(MermaidParser.parse("mindmap"))
        XCTAssertNil(MermaidParser.parse("not mermaid at all"))
    }
}

final class DiagramLayoutTests: XCTestCase {

    /// Deterministic fake measurer: 7pt per character, height = fontSize + 4.
    private let measure: DiagramTextMeasurer = { text, fontSize in
        CGSize(width: Double(text.count) * 7, height: fontSize + 4)
    }

    func testFlowchartLayering() {
        guard case .flowchart(let chart)? = MermaidParser.parse("""
        graph TD
            A --> B
            A --> C
            B --> D
            C --> D
        """) else { return XCTFail("parse failed") }

        let layout = DiagramLayoutEngine.layout(chart, measure: measure)
        let frames = Dictionary(uniqueKeysWithValues: layout.nodes.map { ($0.id, $0.frame) })

        // A above B/C, which are above D (top-down layering).
        XCTAssertLessThan(frames["A"]!.maxY, frames["B"]!.minY)
        XCTAssertLessThan(frames["A"]!.maxY, frames["C"]!.minY)
        XCTAssertLessThan(frames["B"]!.maxY, frames["D"]!.minY)
        // B and C share a layer.
        XCTAssertEqual(frames["B"]!.minY, frames["C"]!.minY, accuracy: 0.5)
        // No overlaps within the layer.
        XCTAssertFalse(frames["B"]!.intersects(frames["C"]!))
        XCTAssertEqual(layout.edges.count, 4)
        XCTAssertTrue(layout.size.width > 0 && layout.size.height > 0)
    }

    func testFlowchartCycleDoesNotHang() {
        guard case .flowchart(let chart)? = MermaidParser.parse("graph TD\n A --> B\n B --> A") else {
            return XCTFail("parse failed")
        }
        let layout = DiagramLayoutEngine.layout(chart, measure: measure)
        XCTAssertEqual(layout.nodes.count, 2)
    }

    func testLeftRightUsesHorizontalAxis() {
        guard case .flowchart(let chart)? = MermaidParser.parse("graph LR\n A --> B") else {
            return XCTFail("parse failed")
        }
        let layout = DiagramLayoutEngine.layout(chart, measure: measure)
        let frames = Dictionary(uniqueKeysWithValues: layout.nodes.map { ($0.id, $0.frame) })
        XCTAssertLessThan(frames["A"]!.maxX, frames["B"]!.minX)
    }

    func testSequenceLayout() {
        guard case .sequence(let seq)? = MermaidParser.parse("""
        sequenceDiagram
            A->>B: ping
            B-->>A: pong
        """) else { return XCTFail("parse failed") }

        let layout = DiagramLayoutEngine.layout(seq, measure: measure)
        XCTAssertEqual(layout.heads.count, 2)
        XCTAssertEqual(layout.arrows.count, 2)
        // First arrow goes rightward, reply leftward.
        XCTAssertLessThan(layout.arrows[0].fromX, layout.arrows[0].toX)
        XCTAssertGreaterThan(layout.arrows[1].fromX, layout.arrows[1].toX)
        XCTAssertLessThan(layout.arrows[0].y, layout.arrows[1].y)
        XCTAssertGreaterThan(layout.lifelineBottom, layout.arrows[1].y)
    }

    func testSelfMessageBecomesLoop() {
        guard case .sequence(let seq)? = MermaidParser.parse("""
        sequenceDiagram
            A->>A: think
            A->>B: answer
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(seq, measure: measure)
        XCTAssertTrue(layout.arrows[0].isSelfMessage)
        XCTAssertGreaterThan(layout.arrows[0].toX, layout.arrows[0].fromX)
        XCTAssertFalse(layout.arrows[1].isSelfMessage)
    }

    func testSelfMessageLabelOnLastLifelineWidensCanvas() {
        guard case .sequence(let seq)? = MermaidParser.parse("""
        sequenceDiagram
            A->>B: ask
            B->>B: a fairly long self-message label
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(seq, measure: measure)
        let loop = layout.arrows[1]
        XCTAssertTrue(loop.isSelfMessage)
        // The label draws starting 8pt right of the loop; the canvas must
        // contain it, not clip it at the participant-derived width.
        let labelRight = loop.toX + 8 + measure(loop.text, 10.5).width
        XCTAssertGreaterThanOrEqual(layout.size.width, labelRight)
    }

    func testOffsetFlowchartEdgesRouteOrthogonally() {
        guard case .flowchart(let chart)? = MermaidParser.parse("""
        graph TD
            A --> B
            A --> C
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(chart, measure: measure)
        // Both fan-out edges are horizontally offset, so each must route as
        // an axis-aligned polyline, not a diagonal.
        for edge in layout.edges where abs(edge.start.x - edge.end.x) > 0.5 {
            XCTAssertEqual(edge.points.count, 4)
            for (a, b) in zip(edge.points, edge.points.dropFirst()) {
                XCTAssertTrue(abs(a.x - b.x) < 0.001 || abs(a.y - b.y) < 0.001,
                              "segment \(a)→\(b) is not axis-aligned")
            }
        }
        XCTAssertTrue(layout.edges.contains { $0.points.count == 4 })
    }

    func testCycleBackEdgeDoesNotPushStateDeeper() {
        guard case .state(let diagram)? = MermaidParser.parse("""
        stateDiagram-v2
            [*] --> Idle
            Idle --> Loading: open
            Loading --> Idle: retry
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(diagram, measure: measure)
        let idle = layout.nodes.first { $0.id == "Idle" }
        let loading = layout.nodes.first { $0.id == "Loading" }
        // The retry back-edge must not push Idle below Loading.
        XCTAssertNotNil(idle)
        XCTAssertNotNil(loading)
        XCTAssertLessThan(idle!.frame.minY, loading!.frame.minY)
    }

    func testStateDiagramParsesTerminalsLabelsAndEdges() {
        guard case .state(let diagram)? = MermaidParser.parse("""
        stateDiagram-v2
            direction LR
            [*] --> Idle
            Idle --> Loading: open
            Loading --> Ready
            Ready --> [*]
            state "Long name" as Loading
        """) else { return XCTFail("expected state diagram") }
        XCTAssertEqual(diagram.direction, .leftRight)
        XCTAssertEqual(diagram.nodes.first?.kind, .start)
        XCTAssertTrue(diagram.nodes.contains { $0.kind == .end })
        XCTAssertTrue(diagram.nodes.contains { $0.id == "Loading" && $0.label == "Long name" })
        XCTAssertEqual(diagram.edges.count, 4)
        XCTAssertEqual(diagram.edges[1].label, "open")
    }

    func testStateTerminalsGetFixedSizes() {
        guard case .state(let diagram)? = MermaidParser.parse("""
        stateDiagram
            [*] --> A
            A --> [*]
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(diagram, measure: measure)
        let start = layout.nodes.first { $0.kind == .start }
        let end = layout.nodes.first { $0.kind == .end }
        XCTAssertEqual(start?.frame.width, 14)
        XCTAssertEqual(end?.frame.width, 18)
    }

    func testCompositeStateNestsChildrenAndSpecialShapes() {
        guard case .state(let diagram)? = MermaidParser.parse("""
        stateDiagram-v2
            [*] --> Work
            state Work {
                [*] --> Fork
                state Fork <<fork>>
                Fork --> A
                Fork --> B
                state Join <<join>>
                A --> Join
                B --> Join
                Join --> [*]
            }
            Work --> [*]
        """) else { return XCTFail("parse failed") }

        // Work carries its own sub-diagram with fork/join shapes and its own
        // scoped terminals (distinct from the outer [*]).
        let work = diagram.nodes.first { $0.id == "Work" }
        guard case .composite(let inner)? = work?.kind else { return XCTFail("Work should be composite") }
        XCTAssertTrue(inner.nodes.contains { $0.id == "Fork" && $0.kind == .fork })
        XCTAssertTrue(inner.nodes.contains { $0.id == "Join" && $0.kind == .join })

        let layout = DiagramLayoutEngine.layout(diagram, measure: measure)
        XCTAssertEqual(layout.containers.count, 1)
        let container = layout.containers[0]
        XCTAssertEqual(container.label, "Work")
        // The fork bar is laid out inside the Work container.
        guard let fork = layout.nodes.first(where: { $0.kind == .fork }) else { return XCTFail("no fork") }
        XCTAssertTrue(container.frame.contains(CGPoint(x: fork.frame.midX, y: fork.frame.midY)))
    }

    func testClassDiagramParsesMembersAndRelations() {
        guard case .classDiagram(let diagram)? = MermaidParser.parse("""
        classDiagram
            class Animal {
                +String name
                +eat()
            }
            Animal <|-- Dog
            Cat --|> Animal
            Dog *-- Bone
            Dog --> Food : eats
            Animal : +int age
        """) else { return XCTFail("expected class diagram") }

        let animal = diagram.classes.first { $0.name == "Animal" }
        XCTAssertEqual(animal?.attributes, ["+String name", "+int age"])
        XCTAssertEqual(animal?.methods, ["+eat()"])

        // `Animal <|-- Dog` normalizes to Dog → Animal with the triangle
        // at Animal; `Cat --|> Animal` is already in that direction.
        XCTAssertEqual(diagram.relations[0].from, "Dog")
        XCTAssertEqual(diagram.relations[0].to, "Animal")
        XCTAssertEqual(diagram.relations[0].kind, .inheritance)
        XCTAssertEqual(diagram.relations[1].from, "Cat")
        XCTAssertEqual(diagram.relations[1].kind, .inheritance)
        // `Dog *-- Bone`: Dog is composed of Bone; diamond at Dog.
        XCTAssertEqual(diagram.relations[2].from, "Bone")
        XCTAssertEqual(diagram.relations[2].to, "Dog")
        XCTAssertEqual(diagram.relations[2].kind, .composition)
        XCTAssertEqual(diagram.relations[3].kind, .association)
        XCTAssertEqual(diagram.relations[3].label, "eats")
    }

    func testClassRelationStripsMultiplicityLabels() {
        guard case .classDiagram(let diagram)? = MermaidParser.parse("""
        classDiagram
            class Whole
            class Part
            Whole "1" *-- "many" Part : contains
        """) else { return XCTFail("expected class diagram") }
        // Endpoints resolve to the declared classes, not phantom names that
        // still carry the quoted multiplicities.
        XCTAssertEqual(diagram.classes.map(\.name).sorted(), ["Part", "Whole"])
        XCTAssertEqual(diagram.relations.count, 1)
        // `*--` normalizes so the diamond (marker end) is at the whole.
        XCTAssertEqual(diagram.relations[0].to, "Whole")
        XCTAssertEqual(diagram.relations[0].from, "Part")
        XCTAssertEqual(diagram.relations[0].kind, .composition)
        XCTAssertEqual(diagram.relations[0].label, "contains")
    }

    func testClassLayoutPutsParentAboveChild() {
        guard case .classDiagram(let diagram)? = MermaidParser.parse("""
        classDiagram
            Animal <|-- Dog
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(diagram, measure: measure)
        let animal = layout.boxes.first { $0.name == "Animal" }
        let dog = layout.boxes.first { $0.name == "Dog" }
        XCTAssertNotNil(animal)
        XCTAssertNotNil(dog)
        XCTAssertLessThan(animal!.frame.maxY, dog!.frame.minY)
        // Marker end of the edge is at the parent (Animal) border.
        XCTAssertEqual(layout.edges.first?.end.y ?? -1, animal!.frame.maxY, accuracy: 0.5)
    }

    func testClassEdgesRouteOrthogonallyWithFanOut() {
        guard case .classDiagram(let diagram)? = MermaidParser.parse("""
        classDiagram
            Animal <|-- Dog
            Animal <|-- Cat
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(diagram, measure: measure)
        XCTAssertEqual(layout.edges.count, 2)

        // Every segment is axis-aligned — orthogonal elbows, no diagonals.
        for edge in layout.edges {
            XCTAssertGreaterThanOrEqual(edge.points.count, 2)
            XCTAssertEqual(edge.points.first!.x, edge.start.x, accuracy: 0.01)
            XCTAssertEqual(edge.points.last!.x, edge.end.x, accuracy: 0.01)
            for i in 1..<edge.points.count {
                let a = edge.points[i - 1], b = edge.points[i]
                XCTAssertTrue(abs(a.x - b.x) < 0.5 || abs(a.y - b.y) < 0.5,
                              "segment \(a)->\(b) is diagonal")
            }
        }

        // Both inheritance edges land on Animal's bottom face, fanned out to
        // distinct attach points so the two lines never overlap.
        let ends = layout.edges.map(\.end)
        XCTAssertEqual(ends[0].y, ends[1].y, accuracy: 0.5)
        XCTAssertNotEqual(ends[0].x, ends[1].x)
    }

    func testERDiagramParsesCardinalitiesAndAttributes() {
        guard case .er(let diagram)? = MermaidParser.parse("""
        erDiagram
            CUSTOMER ||--o{ ORDER : places
            ORDER ||--|{ LINE_ITEM : contains
            CUSTOMER {
                string name
                string custNumber
            }
        """) else { return XCTFail("expected ER diagram") }

        XCTAssertEqual(diagram.entities.map(\.name), ["CUSTOMER", "ORDER", "LINE_ITEM"])
        let customer = diagram.entities[0]
        XCTAssertEqual(customer.attributes.count, 2)
        XCTAssertEqual(customer.attributes[0].type, "string")
        XCTAssertEqual(customer.attributes[0].name, "name")

        XCTAssertEqual(diagram.relations[0].fromCard, .one)
        XCTAssertEqual(diagram.relations[0].toCard, .zeroOrMore)
        XCTAssertEqual(diagram.relations[0].label, "places")
        XCTAssertTrue(diagram.relations[0].identifying)
        XCTAssertEqual(diagram.relations[1].toCard, .oneOrMore)
    }

    func testERLayoutProducesBoxesAndEdges() {
        guard case .er(let diagram)? = MermaidParser.parse("""
        erDiagram
            A ||--o{ B : has
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(diagram, measure: measure)
        XCTAssertEqual(layout.boxes.count, 2)
        XCTAssertEqual(layout.edges.count, 1)
        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertGreaterThan(layout.size.height, 0)
    }

    func testPieAnglesSumToFullCircle() {
        guard case .pie(let pie)? = MermaidParser.parse("pie\n \"A\" : 1\n \"B\" : 3") else {
            return XCTFail("parse failed")
        }
        let layout = DiagramLayoutEngine.layout(pie, measure: measure)
        XCTAssertEqual(layout.slices.count, 2)
        XCTAssertEqual(layout.slices[0].fraction, 0.25, accuracy: 0.001)
        XCTAssertEqual(layout.slices[1].fraction, 0.75, accuracy: 0.001)
        let sweep = layout.slices.last!.endAngle - layout.slices.first!.startAngle
        XCTAssertEqual(sweep, 2 * Double.pi, accuracy: 0.001)
    }

    // MARK: Brandes–Köpf coordinate assignment

    /// A straight chain A→B→C (one node per layer) must land on a single
    /// vertical line — every node shares one x.
    func testBrandesKoepfStraightChainIsColinear() {
        let layers = [["A"], ["B"], ["C"]]
        let segments = [("A", "B"), ("B", "C")]
        let breadth: [String: CGFloat] = ["A": 40, "B": 40, "C": 40]
        let x = DiagramLayoutEngine.brandesKoepfX(
            layers: layers, segments: segments, breadth: breadth, dummies: [], minGap: 20)
        XCTAssertEqual(x["A"]!, x["B"]!, accuracy: 0.001)
        XCTAssertEqual(x["B"]!, x["C"]!, accuracy: 0.001)
    }

    /// Two siblings in the lower layer under one parent keep the minimum gap
    /// (breadth/2 + breadth/2 + minGap) and stay in order.
    func testBrandesKoepfSiblingsRespectMinimumGap() {
        let layers = [["P"], ["L", "R"]]
        let segments = [("P", "L"), ("P", "R")]
        let breadth: [String: CGFloat] = ["P": 40, "L": 40, "R": 40]
        let x = DiagramLayoutEngine.brandesKoepfX(
            layers: layers, segments: segments, breadth: breadth, dummies: [], minGap: 20)
        XCTAssertLessThan(x["L"]!, x["R"]!)                       // order preserved
        XCTAssertGreaterThanOrEqual(x["R"]! - x["L"]!, 60 - 0.01) // 20+20 + gap 20
    }

    /// A long edge routed through a two-dummy channel has a genuine inner
    /// (dummy→dummy) segment, which type-1 conflict marking forces straight:
    /// the two dummies share one x even when a parallel real path competes for
    /// space beside them.
    func testBrandesKoepfInnerSegmentStaysStraight() {
        // A→C spans layers 0→3 via dummies D1, D2. A parallel real path
        // A→B→E→C runs alongside, so the dummy channel must hold its column.
        let layers = [["A"], ["D1", "B"], ["D2", "E"], ["C"]]
        let segments = [
            ("A", "D1"), ("D1", "D2"), ("D2", "C"),   // long edge's dummy chain
            ("A", "B"), ("B", "E"), ("E", "C"),        // parallel real path
        ]
        let breadth: [String: CGFloat] = ["A": 40, "B": 40, "C": 40, "E": 40, "D1": 16, "D2": 16]
        let x = DiagramLayoutEngine.brandesKoepfX(
            layers: layers, segments: segments, breadth: breadth, dummies: ["D1", "D2"], minGap: 20)
        // The inner segment D1→D2 is dummy→dummy: BK keeps it vertical.
        XCTAssertEqual(x["D1"]!, x["D2"]!, accuracy: 0.5)
        // And the two layer-order pairs never overlap or swap.
        XCTAssertLessThan(x["D1"]!, x["B"]!)
        XCTAssertLessThan(x["D2"]!, x["E"]!)
    }

    func testTimelineLayout() {
        guard case .timeline(let timeline)? = MermaidParser.parse("""
        timeline
            title History
            2002 : LinkedIn
            2004 : Facebook : Google
            section Modern
                2007 : iPhone
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(timeline, measure: measure)

        // Non-degenerate canvas and one laid-out period per source period.
        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertGreaterThan(layout.size.height, 0)
        XCTAssertEqual(layout.periods.count, 3)

        // Periods flow top-to-bottom: each dot is below the previous.
        XCTAssertLessThan(layout.periods[0].dot.y, layout.periods[1].dot.y)
        XCTAssertLessThan(layout.periods[1].dot.y, layout.periods[2].dot.y)

        // All dots share the spine x, which the spine spans vertically.
        for period in layout.periods {
            XCTAssertEqual(period.dot.x, layout.spineX, accuracy: 0.5)
        }
        XCTAssertLessThanOrEqual(layout.spineTop, layout.periods.first!.dot.y)
        XCTAssertGreaterThanOrEqual(layout.spineBottom, layout.periods.last!.dot.y)

        // The two events on "2004" stack (distinct, increasing y) to the right
        // of the spine, and never overlap.
        let stacked = layout.periods[1].events
        XCTAssertEqual(stacked.count, 2)
        XCTAssertGreaterThan(stacked[0].frame.minX, layout.spineX)
        XCTAssertLessThanOrEqual(stacked[0].frame.maxY, stacked[1].frame.minY)

        // The "Modern" section produces exactly one tint band.
        XCTAssertEqual(layout.sections.count, 1)
        XCTAssertEqual(layout.sections.first?.name, "Modern")
    }

    func testMindmapLayout() {
        guard case .mindmap(let mindmap)? = MermaidParser.parse("""
        mindmap
          root((Root))
            A
              A1
              A2
            B
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(mindmap, measure: measure)

        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertGreaterThan(layout.size.height, 0)
        // 5 nodes: root, A, A1, A2, B.
        XCTAssertEqual(layout.nodes.count, 5)
        // 4 edges (every non-root node has one parent link).
        XCTAssertEqual(layout.edges.count, 4)

        let root = layout.nodes[0]
        XCTAssertEqual(root.depth, 0)
        // Depth increases strictly left-to-right: each child column is right of
        // its parent's, so a child never overlaps its parent.
        let a = layout.nodes.first { $0.label == "A" }!
        let a1 = layout.nodes.first { $0.label == "A1" }!
        XCTAssertGreaterThan(a.frame.minX, root.frame.maxX)
        XCTAssertGreaterThan(a1.frame.minX, a.frame.maxX)

        // A centers vertically on its children A1 and A2.
        let a2 = layout.nodes.first { $0.label == "A2" }!
        XCTAssertEqual(a.frame.midY, (a1.frame.midY + a2.frame.midY) / 2, accuracy: 0.5)

        // Top-level branches A and B carry distinct tints; A1 inherits A's.
        let b = layout.nodes.first { $0.label == "B" }!
        XCTAssertNotEqual(a.colorIndex, b.colorIndex)
        XCTAssertEqual(a1.colorIndex, a.colorIndex)
    }

    func testJourneyLayout() {
        guard case .journey(let journey)? = MermaidParser.parse("""
        journey
            title Day
            section Morning
              Wake: 3: Me
              Coffee: 5: Me
            section Work
              Standup: 2: Team
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(journey, measure: measure)

        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertGreaterThan(layout.size.height, 0)
        XCTAssertEqual(layout.tasks.count, 3)
        // Rows flow top-to-bottom.
        XCTAssertLessThan(layout.tasks[0].scoreCenter.y, layout.tasks[1].scoreCenter.y)
        // Score badge sits left of its label.
        XCTAssertLessThan(layout.tasks[0].scoreCenter.x, layout.tasks[0].labelPoint.x)
        // Two sections → two tint bands.
        XCTAssertEqual(layout.sections.count, 2)
        XCTAssertEqual(Set(layout.sections.map(\.name)), ["Morning", "Work"])
    }

    func testQuadrantLayout() {
        guard case .quadrant(let chart)? = MermaidParser.parse("""
        quadrantChart
            x-axis Low --> High
            y-axis Low --> High
            "TopRight": [0.9, 0.9]
            "BottomLeft": [0.1, 0.1]
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(chart, measure: measure)

        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertGreaterThan(layout.size.height, 0)
        XCTAssertEqual(layout.quadrantRects.count, 4)
        XCTAssertEqual(layout.points.count, 2)

        // y flips: a point at y=0.9 sits near the top (small screen-y) and a
        // point at x=0.9 sits toward the right.
        let topRight = layout.points.first { $0.label == "TopRight" }!
        let bottomLeft = layout.points.first { $0.label == "BottomLeft" }!
        XCTAssertLessThan(topRight.position.y, bottomLeft.position.y)      // higher = smaller y
        XCTAssertGreaterThan(topRight.position.x, bottomLeft.position.x)
        // Every point lands inside the plot.
        for point in layout.points {
            XCTAssertTrue(layout.plotRect.insetBy(dx: -0.5, dy: -0.5).contains(point.position))
        }
    }

    func testPacketLayoutWrapsAcrossRows() {
        guard case .packet(let packet)? = MermaidParser.parse("""
        packet-beta
            0-3: "A"
            30-33: "Wrap"
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(packet, measure: measure)

        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertGreaterThan(layout.size.height, 0)
        // "Wrap" (bits 30–33) crosses the 32-bit boundary → two segments.
        let wrapSegments = layout.segments.filter { $0.label == "Wrap" }
        XCTAssertEqual(wrapSegments.count, 2)
        XCTAssertEqual(wrapSegments[0].startBit, 30)
        XCTAssertEqual(wrapSegments[0].endBit, 31)
        XCTAssertEqual(wrapSegments[1].startBit, 32)
        XCTAssertEqual(wrapSegments[1].endBit, 33)
        // The wrapped segment sits on the next row (greater y).
        XCTAssertGreaterThan(wrapSegments[1].frame.minY, wrapSegments[0].frame.minY)
    }

    func testPacketNarrowFieldLabelsGoVertical() {
        guard case .packet(let packet)? = MermaidParser.parse("""
        packet-beta
            0-15: "Wide Field"
            16: "SYN"
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(packet, measure: measure)
        let wide = layout.segments.first { $0.label == "Wide Field" }!
        let flag = layout.segments.first { $0.label == "SYN" }!
        // A 16-bit field fits its label horizontally; a single-bit field rotates.
        XCTAssertEqual(wide.labelMode, .horizontal)
        XCTAssertEqual(flag.labelMode, .vertical)
    }

    func testXYChartLayout() {
        guard case .xychart(let chart)? = MermaidParser.parse("""
        xychart-beta
            x-axis ["A", "B", "C"]
            y-axis 0 --> 100
            bar [20, 60, 100]
            line [10, 50, 90]
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(chart, measure: measure)

        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertEqual(layout.bars.count, 3)
        XCTAssertEqual(layout.lines.count, 1)
        XCTAssertEqual(layout.lines[0].points.count, 3)
        XCTAssertEqual(layout.xLabels.map(\.text), ["A", "B", "C"])
        // Taller value → taller bar (bar C at 100 > bar A at 20).
        XCTAssertGreaterThan(layout.bars[2].frame.height, layout.bars[0].frame.height)
        // Higher value plots higher on screen (smaller y): line point C above A.
        XCTAssertLessThan(layout.lines[0].points[2].y, layout.lines[0].points[0].y)
        // Every bar sits within the plot.
        for bar in layout.bars {
            XCTAssertGreaterThanOrEqual(bar.frame.minY, layout.plotRect.minY - 0.5)
            XCTAssertLessThanOrEqual(bar.frame.maxY, layout.plotRect.maxY + 0.5)
        }
    }

    func testKanbanLayout() {
        guard case .kanban(let board)? = MermaidParser.parse("""
        kanban
            a[To Do]
                c1[First task with a fairly long title that should wrap]@{ ticket: T-1 }
            b[Done]
                c2[Short]
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(board, measure: measure)

        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertEqual(layout.columns.count, 2)
        XCTAssertEqual(layout.cards.count, 2)
        // Columns are laid out left-to-right, non-overlapping.
        XCTAssertLessThan(layout.columns[0].headerFrame.maxX, layout.columns[1].headerFrame.minX)
        // The long card wraps to multiple lines; the short one is single-line.
        let longCard = layout.cards.first { $0.ticket == "T-1" }!
        XCTAssertGreaterThan(longCard.lines.count, 1)
        // Its card is taller because it wraps.
        let shortCard = layout.cards.first { $0.ticket == nil }!
        XCTAssertGreaterThan(longCard.frame.height, shortCard.frame.height)
    }

    func testRadarLayout() {
        guard case .radar(let radar)? = MermaidParser.parse("""
        radar-beta
            axis A, B, C, D
            curve x["X"]{A: 100, B: 0, C: 100, D: 0}
            max 100
            ticks 5
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(radar, measure: measure)

        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertEqual(layout.spokes.count, 4)
        XCTAssertEqual(layout.rings.count, 5)
        XCTAssertEqual(layout.curves.count, 1)
        XCTAssertEqual(layout.curves[0].points.count, 4)
        XCTAssertEqual(layout.legend.count, 1)
        // Axis A is at the top → its full-value vertex sits above the center.
        XCTAssertLessThan(layout.curves[0].points[0].y, layout.center.y)
        // Axis B scores 0 → its vertex sits at the center.
        XCTAssertEqual(layout.curves[0].points[1].x, layout.center.x, accuracy: 0.5)
        XCTAssertEqual(layout.curves[0].points[1].y, layout.center.y, accuracy: 0.5)
    }

    func testTreemapLayout() {
        guard case .treemap(let treemap)? = MermaidParser.parse("""
        treemap-beta
            "Root"
                "Big": 80
                "Small": 20
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(treemap, measure: measure)

        XCTAssertGreaterThan(layout.size.width, 0)
        let leaves = layout.cells.filter(\.isLeaf)
        XCTAssertEqual(leaves.count, 2)
        // Area is proportional to value: "Big" (80) covers ~4× "Small" (20).
        let big = leaves.first { $0.label == "Big" }!
        let small = leaves.first { $0.label == "Small" }!
        let ratio = (big.frame.width * big.frame.height) / (small.frame.width * small.frame.height)
        XCTAssertEqual(ratio, 4, accuracy: 0.3)
        // Cells don't overlap (Big and Small are disjoint).
        XCTAssertFalse(big.frame.insetBy(dx: 1, dy: 1).intersects(small.frame.insetBy(dx: 1, dy: 1)))
    }

    func testGitGraphLayout() {
        guard case .gitGraph(let graph)? = MermaidParser.parse("""
        gitGraph
            commit id: "a"
            branch feature
            checkout feature
            commit id: "b"
            checkout main
            merge feature
        """) else { return XCTFail("parse failed") }
        let layout = DiagramLayoutEngine.layout(graph, measure: measure)

        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertEqual(layout.commits.count, 3)
        XCTAssertEqual(layout.laneLabels.map(\.name), ["main", "feature"])
        // Commits advance left-to-right in history order.
        XCTAssertLessThan(layout.commits[0].center.x, layout.commits[1].center.x)
        XCTAssertLessThan(layout.commits[1].center.x, layout.commits[2].center.x)
        // "feature" (lane 1) sits below "main" (lane 0).
        let featureCommit = layout.commits[1]
        let mainCommit = layout.commits[0]
        XCTAssertGreaterThan(featureCommit.center.y, mainCommit.center.y)
        // The merge commit is back on main's lane, and has two incoming edges.
        XCTAssertEqual(layout.commits[2].center.y, mainCommit.center.y, accuracy: 0.5)
        let mergeEdges = layout.edges.filter { abs($0.to.x - layout.commits[2].center.x) < 0.5 }
        XCTAssertEqual(mergeEdges.count, 2)
    }

    /// #138: an unquoted leaf's value is the LAST `: <number>` and everything
    /// before it is the label, so `API: v2: 42` keeps "API: v2" — never cut at
    /// the first colon. mermaid.js's treemap grammar takes only quoted labels
    /// and rejects these outright, so drawing them is the degrade-don't-break
    /// path; this locks the rule that a first-colon split would silently undo.
    func testTreemapUnquotedLeafKeepsEverythingBeforeTheLastValue() {
        guard case .treemap(let treemap)? = MermaidParser.parse("""
        treemap-beta
            "Root"
                API: 42
                API: v2: 42
                Reporting: 2024: 42
                Notes: 2 items: 3
                Styled: v2: 42:::hot
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(treemap.root.children.map(\.label),
                       ["API", "API: v2", "Reporting: 2024", "Notes: 2 items", "Styled: v2"])
        XCTAssertEqual(treemap.root.children.map(\.value), [42, 42, 42, 3, 42])
        XCTAssertEqual(treemap.root.value, 171)
    }

    /// A `:::` INSIDE a quoted label is label text, not a class binding:
    /// `"A:::B": 5` is a leaf named "A:::B" worth 5 (mermaid, which only takes
    /// quoted labels here, keeps it whole). Stripping at the first `:::` cut
    /// both the text and the leaf's value off.
    func testTreemapQuotedLabelKeepsItsOwnColons() {
        guard case .treemap(let treemap)? = MermaidParser.parse("""
        treemap-beta
            "Root"
                "A:::B": 5
                "C:::D"
                    "Leaf:::Two": 7
                "E": 3:::hot
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(treemap.root.children.map(\.label), ["A:::B", "C:::D", "E"])
        XCTAssertEqual(treemap.root.children[0].value, 5)
        XCTAssertEqual(treemap.root.children[1].children.map(\.label), ["Leaf:::Two"])
        XCTAssertEqual(treemap.root.children[2].value, 3, "a real :::class binding after a quoted label still strips")
    }

    func testTreemapUnterminatedQuoteDegradesToAnHonestReject() {
        // Malformed input (a leading quote that never closes): the whole
        // parse is refused with the generic "no usable content" error —
        // honest (nothing drawn, the error says why), pinned so it stays
        // that way rather than silently degrading to a wrong-value leaf.
        let src = """
        treemap-beta
            "Root"
                "A:::B: 5
        """
        XCTAssertNil(MermaidParser.parse(src))
        XCTAssertEqual(MermaidParser.diagnose(src).first?.severity, .error)
    }

    // MARK: A pie chart's negative slice

    /// mermaid rejects a pie with a negative slice value outright ("Negative
    /// values are not allowed in pie charts"). Degrading to the slices it can
    /// draw is allowed; losing one in silence isn't, so `diagnose` names the
    /// line (#135).
    func testPieNegativeSliceStillDrawsAndIsNoted() {
        let source = """
        pie showData
          "API" : 60
          "DB" : -20
          "Cache" : 40
        """
        guard case .pie(let pie)? = MermaidParser.parse(source) else { return XCTFail("expected a pie chart") }
        XCTAssertEqual(pie.slices.map(\.label), ["API", "Cache"])
        XCTAssertEqual(pie.slices.map(\.value), [60, 40])

        // The two slices mermaid would draw (had it accepted the chart) are
        // what the reader sees: they renormalize over 100.
        let layout = DiagramLayoutEngine.layout(pie, measure: measure)
        XCTAssertEqual(layout.slices.map(\.label), ["API", "Cache"])
        XCTAssertEqual(layout.slices[0].fraction, 0.6, accuracy: 0.001)

        let notes = MermaidParser.diagnose(source)
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.severity, .note)
        XCTAssertEqual(notes.first?.line, 3, "the note names the row the value was written on")
        XCTAssertTrue(notes.first?.message.contains("-20") == true)
    }

    /// The note's line is the source line, so a `title` line above the slices
    /// (which the parser reads as the title) doesn't shift it.
    func testPieNegativeSliceNoteKeepsItsSourceLine() {
        let source = """
        pie
          title Pets
          "Dogs" : 40
          "Fish" : -3
        """
        guard case .pie(let pie)? = MermaidParser.parse(source) else { return XCTFail("expected a pie chart") }
        XCTAssertEqual(pie.title, "Pets")
        XCTAssertEqual(pie.slices.map(\.label), ["Dogs"])
        XCTAssertEqual(MermaidParser.diagnose(source).first?.line, 4)
    }

    /// Nothing but negative slices is mermaid's rejection too, so the chart is
    /// refused — with an error, not a chart drawn empty.
    func testPieWithOnlyNegativeSlicesIsRefused() {
        let source = "pie\n  \"A\" : -5"
        XCTAssertNil(MermaidParser.parse(source))
        XCTAssertEqual(MermaidParser.diagnose(source).first?.severity, .error)
    }

    // MARK: Quadrant charts at the origin

    /// mermaid's point values are `/^(?:(1)|(0(.\d+)?))/` — `0` is one of them —
    /// and its scale maps the domain 0…1 with no clamp, so a point at the
    /// origin lands on the plot's bottom-left corner, where the axes cross
    /// (#139).
    func testQuadrantOriginPointLandsOnTheAxisCrossing() {
        guard case .quadrant(let chart)? = MermaidParser.parse("""
        quadrantChart
          x-axis Low --> High
          y-axis Low --> High
          "Mid": [0.5, 0.5]
          "Origin": [0, 0]
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(chart.points.map(\.label), ["Mid", "Origin"])
        XCTAssertEqual(chart.points[1].x, 0)
        XCTAssertEqual(chart.points[1].y, 0)

        let layout = DiagramLayoutEngine.layout(chart, measure: measure)
        let origin = layout.points.first { $0.label == "Origin" }!
        XCTAssertEqual(origin.position.x, layout.plotRect.minX, accuracy: 0.001, "x = 0 is the left edge")
        XCTAssertEqual(origin.position.y, layout.plotRect.maxY, accuracy: 0.001, "y = 0 is the bottom edge")
        // 0.5, 0.5 is the middle: the crossing of the two quadrant lines.
        let mid = layout.points.first { $0.label == "Mid" }!
        XCTAssertEqual(mid.position.x, layout.plotRect.midX, accuracy: 0.001)
        XCTAssertEqual(mid.position.y, layout.plotRect.midY, accuracy: 0.001)
    }

    /// mermaid's grammar accepts a `quadrantChart` with nothing plotted — the
    /// header alone, or axes and quadrant names and no points — and renders
    /// the empty grid: four quarters with their names and axis-end labels, and
    /// no dots. MermaidKit refused the chart outright, which sent the host to
    /// the source (#139).
    func testQuadrantWithNoPointsDrawsTheEmptyGrid() {
        let source = """
        quadrantChart
          x-axis Low --> High
          y-axis Low --> High
          quadrant-1 Grow
          quadrant-3 Cut
        """
        guard case .quadrant(let chart)? = MermaidParser.parse(source) else {
            return XCTFail("an empty grid should parse")
        }
        XCTAssertEqual(chart.points, [])
        XCTAssertEqual(chart.quadrants[0], "Grow")
        // mermaid draws it without a word, and so does `diagnose`.
        XCTAssertEqual(MermaidParser.diagnose(source), [])

        let layout = DiagramLayoutEngine.layout(chart, measure: measure)
        XCTAssertTrue(layout.points.isEmpty)
        XCTAssertEqual(layout.quadrantRects.count, 4)
        XCTAssertEqual(layout.quadrantLabels.map(\.text), ["Grow", "Cut"])
        XCTAssertEqual(layout.xAxisLabels.map(\.text), ["Low", "High"])
        XCTAssertEqual(layout.yAxisLabels.map(\.text), ["Low", "High"])
        XCTAssertGreaterThan(layout.size.width, 0)
        XCTAssertGreaterThan(layout.size.height, 0)

        // The header alone is a chart in mermaid too: the bare grid.
        guard case .quadrant(let bare)? = MermaidParser.parse("quadrantChart") else {
            return XCTFail("a bare header should parse")
        }
        XCTAssertEqual(bare.points, [])
        XCTAssertEqual(DiagramLayoutEngine.layout(bare, measure: measure).quadrantRects.count, 4)
    }

    // MARK: #136 — a sankey zero-value row is kept

    /// #136: mermaid.js keeps a zero-value row — both of its nodes, plus a
    /// link whose value is 0 (checked with tools/mermaid-oracle against
    /// mermaid 12.2.0: `API,Queue,0` yields nodes API and Queue and a link of
    /// value 0). MermaidKit dropped the row and its nodes silently.
    func testSankeyZeroValueRowKeepsItsNodes() {
        guard case .sankey(let sankey)? = MermaidParser.parse("""
        sankey-beta
        API,Queue,0
        Queue,DB,40
        """) else { return XCTFail("a zero-value row killed the parse") }
        XCTAssertEqual(sankey.nodes, ["API", "Queue", "DB"])
        XCTAssertEqual(sankey.links.map(\.value), [0, 40])
        XCTAssertEqual(sankey.links.map(\.source), ["API", "Queue"])
    }

    /// The kept row is drawn as a zero-width ribbon between two real bars: the
    /// band's top and bottom edges coincide, and its source stays in the column
    /// left of the node it flows into (a written link makes it no sink) with a
    /// visible bar of its own.
    func testSankeyZeroValueLinkDrawsZeroWidthRibbon() {
        guard case .sankey(let sankey)? = MermaidParser.parse("sankey-beta\nAPI,Queue,0\nQueue,DB,40") else {
            return XCTFail("parse failed")
        }
        let layout = DiagramLayoutEngine.layout(sankey, measure: measure)
        XCTAssertEqual(layout.nodes.map(\.label), ["API", "Queue", "DB"])
        XCTAssertEqual(layout.links.count, 2)
        let zero = layout.links[0]
        XCTAssertEqual(zero.sourceTop.y, zero.sourceBottom.y, accuracy: 0.001,
                       "a zero-value ribbon has no thickness at the source")
        XCTAssertEqual(zero.targetTop.y, zero.targetBottom.y, accuracy: 0.001,
                       "a zero-value ribbon has no thickness at the target")
        XCTAssertLessThan(zero.sourceTop.x, zero.targetTop.x,
                          "the ribbon still runs left-to-right into its target")
        for node in layout.nodes {
            XCTAssertGreaterThan(node.rect.height, 0, "every kept node keeps a bar")
        }
    }

    /// A chart of nothing but zero-value rows is still a chart: the rows, their
    /// nodes and their (zero-width) links all survive.
    func testSankeyAllZeroValueRowsStillDraw() {
        guard case .sankey(let sankey)? = MermaidParser.parse("sankey-beta\nA,B,0\nB,C,0") else {
            return XCTFail("all-zero rows killed the parse")
        }
        XCTAssertEqual(sankey.nodes, ["A", "B", "C"])
        XCTAssertEqual(sankey.links.map(\.value), [0, 0])
        let layout = DiagramLayoutEngine.layout(sankey, measure: measure)
        XCTAssertEqual(layout.nodes.count, 3)
        XCTAssertEqual(layout.links.count, 2)
    }

    // MARK: #137 — radar reads multiple statements per line

    /// #137: mermaid's radar grammar reads the body as a stream of statements,
    /// not one per line, so `curve a{…} curve b{…}` on one line is TWO curves
    /// (checked with tools/mermaid-oracle against mermaid 12.2.0, which returns
    /// both). MermaidKit kept the first and dropped the rest.
    func testRadarMultipleCurvesOnOneLine() {
        guard case .radar(let radar)? = MermaidParser.parse("""
        radar-beta
        axis a, b, c
        curve x{1, 2, 3} curve y{4, 5, 6}
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(radar.curves.map(\.label), ["x", "y"])
        XCTAssertEqual(radar.curves.map(\.values), [[1, 2, 3], [4, 5, 6]])
    }

    /// The same on one line, keyed entries and labelled curves — and flush
    /// against each other, with no space between the brace and `curve`.
    func testRadarMultipleKeyedCurvesOnOneLine() {
        guard case .radar(let radar)? = MermaidParser.parse("""
        radar-beta
        axis a, b
        curve x["X"]{a: 1, b: 2}curve y["Y"]{a: 3, b: 4}
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(radar.curves.map(\.label), ["X", "Y"])
        XCTAssertEqual(radar.curves.map(\.values), [[1, 2], [3, 4]])
    }

    /// Any mixture of statements may share a line: mermaid reads
    /// `axis … curve … curve … max …` on one line as four statements.
    func testRadarMixedStatementsOnOneLine() {
        guard case .radar(let radar)? = MermaidParser.parse("""
        radar-beta
        axis a, b curve x{1, 2} curve y{3, 4} max 50
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(radar.axes.map(\.key), ["a", "b"])
        XCTAssertEqual(radar.curves.map(\.values), [[1, 2], [3, 4]])
        XCTAssertEqual(radar.maxValue, 50)
    }

    /// `title` is the one line-scoped statement: its text runs to the end of
    /// its line, so the words after it are title text, not an `axis` statement
    /// (mermaid titles this chart "T axis a, b" and declares no axis there).
    func testRadarTitleRunsToTheEndOfItsLine() {
        guard case .radar(let radar)? = MermaidParser.parse("""
        radar-beta
        title T axis a, b
        axis a, b
        curve x{1, 2}
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(radar.title, "T axis a, b")
        XCTAssertEqual(radar.axes.map(\.key), ["a", "b"])
        XCTAssertEqual(radar.curves.count, 1)
    }

    /// A statement may also span lines, since a newline is only a separator.
    func testRadarCurveSpansLines() {
        guard case .radar(let radar)? = MermaidParser.parse("""
        radar-beta
        axis a, b, c
        curve x{
          1, 2, 3
        }
        curve y{4, 5, 6}
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(radar.curves.map(\.values), [[1, 2, 3], [4, 5, 6]])
    }

    func testRadarUnbalancedQuoteDoesNotSwallowTheRest() {
        // Malformed input (an unclosed quote in a title): the statement ends
        // at its line instead of swallowing every following line's axes and
        // curves.
        guard case .radar(let radar)? = MermaidParser.parse("""
        radar-beta
        axis a, b, c
        title My "chart
        curve x{1, 2, 3}
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(radar.curves.count, 1)
        XCTAssertEqual(radar.axes.count, 3)
    }

    func testRadarKeywordAfterTopLevelCommaStartsANewStatement() {
        guard case .radar(let radar)? = MermaidParser.parse("""
        radar-beta
        axis a, axis b
        curve x{1, 2},curve y{3, 4}
        """) else { return XCTFail("parse failed") }
        XCTAssertEqual(radar.axes.map(\.label), ["a", "b"])
        XCTAssertEqual(radar.curves.map(\.values), [[1, 2], [3, 4]])
    }

    // MARK: #140 — CRLF sources parse like LF sources

    /// Windows line endings parse identically: `parseBody` splits on `\n`
    /// and trims `.whitespaces` (which excludes CR), so without normalization
    /// every line kept a trailing `\r` — headers stopped dispatching and
    /// `Double("5\r")` was nil (#140).
    func testCRLFSourceParsesLikeLF() {
        let lf = "flowchart LR\n  A --> B\n"
        let crlf = "flowchart LR\r\n  A --> B\r\n"
        guard case .flowchart(let lfChart)? = MermaidParser.parse(lf),
              case .flowchart(let crlfChart)? = MermaidParser.parse(crlf) else {
            return XCTFail("both line endings should parse")
        }
        XCTAssertEqual(lfChart.nodes.count, crlfChart.nodes.count)
        XCTAssertEqual(lfChart.edges.count, crlfChart.edges.count)

        // The value-losing forms: a trailing CR defeated the value parse.
        let pieLF = "pie\n  \"A\": 5\n"
        let pieCRLF = "pie\r\n  \"A\": 5\r\n"
        guard case .pie(let p)? = MermaidParser.parse(pieCRLF) else {
            return XCTFail("CRLF pie should parse")
        }
        XCTAssertEqual(p.slices.first?.value, 5)
        guard case .pie(let lfPie)? = MermaidParser.parse(pieLF) else {
            return XCTFail("LF pie should parse")
        }
        XCTAssertEqual(p.slices.map(\.label), lfPie.slices.map(\.label))
        XCTAssertEqual(p.slices.map(\.value), lfPie.slices.map(\.value))

        // Lone CR (classic Mac) normalizes too.
        let cr = "pie\r  \"A\": 5\r"
        XCTAssertNotNil(MermaidParser.parse(cr))

        // The diagnose path sees the same normalization.
        XCTAssertEqual(MermaidParser.diagnose(crlf), [])
    }
}
