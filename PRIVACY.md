# Privacy

ClipCut keeps your recordings on your Mac. This page lists everything the app
touches. If the code ever does something not listed here, that is a bug.

The app is not released yet. This page describes how version 1 is being built,
and is kept up to date as the code lands.

## What ClipCut stores

- Recordings and projects, in the folders you choose.
- Recordings in progress, in the app's own container until you save them.
- Settings, in the app's preferences.

Nothing else. No analytics, no usage statistics, no crash reports sent anywhere.
Crash logs, if any, go to macOS's own reports, which you control.

## What ClipCut sends over the network

Only an update check, and only if you allow it on first launch. It downloads a
signed list of releases from GitHub and sends nothing about you or your
recordings. You can turn it off in Settings.

There is no account and no sign-in.

## What ClipCut records

Only the display, window or area you choose, only while you are recording.
ClipCut's own windows, toolbar and notifications are left out of recordings.

While recording, ClipCut also records pointer position, clicks and scrolls, so
the cursor can be drawn again at any size, hidden, or followed by zooms. For now
this covers the pointer wherever it is, on any of your displays, not only inside
the display, window or area you chose. They are saved in the project on your Mac,
in `events.jsonl`, and go nowhere else. ClipCut never records keystrokes.
