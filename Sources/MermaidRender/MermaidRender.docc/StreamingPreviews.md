# Streaming Previews

Draw a diagram while its source is still being written — without MermaidKit
knowing anything about your stream.

## The split

A host that previews Mermaid text owns the things this package deliberately
does not: when to ask, which frame is on screen, and what to do when a render
finishes after the author has moved on. MermaidKit returns a **parsed
candidate**, never pixels and never a session:

- `MermaidParser.analyzePreview(_:)` answers *one* question about *exactly* the
  text you hand it: what can be drawn from this input, what metadata it carries,
  what the parser set aside or refused, and which unfinished tail it withheld.
  Nothing is remembered between calls, so an append, an edit, a deletion and a
  paste need no bookkeeping.
- ``MermaidRenderer/renderImage(diagram:theme:spacing:metadata:)`` rasterizes
  that candidate off the calling thread. It never re-parses, and it propagates
  cancellation.

There is **no required debounce interval**. A snapshot is a function of the
string, so asking on every keystroke is correct (and cheap: parse is
sub-millisecond for every type except flowchart); asking every 250 ms is
equally correct. That policy is yours.

## The recipe

The whole host, minus your canvas: a source buffer, a current frame, and a
ticket that decides what may replace it. The compiled, runnable version of this
recipe is `Sources/preview-recipe/main.swift` — `swift run preview-recipe`.

```swift
import MermaidLayout
import MermaidRender

actor PreviewHost {
    struct Frame: Sendable {
        let ticket: Int
        let caption: String?
        let size: CGSize          // whatever your canvas needs
    }

    private(set) var visible: Frame?
    private(set) var latestTicket = 0

    /// The ticket is taken BEFORE the render starts, so a slow render can never
    /// outrank a newer request.
    func ask(_ text: String) -> (ticket: Int, analysis: PreviewAnalysis) {
        latestTicket += 1
        return (latestTicket, MermaidParser.analyzePreview(text))
    }

    /// A completion may paint only while it is still the newest request.
    func show(_ size: CGSize, ticket: Int, caption: String?) -> Frame? {
        guard ticket == latestTicket else { return nil }     // stale: do nothing
        let frame = Frame(ticket: ticket, caption: caption, size: size)
        visible = frame
        return frame
    }
}

func snapshot(_ text: String, into host: PreviewHost) async {
    let (ticket, analysis) = await host.ask(text)

    // Set *and* clear from every snapshot: a settled snapshot clears the
    // status, so the same text reads the same whether it arrived whole or
    // after a partial one.
    status = analysis.pending.map { .typing(line: $0.startLine) } ?? .idle

    // Report every snapshot, `.unsafe` included: the frame on screen came from
    // earlier text, and these say why nothing newer replaced it.
    report(analysis.diagnostics)

    // Nothing drawable (`.unsafe`): keep the frame already on screen — the
    // diagnostics above have already said why.
    guard let candidate = analysis.diagram else { return }

    // Metadata rides along: the front-matter `title:` becomes the caption band,
    // `accTitle:`/`accDescr:` lead the accessibility description.
    guard let image = await MermaidRenderer.renderImage(
        diagram: candidate, theme: theme, spacing: .regular,
        metadata: analysis.metadata) else { return }

    _ = await host.show(image.size, ticket: ticket,
                        caption: analysis.metadata.title ?? candidate.titleText)
}
```

Five rules make it hold together:

- **Ask about the buffer you have.** The host keeps the source string; the
  analysis is asked about that same string. There is no "apply this chunk" call
  and no incremental state to keep consistent.
- **`diagram != nil` means safe to draw.** A `.prefix` verdict draws the
  *prefix* — the last statement is not in the picture yet, and
  `analysis.pending` says where it starts (its text, 1-based line and UTF-8
  offset, as an exact suffix of your input) so you can render "still typing"
  however you like.
- **`diagram == nil` means keep the frame.** Never blank the canvas because an
  edit went through an invalid state; the last good diagram stays until
  something newer is safe.
