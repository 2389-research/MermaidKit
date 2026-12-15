// Issue #150: render an ALREADY PARSED diagram asynchronously, and let a host
// carry the front-matter/accessibility metadata it already extracted alongside
// it — no source reconstruction, no new analysis type, source-based APIs
// unchanged. Every check compares against the corresponding existing path.
#if canImport(AppKit) || canImport(UIKit) || canImport(SilicaCairo)
import XCTest
@testable import MermaidRender
import MermaidLayout

final class ParsedDiagramRenderTests: XCTestCase {
    private let theme = DiagramTheme(prefersDark: false)
    private let flowchartSource = "flowchart TD\n  A[Start] --> B[End]"

    private func parsed(_ source: String) throws -> (diagram: MermaidDiagram, metadata: DiagramMetadata) {
        try XCTUnwrap(MermaidParser.parseWithMetadata(source), "\(source) should parse")
    }

    /// Image bytes, for the "theme actually changed the pixels" checks.
    private func imageBytes(_ image: PlatformImage) -> Data? {
        #if os(macOS)
        return image.tiffRepresentation
        #else
        return image.pngData()
        #endif
    }

    /// The narration an image carries: NSImage's `accessibilityDescription`
    /// (and the Silica image's twin) on the desktop backends, UIKit's
    /// main-actor `accessibilityLabel` on iOS/Catalyst — where a synchronous
    /// test method runs on the main thread and so sees what the renderer set.
    private func narration(of image: PlatformImage) -> String? {
        #if os(macOS) || canImport(SilicaCairo)
        return image.accessibilityDescription
        #else
        return MainActor.assumeIsolated { image.accessibilityLabel }
        #endif
    }

    /// A model renders off the calling thread at exactly the size the sync
    /// diagram path and the async/sync source paths produce.
    func testAsyncDiagramMatchesSyncAndSourcePaths() async throws {
        let (diagram, metadata) = try parsed(flowchartSource)
        let fromSource = try XCTUnwrap(MermaidRenderer.image(source: flowchartSource, theme: theme))
        let sync = try XCTUnwrap(
            MermaidRenderer.image(diagram: diagram, theme: theme, metadata: metadata))
        XCTAssertEqual(sync.size, fromSource.size, "diagram path must match the source path")
        let rendered = await MermaidRenderer.renderImage(
            diagram: diagram, theme: theme, metadata: metadata)
        let async = try XCTUnwrap(rendered, "async diagram render returned nil")
        XCTAssertEqual(async.size, sync.size, "async diagram render must match the sync one")
        XCTAssertGreaterThan(async.size.width, 0)
        XCTAssertGreaterThan(async.size.height, 0)
    }

    /// Theme and spacing reach the diagram path, like they do the source path.
    func testParsedDiagramHonorsThemeAndSpacing() throws {
        let diagram = try XCTUnwrap(MermaidParser.parse(flowchartSource))
        let regular = try XCTUnwrap(MermaidRenderer.image(diagram: diagram, theme: theme))
        let comfortable = try XCTUnwrap(
            MermaidRenderer.image(diagram: diagram, theme: theme, spacing: .comfortable))
        XCTAssertGreaterThan(comfortable.size.width, regular.size.width,
                             "spacing must widen the parsed-diagram canvas")
        let dark = try XCTUnwrap(
            MermaidRenderer.image(diagram: diagram, theme: DiagramTheme(prefersDark: true)))
        XCTAssertNotEqual(imageBytes(regular), imageBytes(dark),
                          "theme must change the parsed-diagram pixels")
    }

    /// A bare model draws no caption band; passing metadata draws the same band
    /// the source path draws for the same front-matter title.
    func testMetadataTitleAddsTheCaptionBandTheSourcePathDraws() throws {
        let source = "---\ntitle: Pipeline\n---\n" + flowchartSource
        let (diagram, metadata) = try parsed(source)
        XCTAssertEqual(metadata.title, "Pipeline")
        let bare = try XCTUnwrap(MermaidRenderer.image(diagram: diagram, theme: theme))
        let captioned = try XCTUnwrap(
            MermaidRenderer.image(diagram: diagram, theme: theme, metadata: metadata))
        let fromSource = try XCTUnwrap(MermaidRenderer.image(source: source, theme: theme))
        XCTAssertGreaterThan(captioned.size.height, bare.size.height + 20, "caption band missing")
        XCTAssertEqual(captioned.size, fromSource.size, "caption must match the source path's")
    }

    /// Metadata never doubles a title the dialect draws for itself (`pie`'s own
    /// `title` statement) — the same rule the source path follows.
    func testMetadataTitleNeverDoublesADialectOwnTitle() throws {
        let source = "---\ntitle: Sales\n---\npie\n  title Sales\n  \"A\": 1\n  \"B\": 2"
        let (diagram, metadata) = try parsed(source)
        XCTAssertEqual(metadata.title, "Sales")
        XCTAssertEqual(diagram.titleText, "Sales")
        let bare = try XCTUnwrap(MermaidRenderer.image(diagram: diagram, theme: theme))
        let withMetadata = try XCTUnwrap(
            MermaidRenderer.image(diagram: diagram, theme: theme, metadata: metadata))
        XCTAssertEqual(withMetadata.size.height, bare.size.height, accuracy: 0.5,
                       "metadata title doubled the dialect's own title")
    }

