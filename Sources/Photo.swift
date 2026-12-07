import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

let kLinearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
let kSRGBSpace = CGColorSpace(name: CGColorSpace.sRGB)!

// MARK: - decoded linear image

struct LinearImage {
    let width: Int
    let height: Int
    /// interleaved RGB, extended linear sRGB (1.0 == diffuse white of an SDR image)
    var px: [Float]
    var count: Int { width * height }

    func rgb(_ x: Int, _ y: Int) -> RGBD {
        let i = (y * width + x) * 3
        return RGBD(Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
    }

    /// bilinear sample at floating point position (pixel centre at +0.5)
    func sample(_ x: Double, _ y: Double) -> RGBD {
        let fx = Swift.min(Swift.max(x - 0.5, 0), Double(width) - 1.001)
        let fy = Swift.min(Swift.max(y - 0.5, 0), Double(height) - 1.001)
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = Swift.min(x0 + 1, width - 1), y1 = Swift.min(y0 + 1, height - 1)
        let tx = fx - Double(x0), ty = fy - Double(y0)
        let c00 = rgb(x0, y0), c10 = rgb(x1, y0), c01 = rgb(x0, y1), c11 = rgb(x1, y1)
        func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        let top = RGBD(mix(c00.r, c10.r, tx), mix(c00.g, c10.g, tx), mix(c00.b, c10.b, tx))
        let bot = RGBD(mix(c01.r, c11.r, tx), mix(c01.g, c11.g, tx), mix(c01.b, c11.b, tx))
        return RGBD(mix(top.r, bot.r, ty), mix(top.g, bot.g, ty), mix(top.b, bot.b, ty))
    }

    func downsampled(maxDim: Int) -> LinearImage {
        let s = Swift.min(1.0, Double(maxDim) / Double(Swift.max(width, height)))
        if s >= 0.999 { return self }
        let nw = Swift.max(1, Int(Double(width) * s)), nh = Swift.max(1, Int(Double(height) * s))
        var out = [Float](repeating: 0, count: nw * nh * 3)
        let bx = Double(width) / Double(nw), by = Double(height) / Double(nh)
        for y in 0..<nh {
            for x in 0..<nw {
                let c = sample(Double(x) * bx + bx / 2, Double(y) * by + by / 2)
                let i = (y * nw + x) * 3
                out[i] = Float(c.r); out[i + 1] = Float(c.g); out[i + 2] = Float(c.b)
            }
        }
        return LinearImage(width: nw, height: nh, px: out)
    }
}

// MARK: - decoding

/// 这张照片实际使用的解码器版本（用于界面显示，确认走的是 RAW 9）。
func decoderLabel(for url: URL) -> String? {
    guard let f = rawFilter(for: url) else { return nil }
    configureRawFilter(f, linear: true)
    let v = f.decoderVersion.rawValue
    return v.hasPrefix("9") ? "Core Image RAW 9（\(v)，线性）" : "Core Image RAW \(v)"
}

/// 只有真正的 RAW 文件才走 CIRAWFilter（CIRAWFilter 对普通图片也可能构造成功）。
func isRawFile(_ url: URL) -> Bool {
    guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
    return t.conforms(to: .rawImage)
}

func rawFilter(for url: URL) -> CIRAWFilter? {
    guard isRawFile(url) else { return nil }
    return CIRAWFilter(imageURL: url)
}

func configureRawFilter(_ f: CIRAWFilter, linear: Bool) {
    if f.supportedDecoderVersions.contains(where: { $0.rawValue == "9.dng" }) {
        f.decoderVersion = CIRAWDecoderVersion(rawValue: "9.dng")
    }
    f.isDraftModeEnabled = false
    f.isGamutMappingEnabled = false
    if f.isLensCorrectionSupported { f.isLensCorrectionEnabled = false }
    if linear {
        f.boostAmount = 0
        f.localToneMapAmount = 0
        f.shadowBias = 0
        f.extendedDynamicRangeAmount = 0
    }
}

/// 非 RAW 图像（JPEG/PNG/TIFF）：解码、摆正、并转成线性光，
/// 与 RAW 路径送进管线的数据处在同一空间。
func linearCIImage(url: URL) -> CIImage? {
    guard var ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
    ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.origin.x,
                                              y: -ci.extent.origin.y))
    return ci
}

/// Image as CIImage in display orientation.
func sourceImage(url: URL) -> CIImage? {
    if let f = rawFilter(for: url) {
        configureRawFilter(f, linear: true)
        if let img = f.outputImage {
            return img.transformed(by: CGAffineTransform(translationX: -img.extent.origin.x,
                                                          y: -img.extent.origin.y))
        }
    }
    return linearCIImage(url: url)
}

/// 共享的 CIContext：只在线性光色彩空间工作。
/// 必须在主线程上先创建一次，避免后台队列里并发创建 Metal 上下文（会触发 CoreImage 内部崩溃）。
enum CIPipeline {
    static let linear: CIContext = CIContext(options: [.workingColorSpace: kLinearSRGB,
                                                       .outputColorSpace: kLinearSRGB,
                                                       .cacheIntermediates: false])
    static func warmUp() { _ = linear }
}

