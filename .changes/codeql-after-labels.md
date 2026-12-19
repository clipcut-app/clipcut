---
kind: changed
---
CodeQL on a pull request now waits for the commit's labels before deciding whether to scan, so the push that first needs a security review is scanned. The crash report script skips a report it can't read instead of stopping.