- **Check the ticket at completion, not at request.** Two asks can be in flight
  at once (fast typing, a large diagram). The older completion must not paint;
  compare its ticket against the newest ask's and drop it.
- **Set and clear the typing status from `pending`.** `pending` is the whole
  statement of "still arriving": non-nil sets the status, nil clears it. That
  is why a complete snapshot has to clear it — otherwise the last half-written
  statement keeps a "typing" label after its destination has arrived.

## On stream end

The last snapshot may have been skipped, cancelled, or still be rendering.
When the text stops arriving, report the diagnostics of the exact full input
with `MermaidParser.diagnose`, not the last snapshot's `diagnostics` — a
`.prefix` snapshot reports only the part it drew, so a genuine error on the
very last line (or a source the full parse refuses) is missing from its notes:

```swift
report(MermaidParser.diagnose(fullSource))   // about the exact text the author ended with
```

The snapshot still answers "what is on screen and where the withheld tail
starts"; `diagnose` answers "what does this finished text say". That is the
difference between "the picture is a prefix of what you wrote" and "the picture
is old and this is why": a dangling statement, a typo'd header, an over-cap
source, all reported at their own line.

## Skipping the preview

A caller that only ever sees finished text — or that already holds a model —
skips the analysis entirely:

```swift
if let parsed = MermaidParser.parseWithMetadata(source) {
    let image = await MermaidRenderer.renderImage(
        diagram: parsed.diagram, theme: theme, metadata: parsed.metadata)
    show(image, caption: parsed.metadata.title ?? parsed.diagram.titleText)
}
```

`parseWithMetadata` returns the diagram and the front-matter metadata from one
parse. It has no verdicts and no `pending`: for unfinished text the parse either
succeeds with the unfinished statement dropped, or fails. That is the right
answer for finished text and the wrong one for a stream.

## What the diagnostics mean

- **`.error`** — nothing can be drawn from this text. Show the source.
- **`.note`** — it drew, but something the author wrote was set aside (a
  flowchart statement that couldn't be read, a header that only begins with a
  type's name, an unclosed bracket whose following line was read as label
  text). The diagram is still valid; whether a diagram with parts missing beats
  the code is your call.
- **`.info`** — styling the renderer ignores on purpose (`classDef`, `style`,
  `click`…). Only reported by `diagnose(_:includeIgnoredStyling: true)`, so a
  host that treats a `.note` as "show the source instead" never sees one by
  accident.

Line numbers are positions in the text you passed in, exactly as the author
wrote it. A `.prefix` never renumbers them: the diagnostics describe the text
before the withheld tail, at its original lines.

## Recovery limits

Partial recovery is deliberate, narrow and honest:

- **Flowchart only.** It is the one dialect whose lexer can see that a statement
  did not reach a boundary — a link with no destination (`A -->`,
  `A -.->`, `A -->|label|`) or an open label (`A["Ti`, `A -- text`). Those become
  `pending`. Everything before the tail is the candidate.
- **Every other dialect** never returns `.prefix`: a snapshot is `.complete`
  when `parse` succeeded and `.unsafe` when it didn't. Those parsers drop a
  half-written last statement without a diagnostic, so `.complete` there means
  "this analysis withheld nothing", not "the author has finished".
- **Never repaired.** No closing syntax is invented, nothing is trimmed or
  re-wrapped, and a statement the parser can't read is a `.note` rather than a
  tail — "wrong" is provable, "unfinished" is not. An unclosed `subgraph`, an
  unclosed `accDescr {` block and an unclosed front-matter fence are documented
  limitations, not tails.

## No incremental layout guarantees

Every snapshot is a full parse → layout → render of the text it was given. Two
snapshots that share a prefix are not promised the same geometry: adding a node
can re-rank a layered chart, a longer label can move neighbours, and a
type/theme/spacing change re-lays everything out. Layout is stable *for equal
input* (the same source, theme and spacing render identically), which is what a
host needs to avoid flicker while nothing changes — but do not animate between
two snapshots as if geometry were continuous, and do not cache geometry across
edits.

Incremental layout for a streaming source is out of scope; if it arrives it will
be a new, separately named API.
