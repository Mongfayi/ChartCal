import Foundation
import AppKit
import CoreImage

// MARK: - one photo in the batch

final class PhotoItem {
    enum State { case pending, working, ready, failed, external, manual }

    let id = UUID()
    let url: URL
    var state: State = .pending
    var detection: Detection?
    var profile: CCMProfile?
    var message = ""
    var thumbnail: NSImage?
    var preview: NSImage?
    var previewKey = ""
    var manualMode = false
    var manualPoints: [CGPoint] = []     // normalised 0..1 in the photo
    var manualCorners: [CGPoint] = []    // 交给 Analyzer 的四角（TL→TR→BR→BL，归一化）
    var exported: [URL] = []
    var imageSize = CGSize.zero
    var engine = ""                    // 解码器版本，例如 "Core Image RAW 9（9.dng，线性）"
    /// 已渲染好的全分辨率校正结果（缓存文件），导出时直接拷贝
    var correctedURL: URL?
    var correctedKey = ""

    init(url: URL) { self.url = url }

    var name: String { url.deletingPathExtension().lastPathComponent }

    var statusText: String {
        switch state {
        case .pending:   return "等待"
        case .working:   return "处理中…"
        case .failed:    return message.isEmpty ? "未找到色卡" : message
        case .ready:
            if let p = profile {
                let how = (detection?.autodetected == false) ? "手动标注" : "自动检测"
                return String(format: "%@ · ΔE %.1f", how, p.meanDE)
            }
            return "已检测"
        case .external:  return "套用统一配置"
        case .manual:    return "手动标注 · 请点击色卡四角"
        }
    }

    func reset() {
        state = .pending
        detection = nil
        profile = nil
        message = ""
        preview = nil
        previewKey = ""
        manualMode = false
        manualPoints = []
        manualCorners = []
        correctedURL = nil
        correctedKey = ""
        exported = []
    }
}

// MARK: - application model

final class AppModel {
    var onChange: (() -> Void)?

    private(set) var items: [PhotoItem] = []
    var selection: UUID? { didSet { notify() } }

    var mode: OutputMode = .photo {
        didSet { if oldValue != mode { refreshPreviews() } }
    }
    var outputDir: URL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("ChartCal", isDirectory: true) ?? URL(fileURLWithPath: NSHomeDirectory())
    var library: [CCMProfile] = []
    var sharedProfileID: String? {
        didSet { if oldValue != sharedProfileID { sharedChanged() } }
    }
    private(set) var busy = false
    private(set) var progress: Double = 0
    var status = "拖入照片开始"

    private let queue = DispatchQueue(label: "chartcal.analyze", qos: .userInitiated)
    private var pending: [UUID] = []
    private var running = false

    init() {
        library = ProfileStore.all()
        let saved = UserDefaults.standard.string(forKey: "outputDir")
        if let s = saved, !s.isEmpty { outputDir = URL(fileURLWithPath: s) }
        dbg("library \(library.count) profiles")
    }

    // MARK: notification

    private func notify() {
        if Thread.isMainThread { onChange?() }
        else { DispatchQueue.main.async { [weak self] in self?.onChange?() } }
    }

    var selectedItem: PhotoItem? {
        guard let id = selection else { return items.first }
        return items.first { $0.id == id } ?? items.first
    }

    func profile(for item: PhotoItem) -> CCMProfile? { sharedProfile ?? item.profile }

    var sharedProfile: CCMProfile? {
        guard let id = sharedProfileID else { return nil }
        if let p = library.first(where: { $0.id == id }) { return p }
        return items.compactMap { $0.profile }.first { $0.id == id }
    }

    // MARK: import

    func add(urls: [URL]) {
        let known = Set(items.map { $0.url.standardizedFileURL })
        var added: [PhotoItem] = []
        for u in urls where !known.contains(u.standardizedFileURL) {
            guard PhotoIO.isSupported(u) else { continue }
            let it = PhotoItem(url: u)
            it.thumbnail = PhotoIO.thumbnail(u, maxPixel: 96)
            it.imageSize = PhotoIO.pixelSize(u)
            it.engine = decoderLabel(for: u) ?? "Core Image（非 RAW 路径）"
            items.append(it)
            added.append(it)
        }
        guard !added.isEmpty else { return }
        if selection == nil { selection = added[0].id }
        status = "已加入 \(added.count) 张照片"
        notify()
        analyzeAll()
    }

