// preview-recipe — the streaming preview recipe (#154), compiled so it cannot
// rot. Run it with `swift run preview-recipe`.
//
// A host that shows Mermaid text while it is still being written owns three
// things MermaidKit deliberately does not: when to ask for a preview, which
// frame is on screen, and what to do with a completion that arrives after the
// author moved on. This file is that host, small enough to read in one sitting:
//
//   1. buffer the source yourself and ask `analyzePreview` about exactly the
//      text you have (no timer, no debounce interval — every chunk asks here);
//   2. render the returned candidate off the main thread with the metadata the
//      analysis carried, stamped with a ticket taken before the render starts;
//   3. keep the frame you already have when the snapshot is `.unsafe` (nothing
//      newer is safe) or when a completion's ticket is no longer the newest;
//   4. when the stream ends, `diagnose` the exact full input and surface those
//      diagnostics, even while an older image is still on screen — a `.prefix`
//      snapshot's notes cover only the part it drew.
//
// Nothing here is retention, scheduling or transport — that is the host's job.
// Frames are printed instead of painted, so no UI framework is involved.

import Foundation
import MermaidLayout
#if canImport(AppKit) || canImport(UIKit) || canImport(SilicaCairo)
import MermaidRender
#endif

// MARK: - The raster seam

/// A rendered frame's size, in the points the platform image reports.
struct FrameSize: Sendable, Equatable {
    let width: Double
    let height: Double
}

/// Parsed candidate in, off-thread raster out. `nil` means "nothing landed" — a
/// failed render, or a platform with no raster backend (Linux without the
/// `LinuxRaster` package trait), where the analysis half of the recipe still
/// runs and the host simply keeps its last frame.
struct Raster {
    #if canImport(AppKit) || canImport(UIKit) || canImport(SilicaCairo)
    private let theme = DiagramTheme(prefersDark: false)
    #endif

    func size(of diagram: MermaidDiagram, metadata: DiagramMetadata) async -> FrameSize? {
        #if canImport(AppKit) || canImport(UIKit) || canImport(SilicaCairo)
        // `renderImage` detaches, propagates cancellation and returns nil on
        // failure; it never re-parses, because the model is already parsed.
        guard let image = await MermaidRenderer.renderImage(
            diagram: diagram, theme: theme, spacing: .regular, metadata: metadata
        ) else { return nil }
        return FrameSize(width: Double(image.size.width), height: Double(image.size.height))
        #else
        return nil
        #endif
    }
}

// MARK: - The host's preview slot

