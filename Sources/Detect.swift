import Foundation
import CoreGraphics

var DEBUG_DETECT = false
func dbg(_ s: String) { if DEBUG_DETECT { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) } }

// MARK: - blobs

struct BlobInfo {
    var cx: Double = 0
    var cy: Double = 0
    var area: Int = 0
    var minX = 0, minY = 0, maxX = 0, maxY = 0
    var color = RGBD(0, 0, 0)
    var fill: Double { Double(area) / Double(Swift.max(1, (maxX - minX + 1) * (maxY - minY + 1))) }
    var aspect: Double {
        let w = Double(maxX - minX + 1), h = Double(maxY - minY + 1)
        return Swift.min(w, h) / Swift.max(w, h)
    }
}

private func morph(_ mask: [Bool], _ w: Int, _ h: Int, radius: Int, dilate: Bool) -> [Bool] {
    guard radius > 0 else { return mask }
    var tmp = [Bool](repeating: false, count: mask.count)
    // horizontal
    for y in 0..<h {
        let row = y * w
        for x in 0..<w {
            var v = dilate ? false : true
            var any = false
            for dx in -radius...radius {
                let xx = x + dx
                if xx < 0 || xx >= w { if !dilate { v = false }; continue }
                let s = mask[row + xx]
                if dilate { if s { any = true; break } } else { if !s { v = false; break } }
            }
            tmp[row + x] = dilate ? any : v
        }
    }
    var out = [Bool](repeating: false, count: mask.count)
    for y in 0..<h {
        for x in 0..<w {
            var v = dilate ? false : true
            var any = false
            for dy in -radius...radius {
                let yy = y + dy
                if yy < 0 || yy >= h { if !dilate { v = false }; continue }
                let s = tmp[yy * w + x]
                if dilate { if s { any = true; break } } else { if !s { v = false; break } }
            }
            out[y * w + x] = dilate ? any : v
        }
    }
    return out
}

private func components(_ mask: [Bool], _ w: Int, _ h: Int, img: LinearImage, minArea: Int) -> [BlobInfo] {
    var label = [Int32](repeating: 0, count: w * h)
    var stack: [Int] = []
    var out: [BlobInfo] = []
    var nextLabel: Int32 = 0
    for start in 0..<(w * h) where mask[start] && label[start] == 0 {
        nextLabel += 1
        var blob = BlobInfo()
        blob.minX = w; blob.minY = h; blob.maxX = -1; blob.maxY = -1
        var sx = 0.0, sy = 0.0, sr = 0.0, sg = 0.0, sb = 0.0
        var count = 0
        stack.append(start)
        label[start] = nextLabel
        while let idx = stack.popLast() {
            let x = idx % w, y = idx / w
            count += 1
            sx += Double(x); sy += Double(y)
            let c = img.rgb(x, y)
            sr += c.r; sg += c.g; sb += c.b
            if x < blob.minX { blob.minX = x }
            if x > blob.maxX { blob.maxX = x }
            if y < blob.minY { blob.minY = y }
            if y > blob.maxY { blob.maxY = y }
            if x > 0 && mask[idx - 1] && label[idx - 1] == 0 { label[idx - 1] = nextLabel; stack.append(idx - 1) }
            if x < w - 1 && mask[idx + 1] && label[idx + 1] == 0 { label[idx + 1] = nextLabel; stack.append(idx + 1) }
            if y > 0 && mask[idx - w] && label[idx - w] == 0 { label[idx - w] = nextLabel; stack.append(idx - w) }
            if y < h - 1 && mask[idx + w] && label[idx + w] == 0 { label[idx + w] = nextLabel; stack.append(idx + w) }
        }
        if count < minArea { continue }
        blob.area = count
        blob.cx = sx / Double(count)
        blob.cy = sy / Double(count)
        blob.color = RGBD(sr / Double(count), sg / Double(count), sb / Double(count))
        out.append(blob)
    }
    return out
}

// MARK: - lattice fitting

private struct Basis {
    var ox: Double, oy: Double
    var e1x: Double, e1y: Double
    var e2x: Double, e2y: Double
    var i: [Int] = []
    var j: [Int] = []
    var inliers: [Int] = []
}