func renderLinearImage(_ img: CIImage, maxDim: Int? = nil) throws -> LinearImage {
    var ci = img
    if let md = maxDim {
        let s = Swift.min(1.0, Double(md) / Double(Swift.max(img.extent.width, img.extent.height)))
        if s < 0.999 { ci = ci.transformed(by: CGAffineTransform(scaleX: s, y: s)) }
    }
    let w = Int(ci.extent.width.rounded()), h = Int(ci.extent.height.rounded())
    guard w > 0, h > 0 else { throw CalError.message("无法解码图像") }
    let ctx = CIPipeline.linear
    var rgba = [Float](repeating: 0, count: w * h * 4)
    ctx.render(ci, toBitmap: &rgba, rowBytes: w * 16,
               bounds: CGRect(x: 0, y: 0, width: w, height: h),
               format: .RGBAf, colorSpace: kLinearSRGB)
    var rgb = [Float](repeating: 0, count: w * h * 3)
    for i in 0..<(w * h) {
        rgb[i * 3] = rgba[i * 4]
        rgb[i * 3 + 1] = rgba[i * 4 + 1]
        rgb[i * 3 + 2] = rgba[i * 4 + 2]
    }
    return LinearImage(width: w, height: h, px: rgb)
}

func decodeLinear(url: URL, maxDim: Int? = 2000) throws -> LinearImage {
    guard let img = sourceImage(url: url) else { throw CalError.message("无法打开 \(url.lastPathComponent)") }
    return try renderLinearImage(img, maxDim: maxDim)
}

// MARK: - thumbnails

func loadThumbnail(url: URL, maxDim: Int = 320) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxDim,
        kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
}

func imageSize(url: URL) -> CGSize? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
    let w = props[kCGImagePropertyPixelWidth] as? Double ?? 0
    let h = props[kCGImagePropertyPixelHeight] as? Double ?? 0
    let o = props[kCGImagePropertyOrientation] as? Int ?? 1
    if o >= 5 { return CGSize(width: h, height: w) }
    return CGSize(width: w, height: h)
}

// MARK: - rendering corrected output

enum OutputMode: String, Codable, CaseIterable {
    case colorimetric   // 色度学: absolute, white point normalised, no tone curve
    case photo          // 观感: same matrix, RAW pipeline's tone curve (boost / highlight roll-off)

    var label: String { self == .colorimetric ? "色度学（测色）" : "观感（照片）" }
    /// 文件名后缀：IMG_0001_corrected.jpg / _photo.jpg
    var key: String { self == .colorimetric ? "corrected" : "photo" }
    var ext: String { self == .colorimetric ? "png" : "jpg" }
}

func colorMatrixFilter(A: [Double], b: [Double], s: Double) -> CIFilter {
    let f = CIFilter(name: "CIColorMatrix")!
    f.setValue(CIVector(x: CGFloat(A[0] * s), y: CGFloat(A[1] * s), z: CGFloat(A[2] * s), w: 0), forKey: "inputRVector")
    f.setValue(CIVector(x: CGFloat(A[3] * s), y: CGFloat(A[4] * s), z: CGFloat(A[5] * s), w: 0), forKey: "inputGVector")
    f.setValue(CIVector(x: CGFloat(A[6] * s), y: CGFloat(A[7] * s), z: CGFloat(A[8] * s), w: 0), forKey: "inputBVector")
    f.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
    f.setValue(CIVector(x: CGFloat(b[0] * s), y: CGFloat(b[1] * s), z: CGFloat(b[2] * s), w: 0), forKey: "inputBiasVector")
    return f
}

func encodeSRGB8(_ lin: LinearImage) -> CGImage? {
    let w = lin.width, h = lin.height
    var out = [UInt8](repeating: 0, count: w * h * 4)
    for i in 0..<(w * h) {
        for c in 0..<3 {
            let v = Double(lin.px[i * 3 + c])
            let e = srgbEncode(v)
            out[i * 4 + c] = UInt8(Swift.max(0, Swift.min(255, (e * 255).rounded())))
        }
        out[i * 4 + 3] = 255
    }
    guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                   space: kSRGBSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .relativeColorimetric)
}

/// 线性光 → 显示：色度还原用纯 sRGB 编码；照片观感加一段高光肩部（不改动 0.85 以下的中低调）。
func encodeWithTone(_ lin: LinearImage, mode: OutputMode) -> CGImage? {
    let w = lin.width, h = lin.height
    var out = [UInt8](repeating: 0, count: w * h * 4)
    let knee = 0.85, span = 1.0 - knee
    for i in 0..<(w * h) {
        for c in 0..<3 {
            var v = Double(lin.px[i * 3 + c])
            if mode == .photo && v > knee {
                v = knee + span * (1 - exp(-(v - knee) / span))
            }
            let e = srgbEncode(v)
            out[i * 4 + c] = UInt8(Swift.max(0, Swift.min(255, (e * 255).rounded())))
        }
        out[i * 4 + 3] = 255
    }
    guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                   space: kSRGBSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .relativeColorimetric)
}

