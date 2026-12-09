import ComposeInspectCore
import SwiftUI

struct CaptureFilterEditor: View {
    private enum Tab { case details, filters }
    @State private var tab = Tab.details
    @State private var onlySourceNodes: Bool

    private enum Mode: String, CaseIterable {
        case skip = "仅跳过节点"
        case prune = "跳过整棵子树"

        var key: String { self == .skip ? "captureSkipNodes" : "capturePruneNodes" }
    }

    private struct Rule: Identifiable {
        let id = UUID()
        var name: String
        var mode: Mode
        var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: UUID?
    @State private var rules: [Rule]
    private static let separators = CharacterSet(charactersIn: ",，")

    let store: WorkspaceStore
    @State private var details: Set<CaptureDetail>

    init(store: WorkspaceStore) {
        self.store = store
        _onlySourceNodes = State(initialValue: store.onlySourceNodes)
        _details = State(initialValue: store.captureDetails)
        var seen = Set<String>()
        var loaded = [Rule]()
        // Older preferences could contain the same name in both modes. Pruning wins.
        for mode in [Mode.prune, .skip] {
            let value = UserDefaults.standard.string(forKey: mode.key) ?? ""
            for entry in value.components(separatedBy: Self.separators) {
                let name = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty && seen.insert(name).inserted {
                    loaded.append(Rule(name: name, mode: mode))
                }
            }
        }
        _rules = State(initialValue: loaded)
    }

    private var validation: String? {
        let names = rules.map(\.trimmed)
        if names.contains("") { return "请填写每条规则的函数名。" }
        if names.contains(where: { $0.rangeOfCharacter(from: Self.separators) != nil }) {
            return "每条规则只填写一个函数名。"
        }
        return Set(names).count == names.count ? nil : "同一个函数名只能设置一条规则。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.title2).foregroundStyle(Color.accentColor)
                    .frame(width: 42, height: 42)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 4) {
                    Text("抓取选项").font(.title2.bold())
                    Text("保存后对所有项目的下次抓取生效。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(20)
            Picker("抓取选项分组", selection: $tab) {
                Text("组件详情").tag(Tab.details)
                Text("节点筛选").tag(Tab.filters)
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20).padding(.bottom, 16)
            Divider()
            switch tab {
            case .details:
                VStack(alignment: .leading, spacing: 12) {
                    VStack(spacing: 0) {
                        ForEach(CaptureDetail.allCases, id: \.self) { detail in
                            let info = detailAppearance(detail)
                            HStack(spacing: 12) {
                                Image(systemName: info.icon)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(info.tint)
                                    .frame(width: 30, height: 30)
                                    .background(info.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(detail.title).font(.body.weight(.medium))
                                    Text(info.caption).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Toggle(detail.title, isOn: Binding(get: { details.contains(detail) }, set: { enabled in
                                    if enabled { details.insert(detail) } else { details.remove(detail) }
                                })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                            }.padding(.horizontal, 14).padding(.vertical, 8)
                            if detail != CaptureDetail.allCases.last { Divider().padding(.leading, 56) }
                        }
                    }.background(.background, in: RoundedRectangle(cornerRadius: 10))
                    Text("全部关闭时，仅采集结构、源码位置和边界。").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }.padding(18)
            case .filters:
                filters
            }
            Divider()
            HStack {
                Spacer()
                if let validation {
                    Button(validation) { tab = .filters }.buttonStyle(.link).font(.caption)
                }
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    if store.onlySourceNodes != onlySourceNodes { store.onlySourceNodes = onlySourceNodes }
                    store.captureDetails = details
                    for mode in Mode.allCases {
                        let names = rules.filter { $0.mode == mode }.map(\.trimmed)
                        UserDefaults.standard.set(names.joined(separator: ","), forKey: mode.key)
                    }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(validation != nil)
            }.padding(16)
        }
        .frame(width: 580, height: 466)
    }

    private func detailAppearance(_ detail: CaptureDetail) -> (icon: String, tint: Color, caption: String) {
        switch detail {
        case .parameters: ("curlybraces", .blue, "文本、字体与函数参数")
        case .styles: ("square.3.layers.3d", .purple, "布局尺寸、形状与修饰符")
        case .interactions: ("hand.tap", .orange, "点击、选中与焦点状态")
        case .viewport: ("list.bullet", .teal, "可见列表项与滚动位置")
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("仅采集有源码的组件").font(.body.weight(.medium))
                    Text("跳过没有源码文件名的节点，保留其有源码的子节点。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("仅采集有源码的组件", isOn: $onlySourceNodes)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }.padding(12).background(.background, in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Text("函数名规则").font(.headline)
                Spacer()
                Button {
                    let rule = Rule(name: "", mode: .skip)
                    rules.append(rule)
                    focused = rule.id
                } label: { Label("添加规则", systemImage: "plus") }
                .controlSize(.small)
            }
            Group {
                if rules.isEmpty {
                    ContentUnavailableView("暂无函数名规则", systemImage: "list.bullet",
                                           description: Text("添加 Compose 函数名，选择要跳过的范围。"))
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach($rules) { $rule in
                                    HStack(spacing: 12) {
                                        Image(systemName: "function").foregroundStyle(.secondary)
                                        TextField("Compose 函数名", text: $rule.name)
                                            .font(.system(.body, design: .monospaced))
                                            .textFieldStyle(.plain).focused($focused, equals: rule.id)
                                        Picker("过滤模式", selection: $rule.mode) {
                                            ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                        }.labelsHidden().pickerStyle(.menu).frame(width: 130)
                                        Button(role: .destructive) { rules.removeAll { $0.id == rule.id } } label: {
                                            Image(systemName: "trash")
                                        }.buttonStyle(.borderless).help("删除规则").accessibilityLabel("删除规则")
                                    }.padding(.horizontal, 12).frame(height: 38).id(rule.id)
                                    if rules.last?.id != rule.id { Divider().padding(.leading, 36) }
                                }
                            }
                        }.onChange(of: focused) { _, id in
                            if let id { proxy.scrollTo(id) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
        }.padding(18)
    }
}
