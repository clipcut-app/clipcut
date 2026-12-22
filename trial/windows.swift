import AppKit
for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]] {
    print("window", w["kCGWindowOwnerName"] ?? "", w["kCGWindowLayer"] ?? "", w["kCGWindowBounds"] ?? "")
}
