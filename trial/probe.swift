import Foundation
let d = CommandLine.arguments[1]
let r = open(d, O_RDONLY | O_DIRECTORY)
for n in ["a", "b"] { close(openat(r, n, O_CREAT | O_WRONLY, 0o600)) }
var v = renameatx_np(r, "a", r, "b", UInt32(RENAME_EXCL))
print("PROBE rename onto a file:", v, errno, String(cString: strerror(errno)))
errno = 0
v = renameatx_np(r, "a", r, "c", UInt32(RENAME_EXCL))
print("PROBE rename to a free name:", v, errno, String(cString: strerror(errno)))
