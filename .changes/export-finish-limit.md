---
kind: fixed
---
An export no longer waits for ever when the encoder does not finish the file. After a minute, or when the export is stopped during that wait, it ends with an error and leaves no file.
