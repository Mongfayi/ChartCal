import Foundation
import CoreGraphics
import ImageIO

private func failureText(_ f: AnalysisFailure?) -> String {
    switch f {
    case .noCard, .none: return "未找到色卡"
    case .unreliable(let d): return String(format: "检测结果不可靠（ΔE %.1f）", d)
    case .noProfile: return "无法生成校正配置"
    }
}

func cliMain() -> Int32 {
    var args = CommandLine.arguments.dropFirst()
    var outDir: String? = nil
    var mode: OutputMode = .colorimetric
    var files: [String] = []
    var doRender = false
    var corners: [CGPoint]? = nil
    while let a = args.first {
        args = args.dropFirst()
        switch a {
        case "--out": outDir = args.first; args = args.dropFirst(); doRender = true
        case "--headless", "--selftest": break
        case "--corners":
            if let spec = args.first {
                let pts = spec.split(separator: ";").compactMap { pair -> CGPoint? in
                    let xy = pair.split(separator: ",").compactMap { Double($0) }
                    guard xy.count == 2 else { return nil }
                    return CGPoint(x: xy[0], y: xy[1])
                }
                if pts.count == 4 { corners = pts }
            }
            args = args.dropFirst()
        case "--debug": DEBUG_DETECT = true
        case "--photo": mode = .photo
        case "--colorimetric": mode = .colorimetric
        case "-h", "--help":
            print("""
            用法: ChartCal --headless 照片... [选项]
              --out DIR              把校正结果写到 DIR（不指定则只打印检测结果）
              --photo | --colorimetric  导出模式（默认 colorimetric）
              --corners "x,y;x,y;x,y;x,y"  手动给四角（归一化 0-1，任意顺序）
              --debug                打印检测过程
              -h, --help             显示本帮助
            """)
            return 0
        default: files.append(a)
        }
    }
    guard !files.isEmpty else { print("no input"); return 1 }
    for f in files {
        let url = URL(fileURLWithPath: f)
        do {
            let a = try Analyzer.analyze(url: url, corners: corners)
            guard let det = a.detection, let prof = a.profile else {
                print("[\(url.lastPathComponent)] 失败: \(failureText(a.failure))  (\(String(format: "%.2f", a.elapsed))s)")
                continue
            }
            let c = det.transform.cardCorners()
            print("[\(url.lastPathComponent)] \(a.width)x\(a.height) 自动检测=\(det.autodetected) "
                  + "dE00 均值 \(String(format: "%.2f", prof.meanDE)) 最大 \(String(format: "%.2f", prof.maxDE)) "
                  + "scatter \(String(format: "%.4f", det.scatter)) k=\(String(format: "%.3f", prof.k)) "
                  + String(format: "%.2f", a.elapsed) + "s")
            print("    corners: " + c.map { String(format: "(%.0f,%.0f)", $0.x, $0.y) }.joined(separator: " "))
            let worst = prof.dE.enumerated().sorted { $0.element > $1.element }.prefix(4)
            print("    worst: " + worst.map { String(format: "%@ %.1f", CHART_PATCHES[$0.offset].name, $0.element) }.joined(separator: ", "))
            if doRender, let dir = outDir {
                let dst = URL(fileURLWithPath: dir).appendingPathComponent(
                    url.deletingPathExtension().lastPathComponent + "_" + (mode == .photo ? "photo" : "colorimetric") + ".jpg")
                let cg = try renderCorrected(url: url, profile: prof, mode: mode)
                try writeImage(cg, to: dst, quality: 0.95)
                print("    wrote \(dst.lastPathComponent) \(cg.width)x\(cg.height)")
            }
        } catch {
            print("[\(url.lastPathComponent)] error: \(error.localizedDescription)")
        }
    }
    return 0
}
