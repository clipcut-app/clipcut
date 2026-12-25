---
kind: changed
---
The `gates` check fails when a pull request has no `requires:review` label or when labelling its latest commit failed, reads label names literally, and reads up to 100 labels in both the pull request and merge queue gates. A failed label lookup no longer leaves old `passed:` labels on a new push. Changes to project migrations ask for a security review. Review gates runs that wait behind each other are no longer cancelled, so a cancelled `gates` check can't hold up a pull request.
