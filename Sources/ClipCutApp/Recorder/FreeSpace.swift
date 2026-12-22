import Foundation

/// Bytes free on the volume that holds a folder.
enum FreeSpace {
    /// Nil when the volume does not say.
    static func bytes(at folder: URL) -> Int64? {
        // Asked for on a new URL, since a URL can keep the values it has read.
        let values = try? URL(filePath: folder.path).resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        return bytes(
            importantUsage: values?.volumeAvailableCapacityForImportantUsage,
            plain: values?.volumeAvailableCapacity.map(Int64.init))
    }

    /// The figure for important usage counts what macOS would purge to make room, as a write
    /// would see it. macOS reports it as 0 on some volumes with room left, so 0 there only
    /// means full when the plain figure is 0 too.
    static func bytes(importantUsage: Int64?, plain: Int64?) -> Int64? {
        if let importantUsage, importantUsage > 0 { return importantUsage }
        return plain ?? importantUsage
    }
}
