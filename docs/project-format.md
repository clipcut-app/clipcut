# Project format

Format version 4. This document is the reference for anyone reading or writing
Syml projects, including other tools and scripts. The Swift types in
`Sources/SymlCore` are the implementation; when the two disagree, that is a bug.

## Package layout

A project is a folder whose name ends in `.syml`. macOS shows it as a single
document. Syml was called ClipCut before its first release: folders that end in
`.clipcut`, and events files whose header says `clipcut-events`, are still read.

| Path | Required | Contents |
| --- | --- | --- |
| `project.json` | yes | Edits and settings, described below. At most 4 MiB. |
| `media/screen.mov` | yes | The recording, at the path named in `recording.video` |
| `events.jsonl` | no | Pointer events, at the path named in `recording.events` |

Paths inside `project.json` are relative to the package folder, use `/` as the
separator, and may not be absolute, contain `.` or `..` components, contain
backslashes or control characters, or be longer than 255 bytes. A path that
resolves outside the package, including through a symbolic link, is refused.
`project.json` and `events.jsonl` must be regular files, not links.

## Conventions

- **Times** are integers in nanoseconds. `1500000000` is 1.5 seconds.
- **Time ranges** are objects `{ "start": …, "end": … }`. `start` is included and
  `end` is not. `end` must be greater than `start`.
- All times are **source times**: positions in the original recording, starting
  at 0 with the first frame.
- **IDs** are 1 to 64 characters from `A`–`Z`, `a`–`z`, `0`–`9`, `.`, `_` and `-`.
- **Colours** are sRGB hex strings, `#RRGGBB` or `#RRGGBBAA`.
- **Fractions** such as padding are relative sizes, so a project looks the same
  at any export resolution. Where Syml shows a size in pixels, it means
  pixels on a frame whose shorter side is 450 px, the size the editor's design is
  drawn at.
- Syml writes compact JSON with keys sorted, so the same project always gives
  the same bytes and the largest valid project fits in 4 MiB. Readers must accept
  any whitespace and must not depend on key order.
- Unknown keys are ignored when reading and dropped when Syml saves.

## `project.json`

```json
{
  "formatVersion": 4,
  "id": "6F1C2D3E-4A5B-4C6D-8E7F-112233445566",
  "createdAt": "2026-12-18T12:00:00Z",
  "recording": {
    "video": "media/screen.mov",
    "events": "events.jsonl",
    "pixelWidth": 3024,
    "pixelHeight": 1964,
    "pixelsPerPoint": 2
  },
  "timeline": {
    "sourceDuration": 30000000000,
    "trim": { "start": 1000000000, "end": 28000000000 },
    "cuts": [
      { "id": "cut-1", "range": { "start": 6500000000, "end": 9000000000 } }
    ],
    "splits": [
      { "id": "split-1", "time": 15500000000 }
    ]
  },
  "style": {
    "background": { "kind": "linearGradient", "from": "#0E3B43", "to": "#F2C14E", "angle": 135 },
    "padding": 0.1,
    "cornerRadius": 0.02,
    "shadow": 0.6
  },
  "cursor": { "scale": 1.5, "smoothing": 0.7, "hideWhenIdle": true },
  "zoom": {
    "isEnabled": true,
    "regions": [
      {
        "id": "zoom-1",
        "range": { "start": 11000000000, "end": 14000000000 },
        "scale": 2,
        "focus": { "x": 0.25, "y": 0.4 }
      },
      {
        "id": "zoom-2",
        "range": { "start": 18000000000, "end": 21000000000 },
        "scale": 1.6,
        "isAdded": true
      }
    ]
  }
}
```

### Top level

| Key | Type | Notes |
| --- | --- | --- |
| `formatVersion` | integer | `4`. Older versions are migrated when opened. Files with a higher number are refused with a message to update Syml. |
| `id` | UUID string | Stable identity of the project. |
| `createdAt` | ISO 8601 string | When the project was created. |

### `recording`