    /// A bare model is labelled with exactly the existing diagram narration —
    /// the `altText(diagram:)` a host would ask for — and metadata puts the
    /// author's own accTitle/accDescr first, as `altText(source:)` does. Every
    /// backend labels the sync render: AppKit's `accessibilityDescription`,
    /// Silica's, and UIKit's main-actor `accessibilityLabel`.
    func testAccessibilityDescriptionFollowsMetadata() throws {
        let bare = try XCTUnwrap(MermaidParser.parse(flowchartSource))
        let bareImage = try XCTUnwrap(MermaidRenderer.image(diagram: bare, theme: theme))
        XCTAssertEqual(narration(of: bareImage), MermaidRenderer.altText(diagram: bare))

        let source = """
        flowchart TD
            accTitle: Deploy pipeline
            accDescr: Two boxes joined by an arrow.
            A[Start] --> B[End]
        """
        let (diagram, metadata) = try parsed(source)
        XCTAssertNotNil(metadata.accessibilityTitle)
        XCTAssertNotNil(metadata.accessibilityDescription)
        let image = try XCTUnwrap(
            MermaidRenderer.image(diagram: diagram, theme: theme, metadata: metadata))
        let description = try XCTUnwrap(narration(of: image))
        XCTAssertEqual(description, try XCTUnwrap(MermaidRenderer.altText(source: source)),
                       "metadata must reach the image's accessibility description")
        XCTAssertTrue(description.hasPrefix("Deploy pipeline."), "accTitle must lead: \(description)")
        XCTAssertTrue(description.contains("Two boxes joined by an arrow"),
                      "accDescr must be present: \(description)")
        XCTAssertNotEqual(description, MermaidRenderer.altText(diagram: diagram))
    }

    #if canImport(UIKit) && !os(macOS)
    /// The async parsed-model render is labelled too. Its render runs on a
    /// detached thread where UIKit's main-actor `accessibilityLabel` can't be
    /// touched, so the narration is applied on the main actor before the image
    /// is handed back — the async path must not return a silent image.
    @MainActor
    func testAsyncDiagramRenderIsLabelledOnUIKit() async throws {
        let source = """
        flowchart TD
            accTitle: Deploy pipeline
            accDescr: Two boxes joined by an arrow.
            A[Start] --> B[End]
        """
        let (diagram, metadata) = try parsed(source)
        let rendered = await MermaidRenderer.renderImage(
            diagram: diagram, theme: theme, spacing: .regular, metadata: metadata)
        let image = try XCTUnwrap(rendered)
        let expected = try XCTUnwrap(MermaidRenderer.altText(source: source))
        XCTAssertEqual(image.accessibilityLabel, expected,
                       "the async model render must carry the metadata narration")

        // A bare model still gets the structural narration, like the sync path.
        let bare = try XCTUnwrap(MermaidParser.parse(flowchartSource))
        let renderedBare = await MermaidRenderer.renderImage(diagram: bare, theme: theme)
        let bareImage = try XCTUnwrap(renderedBare)
        XCTAssertEqual(bareImage.accessibilityLabel, MermaidRenderer.altText(diagram: bare))
    }
    #endif

    /// Success parity with the sync path: a model the sync path draws also draws
    /// asynchronously, at the same size. (No parsed model returns nil today —
    /// every layout pads to a non-zero canvas — so an empty model must still get
    /// the same empty canvas rather than an invented failure.)
    func testAsyncDiagramSucceedsExactlyWhenSyncDoes() async throws {
        let empty = MermaidDiagram.flowchart(
            Flowchart(direction: .topDown, nodes: [], edges: []))
        let sync = MermaidRenderer.image(diagram: empty, theme: theme)
        let async = await MermaidRenderer.renderImage(diagram: empty, theme: theme)
        XCTAssertNotNil(sync)
        XCTAssertEqual(async?.size, sync?.size)
    }

    /// Same defaults as the async source path — the spacing argument is
    /// optional, and omitting it is the `.regular` render.
    func testAsyncDiagramDefaultsToRegularSpacing() async throws {
        let diagram = try XCTUnwrap(MermaidParser.parse(flowchartSource))
        let explicitRender = await MermaidRenderer.renderImage(
            diagram: diagram, theme: theme, spacing: .regular)
        let defaultRender = await MermaidRenderer.renderImage(diagram: diagram, theme: theme)
        let explicit = try XCTUnwrap(explicitRender)
        let defaulted = try XCTUnwrap(defaultRender)
        XCTAssertEqual(defaulted.size, explicit.size)
    }

    /// A caller that is already cancelled gets nil from both async overloads.
    /// Each checks cancellation on entry, before its detached task exists: a
    /// fresh detached task owns an unset cancellation state, so without that
    /// check a render can finish before the caller's cancel is forwarded and an
    /// image comes back where the API promises nil.
    func testAlreadyCancelledCallerGetsNil() async throws {
        let (diagram, _) = try parsed(flowchartSource)
        let theme = theme, source = flowchartSource
        let cancelled = await Task { () -> (source: Bool, model: Bool) in
            withUnsafeCurrentTask { $0?.cancel() }
            let fromSource = await MermaidRenderer.renderImage(source: source, theme: theme)
            let fromModel = await MermaidRenderer.renderImage(diagram: diagram, theme: theme)
            return (fromSource == nil, fromModel == nil)
        }.value
        XCTAssertTrue(cancelled.source, "a cancelled caller must get nil from the source path")
        XCTAssertTrue(cancelled.model, "a cancelled caller must get nil from the model path")
    }
}
#endif
