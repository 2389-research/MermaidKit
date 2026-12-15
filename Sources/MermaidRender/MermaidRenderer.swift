#if canImport(AppKit) || canImport(UIKit) || canImport(SilicaCairo)
import Foundation
#if os(macOS)
import CoreGraphics
import CoreText
import AppKit
import ImageIO
import UniformTypeIdentifiers
#elseif canImport(UIKit)
import CoreGraphics
import CoreText
import UIKit
#elseif canImport(SilicaCairo)
import SilicaCairo
import Cairo
#endif
import MermaidLayout

/// Public entry points for host apps.
public enum MermaidRenderer {

    /// Renders Mermaid source to a native image, or nil if the source isn't a
    /// recognized Mermaid diagram. The image auto-sizes to the diagram bounds,
    /// except that content past the canvas cap (4000pt either way — a long
    /// diagram, or any diagram at a large `textScale`) is scaled down to fit
    /// rather than refused, so the aspect ratio is kept and the image is simply
    /// smaller. Only an unparseable source (or an empty diagram) returns nil;
    /// use ``svg(source:theme:spacing:)`` for exact-size vector output.
    public static func image(source: String, theme: DiagramTheme,
                             spacing: DiagramSpacing = .regular) -> PlatformImage? {
        // Apple pulls the image back out of the cached attachment string; Linux
        // has no NSTextAttachment, so it renders directly (and uncached) via the
        // Silica backend. Same return type, different path.
        #if canImport(AppKit) || canImport(UIKit)
        guard let attr = attachmentString(source: source, theme: theme, spacing: spacing),
              attr.length > 0,
              let attachment = attr.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
        else { return nil }
        return attachment.image
        #else
        return DiagramRenderer.renderImage(source: source, theme: theme, spacing: spacing)
        #endif
    }

    /// Renders off the calling thread — for hosts batching many diagrams or
    /// staying paranoid about main-thread time (a single cold render is
    /// under ~15 ms for most types; the worst dense fixture is
    /// ~25 ms rasterized). Shares the sync API's render cache. Deliberately
    /// NOT an overload of `image`: a same-name async twin silently captures
    /// every call in async contexts, making the cheap sync cache-hit path
    /// unreachable there. Cancellation is cooperative: it is checked on entry,
    /// before the detached task exists, and again inside the task before it
    /// renders, so a caller cancelled before either check returns nil, while a
    /// cancel arriving mid-render can't interrupt the raster (under ~25 ms) and
    /// still yields the image.
    public static func renderImage(source: String, theme: DiagramTheme,
                                   spacing: DiagramSpacing = .regular) async -> sending PlatformImage? {
        // Both checks are needed. This one closes the start-up window: a fresh
        // detached task owns its own (unset) cancellation state, so it can pass
        // its check and render before `withTaskCancellationHandler` forwards
        // the caller's cancel — and an already-cancelled caller would then get
        // an image the contract says it must not.
        guard !Task.isCancelled else { return nil }
        // NSImage's Sendable conformance is explicitly unavailable, so the
        // image crosses the task boundary in a transfer box. This is sound:
        // the value is either freshly rendered in this task or a fresh COPY
        // from the cache (see attributedString(for:)), so the box holds the
        // only reference. (Also keeps the code compiling across Swift 6.0-6.2,
        // whose region-transfer inference differs here.)
        struct Transfer: @unchecked Sendable { let image: PlatformImage? }
        let task = Task.detached(priority: .userInitiated) { () -> Transfer in
            guard !Task.isCancelled else { return Transfer(image: nil) }
            return Transfer(image: image(source: source, theme: theme, spacing: spacing))
        }
        return await withTaskCancellationHandler {
            await task.value.image
        } onCancel: {
            task.cancel()
        }
    }

    #if canImport(AppKit) || canImport(UIKit)
    /// The diagram as a single-attachment attributed string, for embedding in
    /// a text view (how a markdown editor embeds it). Nil when not Mermaid.
    /// Apple platforms only (NSTextAttachment); on Linux use ``image(source:theme:spacing:)`` and its
    /// `pngData()`.
    public static func attachmentString(source: String, theme: DiagramTheme,
                                        spacing: DiagramSpacing = .regular) -> NSAttributedString? {
        DiagramRenderer.attachmentString(source: source, theme: theme, spacing: spacing)
    }
    #endif

