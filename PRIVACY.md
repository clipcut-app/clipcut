# Privacy

Syml keeps your recordings on your Mac, unless you choose a folder that is on a
server or is synced. This page lists everything the app touches. If the code ever does
something not listed here, that is a bug.

The app is not released yet. This page describes how version 1 is being built,
and is kept up to date as the code lands.

## What Syml stores

- Recordings and saved MP4s, in ~/Movies/Syml or in the folder you choose in
  Settings. Each recording is written there from its first frame while it records, and
  Discard deletes it. When the folder you chose is not available, they go to
  ~/Movies/Syml and Syml says so.
- Settings, in the app's preferences. If you choose a folder, they hold its path and the
  permission macOS gives Syml to use it again. Reset removes both.
- Whether Syml opens at login, if you turn it on. macOS keeps this, in its list of
  login items. At login Syml waits in the menu bar and doesn't read the screen until
  you press Record.
- Short notes in the Mac's own log, such as how many frames a recording has and how
  many were left out, how large a video is and how long saving it took. Never what was
  recorded or typed.

Nothing else. No analytics, no usage statistics, no crash reports sent anywhere.
Crash logs, if any, go to macOS's own reports, which you control.

Before you choose another folder:

- On a network share, the whole recording goes over the network while you record, with
  its pointer data. MP4s go the same way when you save them.
- In a folder that is synced, the sync service uploads what you save. That can be iCloud
  Drive, Dropbox, or your Desktop and Documents when iCloud keeps them.
- A shared disk, a network share, an exFAT disk or a folder such as Public can be open to
  other people. Anyone who can read the folder can watch what you save there.
- An MP4 whose save is cut off, because the server went away or Syml quit, can stay
  in the folder under a hidden name, in part or whole. On a disk of this Mac a later save
  to that folder removes it. On a network share Syml never does.

## What Syml sends over the network

Syml itself makes one connection: an update check, and only if you allow it on first
launch. It downloads a signed list of releases from GitHub and sends nothing about you
or your recordings. You can turn it off in Settings.

If you choose a folder on a network share, macOS sends what Syml saves there to that
server.

Report a Problem shows a few details about this Mac: the versions of Syml and macOS, the
Mac's model and chip, the size, scale and refresh rate of its displays, and the last error
Syml showed. Syml sends none of it. Open GitHub puts the details in a link and opens it in
your browser, so GitHub gets them as the page opens, before you post anything. What you post
there is public. Write email puts them in a draft in your mail app, and nothing is sent to us
until you send it. Copy puts them on the clipboard.

When you copy a saved MP4, it goes on the clipboard like any file you copy in Finder.
Other apps can read it there, and with Handoff on, macOS lets you paste it on your
other Apple devices.

There is no account and no sign-in.

## What macOS asks

macOS asks you two things before Syml can record.

- Screen Recording access, in System Settings. No app can film the screen without
  it.
- Whether Syml may "bypass the system private window picker and directly access
  your screen and audio". macOS asks this of any app with its own way to choose
  what to film, and asks again from time to time. Syml has its own Display,
  Window and Area choices, so it needs a yes. The words are Apple's and mention
  audio; Syml records no sound.

Syml does not read the screen before you press Record, or before you come back
from turning access on, and the first time it tells you that macOS is about to ask.

In Window mode, Syml reads the names and places of open windows so you can choose
one, and keeps none of them after it quits. While it records a window, it goes on reading
where that window is, and the places of the windows in front of it, to keep everything
else dark. It reads the places of the same app's other windows too, to keep the window's
size in the recording when a sheet reaches past its edge. It reads no names for this, and
keeps nothing once the recording stops.

With Hide desktop icons on, Syml goes through the list of open windows twice a
second while it records a display or an area. It does this to find the windows Finder
draws the icons in, so it can leave them out. It keeps only the numbers macOS gives
windows, and only until the recording ends. When Finder restarts or you connect a
display, the icons can be in the recording for a moment before they are left out again.

## What Syml records

Only the display, window or area you choose, only while you are recording.
Syml's own windows, toolbar and notifications are left out of recordings.

While recording, Syml also records pointer position, clicks and scrolls inside
what you chose, so the cursor can be drawn again at any size, hidden, or followed
by zooms. When the pointer leaves, Syml notes the edge it left by and nothing
more until it comes back. Pointer data is saved with the recording, in
`events.jsonl`, and goes nowhere else. It needs no permission beyond Screen
Recording. Syml never records keystrokes, and never asks macOS for them. To catch
very short clicks it asks how often each mouse button was pressed, and never asks
the same of keys.

When you record a window, the pointer counts as inside wherever it is over that
window's place on screen, including a part another window covers. While the window
is minimised, on another Space or closed, the pointer counts as outside.
