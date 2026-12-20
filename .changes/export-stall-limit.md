---
kind: fixed
---
An export no longer waits for ever when this Mac's video decoder or encoder stops answering. When no frame is completed for a minute, the export ends with an error and leaves no file. Stopping such an export takes a few seconds at most.
