# ClipCut

A screen recorder and editor for macOS. Record a display, a window or part of the
screen, cut out the slow parts, put it on a background, and save an MP4 you can
drop into a chat.

ClipCut does one job and keeps everything on your Mac. There is no account, no
telemetry and no upload.

> **Status:** early development. There is no app to download yet. What exists today
> is the project format, the timeline maths and a command-line tool that works on
> project files. The recorder and editor are being built in the open; see the
> [issues](https://github.com/clipcut-app/clipcut/issues).

## What version 1 will do

- Record a display, a window or an area, started from a small toolbar you can move anywhere
- Trim the ends and cut out sections on a single-track timeline
- Place the recording on a background with padding, rounded corners and a shadow
- Resize and smooth the cursor after recording
- Zoom in on the cursor, if you turn it on for a project
- Export to MP4 or GIF and drag the file straight into Slack, Finder or anywhere else

Not planned for version 1: microphone, camera or system audio, cloud sharing,
Windows or Linux.

## Requirements

macOS 15 or later.

## Building from source

You need Xcode 26 or later.

```sh
git clone https://github.com/clipcut-app/clipcut.git
cd clipcut
swift build
swift test
```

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
the preview and the export with the same code, and VideoToolbox for encoding.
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
