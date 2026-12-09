import AppKit
import ComposeInspectCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class ScreenshotAnnotation {
    var devices: [ADBDevice] = []
    var serial: String?
    var image: CGImage?
    var region: CGRect?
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
        } catch { self.error = error.localizedDescription }
    }

    func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "导出到此处"
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        do {
            let url = try writeExport(to: parent)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { self.error = error.localizedDescription }
    }

    func writeExport(to parent: URL) throws -> URL {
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
        var files = ["问题描述.txt": FileWrapper(regularFileWithContents: Data(description.utf8))]
        for (name, frame) in [("标注全图.png", marked), ("选区原图.png", crop)] {
            guard let png = NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]) else {
                throw CommandFailure.failed("无法编码 PNG。")
            }
            files[name] = FileWrapper(regularFileWithContents: png)
        }
        let url = parent.appendingPathComponent("截图标注-" + UUID().uuidString)
        try FileWrapper(directoryWithFileWrappers: files).write(to: url, options: .atomic, originalContentsURL: nil)
        return url
    }
}

struct ScreenshotAnnotationView: View {
    @Bindable var annotation: ScreenshotAnnotation
    @Environment(ToolchainSettings.self) private var tools
    @GestureState private var drag: CGRect?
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
                        Text("在截图上拖动以选中区域。").foregroundStyle(.secondary)
                    }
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
                    Button("导出图文…") { annotation.export() }
                        .buttonStyle(.borderedProminent)
                        .disabled(annotation.region == nil || annotation.busy)
                    Spacer()
                }.frame(width: 230, alignment: .leading)
            }
        }.padding()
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
                .gesture(DragGesture(minimumDistance: 2)
                    .updating($drag) { value, state, _ in state = box(value, size) }
                    .onEnded { value in
                        let rect = box(value, size)
                        if rect.width >= 2 && rect.height >= 2 {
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
