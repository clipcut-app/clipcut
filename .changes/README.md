# Change notes

Each pull request that changes something a user or contributor would notice adds
one small Markdown file here, named after the change, for example
`trim-handles-snap.md`:

```markdown
---
kind: added   # added, changed, fixed, removed or security
---
Trim handles snap to cut points while dragging.
```

Separate files mean pull requests never conflict over a shared changelog. The
release workflow collects the notes into the release notes and deletes them.
Pull requests with nothing to note can use the `skip-change-note` label. Set it
when you open the pull request: a check that already ran doesn't see it. Dependabot's
updates of what CI uses pass without a note or a label.
