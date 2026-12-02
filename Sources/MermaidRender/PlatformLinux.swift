// Linux rendering backend platform layer.
//
// On Apple platforms MermaidRender draws with CoreGraphics/CoreText and its
// types come from AppKit/UIKit. On Linux there is no CoreGraphics; this file
// vends the same *surface* the shared drawing code expects — `PlatformColor`,
// `PlatformFont`, `PlatformImage`, `resolvedCGColor`, plus the CoreGraphics
// names and spellings the renderer calls, spelled back onto Silica
// (Cairo/FontConfig) by the type aliases and the adapter below. The
// per-diagram drawing code is then identical across platforms.
//
// `canImport(SilicaCairo)` is true only where the Linux backend is linked
// (see Package.swift's platform-conditioned dependency), so it is the precise
// "Linux render backend available" signal.
#if canImport(SilicaCairo) && !canImport(AppKit) && !canImport(UIKit)
import Foundation
// Re-export the Silica stack module-wide so the shared render files (whose
// CoreGraphics imports are Apple-only) see the CoreGraphics names aliased
// below, the Cairo-backed context, and Cairo.Surface on Linux without
// importing them each.
@_exported import Silica
@_exported import SilicaCairo
@_exported import Cairo
import MermaidLayout

// MARK: - CoreGraphics names over Silica's API
//
// Silica draws a CoreGraphics surface under its own, unprefixed names
// (`GraphicsContext`, `Path`, `Color`, `Font`) with `Double` coordinates. The
// shared renderer is written against CoreGraphics' names on every platform, so
// the Linux layer holds those names onto Silica's: the drawing types alias
// outright, and `CGPath` (below) is a reference wrapper because Silica's `Path`
// is a value type. Coordinates stay `Double` here and convert at the boundary
// — the shared code's geometry is Foundation's, whose `CGFloat` is its own type
// on Linux.
typealias CGContext = Silica.GraphicsContext
typealias CGColor = Silica.Color
typealias CGLineCap = Silica.LineCap
typealias CGLineJoin = Silica.LineJoin
typealias CGAffineTransform = Silica.AffineTransform

// MARK: - Platform color

/// A fixed sRGB color. The Apple backend uses `NSColor`/`UIColor` (including
/// appearance-dynamic colors); on Linux there is no appearance system, and —
/// since `themeDynamic` is unused and every built-in theme color is a fixed
/// literal or the system accent — a plain RGBA value is a faithful stand-in.
public struct PlatformColor: Sendable, Hashable {
    public var red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
    /// The same color at a new opacity (mirrors `NSColor.withAlphaComponent`).
    public func withAlphaComponent(_ a: CGFloat) -> PlatformColor {
        PlatformColor(red: red, green: green, blue: blue, alpha: a)
    }
    /// Mirrors `NSColor.getRed(_:green:blue:alpha:)`; always succeeds here.
    @discardableResult
    public func getRed(_ r: inout CGFloat, green g: inout CGFloat,
                       blue b: inout CGFloat, alpha a: inout CGFloat) -> Bool {
        r = red; g = green; b = blue; a = alpha; return true
    }
    public var description: String {
        "rgba(\(red),\(green),\(blue),\(alpha))"
    }
    /// A neutral system accent (macOS/iOS resolve a live one; Linux is fixed) —
    /// the palette blue, so preset themes read consistently.
    public static let controlAccentColor = PlatformColor(red: 0x5B / 255, green: 0x8F / 255, blue: 0xF9 / 255, alpha: 1)
    public static let tintColor = controlAccentColor
    // System palette approximations (Apple's sRGB system colors) used by the
    // gantt status tints etc.
    public static let systemRed = PlatformColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1)
    public static let systemGreen = PlatformColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1)
    public static let systemOrange = PlatformColor(red: 1.0, green: 0.58, blue: 0.0, alpha: 1)
    public static let systemYellow = PlatformColor(red: 1.0, green: 0.80, blue: 0.0, alpha: 1)
    public static let white = PlatformColor(red: 1, green: 1, blue: 1, alpha: 1)
}

