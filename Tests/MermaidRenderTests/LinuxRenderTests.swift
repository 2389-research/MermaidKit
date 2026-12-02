// Linux (Silica/Cairo) rendering backend smoke tests. Guarded to the Linux
// render backend so they run under `swift test` in the Linux CI container and
// compile away on Apple platforms (which have their own render tests).
#if canImport(SilicaCairo) && !canImport(AppKit) && !canImport(UIKit)
import XCTest
@testable import MermaidRender
@testable import MermaidLayout

final class LinuxRenderTests: XCTestCase {
    private let theme = DiagramTheme(prefersDark: false)

    /// A representative diagram renders to a non-empty PNG via the Silica
    /// backend — proves the whole parse → layout → draw → encode pipeline runs
    /// on swift-corelibs-foundation.
    func testFlowchartRendersToPNG() throws {
        let src = """
        flowchart LR
            A[Start] --> B{Decision}
            B -->|yes| C[Ship it]
            B -->|nah| D[Bite It]
            D -->|who| B
        """
        let image = try XCTUnwrap(MermaidRenderer.image(source: src, theme: theme),
                                  "render returned nil on Linux")
        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertGreaterThan(image.size.height, 0)
        let png = try XCTUnwrap(image.pngData(), "PNG encode failed")
        // PNG magic number, and a plausible non-trivial payload.
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        XCTAssertGreaterThan(png.count, 200)
    }

    /// Every bundled fixture renders without crashing or returning nil — the
    /// same 30-type coverage the Apple conformance suite exercises, proving no
    /// per-type renderer hits an unsupported Silica path.
    func testAllFixturesRender() throws {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/diagrams")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".mmd") }
        try XCTSkipIf(files.isEmpty, "fixtures not found")
        for file in files.sorted() {
            let src = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
            let image = MermaidRenderer.image(source: src, theme: theme)
            XCTAssertNotNil(image, "\(file) rendered nil on Linux")
            XCTAssertNotNil(image?.pngData(), "\(file) PNG encode failed on Linux")
        }
    }

    /// Raw RGBA pixels come back from the Silica backend — the raw-raster path
    /// for framebuffers / GPU upload / SDL on Linux and embedded (Raspberry Pi),
    /// which have no display server and can't decode the PNG. Reads the Cairo
    /// ARGB32 surface directly.
    func testRgbaRasterOnLinux() throws {
        let r = try XCTUnwrap(
            MermaidRenderer.rgbaRaster(
                source: "flowchart LR\n A[Start] --> B[End]", theme: theme,
                targetWidth: 400, background: (255, 255, 255)),
            "rgbaRaster returned nil on Linux")
        XCTAssertGreaterThan(r.width, 0)
        XCTAssertGreaterThan(r.height, 0)
        XCTAssertEqual(r.pixels.count, r.width * r.height * 4)
        // Some non-white ink lands (the diagram is drawn), and pixels are opaque.
        var inked = 0
        for i in stride(from: 0, to: r.pixels.count, by: 4) {
            if r.pixels[i] != 255 || r.pixels[i + 1] != 255 || r.pixels[i + 2] != 255 { inked += 1 }
            XCTAssertEqual(r.pixels[i + 3], 255) // opaque
        }
        XCTAssertGreaterThan(inked, 100, "expected drawn ink in the RGBA raster")
    }

    /// PDF export works through Silica's Cairo PDF surface.
    func testPDFExport() throws {
        let data = try XCTUnwrap(
            MermaidRenderer.pdfData(source: "flowchart TD\n A --> B", theme: theme))
        XCTAssertEqual(Array(data.prefix(4)), Array("%PDF".utf8))
    }

