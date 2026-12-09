import AppKit
import ComposeInspectCore
import SwiftUI


struct AnnotationControl {
    let bounds: CGRect
    let label: String
    let layer: Int
    let depth: Int

    static func parse(_ data: Data, screen: CGRect) throws -> [Self] {
        guard let windows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        var controls: [Self] = []
        func visit(_ nodes: [[String: Any]], layer: Int, depth: Int) {
            for node in nodes where node["hidden"] as? Bool != true {
                if let bounds = node["bounds"] as? String {
                    let coordinates = bounds.split { !"0123456789-".contains($0) }.compactMap { Int($0) }
                    if coordinates.count == 4, coordinates[2] > coordinates[0], coordinates[3] > coordinates[1] {
                        let rect = CGRect(x: coordinates[0], y: coordinates[1], width: coordinates[2]-coordinates[0],
                                          height: coordinates[3]-coordinates[1]).intersection(screen)
                        if !rect.isEmpty {
                            let label = ["text", "content-desc", "resource-id", "class"].compactMap { node[$0] as? String }
                                .filter { !$0.isEmpty }.joined(separator: " · ")
                            controls.append(Self(bounds: rect, label: label, layer: layer, depth: depth))
                        }
                    }
                }
                if let children = node["children"] as? [[String: Any]] { visit(children, layer: layer, depth: depth + 1) }
            }
        }
        for window in windows {
            visit(window["content"] as? [[String: Any]] ?? [], layer: window["layer"] as? Int ?? 0, depth: 0)
        }
        return controls.sorted {
            if $0.layer != $1.layer { return $0.layer > $1.layer }
            if $0.depth != $1.depth { return $0.depth > $1.depth }
            return $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height
        }
    }
}

@MainActor @Observable
final class ScreenshotAnnotation {
    var devices: [ADBDevice] = []
    var serial: String?
    var image: CGImage?
    var region: CGRect?
    var controls: [AnnotationControl] = []
    var controlLabel = ""
    var layoutStatus = ""
    var note = ""
    var busy = false
    var error: String?

    func refresh(_ tools: ToolchainSettings) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            devices = try await InspectorClient(tools: tools.resolvedTools()).devices().filter(\.online)
            if !devices.contains(where: { $0.serial == serial }) {
                serial = devices.count == 1 ? devices[0].serial : nil
            }
        } catch { self.error = error.localizedDescription }
    }

    func capture(_ tools: ToolchainSettings) async {
        guard !busy, let serial else { return }
        busy = true
        defer { busy = false }
        do {
            let client = InspectorClient(tools: try tools.resolvedTools())
            let data = try await client.adb(["-s", serial, "exec-out", "screencap", "-p"]).stdout
            guard let frame = NSBitmapImageRep(data: data)?.cgImage else {
                throw CommandFailure.failed("设备没有返回有效截图。")
            }
            image = frame
            region = nil
            note = ""
            controls = []
            controlLabel = ""
            layoutStatus = "正在读取控件布局…"
            let environment = client.tools.environment
            let paths = (environment["PATH"] ?? "").components(separatedBy: ":") + ["/usr/local/bin", "/opt/homebrew/bin"]
            guard let cli = paths.map({ URL(fileURLWithPath: $0).appendingPathComponent("android") })
                .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
                layoutStatus = "未找到 Android CLI，可手动框选。"
                return
            }
            do {
                let result = try await CommandRunner.run(cli, arguments: ["layout", "--device", serial, "--full", "--no-idle"],
                                                         environment: environment, timeout: 10)
                if result.exitCode == 0 {
                    controls = try AnnotationControl.parse(result.stdout, screen: CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
                }
            } catch { controls = [] }
            layoutStatus = controls.isEmpty ? "无可用布局，可手动框选。" : "点击控件选取，或拖动自由框选。"
        } catch { self.error = error.localizedDescription }
    }

    func copy(to pasteboard: NSPasteboard) throws {
        guard let image, let region, let crop = image.cropping(to: region) else {
            throw CommandFailure.failed("请先框选截图区域。")
        }
        let size = CGSize(width: image.width, height: image.height)
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CommandFailure.failed("无法绘制标注。")
        }
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let box = CGRect(x: region.minX, y: size.height-region.maxY, width: region.width, height: region.height)
        let line = max(2, size.width / 320)
        context.setStrokeColor(NSColor.systemRed.cgColor)
        context.stroke(box, width: line)
        guard let marked = context.makeImage() else { throw CommandFailure.failed("无法生成标注图。") }
        let description = "截图尺寸：\(image.width) × \(image.height) px\n选区（左上角为原点）：x=\(Int(region.minX)), y=\(Int(region.minY)), w=\(crop.width), h=\(crop.height)\n\n\(note)"
        var items: [NSPasteboardItem] = []
        for frame in [marked, crop] {
            let item = NSPasteboardItem()
            guard let png = NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]),
                  item.setData(png, forType: .png) else { throw CommandFailure.failed("无法复制图片。") }
            items.append(item)
        }
        let text = NSPasteboardItem()
        text.setString([description, controlLabel].filter { !$0.isEmpty }.joined(separator: "\n"), forType: .string)
        items.append(text)
        pasteboard.clearContents()
        guard pasteboard.writeObjects(items) else { throw CommandFailure.failed("无法写入剪贴板。") }
    }
}