/// A fixed color from a 0xRRGGBB literal (sRGB) — matches the Apple helper.
func rgbStatic(_ hex: UInt32, alpha: CGFloat = 1) -> PlatformColor {
    PlatformColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// On Linux there is no draw-time appearance to follow, so a "dynamic" color
/// resolves immediately to its light variant. (Currently unused; kept for
/// API parity with the Apple backend.)
func themeDynamic(light: PlatformColor, dark: PlatformColor) -> PlatformColor { light }

/// The color as a Silica `Color` for fills/strokes. Unlike the AppKit twin
/// (`Platform.swift`), no sRGB / appearance resolution is needed: `PlatformColor`
/// is already a fixed sRGB value here.
func resolvedCGColor(_ color: PlatformColor) -> Silica.Color {
    Silica.Color(red: Double(color.red), green: Double(color.green),
                 blue: Double(color.blue), alpha: Double(color.alpha))
}

// MARK: - Platform font

/// The Apple backend uses `NSFont`/`UIFont` + CoreText. On Linux fonts are
/// resolved by FontConfig via Silica; this thin type carries a weight and
/// resolves a cached family, so the shared code's `PlatformFont.Weight`
/// references compile and Linux text uses the same font as its measurement.
public struct PlatformFont: Sendable {
    public enum Weight: Sendable { case regular, medium, semibold, bold }
    /// The system font's name for a weight, passed to `FontCache`.
    /// "DejaVu Sans" is present in the minimal container image; FontConfig
    /// substitutes the platform's default sans otherwise. Medium and semibold
    /// aren't distinguished from regular/bold here — FontConfig has no closer
    /// face in the base image, and diagram chrome doesn't lean on the
    /// intermediate weights the way body text would.
    static func familyName(_ weight: Weight) -> String { face("DejaVu Sans", weight) }

    /// `family` at `weight`, in Silica's name syntax: `Family` or
    /// `Family-Bold`. Silica reads a `-Traits` suffix itself and sets the rest
    /// as the FontConfig family verbatim, so FontConfig's own `Family:bold`
    /// would ask for a family named "Family:bold" — which FontConfig answers
    /// with its regular default, and bold never drew bold.
    static func face(_ family: String, _ weight: Weight) -> String {
        switch weight {
        case .regular, .medium: return family
        case .semibold, .bold: return "\(family)-Bold"
        }
    }
}

/// A FontConfig-resolved face, in the metric shape the shared renderer
/// measures with: `ascent` and `descent` are fractions of the em, descent
/// negative below the baseline. (Silica's `Font` reports points at a size
/// instead, so the drawing path asks for a size.)
struct LinuxFont {
    let face: any Silica.FontFace

    /// Ascent above the baseline, as a fraction of the em (positive).
    var ascent: CGFloat { CGFloat(face.ascent) }

    /// Descent below the baseline, as a fraction of the em (negative).
    var descent: CGFloat { CGFloat(face.descent) }

    /// This face at `size` points.
    func atSize(_ size: CGFloat) -> Silica.Font {
        Silica.Font(face: face, size: Double(size))
    }

    /// The width of `text` at `fontSize`, in points.
    func singleLineWidth(text: String, fontSize: CGFloat) -> CGFloat {
        CGFloat(atSize(fontSize).width(of: text))
    }
}

// MARK: - Cairo backend registration

/// Registers Silica's Cairo backend before the first font lookup. Silica only
/// registers it lazily inside `CairoRenderer` init, but a render MEASURES text
/// — a `Silica.Font` lookup, which needs a registered backend — before it
/// creates a context. Unregistered, `measureLine` takes its 0.6em/char
/// fallback while the same render's draw phase uses the real faces, so a
/// process's FIRST render laid out differently from every later render of the
/// same source (every one-render-per-process caller — the `mermaidkit-term`
/// CLI — hit it). `register()` is a plain assignment, so registering here is
/// safe and idempotent alongside the `registerIfNeeded()` the first
/// `CairoRenderer` creates later.
private enum RegisterCairo {
    static let once: Void = CairoBackend.register()
}

/// Process-wide cache of FontConfig-resolved faces. The `NSLock` fully guards
/// the dictionary; the cached faces are then used concurrently by the async
/// render path (`renderImage` runs on a detached task), each drawing into its
/// own context but sharing the face. That is sound because the underlying
/// Cairo `ScaledFont` / FreeType face carry their own internal locking — the
/// `@unchecked Sendable` rests on that library guarantee, not on this lock,
/// which only protects the `store` dictionary.
private final class FontCache: @unchecked Sendable {
    static let shared = FontCache()
    private var store: [String: LinuxFont] = [:]
    private let lock = NSLock()
    func font(_ name: String) -> LinuxFont? {
        // Every render's first act is a font lookup (to measure), so this is
        // where the backend has to be registered — see `RegisterCairo`.
        _ = RegisterCairo.once
        lock.lock(); defer { lock.unlock() }
        if let f = store[name] { return f }
        // The size is only the em the metrics are fractions of; a draw sets its own.
        guard let f = Silica.Font(name: name, size: 1) else { return nil }
        let font = LinuxFont(face: f.face)
        store[name] = font
        return font
    }
}

/// The render's font at `weight`: the theme's family when FontConfig really
/// has it, else the system font (DejaVu Sans) — the very face a render
/// without a family uses, so a missing family renders byte-identically.
/// FontConfig always answers a family it lacks with a substitute, so the face
/// it resolved is checked against the name asked for. (A family whose name
/// has a `-` can't be named in Silica's syntax, so it falls back too.)
func linuxFont(_ weight: PlatformFont.Weight) -> LinuxFont? {
    if let family = DiagramRenderer.fontFamily, let font = FontCache.shared.font(PlatformFont.face(family, weight)),
       font.face.fullName.lowercased().hasPrefix(family.lowercased()) {
        return font
    }
    return FontCache.shared.font(PlatformFont.familyName(weight))
}

// MARK: - Platform image

/// A rendered raster: the Cairo image surface plus its point size. The Apple
/// backend returns `NSImage`/`UIImage`; on Linux `PlatformImage` exposes PNG
/// bytes (the portable diagram artifact) and the pixel dimensions.
public struct PlatformImage: @unchecked Sendable {
    public let surface: Cairo.Surface
    public let size: CGSize
    /// Accessibility text, mirroring the Apple image's `accessibilityDescription`.
    public var accessibilityDescription: String?

    public init(surface: Cairo.Surface, size: CGSize) {
        self.surface = surface; self.size = size
    }

    /// PNG-encoded bytes, or nil if encoding fails. Silica's Cairo surface only
    /// vends `writePNG(atPath:)` — there is no in-memory PNG encoder — so the
    /// bytes must round-trip through a uniquely-named temp file we immediately
    /// delete. A failed write leaves no readable file, so `Data(contentsOf:)`
    /// returns nil, which is the contract.
    public func pngData() -> Data? {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("mermaidkit-\(UUID().uuidString).png")
        surface.flush()
        surface.writePNG(atPath: url.path)
        defer { try? FileManager.default.removeItem(at: url) }
        return try? Data(contentsOf: url)
    }

    /// Writes the PNG to `path`, returning whether a valid PNG landed there.
    /// `writePNG` is non-throwing and a pre-existing file would make a bare
    /// `fileExists` check a false positive, so confirm the write by reading back
    /// the 8-byte PNG signature (cheap; a failed/partial write won't match).
    @discardableResult
    public func writePNG(to path: String) -> Bool {
        surface.flush()
        surface.writePNG(atPath: path)
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return handle.readData(ofLength: 8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }
}

// MARK: - Geometry conversion (Foundation's CG types to Silica's)

// The shared renderer's geometry is Foundation's: `CGPoint`, `CGRect` and
// `CGFloat` are their own types on Linux, not `Double`. Silica takes its own
// (Double-backed) geometry, so the two meet here.

private extension CGPoint {
    var silica: Silica.Point { Silica.Point(x: Double(x), y: Double(y)) }
}

private extension CGSize {
    var silica: Silica.Size { Silica.Size(width: Double(width), height: Double(height)) }
}

private extension CGRect {
    var silica: Silica.Rect {
        Silica.Rect(x: Double(minX), y: Double(minY), width: Double(width), height: Double(height))
    }
}

// MARK: - Cairo contexts (the shape the shared renderer builds contexts in)

/// What the shared renderer creates its Linux contexts with, as Silica's old
/// `CairoContext` was: a Cairo renderer behind a graphics context, `flipped`
/// being the top-left origin with y down that the shared draw code assumes.
typealias CairoContext = Silica.GraphicsContext

extension Silica.GraphicsContext {
    /// A context drawing into `surface`, `size` points across.
    convenience init(surface: Cairo.Surface, size: CGSize, flipped: Bool) throws {
        try self.init(CairoRenderer(surface: surface, size: size.silica),
                      origin: flipped ? .topLeft : .bottomLeft)
    }

    /// A context drawing one page of a PDF at `url`, `size` points a page.
    convenience init(pdf url: URL, size: CGSize) throws {
        try self.init(CairoRenderer(pdf: url, size: size.silica), origin: .topLeft)
    }
}

// MARK: - CGPath (a reference path over Silica's value type)

/// A path in the shape the shared renderer builds. CoreGraphics' `CGPath` and
/// `CGMutablePath` are one reference type there, and every call site here
/// either builds a path element by element before drawing it or fills one
/// straight onto a context; Silica's `Path` is a value type whose builders
/// mutate, which the draw code's `let path = CGMutablePath()` can't. This holds
/// one and vends CoreGraphics' spellings.
final class CGPath {
    private(set) var path = Silica.Path()

    init() {}

    /// A rounded rectangle, with Silica's cubic corners. `transform` is
    /// accepted for call-site parity and unused (every call passes nil).
    init(roundedRect rect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat,
         transform: UnsafePointer<CGAffineTransform>? = nil) {
        path.addRoundedRect(in: rect.silica,
                            cornerSize: Silica.Size(width: Double(cornerWidth),
                                                    height: Double(cornerHeight)))
    }

    /// An ellipse inscribed in `rect`.
    init(ellipseIn rect: CGRect, transform: UnsafePointer<CGAffineTransform>? = nil) {
        path.addEllipse(in: rect.silica)
    }

    func move(to point: CGPoint) { path.move(to: point.silica) }

    func addLine(to point: CGPoint) { path.addLine(to: point.silica) }

    func addQuadCurve(to point: CGPoint, control: CGPoint) {
        path.addQuadCurve(to: point.silica, control: control.silica)
    }

    func addCurve(to point: CGPoint, control1: CGPoint, control2: CGPoint) {
        path.addCurve(to: point.silica, control1: control1.silica, control2: control2.silica)
    }

    func closeSubpath() { path.closeSubpath() }
}

/// CoreGraphics' mutable twin of `CGPath` — the same type, as above.
typealias CGMutablePath = CGPath

// MARK: - CGContext adapter (CoreGraphics' spellings over Silica's context)

/// The shared renderer calls CoreGraphics' methods with Foundation geometry;
/// Silica's context takes its own geometry and `Double`, so those spellings are
/// restored here. `@_disfavoredOverload` keeps the literal call sites
/// (`setLineWidth(1)`, `setLineDash(phase: 0, lengths: [4, 3])`) on Silica's
/// `Double` methods rather than making them ambiguous.
extension Silica.GraphicsContext {
    /// Draws `text` with the current font and fill color, the text matrix's
    /// translation being the line's top-left corner in a y-down context — what
    /// Silica's old `show(text:)` did, and what the shared text drawing
    /// positions against.
    func show(text: String) {
        draw(text, at: textPosition, anchor: .topLeading)
    }

    /// The current font's size (Silica spells the setter `setFontSize`).
    var fontSize: CGFloat {
        get { CGFloat(font?.size ?? 0) }
        set { setFontSize(Double(newValue)) }
    }

    /// Draws in `font`; `fontSize` then sets the size it draws at.
    func setFont(_ font: LinuxFont) { self.font = font.atSize(1) }

    func move(to point: CGPoint) { move(to: point.silica) }

    func addLine(to point: CGPoint) { addLine(to: point.silica) }

    func addQuadCurve(to point: CGPoint, control: CGPoint) {
        addQuadCurve(to: point.silica, control: control.silica)
    }

    func addCurve(to point: CGPoint, control1: CGPoint, control2: CGPoint) {
        addCurve(to: point.silica, control1: control1.silica, control2: control2.silica)
    }

    func addRect(_ rect: CGRect) { addRect(rect.silica) }

    func addEllipse(in rect: CGRect) { addEllipse(in: rect.silica) }

    func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat,
                endAngle: CGFloat, clockwise: Bool) {
        addArc(center: center.silica, radius: Double(radius),
               startAngle: Double(startAngle), endAngle: Double(endAngle), clockwise: clockwise)
    }

    func addArc(tangent1End: CGPoint, tangent2End: CGPoint, radius: CGFloat) {
        addArc(tangent1End: tangent1End.silica, tangent2End: tangent2End.silica,
               radius: Double(radius))
    }

    /// Adds a built path to the current path.
    func addPath(_ path: CGPath) { addPath(path.path) }

    /// Rect/ellipse painting, which the shared code calls with Foundation rects.
    func fill(_ rect: CGRect) { fill(rect.silica) }
    func stroke(_ rect: CGRect) { stroke(rect.silica) }
    func fillEllipse(in rect: CGRect) { fillEllipse(in: rect.silica) }
    func strokeEllipse(in rect: CGRect) { strokeEllipse(in: rect.silica) }

    @_disfavoredOverload func setLineWidth(_ width: CGFloat) { setLineWidth(Double(width)) }

    @_disfavoredOverload func translateBy(x: CGFloat, y: CGFloat) {
        translateBy(x: Double(x), y: Double(y))
    }

    @_disfavoredOverload func scaleBy(x: CGFloat, y: CGFloat) {
        scaleBy(x: Double(x), y: Double(y))
    }

    @_disfavoredOverload func rotate(by angle: CGFloat) { rotate(by: Double(angle)) }
}
#endif
