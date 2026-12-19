---
kind: fixed
---
The merge queue runs the review gate, so a queued pull request merges once its checks pass, and a `changes:` label added after queueing, before the queue run, still blocks it.
