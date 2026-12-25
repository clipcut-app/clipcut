# Security

ClipCut can see everything on your screen, so security problems are taken
seriously and handled privately until a fix ships.

## Reporting a vulnerability

Report it through GitHub's private vulnerability reporting:
[open a private advisory](https://github.com/clipcut-app/clipcut/security/advisories/new).
Please do not open a public issue, pull request or discussion about it.

Include what you found, how to reproduce it, the ClipCut and macOS versions, and
what an attacker could do with it. A proof of concept helps but is not required.

What to expect:

- An acknowledgement within 7 days.
- An assessment and a plan within 30 days.
- A fix released, and the advisory published with credit to you if you want it,
  within 90 days of your report. If a fix needs longer, we will agree a date with
  you.

## Supported versions

Until 1.0, only the latest release gets security fixes.

## Scope

In scope:

- Reading or writing files outside what the user chose, including through a
  crafted project or events file
- Recording or keeping anything the user did not ask to record
- Any network traffic other than the update check the user turned on
- Weaknesses in the update feed, code signing or release process
- Anything that lets another process control ClipCut or read its recordings

Out of scope: problems that need an attacker who already has full control of
the user's account, and bugs in macOS itself (report those to Apple).

## What the app is allowed to do

ClipCut asks for as little as possible. The app is not released yet; this is what
version 1 is designed to ask for.

| Permission or entitlement | Why | When |
| --- | --- | --- |
| Screen Recording | To record the screen | When you first record |
| Movies folder, read and write | To save recordings and MP4s in ~/Movies/ClipCut. macOS grants the whole Movies folder; ClipCut only uses ~/Movies/ClipCut | Always |
| User-selected files, read and write | To open projects, and to save in the folder you choose in Settings. macOS lets ClipCut remember that folder until you choose another or press Reset. If something was saved there, access lasts until ClipCut quits | Always |
| Login item | To open ClipCut when you log in | Only if you turn on Open at Login |
| Outgoing network | To check for updates | Only if you allow update checks |

No microphone, camera, contacts, location or other access.

While recording, ClipCut also records pointer position, clicks and scrolls, so the
cursor can be drawn again. That needs no permission beyond Screen Recording. ClipCut
never asks for key events, and does not use Input Monitoring or Accessibility: CI
fails if the code calls anything that needs either. It also asks macOS how often each
mouse button was pressed, to catch very short clicks, and never how often keys were.

### Entitlements

The app runs in the App Sandbox with the Hardened Runtime. Screen Recording is a
permission macOS asks you for, not an entitlement. The entitlements file, `App/ClipCut.entitlements`, grants exactly the keys below,
each set to true, and CI fails if the two differ. The network entitlement is
added together with the update check; until then the app cannot reach the
network at all.

```entitlements
com.apple.security.app-sandbox
com.apple.security.assets.movies.read-write
com.apple.security.files.user-selected.read-write
```

### The command-line tool

`clipcut` is built from source and is not part of the app. It runs without the
sandbox, with the same access as the terminal that starts it.

## Project files are untrusted

Project packages can come from anyone. ClipCut limits their size, checks every
field, refuses paths that leave the package, and decodes media only through
Apple's frameworks. Bugs in that handling are in scope.