private func assign(_ basis: Basis, _ blobs: [BlobInfo], pitch: Double) -> Basis {
    let det = basis.e1x * basis.e2y - basis.e1y * basis.e2x
    guard abs(det) > 1e-9 else { return basis }
    var best: [Int: (Double, Int)] = [:]   // cell -> (residual, blob index)
    var ii = [Int](repeating: 0, count: blobs.count)
    var jj = [Int](repeating: 0, count: blobs.count)
    for (k, b) in blobs.enumerated() {
        let px = b.cx - basis.ox, py = b.cy - basis.oy
        let u = (px * basis.e2y - py * basis.e2x) / det
        let v = (basis.e1x * py - basis.e1y * px) / det
        let ri = Int(u.rounded()), rj = Int(v.rounded())
        guard abs(ri) <= 9, abs(rj) <= 9 else { continue }
        let rx = basis.ox + Double(ri) * basis.e1x + Double(rj) * basis.e2x - b.cx
        let ry = basis.oy + Double(ri) * basis.e1y + Double(rj) * basis.e2y - b.cy
        let res = sqrt(rx * rx + ry * ry)
        guard res < 0.30 * pitch else { continue }
        ii[k] = ri; jj[k] = rj
        let key = ri * 100 + rj
        if let cur = best[key], cur.0 <= res { continue }
        best[key] = (res, k)
    }
    var result = basis
    result.i = []; result.j = []; result.inliers = []
    for (_, v) in best.ordered(by: { $0.key < $1.key }) {
        result.inliers.append(v.1)
        result.i.append(ii[v.1])
        result.j.append(jj[v.1])
    }
    return result
}

extension Dictionary {
    func ordered(by predicate: ((key: Key, value: Value), (key: Key, value: Value)) -> Bool) -> [(key: Key, value: Value)] {
        self.sorted { predicate(($0.key, $0.value), ($1.key, $1.value)) }
    }
}

private func fitAffine(_ blobs: [BlobInfo], _ basis: Basis) -> Mat3? {
    var X: [[Double]] = [], xs: [Double] = [], ys: [Double] = []
    for (idx, ij) in zip(basis.i, basis.j).enumerated() {
        let b = blobs[basis.inliers[idx]]
        X.append([Double(ij.0), Double(ij.1), 1])
        xs.append(b.cx); ys.append(b.cy)
    }
    guard X.count >= 3,
          let ax = leastSquares(X, xs), let ay = leastSquares(X, ys) else { return nil }
    return Mat3(m: [[ax[0], ax[1], ax[2]], [ay[0], ay[1], ay[2]], [0, 0, 1]])
}

private func fitHomography(_ blobs: [BlobInfo], _ basis: Basis) -> Mat3? {
    let pts = zip(basis.i, basis.j).enumerated().map { (idx, ij) -> (CGPoint, CGPoint) in
        (CGPoint(x: Double(ij.0), y: Double(ij.1)), CGPoint(x: blobs[basis.inliers[idx]].cx, y: blobs[basis.inliers[idx]].cy))
    }
    return homography(src: pts.map { $0.0 }, dst: pts.map { $0.1 })
}

