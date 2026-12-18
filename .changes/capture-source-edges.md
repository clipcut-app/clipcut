---
kind: changed
---
The capture source rules now say that samples have one consumer, that `stop()` drops samples not yet delivered, and that a source may drop frames but never pointer events. The synthetic source follows them, can cap the frames a consumer holds, and draws only the frame number band into a reused buffer.
