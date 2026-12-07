import Foundation

// MARK: - basic color types

struct RGBD {
    var r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    var arr: [Double] { [r, g, b] }
    var luma: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    var maxc: Double { Swift.max(r, Swift.max(g, b)) }
    var minc: Double { Swift.min(r, Swift.min(g, b)) }
    var sat: Double { let m = maxc; return m > 1e-6 ? (m - minc) / m : 0 }
    static func + (a: RGBD, b: RGBD) -> RGBD { RGBD(a.r + b.r, a.g + b.g, a.b + b.b) }
    static func / (a: RGBD, s: Double) -> RGBD { RGBD(a.r / s, a.g / s, a.b / s) }
}

struct Lab { var L: Double, a: Double, b: Double }

// MARK: - transfer functions

func srgbDecode(_ c: Double) -> Double {
    c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
}

func srgbEncode(_ c: Double) -> Double {
    let x = Swift.max(0.0, c)
    return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1.0 / 2.4) - 0.055
}

/// linear sRGB -> CIE Lab (D65)
func labFromLinear(_ c: RGBD) -> Lab {
    let x = 0.4124564 * c.r + 0.3575761 * c.g + 0.1804375 * c.b
    let y = 0.2126729 * c.r + 0.7151522 * c.g + 0.0721750 * c.b
    let z = 0.0193339 * c.r + 0.1191920 * c.g + 0.9503041 * c.b
    func f(_ t: Double) -> Double { t > 216.0 / 24389.0 ? pow(t, 1.0 / 3.0) : (24389.0 / 27.0 * t + 16.0) / 116.0 }
    let fx = f(x / 0.95047), fy = f(y / 1.0), fz = f(z / 1.08883)
    return Lab(L: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
}

func labFromSRGB8(_ r: Int, _ g: Int, _ b: Int) -> Lab {
    labFromLinear(RGBD(srgbDecode(Double(r) / 255), srgbDecode(Double(g) / 255), srgbDecode(Double(b) / 255)))
}

// MARK: - CIEDE2000

private func deg(_ x: Double) -> Double { x * 180.0 / Double.pi }
private func rad(_ x: Double) -> Double { x * Double.pi / 180.0 }

func deltaE00(_ p: Lab, _ q: Lab) -> Double {
    let kL = 1.0, kC = 1.0, kH = 1.0
    let c1 = sqrt(p.a * p.a + p.b * p.b)
    let c2 = sqrt(q.a * q.a + q.b * q.b)
    let cBar = (c1 + c2) / 2
    let cBar7 = pow(cBar, 7)
    let g = 0.5 * (1 - sqrt(cBar7 / (cBar7 + pow(25.0, 7))))
    let a1p = (1 + g) * p.a, a2p = (1 + g) * q.a
    let c1p = sqrt(a1p * a1p + p.b * p.b)
    let c2p = sqrt(a2p * a2p + q.b * q.b)
    var h1p = deg(atan2(p.b, a1p)); if h1p < 0 { h1p += 360 }
    var h2p = deg(atan2(q.b, a2p)); if h2p < 0 { h2p += 360 }
    if c1p * c2p == 0 { h1p = 0; h2p = 0 }

    let dLp = q.L - p.L
    let dCp = c2p - c1p
    var dhp = h2p - h1p
    if c1p * c2p != 0 {
        if dhp > 180 { dhp -= 360 } else if dhp < -180 { dhp += 360 }
    } else { dhp = 0 }
    let dHp = 2 * sqrt(c1p * c2p) * sin(rad(dhp / 2))

    let lBar = (p.L + q.L) / 2
    let cpBar = (c1p + c2p) / 2
    var hpBar = (h1p + h2p) / 2
    if c1p * c2p != 0 {
        if abs(h1p - h2p) > 180 {
            hpBar = (h1p + h2p + (h1p + h2p < 360 ? 360 : -360)) / 2
        }
    } else { hpBar = h1p + h2p }

    let t = 1 - 0.17 * cos(rad(hpBar - 30)) + 0.24 * cos(rad(2 * hpBar))
        + 0.32 * cos(rad(3 * hpBar + 6)) - 0.20 * cos(rad(4 * hpBar - 63))
    let dTheta = 30 * exp(-pow((hpBar - 275) / 25, 2))
    let cpBar7 = pow(cpBar, 7)
    let rc = 2 * sqrt(cpBar7 / (cpBar7 + pow(25.0, 7)))
    let sl = 1 + (0.015 * pow(lBar - 50, 2)) / sqrt(20 + pow(lBar - 50, 2))
    let sc = 1 + 0.045 * cpBar
    let sh = 1 + 0.015 * cpBar * t
    let rt = -sin(rad(2 * dTheta)) * rc

    let tl = dLp / (kL * sl), tc = dCp / (kC * sc), th = dHp / (kH * sh)
    return sqrt(max(0, tl * tl + tc * tc + th * th + rt * tc * th))
}

// MARK: - ColorChecker Classic reference

struct PatchRef {
    let name: String
    let col: Int
    let row: Int
    let sRGB: (Int, Int, Int)
    var linear: RGBD {
        RGBD(srgbDecode(Double(sRGB.0) / 255), srgbDecode(Double(sRGB.1) / 255), srgbDecode(Double(sRGB.2) / 255))
    }
}

let CHART_COLS = 6
let CHART_ROWS = 4

// Standard X-Rite ColorChecker Classic (BabelColor / X-Rite values, sRGB 8 bit, D65).
let CHART_PATCHES: [PatchRef] = [
    PatchRef(name: "white",         col: 0, row: 0, sRGB: (243, 243, 242)),
    PatchRef(name: "neutral 8",     col: 1, row: 0, sRGB: (200, 200, 200)),
    PatchRef(name: "neutral 6.5",   col: 2, row: 0, sRGB: (160, 160, 160)),
    PatchRef(name: "neutral 5",     col: 3, row: 0, sRGB: (122, 122, 121)),
    PatchRef(name: "neutral 3.5",   col: 4, row: 0, sRGB: (85, 85, 85)),
    PatchRef(name: "black",         col: 5, row: 0, sRGB: (52, 52, 52)),
    PatchRef(name: "blue",          col: 0, row: 1, sRGB: (56, 61, 150)),
    PatchRef(name: "green",         col: 1, row: 1, sRGB: (70, 148, 73)),
    PatchRef(name: "red",           col: 2, row: 1, sRGB: (175, 54, 60)),
    PatchRef(name: "yellow",        col: 3, row: 1, sRGB: (231, 199, 31)),
    PatchRef(name: "magenta",       col: 4, row: 1, sRGB: (187, 86, 149)),
    PatchRef(name: "cyan",          col: 5, row: 1, sRGB: (8, 133, 161)),
    PatchRef(name: "orange",        col: 0, row: 2, sRGB: (214, 126, 44)),
    PatchRef(name: "purplish blue", col: 1, row: 2, sRGB: (80, 91, 166)),
    PatchRef(name: "moderate red",  col: 2, row: 2, sRGB: (193, 90, 99)),
    PatchRef(name: "purple",        col: 3, row: 2, sRGB: (94, 60, 108)),
    PatchRef(name: "yellow green",  col: 4, row: 2, sRGB: (157, 188, 64)),
    PatchRef(name: "orange yellow", col: 5, row: 2, sRGB: (224, 163, 46)),
    PatchRef(name: "dark skin",     col: 0, row: 3, sRGB: (115, 82, 68)),
    PatchRef(name: "light skin",    col: 1, row: 3, sRGB: (194, 150, 130)),
    PatchRef(name: "blue sky",      col: 2, row: 3, sRGB: (98, 122, 157)),
    PatchRef(name: "foliage",       col: 3, row: 3, sRGB: (87, 108, 67)),
    PatchRef(name: "blue flower",   col: 4, row: 3, sRGB: (133, 128, 177)),
    PatchRef(name: "bluish green",  col: 5, row: 3, sRGB: (103, 189, 170)),
]

let CHART_REFLINEAR: [RGBD] = CHART_PATCHES.map { $0.linear }
let CHART_REFLAB: [Lab] = CHART_PATCHES.map { labFromSRGB8($0.sRGB.0, $0.sRGB.1, $0.sRGB.2) }
/// linear value of the reference white patch (used for white-point normalisation)
let REF_WHITE_LINEAR: Double = CHART_REFLINEAR[0].luma
