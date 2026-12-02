#if os(macOS)
import XCTest
import MermaidLayout
@testable import MermaidRender

/// Issue #122: a source whose layout is past the canvas cap rendered fine as
/// SVG and diagnosed clean, yet every raster/PDF entry point returned nil —
/// silently, and depending on `textScale` (the same source drew at 1× and
/// vanished at 2×). Oversized content now scales to fit: it still renders,
/// smaller, so a valid diagram can never disappear from an image embed.
final class OversizedRenderTests: XCTestCase {

    private let theme = DiagramTheme(prefersDark: false)

    /// 40 boxes chained left to right — far past the cap in width at 1×.
    private func chainedFlowchart(_ count: Int = 40) -> String {
        var lines = ["flowchart LR"]
        for i in 0..<count { lines.append("  N\(i)[Step \(i)]") }
        for i in 1..<count { lines.append("  N\(i - 1) --> N\(i)") }
        return lines.joined(separator: "\n")
    }

    /// The content bounds of the source at `scale`, the fit factor
    /// `paddedCanvas` derives from them, and the canvas that factor builds
    /// (both dimensions shrunk by the same factor, plus the 6pt pad each side).
    private func fittedCanvas(source: String, scale: CGFloat) throws
        -> (bounds: CGRect, fit: CGFloat, canvas: CGSize) {
        let diagram = try XCTUnwrap(MermaidParser.parse(source))
        let plan = DiagramRenderer.renderPlan(for: diagram, theme: theme,
                                             spacing: DiagramSpacing(textScale: scale))
        let bounds = DiagramRenderer.contentBounds(size: plan.size, edges: plan.edgePolylines)
        let fit = min(1, DiagramRenderer.maxCanvasEdge / max(bounds.width, bounds.height))
        return (bounds, fit, CGSize(width: bounds.width * fit + 12, height: bounds.height * fit + 12))
    }

