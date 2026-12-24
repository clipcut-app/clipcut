# Architecture

ClipCut records raw media plus a log of pointer events, keeps every edit in a
small JSON file, and draws each output frame from those two things. Nothing is
baked into the video until export.

```
 record                      edit                         preview / export
┌──────────────┐   media   ┌───────────────┐  project   ┌──────────────────┐
│ Capture      │──────────▶│ demo.clipcut/ │───────────▶│ Render           │──▶ screen
│ screen video │  events   │  project.json │            │ one Metal graph  │
│ pointer log  │──────────▶│  media/       │            └────────┬─────────┘
└──────────────┘           │  events.jsonl │                     │ frames
                           └───────────────┘            ┌────────▼─────────┐
                                  ▲                     │ Export           │──▶ .mp4
                     EditCommand  │                     │ AVFoundation     │
                           editor, CLI                  └──────────────────┘
```

## Principles

- **What you see is what you export.** Preview and export call the same renderer
  with the same project and time, so they cannot drift apart. Rendering is
  deterministic, which is what makes golden-frame tests possible.
- **The recording is never changed.** Cuts, trims, zooms and styling live in
  `project.json`. Undo is cheap and nothing is lost.
- **The cursor is data.** The real cursor is hidden from capture. It is redrawn
  from the event log, so its size can change after recording.
- **Every edit is a command.** The editor, the `clipcut` tool and any later
  automation all go through `EditCommand`, so there is one code path to test.
- **Project files are untrusted input.** They may come from someone else. Decoding
  is size-limited, versioned, validated, and paths may not leave the package.

## Modules

All modules live in one Swift package (`Package.swift`).

| Module | Status | Contents | Builds on Linux |
| --- | --- | --- | --- |
| `ClipCutCore` | in place | Project model, format versions and validation, timeline maths, event log format, edit commands | Yes |
| `ClipCutCommandLine`, `clipcut` | in place | The command-line tool | Yes, except `export` |
| `ClipCutRender` | in place | The compositor: background, shadow, rounded corners, zooms and cursor, drawn with Metal | No |
| `ClipCutCapture` | in place | ScreenCaptureKit display, window and area capture, pointer events, crash-safe writer | No |
| `ClipCutExport` | in place | MP4 export: plans size and frame times, reads the recording's frames, draws each one through the compositor and encodes H.264 | No |
| `ClipCutDesign` | in place | Design tokens as plain values: colours, type, spacing, shapes, motion | No |
| `ClipCutApp` | in place, not released | The app: floating toolbar, recording controls, editor window, timeline. Bundled by `scripts/build-app.sh` | No |

`ClipCutCore` imports only Foundation. Anything that needs an Apple media or UI
framework goes in another module, so the core keeps building and testing on Linux.
The macOS-only modules are declared inside `#if os(macOS)` in `Package.swift`.

Dependencies point one way: `Core` ← `Capture`, `Render` ← `Export` ← `App`.
Only `App` imports SwiftUI. `Capture` and `Render` use AppKit in a few places: to
follow the pointer, to keep ClipCut's own windows and Finder's desktop icons out of a
recording, and to get the system's arrow.

## Time

All times are `MediaTime`, whole nanoseconds in an `Int64`. Arithmetic is exact
and values compare and hash reliably. Times in the project are source times:
positions in the original recording. `Timeline` maps between source time and
output time, skipping trimmed and cut spans. Code that maps once per frame or
once per event builds a `TimelineMap` with `timeline.makeMap()` and keeps it
until the timeline changes; its lookups are a binary search with no allocation.

## The project package

A project is a folder with the `.clipcut` extension:

```
demo.clipcut/
  project.json      edits and settings, versioned
  media/screen.mov  the recording
  events.jsonl      pointer events, if recorded
```

[docs/project-format.md](docs/project-format.md) is the full specification.

## Testing

| What | Where |
| --- | --- |
| Core unit and property tests, format fixtures | Linux and macOS CI |
| Command-line tool | Linux and macOS CI |
| Drawn frames, compared with golden pictures | macOS CI |
| Recording, editing and saving, from a synthetic source | macOS CI |
| Recording the real screen: a display, an area and a window | macOS CI, on one display |
| Permission prompts, several displays, Retina displays | By hand on a Mac before each release |

Capture sits behind a protocol, so most tests feed the pipeline from a synthetic
source and need no permission. The tests that record the real screen run only when
`CLIPCUT_REAL_CAPTURE` is set, as it is on CI, where macOS already lets them.