/// 渲染一张照片：始终在线性光里套矩阵（这是 CCM 唯一正确的施加位置），再统一做显示编码。
func renderCorrected(url: URL, profile: CCMProfile, mode: OutputMode) throws -> CGImage {
    let scale = (mode == .photo) ? profile.k : 1.0
    if let f = rawFilter(for: url) {
        configureRawFilter(f, linear: true)          // boost=0 / 无 LTM / 无 EDR：拿到线性光 RAW
        f.linearSpaceFilter = colorMatrixFilter(A: profile.A, b: profile.b, s: scale)
        guard let out = f.outputImage else { throw CalError.message("RAW 解码失败") }
        let lin = try renderLinearImage(out)
        guard let cg = encodeWithTone(lin, mode: mode) else { throw CalError.message("编码失败") }
        return cg
    }
    guard let ci = linearCIImage(url: url) else {
        throw CalError.message("无法打开 \(url.lastPathComponent)")
    }
    let f = colorMatrixFilter(A: profile.A, b: profile.b, s: scale)
    f.setValue(ci, forKey: kCIInputImageKey)
    guard let out = f.outputImage else { throw CalError.message("渲染失败") }
    let lin = try renderLinearImage(out)
    guard let cg = encodeWithTone(lin, mode: mode) else { throw CalError.message("编码失败") }
    return cg
}

// MARK: - writing

func writeImage(_ cg: CGImage, to url: URL, quality: Double = 0.95) throws {
    let ext = url.pathExtension.lowercased()
    let type: UTType
    switch ext {
    case "png": type = .png
    case "tif", "tiff": type = .tiff
    default: type = .jpeg
    }
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
        throw CalError.message("无法写入 \(url.lastPathComponent)")
    }
    var props: [CFString: Any] = [kCGImagePropertyColorModel: kCGImagePropertyColorModelRGB]
    if type == .jpeg {
        props[kCGImageDestinationLossyCompressionQuality] = quality
        props[kCGImagePropertyOrientation] = 1
    }
    CGImageDestinationAddImage(dest, cg, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw CalError.message("写入失败 \(url.lastPathComponent)") }
}

enum CalError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}

func writePPM(_ img: LinearImage, _ path: String) {
    var d = Data("P6\n\(img.width) \(img.height)\n255\n".utf8)
    var px = [UInt8](repeating: 0, count: img.width * img.height * 3)
    for i in 0..<(img.width * img.height) {
        for c in 0..<3 {
            let lin: Float = img.px[i * 3 + c]
            let clipped: Float = Swift.max(Float(0), Swift.min(Float(1), lin))
            let v = srgbEncode(Double(clipped)) * 255.0
            px[i * 3 + c] = UInt8(Swift.max(0, Swift.min(255, Int(v.rounded()))))
        }
    }
    d.append(contentsOf: px)
    try? d.write(to: URL(fileURLWithPath: path))
}

/// paint a red dot at every patch centre, for debugging
func markPatches(_ src: LinearImage, _ t: CardTransform) -> LinearImage {
    let img = src.downsampled(maxDim: 900)
    var out = img
    let sc = Double(img.width) / Double(src.width)
    for p in CHART_PATCHES {
        let c = t.patchCenter(p)
        let x = Int(c.x * sc), y = Int(c.y * sc)
        for dy in -3...3 {
            for dx in -3...3 {
                let xx = x + dx, yy = y + dy
                guard xx >= 0, yy >= 0, xx < out.width, yy < out.height else { continue }
                let i = (yy * out.width + xx) * 3
                out.px[i] = 1; out.px[i + 1] = 0; out.px[i + 2] = 0
            }
        }
    }
    return out
}

// MARK: - previews for the UI

func previewImage(url: URL, profile: CCMProfile?, mode: OutputMode, maxDim: Int = 1500) throws -> CGImage {
    let scale = (mode == .photo) ? (profile?.k ?? 1) : 1.0
    if let f = rawFilter(for: url) {
        configureRawFilter(f, linear: true)
        if let p = profile { f.linearSpaceFilter = colorMatrixFilter(A: p.A, b: p.b, s: scale) }
        guard let out = f.outputImage else { throw CalError.message("RAW 解码失败") }
        let lin = try renderLinearImage(out, maxDim: maxDim)
        guard let cg = encodeWithTone(lin, mode: mode) else { throw CalError.message("编码失败") }
        return cg
    }
    guard let ci = linearCIImage(url: url) else {
        throw CalError.message("无法打开 \(url.lastPathComponent)")
    }
    var img = ci
    if let p = profile {
        let m = colorMatrixFilter(A: p.A, b: p.b, s: scale)
        m.setValue(img, forKey: kCIInputImageKey)
        if let o = m.outputImage { img = o }
    }
    let lin = try renderLinearImage(img, maxDim: maxDim)
    guard let cg = encodeWithTone(lin, mode: mode) else { throw CalError.message("编码失败") }
    return cg
}