    /// A VoiceOver-ready description of the diagram (type, scale, leading
    /// content) — what ``MermaidView`` reads to assistive technologies.
    /// Nil when the source doesn't parse.
    public static func altText(source: String) -> String? {
        MermaidAltText.describe(source: source)
    }

    /// The diagram as PNG-encoded bytes, or nil when the source doesn't parse
    /// or encoding fails. Reuses the full rasterizer (``image(source:theme:spacing:)``), so this is the
    /// exact desktop render — the transport for the terminal Kitty-graphics path.
    /// UIKit vends `UIImage.pngData()` and Linux `PlatformImage.pngData()`
    /// directly; AppKit's `NSImage` has none, so the CGImage is encoded through
    /// `CGImageDestination`.
    public static func pngData(source: String, theme: DiagramTheme,
                               spacing: DiagramSpacing = .regular) -> Data? {
        guard let img = image(source: source, theme: theme, spacing: spacing) else { return nil }
        return encodePNG(img)
    }

    /// Renders an already-parsed diagram off the calling thread — the async twin
    /// of ``image(diagram:theme:spacing:metadata:)``, for a host that holds a
    /// model (from `MermaidParser` or a non-Mermaid front-end) and would
    /// otherwise have to reconstruct Mermaid source to reach
    /// ``renderImage(source:theme:spacing:)``. Same detached render,
    /// cancellation and nil-on-failure behavior as that path; uncached, since a
    /// bare model has no source string to key a cache on.
    ///
    /// `metadata` is how a host carries the front-matter `title:` (drawn as the
    /// caption band) and the `accTitle:`/`accDescr:` accessibility statements it
    /// already extracted — pass what `parseWithMetadata` or
    /// `MermaidParser.metadata(in:)` returned. A bare model (default metadata)
    /// draws no caption and is labelled with the generated structural
    /// description alone, exactly like ``image(diagram:theme:spacing:metadata:)``.
    public static func renderImage(diagram: MermaidDiagram, theme: DiagramTheme,
                                   spacing: DiagramSpacing = .regular,
                                   metadata: DiagramMetadata = DiagramMetadata()) async
        -> sending PlatformImage? {
        // Same entry check as the source path: a caller already cancelled gets
        // nil instead of a fresh detached task that could render before the
        // cancel is forwarded.
        guard !Task.isCancelled else { return nil }
        // Same transfer box as the source path: NSImage isn't Sendable, and the
        // image here is freshly rendered in this task, so the box holds the
        // only reference. It is also what lets the UIKit label below run on the
        // main actor — `PlatformImage` itself can't cross into that closure.
        struct Transfer: @unchecked Sendable { let image: PlatformImage? }
        let task = Task.detached(priority: .userInitiated) { () -> Transfer in
            guard !Task.isCancelled else { return Transfer(image: nil) }
            return Transfer(image: image(diagram: diagram, theme: theme,
                                         spacing: spacing, metadata: metadata))
        }
        let rendered = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        #if canImport(UIKit) && !os(macOS)
        // `UIImage.accessibilityLabel` is @MainActor, and this render ran on a
        // detached thread, so the narration the sync path applies on the main
        // thread is applied here — after the render, before the image is
        // handed back — instead of returning an unlabelled image.
        let narration = MermaidAltText.describe(diagram, metadata: metadata)
        await MainActor.run { rendered.image?.accessibilityLabel = narration }
        #endif
        return rendered.image
    }

    /// Renders an already-parsed diagram (e.g. from `DOTParser`) to a native
    /// image, bypassing the Mermaid parser so a non-Mermaid front-end reuses the
    /// exact same layout/draw pipeline. Uncached (no source string to key on).
    ///
    /// `metadata` restores what a source parse would have extracted: its `title`
    /// becomes the caption band (unless the dialect draws its own title) and its
    /// `accTitle:`/`accDescr:` lead the image's accessibility description. A
    /// bare model — the default — draws no caption and is described by its
    /// generated structural narration alone. On UIKit that narration lands on
    /// the image's `accessibilityLabel` when the call is made from the main
    /// thread (UIKit's label is main-actor isolated); use
    /// ``renderImage(diagram:theme:spacing:metadata:)`` from any other thread.
    public static func image(diagram: MermaidDiagram, theme: DiagramTheme,
                             spacing: DiagramSpacing = .regular,
                             metadata: DiagramMetadata = DiagramMetadata()) -> PlatformImage? {
        #if canImport(AppKit) || canImport(UIKit)
        return DiagramRenderer.image(for: diagram, title: metadata.title, theme: theme,
                                     spacing: spacing, metadata: metadata)
        #elseif canImport(SilicaCairo)
        return DiagramRenderer.renderImage(diagram: diagram, title: metadata.title, theme: theme,
                                           spacing: spacing, metadata: metadata)
        #else
        return nil
        #endif
    }

