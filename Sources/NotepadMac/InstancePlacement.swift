import AppKit

enum InstancePlacement {
    static func constrained(_ frame: NSRect, to visible: NSRect) -> NSRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        return NSRect(x: min(max(frame.minX, visible.minX), visible.maxX - width),
                      y: min(max(frame.minY, visible.minY), visible.maxY - height),
                      width: width, height: height)
    }

    static func arguments(file: URL, origin: NSPoint?) -> [String] {
        var result = ["-nosession"]
        if let origin {
            result += ["-x", String(Int(origin.x)), "-y", String(Int(origin.y))]
        }
        return result + [file.path]
    }
}
