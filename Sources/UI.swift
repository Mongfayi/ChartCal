import AppKit
import UniformTypeIdentifiers

// MARK: - small helpers

func label(_ s: String, size: CGFloat = 11, weight: NSFont.Weight = .regular,
           color: NSColor = .secondaryLabelColor) -> NSTextField {
    let t = NSTextField(labelWithString: s)
    t.font = .systemFont(ofSize: size, weight: weight)
    t.textColor = color
    t.maximumNumberOfLines = 0
    t.lineBreakMode = .byWordWrapping
    t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return t
}

func hline() -> NSBox {
    let b = NSBox()
    b.boxType = .separator
    return b
}

final class DropView: NSView {
    var onFiles: (([URL]) -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onFiles?(urls)
        return true
    }
}

// MARK: - preview

final class PreviewView: NSView {
    weak var model: AppModel?
    var item: PhotoItem? { didSet { needsDisplay = true; updateBadge() } }
    private let badge = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
        badge.font = .systemFont(ofSize: 11, weight: .medium)
        badge.textColor = .white
        badge.drawsBackground = true
        badge.backgroundColor = NSColor(white: 0, alpha: 0.55)
        badge.isBordered = false
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 10
        badge.layer?.masksToBounds = true
        addSubview(badge)

        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .tertiaryLabelColor
        hint.alignment = .center
        addSubview(hint)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var imageRect: NSRect {
        guard let img = item?.preview ?? item?.thumbnail, img.size.width > 0 else { return .zero }
        let box = bounds.insetBy(dx: 12, dy: 12)
        let k = min(box.width / img.size.width, box.height / img.size.height)
        let w = img.size.width * k, h = img.size.height * k
        return NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }

    override func layout() {
        super.layout()
        badge.sizeToFit()
        badge.frame.size = NSSize(width: badge.frame.width + 16, height: 20)
        badge.frame.origin = NSPoint(x: 14, y: 14)
        hint.sizeToFit()
        hint.frame.origin = NSPoint(x: (bounds.width - hint.frame.width) / 2,
                                    y: (bounds.height - hint.frame.height) / 2)
    }

    private func updateBadge() {
        guard let item else {
            badge.stringValue = ""
            badge.isHidden = true
            hint.stringValue = ""
            return
        }
        if item.manualMode {
            badge.stringValue = "点击色卡四个角 · \(item.manualPoints.count)/4（Esc 取消）"
        } else if item.state == .working {
            badge.stringValue = "正在检测色卡…"
        } else if let p = model?.profile(for: item) {
            badge.stringValue = String(format: "%@ · ΔE %.2f", item.detection?.autodetected == false ? "手动标注" : "自动寻卡", p.meanDE)
        } else {
            badge.stringValue = item.state == .failed ? "未找到色卡 · 按 M 手动标注" : item.name
        }
        badge.isHidden = badge.stringValue.isEmpty
        hint.stringValue = item.preview == nil && item.state == .working ? "处理中…" : ""
        needsDisplay = true
        needsLayout = true
    }

    func refresh() { updateBadge() }