    /// PNG bytes for an already-parsed diagram — the Kitty-graphics transport
    /// for a DOT source.
    public static func pngData(diagram: MermaidDiagram, theme: DiagramTheme,
                               spacing: DiagramSpacing = .regular) -> Data? {
        guard let img = image(diagram: diagram, theme: theme, spacing: spacing) else { return nil }
        return encodePNG(img)
    }

    // MARK: - Format-aware entry points (Mermaid, DOT, Dippin, SQL DDL, git log)

    /// The input syntax for the format-aware entry points. Each parses through the
    /// matching front-end into the shared diagram IR, so DOT, Dippin, SQL `CREATE
    /// TABLE`, and `git log` sources get the SAME rendering, text attachment, and
    /// accessibility narration as Mermaid — without a consumer touching the
    /// parsers or hand-building attachments.
    public enum DiagramSourceFormat: String, Sendable, Hashable, CaseIterable {
        /// Mermaid — the default; identical to the `source:`-only methods.
        case mermaid
        /// Graphviz DOT (`DOTParser`) → flowchart.
        case dot
        /// Dippin `.dip` (`DippinParser`) → flowchart.
        case dippin
        /// SQL DDL / `CREATE TABLE` dump (`SQLDDLParser`) → entity-relationship.
        case sqlDDL
        /// Raw `git log` output (`GitLogParser`) → gitgraph.
        case gitLog
    }

    /// Parse `source` in `format` into the shared `MermaidDiagram` IR, or nil
    /// when it doesn't parse. The non-Mermaid front-ends carry no front-matter.
    private static func diagram(source: String, format: DiagramSourceFormat) -> MermaidDiagram? {
        switch format {
        case .mermaid: return MermaidParser.parse(source)
        case .dot:     return DOTParser.parse(source).map(MermaidDiagram.flowchart)
        case .dippin:  return DippinParser.parse(source).map(MermaidDiagram.flowchart)
        case .sqlDDL:  return SQLDDLParser.parse(source).map(MermaidDiagram.er)
        case .gitLog:  return GitLogParser.parse(source).map(MermaidDiagram.gitGraph)
        }
    }

    /// Renders a source in the given `format` to a native image. `.mermaid` is
    /// exactly `image(source:theme:spacing:)` (cached, front-matter caption); the
    /// other formats parse through their front-end and share the same layout/draw
    /// pipeline. Nil when the source doesn't parse.
    public static func image(source: String, format: DiagramSourceFormat, theme: DiagramTheme,
                             spacing: DiagramSpacing = .regular) -> PlatformImage? {
        if format == .mermaid { return image(source: source, theme: theme, spacing: spacing) }
        #if canImport(AppKit) || canImport(UIKit)
        // Route through the cached attachment (like `image(source:)`) so a repeat
        // render of the same non-Mermaid source is a cache hit, not a re-parse.
        guard let attr = attachmentString(source: source, format: format, theme: theme, spacing: spacing),
              attr.length > 0,
              let attachment = attr.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
        else { return nil }
        return attachment.image
        #else
        guard let diagram = diagram(source: source, format: format) else { return nil }
        return image(diagram: diagram, theme: theme, spacing: spacing)
        #endif
    }

    /// PNG bytes for a source in the given `format`.
    public static func pngData(source: String, format: DiagramSourceFormat, theme: DiagramTheme,
                               spacing: DiagramSpacing = .regular) -> Data? {
        guard let img = image(source: source, format: format, theme: theme, spacing: spacing) else { return nil }
        return encodePNG(img)
    }

    /// A VoiceOver-ready description for a source in the given `format` — the
    /// format-aware twin of ``altText(source:)``. Nil when the source doesn't parse.
    public static func altText(source: String, format: DiagramSourceFormat) -> String? {
        if format == .mermaid { return altText(source: source) }
        guard let diagram = diagram(source: source, format: format) else { return nil }
        return MermaidAltText.describe(diagram)
    }

    /// A VoiceOver-ready description for an already-parsed diagram (from any
    /// front-end); parse it yourself and pass it here.
    public static func altText(diagram: MermaidDiagram) -> String {
        MermaidAltText.describe(diagram)
    }

