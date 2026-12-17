# SwiftMarkdownEngine provenance

- Original: Luca Chen / <https://github.com/werk-42/swift-markdown-engine>.
- Base revision: [8f1efce89033e202e1550a55fe9dd0a0066590d3](https://github.com/werk-42/swift-markdown-engine/commit/8f1efce89033e202e1550a55fe9dd0a0066590d3).
- GitHub archive SHA-256: `999ca78f285fd5d6508cb0e45b435e5bd242d70d361369765e01eb72787dad94`.
- Retained verbatim: `LICENSE` (Apache-2.0, includes Luca Chen attribution). The upstream snapshot does not include a standalone NOTICE. The local NOTICE is an attribution record. Notices ship inside the app bundle.
- Scope: `Sources/MarkdownEngine` and `Tests/MarkdownEngineTests` only. The root SwiftPM manifest is **not** imported: its optional products resolve SwiftMath or contain highlight.js. No MarkdownKit, demos, LaTeX, or JavaScript highlighter.
- The enclosing Swift 6 package compiles the source as a separate `MarkdownEngine` module and runs its tests as part of the existing checks. Upstream source changes are marked in the changed files and summarized below.

## Intent Studio changes

- Integrate only upstream core and its tests without remote SwiftPM dependencies.
- Swift 6 concurrency: preserve the parser’s locks, synchronize shared bitmap-cache bookkeeping, isolate the native cursor and file-drop collection, and keep opt-in diagnostics per thread.
- Add the standard-Markdown host policy (one source buffer, native mode and focus updates, protected IME, exact copy/paste, no private storage transforms or Writing Tools), TextKit 2 source anchors, and scoped safe media adapter callbacks.
- In the standard workbench, use the text view as the native clip document, preserve source anchors through scrollbar reflow, and coalesce resize and scroll notifications. Long-document markup and local raster decoding prioritize the viewport. Raster cache eviction does not change image geometry.
- Use native AppKit UI for source-safe file drop, image/link activation, Markdown formatting shortcuts, and code labels/copy. Shared async decoding and vault ownership remain in Intent Studio.
- Port upstream AppKit test harnesses to Swift 6 without removing their assertions; group them with the original app checks and V4 native acceptance tests.


## V4.1 local integration changes

The upstream revision and license are unchanged. Intent Studio adds an opt-in
standard-Markdown host seam for independent TextKit 2 object selection, hit
testing based on actual draw geometry, native menus and a transient toolbar,
explicit per-reference source presentation, scoped resize, and atomic source
transactions (including cross-pane undo). The standard rendering pass can ask
a host for media/card or rich-block presentation without knowing any project or
vault type. No VaultStore, network fetch, application identity, or private
document syntax is added to the engine. Intent Studio own data, clipboard
ticketing, and preview policy remain in StudioCore/StudioUI.

V4.1 source audit: shared the raster table's cell edges with native hit testing
(including horizontally scrolled tables), unified cell source ranges, kept a
terminal reject state for stale trusted drags, and refined attachment grouping.
No vault, workbook, preview, or product-specific clipboard dependencies enter
MarkdownEngine.

V4.1 material board work adds a host-registered private reference transfer and
a nonblocking TextKit landing indicator without introducing vault concepts to
the engine. Existing file drops and document-object moves are unchanged.

V4.1 unified workbench: the standard TextKit view redraws dynamic colors in
place while fencing composition and retaining source/undo/viewport. A reusable
floating control uses AppKit NSGlassEffectView on supported systems and native
material or opaque fallback otherwise. Mixed selection publishes standard
Markdown plus native RTF where applicable, and cut is contingent on successful
publication. No application appearance preferences, Vault lookup or transfer
policies enter MarkdownEngine.