/// The one piece of state a stream needs: what is on screen, and the ticket
/// rule that decides what may replace it. MermaidKit holds no session, so this
/// lives in the host.
actor PreviewHost {
    /// A frame that painted, stamped with the request that produced it.
    struct Frame: Sendable, Equatable {
        let ticket: Int
        let caption: String?
        let size: FrameSize
    }

    private(set) var visible: Frame?
    /// Every ask takes the next ticket. A completion may paint only if no newer
    /// ask has taken one since — the ticket is taken *before* the render
    /// starts, so a slow render can never outrank a newer request.
    private(set) var latestTicket = 0
    private(set) var supersededCompletions = 0

    /// Ask about exactly the text the host has right now. Cheap and stateless:
    /// an edit, a deletion and a paste all need is this one call.
    func ask(_ text: String) -> (ticket: Int, analysis: PreviewAnalysis) {
        latestTicket += 1
        return (latestTicket, MermaidParser.analyzePreview(text))
    }

    /// The render finished. Paint it only if it is still the newest request.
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

/// One snapshot: ask, draw the candidate off-thread, try to paint it. The
/// analysis comes back either way — its diagnostics are about the text the host
/// asked about, whatever was or wasn't drawn.
func snapshot(of text: String, to host: PreviewHost, using raster: Raster)
    async -> (asked: (ticket: Int, analysis: PreviewAnalysis), frame: PreviewHost.Frame?) {
    let asked = await host.ask(text)
    guard let candidate = asked.analysis.diagram else { return (asked, nil) }
    let size = await raster.size(of: candidate, metadata: asked.analysis.metadata)
    guard let size else { return (asked, nil) }
    let frame = await host.show(size, ticket: asked.ticket, caption: caption(for: asked.analysis))
    return (asked, frame)
}

/// The caption rule: front-matter `title:` first, then the dialect's own title
/// (`pie title …`), which is content and stays on the model.
func caption(for analysis: PreviewAnalysis) -> String? {
    analysis.metadata.title ?? analysis.diagram?.titleText
}

// MARK: - Printing what a real host would do with the frames

func quoted(_ text: String) -> String {
    "\"" + text
        .replacingOccurrences(of: "\n", with: "\\n")
        .replacingOccurrences(of: "\r", with: "\\r") + "\""
}

func describe(_ analysis: PreviewAnalysis) -> String {
    switch analysis.verdict {
    case .complete:
        return "verdict .complete — the whole input parsed"
    case .prefix:
        guard let pending = analysis.pending else { return "verdict .prefix" }
        return "verdict .prefix — pending from line \(pending.startLine) "
            + "(\(quoted(pending.text)) is not in the picture yet)"
    case .unsafe:
        return "verdict .unsafe — nothing newer is safe to draw"
    }
}

func describe(_ diagnostic: ParseDiagnostic) -> String {
    let line = diagnostic.line.map { "line \($0): " } ?? ""
    return "\(diagnostic.severity.rawValue): \(line)\(diagnostic.message)"
}

func describe(_ size: FrameSize) -> String {
    "\(Int(size.width))×\(Int(size.height))pt"
}

// MARK: - The stream

let host = PreviewHost()
let raster = Raster()

print("Preview recipe — MermaidKit #154")
print("")

// A Markdown editor's fenced `mermaid` block, as its chunks arrive. The last
// chunk is a paste: it replaces the whole block with text that does not parse.
var source = ""
let chunks = ["flowchart TD\n", "A --> B\n", "B -->", " C\n", "flowchar TD\nA --> B\n"]

print("Stream — one ask per chunk, no timer:")
for (index, chunk) in chunks.enumerated() {
    if index == chunks.count - 1 {
        source = chunk                     // a paste is just a different string
    } else {
        source += chunk                    // an append is the same string, longer
    }
    let result = await snapshot(of: source, to: host, using: raster)
    let position = "[\(index + 1)/\(chunks.count)] + \(quoted(chunk))"
    if let frame = result.frame {
        print("  \(position) — \(describe(result.asked.analysis))")
        print("      drew frame #\(frame.ticket) \(describe(frame.size)), "
            + "caption: \(frame.caption.map(quoted) ?? "none")")
    } else {
        let visible = await host.visible
        let kept = visible.map { "frame #\($0.ticket)" } ?? "nothing"
        print("  \(position) — \(describe(result.asked.analysis))")
        print("      kept \(kept) on screen")
    }
    // Every snapshot is reported, `.unsafe` included: the frame on screen came
    // from earlier text, and these say why nothing newer replaced it.
    for diagnostic in result.asked.analysis.diagnostics {
        print("      diagnostic: \(describe(diagnostic))")
    }
}

// MARK: - Stream end

// The last snapshot may have been skipped, or its render may still be in
// flight. Only the snapshot knows what is on screen and where a withheld tail
// starts; only `diagnose` speaks for the finished text. A `.prefix` snapshot
// reports just the part it drew, so a final statement that is genuinely wrong —
// or a source the full parse refuses — is missing from its notes. So the
// stream-end report is `diagnose`'s, asked about the exact full input, even
// while the frame on screen comes from earlier text.
print("")
print("Stream end — diagnose the exact full input, whatever is on screen:")
let settled = MermaidParser.analyzePreview(source)
print("  \(describe(settled))")
if let visible = await host.visible {
    print("  still visible: frame #\(visible.ticket) \(describe(visible.size)), "
        + "drawn from earlier text")
}
let finalDiagnostics = MermaidParser.diagnose(source)
if finalDiagnostics.isEmpty {
    print("  diagnostics: none — the parser set nothing aside")
} else {
    for diagnostic in finalDiagnostics {
        print("  diagnostic: \(describe(diagnostic))")
    }
}

// MARK: - A completion that arrives after the author moved on

// Two snapshots in flight: the render asked for while the edge's destination
// was still being typed finishes after the host has already asked about newer
// text. Its ticket is no longer the newest, so it cannot paint — the user's
// text has moved past it.
print("")
print("A render that finishes after the author moved on:")
let earlier = "flowchart TD\nA --> B\n"
let later = await host.ask(earlier)
let newest = await host.ask(source)
if let candidate = later.analysis.diagram,
   let size = await raster.size(of: candidate, metadata: later.analysis.metadata) {
    if let painted = await host.show(size, ticket: later.ticket, caption: nil) {
        print("  ticket #\(later.ticket)'s render finished late: painted "
            + "frame #\(painted.ticket)")
    } else {
        print("  ticket #\(later.ticket)'s render finished late: dropped — "
            + "ticket #\(newest.ticket) is newer")
    }
} else {
    print("  ticket #\(later.ticket)'s render finished late: nothing to draw "
        + "(no raster backend on this platform)")
}
let dropped = await host.supersededCompletions
print("  completions dropped as superseded: \(dropped)")

// MARK: - Skipping the preview: render your own parsed model

// A caller that already has a model — or only ever sees finished text — skips
// the analysis entirely. `parseWithMetadata` returns the diagram and the
// front-matter metadata in one parse; the async render takes both.
print("")
print("Skipping the preview — parse your own model and render it:")
let modelSource = """
---
title: Release path
---
flowchart LR
  Draft --> Review --> Ship
"""
if let parsed = MermaidParser.parseWithMetadata(modelSource) {
    print("  parseWithMetadata → \(parsed.diagram.typeName), "
        + "caption: \(parsed.metadata.title.map(quoted) ?? "none")")
    if let size = await raster.size(of: parsed.diagram, metadata: parsed.metadata) {
        print("  renderImage(diagram:theme:spacing:metadata:) → \(describe(size))")
    } else {
        print("  renderImage(diagram:…) → no raster backend on this platform")
    }
    for diagnostic in MermaidParser.diagnose(modelSource) {
        print("  diagnose: \(describe(diagnostic))")
    }
} else {
    print("  parseWithMetadata returned nil — show the source instead")
}

// MARK: - Errors and notes

// `diagnose` is the whole answer for text that is finished — no preview
// involved. An `.error` means nothing can be drawn (show the source instead);
// a `.note` means it drew, but something the author wrote was set aside (the
// host chooses whether a diagram with parts missing is better than the code).
// Every line number is a position in the text passed in, as the author wrote
// it — a `.prefix` never renumbers them either.
print("")
print("Errors and notes, from diagnose:")
let withTypo = "flowchart TD\n  A --> B\n  @@@\n"
for diagnostic in MermaidParser.diagnose(withTypo) {
    print("  \(describe(diagnostic))")
}
