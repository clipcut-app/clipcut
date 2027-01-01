# ClipCut

A screen recorder and editor for macOS. Record a display, a window or part of the
screen, cut out the slow parts, put it on a background, and save an MP4 you can
drop into a chat.

ClipCut does one job and keeps everything on your Mac, unless you choose to save on a
server or in a synced folder. There is no account, no telemetry and no upload.

> **Status:** in development, with no release yet. The recorder and the editor work
> when you build the app from source. What is left before version 1 is in the
> [issues](https://github.com/clipcut-app/clipcut/issues).

## What works today

Recording:

- Record a display, a window or an area, from a small toolbar you can move anywhere
- Start after a countdown, and leave the desktop icons out if you like

Editing, with Undo for every change:

- Trim the ends and cut out sections on a single timeline
- Put the recording on one of six backgrounds, and set its padding and rounded corners
- Make the cursor larger after recording
- Zoom in on clicks. This is off until you turn it on
- Zoom in anywhere else too, and set where each zoom starts, how long it lasts, how close it goes
  and what it shows

Saving:

- Save an MP4 of up to 1920 × 1080 at 60 frames a second, without sound
- Drag the saved file from the editor into Slack, Finder or anywhere else

Not planned for version 1: microphone, camera or system audio, GIF, cloud sharing,
Windows or Linux.

## Requirements

macOS 15 or later on a Mac with Apple silicon.

## Building from source

You need Xcode 26.6 (Swift 6.3), which runs on macOS 26.2 or a later macOS 26. The app
itself also builds with Swift 6.2.4, but the tests don't. Xcode 27 hasn't been tried yet.

```sh
git clone https://github.com/clipcut-app/clipcut.git
cd clipcut
scripts/build-app.sh
open .build/app/ClipCut.app
```

The first time you record, macOS asks for Screen Recording access.
[PRIVACY.md](PRIVACY.md) lists what macOS asks and what ClipCut stores. `swift test`
runs the tests, and [CONTRIBUTING.md](CONTRIBUTING.md) has the rest of the setup.

The `ClipCutCore` module and the `clipcut` command-line tool also build on Linux
with Swift 6.3, which is how most of the editing logic is tested.

## The command-line tool

`clipcut` creates, checks and edits project files without opening the app. Times
are in seconds.

```sh
swift run clipcut new demo.clipcut --duration 42.5 --size 3024x1964
swift run clipcut edit demo.clipcut trim 1.2 40
swift run clipcut edit demo.clipcut cut 12 18.5
swift run clipcut edit demo.clipcut padding 0.1
swift run clipcut info demo.clipcut --json
swift run clipcut export demo.clipcut --out demo.mp4 --size 1280x720
swift run clipcut render demo.clipcut --at 3.5 --out frame.png
```

Run `clipcut help` for every command. `export` and `render` need macOS and a
project with a recording in it.

## How it is built

ClipCut is a native Swift app: ScreenCaptureKit for capture, Metal for drawing
the preview and the export with the same code, and AVFoundation for reading and
writing video.
[ARCHITECTURE.md](ARCHITECTURE.md) explains the modules, and
[docs/project-format.md](docs/project-format.md) describes the project files.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a security problem, follow
[SECURITY.md](SECURITY.md) instead of opening an issue.

## License

ClipCut is free software under the [GNU General Public License v3.0](LICENSE).
You can use, study, change and share it. If you distribute a changed version,
it must stay under the same license.

The app bundles two typefaces under the SIL Open Font License 1.1: Schibsted Grotesk
and Martian Mono. Their license texts and sources are in [App/Fonts](App/Fonts).
