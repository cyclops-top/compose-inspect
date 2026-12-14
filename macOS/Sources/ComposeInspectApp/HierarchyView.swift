import ComposeInspectCore
import AppKit
import SwiftUI

struct HierarchyView: View {
    @Bindable var store: WorkspaceStore
    @State private var showingFilterConfiguration = false
    @State private var showingLayers = false
    @FocusState private var searchFocused: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if store.snapshot.roots.count > 1 {
                    Picker("侧栏", selection: $showingLayers) {
                        Text("组件树").tag(false)
                        Text("图层").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                } else {
                    Text("组件树").font(.headline)
                }
                Spacer()
                if !showingLayers || store.snapshot.roots.count == 1 {
                    Menu {
                        Toggle("智能折叠", isOn: $store.smartFolding)
                        Button("重新折叠包装层") { store.refoldWrappers() }
                            .disabled(store.unfoldedNodeIDs.isEmpty)
                        Divider()
                        Button("聚焦所选子树") {
                            if let id = store.selectedNodeID { store.focusTree(on: id) }
                        }.disabled(store.selectedNodeID == nil || store.isCapturing)
                        Button("返回完整树") { store.exitTreeFocus() }.disabled(store.treeFocusID == nil)
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("智能折叠与子树聚焦").accessibilityLabel("组件树选项")
                }
            }.padding(.horizontal, 14).frame(height: 35)
            if showingLayers && store.snapshot.roots.count > 1 {
                layerList
            } else {
                componentTree
            }
        }.workspaceSidebar()
            .onChange(of: store.searchRequest) {
                showingLayers = false
                DispatchQueue.main.async { searchFocused = true }
            }
            .onChange(of: searchFocused) { store.searchFocused = searchFocused }
            .sheet(isPresented: $showingFilterConfiguration) { NodeFilterSettingsView(store: store) }
    }

    private var layerList: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(store.snapshot.roots.reversed().enumerated()), id: \.element.id) { index, root in
                    let visible = !store.hiddenWindowIDs.contains(root.id)
                    let thumbnail = store.windowImage(for: root)
                    HStack {
                        Button {
                            store.select(root.id)
                        } label: {
                            HStack {
                                let frame = RoundedRectangle(cornerRadius: 6, style: .continuous)
                                frame.fill(AppStyle.canvas)
                                    .frame(width: 66, height: 54)
                                    .overlay {
                                        if let thumbnail {
                                            Image(nsImage: thumbnail).resizable().scaledToFit()
                                        }
                                    }
                                    .clipShape(frame)
                                    .overlay { frame.strokeBorder(AppStyle.divider, lineWidth: 0.5) }
                                VStack(alignment: .leading) {
                                    Text("图层 \(index + 1)")
                                    Text(root.shortName).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!visible)
                        Button {
                            store.setWindow(root.id, visible: !visible)
                        } label: {
                            Image(systemName: visible ? "eye" : "eye.slash")
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(visible ? "隐藏图层 \(index + 1)" : "显示图层 \(index + 1)")
                            .disabled(thumbnail == nil)
                            .help(thumbnail == nil ? "此次采集缺少独立窗口截图" : (visible ? "隐藏这一层" : "显示这一层"))
                    }.padding(8)
                        .background(store.selectedNodeID == root.id ? Color.accentColor.opacity(0.12) : .clear)
                    Divider()
                }
            }
        }.disabled(store.isCapturing)
    }

    @ViewBuilder private var componentTree: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("查找组件", text: $store.search).textFieldStyle(.plain)
                .focused($searchFocused)
                .help("查找组件或源文件（⌘F）")
                .onSubmit { store.moveSearch() }
            if !store.search.isEmpty {
                Button { store.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain).help("清除搜索")
            }
        }.font(.system(size: 12)).padding(7)
            .padding(.horizontal, 4)
            .background(.quaternary, in: Capsule())
            .padding(.horizontal, 10).padding(.bottom, 8)
        HStack(spacing: 6) {
            Toggle("精简", isOn: $store.hideInternalNodes)
                .disabled(store.filterClickable)
                .help(store.filterClickable ? "仅可点击模式必须开启精简" : "隐藏内部实现及 Android 宿主容器，保留子组件")
            if store.capturedDetails.contains(.interactions) {
                Toggle("仅可点击", isOn: Binding(get: { store.filterClickable }, set: { store.onlyClickableNodes = $0 }))
                    .help("保留窗口根节点及具有点击动作的组件，并自动开启精简")
            }
            Spacer(minLength: 0)
            Button { showingFilterConfiguration = true } label: {
                Image(systemName: "gearshape")
            }.buttonStyle(.plain).help("配置精简规则").accessibilityLabel("配置精简规则")
        }.toggleStyle(.checkbox).font(.system(size: 11))
            .padding(.horizontal, 10).padding(.bottom, 12)
        if !store.searchHits.isEmpty {
            HStack(spacing: 8) {
                let count = store.searchHits.count
                Text(store.searchPosition.map { "\($0 + 1) / \(count)" } ?? "\(count) 个匹配")
                    .monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button { store.moveSearch(backward: true) } label: { Image(systemName: "chevron.up") }
                    .help("上一个匹配（⇧⌘G）").accessibilityLabel("上一个匹配")
                Button { store.moveSearch() } label: { Image(systemName: "chevron.down") }
                    .help("下一个匹配（⌘G）").accessibilityLabel("下一个匹配")
            }
            .controlSize(.small).padding(.horizontal, 12).padding(.bottom, 8)
        }
        if store.searchesAllComponents {
            Button("正在搜索本次采集 · 恢复筛选") { store.searchesAllComponents = false }
                .font(.caption)
        }
        if let id = store.treeFocusID, let node = store.presentationIndex.byID[id] {
            HStack(spacing: 8) {
                Button { store.exitTreeFocus() } label: { Label("返回全部", systemImage: "chevron.left") }
                    .buttonStyle(.link).fixedSize()
                Text(node.shortName).font(.callout.weight(.medium)).lineLimit(1)
                    .help(store.presentationIndex.path(to: id).map(\.shortName).joined(separator: " › "))
                Spacer(minLength: 0)
            }.padding(.horizontal, 12).padding(.bottom, 8)
        }
        NativeHierarchyView(store: store)
            .onDisappear { store.treeHoverID = nil }
            .onChange(of: store.showsHierarchy) { if !store.showsHierarchy { store.treeHoverID = nil } }
            .overlay {
                if store.searchMatches?.isEmpty == true {
                    VStack(spacing: 8) {
                        Text("未找到“\(store.search)”").lineLimit(3)
                        if (store.hideInternalNodes || store.onlySourceNodes) && !store.searchesAllComponents {
                            Button("在本次采集的全部组件中搜索") { store.searchesAllComponents = true }
                        }
                    }.font(.callout).padding().multilineTextAlignment(.center)
                }
            }
        HStack(spacing: 5) {
            Text("右侧数字为原始层级").font(.caption)
            Spacer()
        }.foregroundStyle(.tertiary).padding(12)
    }
}