    override func draw(_ dirtyRect: NSRect) {
        // 注意：必须裁剪到 bounds，否则在非 layer-backed 的窗口里会刷满整个窗口
        let fillRect = dirtyRect.intersection(bounds)
        if !fillRect.isNull && !fillRect.isEmpty {
            NSColor(white: 0.07, alpha: 1).setFill()
            fillRect.fill()
        }
        guard let item else {
            drawCenteredHint("把照片拖到这里", sub: "或点左下角「导入照片…」（也支持拖到 ChartCal.command 上）")
            return
        }
        let r = imageRect
        if let img = item.preview ?? item.thumbnail, r.width > 1 {
            if !Testkit.flag("CHARTCAL_CGDRAW") {
                img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1,
                         respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            } else if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: bounds.height)
                ctx.scaleBy(x: 1, y: -1)
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: r)
                ctx.restoreGState()
            }
        }
        guard let det = item.detection, item.preview != nil else {
            if item.manualMode {
                drawManualPoints(item, r)
            }
            return
        }
        let s = det.imageSize.width > 1 ? det.imageSize : item.imageSize
        guard s.width > 1, s.height > 1 else { return }
        func map(_ p: CGPoint) -> NSPoint {
            NSPoint(x: r.minX + p.x / s.width * r.width, y: r.minY + p.y / s.height * r.height)
        }
        // 24 patch outlines
        let path = NSBezierPath()
        path.lineWidth = 1.0
        for patch in CHART_PATCHES {
            let q = det.transform.patchOutline(patch).map(map)
            path.move(to: q[0]); path.line(to: q[1]); path.line(to: q[2]); path.line(to: q[3])
            path.close()
        }
        NSColor(white: 1, alpha: 0.82).setStroke()
        path.stroke()

        // block corners
        let c = det.transform.cardCorners().map(map)
        let outer = NSBezierPath()
        outer.lineWidth = 1.5
        outer.setLineDash([5, 3], count: 2, phase: 0)
        outer.move(to: c[0]); outer.line(to: c[1]); outer.line(to: c[2]); outer.line(to: c[3])
        outer.close()
        NSColor.systemGreen.withAlphaComponent(0.9).setStroke()
        outer.stroke()

        if item.manualMode { drawManualPoints(item, r) }
    }

    private func drawCenteredHint(_ text: String, sub: String) {
        let mid = NSPoint(x: bounds.midX, y: bounds.midY - 4)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 17, weight: .medium),
            .foregroundColor: NSColor(white: 0.62, alpha: 1),
        ]
        let t = text as NSString
        var sz = t.size(withAttributes: attrs)
        t.draw(at: NSPoint(x: mid.x - sz.width / 2, y: mid.y), withAttributes: attrs)
        let attrs2: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(white: 0.42, alpha: 1),
        ]
        let t2 = sub as NSString
        sz = t2.size(withAttributes: attrs2)
        t2.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: mid.y + 26), withAttributes: attrs2)
    }

    private func drawManualPoints(_ item: PhotoItem, _ r: NSRect) {
        for (i, p) in item.manualPoints.enumerated() {
            let pt = NSPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height)
            let dot = NSBezierPath(ovalIn: NSRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12))
            NSColor.systemYellow.setFill(); dot.fill()
            let t = "\(i + 1)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                .foregroundColor: NSColor.black,
            ]
            let sz = t.size(withAttributes: attrs)
            t.draw(at: NSPoint(x: pt.x - sz.width / 2, y: pt.y - sz.height / 2), withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let item, item.manualMode, let model else { return }
        let loc = convert(event.locationInWindow, from: nil)
        let r = imageRect
        guard r.contains(loc), r.width > 1 else { return }
        let n = CGPoint(x: (loc.x - r.minX) / r.width, y: (loc.y - r.minY) / r.height)
        model.addManualPoint(item, n)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // esc
            if let item { item.manualMode = false; item.manualPoints = []; needsDisplay = true; updateBadge() }
            return
        }
        super.keyDown(with: event)
    }

    override var acceptsFirstResponder: Bool { true }
}

// MARK: - main view controller

final class MainViewController: NSViewController {
    let model: AppModel

    private let leftPane = NSView()
    private let rightPane = NSView()
    private let statusBar = NSView()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let preview = PreviewView()
    private let importButton = NSButton()
    private let statusLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let progressBar = NSProgressIndicator()

    private let modeControl = NSSegmentedControl(labels: ["照片观感", "色度还原"],
                                                 trackingMode: .selectOne, target: nil, action: nil)
    private let modeHint = label("")
    private let profilePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let outputButton = NSButton()
    private let exportButton = NSButton()
    private let photoName = label("", size: 12, weight: .semibold, color: .labelColor)
    private let photoEngine = label("", size: 10, weight: .regular, color: .secondaryLabelColor)
    private let photoInfo = label("")
    private let redoButton = NSButton()
    private let manualButton = NSButton()
    private let saveButton = NSButton()
    private let libraryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let libraryDeleteButton = NSButton()
    private let correctButton = NSButton()
    private let removeButton = NSButton()
    private let outputPathLabel = NSTextField(labelWithString: "")