struct ScreenshotAnnotationView: View {
    @Bindable var annotation: ScreenshotAnnotation
    @Environment(ToolchainSettings.self) private var tools
    @GestureState private var drag: CGRect?
    @State private var copied = false
    @State private var confirmCapture = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("设备", selection: $annotation.serial) {
                    Text("选择设备").tag(nil as String?)
                    ForEach(annotation.devices) { device in
                        Text("\(device.model) · \(device.serial)").tag(Optional(device.serial))
                    }
                }.fixedSize()
                Button("刷新设备") { Task { await annotation.refresh(tools) } }
                Button("截取屏幕") {
                    if annotation.region != nil || !annotation.note.isEmpty { confirmCapture = true }
                    else { Task { await annotation.capture(tools) } }
                }.disabled(annotation.serial == nil)
                if annotation.busy { ProgressView().controlSize(.small) }
                Spacer()
            }
            .disabled(annotation.busy)
            Divider()
            HStack(alignment: .top, spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .underPageBackgroundColor))
                    if let image = annotation.image {
                        canvas(image).padding(10)
                    } else {
                        ContentUnavailableView("尚未截图", systemImage: "viewfinder",
                                               description: Text("选择设备，点击「截取屏幕」。"))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    Text("标注区域").font(.headline)
                    if let box = annotation.region {
                        Text("\(Int(box.width)) × \(Int(box.height)) px").monospacedDigit()
                    } else {
                        Text("尚未选择区域").foregroundStyle(.secondary)
                    }
                    Text(annotation.layoutStatus).foregroundStyle(.secondary)
                    if !annotation.controlLabel.isEmpty { Text(annotation.controlLabel).lineLimit(3).help(annotation.controlLabel) }
                    Divider()
                    Text("问题描述").font(.headline)
                    TextEditor(text: $annotation.note)
                        .font(.body)
                        .padding(5)
                        .frame(height: 150)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.35)) }
                        .disabled(annotation.image == nil)
                    Button(copied ? "已复制图文" : "复制图文") {
                        do { try annotation.copy(to: .general); copied = true }
                        catch { annotation.error = error.localizedDescription }
                    }
                        .buttonStyle(.borderedProminent)
                        .disabled(annotation.region == nil || annotation.busy)
                    Spacer()
                }.frame(width: 230, alignment: .leading)
            }
        }.padding()
        .onChange(of: annotation.note) { copied = false }
        .onChange(of: annotation.region) { copied = false }
        .task { await tools.loadEnvironmentIfNeeded(); await annotation.refresh(tools) }
        .confirmationDialog("重新截图会替换当前标注", isPresented: $confirmCapture) {
            Button("重新截图") { Task { await annotation.capture(tools) } }
        }
        .alert("无法完成操作", isPresented: Binding(get: { annotation.error != nil }, set: { if !$0 { annotation.error = nil } })) {
            Button("好") { annotation.error = nil }
        } message: { Text(annotation.error ?? "") }
    }

    private func canvas(_ image: CGImage) -> some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / CGFloat(image.width), proxy.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width)*scale, height: CGFloat(image.height)*scale)
            Image(decorative: image, scale: 1)
                .resizable().frame(width: size.width, height: size.height)
                .overlay(alignment: .topLeading) {
                    if let box = drag ?? annotation.region?.applying(CGAffineTransform(scaleX: scale, y: scale)) {
                        Rectangle().strokeBorder(.red, lineWidth: 2)
                            .frame(width: box.width, height: box.height)
                            .offset(x: box.minX, y: box.minY)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($drag) { value, state, _ in state = box(value, size) }
                    .onEnded { value in
                        let rect = box(value, size)
                        if hypot(value.translation.width, value.translation.height) < 4 {
                            let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                            if let hit = annotation.controls.first(where: { $0.bounds.contains(point) }) {
                                annotation.region = hit.bounds
                                annotation.controlLabel = hit.label
                            }
                        } else if rect.width >= 2 && rect.height >= 2 {
                            annotation.controlLabel = ""
                            annotation.region = rect.applying(CGAffineTransform(scaleX: 1/scale, y: 1/scale)).integral
                                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
                        }
                    })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func box(_ value: DragGesture.Value, _ size: CGSize) -> CGRect {
        CGRect(x: value.startLocation.x, y: value.startLocation.y,
               width: value.location.x-value.startLocation.x, height: value.location.y-value.startLocation.y)
            .standardized.intersection(CGRect(origin: .zero, size: size))
    }
}
