import Foundation
import CoreGraphics

// MARK: - tiny linear algebra

func solveLinear(_ Ain: [[Double]], _ bin: [Double]) -> [Double]? {
    let n = bin.count
    var A = Ain, b = bin
    for col in 0..<n {
        var piv = col
        for r in (col + 1)..<n where abs(A[r][col]) > abs(A[piv][col]) { piv = r }
        if abs(A[piv][col]) < 1e-12 { return nil }
        if piv != col { A.swapAt(piv, col); b.swapAt(piv, col) }
        let d = A[col][col]
        for c in col..<n { A[col][c] /= d }
        b[col] /= d
        for r in 0..<n where r != col {
            let f = A[r][col]
            if f == 0 { continue }
            for c in col..<n { A[r][c] -= f * A[col][c] }
            b[r] -= f * b[col]
        }
    }
    return b
}

func leastSquares(_ X: [[Double]], _ y: [Double]) -> [Double]? {
    guard let f = X.first else { return nil }
    let n = f.count
    var xtx = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
    var xty = [Double](repeating: 0, count: n)
    for (row, yi) in zip(X, y) {
        for i in 0..<n {
            xty[i] += row[i] * yi
            for j in 0..<n { xtx[i][j] += row[i] * row[j] }
        }
    }
    return solveLinear(xtx, xty)
}

// MARK: - 3x3 projective matrix

struct Mat3 {
    var m: [[Double]]

    static var identity: Mat3 { Mat3(m: [[1, 0, 0], [0, 1, 0], [0, 0, 1]]) }

    func apply(_ p: CGPoint) -> CGPoint {
        let x = Double(p.x), y = Double(p.y)
        let w = m[2][0] * x + m[2][1] * y + m[2][2]
        let ww = abs(w) < 1e-12 ? 1e-12 : w
        return CGPoint(x: (m[0][0] * x + m[0][1] * y + m[0][2]) / ww,
                       y: (m[1][0] * x + m[1][1] * y + m[1][2]) / ww)
    }

    static func * (a: Mat3, b: Mat3) -> Mat3 {
        var r = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3)
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { r[i][j] += a.m[i][k] * b.m[k][j] } } }
        return Mat3(m: r)
    }

    var inverted: Mat3? {
        let a = m[0][0], b = m[0][1], c = m[0][2]
        let d = m[1][0], e = m[1][1], f = m[1][2]
        let g = m[2][0], h = m[2][1], i = m[2][2]
        let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        guard abs(det) > 1e-12 else { return nil }
        let id = 1.0 / det
        return Mat3(m: [[(e * i - f * h) * id, (c * h - b * i) * id, (b * f - c * e) * id],
                        [(f * g - d * i) * id, (a * i - c * g) * id, (c * d - a * f) * id],
                        [(d * h - e * g) * id, (b * g - a * h) * id, (a * e - b * d) * id]])
    }

    static func translate(_ x: Double, _ y: Double) -> Mat3 { Mat3(m: [[1, 0, x], [0, 1, y], [0, 0, 1]]) }
    static func scale(_ s: Double) -> Mat3 { Mat3(m: [[s, 0, 0], [0, s, 0], [0, 0, 1]]) }
    /// affine map used to go from normalised card coords to patch index coords
    static func affine(_ a: Double, _ bb: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) -> Mat3 {
        Mat3(m: [[a, bb, c], [d, e, f], [0, 0, 1]])
    }
}

/// least-squares homography from source points to destination points (DLT)
func homography(src: [CGPoint], dst: [CGPoint]) -> Mat3? {
    guard src.count == dst.count, src.count >= 4 else { return nil }
    var rows: [[Double]] = [], rhs: [Double] = []
    for (s, d) in zip(src, dst) {
        let x = Double(s.x), y = Double(s.y), u = Double(d.x), v = Double(d.y)
        rows.append([x, y, 1, 0, 0, 0, -x * u, -y * u]); rhs.append(u)
        rows.append([0, 0, 0, x, y, 1, -x * v, -y * v]); rhs.append(v)
    }
    guard let h = leastSquares(rows, rhs) else { return nil }
    return Mat3(m: [[h[0], h[1], h[2]], [h[3], h[4], h[5]], [h[6], h[7], 1]])
}

func quadHomography(corners: [CGPoint]) -> Mat3? {
    guard corners.count == 4 else { return nil }
    let unit = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
    return homography(src: unit, dst: corners)
}

// MARK: - card transform

/// Maps normalised card coordinates (x: 0..1 across 6 columns, y: 0..1 down 4 rows)
/// to pixel coordinates in the analysed image.
struct CardTransform {
    var H: Mat3

    func point(_ x: Double, _ y: Double) -> CGPoint { H.apply(CGPoint(x: x, y: y)) }

