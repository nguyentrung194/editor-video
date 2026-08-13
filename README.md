# VideoEditor

A native macOS non-linear video editor. SwiftUI shell, custom Metal compositor,
VideoToolbox-backed decode, frame-accurate timeline.

## Build and run

```sh
open VideoEditor.xcodeproj      # ⌘R in Xcode
# or
xcodebuild -project VideoEditor.xcodeproj -scheme VideoEditor -configuration Debug build
```

Requires Xcode 26 with the Metal Toolchain component installed
(`xcodebuild -downloadComponent MetalToolchain`). Deployment target is macOS 15.

The app is sandboxed and signs ad-hoc for local development, so imported media
is reached through security-scoped bookmarks stored in the project file.

### Verifying the engine

A DEBUG-only harness generates its own media inside the app container, runs it
through decode → composite → export, and reads the result back:

```sh
VIDEOEDITOR_SELFTEST=1 \
  ~/Library/Developer/Xcode/DerivedData/VideoEditor-*/Build/Products/Debug/VideoEditor.app/Contents/MacOS/VideoEditor
```

`VIDEOEDITOR_RENDERUI=<name>.png` renders the panels through SwiftUI's
`ImageRenderer` into the container's `tmp/` instead. AppKit-backed controls
(`List`, `Slider`, `Picker`, and the Metal view) draw as placeholders there —
that is a limitation of `ImageRenderer`, not of the app.

## Layout

```
Config/                     Info.plist, entitlements (outside the synced group)
VideoEditor/
├── App/                    App entry, menu commands, editor verbs, settings
├── Model/                  Time, project data, document, edit operations
├── Media/                  Import probing, thumbnails
├── Engine/                 Metal compositor, decode, playback, export
└── UI/                     Workspace panels, timeline
```

The Xcode target uses a **filesystem-synchronized group**, so new files under
`VideoEditor/` are picked up with no `.pbxproj` edit.

## How it fits together

**Time is frames, not seconds.** Every timeline position is an `Int64` frame
count at the sequence rate; `FrameRate` is an exact rational (30000/1001, never
29.97). Seconds only appear at the boundaries — AVFoundation calls and UI
labels. `Timecode` handles SMPTE formatting including drop-frame renumbering.

**One mutation path.** `ProjectDocument.mutate(_:_:)` is the only way the
project changes, and it registers the inverse with the window's `UndoManager`.
Continuous gestures bracket with `beginInteractive`/`endInteractive` so a whole
drag lands as one undo step. Edit primitives live in `EditOperations.swift` as
pure mutations on `EditSequence`, free of UI concerns.

**Rendering is resolve-then-draw.** `CompositionResolver` turns "sequence at
frame N" into a flat list of `RenderLayer`s (bottom track first) with fades
already folded into opacity and source frames already mapped. `MetalCompositor`
draws them into an off-screen RGBA16F program texture at the sequence
resolution, then blits that either to the view's drawable (letterboxed) or to a
`CVPixelBuffer` for export. **Preview and export share the composite**, so a
graded frame on screen is the frame that lands in the file.

**Decode never blocks the render loop.** `DecoderStream` fills a
distance-evicted `FrameCache` on a private serial queue; the compositor only
reads the cache and takes the nearest earlier frame on a miss, which is what
keeps scrubbing responsive instead of stuttering to black. Export uses the
blocking read instead — a dropped frame in a file is a bug, where a dropped
frame in preview is just a stutter.

**Playback is clock-driven.** `PlaybackClock` derives the frame from a
monotonic host clock rather than counting rendered frames, so a late render
shows up as a skipped frame instead of playback drifting slower than real time.

## Implemented

- Multi-track timeline: drag, trim from either edge, cross-track moves,
  snapping, blade, ripple/lift delete, gap close, nudge, duplicate
- Frame-accurate transport with scrubbing and typed timecode entry
- Metal compositor: per-layer transform (position/scale/rotation/anchor/crop),
  opacity, fades, four blend modes, and a colour grade
  (exposure, contrast, saturation, temperature/tint, highlights/shadows,
  lift/gamma/gain)
- Media pool with import probing, poster frames, drag to timeline
- Inspector for clip and sequence parameters
- Export to H.264/HEVC/ProRes in QuickTime or MP4, with offline audio mixing
- `.vedit` document format with undo, autosave, and versioned JSON

## Not yet built

These are deliberate gaps in the first milestone, not oversights:

- **Waveforms** — audio clips draw a centre line; a sample-peak cache is needed
- **Filmstrips on timeline clips** — `ThumbnailCache.filmstrip` exists but isn't wired in
- **Transitions** — no cross-dissolve; the compositor has no two-input node yet
- **Titles and generators** — `ClipKind.title` / `.solid` are modelled but not rendered
- **YCbCr decode path** — decode requests BGRA and lets VideoToolbox convert;
  a biplanar path with explicit matrices is the next step for HDR
- **Proxies and preview quality** — the preference exists but isn't applied
- **Multiple sequences** — the model supports them; there's no UI to switch
- **Swift 6 language mode** — builds in Swift 5 mode with minimal strict
  concurrency; the actor boundaries are annotated but not enforced