private func latticeFromBlobs(_ blobs: [BlobInfo]) -> (Mat3, Int)? {
    guard blobs.count >= 8 else { return nil }
    let sorted = blobs.sorted { $0.area > $1.area }
    // pitch estimate from the apparent blob size: the segmentation keeps a core of
    // roughly 70-80% of each square patch, which is far more stable than nearest
    // neighbour distances (duplicate cores would halve those).
    var sizes: [Double] = []
    for b in sorted.prefix(24) {
        let bw = Double(b.maxX - b.minX + 1), bh = Double(b.maxY - b.minY + 1)
        sizes.append((bw + bh) / 2)
    }
    sizes.sort()
    let corePitch = sizes[sizes.count / 2] / 0.75
    guard corePitch > 1 else { return nil }
    let pitch = corePitch

    var best: Basis?
    var bestScore = 0
    let pool = Array(sorted.prefix(14))
    for a in 0..<pool.count {
        for b in 0..<pool.count where b != a {
            let e1x = pool[b].cx - pool[a].cx, e1y = pool[b].cy - pool[a].cy
            let d1 = hypot(e1x, e1y)
            guard d1 > 0.75 * pitch, d1 < 1.30 * pitch else { continue }
            for c in 0..<pool.count where c != a && c != b {
                let e2x = pool[c].cx - pool[a].cx, e2y = pool[c].cy - pool[a].cy
                let d2 = hypot(e2x, e2y)
                guard d2 > 0.75 * pitch, d2 < 1.30 * pitch else { continue }
                guard abs(d1 - d2) / Swift.max(d1, d2) < 0.30 else { continue }
                let cross = e1x * e2y - e1y * e2x
                guard abs(cross) / (d1 * d2) > 0.55 else { continue }
                var basis = Basis(ox: pool[a].cx, oy: pool[a].cy,
                                  e1x: e1x, e1y: e1y, e2x: e2x, e2y: e2y)
                basis = assign(basis, blobs, pitch: pitch)
                let n = basis.inliers.count
                if n > bestScore {
                    bestScore = n
                    best = basis
                }
            }
        }
    }
    guard var b = best, b.inliers.count >= 10 else { return nil }

    // refine with an affine fit first: projective fits are far too unstable while the
    // cell assignment is still noisy
    var H = fitAffine(blobs, b)
    for _ in 0..<4 {
        guard let h = H, let inv = h.inverted else { break }
        var nb = b
        nb.inliers = []; nb.i = []; nb.j = []
        for (k, blob) in blobs.enumerated() {
            let cell = inv.apply(CGPoint(x: blob.cx, y: blob.cy))
            let ri = Int(cell.x.rounded()), rj = Int(cell.y.rounded())
            guard abs(ri) <= 9, abs(rj) <= 9 else { continue }
            let back = h.apply(CGPoint(x: Double(ri), y: Double(rj)))
            let res = hypot(back.x - blob.cx, back.y - blob.cy)
            guard res < 0.28 * pitch else { continue }
            nb.inliers.append(k); nb.i.append(ri); nb.j.append(rj)
        }
        guard nb.inliers.count >= 8 else { break }
        b = nb
        H = fitAffine(blobs, b)
    }
    guard var Hf = H, b.inliers.count >= 8 else { return nil }
    if b.inliers.count >= 12, let proj = fitHomography(blobs, b) {
        // keep the projective fit only if it stays close to the affine one
        let probe = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)]
        var ok = true
        let sc = hypot(Hf.m[0][0], Hf.m[1][0])
        for p in probe {
            let a = Hf.apply(p), c = proj.apply(p)
            let d = hypot(a.x - c.x, a.y - c.y)
            if d > 0.5 * Double(b.inliers.count) * sc / 5.0 { ok = false }
        }
        if ok { Hf = proj }
    }

    // place the 6x4 chart block on the lattice: maximise the number of occupied cells
    var occ = Set<Int>()
    for k in 0..<b.i.count { occ.insert((b.i[k] + 50) * 1000 + (b.j[k] + 50)) }
    var bestHits = 0
    var bestG: Mat3?
    let iLo = (b.i.min() ?? 0) - 1, iHi = (b.i.max() ?? 0) + 1
    let jLo = (b.j.min() ?? 0) - 1, jHi = (b.j.max() ?? 0) + 1
    for transposed in [false, true] {
        for i0 in iLo...iHi {
            for j0 in jLo...jHi {
                var hits = 0
                for col in 0..<CHART_COLS {
                    for row in 0..<CHART_ROWS {
                        let ci = transposed ? i0 + row : i0 + col
                        let cj = transposed ? j0 + col : j0 + row
                        if occ.contains((ci + 50) * 1000 + (cj + 50)) { hits += 1 }
                    }
                }
                if hits > bestHits {
                    var T = Mat3.identity
                    if transposed {
                        T = Mat3(m: [[0, 1, Double(i0)], [1, 0, Double(j0)], [0, 0, 1]])
                    } else {
                        T = Mat3(m: [[1, 0, Double(i0)], [0, 1, Double(j0)], [0, 0, 1]])
                    }
                    bestHits = hits
                    bestG = Hf * T
                }
            }
        }
    }
    guard let G = bestG, bestHits >= 14 else { return nil }
    return (G, bestHits)
}

// MARK: - detection

struct Detection {
    var transform: CardTransform
    var meanDE: Double
    var scatter: Double
    var autodetected: Bool
    /// 检测时所用图像的像素尺寸（transform 即在该空间内），用于叠加显示
    var imageSize: CGSize = .zero
}

func scoreTransform(_ img: LinearImage, _ t: CardTransform, samples: Int = 7) -> (Double, Double) {
    let (vals, scatter) = measurePatches(img, transform: t, n: samples)
    guard let fit = fitCCM(measured: vals, refs: CHART_REFLINEAR) else { return (999, 999) }
    return (fit.meanDE, scatter)
}

/// best of the eight card symmetries
func resolveOrientation(_ img: LinearImage, base: Mat3) -> Detection? {
    guard let b = resolveOrientationLoose(img, base: base) else { return nil }
    dbg("  orientation dE=\(String(format: "%.2f", b.meanDE)) scatter=\(String(format: "%.2f", b.scatter))")
    guard b.meanDE < 16, b.scatter < 0.35 else { return nil }
    return b
}

