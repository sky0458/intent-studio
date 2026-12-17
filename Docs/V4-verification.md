# Intent Studio V4 release gates

Status: integration branch. A green build is not permission to release. Do not merge or ship a candidate while a P0 item below is untested, fails, or cannot be independently reproduced.

- Base application: `31c1ebfdd72d2683010d6fb13a5e10d9e7d65231e342b388082beac1e1e07a24`.
- Vendored engine and modifications: [UPSTREAM.md](../Vendor/MarkdownEngine/UPSTREAM.md). No remote or optional SwiftPM products.
- The app remains `Intent Studio`, bundle ID `com.sky0458.intent-studio`, deployment target macOS 14, ad-hoc signature unless a separately approved process changes it.
- Keep actual user libraries untouched. Use a freshly generated synthetic vault and a separate local clone/staging folder.

## Verification matrix

| Acceptance | Repeatable checks | Required hands-on evidence |
|---|---|---|
| AC-01/02 · FR-04–07 | Same TextKit 2 storage; source bytes and incomplete constructs; core AST + rendered attributes, unmodified-code input | Mouse, arrows, search, range selection across folded blocks |
| AC-03 · FR-01–04 | Two simultaneous editors, both axes, exact source scroll anchor; modes, independent selections and undo | Small and large macOS windows, light/dark, panel opened and closed |
| AC-04 · FR-07 | AppKit’s marked-text API, committed Unicode and Emoji, provisional text not persisted | Real macOS Pinyin candidate selection, composition/cancel, edit around ZWJ and Chinese punctuation, both panes |
| AC-05/06 · FR-02,08–10 | Isolated pasteboard with image / Finder files / text; paste and drop coordinates; actual PNG/JPEG pixels | Finder batch drag at a known spot, screenshot paste in each pane, material paste with and without prior caret |
| AC-07 · FR-11 | One shared physical file across both panes; undo, redo, work files and preserved Prompt history | Verify user-visible duplicate status and normal editing after undo |
| AC-08 · FR-09, NFR-06 | Scroll through 20 legitimate images on both passes; check clip geometry, exact native drawing color, image dimensions and aspect | Double-click fullscreen-sized image; zoom, Esc, copy, Finder and edit link; resize two panes with mixed pictures and tables |
| AC-09 · FR-09,17 | Reject outside/symbolic/network paths; corrupted/oversized asset yields no real pixel; original bytes retained | Broken and remote placeholders stay editable, never open automatically |
| AC-10 · FR-12–14 | Prompt V1/V2, exact clipboard bytes, explicit save/restore vs cancel, independent originals | Verify disclosure and history mode at the user entry point |
| AC-11 · FR-15,17 | Packaged app, physically move vault; references with 中文, spaces, brackets, literal percent sequences | Run the synthetic vault from a new location on macOS 14 |
| AC-12/13 · FR-08,16 | External write challenge, independent saving, failed batch rollback, selection UUID fence | Inspect real failure alert and confirm copy/cancel/reload behavior |
| AC-14/15 · FR-04–07,15–16 | No disk or version mutation from navigation; undo isolated by demand | Verify pointer caret / search highlighted ranges before and after selection changes |
| AC-16 · NFR-01–09 | Keep per-event samples, hardware, OS, toolchain and exact build; instrument native layout and cached-image readiness | Committed physical input → presented frame, 4-hour sustained use, and low-end/minimum-system runs. Headless measurements are a diagnostic, not a replacement. |
| AC-17 · App identity | Bundle metadata, linked min OS, unpack and verify ad-hoc signature, old-format vault reads | Cover-install existing app in an isolated installation, reopen same synthetic legacy vault, verify any required OS authorization and save. Do not overwrite the regular user install. |

## Gates kept and extended

~~~sh
swift package show-dependencies --format json
swift test -j 2
./Scripts/package.sh
./Scripts/smoke.sh
codesign --verify --deep --strict "dist/Intent Studio.app"
~~~

The packaged executable can record a repeatable diagnostic without opening a real library:

~~~sh
root="$(mktemp -d)/diagnostics"
INTENT_STUDIO_BUILD_SHA="$(git rev-parse HEAD)" \
  'dist/Intent Studio.app/Contents/MacOS/IntentStudio' \
  --v4-native-diagnostics "$root" 60