| Key | Type | Notes |
| --- | --- | --- |
| `video` | path | The recorded video. Syml stores sRGB values with the Rec. 709 matrix and names both in the movie. |
| `events` | path, optional | The pointer event log. Without it the cursor cannot be redrawn or followed. |
| `pixelWidth`, `pixelHeight` | integer | Size of the recording in pixels, 1 to 16384. |
| `pixelsPerPoint` | number, optional | Recording pixels in one point of the recorded display, 1 to 4: 2 on a Retina display. It gives the cursor its recorded size. Leave it out when it is not known; the cursor is then sized as if it were 2. A value that is out of range or not a number counts as not known, and is dropped when Syml saves. |

### `timeline`

| Key | Type | Notes |
| --- | --- | --- |
| `sourceDuration` | time | Length of the recording. More than 0, at most 24 hours. |
| `trim` | range | The part of the recording to keep. Must be inside `0…sourceDuration`. |
| `cuts` | array | Spans removed from inside the trim. At most 10,000. |
| `cuts[].id` | ID | Unique among cuts. Syml uses `cut-1`, `cut-2` and so on. |
| `cuts[].range` | range | Inside the recording. Cuts may overlap; overlaps are merged. |
| `splits` | array, optional | Places where the film is cut in two with nothing removed, in any order. At most 4,000. |
| `splits[].id` | ID | Unique among splits. Syml uses `split-1`, `split-2` and so on. |
| `splits[].time` | time | Where the piece after the split starts. More than 0 and less than `sourceDuration`. No two splits have the same time. |

The exported video plays the trim window with every cut removed. A project whose
cuts remove everything is invalid.

Splits only divide the film into pieces for editing. They never change the exported
video. A split in trimmed or cut footage is kept, so it is there again when the
footage is put back.

### `style`

| Key | Type | Range | Notes |
| --- | --- | --- | --- |
| `background` | object | | `{ "kind": "solid", "color": "#…" }` or `{ "kind": "linearGradient", "from": "#…", "to": "#…", "angle": degrees }`. Angle 0 runs left to right, 90 runs top to bottom. |
| `padding` | number | 0 to 128/450 (about 0.284) | Space around the recording, as a fraction of the frame's shorter side. A new recording has 12/450. The editor's slider stops at 64/450, and shows a larger value as it is. |
| `cornerRadius` | number | 0 to 32/450 (about 0.071) | Corner radius of the recording, as a fraction of the frame's shorter side. |
| `shadow` | number | 0 to 1 | Shadow strength. |

### `cursor`

| Key | Type | Range | Notes |
| --- | --- | --- | --- |
| `scale` | number | 0.5 to 4 | Size relative to the recorded cursor. |
| `smoothing` | number | 0 to 1 | 0 draws the raw path. 1 averages it over up to 160 ms to each side, 0.5 over up to 80 ms. |
| `hideWhenIdle` | boolean | | Fade the cursor out when it stops moving. |

### `zoom`

| Key | Type | Notes |
| --- | --- | --- |
| `isEnabled` | boolean | Whether the zooms planned from clicks play. Off by default. Regions are kept either way, and added ones always play. |
| `regions` | array | At most 10,000, in the order they were added. |
| `regions[].id` | ID | Unique among regions. Syml uses `zoom-1`, `zoom-2` and so on. |
| `regions[].range` | range | Source time, so a zoom stays on its moment when cuts change. |
| `regions[].scale` | number | 1 to 4. |
| `regions[].focus` | point, optional | `{ "x": 0…1, "y": 0…1 }` from the top left. Leave it out to follow the cursor. |
| `regions[].isAdded` | boolean, optional | `true` for a zoom added by hand. Without it the zoom was planned from clicks. |

Regions may overlap, but one zoom plays at a time. Of two less than half a second of the
recording apart, the one later in `regions` plays. A region with a scale of 1, or
with all its footage cut or trimmed away, doesn't play and takes no room. The picture
closes in over the first 0.6 seconds of a region and pulls back over the half second after
it. A region that reaches the first frame of the video is closed in from that frame on.