/// Native row selection happens on the first mouse-down. Double-action only changes expansion,
/// so single selection is never delayed by waiting for a possible double-click gesture.
struct NativeHierarchyView: NSViewRepresentable {
    let store: WorkspaceStore

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = ComponentOutline()
        outline.coordinator = context.coordinator
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("component"))
        column.resizingMask = []
        column.maxWidth = .greatestFiniteMagnitude
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.usesAutomaticRowHeights = false
        outline.rowHeight = 29
        outline.intercellSpacing = .zero
        outline.indentationPerLevel = 10
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.style = .sourceList
        outline.backgroundColor = .clear
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.floatsGroupRows = false
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.doubleClick(_:))
        outline.setAccessibilityLabel("组件树，单击选择，双击展开或收起")
        let scroll = HierarchyScrollView()
        scroll.documentView = outline
        scroll.verticalScrollElasticity = .none
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.usesPredominantAxisScrolling = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        context.coordinator.outline = outline
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.synchronize(store: store)
    }

    @MainActor final class Item: NSObject {
        let node: InspectorNode
        var children: [Item] = []
        let hierarchyDepth: Int
        let foldedIDs: [String]
        var folded: Bool { !foldedIDs.isEmpty }
        let textWidth: CGFloat
        init(node: InspectorNode, depth: Int, foldedIDs: [String] = []) {
            self.foldedIDs = foldedIDs
            self.node = node
            self.hierarchyDepth = depth
            let title = node.shortName + (node.label.map { " " + $0.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ") } ?? "")
            textWidth = (title as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)]).width
        }
    }

    @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        var store: WorkspaceStore
        weak var outline: NSOutlineView?
        private var snapshotID: UUID?
        private var hiddenWindowIDs: Set<String> = []
        private var query = ""
        private var focusID: String?
        private var fullTreeOrigin: CGPoint?
        private var folding = false
        private var revealed: Set<String> = []
        private var foldedIDs: Set<String> = []
        private var menuNodeID: String?
        private var presentationRevision: UInt?
        private var roots: [Item] = []
        private var items: [String: Item] = [:]
        private var synchronizing = false
        private var collapsedSearchItems: Set<String> = []
        private var expandedIDs: Set<String> = []
        private var issueNodeIDs: Set<String> = []
        private var selectionRevision: UInt?

        init(store: WorkspaceStore) { self.store = store }

        func synchronize(store: WorkspaceStore) {
            self.store = store
            guard let outline else { return }
            synchronizing = true
            defer { synchronizing = false }
            let treeChanged = snapshotID != store.snapshot.id || presentationRevision != store.presentationRevision
            let issues = Set(store.issues.filter { $0.component.snapshotID == store.snapshot.id }.map(\.component.nodeID))
            let issuesChanged = issues != issueNodeIDs
            issueNodeIDs = issues
            let selectionChanged = selectionRevision != store.selectionRevision
            let selectedFolded = store.selectedNodeID.map { foldedIDs.contains($0) } ?? false
            let rebuilt = treeChanged || query != store.search || hiddenWindowIDs != store.hiddenWindowIDs
                || focusID != store.treeFocusID || folding != store.smartFolding
                || revealed != store.unfoldedNodeIDs || selectedFolded || !issues.isDisjoint(with: foldedIDs)
            var restoreOrigin: CGPoint?
            if snapshotID != store.snapshot.id {
                fullTreeOrigin = nil
            } else if focusID == nil && store.treeFocusID != nil {
                fullTreeOrigin = outline.enclosingScrollView?.contentView.bounds.origin
            } else if focusID != nil && store.treeFocusID == nil {
                restoreOrigin = fullTreeOrigin
                fullTreeOrigin = nil
            }
            if rebuilt {
                snapshotID = store.snapshot.id
                hiddenWindowIDs = store.hiddenWindowIDs
                query = store.search
                focusID = store.treeFocusID
                folding = store.smartFolding
                revealed = store.unfoldedNodeIDs
                foldedIDs.removeAll()
                presentationRevision = store.presentationRevision
                collapsedSearchItems.removeAll()
                let index = store.presentationIndex
                if treeChanged {
                    // Item identity and text measurements survive search edits.
                    items = Dictionary(uniqueKeysWithValues: index.nodes.map {
                        ($0.id, Item(node: $0, depth: store.snapshotIndex.depths[$0.id] ?? 0))
                    })
                }
                let visibleIDs = store.searchMatches
                for item in items.values {
                    item.children = item.node.children.compactMap {
                        visibleIDs?.contains($0.id) == false ? nil : items[$0.id]
                    }
                }
                if let focusID, let root = items[focusID] {
                    roots = [root]
                } else {
                    roots = store.visibleRoots.compactMap { visibleIDs?.contains($0.id) == false ? nil : items[$0.id] }
                }
                if folding && query.isEmpty { foldChains(protecting: store.selectedNodeID) }
                outline.reloadData()
            }
            if selectionChanged && !query.isEmpty {
                collapsedSearchItems.subtract(store.path.map(\.id))
            }
            if rebuilt || expandedIDs != store.expandedNodes || selectionChanged {
                for root in roots { synchronizeExpansion(root, outline: outline) }
                expandedIDs = store.expandedNodes
                updateContentWidth()
            }
            if let restoreOrigin, let scroll = outline.enclosingScrollView {
                outline.layoutSubtreeIfNeeded()
                scroll.contentView.scroll(to: restoreOrigin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            let selectedItem = store.selectedNodeID.flatMap { items[$0] }
            let row = selectedItem.map { outline.row(forItem: $0) } ?? -1
            let reveal = rebuilt || selectionChanged
            selectionRevision = store.selectionRevision
            let viewport = outline.enclosingScrollView?.contentView.bounds
            if row >= 0 {
                if outline.selectedRow != row {
                    outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                if reveal, let item = selectedItem, let viewport { revealSelection(item, row: row, viewport: viewport) }
            } else if store.selectedNodeID == nil, outline.selectedRow != -1 { outline.deselectAll(nil) }
            // Refresh row labels/issue indicators without destroying item identity or expansion state.
            guard issuesChanged && !rebuilt else { return }
            let rows = outline.rows(in: outline.visibleRect)
            for row in rows.location..<(rows.location + rows.length) {
                if let item = outline.item(atRow: row) as? Item,
                   let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? HierarchyNodeCellView {
                    configure(cell, for: item)
                }
            }
        }

        // Project single-child runs onto temporary rows. Real items keep their IDs,
        // so the inspector, hit testing, and copied paths never see synthetic nodes.
        private func foldChains(protecting selectedID: String?) {
            let wrappers: Set<String> = ["Box", "Content", "Layout", "AndroidViewHolder", "AnimatedContent",
                "AnimatedContentImpl", "AnimatedEnterExitImpl", "NavDisplay", "MultiMeasureLayout"]
            func canFold(_ item: Item) -> Bool {
                let node = item.node
                return item.children.count == 1 && node.id != selectedID && !revealed.contains(node.id)
                    && !issueNodeIDs.contains(node.id) && (node.label ?? "").isEmpty
                    && node.clickTargetID == nil && !node.isClickable
                    && (wrappers.contains(node.shortName) || node.isVirtualLayoutGroup)
            }
            var pending = roots
            while let parent = pending.popLast() {
                for index in parent.children.indices {
                    let first = parent.children[index]
                    var cursor = first
                    var ids: [String] = []
                    while canFold(cursor) {
                        ids.append(cursor.node.id)
                        cursor = cursor.children[0]
                    }
                    if ids.count >= 2 {
                        let group = Item(node: first.node, depth: first.hierarchyDepth, foldedIDs: ids)
                        group.children = [cursor]
                        parent.children[index] = group
                        foldedIDs.formUnion(ids)
                    }
                    pending.append(cursor)
                }
            }
        }

        func hover(_ item: Item?) {
            let id = item.flatMap { $0.folded ? nil : $0.node.id }
            if store.treeHoverID != id { store.treeHoverID = id }
        }

        func menu(for item: Item) -> NSMenu {
            let menu = NSMenu()
            menuNodeID = item.node.id
            let focus = menu.addItem(withTitle: "聚焦此子树", action: #selector(focusBranch), keyEquivalent: "")
            focus.target = self
            focus.isEnabled = !store.isCapturing
            if focusID != nil {
                menu.addItem(withTitle: "返回完整树", action: #selector(exitFocus), keyEquivalent: "").target = self
            }
            menu.autoenablesItems = false
            return menu
        }

        @objc private func focusBranch() {
            if let id = menuNodeID { store.focusTree(on: id) }
        }
        @objc private func exitFocus() { store.exitTreeFocus() }

        private func revealSelection(_ item: Item, row: Int, viewport: CGRect) {
            guard let outline, let scroll = outline.enclosingScrollView else { return }
            outline.layoutSubtreeIfNeeded()
            let rowRect = outline.rect(ofRow: row)
            var left = CGFloat(outline.level(forRow: row)) * outline.indentationPerLevel + 16
            var right = left + 24 + item.textWidth
            if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? HierarchyNodeCellView {
                cell.layoutSubtreeIfNeeded()
                if let label = cell.textField {
                    left = label.convert(label.bounds, to: outline).minX
                    right = left + label.attributedStringValue.size().width + 42
                }
            }
            let disclosure = outline.frameOfOutlineCell(atRow: row)
            if !disclosure.isEmpty { left = min(left, disclosure.minX) }
            let target = CGRect(x: left, y: rowRect.minY, width: max(0, right - left), height: rowRect.height)
            let visible = CGRect(origin: viewport.origin, size: scroll.contentView.bounds.size)
            let origin = TreeSelectionViewport.origin(revealing: target, in: visible, documentSize: outline.bounds.size)
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        private func synchronizeExpansion(_ item: Item, outline: NSOutlineView) {
            guard !item.children.isEmpty else { return }
            let expanded = query.isEmpty ? (item.folded || store.expandedNodes.contains(item.node.id)) : !collapsedSearchItems.contains(item.node.id)
            if expanded {
                if !outline.isItemExpanded(item) { outline.expandItem(item) }
                for child in item.children { synchronizeExpansion(child, outline: outline) }
            } else if outline.isItemExpanded(item) { outline.collapseItem(item) }
        }

        private func updateContentWidth() {
            guard let outline, let scroll = outline.enclosingScrollView as? HierarchyScrollView else { return }
            (outline as? ComponentOutline)?.refreshHover()
            var width: CGFloat = 0
            for row in 0..<outline.numberOfRows {
                guard let item = outline.item(atRow: row) as? Item else { continue }
                width = max(width, item.textWidth + CGFloat(outline.level(forRow: row)) * outline.indentationPerLevel + 72)
            }
            scroll.contentWidth = ceil(width)
            scroll.tile()
            outline.needsLayout = true
            outline.needsDisplay = true
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            (item as? Item)?.children.count ?? roots.count
        }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            ((item as? Item)?.children ?? roots)[index]
        }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            !(item as! Item).children.isEmpty
        }
        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            let identifier = NSUserInterfaceItemIdentifier("hierarchyRow")
            let row = outlineView.makeView(withIdentifier: identifier, owner: self) as? HierarchyRowView ?? HierarchyRowView()
            row.identifier = identifier
            row.outline = outlineView
            return row
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            let item = item as! Item
            let identifier = NSUserInterfaceItemIdentifier("nodeCell")
            let cell: HierarchyNodeCellView
            if let reused = outlineView.makeView(withIdentifier: identifier, owner: self) as? HierarchyNodeCellView { cell = reused }
            else {
                cell = HierarchyNodeCellView()
                cell.identifier = identifier
                let label = NSTextField(labelWithString: "")
                label.lineBreakMode = .byTruncatingTail
                label.maximumNumberOfLines = 1
                label.usesSingleLineMode = true
                cell.addSubview(label)
                cell.addSubview(cell.depthLabel)
                cell.textField = label
            }
            configure(cell, for: item)
            return cell
        }

        private func configure(_ cell: HierarchyNodeCellView, for item: Item) {
            let node = item.node
            cell.needsLayout = true
            if item.folded {
                let names = item.foldedIDs.compactMap { items[$0]?.node.shortName }
                let title = "···  \(names.count) 层"
                cell.depthLabel.stringValue = ""
                cell.depthLabel.toolTip = nil
                cell.textField?.attributedStringValue = NSAttributedString(string: title, attributes: [
                    .foregroundColor: NSColor.controlAccentColor, .font: NSFont.systemFont(ofSize: 12, weight: .medium)
                ])
                cell.toolTip = "点击展开：" + names.joined(separator: " › ")
                cell.setAccessibilityLabel("展开 \(names.count) 层包装组件")
                return
            }
            cell.depthLabel.stringValue = String(item.hierarchyDepth)
            cell.depthLabel.toolTip = "原始层级 \(item.hierarchyDepth)"
            let text = NSMutableAttributedString(string: node.shortName, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)])
            if let label = node.label {
                let singleLine = label.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
                text.append(NSAttributedString(string: " \(singleLine)", attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor]))
            }
            if issueNodeIDs.contains(node.id) {
                text.append(NSAttributedString(string: "  •", attributes: [.foregroundColor: NSColor.controlAccentColor]))
            }
            cell.textField?.attributedStringValue = text
            cell.toolTip = node.displayName + (node.source.map { " · \($0.text)" } ?? "")
            cell.setAccessibilityLabel(node.displayName + "，层级 \(item.hierarchyDepth)")
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !synchronizing, let outline, outline.selectedRow >= 0,
                  let item = outline.item(atRow: outline.selectedRow) as? Item else { return }
            if item.folded {
                store.revealWrappers(item.foldedIDs)
            } else {
                store.select(item.node.id)
            }
            outline.window?.makeFirstResponder(outline)
        }

        @objc func doubleClick(_ sender: NSOutlineView) {
            guard sender.clickedRow >= 0, let item = sender.item(atRow: sender.clickedRow) as? Item,
                  !item.children.isEmpty else { return }
            if sender.isItemExpanded(item) { sender.collapseItem(item) } else { sender.expandItem(item) }
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !synchronizing, let item = notification.userInfo?["NSObject"] as? Item else { return }
            store.expandedNodes.insert(item.node.id)
            collapsedSearchItems.remove(item.node.id)
            updateContentWidth()
        }
        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !synchronizing, let item = notification.userInfo?["NSObject"] as? Item else { return }
            if item.folded { store.revealWrappers(item.foldedIDs); return }
            store.expandedNodes.remove(item.node.id)
            if !query.isEmpty { collapsedSearchItems.insert(item.node.id) }
            updateContentWidth()
        }
    }
}

