---
kind: fixed
---
A saved video could have a frame that showed only the background, because macOS now and then decodes a frame of the recording without its picture. Such a frame is now read again. If it stays empty, or the cursor's picture can't be put to use, the save stops with an error and leaves no file.