    /// The repro: past the cap at 1× AND at 2×, `image` and `pngData` return a
    /// renderable image whose canvas is the capped one, aspect ratio kept.
    func testOversizedFlowchartRendersAtEveryTextScale() throws {
        for scale: CGFloat in [1, 2] {
            let source = chainedFlowchart() + "\n%% oversized \(scale)"
            let (bounds, fit, canvas) = try fittedCanvas(source: source, scale: scale)
            XCTAssertGreaterThan(max(bounds.width, bounds.height), DiagramRenderer.maxCanvasEdge,
                                 "\(scale)×: repro must be past the cap to prove anything")
            XCTAssertLessThan(fit, 1, "\(scale)×: content past the cap must be scaled down")

            let image = try XCTUnwrap(
                MermaidRenderer.image(source: source, theme: theme, spacing: DiagramSpacing(textScale: scale)),
                "\(scale)×: oversized diagram rendered nil")
            XCTAssertEqual(image.size.width, canvas.width, accuracy: 0.01, "\(scale)×: canvas width")
            XCTAssertEqual(image.size.height, canvas.height, accuracy: 0.01, "\(scale)×: canvas height")
            XCTAssertLessThanOrEqual(max(image.size.width, image.size.height),
                                     DiagramRenderer.maxCanvasEdge + 12, "\(scale)×: canvas past the cap")
            // Both dimensions shrink by the same factor: the aspect is kept.
            XCTAssertEqual((image.size.width - 12) / (image.size.height - 12),
                           bounds.width / bounds.height, accuracy: 0.01,
                           "\(scale)×: aspect ratio not preserved")

            let png = try XCTUnwrap(
                MermaidRenderer.pngData(source: source, theme: theme, spacing: DiagramSpacing(textScale: scale)),
                "\(scale)×: oversized diagram encoded nil")
            XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "\(scale)×: not a PNG")
        }
    }

    /// The markdown-editor embed renders too, at the same fitted size.
    func testOversizedFlowchartRendersAnAttachment() throws {
        let source = chainedFlowchart() + "\n%% oversized attachment"
        let attributed = try XCTUnwrap(MermaidRenderer.attachmentString(source: source, theme: theme),
                                      "oversized diagram attached nil")
        let attachment = try XCTUnwrap(
            attributed.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        let image = try XCTUnwrap(attachment.image)
        let (_, _, canvas) = try fittedCanvas(source: source, scale: 1)
        XCTAssertEqual(image.size.width, canvas.width, accuracy: 0.01, "attachment canvas width")
        XCTAssertEqual(attachment.bounds.size, image.size)
    }

    /// PDF export takes the same fitted canvas as its single page — the vector
    /// page is not the one path that still fails on an oversized diagram.
    func testOversizedFlowchartExportsAPDFPage() throws {
        for scale: CGFloat in [1, 2] {
            let source = chainedFlowchart() + "\n%% oversized pdf \(scale)"
            let (_, _, canvas) = try fittedCanvas(source: source, scale: scale)
            let data = try XCTUnwrap(
                MermaidRenderer.pdfData(source: source, theme: theme, spacing: DiagramSpacing(textScale: scale)),
                "\(scale)×: oversized diagram exported nil")
            XCTAssertTrue(data.prefix(5).elementsEqual("%PDF-".utf8), "\(scale)×: not a PDF header")
            let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
            let document = try XCTUnwrap(CGPDFDocument(provider), "\(scale)×: CG can't open it")
            XCTAssertEqual(document.numberOfPages, 1, "\(scale)×: expected a single page")
            let box = try XCTUnwrap(document.page(at: 1)).getBoxRect(.mediaBox)
            XCTAssertEqual(box.width, canvas.width, accuracy: 0.01, "\(scale)×: page width")
            XCTAssertEqual(box.height, canvas.height, accuracy: 0.01, "\(scale)×: page height")
        }
    }

    /// Content inside the cap is untouched: no scaling, and the canvas and
    /// origin are exactly the padded content bounds.
    func testContentInsideTheCapIsNotScaled() throws {
        let source = "flowchart LR\n  A[Read the input] --> B[Write the output]"
        let diagram = try XCTUnwrap(MermaidParser.parse(source))
        let plan = DiagramRenderer.renderPlan(for: diagram, theme: theme, spacing: .regular)
        let canvas = try XCTUnwrap(
            DiagramRenderer.paddedCanvas(size: plan.size, edgePolylines: plan.edgePolylines))
        let bounds = DiagramRenderer.contentBounds(size: plan.size, edges: plan.edgePolylines)
        XCTAssertEqual(canvas.fitScale, 1)
        XCTAssertEqual(canvas.canvasSize.width, bounds.width + 12, accuracy: 0.0001)
        XCTAssertEqual(canvas.canvasSize.height, bounds.height + 12, accuracy: 0.0001)
        XCTAssertEqual(canvas.originX, 6 - bounds.minX, accuracy: 0.0001)
        XCTAssertEqual(canvas.originY, 6 - bounds.minY, accuracy: 0.0001)
    }

    /// `paddedCanvas` geometrically: the long edge lands on the cap and the
    /// short edge shrinks with it, so the content maps into the pad by
    /// `origin + fitScale × point`.
    func testPaddedCanvasScalesOversizedBoundsToTheCap() throws {
        let canvas = try XCTUnwrap(DiagramRenderer.paddedCanvas(
            size: CGSize(width: 8000, height: 2000), edgePolylines: []))
        XCTAssertEqual(canvas.fitScale, 0.5, accuracy: 0.0001)
        XCTAssertEqual(canvas.canvasSize.width, DiagramRenderer.maxCanvasEdge + 12, accuracy: 0.0001)
        XCTAssertEqual(canvas.canvasSize.height, 1000 + 12, accuracy: 0.0001)
        XCTAssertEqual(canvas.originX, 6, accuracy: 0.0001)
        XCTAssertEqual(canvas.originY, 6, accuracy: 0.0001)
    }

    /// An empty layout stays unrenderable: scaling is for content, not a
    /// zero-size canvas.
    func testEmptyLayoutStillReturnsNil() {
        XCTAssertNil(DiagramRenderer.paddedCanvas(size: .zero, edgePolylines: []))
    }

    /// The fitted canvas is really drawn into: the pixels show the whole
    /// diagram inside the canvas — nothing clipped, nothing off-canvas —
    /// spanning nearly its full width. Shrinking the plan without shrinking the
    /// drawing would render a blank or half-empty image: the same
    /// disappearance in a different costume.
    func testFittedCanvasIsDrawnNotBlank() throws {
        let source = chainedFlowchart() + "\n%% oversized ink"
        let image = try XCTUnwrap(MermaidRenderer.image(source: source, theme: theme))
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Raster path leaves the margins transparent: any ink at all is alpha.
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 8 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        XCTAssertGreaterThanOrEqual(maxX, 0, "nothing was drawn into the fitted canvas")
        XCTAssertTrue(minX > 0 && minY > 0 && maxX < width - 1 && maxY < height - 1,
                      "ink \(minX),\(minY)–\(maxX),\(maxY) runs off the \(width)×\(height) bitmap")
        XCTAssertGreaterThan(maxX - minX, Int(Double(width) * 0.85),
                             "diagram squeezed into part of the canvas")
        XCTAssertGreaterThan(maxY - minY, Int(Double(height) * 0.3),
                             "diagram squeezed into part of the canvas")
    }
}
#endif