func resolveOrientationLoose(_ img: LinearImage, base: Mat3) -> Detection? {
    var best: Detection?
    var bestVals: [RGBD] = []
    for sym in CARD_SYMMETRIES {
        let t = CardTransform(H: base * sym)
        let (vals, scatter) = measurePatches(img, transform: t)
        guard let fit = fitCCM(measured: vals, refs: CHART_REFLINEAR) else { continue }
        if best == nil || fit.meanDE < best!.meanDE {
            best = Detection(transform: t, meanDE: fit.meanDE, scatter: scatter, autodetected: true,
                             imageSize: CGSize(width: img.width, height: img.height))
            bestVals = vals
        }
    }
    if DEBUG_DETECT, let bb = best {
        let m = bb.transform.H.m
        dbg("  H=" + m.map { String(format: "%.4f", $0[0]) + "," + String(format: "%.4f", $0[1]) + "," + String(format: "%.2f", $0[2]) }.joined(separator: " | "))
    }
    if DEBUG_DETECT, !bestVals.isEmpty {
        let txt = bestVals.map { v -> String in
            let r = srgbEncode(max(0, min(1, v.r))) * 255
            let g = srgbEncode(max(0, min(1, v.g))) * 255
            let b = srgbEncode(max(0, min(1, v.b))) * 255
            return "\(Int(r)),\(Int(g)),\(Int(b))"
        }.joined(separator: " ")
        dbg("  patches: " + txt)
    }
    return best
}

/// Refine a transform by maximising the colour uniformity inside every patch.
/// Robust to a lattice that is only approximately aligned (a few percent off).
func refineByUniformity(_ img: LinearImage, _ t0: CardTransform, searchFrac: Double = 0.14) -> CardTransform {
    var quad = t0.cardCorners()
    let origin = quad
    let edge = hypot(origin[1].x - origin[0].x, origin[1].y - origin[0].y)
        + hypot(origin[3].x - origin[0].x, origin[3].y - origin[0].y)
    let limit = searchFrac * edge / 2

    func cost(_ q: [CGPoint]) -> Double {
        guard let H = quadHomography(corners: q) else { return 1e9 }
        let tt = CardTransform(H: H)
        var acc = 0.0
        for p in CHART_PATCHES {
            let (_, sd) = sampleQuad(img, quad: tt.patchQuad(p), n: 5)
            acc += sd
        }
        return acc
    }

    var best = cost(quad)
    let steps = [6.0, 3.0, 1.2, 0.4]
    for step in steps {
        var improved = true
        var guard_ = 0
        while improved && guard_ < 24 {
            improved = false
            guard_ += 1
            for ci in 0..<4 {
                for axis in 0..<2 {
                    for dir in [-1.0, 1.0] {
                        var q = quad
                        var p = q[ci]
                        let d = dir * step
                        if axis == 0 { p.x += d } else { p.y += d }
                        // stay inside the search window
                        let dx = p.x - origin[ci].x, dy = p.y - origin[ci].y
                        if hypot(dx, dy) > limit { continue }
                        q[ci] = p
                        let c = cost(q)
                        if c < best - 1e-9 {
                            best = c
                            quad = q
                            improved = true
                        }
                    }
                }
            }
        }
    }
    guard let H = quadHomography(corners: quad) else { return t0 }
    return CardTransform(H: H)
}