    private var menuSignature = ""
    private var isRefreshing = false
    private var needsAnotherRefresh = false

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = DropView(frame: NSRect(x: 0, y: 0, width: 1280, height: 820))
        root.autoresizingMask = [.width, .height]
        root.onFiles = { [weak self] urls in self?.model.add(urls: urls) }
        view = root

        // left: table
        leftPane.wantsLayer = true
        leftPane.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        buildTable(in: leftPane)
        root.addSubview(leftPane)

        // right: inspector
        rightPane.wantsLayer = true
        rightPane.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        buildInspector(in: rightPane)
        root.addSubview(rightPane)

        // centre: preview
        preview.model = model
        root.addSubview(preview)

        // status bar
        let bar = statusBar
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        statusLabel.frame = NSRect(x: 10, y: 6, width: 1100, height: 16)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        bar.addSubview(statusLabel)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.frame = NSRect(x: 1240, y: 5, width: 16, height: 16)
        bar.addSubview(spinner)

        progressBar.style = .bar
        progressBar.controlSize = .small
        progressBar.isIndeterminate = false
        progressBar.minValue = 0; progressBar.maxValue = 1
        progressBar.frame = NSRect(x: 1080, y: 8, width: 150, height: 12)
        progressBar.isHidden = true
        bar.addSubview(progressBar)
        root.addSubview(bar)

        layoutPanes()
        model.onChange = { [weak self] in self?.refresh() }
        refresh()
        if Testkit.flag("CHARTCAL_DEBUG") {
            FileHandle.standardError.write("root=\(view.bounds) preview=\(preview.frame) left=\(leftPane.frame) right=\(rightPane.frame) window=\(view.window?.frame ?? .zero)\n".data(using: .utf8)!)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutPanes()
    }

    func layoutPanes() {
        let b = view.bounds
        let statusH: CGFloat = 28
        let leftW: CGFloat = 260
        let rightW = min(340, max(250, b.width * 0.24))
        let bodyH = max(0, b.height - statusH)
        leftPane.frame = NSRect(x: 0, y: statusH, width: leftW, height: bodyH)
        rightPane.frame = NSRect(x: b.width - rightW, y: statusH, width: rightW, height: bodyH)
        preview.frame = NSRect(x: leftW, y: statusH, width: max(0, b.width - leftW - rightW), height: bodyH)
        statusBar.frame = NSRect(x: 0, y: 0, width: b.width, height: statusH)
        scroll.frame = NSRect(x: 0, y: 40, width: leftW, height: max(0, bodyH - 40))
        if let divider = leftPane.subviews.last {
            divider.frame = NSRect(x: 0, y: 0, width: leftW, height: 1)
        }
        statusLabel.frame = NSRect(x: 10, y: 6, width: max(0, b.width - 100), height: 16)
        progressBar.frame = NSRect(x: b.width - 190, y: 8, width: 150, height: 12)
        spinner.frame = NSRect(x: b.width - 28, y: 5, width: 16, height: 16)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(preview)
    }

    // MARK: left column