private final class ComponentOutline: NSOutlineView {
    weak var coordinator: NativeHierarchyView.Coordinator?
    private var tracking: NSTrackingArea?
    private var pointerInside = false
    private var refreshScheduled = false

    // Scrolling and expansion can change the row under a stationary pointer.
    func refreshHover() {
        guard pointerInside, !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            guard self.pointerInside, let window = self.window, window.isKeyWindow,
                  !self.isHiddenOrHasHiddenAncestor else { return }
            let point = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let row = self.visibleRect.contains(point) ? self.row(at: point) : -1
            self.coordinator?.hover(row < 0 ? nil : self.item(atRow: row) as? NativeHierarchyView.Item)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
            .mouseEnteredAndExited, .mouseMoved], owner: self)
        tracking = area
        addTrackingArea(area)
    }

    private func item(at event: NSEvent) -> NativeHierarchyView.Item? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        return index < 0 ? nil : item(atRow: index) as? NativeHierarchyView.Item
    }

    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        coordinator?.hover(item(at: event))
    }
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        coordinator?.hover(item(at: event))
    }
    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        coordinator?.hover(nil)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item = item(at: event), !item.folded else { return nil }
        return coordinator?.menu(for: item)
    }
}

private final class HierarchyNodeCellView: NSTableCellView {
    let depthLabel: NSTextField = {
        let field = NSTextField(labelWithString: "")
        field.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        field.textColor = .secondaryLabelColor
        field.alignment = .right
        field.setAccessibilityElement(false)
        return field
    }()