    func importPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = PhotoIO.contentTypes
        panel.message = "选择要校正的照片（DNG / RAW / JPEG / TIFF / PNG）"
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    // MARK: analysis

    func analyzeAll() {
        pending = items.filter { $0.profile == nil || $0.state == .failed }.map { $0.id }
        if sharedProfileID != nil { sharedChanged() }
        pump()
    }

    func reanalyze(_ item: PhotoItem) {
        item.reset()
        if sharedProfileID != nil {
            item.state = .external
            loadPreview(for: item, force: true)
        } else {
            enqueue(item)
        }
        notify()
    }

    private func enqueue(_ item: PhotoItem) {
        if !pending.contains(item.id) { pending.append(item.id) }
        pump()
    }

    private func pump() {
        guard !running else { return }
        guard !pending.isEmpty else {
            if busy { busy = false; notify() }
            return
        }
        guard let item = items.first(where: { $0.id == pending[0] }) else {
            pending.removeFirst(); pump(); return
        }
        pending.removeFirst()
        running = true
        busy = true
        item.state = .working
        notify()

        let url = item.url
        let corners: [CGPoint]? = item.manualCorners.count == 4 ? item.manualCorners : nil

        queue.async { [weak self] in
            guard let self else { return }
            let result: Result<Analysis, Error>
            if Testkit.wantsForceManual && corners == nil {
                result = .failure(ChartError.noCard)
            } else {
                do { result = .success(try Analyzer.analyze(url: url, corners: corners)) }
                catch { result = .failure(error) }
            }

            DispatchQueue.main.async {
                self.finish(item, result)
                self.running = false

                self.pump()
            }
        }
    }

    private func finish(_ item: PhotoItem, _ result: Result<Analysis, Error>) {
        item.manualCorners = []
        switch result {
        case .success(let a):
            if let det = a.detection, let prof = a.profile {
                invalidateRender(item)
                item.detection = det
                item.profile = prof
                item.imageSize = CGSize(width: a.width, height: a.height)
                item.state = .ready
                item.message = ""
            } else {
                switch a.failure {
                case .noCard, .none:
                    enterManual(item)
                case .unreliable(let d):
                    item.state = .failed
                    item.message = String(format: "检测结果不可靠（ΔE %.1f），可手动标注", d)
                case .noProfile:
                    item.state = .failed
                    item.message = "色卡采样失败"
                }
            }
        case .failure(let err):
            if case ChartError.noCard = err { enterManual(item) }
            else {
                item.state = .failed
                item.message = errorText(err)
            }
        }
        loadPreview(for: item, force: true)
        updateStatusAfterAnalysis()
    }

    private func enterManual(_ item: PhotoItem) {
        item.state = .manual
        item.manualMode = true
        item.manualPoints = []
        item.message = "未找到色卡，请点击色卡四个角"
    }

    private func updateStatusAfterAnalysis() {
        let ready = items.filter { $0.state == .ready }.count
        let failed = items.filter { $0.state == .failed }.count
        if failed > 0 {
            status = "\(ready) 张已检测，\(failed) 张未找到色卡（可双击缩略图手动标注）"
        } else if ready > 0 {
            let mean = items.compactMap { $0.profile?.meanDE }
            let avg = mean.isEmpty ? 0 : mean.reduce(0, +) / Double(mean.count)
            status = String(format: "%d 张已检测 · 平均 ΔE %.2f", ready, avg)
        }
        notify()
    }

    private func errorText(_ err: Error) -> String {
        if let e = err as? ChartError {
            switch e {
            case .noCard: return "未找到色卡"
            case .decoder: return "RAW 解码失败"
            case .render: return "渲染失败"
            case .message(let m): return m
            }
        }
        return "处理失败：\(err.localizedDescription)"
    }

    // MARK: manual four corners

    func beginManual(_ item: PhotoItem) {
        item.manualMode = true
        item.manualPoints = []
        item.message = ""
        selection = item.id
        notify()
    }

    func addManualPoint(_ item: PhotoItem, _ p: CGPoint) {
        guard item.manualMode, item.manualPoints.count < 4 else { return }
        item.manualPoints.append(p)
        notify()
        if item.manualPoints.count == 4 { applyManual(item) }
    }

    func undoManualPoint(_ item: PhotoItem) {
        guard !item.manualPoints.isEmpty else { return }
        item.manualPoints.removeLast()
        notify()
    }

