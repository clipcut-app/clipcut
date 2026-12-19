---
kind: changed
---
CI uses fewer macOS runner minutes: no run on push to main (the merge queue already tested it), a nightly run instead that opens an issue when it fails, CodeQL on pull requests only when they need a security review, and no macOS build for docs-only changes.