    override func layout() {
        super.layout()
        guard let label = textField else { return }
        // Keep the depth at the viewport edge even when another branch is much wider.
        let trailing = max(0, visibleRect.maxX - 8)
        let width = min(trailing, max(24, depthLabel.intrinsicContentSize.width))
        depthLabel.frame = CGRect(x: trailing - width, y: floor((bounds.height - 14) / 2), width: width, height: 14)
        label.frame = CGRect(x: 2, y: floor((bounds.height - 16) / 2),
                             width: max(0, trailing - width - 8), height: 16)
    }
}

/// Draw in the row so the guides remain visible over AppKit's selection background.
final class HierarchyRowView: NSTableRowView {
    weak var outline: NSOutlineView?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // The native inactive selection blends into the glass when editing a description.
        if isSelected && !isEmphasized {
            drawInactiveSelection()
        }
        (isSelected && isEmphasized ? NSColor.selectedControlTextColor : .secondaryLabelColor)
            .withAlphaComponent(0.6).setStroke()
        branchPath().stroke()
    }

    private func drawInactiveSelection() {
        // Anchor the marker to the viewport even when the tree scrolls horizontally.
        let rect = NSRect(x: visibleRect.minX + 1, y: bounds.minY + 1,
                          width: visibleRect.width - 2, height: bounds.height - 2)
        guard rect.width > 8, rect.height > 8 else { return }
        let accent = NSColor.controlAccentColor
        let highlight = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        accent.withAlphaComponent(0.24).setFill()
        highlight.fill()
        accent.withAlphaComponent(0.85).setStroke()
        highlight.stroke()
        let marker = NSRect(x: rect.minX + 1, y: rect.minY + 4, width: 3, height: rect.height - 8)
        accent.setFill()
        NSBezierPath(roundedRect: marker, xRadius: 1.5, yRadius: 1.5).fill()
    }

    func branchPath() -> NSBezierPath {
        let path = NSBezierPath()
        guard let outline else { return path }
        let row = outline.row(for: self)
        guard row >= 0, let item = outline.item(atRow: row) as? NativeHierarchyView.Item else { return path }
        func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            path.move(to: NSPoint(x: x, y: y))
            path.line(to: NSPoint(x: endX, y: endY))
        }
        func disclosureX(_ row: Int) -> CGFloat {
            convert(outline.frameOfOutlineCell(atRow: row), from: outline).midX
        }

        let top = isFlipped ? bounds.minY : bounds.maxY
        let bottom = isFlipped ? bounds.maxY : bounds.minY
        let gap: CGFloat = 7
        if outline.isItemExpanded(item), !item.children.isEmpty {
            let x = disclosureX(row)
            line(x, bounds.midY + (isFlipped ? gap : -gap), x, bottom)
        }
        var child = item
        while let parent = outline.parent(forItem: child) as? NativeHierarchyView.Item {
            let x = disclosureX(outline.row(forItem: parent))
            let continues = parent.children.last !== child
            if child === item {
                line(x, top, x, continues ? bottom : bounds.midY)
                line(x, bounds.midY, x + outline.indentationPerLevel - gap, bounds.midY)
            } else if continues {
                line(x, top, x, bottom)
            }
            child = parent
        }
        return path
    }
}

/// Keep the document as wide as the longest indented row, while filling a wider viewport.
private final class HierarchyScrollView: NSScrollView {
    var contentWidth: CGFloat = 0
    private var lastRightEdge: CGFloat = -1

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        guard let outline = documentView as? ComponentOutline else { return }
        outline.refreshHover()
        let edge = clip.bounds.maxX
        guard edge != lastRightEdge else { return }
        lastRightEdge = edge
        let rows = outline.rows(in: outline.visibleRect)
        for row in rows.location..<(rows.location + rows.length) {
            outline.view(atColumn: 0, row: row, makeIfNecessary: false)?.needsLayout = true
            if outline.isRowSelected(row) {
                outline.rowView(atRow: row, makeIfNecessary: false)?.needsDisplay = true
            }
        }
    }
    override func tile() {
        super.tile()
        guard let outline = documentView as? NSOutlineView, let column = outline.tableColumns.first else { return }
        let width = max(contentWidth, contentSize.width)
        if abs(column.width - width) > 0.5 { column.width = width }
    }
}