~~~

Run the default profile for first-demand opening **including first window layout**. Run again in a new process with `INTENT_V4_WORKSPACE_FIRST=1` for a document opened for the first time from an already-laid-out outline. The second path drives the same selection as the outline and waits for the live SwiftUI update without replacing the host. No editor or input document is mounted before either timer. These are separate results, not replacements.

Set `INTENT_V4_SPLIT_BOTTOM=1` on that command to prove the same split path after physically scrolling both native clip views to the ends of their 20k documents. The report includes the source offsets at which toggling began.

The report preserves the clip offsets, source visibility, and native drawing color for 20 PNG/JPEG files on each pass; timings distinguish cold vault selection, native mounting (including initial window layout), committed input in the model, and the subsequent host layout. Split samples check the two mounted editors' settled geometry; RSS samples record resident memory, not private footprint. The native image renderer is rasterized offscreen inside the actual clip, not merely inspected for a cached bitmap. CI uses a 3-second functional run without treating its virtual host latency or lack of physical IME as performance acceptance.

The uploaded public artifact remains a main-branch release operation. Branch Actions may run build/test/sign/package validation without publishing an artifact.

## Fixed physical acceptance protocol

### Isolate the evidence from real work

Use a distinct macOS test account for GUI checks, especially install/replace tests. Stage the signed bundle in a private scratch directory. The existing `--vault` flag points the real GUI at one explicit folder without reading or saving the normal vault preference. Use it for synthetic interaction tests only; it is **not** proof of retained authorization when upgrading.

~~~sh
scratch="$(mktemp -d)"
app="/path/to/staged/Intent Studio.app"
"$app/Contents/MacOS/IntentStudio" --vault-example "$scratch/acceptance-vault"
open -n "$app" --args --vault "$scratch/acceptance-vault"
~~~

- **Real IME:** In the staged GUI, edit only the generated note. Use the system Pinyin input source, choose and cancel candidates in both panes, and confirm original source bytes and undo afterward. Programmatic AppKit marked-text tests are useful but are not this check.
- **Four-hour stability:** In the test account run one staged app process against a larger disposable vault; repeat typing, both split directions, switching requirements, scrolling and opening/closing large images. Sample that process's resident memory approximately once a minute and record interruptions and peak/stable RSS. Merely passing the diagnostic's 60-second test or letting its typing loop run four hours does not cover this workload.
- **Minimum system:** Use an authorized Apple Silicon Mac/VM actually running macOS 14. Compile/link metadata and a GitHub macOS 26 runner are not substitutes for launching the app there. Do not update/downgrade a user's normal Mac for this check.
- **Cover installation:** In the separate test account, first select a disposable vault from the old 0.3.2 GUI with its normal preferences. Quit, replace only the staged bundle at the same path, reopen normally and verify the saved vault can open and save with the same identifier. Document any access prompt. A standalone read/render of old vault files proves data continuity, not this operating-system upgrade path.

### Run the checks

1. Record device/OS and build SHA (reference: M1/16 GiB/macOS 14, plus current macOS). Begin in an isolated synthetic vault, copy source bytes for both working files and a Prompt version.
2. Run AC-01 through AC-15 in both split directions and light/dark, using actual Pinyin input and control over the clipboard. Document failure or missing evidence rather than assuming a pass.
3. For AC-16 record the actual timestamps/events and document/media workload. Use ≥60 seconds of alternating English and Pinyin commits (each pane has 20k characters), 50 split switches, 100k UTF-16 cold open, and cold/warm 1920 × 1080 PNG/JPEG visible load. Leave a 4-hour mixed editing/scroll/requirement-switch/large-image workload running and record peak/stable RSS with multiple samples after caches warm. Never infer screen presentation from a Swift timer that only sees API return.
4. For AC-17 compare signatures and Info.plist with v0.3.2, preserving the identifier. Use an isolated staged install and a synthetic pre-upgrade vault; test prior directory access and save after replacement on macOS 14 and current macOS. Record the actual authorization behavior.
5. Verify write boundaries, source byte equality when unedited, release archive hash. Mark any NFR/AC not physically verified as **pending**.
