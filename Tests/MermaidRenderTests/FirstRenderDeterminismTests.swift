// A process's FIRST render must lay out exactly like every later render of the
// same source. Silica registers its Cairo backend lazily inside `CairoRenderer`
// init, but a render MEASURES text before it makes a context, so an
// unregistered backend made the Linux first render measure with
// `measureLine`'s 0.6em/char fallback and draw with the real DejaVu faces — a
// narrower canvas than every later render, on every one-render-per-process
// caller (the `mermaidkit-term` CLI). `PlatformLinux` now registers the backend
// at the first font lookup; this is the regression guard.
//
// Gated like the other render tests so it runs on both backends: on Apple
// platforms registration is CoreText's and the test only asserts layout
// determinism; the Linux job is where it gates the bug.
#if canImport(AppKit) || canImport(UIKit) || canImport(SilicaCairo)
import XCTest
@testable import MermaidRender
@testable import MermaidLayout

final class FirstRenderDeterminismTests: XCTestCase {

    /// Text-heavy on purpose: a flowchart's canvas is sized from the widest
    /// measured label, so measuring with a fallback shrinks the first canvas.
    private let source = """
    flowchart LR
        A[Parse the same source the same way in one process] --> B{Does the first render}
        B -->|yes| C[Measure every label with the resolved face]
        B -->|no| D[Fall back to six tenths of an em per character]
        C --> E[Both canvases come out the same size]
        D --> E
    """

    func testSecondRenderOfTheSameSourceHasTheFirstRendersCanvas() throws {
        let theme = DiagramTheme(prefersDark: false)
        let first = try XCTUnwrap(MermaidRenderer.image(source: source, theme: theme),
                                  "first render returned nil")
        let second = try XCTUnwrap(MermaidRenderer.image(source: source, theme: theme),
                                   "second render returned nil")
        XCTAssertEqual(first.size.width, second.size.width, accuracy: 0.001,
                       "the first render measured text differently than the second")
        XCTAssertEqual(first.size.height, second.size.height, accuracy: 0.001,
                       "the first render measured text differently than the second")
    }
}
#endif