    private func applyManual(_ item: PhotoItem) {

        item.manualCorners = item.manualPoints
        item.manualMode = false
        item.manualPoints = []
        item.state = .working
        enqueue(item)
        notify()
    }

    // MARK: previews

    func loadPreview(for item: PhotoItem, force: Bool = false) {
        let prof = profile(for: item)
        let key = "\(mode.rawValue):\(prof?.id ?? "-")"
        if !force && item.previewKey == key && item.preview != nil { return }
        do {
            let cg = try previewImage(url: item.url, profile: prof, mode: mode, maxDim: 1500)
            item.preview = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            item.previewKey = key
            if item.imageSize == .zero { item.imageSize = CGSize(width: cg.width, height: cg.height) }
        } catch {
            item.preview = nil
            item.previewKey = key
        }
        notify()
    }

    func refreshPreviews() {
        for it in items where it.state != .working { loadPreview(for: it, force: true) }
    }

    // MARK: shared profile

    func setSharedProfile(_ id: String?) {
        sharedProfileID = id
    }

    private func sharedChanged() {
        if sharedProfileID == nil {
            analyzeAll()
            return
        }
        for it in items {
            if it.profile == nil { it.state = .external }
            it.previewKey = ""
        }
        status = "全部照片套用同一配置"
        notify()
        refreshPreviews()
    }

    func saveProfileToLibrary(_ item: PhotoItem) {
        guard let p = item.profile else { return }
        var copy = p
        copy.createdAt = Date()
        do {
            try ProfileStore.write(copy)
            status = "已保存配置「\(copy.name)」"
        } catch {
            status = "配置保存失败：\(error.localizedDescription)"
        }
        library = ProfileStore.all()
        notify()
    }