When a recording stops, Syml plans its zooms from the presses in its events file:
presses less than 2 seconds apart share a zoom at 1.6, from the first press to 1.5
seconds after the last. They are saved once, with `isEnabled` off, so a zoom removed in
the editor stays removed.

## `events.jsonl`

[JSON Lines](https://jsonlines.org): one JSON object per line, UTF-8, `\n`
line endings. The first line is a header. Each following line is one event, in
time order; events with equal times keep their file order. Blank lines are
ignored.

```
{"format":"syml-events","version":1}
{"t":0,"type":"move","x":1204.5,"y":388}
{"t":16000000,"type":"press","button":"left","x":1204.5,"y":388}
{"t":92000000,"type":"release","button":"left","x":1205,"y":388}
{"t":400000000,"type":"scroll","dx":0,"dy":-3}
{"t":512000000,"type":"cursor","shape":"iBeam"}
```

| `type` | Fields | Meaning |
| --- | --- | --- |
| `move` | `x`, `y` | Pointer position |
| `press`, `release` | `button` (`left`, `right` or `other`), `x`, `y` | Button down or up |
| `scroll` | `dx`, `dy` | Scroll delta in points |
| `cursor` | `shape` | The system cursor changed, for example to `iBeam`. Uses the same characters as IDs. |

`t` is the time in nanoseconds on the video's clock, from 0 to 24 hours. Positions
are in recording pixels from the top left of the recorded area, and may fall
outside it when the pointer leaves the area. Syml records one move to one
pixel past the edge when the pointer leaves, and nothing more until it comes
back, so a move outside the area means the cursor is not shown. A zoom that
follows the cursor stays where it was last inside. Positions and scroll deltas must be
numbers from -1,000,000 to 1,000,000. Syml refuses to read or write an event
that breaks these rules, and code that produces events can check them with
`InputEvent.isValid`. A cursor shape name is only a key: Syml draws the arrow
for a name it doesn't know.

The file can be written by Syml during recording or supplied by another tool.
Browser automation, for example, clicks without moving the real pointer, so it
can write its own events file and still get a cursor and zooms.

Limits: 64 MiB per file, 4096 bytes per line including the header, 2 million
events, and 4 million lines counting blank ones. That covers several hours of
pointer data.

While recording, Syml writes at most one move and one scroll per video frame,
and no move while the pointer is still, so a recording of any length makes a file
within these limits. A recording that keeps the pointer moving for hours can still
get near them. Once the file is nearly full, by size or by count, Syml stops
recording moves and scrolls and keeps presses, releases and cursor changes. In
place of the first move it leaves out it records one to -1, -1, so the cursor is
not shown where the pointer no longer is. A press or release after that shows the
cursor where it happened, until the pointer moves again and another move to -1, -1
follows. When the file is full, one last move to -1, -1 stands for the next event
with a position, and Syml records no more pointer events. The video goes on
either way. The file is written as the recording runs, so a recording that is cut
short keeps the pointer data up to its last whole line.

## Versions and migration

When the format changes, `formatVersion` goes up by one, and Syml gains a
migration from the previous version. Old projects are migrated in memory when
opened and written in the new version when saved. Every released version has a
fixture in `Tests/SymlCoreTests/Fixtures` that must keep opening.

| Version | Change |
| --- | --- |
| 1 | First version. |
| 2 | `style.cornerRadius` is a fraction of the frame's shorter side, at most 32/450; version 1 measured it against the recording's shorter side, up to 0.25. `style.padding` is at most 128/450; version 1 allowed 0.4. Migration multiplies the radius by `1 - 2 × padding`, then caps both. |
| 3 | Adds `recording.pixelsPerPoint`. Migration leaves it out. |
| 4 | Adds `timeline.splits` and `zoom.regions[].isAdded`. Neither key is read from an older project: it has no splits, and its zooms were all planned from clicks. |
