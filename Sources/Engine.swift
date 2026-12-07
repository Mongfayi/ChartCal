import Foundation
import CoreGraphics

/// 一次分析的结果：检测 + 配置 + 图像尺寸。
/// 这是 CLI 与 GUI 共用的唯一分析路径（避免第二套实现悄悄漂移）。
struct Analysis {
    var url: URL
    var width: Int = 0          // size of the analysed image (may be downscaled)
    var height: Int = 0
    var detection: Detection?
    var profile: CCMProfile?
    var failure: AnalysisFailure?
    var elapsed: Double = 0
}

enum AnalysisFailure {
    case noCard
    case unreliable(meanDE: Double)
    case noProfile
}

enum Analyzer {
    /// - Parameter corners: 归一化(0…1)的色卡四角，按 TL→TR→BR→BL；nil 表示自动寻卡。
    static func analyze(url: URL, corners: [CGPoint]? = nil, maxDim: Int = 2000) throws -> Analysis {
        let t0 = Date()
        var a = Analysis(url: url)
        let img = try decodeLinear(url: url, maxDim: maxDim)
        a.width = img.width
        a.height = img.height

        let det: Detection?
        if let c = corners, c.count == 4 {
            let scaled = c.map { CGPoint(x: $0.x * Double(img.width), y: $0.y * Double(img.height)) }
            det = manualDetection(img, corners: scaled)
        } else {
            det = detectCard(img)
        }
        guard let d = det else {
            a.failure = .noCard
            a.elapsed = Date().timeIntervalSince(t0)
            return a
        }
        if d.meanDE > 25 {
            a.failure = .unreliable(meanDE: d.meanDE)
            a.elapsed = Date().timeIntervalSince(t0)
            return a
        }
        // 同一次解码里完成采样与配置拟合，不重复解码
        let (vals, scatter) = measurePatches(img, transform: d.transform, n: 9)
        guard var prof = makeProfile(measured: vals,
                                     name: url.deletingPathExtension().lastPathComponent,
                                     source: url.path) else {
            a.failure = .noProfile
            a.elapsed = Date().timeIntervalSince(t0)
            return a
        }
        prof.createdAt = Date()
        a.detection = Detection(transform: d.transform, meanDE: d.meanDE, scatter: scatter,
                                autodetected: d.autodetected, imageSize: d.imageSize)
        a.profile = prof
        a.elapsed = Date().timeIntervalSince(t0)
        return a
    }
}
