// Issue #154: the streaming preview recipe is documented (README + the
// `StreamingPreviews` DocC article) and compiled (`Sources/preview-recipe`).
// This suite holds the recipe's host-side rules to the real APIs, so the prose
// cannot drift from what the package does: a prefix snapshot draws, an
// `.unsafe` snapshot keeps the frame on screen, a completion whose ticket a
// newer snapshot superseded never paints, and the stream-end analysis reports
// the diagnostics of the exact full input even while an older frame is visible.
#if canImport(AppKit) || canImport(UIKit) || canImport(SilicaCairo)
import XCTest
@testable import MermaidRender
import MermaidLayout

final class StreamingPreviewRecipeTests: XCTestCase {
    private let theme = DiagramTheme(prefersDark: false)

    /// A frame's size, as the recipe's canvas keeps it — the image itself never
    /// crosses the actor boundary, so nothing here needs `PlatformImage`.
    private struct FrameSize: Equatable, Sendable {
        let width: Double
        let height: Double
    }

    /// The host from the recipe, minus the printing: a source buffer, the frame
    /// on screen, and the ticket rule that decides what may replace it.
    private actor PreviewHost {
        struct Frame: Equatable, Sendable {
            let ticket: Int
            let caption: String?
            let size: FrameSize
        }

        private(set) var visible: Frame?
        private(set) var latestTicket = 0
        private(set) var supersededCompletions = 0

        func ask(_ text: String) -> (ticket: Int, analysis: PreviewAnalysis) {
            latestTicket += 1
            return (latestTicket, MermaidParser.analyzePreview(text))
        }

        @discardableResult
        func show(_ size: FrameSize, ticket: Int, caption: String?) -> Frame? {
            guard ticket == latestTicket else {
                supersededCompletions += 1
                return nil
            }
            let frame = Frame(ticket: ticket, caption: caption, size: size)
            visible = frame
            return frame
        }
    }

    private func size(of analysis: PreviewAnalysis) async throws -> FrameSize {
        let diagram = try XCTUnwrap(analysis.diagram)
        let rendered = await MermaidRenderer.renderImage(
            diagram: diagram, theme: theme, spacing: .regular, metadata: analysis.metadata)
        let image = try XCTUnwrap(rendered, "renderImage(diagram:) returned nil")
        return FrameSize(width: Double(image.size.width), height: Double(image.size.height))
    }

    /// Ask, render off-thread, and try to paint — the recipe's `snapshot`.
    @discardableResult
    private func snapshot(_ text: String, into host: PreviewHost) async throws
        -> (asked: (ticket: Int, analysis: PreviewAnalysis), frame: PreviewHost.Frame?) {
        let asked = await host.ask(text)
        guard asked.analysis.diagram != nil else { return (asked, nil) }
        let size = try await size(of: asked.analysis)
        let frame = await host.show(size, ticket: asked.ticket,
                                    caption: asked.analysis.metadata.title)
        return (asked, frame)
    }

    private func edges(_ analysis: PreviewAnalysis) -> [String] {
        guard case .flowchart(let flowchart) = analysis.diagram else { return [] }
        return flowchart.edges.map { "\($0.from)->\($0.to)" }
    }

    /// The epic's release-check stream: the destination arrives in a later
    /// chunk, so the snapshot in between is a `.prefix` that still draws.
    func testPrefixChunkDrawsAndTheNextChunkSettlesIt() async throws {
        let host = PreviewHost()
        var source = ""
        var drawn: [(verdict: PreviewAnalysis.Verdict, edges: [String])] = []
        for chunk in ["flowchart TD\n", "A --> B\n", "B -->", " C\n"] {
            source += chunk
            let result = try await snapshot(source, into: host)
            if result.frame != nil {
                drawn.append((result.asked.analysis.verdict, edges(result.asked.analysis)))
            }
        }
        // The header alone draws an empty chart; the completed edge draws; the
        // unfinished tail is withheld but everything before it still draws.
        XCTAssertEqual(drawn.map(\.verdict), [.complete, .complete, .prefix, .complete])
        XCTAssertEqual(drawn[1].edges, ["A->B"])
        XCTAssertEqual(drawn[2].edges, ["A->B"], "the withheld tail must not hide the prefix")
        XCTAssertEqual(drawn[3].edges, ["A->B", "B->C"])
        let visible = await host.visible
        XCTAssertEqual(visible?.ticket, 4, "the settled snapshot must be what is on screen")
    }

