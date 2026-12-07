import AppKit

// CLI entry points (unchanged behaviour):  ChartCal --selftest | --headless ...
let launchArgs = CommandLine.arguments
if launchArgs.contains("--selftest") || launchArgs.contains("--headless") {
    exit(cliMain())
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var controller: MainViewController!
    let model = AppModel()
    var shotPath: String?
    var shotTries = 0

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.clearRenderCache()      // 退出时清掉渲染缓存，不在磁盘上留垃圾
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        CIPipeline.warmUp()          // 主线程先建好 CIContext
        buildMenu()

        controller = MainViewController(model: model)

        // 优先放在内建显示屏上（外接显示器在部分配置下会有合成/色彩问题）
        let builtin = NSScreen.screens.first { $0.localizedName.contains("Built-in") || $0.localizedName.contains("内建") }
        let screen = (builtin ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let w = min(1320, screen.width - 40)
        let h = min(860, screen.height - 40)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "ChartCal — RAW 9 色卡校正"
        window.minSize = NSSize(width: 880, height: 560)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: w, height: h))
        window.setFrameOrigin(NSPoint(x: screen.midX - w / 2, y: screen.midY - h / 2))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        FileHandle.standardError.write("BUILD=b7\n".data(using: .utf8)!)
        FileHandle.standardError.write("WINDOW_ID=\(window.windowNumber) SIZE=\(window.frame.size)\n".data(using: .utf8)!)
        if Testkit.flag("CHARTCAL_DEBUG") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let v = self?.window.contentView else { return }
                var out = "content=\(v.bounds) subviews=\(v.subviews.count)\n"
                for sv in v.subviews {
                    out += "  \(type(of: sv)) bounds=\(sv.bounds) frame=\(sv.frame) hidden=\(sv.isHidden) alpha=\(sv.alphaValue) sub=\(sv.subviews.count) layer=\(sv.layer != nil)\n"
                }
                FileHandle.standardError.write(out.data(using: .utf8)!)
            }
        }

        if let i = launchArgs.firstIndex(of: "--screenshot"), i + 1 < launchArgs.count {
            shotPath = launchArgs[i + 1]
            scheduleShot()
        }

        let skip = Set(["--screenshot", shotPath ?? ""])
        var files: [String] = []
        var it = launchArgs.dropFirst().makeIterator()
        while let a = it.next() {
            if a == "--screenshot" { _ = it.next(); continue }
            if a.hasPrefix("-") { continue }
            if skip.contains(a) { continue }
            files.append(a)
        }
        if let m = Testkit.string("CHARTCAL_MODE"),
           let mode = OutputMode(rawValue: m) { model.mode = mode }
        if !files.isEmpty { model.add(urls: files.map { URL(fileURLWithPath: $0) }) }

        // 测试钩子：模拟“手动标注”四个角（归一化坐标，分号分隔）
        if let spec = Testkit.string("CHARTCAL_MANUAL") {
            let pts = spec.split(separator: ";").compactMap { pair -> CGPoint? in
                let xy = pair.split(separator: ",").compactMap { Double($0) }
                guard xy.count == 2 else { return nil }
                return CGPoint(x: xy[0], y: xy[1])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let item = self.model.items.first(where: { $0.state != .working }) else { return }
                self.model.beginManual(item)
                for p in pts { self.model.addManualPoint(item, p) }
            }
        }

        // 测试钩子：等全部分析完成后自动批量导出一次（等效于点“全部校正并导出”）
        // 测试钩子：30 秒后打印每张的检测状态并退出（用于批量化自检）
        if Testkit.flag("CHARTCAL_PROBE") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                let line = self.model.items.map { "\($0.name):\($0.statusText)" }.joined(separator: " | ")
                FileHandle.standardError.write("PROBE \(line)\n".data(using: .utf8)!)
                NSLog("PROBE %@", line)
                NSApp.terminate(nil)
            }
        }

        // 测试钩子：把第一张的配置存进配置库并套用到全部照片
        if Testkit.flag("CHARTCAL_SHARED") {
            var done = false
            Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] t in
                guard let self, !done else { t.invalidate(); return }
                guard let first = self.model.items.first(where: { $0.profile != nil }) else { return }
                done = true
                t.invalidate()
                self.model.saveProfileToLibrary(first)
                if let p = first.profile { self.model.setSharedProfile(p.id) }
                FileHandle.standardError.write("SHARED_APPLIED \(first.name)\n".data(using: .utf8)!)
            }
        }

        // 测试钩子：无界面自检「移除照片 / 配置库存删 / 改输出目录」
        if Testkit.flag("CHARTCAL_SELFTEST") {
            var fired = false
            Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
                guard let self, !fired else { t.invalidate(); return }
                guard !self.model.busy, !self.model.items.isEmpty,
                      self.model.items.allSatisfy({ $0.profile != nil || $0.state == .failed }) else { return }
                fired = true
                t.invalidate()
                var out: [String] = []
                out.append("items_before=\(self.model.items.count)")
                if let first = self.model.items.first, let p = first.profile {
                    self.model.saveProfileToLibrary(first)
                    out.append("library_after_save=\(self.model.library.count)")
                    self.model.deleteProfile(p.id)
                    out.append("library_after_delete=\(self.model.library.count)")
                }
                if let it = self.model.items.last, self.model.items.count > 1 {
                    self.model.remove(it)
                    out.append("items_after_remove=\(self.model.items.count) sel_ok=\(self.model.selection != nil)")
                }
                let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chartcal-out-test")
                self.model.outputDir = dir
                out.append("outputDir=\(self.model.outputDir.lastPathComponent)")
                FileHandle.standardError.write("SELFTEST \(out.joined(separator: " "))\n".data(using: .utf8)!)
                NSApp.terminate(nil)
            }
        }

        if let dir = Testkit.string("CHARTCAL_AUTOEXPORT") {
            model.outputDir = URL(fileURLWithPath: dir)
            var fired = false
            Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
                guard let self, !fired else { timer.invalidate(); return }
                let items = self.model.items
                guard !items.isEmpty, !self.model.busy,
                      items.allSatisfy({ $0.state == .ready || $0.state == .failed }) else { return }
                fired = true
                timer.invalidate()
                self.model.correctAll()
                // 等校正结束后再导出，导出结束后打印结果
                var phase = 0
                Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] t in
                    guard let self else { t.invalidate(); return }
                    guard !self.model.busy else { return }
                    switch phase {
                    case 0:
                        phase = 1
                        let done = self.model.items.filter { self.model.isCorrected($0) }.count
                        FileHandle.standardError.write("CORRECT_DONE corrected=\(done)\n".data(using: .utf8)!)
                        self.model.exportAll()
                    default:
                        t.invalidate()
                        FileHandle.standardError.write("AUTOEXPORT_DONE exported=\(self.model.items.flatMap { $0.exported }.count) status=\(self.model.status ?? "-") items=\(self.model.items.map { "\($0.name):\($0.statusText)" }.joined(separator: " | "))\n".data(using: .utf8)!)
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }

    private func scheduleShot() {
        shotTries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, let path = self.shotPath else { return }
            let busy = self.model.busy || self.model.items.contains { $0.state == .working }
            if busy && self.shotTries < 40 { self.scheduleShot(); return }
            if let v = self.window.contentView {
                v.layoutSubtreeIfNeeded()
                if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    if let data = rep.representation(using: .png, properties: [:]) {
                        try? data.write(to: URL(fileURLWithPath: path))
                    }
                }
            }
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        model.add(urls: urls)
    }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 ChartCal",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 ChartCal", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 ChartCal", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "文件")
        let open = NSMenuItem(title: "导入照片…", action: #selector(openPhotos(_:)), keyEquivalent: "o")
        open.target = self
        fileMenu.addItem(open)
        let correct = NSMenuItem(title: "校正全部", action: #selector(correctAll(_:)), keyEquivalent: "r")
        correct.target = self
        fileMenu.addItem(correct)
        let export = NSMenuItem(title: "导出全部", action: #selector(exportAll(_:)), keyEquivalent: "e")
        export.target = self
        fileMenu.addItem(export)
        fileMenu.addItem(.separator())
        let out = NSMenuItem(title: "选择输出文件夹…", action: #selector(chooseOutput(_:)), keyEquivalent: "")
        out.target = self
        fileMenu.addItem(out)
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let photoItem = NSMenuItem()
        main.addItem(photoItem)
        let photoMenu = NSMenu(title: "照片")
        let remove = NSMenuItem(title: "移除当前照片", action: #selector(removeCurrent(_:)), keyEquivalent: "\u{8}")
        remove.keyEquivalentModifierMask = [.command]
        remove.target = self
        photoMenu.addItem(remove)
        let redo = NSMenuItem(title: "重新检测", action: #selector(reanalyzeCurrent(_:)), keyEquivalent: "")
        redo.target = self
        photoMenu.addItem(redo)
        photoItem.submenu = photoMenu

        NSApp.mainMenu = main
    }

    @objc private func openPhotos(_ sender: Any?) { model.importPanel() }
    @objc private func correctAll(_ sender: Any?) { model.correctAll() }
    @objc private func exportAll(_ sender: Any?) { model.exportAll() }

    @objc private func removeCurrent(_ sender: Any?) {
        guard let it = model.selectedItem else { return }
        model.remove(it)
    }

    @objc private func reanalyzeCurrent(_ sender: Any?) {
        guard let it = model.selectedItem else { return }
        model.reanalyze(it)
    }
    @objc private func chooseOutput(_ sender: Any?) { model.chooseOutputFolder() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