    func patchCenter(_ p: PatchRef) -> CGPoint {
        point((Double(p.col) + 0.5) / Double(CHART_COLS), (Double(p.row) + 0.5) / Double(CHART_ROWS))
    }

    /// inner sampling box for a patch in normalised coords (margin shrinks by ~28%)
    func patchQuad(_ p: PatchRef, margin: Double = 0.70) -> [CGPoint] {
        let cx = (Double(p.col) + 0.5) / Double(CHART_COLS)
        let cy = (Double(p.row) + 0.5) / Double(CHART_ROWS)
        let hx = 0.5 / Double(CHART_COLS) * margin
        let hy = 0.5 / Double(CHART_ROWS) * margin
        return [point(cx - hx, cy - hy), point(cx + hx, cy - hy),
                point(cx + hx, cy + hy), point(cx - hx, cy + hy)]
    }

    func patchOutline(_ p: PatchRef) -> [CGPoint] {
        let cx = (Double(p.col) + 0.5) / Double(CHART_COLS)
        let cy = (Double(p.row) + 0.5) / Double(CHART_ROWS)
        let hx = 0.5 / Double(CHART_COLS) * 0.94
        let hy = 0.5 / Double(CHART_ROWS) * 0.94
        return [point(cx - hx, cy - hy), point(cx + hx, cy - hy),
                point(cx + hx, cy + hy), point(cx - hx, cy + hy)]
    }

    func cardCorners() -> [CGPoint] {
        [point(0, 0), point(1, 0), point(1, 1), point(0, 1)]
    }

    /// axis-aligned bounding box of the whole card quad
    var boundingBox: CGRect {
        let pts = cardCorners()
        let xs = pts.map { $0.x }, ys = pts.map { $0.y }
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    func applying(_ sym: Mat3) -> CardTransform { CardTransform(H: H * sym) }
}

/// the eight symmetries of the unit square
let CARD_SYMMETRIES: [Mat3] = [
    Mat3.identity,
    Mat3.affine(-1, 0, 1, 0, 1, 0),   // mirror x
    Mat3.affine(1, 0, 0, 0, -1, 1),   // mirror y
    Mat3.affine(-1, 0, 1, 0, -1, 1),  // rotate 180
    Mat3.affine(0, 1, 0, 1, 0, 0),    // transpose
    Mat3.affine(0, -1, 1, 1, 0, 0),   // rotate 90
    Mat3.affine(0, 1, 0, -1, 0, 1),   // rotate 270
    Mat3.affine(0, -1, 1, -1, 0, 1),  // anti-transpose
]

// MARK: - patch sampling

func medianOf(_ vals: [Double]) -> Double {
    if vals.isEmpty { return 0 }
    let s = vals.sorted()
    return s[s.count / 2]
}

func sampleQuad(_ img: LinearImage, quad: [CGPoint], n: Int = 9) -> (RGBD, Double) {
    var rs: [Double] = [], gs: [Double] = [], bs: [Double] = []
    rs.reserveCapacity(n * n); gs.reserveCapacity(n * n); bs.reserveCapacity(n * n)
    let p00 = quad[0], p10 = quad[1], p11 = quad[2], p01 = quad[3]
    for iy in 0..<n {
        let fy = (Double(iy) + 0.5) / Double(n)
        for ix in 0..<n {
            let fx = (Double(ix) + 0.5) / Double(n)
            let top = CGPoint(x: p00.x + (p10.x - p00.x) * fx, y: p00.y + (p10.y - p00.y) * fx)
            let bot = CGPoint(x: p01.x + (p11.x - p01.x) * fx, y: p01.y + (p11.y - p01.y) * fx)
            let px = top.x + (bot.x - top.x) * fy
            let py = top.y + (bot.y - top.y) * fy
            let c = img.sample(px, py)
            rs.append(c.r); gs.append(c.g); bs.append(c.b)
        }
    }
    let m = RGBD(medianOf(rs), medianOf(gs), medianOf(bs))
    // uniform scatter inside the patch => confidence
    func sd(_ vals: [Double], _ mean: Double) -> Double {
        var acc = 0.0
        for v in vals { acc += (v - mean) * (v - mean) }
        return sqrt(acc / Double(vals.count))
    }
    let total = sd(rs, m.r) + sd(gs, m.g) + sd(bs, m.b)
    return (m, total)
}

func measurePatches(_ img: LinearImage, transform: CardTransform, n: Int = 9) -> ([RGBD], Double) {
    var vals: [RGBD] = []
    var scatter: Double = 0
    vals.reserveCapacity(CHART_PATCHES.count)
    for p in CHART_PATCHES {
        let (c, sd) = sampleQuad(img, quad: transform.patchQuad(p), n: n)
        vals.append(c)
        scatter += sd
    }
    return (vals, scatter / Double(CHART_PATCHES.count))
}
