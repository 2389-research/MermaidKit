# Preview semantics: what a parsed snapshot can promise

**The problem this settles.** A Markdown host that streams Mermaid text asks two
different questions of the same snapshot: *what can I draw right now?* and *is
this what the author wrote?* Today the parser answers only the first, and only
partly. A source that already has statements still parses when the last line is
`B -->` — the unfinished edge is dropped and noted — but the same line alone
fails the whole parse, and the diagnostic points at the header instead of the
unfinished line. A host cannot tell "still arriving" from "wrong", and it must
not show yesterday's prefix as a successful result for today's input.

This note (epic #148, issue #149) fixes the vocabulary and the boundary before
any stable public name is added. It ships a design note plus characterization
tests of today's parser — no new API, no new severity, no change to an
established entry point. #151 implements the one analysis call described below;
#152 adds the flowchart recovery; #153 proves snapshot and final behavior across
dialects and chunk boundaries.

## Boundaries (from #148)

- The host owns the source: it decides when to ask, what to display, and when to
  replace it. The same snapshot must work for appends, edits, deletions and
  pastes, because every analysis is a pure function of the text.
- MermaidLayout returns a parsed candidate, metadata and diagnostics — never
  pixels. MermaidRender can rasterize a model asynchronously without the source.
- Every dialect may use the entry point; only flowchart offers partial recovery
  in this milestone, and only for the constructs its lexer can bound. No
  universal last-line trimming, no invented closing syntax, no second grammar.
- No stream transport, fence detection, timer, UI, retention, session or
  protocol. Swift package only.

## The three verdicts

| verdict | means | `diagram` | `pending` | `diagnostics` |
|---|---|---|---|---|
| `.complete` | This analysis withheld nothing from the input it was given; it is a full parse of that input. | non-nil | `nil` | exactly `diagnose(source)` |
| `.prefix` | A trailing unfinished construct was withheld. The diagram is the parse of everything before it: safe to draw, not final. | non-nil | non-nil | `diagnose` of the drawable part; line numbers stay original |
| `.unsafe` | No diagram can be drawn from this input. Nothing newer is safe to show. | `nil` | `nil` | describe the input; see diagnostic scope |

Invariants, worth testing in #151:

- `verdict == .unsafe` ⟺ `diagram == nil`.
- `verdict == .prefix` ⟺ `pending != nil`.
- `verdict == .complete` ⟺ `diagram != nil && pending == nil`.
- `metadata` is always the value `metadata(in: source)` returns, whatever the
  verdict — metadata describes the source, not the diagram.
- `pending.text` is a suffix of the source byte for byte:
  `source.utf8.count == pending.startUTF8Offset + pending.text.utf8.count`, and
  `String(decoding: source.utf8.dropFirst(pending.startUTF8Offset), as: UTF8.self) == pending.text`.
  Nothing is trimmed, re-wrapped or synthesized.

**What `.complete` does not promise.** `.complete` describes this analysis, not
the author. For flowchart (the only dialect with a boundary table in this
milestone) it additionally carries positive proof that no unfinished tail
remains. For every other dialect `.complete` means only "`parse` succeeded and
no partial recovery was attempted" — those parsers drop a half-written final
statement without a diagnostic (recorded below), so a host must not read
`.complete` as proof that the last statement is finished. Only the host knows
when text stops arriving; that signal belongs to the host's transport, never to
this API.

## Pending text

- Pending starts at the **first unfinished statement in the input** and runs to
  the end of the input. Everything after it is withheld too, even statements
  that happen to parse: they can only be re-read together with a changed tail.
  `pending.text` starts at the first non-whitespace character of that statement,
  so a host keeps its own indentation.
- Pending is expressed against the **unmodified input**: original CRLFs, original
  indentation elsewhere, no `stripMetadata` copy, no line-ending normalization.
  `startLine` is 1-based and counts `\n`, `\r\n` and `\r` each as one break, so
  it points at the line the author sees.
- A statement inside a `;`-separated line can be pending (`…; B -->`): pending
  then starts mid-line and `startLine` is that physical line.
- **Diagnostic scope.** For `.prefix`, diagnostics are `diagnose` of the text
  before `pending.startUTF8Offset` — the same function, exactly scoped. Notes
  about earlier lines keep their severity, line and message untouched; the
  unfinished tail contributes no diagnostic (it is `pending`, not an error); a
  note the drawable prefix itself earns (e.g. a header-only chart's "nothing to
  draw") stands.
- **A still-dangling tail at the end of the stream** is reported as `pending`
  with its text and original line — not as `.error`, and not by reclassifying
  any other note. A host that wants a user-facing message builds it from those
  two fields (`"line 4: 'B -->' is incomplete"`). When the destination arrives,
  `pending` becomes `nil`, the edge appears, and no `diagnose` message changed.
- For `.unsafe`, #151 must name each unfinished statement at its own original
  line with the existing `.note` severity, beside the `.error` that says nothing
  is drawable. Today's generic header-line error is the gap recorded below.

## Where the boundary is (flowchart only)

Unfinished means the lexer can see that a statement has not reached a boundary —
not merely that a host's text ends. A statement that is simply unreadable
(`@@@`) is still today's `.note`, not `pending`, because the parser can justify
"wrong" and cannot justify "unfinished".

| tail the author is typing | how today's lexer ends | preview treatment |
|---|---|---|
| link with no destination — `A -->`, `A ---`, `A -.->`, `A --o`, `A -->\|label\|`, `A & -->` | statement ends in a link; destination segment is empty | `pending` from that statement |
| open quote, node text, pipe label or inline link text at EOF — `A["Ti`, `A -->\|lab`, `A -- text` | lexical scan ends inside a label, not `.statement` | `pending` from that statement |
| open quote that already swallowed earlier complete statements — `A["Hello] --> B` then `B -->` | one unreadable statement running to EOF | `pending` from the opener's line; everything before it (possibly just the header) is the candidate. Today this is a whole-parse failure; #152's prefix rule replaces it |
| unreadable statement that is not a prefix of anything — `@@@` | `.statement`, unreadable | today's `.note`, unchanged |
| empty `&` endpoint — `A --> B &` | parses with a note ("empty '&' endpoint") | not pending: a typo and an unfinished fan look the same |
| unclosed `subgraph` block — `subgraph S` with no `end` | tolerated; the open block is returned in the model | **not** pending in this milestone; documented limitation, not a promise |
| unclosed front-matter fence — `---\ntitle: Hel` | `---` is the header; nothing parses | `.unsafe` — metadata is not diagram text and is never invented |
| unclosed `accDescr {` block | swallows the rest of the source into metadata | not pending in this milestone; documented limitation |

Trailing comments and blank lines are statements the parser reads completely
(`%% …` never contributes), so they never become pending. A CRLF source is
normalized inside the parser, not in `pending.text`.

**Dialects without boundary knowledge** (everything but flowchart) get the
conservative fallback: no partial recovery, no invented pending text. A
successful `parse` is `.complete` (with the caveat above); a failed one is
`.unsafe`; `.prefix` never occurs. The snapshot still works for edits,
deletions and pastes because it is a fresh full analysis each time.

## Today, recorded

Characterization tests in
`Tests/MermaidLayoutTests/PreviewSemanticsCharacterizationTests.swift` pin every
row below; #151/#152 must not change `parse` or `diagnose`, so those rows stay
true. The epic's release-check stream (chunks joined as written):

| snapshot | parse | metadata | diagnostics |
|---|---|---|---|
| `flowchart TD\nA --> B\n` | flowchart TD, nodes A,B, edge A→B | empty | none |
| `…A --> B\nB -->` (with or without trailing `\n`) | same chart as above | empty | `.note` line 3: `couldn't read 'B -->'; left out of the diagram` |
| `…A --> B\nB --> C\n` | nodes A,B,C; edges A→B, B→C | empty | none |
| `…A --> B\nB --> C` (no final newline) | identical to the row above | empty | none |
| `…A --> B\nB --> C\nB -->\|` (invalid final line) | nodes A,B,C; edges A→B, B→C | empty | `.note` line 4: `couldn't read 'B -->\|'; left out of the diagram` |

The gaps this records:

1. **A dangling edge after other content is a plain `.note`** — indistinguishable
   from an ordinary unreadable statement (`@@@` and `B -->` both produce a note,
   at their own lines). Nothing tells a host "unfinished".
2. **A dangling edge that is the only body statement fails the whole parse**:
   `flowchart TD\nA -->` returns `nil` with one `.error` at line 1
   (`recognized 'flowchart' but the body produced no usable content — check the
   type's core syntax`). The unfinished line is never named. Meanwhile the
   header alone (`flowchart TD\n`) parses as an empty chart with a line-1 note
   ("nothing to draw"), so the preview cliff sits between "just the fence" and
   "the first edge started". The design above turns that cliff into a `.prefix`
   with an empty candidate and `pending`.
3. **Dialects without boundaries drop the unfinished tail silently**:
   `sequenceDiagram …\nB->>`, `pie title T\n"a": 1\n"b": ` and
   `classDiagram …\nB <|--` each parse with the complete statements and return
   **no diagnostics at all**.
4. **An unclosed quoted label swallows later lines and fails the whole parse**
   (`flowchart TD\nA["Hello] --> B\nB -->` → `nil`, one `.error` at line 1).
   A plain unclosed `[` folds exactly one following line into the statement and
   reports both at the opening line (`B[Label` + `C --> D` → two `.note`s, both
   line 3, the first with the newline inside its message). A destination must
   arrive on the link's own line: `B -->` + `\n C` gives node C and no edge,
   which is why the release-check's third chunk is `" C\n"`.
5. **An unclosed `accDescr {` block swallows the body**:
   `flowchart TD\naccDescr {\nA --> B` has no nodes, records
   accessibilityDescription `A --> B`, and notes "nothing to draw".
6. **An unclosed `subgraph` is tolerated** and returned in the model with no
   diagnostic, so a block prefix currently looks complete.
7. **Metadata can outlive a failed parse**: `parseWithMetadata` returns `nil`
   when the body fails, so it loses the metadata, while `metadata(in:)` still
   reports it (`---\ntitle: T\n---\nflowchart TD\nA --` → title `T`, body
   failure at line 1). An unclosed front-matter fence has no title at all
   (`---\ntitle: Hel` → error `unknown diagram type '---'`, title `nil`), and a
   closed fence keeps its title while a dangling edge is noted at the original
   line (front matter + line 6). An `accTitle:` statement is stripped without
   shifting the dangling note's line (still line 4).
8. **A pie title is content, not front matter**: `pie title "Hello` keeps the
   literal opening quote as the title (no repair), and `metadata.title` stays
   `nil`. Hosts should caption with `metadata.title ?? diagram?.titleText`.

## Proposed additive API (implemented by #151)

One entry point, one result type, two nested types. Nothing existing changes.

```swift
extension MermaidParser {
    /// One stateless pass over a snapshot a host may still be editing.
    public static func analyzePreview(_ source: String) -> PreviewAnalysis
}

/// A snapshot's parsed candidate, metadata, diagnostics and unfinished tail.
public struct PreviewAnalysis: Hashable, Sendable {
    public enum Verdict: String, Hashable, Sendable {
        /// Nothing was withheld; this is a full parse of the input.
        case complete
        /// `diagram` is safe to display; `pending` is the unfinished tail.
        case prefix
        /// No diagram can be drawn from this input.
        case unsafe
    }

    /// The withheld tail: an exact suffix of the analysed input.
    public struct Pending: Hashable, Sendable {
        /// From the unfinished statement's first non-whitespace character to EOF.
        public let text: String
        /// 1-based line in the unmodified input where `text` starts.
        public let startLine: Int
        /// UTF-8 offset into the unmodified input where `text` starts.
        public let startUTF8Offset: Int
    }

    public let verdict: Verdict
    /// Non-nil exactly when `verdict != .unsafe`.
    public let diagram: MermaidDiagram?
    /// Always `metadata(in: source)`, even when no diagram exists.
    public let metadata: DiagramMetadata
    /// For `.complete`/`.prefix`, `diagnose` of the drawable part (line numbers
    /// stay original); for `.unsafe`, why nothing is drawable.
    public let diagnostics: [ParseDiagnostic]
    /// Non-nil exactly when `verdict == .prefix`.
    public let pending: Pending?
}
```

Sample call site — a host's host-owned refresh, not MermaidKit's:

```swift
func refreshPreview(from text: String) {
    let analysis = MermaidParser.analyzePreview(text)

    if let diagram = analysis.diagram {
        canvas.show(diagram)                        // complete or prefix: safe to draw
    }                                               // nil: keep the last frame

    // Set *and* clear from every snapshot: a settled snapshot clears the
    // status, so the same text reads the same whether it arrived whole or
    // after a partial one.
    status = analysis.pending.map { .typing(line: $0.startLine) }
        ?? .idle                                    // pending.text is not in the picture yet

    // Reported for every verdict, `.unsafe` included: the frame on screen is
    // old, and these say why it was left alone.
    report(analysis.diagnostics)                    // the prefix's notes, or why not

    caption = analysis.metadata.title ?? analysis.diagram?.titleText
}
```

**When the text stops arriving**, report `MermaidParser.diagnose(fullSource)`,
not the last snapshot's `diagnostics`. A `.prefix` snapshot reports only the
part it drew, so a final statement that is genuinely wrong — or a source the
full parse refuses — is missing from its notes. The snapshot answers "what can
I draw"; `diagnose` answers "what does this finished text say".

Metadata behavior:

- `metadata` is populated even when `diagram == nil`, closing the
  `parseWithMetadata` gap recorded above. Front matter and `accTitle`/`accDescr`
  are never invented and never moved into `pending`.
- Dialect titles (`pie title …`, gantt, timeline, …) stay on the model as
  `MermaidDiagram.titleText`, because they are content; they are not
  front-matter metadata and `metadata.title` stays `nil` for them.
- `parse`, `parseWithMetadata`, `diagnose` and `metadata(in:)` keep their
  current behavior and return types. `analyzePreview` is the only new call.

### API-stability review (CONTRIBUTING §API stability stance)

- Additive only: one static entry point, one public struct, two nested types.
  No change to `MermaidParser.parse`/`diagnose`/`metadata(in:)`, no new
  `MermaidDiagram` case, no change to `ParseDiagnostic.Severity` or to any
  message.
- `PreviewAnalysis.Verdict` is a new enum, so no consumer's exhaustive switch
  over an existing model enum changes. All new properties are `let`; new
  conformances are on new types.
- `Hashable, Sendable` are useful for tests and hosts; the type is deliberately
  **not** `Codable` — `SceneWire` remains the only versioned wire contract.
- This is a minor-release addition under the stable-API policy: established
  entry points untouched, existing behavior untouched, only new names.

## What each follower inherits

- **#151** implements `analyzePreview` with one parse pass plus the flowchart
  boundary table; it must not change `parse` or `diagnose`. The characterization
  tests above stay green unchanged. **Shipped**, settling these details for what
  follows:
  - one shared pass (`MermaidParser.sourceAnalysis`) now backs `parseWithMetadata`,
    `diagnose` and `analyzePreview`, so a chart is parsed once per call instead
    of once for the diagram and again for the notes; `parse`/`diagnose` output
    is byte-identical, `PreviewAnalysisTests.testASnapshotParsesItsChartOnce`
    counts the parses.
  - `.prefix` and `Pending` are declared as settled, but **#151 produced
    neither**: an unfinished flowchart tail stayed `.complete` + today's
    `.note` when a chart drew, and `.unsafe` when nothing did. #152 now returns
    `.prefix` + `pending` for exactly those tails and changes nothing else.
  - for `.unsafe`, the rejected snapshot reports `diagnose`'s error *and* one
    `.note` per statement the source ends inside, at its own line:
    `unfinished statement 'A -->'; the source ends before it does`. Detection
    is the lexer's open-label mode (`joinedFlowchartLines`'s `unclosed`) plus a
    masked-syntax link check, so `@@@` and `A --> B &` are still ordinary notes,
    and every non-flowchart dialect still claims no tail.
  - `metadata` is `metadata(in: source)` verbatim, including its reading of a
    CRLF front-matter fence as written (`---\r` is not `---`), where
    `parseWithMetadata` finds the title; the divergence is pinned in
    `testMetadataFollowsMetadataInAcrossACRLFFrontMatterFence` rather than
    settled inside the snapshot call.
- **#152** only changes what `analyzePreview` returns for unfinished flowchart
  tails: `.prefix` + `pending` instead of today's note/failure. The recorded
  `parse`/`diagnose` rows remain the baseline.
- **#153** replays the release-check stream across dialects and chunk
  boundaries, including the no-newline final line and the invalid final line.
  **Shipped** as
  `Tests/MermaidLayoutTests/PreviewSnapshotRegressionTests.swift`, which holds
  the three verdicts above to one testable rule at every boundary: whatever a
  snapshot says is drawn must be `parse` of the text it actually drew, and its
  notes must be `diagnose` of that same text. It replays `flowchart TD\nA --> B\n`
  + `B -->` + ` C\n` whole, as its three authored chunks, line by line, eight
  characters at a time and one character at a time (equal text ⇒ equal
  snapshot, and nothing already drawn is replaced while the destination
  arrives); splits a CRLF between `\r` and `\n`; walks multi-byte labels so the
  tail's offset is proved to be a UTF-8 offset and its line the author's; checks
  the no-newline final line, every deletion back to nothing, replacement and a
  header typo; runs all 30 family fixtures complete, line by line, and with a
  dangling link appended, where only flowchart may claim a tail; pins the
  no-candidate, empty-candidate, mid-line-`;`, nested-subgraph, multiline-label
  and recorded-limitation cases; and refuses both caps at their exact boundary.
  No defect was found in #151/#152's behavior, so it changed none of it.
- **#155** (outside this milestone) may measure incremental state; none of the
  names above depend on it.