    /// `.unsafe` is not a reason to blank the canvas: nothing newer is safe, so
    /// the last good frame stays exactly as it was.
    func testUnsafeSnapshotKeepsTheFrameOnScreen() async throws {
        let host = PreviewHost()
        try await snapshot("flowchart TD\nA --> B\n", into: host)
        let before = await host.visible
        XCTAssertNotNil(before)

        let result = try await snapshot("flowchar TD\nA --> B\n", into: host)
        XCTAssertEqual(result.asked.analysis.verdict, .unsafe)
        XCTAssertNil(result.frame)
        let after = await host.visible
        XCTAssertEqual(after, before, "an unsafe snapshot must keep the previous frame")
    }

    /// A render whose ticket a newer ask superseded cannot paint, whichever of
    /// the two renders finishes first.
    func testACompletionForAnOlderTicketCannotPaint() async throws {
        let host = PreviewHost()
        let older = await host.ask("flowchart TD\nA --> B\n")
        let newer = await host.ask("flowchart TD\nA --> B\nB --> C\n")
        let olderSize = try await size(of: older.analysis)
        let newerSize = try await size(of: newer.analysis)

        let rejected = await host.show(olderSize, ticket: older.ticket, caption: nil)
        XCTAssertNil(rejected, "an older ticket must not replace newer text")
        let stillEmpty = await host.visible
        XCTAssertNil(stillEmpty)

        let painted = await host.show(newerSize, ticket: newer.ticket, caption: nil)
        XCTAssertEqual(painted?.ticket, newer.ticket)
        let dropped = await host.supersededCompletions
        XCTAssertEqual(dropped, 1)
    }

    /// The stream-end analysis describes the exact full input, at its own line
    /// numbers, even though an older image is what the host is still showing.
    func testStreamEndDiagnosticsDescribeTheExactFullInput() async throws {
        let host = PreviewHost()
        try await snapshot("flowchart TD\nA --> B\nB --> C\n", into: host)
        let onScreen = await host.visible
        let visible = try XCTUnwrap(onScreen)

        let settledText = "flowchart TD\nA --> B\nB --> C\n  @@@\n"
        let settled = MermaidParser.analyzePreview(settledText)
        XCTAssertEqual(settled.verdict, .complete, "the readable prefix still draws")
        XCTAssertEqual(settled.diagnostics.map(\.message),
                       MermaidParser.diagnose(settledText).map(\.message))
        XCTAssertEqual(settled.diagnostics.map(\.line), [4],
                       "the note keeps the author's line")
        let afterSettling = await host.visible
        XCTAssertEqual(afterSettling, visible,
                       "reporting diagnostics must not touch the frame on screen")
    }

    /// The second path: a caller that skips the preview parses once and renders
    /// the model it got, metadata and all.
    func testSkippingThePreviewRendersTheParsedModel() async throws {
        let source = """
        ---
        title: Release path
        ---
        flowchart LR
          Draft --> Review --> Ship
        """
        let parsed = try XCTUnwrap(MermaidParser.parseWithMetadata(source))
        XCTAssertEqual(parsed.metadata.title, "Release path")

        let rendered = await MermaidRenderer.renderImage(
            diagram: parsed.diagram, theme: theme, spacing: .regular,
            metadata: parsed.metadata)
        let fromModel = try XCTUnwrap(rendered)
        let fromSource = try XCTUnwrap(MermaidRenderer.image(source: source, theme: theme))
        XCTAssertEqual(fromModel.size, fromSource.size,
                       "the model path must draw the same caption band and boxes")
        #if os(macOS) || canImport(SilicaCairo)
        XCTAssertNotNil(fromModel.accessibilityDescription)
        #endif
    }
}
#endif