    private func buildTable(in container: NSView) {
        table.headerView = nil
        table.rowHeight = 54
        table.allowsMultipleSelection = false
        table.style = .inset
        table.addTableColumn(NSTableColumn(identifier: .init("main")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.registerForDraggedTypes([.fileURL])

        let menu = NSMenu()
        for (title, sel) in [("重新检测", #selector(reanalyzeItem(_:))), ("手动标注", #selector(manualItem(_:))), ("移除照片", #selector(removeItem(_:)))] {
            let mi = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            mi.target = self
            menu.addItem(mi)
        }
        table.menu = menu
        table.menu?.delegate = self

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.frame = NSRect(x: 0, y: 40, width: 270, height: 752)
        container.addSubview(scroll)

        importButton.title = "导入照片…"
        importButton.bezelStyle = .rounded
        importButton.target = self
        importButton.action = #selector(importClicked)
        importButton.frame = NSRect(x: 8, y: 6, width: 120, height: 28)
        container.addSubview(importButton)

        removeButton.title = "移除"
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        removeButton.frame = NSRect(x: 134, y: 6, width: 84, height: 28)
        container.addSubview(removeButton)

        let divider = hline()
        divider.frame = NSRect(x: 0, y: 0, width: 270, height: 1)
        divider.autoresizingMask = [.width, .maxYMargin]
        container.addSubview(divider)
    }

    // MARK: right column

    private func buildInspector(in container: NSView) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
        divider.frame = NSRect(x: 0, y: 0, width: 1, height: 792)
        divider.autoresizingMask = [.height]
        container.addSubview(divider)

        buildRenderSection(stack)
        buildOutputSection(stack)
        buildPhotoSection(stack)
        buildLibrarySection(stack)
    }

    // MARK: inspector sections（新增控件只改对应分区，状态统一走 updateControlStates）

    private func buildRenderSection(_ stack: NSStackView) {
        stack.addArrangedSubview(label("渲染模式", size: 11, weight: .semibold))
        modeControl.selectedSegment = 0
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        stack.addArrangedSubview(modeControl)
        modeHint.translatesAutoresizingMaskIntoConstraints = false
        modeHint.widthAnchor.constraint(equalToConstant: 250).isActive = true
        stack.addArrangedSubview(modeHint)
        stack.setCustomSpacing(16, after: modeHint)
    }

    private func buildOutputSection(_ stack: NSStackView) {
        stack.addArrangedSubview(label("校正来源", size: 11, weight: .semibold))
        profilePopup.target = self
        profilePopup.action = #selector(profileChanged)
        profilePopup.translatesAutoresizingMaskIntoConstraints = false
        profilePopup.widthAnchor.constraint(equalToConstant: 250).isActive = true
        stack.addArrangedSubview(profilePopup)

        stack.setCustomSpacing(16, after: profilePopup)
        stack.addArrangedSubview(label("输出", size: 11, weight: .semibold))
        outputButton.title = "选择输出文件夹…"
        outputButton.bezelStyle = .inline
        outputButton.alignment = .left
        outputButton.target = self
        outputButton.action = #selector(chooseOutput)
        outputButton.translatesAutoresizingMaskIntoConstraints = false
        outputButton.widthAnchor.constraint(equalToConstant: 250).isActive = true
        outputButton.lineBreakMode = .byTruncatingMiddle
        stack.addArrangedSubview(outputButton)

        outputPathLabel.font = .systemFont(ofSize: 10)
        outputPathLabel.textColor = .secondaryLabelColor
        outputPathLabel.lineBreakMode = .byTruncatingMiddle
        outputPathLabel.translatesAutoresizingMaskIntoConstraints = false
        outputPathLabel.widthAnchor.constraint(equalToConstant: 250).isActive = true
        stack.addArrangedSubview(outputPathLabel)

        let actionRow = NSStackView()
        actionRow.orientation = .horizontal
        actionRow.spacing = 8
        actionRow.distribution = .fillEqually
        correctButton.title = "校正全部"
        correctButton.bezelStyle = .rounded
        correctButton.keyEquivalent = "r"
        correctButton.keyEquivalentModifierMask = [.command]
        correctButton.target = self
        correctButton.action = #selector(correctClicked)
        exportButton.title = "导出全部"
        exportButton.bezelStyle = .rounded
        exportButton.keyEquivalent = "e"
        exportButton.keyEquivalentModifierMask = [.command]
        exportButton.target = self
        exportButton.action = #selector(exportClicked)
        for b in [correctButton, exportButton] {
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 121).isActive = true
            actionRow.addArrangedSubview(b)
        }
        stack.addArrangedSubview(actionRow)
        stack.setCustomSpacing(18, after: actionRow)
    }

    private func buildPhotoSection(_ stack: NSStackView) {
        stack.addArrangedSubview(hline())
        stack.setCustomSpacing(12, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(label("当前照片", size: 11, weight: .semibold))
        photoName.translatesAutoresizingMaskIntoConstraints = false
        photoName.widthAnchor.constraint(equalToConstant: 250).isActive = true
        stack.addArrangedSubview(photoName)
        photoEngine.font = .systemFont(ofSize: 10)
        photoEngine.textColor = .secondaryLabelColor
        photoEngine.translatesAutoresizingMaskIntoConstraints = false
        photoEngine.widthAnchor.constraint(equalToConstant: 250).isActive = true
        stack.addArrangedSubview(photoEngine)
        photoInfo.translatesAutoresizingMaskIntoConstraints = false
        photoInfo.widthAnchor.constraint(equalToConstant: 250).isActive = true
        stack.addArrangedSubview(photoInfo)

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        redoButton.title = "重新检测"; redoButton.target = self; redoButton.action = #selector(redoClicked)
        manualButton.title = "手动标注"; manualButton.target = self; manualButton.action = #selector(manualClicked)
        saveButton.title = "存为配置"; saveButton.target = self; saveButton.action = #selector(saveClicked)
        for b in [redoButton, manualButton, saveButton] {
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = .systemFont(ofSize: 11)
            row.addArrangedSubview(b)
        }
        stack.addArrangedSubview(row)
        stack.setCustomSpacing(18, after: row)
    }

    private func buildLibrarySection(_ stack: NSStackView) {
        stack.addArrangedSubview(label("配置库（套用到全部照片）", size: 11, weight: .semibold))
        libraryPopup.target = self
        libraryPopup.action = #selector(libraryPicked)
        let libRow = NSStackView()
        libRow.orientation = .horizontal
        libRow.spacing = 6
        libraryPopup.translatesAutoresizingMaskIntoConstraints = false
        libraryPopup.widthAnchor.constraint(equalToConstant: 196).isActive = true
        libraryDeleteButton.title = "删除"
        libraryDeleteButton.bezelStyle = .rounded
        libraryDeleteButton.controlSize = .small
        libraryDeleteButton.font = .systemFont(ofSize: 11)
        libraryDeleteButton.target = self
        libraryDeleteButton.action = #selector(libraryDeleteClicked)
        libraryDeleteButton.translatesAutoresizingMaskIntoConstraints = false
        libraryDeleteButton.widthAnchor.constraint(equalToConstant: 48).isActive = true
        libRow.addArrangedSubview(libraryPopup)
        libRow.addArrangedSubview(libraryDeleteButton)
        stack.addArrangedSubview(libRow)
    }

    // MARK: refresh

    func refresh() {
        // NSTableView must not be reloaded from inside its own selection notification,
        // so re-entrant refreshes are coalesced and run on the next runloop pass.
        if isRefreshing {
            needsAnotherRefresh = true
            return
        }
        isRefreshing = true
        defer {
            isRefreshing = false
            if needsAnotherRefresh {
                needsAnotherRefresh = false
                DispatchQueue.main.async { [weak self] in self?.refresh() }
            }
        }
        table.reloadData()
        if let sel = model.selection, let row = model.items.firstIndex(where: { $0.id == sel }) {
            if table.selectedRow != row { table.selectRowIndexes([row], byExtendingSelection: false) }
        }
        preview.item = model.selectedItem
        preview.refresh()
        preview.needsDisplay = true

        statusLabel.stringValue = model.status
        if model.busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        progressBar.isHidden = !(model.busy && model.progress > 0)
        progressBar.doubleValue = model.progress

        updateControlStates()

        rebuildProfileMenu()
        rebuildLibraryMenu()

        if let item = model.selectedItem {
            photoName.stringValue = item.name
            photoEngine.stringValue = item.engine.isEmpty ? "解码：非 RAW 路径" : "解码：\(item.engine)"
            if let p = model.profile(for: item) {
                let worst = p.dE.enumerated().sorted { $0.element > $1.element }.prefix(3)
                    .map { "\(CHART_PATCHES[$0.offset].name) \(String(format: "%.1f", $0.element))" }
                    .joined(separator: "、")
                photoInfo.stringValue = String(format: "平均 ΔE2000 %.2f · 最大 %.2f · 曝光系数 %.2f\n误差最大：%@",
                                               p.meanDE, p.maxDE, p.k, worst)
            } else {
                photoInfo.stringValue = item.state == .failed
                    ? "（\(item.statusText)）\n请点「手动标注」后在图中依次点击色卡四个角。"
                    : "（处理中…）"
            }
            manualButton.isEnabled = !item.manualMode
            saveButton.isEnabled = item.profile != nil
            redoButton.isEnabled = !model.busy
        } else {
            photoName.stringValue = "—"
            photoEngine.stringValue = ""
            photoInfo.stringValue = "导入照片后自动检测色卡。"
            manualButton.isEnabled = false
            saveButton.isEnabled = false
        }
    }

    /// 所有控件的可用状态与标题集中在这里，refresh() 只调一次
    private func updateControlStates() {
        modeControl.selectedSegment = model.mode == .photo ? 0 : 1
        modeHint.stringValue = model.mode == .photo
            ? "套用 Apple RAW 的色调曲线，观感自然，适合作为成片。"
            : "关闭色调映射，按色度学还原，色卡 ΔE 最低，适合测色与图表。"
        outputButton.title = "选择输出文件夹…"
        outputPathLabel.stringValue = model.outputDir.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        outputPathLabel.toolTip = model.outputDir.path

        let ready = model.items.filter { model.profile(for: $0) != nil }.count
        correctButton.isEnabled = !model.busy && ready > 0
        correctButton.title = ready > 0 ? "校正全部（\(ready)）" : "校正全部"
        let done = model.items.filter { model.isCorrected($0) }.count
        exportButton.isEnabled = !model.busy && done > 0
        exportButton.title = done > 0 ? "导出全部（\(done)）" : "导出全部"
        removeButton.isEnabled = model.selectedItem != nil
        libraryDeleteButton.isEnabled = !model.busy && !model.library.isEmpty
    }

    private func rebuildProfileMenu() {
        var entries: [(String, String?)] = [("每张照片各自的色卡", nil)]
        for p in model.library { entries.append(("配置库：" + p.name, p.id)) }
        for it in model.items {
            if let p = it.profile, model.library.allSatisfy({ $0.id != p.id }) {
                entries.append(("用「\(it.name)」的配置", p.id))
            }
        }
        let sig = entries.map { "\($0.0)#\($0.1 ?? "")" }.joined(separator: "|")
        guard sig != menuSignature || profilePopup.numberOfItems == 0 else { return }
        menuSignature = sig
        profilePopup.removeAllItems()
        for (i, e) in entries.enumerated() {
            if i == 1 && model.library.count > 0 || (i == 1 + model.library.count && entries.count > 1 + model.library.count) {
                profilePopup.menu?.addItem(.separator())
            }
            let mi = NSMenuItem(title: e.0, action: nil, keyEquivalent: "")
            mi.tag = i
            profilePopup.menu?.addItem(mi)
        }
        let idx = entries.firstIndex { $0.1 == model.sharedProfileID } ?? 0
        profilePopup.selectItem(at: idx)
    }

    private func rebuildLibraryMenu() {
        libraryPopup.removeAllItems()
        if model.library.isEmpty {
            libraryPopup.addItem(withTitle: "（空）")
            libraryPopup.isEnabled = false
            return
        }
        libraryPopup.isEnabled = true
        libraryPopup.addItem(withTitle: "选择配置…")
        for p in model.library { libraryPopup.addItem(withTitle: String(format: "%@ · ΔE %.1f", p.name, p.meanDE)) }
    }

    // MARK: actions

    @objc private func importClicked() { model.importPanel() }
    @objc private func correctClicked() { model.correctAll() }
    @objc private func exportClicked() { model.exportAll() }

    @objc private func removeClicked() {
        guard let it = model.selectedItem else { return }
        model.remove(it)
        preview.item = model.selectedItem
        preview.needsDisplay = true
        preview.refresh()
    }

    @objc private func removeItem(_ sender: NSMenuItem) {
        let row = sender.tag
        guard row >= 0, row < model.items.count else { return }
        model.remove(model.items[row])
    }

    @objc private func manualItem(_ sender: NSMenuItem) {
        let row = sender.tag
        guard row >= 0, row < model.items.count else { return }
        model.beginManual(model.items[row])
    }

    @objc private func reanalyzeItem(_ sender: NSMenuItem) {
        let row = sender.tag
        guard row >= 0, row < model.items.count else { return }
        model.reanalyze(model.items[row])
    }

    @objc private func libraryDeleteClicked() {
        guard !model.library.isEmpty else { return }
        let idx = max(0, libraryPopup.indexOfSelectedItem - 1)
        guard idx < model.library.count else { return }
        let p = model.library[idx]
        let alert = NSAlert()
        alert.messageText = "删除配置「\(p.name)」？"
        alert.informativeText = "删除后无法恢复；已经用它导出的照片不受影响。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { model.deleteProfile(p.id) }
    }
    @objc private func chooseOutput() { model.chooseOutputFolder() }

    @objc private func modeChanged() {
        model.mode = modeControl.selectedSegment == 0 ? .photo : .colorimetric
    }

    @objc private func profileChanged() {
        let idx = profilePopup.indexOfSelectedItem
        var entries: [String?] = [nil]
        entries += model.library.map { $0.id }
        for it in model.items where it.profile != nil && model.library.allSatisfy({ $0.id != it.profile!.id }) {
            entries.append(it.profile!.id)
        }
        guard idx >= 0, idx < entries.count else { return }
        model.setSharedProfile(entries[idx])
    }

    @objc private func libraryPicked() {
        let i = libraryPopup.indexOfSelectedItem
        guard i >= 1, i - 1 < model.library.count else { return }
        model.setSharedProfile(model.library[i - 1].id)
        libraryPopup.selectItem(at: 0)
    }

    @objc private func redoClicked() { if let it = model.selectedItem { model.reanalyze(it) } }
    @objc private func manualClicked() { if let it = model.selectedItem { model.beginManual(it) } }
    @objc private func saveClicked() { if let it = model.selectedItem { model.saveProfileToLibrary(it) } }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = table.clickedRow
        guard row >= 0, row < model.items.count else { return }
        let it = model.items[row]
        if it.state == .failed { model.beginManual(it) }
    }
}

// MARK: - table

extension MainViewController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        guard menu === table.menu else { return }
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        for item in menu.items { item.tag = row }
    }
}