    /// Issue #122's scale-to-fit path, end to end on Silica: a chain 40 boxes
    /// long lays out past the 4000pt cap, so the canvas is the capped one and
    /// the drawing goes through the `CGContext.scaleBy` in `placeContent` —
    /// the first scale ever applied to Silica's context. Nothing else here
    /// reaches that branch: every bundled fixture fits under the cap, so
    /// without this case the Linux job never draws a shrunk diagram.
    func testOversizedFlowchartScalesToFit() throws {
        var lines = ["flowchart LR"]
        for i in 0..<40 { lines.append("  N\(i)[Step \(i)]") }
        for i in 1..<40 { lines.append("  N\(i - 1) --> N\(i)") }
        let chain = lines.joined(separator: "\n")

        for scale: CGFloat in [1, 2] {
            let spacing = DiagramSpacing(textScale: scale)
            let source = chain + "\n%% oversized \(scale)"
            let diagram = try XCTUnwrap(MermaidParser.parse(source))
            let plan = DiagramRenderer.renderPlan(for: diagram, theme: theme, spacing: spacing)
            let fitted = try XCTUnwrap(
                DiagramRenderer.paddedCanvas(size: plan.size, edgePolylines: plan.edgePolylines))
            XCTAssertLessThan(fitted.fitScale, 1,
                              "\(scale)×: repro must be past the cap, or scaleBy never runs")
            XCTAssertEqual(max(fitted.canvasSize.width, fitted.canvasSize.height),
                           DiagramRenderer.maxCanvasEdge + 12, accuracy: 0.01,
                           "\(scale)×: the long edge lands on the cap")

            let image = try XCTUnwrap(
                MermaidRenderer.image(source: source, theme: theme, spacing: spacing),
                "\(scale)×: oversized diagram rendered nil on Linux")
            XCTAssertEqual(image.size.width, fitted.canvasSize.width, accuracy: 0.01,
                           "\(scale)×: canvas width")
            XCTAssertEqual(image.size.height, fitted.canvasSize.height, accuracy: 0.01,
                           "\(scale)×: canvas height")
            let png = try XCTUnwrap(image.pngData(), "\(scale)×: PNG encode failed on Linux")
            XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "\(scale)×: not a PNG")

            // The shrunk drawing really lands inside the canvas: ink is present,
            // spans nearly the full width, and stays off every edge. Shrinking
            // the plan without shrinking the drawing would paint a sliver or
            // nothing — the same disappearance in a different costume.
            let r = try XCTUnwrap(
                MermaidRenderer.rgbaRaster(source: source, theme: theme, spacing: spacing,
                                           targetWidth: 400, background: (255, 255, 255)),
                "\(scale)×: rgbaRaster returned nil on Linux")
            XCTAssertEqual(r.width, Int(fitted.canvasSize.width.rounded(.up)), "\(scale)×: raster width")
            XCTAssertEqual(r.height, Int(fitted.canvasSize.height.rounded(.up)), "\(scale)×: raster height")
            // The Silica path fills the whole surface with the theme canvas, so
            // any pixel off that fill is ink.
            var minX = r.width, maxX = -1, minY = r.height, maxY = -1
            for y in 0..<r.height {
                for x in 0..<r.width {
                    let i = (y * r.width + x) * 4
                    guard r.pixels[i] < 250 || r.pixels[i + 1] < 250 || r.pixels[i + 2] < 250
                    else { continue }
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            XCTAssertGreaterThanOrEqual(maxX, 0, "\(scale)×: nothing drawn into the fitted canvas")
            XCTAssertTrue(minX > 0 && minY > 0 && maxX < r.width - 1 && maxY < r.height - 1,
                          "\(scale)×: ink \(minX),\(minY)–\(maxX),\(maxY) runs off the \(r.width)×\(r.height) raster")
            XCTAssertGreaterThan(maxX - minX, Int(Double(r.width) * 0.85),
                                 "\(scale)×: diagram squeezed into part of the canvas")
        }
    }

    /// Bold draws bold: emphasis measures (and so draws) wider than body
    /// text, in the system font and in a chosen family. Silica took
    /// `DejaVu Sans:bold` as a family name, so bold was always regular.
    func testBoldIsBold() {
        for family in [nil, "DejaVu Serif"] as [String?] {
            let (regular, bold) = DiagramRenderer.$fontFamily.withValue(family) {
                (DiagramRenderer.measure("Start here", size: 13, weight: .regular).width,
                 DiagramRenderer.measure("Start here", size: 13, weight: .bold).width)
            }
            XCTAssertGreaterThan(bold, regular * 1.05, "bold in \(family ?? "the system font")")
        }
    }

    /// `DiagramTheme.fontFamily` on Linux: FontConfig answers a family it
    /// lacks with a substitute, so a missing family must still render
    /// byte-identically to the system font, and a family it has sets every
    /// label in its own faces (measured as drawn).
    func testFontFamilyResolvesOrFallsBackExactly() throws {
        let src = "flowchart LR\n  A[Start here] --> B{Decide?}\n  B -->|yes| C[Ship it]"
        func png(_ family: String?) throws -> Data {
            try XCTUnwrap(MermaidRenderer.image(source: src, theme: DiagramTheme(prefersDark: false, fontFamily: family))?.pngData())
        }
        XCTAssertEqual(try png("No Such Family Anywhere"), try png(nil), "a missing family is the system font, byte for byte")
        XCTAssertNotEqual(try png("DejaVu Sans Mono"), try png(nil), "an installed family is used")
        let widths = [PlatformFont.Weight.regular, .bold].map { weight in
            DiagramRenderer.$fontFamily.withValue("DejaVu Sans Mono") {
                DiagramRenderer.measure("Start here", size: 13, weight: weight).width
            }
        }
        // Monospaced, bold included: 10 glyphs at 0.602em.
        XCTAssertEqual(widths[0], widths[1], accuracy: 0.01)
        XCTAssertEqual(widths[0], 13 * 10 * 0.602, accuracy: 0.5)
    }
}
#endif
