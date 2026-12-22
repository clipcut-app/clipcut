---
kind: fixed
---
A saved video could have a frame that showed only the background, when a frame of the recording reached the graphics processor empty. Such a frame is now read again, and if it stays empty the save stops with an error and leaves no file. The cursor could be missing in the same way, and is now sent again too.