extension MainViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { model.items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let cell: NSTableCellView
        if let v = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
            cell = v
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let thumb = NSImageView()
            thumb.imageScaling = .scaleProportionallyUpOrDown
            thumb.wantsLayer = true
            thumb.layer?.cornerRadius = 4
            thumb.layer?.masksToBounds = true
            thumb.layer?.backgroundColor = NSColor(white: 0.5, alpha: 0.2).cgColor
            thumb.frame = NSRect(x: 6, y: 12, width: 52, height: 39)
            thumb.autoresizingMask = [.maxXMargin]
            thumb.tag = 101
            cell.addSubview(thumb)
            cell.imageView = thumb

            let name = NSTextField(labelWithString: "")
            name.font = .systemFont(ofSize: 11, weight: .medium)
            name.lineBreakMode = .byTruncatingMiddle
            name.frame = NSRect(x: 66, y: 30, width: 190, height: 15)
            name.autoresizingMask = [.width]
            name.tag = 102
            cell.addSubview(name)
            cell.textField = name

            let sub = NSTextField(labelWithString: "")
            sub.font = .systemFont(ofSize: 10)
            sub.textColor = .secondaryLabelColor
            sub.lineBreakMode = .byTruncatingTail
            sub.frame = NSRect(x: 66, y: 12, width: 190, height: 14)
            sub.autoresizingMask = [.width]
            sub.tag = 103
            cell.addSubview(sub)
        }
        let item = model.items[row]
        (cell.viewWithTag(101) as? NSImageView)?.image = item.thumbnail
        (cell.viewWithTag(102) as? NSTextField)?.stringValue = item.name
        let sub = cell.viewWithTag(103) as? NSTextField
        sub?.stringValue = item.statusText
        switch item.state {
        case .ready: sub?.textColor = .secondaryLabelColor
        case .failed: sub?.textColor = .systemOrange
        case .working: sub?.textColor = .systemBlue
        case .external: sub?.textColor = .systemBlue
        default: sub?.textColor = .tertiaryLabelColor
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < model.items.count else { return }
        model.selection = model.items[row].id
        preview.item = model.items[row]
        preview.needsDisplay = true
        preview.refresh()
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        model.add(urls: urls)
        return !urls.isEmpty
    }
}