    // MARK: export

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.message = "选择校正后照片的输出文件夹"
        if panel.runModal() == .OK, let u = panel.url {
            outputDir = u
            UserDefaults.standard.set(u.path, forKey: "outputDir")
            notify()
        }
    }

    // MARK: 校正 / 导出

    static var cacheDirectory: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ChartCal/render", isDirectory: true)
        if (try? fm.createDirectory(at: base, withIntermediateDirectories: true)) != nil { return base }
        // 目录不可写时退回临时目录（例如被沙箱限制时）
        let fallback = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ChartCal-render", isDirectory: true)
        try? fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    private func cacheURL(for item: PhotoItem, mode: OutputMode) -> URL {
        try? FileManager.default.createDirectory(at: AppModel.cacheDirectory,
                                                 withIntermediateDirectories: true, attributes: nil)
        return AppModel.cacheDirectory.appendingPathComponent("\(item.id)_\(mode.key).\(mode.ext)")
    }

    private func renderKey(_ item: PhotoItem) -> String? {
        guard let p = profile(for: item) else { return nil }
        return "\(mode.key)-\(p.id)"
    }

    /// 该照片当前模式下是否已有可用的校正结果
    func isCorrected(_ item: PhotoItem) -> Bool {
        guard let key = renderKey(item), item.correctedKey == key, let u = item.correctedURL else { return false }
        return FileManager.default.fileExists(atPath: u.path)
    }

    /// 配置或检测变了：丢掉该照片的旧渲染结果
    func invalidateRender(_ item: PhotoItem) {
        if let u = item.correctedURL { try? FileManager.default.removeItem(at: u) }
        item.correctedURL = nil
        item.correctedKey = ""
    }

    /// 后台线程只做纯计算用的快照，不回写 PhotoItem
    private struct RenderJob {
        let itemID: UUID
        let name: String
        let url: URL
        let profile: CCMProfile
        let mode: OutputMode
        let key: String
        let cache: URL
        var cached: Bool
    }

    private func makeJobs(mode m: OutputMode) -> [RenderJob] {
        items.compactMap { it in
            guard let p = profile(for: it) else { return nil }
            let key = "\(m.key)-\(p.id)"
            let cache = cacheURL(for: it, mode: m)
            let cached = it.correctedKey == key && FileManager.default.fileExists(atPath: cache.path)
            return RenderJob(itemID: it.id, name: it.name, url: it.url, profile: p,
                             mode: m, key: key, cache: cache, cached: cached)
        }
    }

    private func renderJob(_ job: RenderJob) throws {
        let cg = try renderCorrected(url: job.url, profile: job.profile, mode: job.mode)
        try writeImage(cg, to: job.cache, quality: 0.95)
    }

    /// 只做校正：把全分辨率结果渲染进缓存，不写用户的输出目录
    func correctAll() {
        guard !busy else { return }
        let jobs = makeJobs(mode: mode)
        guard !jobs.isEmpty else {
            status = "还没有可用的校正配置：请先检测色卡或选择一份配置"
            notify()
            return
        }
        busy = true
        progress = 0
        status = "正在校正…"
        notify()
        queue.async { [weak self] in
            guard let self else { return }
            var done = 0
            var updates: [(UUID, String, URL)] = []
            var lastError: String?
            for (i, job) in jobs.enumerated() {
                if job.cached {
                    done += 1
                } else {
                    do {
                        try self.renderJob(job)
                        updates.append((job.itemID, job.key, job.cache))
                        done += 1
                    } catch {
                        lastError = "\(job.name)：\(error.localizedDescription)"
                    }
                }
                DispatchQueue.main.async {
                    self.progress = Double(i + 1) / Double(jobs.count)
                    self.notify()
                }
            }
            DispatchQueue.main.async {
                for (id, key, url) in updates {
                    guard let it = self.items.first(where: { $0.id == id }) else { continue }
                    it.correctedKey = key
                    it.correctedURL = url
                }
                self.busy = false
                self.progress = 0
                if done > 0 {
                    self.status = "已校正 \(done) 张（尚未写文件，点「导出全部」保存）"
                    if let e = lastError { self.status += "；\(e)" }
                } else {
                    self.status = "校正失败：\(lastError ?? "未知错误")"
                }
                self.notify()
            }
        }
    }

    /// 只做导出：把校正结果写到输出目录，缺的先渲染
    func exportAll() {
        guard !busy else { return }
        let jobs = makeJobs(mode: mode)
        guard !jobs.isEmpty else {
            status = "没有可导出的照片"
            notify()
            return
        }
        let dir = outputDir
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        busy = true
        progress = 0
        status = "正在导出…"
        notify()
        queue.async { [weak self] in
            guard let self else { return }
            var done = 0
            var written: [(UUID, URL)] = []
            var first: URL?
            var lastError: String?
            for (i, job) in jobs.enumerated() {
                do {
                    if !job.cached { try self.renderJob(job) }
                    let out = dir.appendingPathComponent("\(job.name)_\(job.mode.key).\(job.mode.ext)")
                    if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }
                    try fm.copyItem(at: job.cache, to: out)
                    written.append((job.itemID, out))
                    if first == nil { first = out }
                    done += 1
                } catch {
                    lastError = "\(job.name)：\(error.localizedDescription)"
                }
                DispatchQueue.main.async {
                    self.progress = Double(i + 1) / Double(jobs.count)
                    self.notify()
                }
            }
            DispatchQueue.main.async {
                for (id, out) in written {
                    guard let it = self.items.first(where: { $0.id == id }) else { continue }
                    if !it.exported.contains(out) { it.exported.append(out) }
                }
                self.busy = false
                self.progress = 0
                if done > 0 {
                    self.status = "已导出 \(done) 张到 \(dir.lastPathComponent)"
                    if let f = first { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                } else {
                    self.status = "导出失败：\(lastError ?? "未知错误")"
                }
                self.notify()
            }
        }
    }

    // MARK: 列表 / 配置库

    func remove(_ item: PhotoItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        if let u = item.correctedURL { try? FileManager.default.removeItem(at: u) }
        items.remove(at: idx)
        pending.removeAll { $0 == item.id }
        if selection == item.id || selection == nil {
            selection = items.first?.id
        }
        status = items.isEmpty ? "拖入照片开始" : "已移除「\(item.name)」"
        notify()
    }

    func deleteProfile(_ id: String) {
        guard let p = library.first(where: { $0.id == id }) else { return }
        ProfileStore.delete(p)
        library.removeAll { $0.id == id }
        if sharedProfileID == id {
            sharedProfileID = nil
            library = ProfileStore.all()
        }
        status = "已删除配置「\(p.name)」"
        notify()
    }

    static func clearRenderCache() {
        let dir = cacheDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }
}

enum ChartError: Error, LocalizedError {
    case noCard
    case decoder
    case render
    case message(String)

    var errorDescription: String? {
        switch self {
        case .noCard: return "没有找到色卡"
        case .decoder: return "无法解码这张照片"
        case .render: return "渲染失败"
        case .message(let m): return m
        }
    }
}