/// Segment flat-coloured regions (patch candidates) by colour-similarity flood fill.
private func uniformRegions(_ img: LinearImage, tol: Float) -> [BlobInfo] {
    let w = img.width, h = img.height, n = w * h
    var lab = [Int32](repeating: -1, count: n)
    var stack: [Int] = []
    stack.reserveCapacity(4096)
    var out: [BlobInfo] = []
    let cap = 60000
    var i0 = 0
    while i0 < n {
        if lab[i0] < 0 {
            let r0 = sqrtf(max(img.px[i0 * 3], 0)), g0 = sqrtf(max(img.px[i0 * 3 + 1], 0)), b0 = sqrtf(max(img.px[i0 * 3 + 2], 0))
            let id = Int32(out.count)
            var minX = w, minY = h, maxX = 0, maxY = 0
            var sr: Float = 0, sg: Float = 0, sb: Float = 0
            var count = 0
            var overflow = false
            stack.removeAll(keepingCapacity: true)
            stack.append(i0)
            lab[i0] = id
            while let idx = stack.popLast() {
                let x = idx % w, y = idx / w
                sr += img.px[idx * 3]; sg += img.px[idx * 3 + 1]; sb += img.px[idx * 3 + 2]
                count += 1
                if x < minX { minX = x }; if x > maxX { maxX = x }
                if y < minY { minY = y }; if y > maxY { maxY = y }
                if count > cap { overflow = true; break }
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let j = ny * w + nx
                    if lab[j] >= 0 { continue }
                    let r = sqrtf(max(img.px[j * 3], 0)), g = sqrtf(max(img.px[j * 3 + 1], 0)), b = sqrtf(max(img.px[j * 3 + 2], 0))
                    if abs(r - r0) <= tol && abs(g - g0) <= tol && abs(b - b0) <= tol {
                        lab[j] = id
                        stack.append(j)
                    }
                }
            }
            if overflow {
                var b = BlobInfo(cx: 0, cy: 0, area: cap + 1)
                b.minX = 0; b.minY = 0; b.maxX = w - 1; b.maxY = h - 1
                out.append(b)
            } else {
                let cxv = Double(minX + maxX) / 2
                let cyv = Double(minY + maxY) / 2
                let col = RGBD(Double(sr) / Double(count), Double(sg) / Double(count), Double(sb) / Double(count))
                var b = BlobInfo(cx: cxv, cy: cyv, area: count, minX: minX, minY: minY, maxX: maxX, maxY: maxY, color: col)
                b.color = col
                out.append(b)
            }
        }
        i0 += 1
    }
    return out
}

func detectCard(_ full: LinearImage) -> Detection? {
    let small = full.downsampled(maxDim: 900)
    let w = small.width, h = small.height
    var regs = uniformRegions(small, tol: 0.075)
    dbg("uniform regions: \(regs.count)")
    let maxBox = Int(0.35 * Double(max(w, h)))
    regs = regs.filter { b in
        let bw = b.maxX - b.minX + 1, bh = b.maxY - b.minY + 1
        let ar = Double(min(bw, bh)) / Double(max(bw, bh))
        return bw >= 7 && bh >= 7 && bw <= maxBox && bh <= maxBox && ar > 0.5 && b.fill > 0.70
    }
    dbg("candidate regions: \(regs.count)")

    // group candidates by apparent patch size, the chart is made of identical squares
    var groups: [Int: [BlobInfo]] = [:]
    for b in regs {
        let bw = Double(b.maxX - b.minX + 1), bh = Double(b.maxY - b.minY + 1)
        let s = Int(log2((bw + bh) / 2) * 3)
        groups[s, default: []].append(b)
    }
    let ordered = groups.values.filter { $0.count >= 8 }.sorted { $0.count > $1.count }
    dbg("size groups: " + ordered.map { "\($0.count)x s=\(String(format: "%.1f", Double($0[0].maxX - $0[0].minX + 1)))" }.joined(separator: " "))

    for g in ordered {
        guard let (G, hits) = latticeFromBlobs(g) else { continue }
        let A = Mat3(m: [[Double(CHART_COLS), 0, -0.5], [0, Double(CHART_ROWS), -0.5], [0, 0, 1]])
        let S = Mat3.scale(Double(full.width) / Double(small.width))
        guard let rough = resolveOrientationLoose(full, base: S * (G * A)) else { continue }
        let refined = refineByUniformity(full, rough.transform)
        if DEBUG_DETECT {
            writePPM(markPatches(full, refined), "detect_debug.ppm")
        }
        guard let det = resolveOrientation(full, base: refined.H) else {
            dbg("group \(g.count) hits=\(hits): rejected after refine")
            continue
        }
        dbg("accepted group \(g.count) hits=\(hits) dE=\(String(format: "%.2f", det.meanDE))")
        return det
    }
    return nil
}

/// build a transform from four user supplied corners of the patch area
func manualDetection(_ full: LinearImage, corners: [CGPoint]) -> Detection? {
    guard corners.count == 4 else { return nil }
    // order the points cyclically so that any click order works
    let cx = corners.map { $0.x }.reduce(0, +) / Double(corners.count)
    let cy = corners.map { $0.y }.reduce(0, +) / Double(corners.count)
    let sorted = corners.sorted { atan2($0.y - cy, $0.x - cx) < atan2($1.y - cy, $1.x - cx) }
    guard let H = quadHomography(corners: sorted) else { return nil }
    guard let rough = resolveOrientationLoose(full, base: H) else { return nil }
    let refined = refineByUniformity(full, rough.transform, searchFrac: 0.10)
    guard var d = resolveOrientation(full, base: refined.H) else { return nil }
    d.autodetected = false
    return d
}
