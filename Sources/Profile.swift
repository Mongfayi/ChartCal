import Foundation

// MARK: - profile

struct CCMProfile: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String = ""
    var createdAt: Date = Date()
    var sourcePath: String?
    /// 3x3 colour matrix, row major (9 values)
    var A: [Double] = []
    /// additive bias (3 values), applied after A
    var b: [Double] = [0, 0, 0]
    var dE: [Double] = []
    var meanDE: Double = 0
    var maxDE: Double = 0
    /// 24 measured patch values in linear light (72 values)
    var measured: [Double] = []
    /// exposure scale used by the "photo" rendering mode
    var k: Double = 1
    var chart: String = "ColorChecker Classic"

    var A3: [Double] { A.count == 9 ? A : [1, 0, 0, 0, 1, 0, 0, 0, 1] }

    func applyingMatrix(scale s: Double) -> ([Double], [Double]) {
        (A3.map { $0 * s }, b.map { $0 * s })
    }

    /// apply the (unscaled) matrix to a linear RGB value
    func apply(_ c: RGBD, scale s: Double = 1) -> RGBD {
        let A = A3
        return RGBD((A[0] * c.r + A[1] * c.g + A[2] * c.b + b[0]) * s,
                    (A[3] * c.r + A[4] * c.g + A[5] * c.b + b[1]) * s,
                    (A[6] * c.r + A[7] * c.g + A[8] * c.b + b[2]) * s)
    }
}

struct FitResult {
    var A: [Double]        // 3x3 row major
    var b: [Double]        // 3
    var dE: [Double]
    var meanDE: Double
    var maxDE: Double
}

/// Least squares 3x4 fit (per output channel), then per-channel white normalisation.
func fitCCM(measured: [RGBD], refs: [RGBD], normaliseWhite: Bool = true) -> FitResult? {
    guard measured.count == refs.count, measured.count >= 8 else { return nil }
    let X = measured.map { [$0.r, $0.g, $0.b, 1.0] }
    var coef = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 3)
    for ch in 0..<3 {
        let y = refs.map { $0.arr[ch] }
        guard let c = leastSquares(X, y) else { return nil }
        coef[ch] = c
    }
    func predict(_ c: RGBD) -> RGBD {
        RGBD(coef[0][0] * c.r + coef[0][1] * c.g + coef[0][2] * c.b + coef[0][3],
             coef[1][0] * c.r + coef[1][1] * c.g + coef[1][2] * c.b + coef[1][3],
             coef[2][0] * c.r + coef[2][1] * c.g + coef[2][2] * c.b + coef[2][3])
    }
    if normaliseWhite {
        let white = refs[0]
        let pred = predict(measured[0])
        for ch in 0..<3 {
            let want = Swift.max(1e-5, white.arr[ch])
            let have = Swift.max(1e-6, pred.arr[ch])
            let s = want / have
            for k in 0..<4 { coef[ch][k] *= s }
        }
    }
    var dEs: [Double] = []
    dEs.reserveCapacity(measured.count)
    for i in 0..<measured.count {
        let p = predict(measured[i])
        dEs.append(deltaE00(labFromLinear(p), CHART_REFLAB[i]))
    }
    let mean = dEs.reduce(0, +) / Double(dEs.count)
    return FitResult(A: [coef[0][0], coef[0][1], coef[0][2],
                         coef[1][0], coef[1][1], coef[1][2],
                         coef[2][0], coef[2][1], coef[2][2]],
                     b: [coef[0][3], coef[1][3], coef[2][3]],
                     dE: dEs, meanDE: mean, maxDE: dEs.max() ?? 0)
}

func makeProfile(measured: [RGBD], name: String, source: String?) -> CCMProfile? {
    guard let fit = fitCCM(measured: measured, refs: CHART_REFLINEAR) else { return nil }
    var p = CCMProfile()
    p.name = name
    p.sourcePath = source
    p.A = fit.A
    p.b = fit.b
    p.dE = fit.dE
    p.meanDE = fit.meanDE
    p.maxDE = fit.maxDE
    p.measured = measured.flatMap { $0.arr }
    p.k = Swift.max(1e-3, measured[0].luma / REF_WHITE_LINEAR)
    return p
}

// MARK: - persistence

enum ProfileStore {
    static var primaryDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("ChartCal/Profiles", isDirectory: true)
    }

    static var fallbackDirectory: URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ChartCal-profiles", isDirectory: true)
    }

    static func defaultDirectory() -> URL {
        try? FileManager.default.createDirectory(at: primaryDirectory, withIntermediateDirectories: true)
        return FileManager.default.isWritableFile(atPath: primaryDirectory.path) ? primaryDirectory : fallbackDirectory
    }

    /// 写入配置：先写 Application Support，不可写时退到临时目录
    @discardableResult
    static func write(_ p: CCMProfile) throws -> URL {
        let fm = FileManager.default
        var lastError: Error?
        for dir in [primaryDirectory, fallbackDirectory] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(p.id).json")
            do {
                try save(p, to: url)
                return url
            } catch {
                lastError = error
            }
        }
        throw lastError ?? ChartError.message("无法保存配置")
    }

    static func save(_ p: CCMProfile, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(p).write(to: url)
    }

    static func load(_ url: URL) throws -> CCMProfile {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(CCMProfile.self, from: Data(contentsOf: url))
    }

    /// 可写目录 + 只读回退目录（沙箱里 Application Support 可能不可写）
    static func searchDirectories() -> [URL] {
        let fm = FileManager.default
        let primary = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ChartCal/Profiles", isDirectory: true)
        let fallback = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ChartCal-profiles", isDirectory: true)
        return [primary, fallback].filter { fm.fileExists(atPath: $0.path) }
    }

    static func all() -> [CCMProfile] {
        var seen = Set<String>()
        var out: [CCMProfile] = []
        for dir in searchDirectories() {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for f in files.filter({ $0.pathExtension == "json" }) {
                if let p = try? load(f), !seen.contains(p.id) {
                    seen.insert(p.id)
                    out.append(p)
                }
            }
        }
        return out.sorted { $0.createdAt > $1.createdAt }
    }

    static func delete(_ p: CCMProfile) {
        for dir in searchDirectories() {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for f in files where f.lastPathComponent.contains(p.id) { try? FileManager.default.removeItem(at: f) }
            }
        }
    }
}