    #if canImport(AppKit) || canImport(UIKit)
    /// The diagram as a single-attachment attributed string for a source in the
    /// given `format` — the format-aware twin of
    /// ``attachmentString(source:theme:spacing:)``. Unblocks embedding DOT,
    /// Dippin, SQL DDL, and `git log` blocks with the SAME sized, themed,
    /// accessible attachment that Mermaid gets, keeping all parser/render logic
    /// inside the engine. Apple platforms only; nil when the source doesn't parse.
    public static func attachmentString(source: String, format: DiagramSourceFormat,
                                        theme: DiagramTheme,
                                        spacing: DiagramSpacing = .regular) -> NSAttributedString? {
        if format == .mermaid { return attachmentString(source: source, theme: theme, spacing: spacing) }
        // Cached, keyed on (format-tagged source, theme, spacing) — the parse only
        // fires on a miss, so repeat renders (live editor) don't re-parse.
        return DiagramRenderer.attachmentString(
            source: source, formatTag: format.rawValue, theme: theme, spacing: spacing,
            parse: { diagram(source: source, format: format) })
    }

    /// The attachment string for an already-parsed diagram (parse it yourself),
    /// with an optional `title` caption. Apple platforms only.
    public static func attachmentString(diagram: MermaidDiagram, title: String? = nil,
                                        theme: DiagramTheme,
                                        spacing: DiagramSpacing = .regular) -> NSAttributedString? {
        DiagramRenderer.attachmentString(diagram: diagram, title: title, theme: theme, spacing: spacing)
    }
    #endif

    private static func encodePNG(_ img: PlatformImage) -> Data? {
        #if os(macOS)
        var rect = CGRect(origin: .zero, size: img.size)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
        #elseif canImport(UIKit)
        return img.pngData()
        #else
        return img.pngData()
        #endif
    }

    /// The diagram rasterized to an opaque RGBA pixel grid sized for the
    /// half-block terminal renderer (Tier 3). `targetWidth` is the pixel width
    /// (= terminal columns); the height is derived to preserve the diagram's
    /// aspect (each half-cell is roughly square), rounded to the nearest pixel
    /// and then bumped up to an even count so every cell owns a full top/bottom
    /// pixel pair.
    ///
    /// The image is composited over `background` (the theme canvas color) so the
    /// returned pixels are fully opaque. The backing buffer is `premultipliedLast`,
    /// but with every pixel at alpha 255 the RGB values equal their straight-alpha
    /// form — transparent margins take the theme canvas and carry no surprises.
    /// Returns the flat RGBA byte buffer plus its dimensions, or nil when the
    /// source doesn't render or the platform lacks a CGImage path.
    public static func rgbaRaster(source: String, theme: DiagramTheme,
                                  spacing: DiagramSpacing = .regular,
                                  targetWidth: Int,
                                  background: (r: UInt8, g: UInt8, b: UInt8))
        -> (pixels: [UInt8], width: Int, height: Int)? {
        #if canImport(AppKit) || canImport(UIKit)
        guard let img = image(source: source, theme: theme, spacing: spacing) else { return nil }
        return raster(from: img, targetWidth: targetWidth, background: background)
        #elseif canImport(SilicaCairo)
        guard let img = DiagramRenderer.renderImage(source: source, theme: theme, spacing: spacing) else { return nil }
        return silicaRaster(from: img)
        #else
        return nil
        #endif
    }

    /// Half-block RGBA raster for an already-parsed diagram — the Tier-3
    /// terminal path for a DOT source.
    public static func rgbaRaster(diagram: MermaidDiagram, theme: DiagramTheme,
                                  spacing: DiagramSpacing = .regular,
                                  targetWidth: Int,
                                  background: (r: UInt8, g: UInt8, b: UInt8))
        -> (pixels: [UInt8], width: Int, height: Int)? {
        #if canImport(AppKit) || canImport(UIKit)
        guard let img = image(diagram: diagram, theme: theme, spacing: spacing) else { return nil }
        return raster(from: img, targetWidth: targetWidth, background: background)
        #elseif canImport(SilicaCairo)
        guard let img = DiagramRenderer.renderImage(diagram: diagram, title: nil,
                                                    theme: theme, spacing: spacing) else { return nil }
        return silicaRaster(from: img)
        #else
        return nil
        #endif
    }

