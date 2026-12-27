// Лицо в кадре → выровненный кроп 112×112 по шаблону ArcFace.
// Общий код агента и лаборатории: порог, подобранный в lab/, верен только для этого же выравнивания.

import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// RGB-кроп 112×112, значения 0…255, порядок HWC.
struct FaceCrop {
    static let side = 112
    var rgb: [Float]

    var meanLuma: Float {
        var s: Float = 0
        for i in stride(from: 0, to: rgb.count, by: 3) { s += 0.299 * rgb[i] + 0.587 * rgb[i + 1] + 0.114 * rgb[i + 2] }
        return s / Float(rgb.count / 3)
    }
}

struct FaceObservation {
    let confidence: Float
    /// Рамка в пикселях, начало координат — левый верхний угол.
    let box: CGRect
    /// Глаз, глаз, нос, угол рта, угол рта — слева направо на картинке.
    let points: [CGPoint]
    /// Открытость глаз: высота / ширина контура, среднее по двум.
    let eyeOpenness: Double
    let yaw: Double
    let pitch: Double
    let roll: Double
}

enum FaceFinder {
    /// Самое крупное лицо в кадре. `count` — сколько лиц всего.
    static func largest(in pb: CVPixelBuffer) throws -> (face: FaceObservation?, count: Int) {
        let req = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([req])
        let all = req.results ?? []
        let size = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        let best = all.max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }
        return (best.flatMap { convert($0, size) }, all.count)
    }

    private static func convert(_ f: VNFaceObservation, _ size: CGSize) -> FaceObservation? {
        guard let lm = f.landmarks, let e1 = lm.leftEye, let e2 = lm.rightEye,
              let crest = lm.noseCrest, let lips = lm.outerLips else { return nil }
        func pts(_ r: VNFaceLandmarkRegion2D) -> [CGPoint] {
            r.pointsInImage(imageSize: size).map { CGPoint(x: $0.x, y: size.height - $0.y) }
        }
        func mean(_ p: [CGPoint]) -> CGPoint {
            CGPoint(x: p.reduce(0) { $0 + $1.x } / CGFloat(p.count), y: p.reduce(0) { $0 + $1.y } / CGFloat(p.count))
        }
        let a = pts(e1), b = pts(e2), nose = pts(crest), mouth = pts(lips)
        guard a.count > 3, b.count > 3, let tip = nose.max(by: { $0.y < $1.y }),
              let m1 = mouth.min(by: { $0.x < $1.x }), let m2 = mouth.max(by: { $0.x < $1.x }) else { return nil }
        let eyes = [mean(a), mean(b)].sorted { $0.x < $1.x }
        let bb = f.boundingBox
        let box = CGRect(x: bb.minX * size.width, y: (1 - bb.maxY) * size.height,
                         width: bb.width * size.width, height: bb.height * size.height)
        return FaceObservation(confidence: f.confidence, box: box, points: [eyes[0], eyes[1], tip, m1, m2],
                               eyeOpenness: (openness(a) + openness(b)) / 2,
                               yaw: f.yaw?.doubleValue ?? 0, pitch: f.pitch?.doubleValue ?? 0, roll: f.roll?.doubleValue ?? 0)
    }

    /// Высота контура поперёк линии «угол–угол», делённая на её длину: не зависит от наклона головы.
    private static func openness(_ p: [CGPoint]) -> Double {
        guard let l = p.min(by: { $0.x < $1.x }), let r = p.max(by: { $0.x < $1.x }) else { return 0 }
        let dx = r.x - l.x, dy = r.y - l.y, len = hypot(dx, dy)
        guard len > 1 else { return 0 }
        let d = p.map { (($0.x - l.x) * dy - ($0.y - l.y) * dx) / len }
        return Double((d.max()! - d.min()!) / len)
    }
}

enum FaceAlign {
    static let template: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]

    /// Подобие (поворот + масштаб + сдвиг) из кропа в кадр по методу наименьших квадратов.
    static func cropToImage(_ pts: [CGPoint]) -> (a: Double, b: Double, tx: Double, ty: Double) {
        let n = Double(pts.count)
        var mx = 0.0, my = 0.0, mu = 0.0, mv = 0.0
        for (t, p) in zip(template, pts) { mx += t.x / n; my += t.y / n; mu += p.x / n; mv += p.y / n }
        var sa = 0.0, sb = 0.0, d = 0.0
        for (t, p) in zip(template, pts) {
            let x = t.x - mx, y = t.y - my, u = p.x - mu, v = p.y - mv
            sa += x * u + y * v; sb += x * v - y * u; d += x * x + y * y
        }
        let a = sa / d, b = sb / d
        return (a, b, mu - a * mx + b * my, mv - b * mx - a * my)
    }

    /// Каждый пиксель кропа — среднее по сетке k×k исходных: на большом лице это гасит шум тёмного кадра.
    static func crop(_ pb: CVPixelBuffer, _ pts: [CGPoint]) -> FaceCrop? {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let raw = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let src = raw.assumingMemoryBound(to: UInt8.self)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let m = cropToImage(pts)
        let k = max(1, min(8, Int(hypot(m.a, m.b).rounded(.up))))
        let side = FaceCrop.side
        var out = [Float](repeating: 0, count: side * side * 3)
        let q = Float(k * k), fk = Double(k)
        out.withUnsafeMutableBufferPointer { dst in
            for y in 0..<side {
                for x in 0..<side {
                    var r: Float = 0, g: Float = 0, bl: Float = 0
                    for sy in 0..<k {
                        for sx in 0..<k {
                            let cx = Double(x) + (Double(sx) + 0.5) / fk - 0.5
                            let cy = Double(y) + (Double(sy) + 0.5) / fk - 0.5
                            let u = m.a * cx - m.b * cy + m.tx, v = m.b * cx + m.a * cy + m.ty
                            guard u >= 0, v >= 0, u < Double(w - 1), v < Double(h - 1) else { continue }
                            let x0 = Int(u), y0 = Int(v)
                            let fx = Float(u - Double(x0)), fy = Float(v - Double(y0))
                            let w00 = (1 - fx) * (1 - fy), w01 = fx * (1 - fy), w10 = (1 - fx) * fy, w11 = fx * fy
                            let p = src + y0 * bpr + x0 * 4, n = p + bpr
                            bl += w00 * Float(p[0]) + w01 * Float(p[4]) + w10 * Float(n[0]) + w11 * Float(n[4])
                            g += w00 * Float(p[1]) + w01 * Float(p[5]) + w10 * Float(n[1]) + w11 * Float(n[5])
                            r += w00 * Float(p[2]) + w01 * Float(p[6]) + w10 * Float(n[2]) + w11 * Float(n[6])
                        }
                    }
                    let i = (y * side + x) * 3
                    dst[i] = r / q; dst[i + 1] = g / q; dst[i + 2] = bl / q
                }
            }
        }
        return FaceCrop(rgb: out)
    }
}

func pixelBuffer(from image: CGImage) -> CVPixelBuffer? {
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &pb)
    guard let pb else { return nil }
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: image.width, height: image.height,
                              bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return pb
}
