---
kind: changed
---
Events files with a negative event time are refused, and ClipCut no longer writes an events file it could not read back. `InputEvent.isValid` exposes the check.
