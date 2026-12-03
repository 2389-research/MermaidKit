# MermaidKit — Product Data

This is a data specification for downstream consumption (marketing, design,
documentation). It records what MermaidKit is and what it does, with claims
backed by tests, docs, or CI-generated images. It deliberately contains no
taglines and makes no visual or format decisions for those surfaces.

Feature groups are labeled **G1–G12** and referenced by shorthand throughout.

---

## Identity

| Key | Value |
| :--- | :--- |
| Name | MermaidKit |
| Definition | A native Swift library that parses, lays out, and renders [Mermaid](https://mermaid.js.org) diagrams. The diagram source is the input; the library produces typed models, pure geometry (a scene IR), and drawn images and PDF — natively on Apple (CoreGraphics/CoreText), Linux (Silica/Cairo), Android (Kotlin `Canvas`/Skia), Windows/.NET (SkiaSharp), WebAssembly, and Flutter (Dart), from one platform-free layout core. No JavaScript, no WebView, no Mermaid.js. |
| Status | **2.11** — stable public API (the 1.0 entry points are frozen; model/layout field changes are semver-major). Latest tag `v2.12.0`. Since 1.0, additive except new `NodeShape` cases (1.2.0, 2.4.0), which break exhaustive switches outside the package: alternate front-ends (Graphviz DOT, Dippin, SQL DDL, and a `git log` → gitgraph front-end) and DOT export (**G10**), a platform-free `RenderScene` render IR with standalone SVG export for all 30 types (**G12**), a terminal renderer (**G11**), diagram narration (**G6**), new flowchart node shapes and link styles, `@{ shape }` data and opt-in grid snapping (**G2**), Dynamic Type text scaling on every platform (`DiagramSpacing.textScale`, `mmk_scene_json_options`), oversized-diagram scale-to-fit, flowchart parsing checked against mermaid.js's own parser (`;` statements, entities, quoted labels, multi-line labels, `diagnose` notes for what a chart left out, statement-stream radar, last-colon treemap values, negative-pie notes, zero-value sankey rows, empty quadrant grids), opt-in styling-ignored diagnostics (`diagnose(_:includeIgnoredStyling:)`, `.info` severity), a theme font family (`DiagramTheme.fontFamily`), format-aware attachment/narration entry points, and — over the platform-free `RenderScene`/`SceneWire` contract — native renderers on Android (Kotlin `Canvas`), Windows/.NET (SkiaSharp), WebAssembly, and Flutter, plus a bare-surface RGBA raster. Apple rendering is dependency-free; Linux/Silica is behind the `LinuxRaster` package trait (so no-trait consumers keep a Silica-free graph); `MermaidLayout` is platform-free. |
| Repository | github.com/2389-research/MermaidKit |
| Platforms | Rendering: Apple — macOS 14+, iOS 17+, Mac Catalyst 17+, visionOS 1+ (CoreGraphics/CoreText); Linux (Silica/Cairo); Android (Kotlin `Canvas`/Skia via JNI); Windows/.NET (SkiaSharp); WebAssembly; Flutter (Dart `CustomPainter`); plus a bare-surface RGBA raster (framebuffer/SDL). Geometry (`MermaidLayout`): platform-free — builds and tests on any swift-corelibs-foundation target. |
| Language / runtime | Swift 6 (`swift-tools-version: 6.2`, strict concurrency; the Silica backend's transitive graph sets a Swift 6.2 / Xcode 26 floor). Drawing via CoreGraphics/CoreText on Apple, Silica/Cairo on Linux. Zero JavaScript at runtime; local-only. |
| Rendering | Native geometry pipeline: parse → layout → common scene IR → draw. The layout core and scene IR are platform-free; each platform supplies only the draw surface (CoreGraphics, Silica/Cairo, Android/Skia `Canvas`, SkiaSharp, Flutter `Canvas`, or SVG). No web view, no headless browser, no Mermaid.js. |
| Dependencies | Zero third-party packages on Apple. On Linux the render backend adds Silica (Cairo/FontConfig); `MermaidLayout` depends on nothing. |
| Coverage | **30 distinct diagram types** (`MermaidDiagram` enum, 30-branch parser dispatch, 30-row README matrix, 30 fixtures). |
| Verification | 622 package tests on macOS, 0 failures (4 intentionally env-gated skips). On Linux, 584 tests run in a `swift:6.2` container (2 skipped) — the `MermaidLayout` and `MermaidKitC` suites, the cross-platform `MermaidRender` tests, and the Silica render smoke tests (all 30 fixtures render). |
| Origin | Built so that a diagram's source of truth stays the Mermaid text — parsed, laid out, and drawn natively in a Swift app — with layout judged by machine-checkable geometry rather than pixels, and with no runtime dependency on a JavaScript engine or web view. Consumed by the Quoin markdown editor as a first-party engine. |

---

## Target Audiences

| Audience | Job to be done | Features that matter most |
| :--- | :--- | :--- |
| App developers (Apple platforms) | Render Mermaid diagrams natively in a SwiftUI/AppKit/UIKit app without bundling a web view or JS engine | G1, G5, G6 |
| Markdown / document tools | Embed diagrams as native attributed-string attachments or PDF, matching the host's light/dark theme | G5, G7 |
| Technical & docs authors | Cover a broad diagram vocabulary (flowcharts, sequence, class, ER, state, charts, and more) from plain text | G1, G2, G3 |
| Layout / graph-drawing engineers | Reuse a platform-free, deterministic layout engine with a geometry linter, without any UI | G2, G4, G7 |
| Accessibility-minded teams | Ship diagrams with deterministic, content-bearing alt text and honest degradation | G3, G6 |
| CI / quality engineers | Judge diagram-layout changes by a semantic scene diff and lint deltas, not brittle pixel comparisons | G4, G8, G9 |
| AI / agent workflows | Generate Mermaid text and get a faithful native render, or reason over the scene IR + lint report programmatically | G3, G4, G7 |

---

## Feature Groups

### G1 — Diagram coverage

Thirty distinct diagram types, one dense fixture and one DocC-referenced render
per type. Support matrix in `README.md`; gallery in `docs/GALLERY.md`.

| Feature | Specific |
| :--- | :--- |
| Type count | **30 types** — the `MermaidDiagram` enum has 30 cases (`MermaidParser.swift`), matched by a 30-branch `parse` dispatch, a 31-keyword header vocabulary (`flowchart`+`graph` alias one type), and 30 `.mmd` fixtures. |
| Graph diagrams | flowchart (`flowchart`/`graph`), sequence, class, entity-relationship (`erDiagram`), state (v2), gitGraph, C4 (`C4Context`/`C4Container`/…), requirement, zenuml, block (`block-beta`), architecture, swimlane, eventmodeling. |
| Charts & data | pie, xychart, quadrant, radar, sankey, packet, treemap, venn. |
| Trees & hierarchies | mindmap, kanban, treeView, ishikawa (fishbone), cynefin, wardley. |
| Timeline & process | gantt, timeline, journey. |
| Per-type depth | Each type parses its real syntax, not a stub — e.g. sequence supports typed participants, `box` groups, 10 arrow tokens (including bidirectional `<<->>`/`<<-->>`), nested combined fragments (loop/alt/opt/par/critical/break) + activation bars + create/destroy + autonumber; class supports 7 relation kinds (generics like `Box~T~` read `Box<T>`, as in mermaid); ER supports four cardinalities and identifying/non-identifying relations. |
| Header nuances | `stateDiagram` matches both bare and `-v2`; `C4*` matches on the `C4` stem; `-beta` types match on their stem; `block-beta` requires its full header. |

### G2 — Flowchart layout engine (layered / Sugiyama)

The flagship. A pure-geometry, industry-standard layered pipeline. Documented in
`DiagramLayoutFlowchart.swift` and `README.md`; the `flowchart.mmd` fixture
literally diagrams the pipeline.

| Feature | Specific |
| :--- | :--- |
| Pipeline | Cycle-safe layer assignment → dummy-node channels for long edges → barycenter crossing-minimization → Brandes–Köpf cross coordinates → orthogonal edge routing → edge-label space reservation. |
| Layer assignment | **Network simplex** (Gansner et al. — minimum total edge length), the ELK Layered / Graphviz-dot default, with longest-path as both the initial feasible seed and the fallback at the iteration cap (`DiagramLayoutLayering.swift`). |
| Cycle / back-edges | Back-edges are detected and stripped before layering (which requires an acyclic graph), then routed on the opposite side; long edges (forward or back) get dummy-node chains so they route between nodes, not through them. Regression-pinned by `BackEdgeReproTests`. |
| Subgraph clusters | Recursive: each subgraph's interior is laid out as its own flowchart, wrapped in box chrome, with inner `direction` honored and LCA-based edge re-parenting; an edge may name a subgraph id and attach to the group border (no phantom node). If laying a subgraph out as one box in one row would make an edge on no cycle point back up (an edge leaves it and a path comes back in), it is laid out with its parent's nodes instead, as mermaid's is: its box spans the rows its members take, nothing else lies inside it, it takes its parent's direction, and its own loop (`S --> S`) goes round its box. Charts without such a subgraph lay out exactly as before. |
| Node shapes | 14 — rectangle `[ ]`, rounded `( )`, stadium `([ ])`, diamond `{ }`, circle `(( ))`, double circle `((( )))`, cylinder `[( )]`, hexagon `{{ }}`, subroutine `[[ ]]`, parallelogram `[/ /]` and `[\ \]`, trapezoid `[/ \]` and `[\ /]`, asymmetric `> ]`; also reachable through `id@{ shape: … }` by mermaid's names and aliases. Named shapes without a case (`doc`, `bolt`, …) draw as rectangles with their label intact. |
| Directions | TD / LR / BT / RL. |
| Grid | `DiagramLayoutLinter.gridAlignment` measures how much of a box-family layout sits on a 4px grid (per-type floors in `GridAlignmentTests` only rise); `DiagramSpacing(gridSnap:)` opts a flowchart into snapping — boxes only grow, edge endpoints re-anchor to the snapped borders. |
| Edge model | optional `\|label\|`, dashed (`-.->`), thick (`==>`), invisible (`~~~`, laid out but not drawn), arrow/no-arrow (`---`), bidirectional (`<-->`), circle and cross heads (`--o`, `x--x`), and a length (`--->` spans two ranks, up to 10, and 100 extra ranks a chart); edge IDs parse without minting phantom nodes. |
| Determinism | Model-order tie-breaks throughout, so the same source yields byte-identical geometry across runs (`StabilityTests`). |

### G3 — Parsing fidelity & robustness

Faithful parsing with a "degrade, never break" contract. Parser in
`MermaidParser*.swift`; enforced by `ParserHonestyTests`, `AdversarialInputTests`,
`ParseDiagnosticsTests`.

| Feature | Specific |
| :--- | :--- |
| Front matter | A leading `---`…`---` YAML block is stripped before any dialect parses; top-level `title:` captured, other keys (`config:`, `theme:`, …) tolerated and ignored. |
| Accessibility directives | `accTitle`/`accDescr` (single-line and block `accDescr { … }`) captured into `DiagramMetadata`, removed from the body so they never become nodes; readable without a full parse via `MermaidParser.metadata(in:)`. |
| Node re-declaration | Mermaid-faithful: a later *explicit* shape/label wins; a later *bare* reference does not clobber an earlier shape (pinned in `ParserHonestyTests`). |
| Degrade, never break | An unknown dialect returns `nil` (hosts show the fenced source; `diagnose` explains why). Styling/interaction directives (`%%{init}%%`, `classDef`/`style`/`click`, `:::class`, `%%` comments) are ignored, never fatal. |
| Diagnostics | `MermaidParser.diagnose` reports empty/oversized/comment-only source, recognized-header-but-empty-body, and Levenshtein "did-you-mean" header suggestions, with correct line numbers; for a flowchart that parses, a `.note` for each statement it left out (an unreadable line, a stray `end`, an unknown direction). |
| Adversarial safety | The full parse→layout→scene→lint pipeline is run on empty input, every header with no body, garbage bodies, RTL/Arabic/unicode, 100k-char labels, 120-level nesting, and hostile numbers (`inf`/`nan`/`1e308`/`Int.max`) — asserting it returns without crashing, hanging, or trapping. |
| Input caps | mermaid.js-parity guards: `maxTextSize` 50,000 chars (whole source), `maxEdges` 500 (flowcharts, including DOT/Dippin input); link length capped at 10 per link (`MermaidParser.maxLinkLength`) and 100 extra ranks per chart (`DiagramLayoutEngine.maxExtraRanks`); oversized input is rejected or clamped fast. |

### G4 — Geometry-not-pixels linting & scene diff

The distinctive quality thesis: judge layout by a common scene IR's invariants,
not by pixels. `DiagramScene.swift` (linter), `DiagramSceneDiff.swift` (diff);
design in `SceneGeometryAndLinting.md`.

| Feature | Specific |
| :--- | :--- |
| Common scene IR | Every laid-out diagram lowers to one `DiagramScene` (nodes, edges as polylines, labels, containers) via `DiagramScene.lower(_:measure:)` — the level at which invariants are checked. |
| Linter — errors | `edge-occludes-node` (a wire crossing a box interior), `edge-endpoint-detached`, `edges-doubled`, `edge-end-hooked` (a route bending within an arrowhead of a node), `nodes-overlap`, `off-canvas`, `edge-cuts-label` (a foreign edge slicing label text), `label-on-fixture`, `label-crowds-edge` and `label-cut-by-own-edge` (edge-label placement), `mark-escapes-plot` (a series leaving a dominant chart plot). Measured with real (Liang–Barsky) geometry and injected text metrics, not bounding-box guesses. |
| Linter — warnings | `labels-overlap`, `label-over-node`, `edge-under-label`, `edge-crossings` (beyond a `max(2, edges/3)` budget). |
| Scene delta | `SceneDelta` reports moved/added/removed nodes (with displacement vectors), rerouted edges, and canvas resize, with a one-line human summary (e.g. `+2 nodes · 3 nodes moved (max 14pt)`). |
| Lint delta / verdict | `LintDelta` reports which violations a change cleared vs introduced and returns a verdict — `✓ fixed`, `✗ regressed (+N errors)`, `↓ improved`, or `= no error change` — the machine-readable "did this change help?" signal, above a pixel pdiff. |

### G5 — Native rendering

Drawing of the scene with one theme value re-skinning every type — CoreGraphics/
CoreText on Apple (macOS 14+, iOS 17+, Mac Catalyst 17+, visionOS 1+), Silica (Cairo/FontConfig)
on Linux — the `MermaidRender` target. Both share the layout and per-type
draw code, so a new diagram type reaches every Apple/Linux surface at once; the
platform-free `RenderScene` (**G12**) carries the same scene to the Android,
Windows/.NET, WebAssembly, and Flutter renderers.

| Feature | Specific |
| :--- | :--- |
| Image output | `MermaidRenderer.image(source:theme:spacing:)` returns a platform image (NSImage/UIImage); an async, cancellable `renderImage(...)` renders off the main thread. NSCache-backed render cache (~64 MB). |
| Text-view embedding | `attachmentString(source:theme:)` returns a single-attachment `NSAttributedString` for markdown editors and text views. |
| PDF export | `pdfData(source:theme:spacing:)` renders resolution-independent single-page vector PDF, reusing the exact same draw plan as the raster path. |
| SwiftUI view | `MermaidView` follows the environment color scheme, scales down (never up), degrades unparsable source to a monospaced source card, and exposes an accessibility label. |
| Theming | One `DiagramTheme` value (ink, secondary/tertiary text, canvas, accent, hairline, a six-hue categorical palette, `prefersDark`) re-skins all 30 types; `init(prefersDark:)` presets light/dark. |
| Spacing presets | `DiagramSpacing` density knob — `.regular`, `.compact` (0.75×), `.comfortable` (1.35×) — the tightest preset (`.compact`) is proven occlusion-free on the class and flowchart fixtures, and the presets proven to order canvas area (`DiagramSpacingTests`). |
| Text size | `DiagramSpacing.textScale` (0.5–3) lays labels out at a Dynamic Type size, growing boxes, rows, label gaps and canvases with the text; 1 is byte-identical to no scaling. Lines, arrowheads and markers keep their weight. Honored by every entry point that takes a spacing (renderers, `RenderScene`, the headless `layout(_:measure:spacing:)` engines, `DiagramScene.lower(_:measure:spacing:)`), and part of the cache fingerprint. `MermaidView` follows `dynamicTypeSize`; across the C ABI it's `mmk_scene_json_options`, so Android (`Configuration.fontScale`), Flutter and Windows take it too. Every fixture lints clean and its drawn text fits from xSmall to AX2, and text scales exactly once on every path (`TextScaleTests`, `DiagramSpacingTests`, `RenderSceneTests`, `MermaidKitCTests`). |
| Oversized diagrams | Image and PDF output is capped at 4000pt per edge (`DiagramRenderer.maxCanvasEdge`). Content past the cap — a long flowchart, or any diagram at a large `textScale` — is **scaled to fit**: the render plan shrinks by one factor (aspect ratio kept, pad unchanged) so the diagram still draws, smaller, instead of every raster/PDF entry point returning nil for a source `svg()` renders fine. Content inside the cap renders unscaled, and the SVG path is untouched (`OversizedRenderTests`). |

### G6 — Accessibility

Deterministic, content-bearing alt text from the typed model, wired into every
render path. `MermaidAltText`; `AltTextTests`, `DiagramMetadataTests`.

| Feature | Specific |
| :--- | :--- |
| Alt text | `MermaidAltText.describe(_:)` produces one deterministic sentence per type from the models (not geometry): leads with the type, states honest counts, then names leading content (long lists truncate — typically to 6, pie slices to 4 — + "and N more"). All 30 types handled. |
| Narration | `MermaidAltText.narrate(_:)` gives a step-by-step *walkthrough* (a richer companion to `describe`'s one-liner): it follows a flowchart's edges through its decisions, reads a state machine from its initial state, spells out an ER schema's cardinalities, and replays a sequence message by message; every other type falls back to `describe`. Deterministic and length-bounded; mirrors `describe`'s API (`narrate(_:)`, `narrate(_:metadata:)`, `narrate(source:)`). |
| Author words first | `describe(_:metadata:)` prepends the author's `accTitle`/front-matter `title` and `accDescr`, then the generated structural summary — author intent first, always backed by honest counts. |
| Wired everywhere | `MermaidView`'s accessibility label, the embedded image's description, and `MermaidRenderer.altText(source:)` all use it; it survives the render-cache round-trip. |

### G7 — Platform-free engine & interop

`MermaidLayout` is a UI-free, dependency-free engine: parse, layout, scene IR,
and linting, with text measurement injected. DocC: `HeadlessLayout.md`.

| Feature | Specific |
| :--- | :--- |
| MermaidLayout | Parse → typed models → per-type layout → scene IR → geometric linter, with zero AppKit/CoreGraphics-drawing imports. Builds and tests on Linux (swift-corelibs-foundation). |
| Injected measurement | Layout refuses to know about fonts: a `DiagramTextMeasurer` closure is the sole text-metrics seam, so the same measurer feeds layout, lowering, linting, and drawing — geometry sees exactly what the renderer paints. |
| Public seams | `MermaidParser.parse`, `DiagramLayoutEngine.layout(_:measure:spacing:)`, `DiagramScene.lower`, `DiagramLayoutLinter.lint`/`.delta`, `MermaidAltText.describe` — each usable without any renderer. |
| Interop by construction | Because the input is Mermaid text and the output is a typed model + inspectable scene IR + lint report, any tool that emits Mermaid drives MermaidKit, and any tool can reason over the geometry programmatically. |
| Compilation-target research | `docs/notes/ir-compilation-targets.md` explores lowering the same IR to targets beyond NSImage/UIImage. The Linux/Silica backend (`docs/notes/linux-rendering-via-silica.md`) was the first realized instance; the platform-free `RenderScene` IR + SVG backend (**G12**) is the second; the Android (Kotlin `Canvas`), Windows/.NET (SkiaSharp), WebAssembly, and Flutter renderers reuse the same seam. |

### G8 — Fidelity & determinism guarantees

Named properties with dedicated tests, run on every CI build.

| Feature | Specific |
| :--- | :--- |
| Draw-vs-scene conformance ratchet | Every text rect the renderer paints must be covered by a scene node/label; per-type uncovered-chrome ceilings can only ratchet *down*, so new uncovered text fails the build (`DrawSceneConformanceTests`, over all 30 fixtures). |
| Deterministic layout | The same source yields identical geometry across repeated layouts in a process; the layered family (flowchart etc.) is order-stable via model-order tie-breaks. A same-width rename moves nothing; appending a leaf has bounded blast radius (`StabilityTests`). |
| Cross-process determinism gate | A CI step (`scripts/check-determinism.sh`, `DeterminismSignatureTests`) renders every fixture in two fresh processes with randomized hashing and diffs the signatures — catching any hashed-collection iteration order that leaks into geometry (the bug behind the now-closed issue #1). The gate covers both the raster path and the `RenderScene`/SVG path (**G12**). |
| Straight spines | Brandes–Köpf balancing plus model-order tie-breaks keep single-parent chains straight (`ChainAlignmentTests`). |
| Geometry linting in CI | Every fixture lints clean over exact geometry on every run (`LayoutLintTests`); the `edge-cuts-label` invariant has its own suite. |
| Platform-free contract | The Linux CI job proves `MermaidLayout` builds and tests without CoreGraphics (the guard that caught a `CGVector` portability break) — and now also builds + renders `MermaidRender` via Silica. |

### G9 — Engineering & verification

| Feature | Specific |
| :--- | :--- |
| Test suite | 622 package tests, 0 failures (4 intentionally env-gated skips: doc-image generation, single-type lint, the cross-process determinism-signature dump, and the mermaid.js oracle dump). 541 layout tests, 65 render tests, 16 MermaidKitC tests. Flowchart parsing is also checked against mermaid.js's own parser by `scripts/check-mermaid-oracle.sh` in CI: 1,330 of 1,588 charts agree, and no chart may read worse than its recorded baseline. |
| Cross-platform | 584 tests green on Linux (`swift:6.2` container, `--traits LinuxRaster`, 2 skipped): the `MermaidLayout` and `MermaidKitC` suites, the cross-platform `MermaidRender` tests, and the Silica render smoke tests (all 30 fixtures render). `MermaidLayout` still builds on bare swift-corelibs-foundation with the default (Silica-free) graph, so the platform-free contract stays compiler-enforced. |
| Dependency policy | The Silica/Cairo Linux render backend is behind the `LinuxRaster` package trait (default OFF). A `from:`-pinned consumer resolves a Silica-free graph on every platform — no unstable branch dependency, no Cairo/PureSwift stack fetched on Apple. Linux users opt in with `traits: ["LinuxRaster"]`. |
| CI | `test` (macOS): `swift build` + `swift test` on Xcode 26, plus a compile-only iOS-Simulator guard (a UIKit branch with no test host that must always compile) and the cross-process determinism gate (`scripts/check-determinism.sh`). `linux`: installs Cairo/FontConfig, then `swift build --traits LinuxRaster` + `swift test --traits LinuxRaster`, and a `swift build --target MermaidLayout` proving the default Silica-free graph builds. Further `ci.yml` jobs build and test the Android (Kotlin renderer, emulator + JNI, release AAR), Windows/.NET (SkiaSharp + P/Invoke), pi-canvas (Linux + SDL) and Flutter (Dart renderer, FFI) backends; `conformance.yml` gates byte-identical output on macOS, Linux, WebAssembly/WASI and Windows. |
| Parser honesty | `ParserHonestyTests` (57 tests) pins that syntax once silently dropped or mangled now parses faithfully; `AdversarialInputTests` (11) that hostile input never crashes. |
| Benchmarks | `RenderBenchmarks` is a correctness smoke: every fixture must parse, render, and rasterize (it forces the deferred CoreGraphics draw). It makes **no wall-clock assertion** — timing gates flake under CI load, so performance never gates a merge. The per-type millisecond table is opt-in (`BENCH_TABLE=1 swift test --filter RenderBenchmarks`) and lives in `docs/notes/performance.md`. |
| Documentation | DocC catalogs for both targets (8 articles) plus `README.md`, `docs/GALLERY.md`, and preserved design memos in `docs/notes/`. |

### G10 — Alternate front-ends & DOT interchange

MermaidKit is no longer Mermaid-only. Four additional front-ends parse into the
same IR and render through the same layout and every backend; a DOT exporter
closes the loop. `DOTParser.swift`, `DippinParser.swift`, `SQLDDLParser.swift`,
`GitLogParser.swift`, `DOTExporter.swift` (all in `MermaidLayout`).

| Feature | Specific |
| :--- | :--- |
| Graphviz DOT in | `DOTParser.parse(_:)` turns a `.dot` source into the `Flowchart` IR — subgraphs/clusters, attribute defaults, `dir=back`, shape mapping (including `doublecircle`, `parallelogram`, `trapezium`, `invtrapezium`), and edge styles: `style=bold`/`invis` → thick/invisible, dot-family arrowheads → circle heads, `arrowhead=none`/`arrowtail=none`, and `minlen` → link length. |
| DOT out (converter) | `DOTExporter.export(_:)` emits a `Flowchart` back as Graphviz DOT — a **Mermaid ⇄ DOT converter**. Flat charts round-trip exactly (`parse(export(chart)) == chart`) except what DOT can't express — `subroutine`, `asymmetric`, `parallelogramAlt` and the state pseudo-nodes re-parse as their nearest DOT shape, and a cross head (`--x`) as an arrow; clustered charts round-trip structurally. `export(_ diagram:) -> String?` covers the diagram union. |
| Dippin in | `DippinParser.parse(_:)` maps Dippin's eight node kinds (agent, tool, human, conditional, parallel, fan_in, subgraph, manager_loop) to flowchart shapes and collapses simple `when` equalities to concise edge labels. |
| SQL DDL → ER | `SQLDDLParser.parse(_:)` turns a `CREATE TABLE` schema dump into the `ERDiagram` IR: typed columns; `PRIMARY`/`FOREIGN`/`UNIQUE` keys, inline and table-level, surfaced via `ERDiagram.Attribute.keys` and drawn as `PK`/`FK`/`UK` badges; `REFERENCES` mapped to one-to-many crow's-foot relationships. Handles dialect quoting (`"x"`, `` `x` ``, `[x]`) and comments; ignores unknown clauses; degrades to `nil` on malformed/oversized input. |
| git log → gitgraph | `GitLogParser.parse(_:)` turns raw `git log` output (piped straight in) into the `GitGraph` IR. Topology is resolved in two passes, so the parse is independent of the caller's `--date-order`/`--topo-order`; branch lanes are derived from the ref decorations (`(HEAD -> main, origin/main)`) and propagated backward along first-parent ancestry so a feature branch's interior commits share the tip's lane. Renders in the terminal via `mermaidkit-term --format gitlog`. |
| Render a parsed diagram | `MermaidRenderer.pngData(diagram:)` / `image(diagram:)` / `rgbaRaster(diagram:)` render a `MermaidDiagram` without re-serializing to Mermaid text — the path the front-ends use. `rgbaRaster` bounds `targetWidth` (and derived height) to `maxRasterDimension` and rejects non-finite/oversized requests before allocating. |
| Additive & safe | The `ERDiagram.Attribute.keys` field is defaulted and the badge is a no-op when empty, so existing `erDiagram` rendering and all `Attribute(type:name:)` call sites are unchanged. |

### G11 — Terminal rendering

A platform-free terminal renderer — the `mermaidkit-term` CLI — draws any
Mermaid, DOT, Dippin, or `git log` source straight to the terminal, no display server.
The text tiers live in `MermaidLayout` (`ASCIIPrototype.swift`, `TerminalCapabilities.swift`); the CLI is the `mermaidkit-term` executable target (`Sources/mermaidkit-term/`), which also links `MermaidRender` for its raster tiers.

| Feature | Specific |
| :--- | :--- |
| Tier selection | Auto picks the best tier the terminal answers to: Kitty graphics (a real inline image) → half-block truecolor (1×2 color pixels) → plain (uncolored) box-drawing, with OSC 11 background detection and capability probing; colored box-drawing is `--mode box`. |
| Any front-end | Renders Mermaid, DOT, Dippin, or `git log` output (auto-detected by extension/header, or forced with `--format mermaid\|dot\|dippin\|gitlog`); the box/plain tiers draw flowcharts, other types need a raster tier; `--mode kitty\|halfblock\|box\|plain\|auto` and `--width COLS` are explicit overrides. |
| Platform-free | The box and plain tiers need no CoreGraphics/Silica surface, so they run headless on Linux and in CI; the Kitty and half-block tiers rasterize through `MermaidRender` (CoreGraphics on Apple, Silica with `--traits LinuxRaster` on Linux) and fall back to box drawing without it. |
| Shapes & links | The text tiers draw every flowchart shape (including double circle, parallelogram, trapezoid and flag glyphs) and skip invisible (`~~~`) links. |

### G12 — RenderScene IR & SVG export

A platform-free render pipeline: every diagram lowers to `RenderScene` — a
`Codable`, CoreGraphics-free display list — which a built-in SVG backend paints.
`RenderScene.swift`, `RenderScene+*.swift`, `SVGRenderer.swift` (all in
`MermaidLayout`); `MermaidRenderer+SVG.swift` in `MermaidRender`. This is the
second realized instance of the compilation-target seam (**G7**) and the
foundation for the planned plugin contract and for the shipped Android, Windows/.NET, WebAssembly, and Flutter renderers.

| Feature | Specific |
| :--- | :--- |
| RenderScene IR | A fully-resolved, platform-free (`Sendable`, `Codable`) display list — shaped nodes, arrowed edges, text, containers — with every shape's geometry resolved exactly once (a diamond's vertices, a cylinder's arcs), so a backend just paints primitives in painter's order. Colors are `DiagramColor` (sRGB), never a platform color. |
| Every type lowers | `RenderScene.from(_:theme:measure:spacing:)` is an exhaustive switch over all 30 diagram families (`RenderScene+Dispatch.swift`), so it never returns nil — one `from(_:theme:measure:)` per family runs that type's `DiagramLayoutEngine.layout` and hands the placed layout to the scene lowering. |
| SVG export | `SVGRenderer.svg(_ scene:)` renders a `RenderScene` to a standalone SVG document string, entirely within the platform-free `MermaidLayout` target (no CoreGraphics). `MermaidRenderer.svg(source:theme:spacing:)` is the end-to-end convenience (parse → scene → SVG); `MermaidRenderer.renderScene(source:theme:spacing:)` exposes the scene itself. |
| Determinism-gated | The cross-process determinism gate (**G8**) diffs the `RenderScene`/SVG signature alongside the raster signature across two fresh processes in CI, so a hash-order leak into the vector output fails the build. |
| Honest scope | The same `Codable` scene drives SVG plus the native Android (Kotlin `Canvas`), Windows/.NET (SkiaSharp), WebAssembly, and Flutter renderers — see `docs/notes/android.md` and `docs/notes/windows.md`. |

---

## Approach

Positioned in design space, not against named products.

| Concern | Mermaid.js in a WebView | Prerendered images / SVG export | MermaidKit |
| :--- | :--- | :--- | :--- |
| Runtime | JavaScript engine + web view | External tool / build step | Native Swift; CoreGraphics/CoreText; zero JS at runtime |
| Dependencies | Mermaid.js + browser stack | A headless browser or CLI | Zero third-party packages |
| Theming | CSS / JS config, per-diagram | Baked into the asset | One `DiagramTheme` value re-skins all 30 types; follows app light/dark |
| Live rendering | DOM reflow in a web view | Not live (static asset) | Direct draw; async off-main-thread render; ~interactive time |
| Layout quality signal | Pixel diffs or manual review | Pixel diffs | Semantic scene IR + geometry linter + lint-delta verdict |
| Unsupported input | Error or broken DOM | Build failure or blank | Returns `nil` / a labeled source card + a diagnostic; never crashes |
| Accessibility | Depends on generated DOM/ARIA | Usually none | Deterministic, model-derived alt text on every render path |
| Reuse without UI | Coupled to the web stack | Coupled to the tool | Platform-free `MermaidLayout` engine (Linux-buildable) |
| Offline / privacy | Depends on bundled assets | Varies | Local-only; no network, no browser |

---

## Image Asset Inventory

Repository images live under `docs/images/`; the type renders and hero are
regenerated by a gated test (`DocImageGeneration`, `GEN_DOC_IMAGES=1`).

| Asset | Shows | Suited for |
| :--- | :--- | :--- |
| `docs/images/hero-light.png` / `hero-dark.png` | A representative diagram (sankey), rendered by MermaidKit | Hero |
| `docs/images/types/<name>.png` (+ `-dark`) | One render per diagram type, light & dark — 30 types × 2 = 60 images | Feature (G1), gallery |
| `docs/GALLERY.md` | All 30 type renders in light/dark `<picture>` blocks | Proof, docs |
| `Fixtures/diagrams/*.mmd` | The 30 dense source fixtures behind every render, lint, and benchmark | Reference, examples |

---

## Documentation Index

| Module | Content |
| :--- | :--- |
| `README.md` | Public overview + the 30-type support matrix (the coverage source of truth) |
| `docs/GALLERY.md` | Every diagram type rendered, light/dark |
| `Sources/MermaidLayout/MermaidLayout.docc/` | `MermaidLayout.md` (parse → typed models + geometry), `SceneGeometryAndLinting.md` (judge layout by geometry, machine-checked in CI), `HeadlessLayout.md` (the `DiagramTextMeasurer` seam), `AddingADiagramType.md` (each type is "five small files and three dispatch lines") |
| `Sources/MermaidRender/MermaidRender.docc/` | `MermaidRender.md` (draw with CoreGraphics/CoreText), `GettingStarted.md`, `EmbeddingInTextViews.md` (`attachmentString`), `Theming.md` (one `DiagramTheme` re-skins all types) |
| `docs/notes/` | Preserved design memos: `ir-compilation-targets.md` (IR beyond NSImage/UIImage), `linux-rendering-via-silica.md`, `android.md`, `windows.md`, `cross-platform-conformance.md`, `terminal-rendering-capabilities.md`, `plugin-extensibility.md`, `performance.md`, `development-approach.md`, `mermaid-coverage-audit.md` (historical gap audit vs mermaid.js, with dated reconciliations), `sequence-primitives-research.md` |
| `docs/website/BRIEF.md` | Design-context pack for a brochure site |

---

## Note on Modularization

Feature groups G1–G12 are self-indexing by shorthand; a marketing or docs surface
can lift any single group as a standalone section, and the Approach table and
Asset Inventory are each usable independently. Numeric claims (type count, test
counts, input caps, image counts) should be re-pulled from the cited sources at
publish time, as they move with the codebase. One caveat: the authoritative
diagram-type count is **30** (enum, dispatch, README matrix, fixtures) — if any
older doc still says "23", use 30. Linux rendering shipped in **v0.11.0**
(MermaidRender via Silica/Cairo) and standalone SVG export for all 30 types
shipped in **v1.4.0** (**G12**, the platform-free `RenderScene` IR + `SVGRenderer`);
older docs that describe an SVG backend as "still wanted" or "on the roadmap" are
stale.
