// Temporary: what the edge round a zoomed preview and a menu that reads the zoom cost.
import AppKit
import Darwin
import Observation
import SwiftUI

@MainActor @Observable final class Pane {
    var frame = CGRect(x: 89, y: 32, width: 942, height: 530)
    var variant = Variant.none
}
enum Variant: String, CaseIterable { case none, shape, colours }

@MainActor @Observable final class Zoom {
    private(set) var amount = 2.0
    var isZoomed: Bool { amount > 1 }
    /// Stored, and only set when it changes.
    private(set) var isZoomedKept = true
    var readsKept = false
    var hasMenu = true
    func set(_ next: Double) {
        amount = next
        if isZoomedKept != (next > 1) { isZoomedKept = next > 1 }
    }
}

struct Edge: View {
    let pane: Pane
    let view: CGSize
    var body: some View {
        let frame = pane.frame
        ZStack(alignment: .topLeading) {
            Color.black
            switch pane.variant {
            case .none: EmptyView()
            case .shape:
                Rectangle().strokeBorder(Color.gray, lineWidth: 1)
                    .padding(-1)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .frame(width: view.width, height: view.height, alignment: .topLeading)
                    .clipped()
            case .colours:
                let box = frame.insetBy(dx: -1, dy: -1)
                let seen = box.intersection(CGRect(origin: .zero, size: view))
                ForEach(Array(sides(of: box).enumerated()), id: \.offset) { _, side in
                    let part = side.intersection(seen)
                    if !part.isNull, part.width > 0, part.height > 0 {
                        Color.gray.frame(width: part.width, height: part.height).offset(x: part.minX, y: part.minY)
                    }
                }
            }
        }
        .frame(width: view.width, height: view.height, alignment: .topLeading)
    }
    func sides(of box: CGRect) -> [CGRect] {
        [
            CGRect(x: box.minX, y: box.minY, width: box.width, height: 1),
            CGRect(x: box.minX, y: box.maxY - 1, width: box.width, height: 1),
            CGRect(x: box.minX, y: box.minY, width: 1, height: box.height),
            CGRect(x: box.maxX - 1, y: box.minY, width: 1, height: box.height),
        ]
    }
}

struct Menus: Commands {
    let zoom: Zoom
    var body: some Commands {
        CommandGroup(after: .saveItem) {
            Button("Save MP4") {}.keyboardShortcut("s")
            Button("Show MP4 in Finder") {}.keyboardShortcut("r", modifiers: [.shift, .command])
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {}.keyboardShortcut("z")
            Button("Redo") {}.keyboardShortcut("z", modifiers: [.shift, .command])
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Cut Marked Span") {}
            Button("Put Back") {}
            Button("Remove Zoom") {}
            Divider()
            Button("Trim Start to Playhead") {}
            Button("Trim End to Playhead") {}
        }
        CommandGroup(before: .toolbar) {
            Button("Zoom In") {}.keyboardShortcut("=")
            Button("Zoom Out") {}.keyboardShortcut("-")
            Button("Fit Timeline") {}.keyboardShortcut("0")
            Divider()
            Button((zoom.readsKept ? zoom.isZoomedKept : zoom.isZoomed) ? "Fit Preview" : "Zoom Preview") {}
            Divider()
        }
    }
}

func cpu() -> Double {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return Double(time.tv_sec) * 1000 + Double(time.tv_nsec) / 1e6
}
func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1e6 : -1
}

@MainActor func measure(_ name: String, steps: Int = 200, _ step: (Int) -> Void) async {
    var times: [Double] = []
    for index in 0..<steps {
        let before = cpu()
        step(index)
        try? await Task.sleep(for: .milliseconds(20))
        times.append(cpu() - before)
    }
    times.sort()
    print(
        "PROBE \(name): main thread ms a step, median \(String(format: "%.3f", times[steps / 2])),",
        "p95 \(String(format: "%.3f", times[steps * 95 / 100])), footprint \(Int(footprint())) MB")
}

@MainActor func layers(_ layer: CALayer, _ depth: Int = 0) {
    let size = layer.bounds.size
    if size.width > 1200 || layer.contents != nil || layer.borderWidth > 0 {
        let image = layer.contents.map { String(describing: type(of: $0)) } ?? "no contents"
        print(
            "PROBE layer \(String(repeating: " ", count: depth))\(type(of: layer)) \(Int(size.width))x\(Int(size.height))",
            "scale \(layer.contentsScale) \(image) border \(layer.borderWidth) path",
            (layer as? CAShapeLayer)?.path != nil)
    }
    for child in layer.sublayers ?? [] { layers(child, depth + 1) }
}

@MainActor func run(_ zoom: Zoom) async {
    let view = CGSize(width: 1120, height: 562)
    let pane = Pane()
    let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: view), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Edge(pane: pane, view: view))
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    try? await Task.sleep(for: .seconds(2))
    print("PROBE backing scale \(window.backingScaleFactor), menu items \(NSApp.mainMenu?.items.count ?? 0)")
    await measure("nothing") { _ in }
    for (name, width, height) in [("fit 942x530", 942.0, 530.0), ("fit 1900x1069", 1900.0, 1069.0)] {
        for variant in Variant.allCases {
            pane.variant = variant
            await measure("\(variant.rawValue), pinch 3x to 4x, \(name)") {
                let amount = 3 + Double($0 % 100) / 100
                pane.frame = CGRect(x: -400, y: -300, width: width * amount, height: height * amount)
            }
            await measure("\(variant.rawValue), move at 4x, \(name)") {
                pane.frame = CGRect(x: -400 - Double($0 % 50), y: -300, width: width * 4, height: height * 4)
            }
            pane.frame = CGRect(x: 20, y: 20, width: width * 4, height: height * 4)
            try? await Task.sleep(for: .milliseconds(300))
            print("PROBE tree for \(variant.rawValue), \(name) at 4x")
            if let layer = window.contentView?.layer { layers(layer) }
        }
    }
    pane.variant = .none
    zoom.readsKept = false
    await measure("menu reads the whole zoom") { zoom.set(2 + Double($0 % 100) / 100) }
    zoom.readsKept = true
    try? await Task.sleep(for: .milliseconds(300))
    await measure("menu reads a kept value") { zoom.set(2 + Double($0 % 100) / 100) }
    print("PROBE done")
    fflush(stdout)
    exit(0)
}

final class Delegate: NSObject, NSApplicationDelegate {
    @MainActor static var zoom = Zoom()
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Task { @MainActor in await run(Self.zoom) }
    }
}

@main struct Probe: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    var body: some Scene {
        Settings { Text("Probe") }.commands { Menus(zoom: Delegate.zoom) }
    }
}