    #if canImport(SilicaCairo) && !canImport(AppKit) && !canImport(UIKit)
    /// Extract raw RGBA pixels from a Silica (Cairo) render — the Linux/embedded
    /// raw-raster path (framebuffers, SDL, GPU upload) that has no display server
    /// and can't decode the PNG. Silica's `CGImage.data` is 8-bit premultiplied
    /// RGBA, rows top-to-bottom, tightly packed — exactly the buffer such a
    /// consumer wants. Returned at the natural render size (unlike the Apple path,
    /// which scales to `targetWidth`).
    private static func silicaRaster(from img: PlatformImage)
        -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let surface = img.surface as? Cairo.Surface.Image, surface.format == .argb32 else { return nil }
        surface.flush()
        let w = surface.width, h = surface.height, stride = surface.stride
        guard w > 0, h > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let done: Bool? = surface.withUnsafeMutableBytes { (src: UnsafeMutablePointer<UInt8>) -> Bool in
            for y in 0..<h {
                let s = src + y * stride
                var d = y * w * 4
                for x in 0..<w {
                    // Cairo ARGB32 is native-endian; on little-endian (aarch64/x86,
                    // incl. the Pi) the bytes are B,G,R,A. Emit straight RGBA.
                    out[d] = s[x * 4 + 2]      // R
                    out[d + 1] = s[x * 4 + 1]  // G
                    out[d + 2] = s[x * 4]      // B
                    out[d + 3] = s[x * 4 + 3]  // A
                    d += 4
                }
            }
            return true
        }
        return done == true ? (out, w, h) : nil
    }
    #endif

    /// Upper bound (pixels) on a raster's width and derived height — a cap in
    /// the spirit of `MermaidParser.maxTextSize`/`maxEdges` that keeps a hostile
    /// `targetWidth` from trapping or exhausting memory.
    static let maxRasterDimension = 4096

    #if canImport(AppKit) || canImport(UIKit)
    private static func raster(from img: PlatformImage, targetWidth: Int,
                               background: (r: UInt8, g: UInt8, b: UInt8))
        -> (pixels: [UInt8], width: Int, height: Int)? {
        // Cap the requested width like the parser input caps: an unbounded
        // `targetWidth` would trap on the `Double`→`Int` height conversion or
        // exhaust memory allocating `bytesPerRow * h`. A terminal is at most a
        // few hundred columns wide, so 4096 px is comfortably generous.
        guard (1...maxRasterDimension).contains(targetWidth) else { return nil }
        #if os(macOS)
        var rect = CGRect(origin: .zero, size: img.size)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        #else
        guard let cg = img.cgImage else { return nil }
        #endif
        let srcW = cg.width, srcH = cg.height
        guard srcW > 0, srcH > 0 else { return nil }

        let w = targetWidth
        // Derive height in `Double` and reject any non-finite / out-of-range
        // result before the `Int` conversion so an extreme aspect ratio can't
        // trap or blow the allocation.
        let hd = (Double(w) * Double(srcH) / Double(srcW)).rounded()
        guard hd.isFinite, hd <= Double(maxRasterDimension) else { return nil }
        var h = Int(hd)
        if h < 2 { h = 2 }
        if h % 2 != 0 { h += 1 }  // even → whole top/bottom cell pairs

        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * h)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let ok: Bool = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            // Pre-fill with the theme canvas so anti-aliased/transparent pixels
            // composite over the right color and come out opaque.
            ctx.setFillColor(red: CGFloat(background.r) / 255.0,
                             green: CGFloat(background.g) / 255.0,
                             blue: CGFloat(background.b) / 255.0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            // CGContext is bottom-left origin; flip so buffer row 0 is the image
            // top (the order the half-block renderer walks).
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        return (buffer, w, h)
    }
    #endif

    /// The diagram as single-page vector PDF data — same layout and drawing
    /// as ``image(source:theme:spacing:)``, but resolution-independent: the
    /// export/print path. Nil when the source doesn't parse. An oversized
    /// diagram gets the same scale-to-fit page the raster path gets, so the
    /// page stays within the canvas cap.
    public static func pdfData(source: String, theme: DiagramTheme,
                               spacing: DiagramSpacing = .regular) -> Data? {
        DiagramRenderer.pdfData(source: source, theme: theme, spacing: spacing)
    }

    /// The CoreText measurer the renderer itself uses — pass to
    /// `DiagramLayoutEngine.layout`/`DiagramScene.lower` so layout geometry and
    /// lint checks see the same text metrics the render does.
    public static let textMeasurer: @Sendable (String, Double) -> CGSize = { text, size in
        DiagramRenderer.measureUnscaled(text, size: CGFloat(size))
    }
}
#endif
