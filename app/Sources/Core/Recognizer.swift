// Эмбеддинг лица и сверка с эталонами владельца.

import CoreML
import CoreVideo
import Foundation

final class FaceEmbedder {
    private let model: MLModel

    init(modelURL: URL) throws {
        let c = MLModelConfiguration()
        c.computeUnits = .all
        model = try MLModel(contentsOf: modelURL, configuration: c)
    }

    /// Вектор длины 1. Нормировка пикселей зашита в модель (lab/convert.py).
    func embed(_ crop: FaceCrop) throws -> [Float] {
        let n = FaceCrop.side * FaceCrop.side
        var chw = [Float](repeating: 0, count: n * 3)
        for i in 0..<n { for c in 0..<3 { chw[c * n + i] = crop.rgb[i * 3 + c] } }
        let input = MLMultiArray(MLShapedArray<Float>(scalars: chw, shape: [1, 3, FaceCrop.side, FaceCrop.side]))
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["face": input]))
        guard let a = out.featureValue(for: "embedding")?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
        let v = MLShapedArray<Float>(converting: a).scalars
        let len = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard len.isFinite, len > 0 else { throw CocoaError(.featureUnsupported) }
        return v.map { $0 / len }
    }
}

func cosine(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }

/// Что известно об одном кадре.
struct FrameResult {
    var time: Double
    var faces = 0
    var face: FaceObservation?
    /// Лицо целиком в кадре, достаточно крупное и повёрнуто к камере.
    var usable = false
    var luma: Float = 0
    var embedding: [Float]?
    /// Лучшее сходство с эталонами.
    var score: Float?
}

final class FramePipeline {
    let embedder: FaceEmbedder
    var templates: [[Float]]

    init(embedder: FaceEmbedder, templates: [[Float]]) { self.embedder = embedder; self.templates = templates }

    func process(_ pb: CVPixelBuffer, time: Double) -> FrameResult {
        var r = FrameResult(time: time)
        guard let (face, count) = try? FaceFinder.largest(in: pb) else { return r }
        r.faces = count
        guard let face else { return r }
        r.face = face
        let w = CGFloat(CVPixelBufferGetWidth(pb)), h = CGFloat(CVPixelBufferGetHeight(pb))
        let inside = face.points.allSatisfy { $0.x > 8 && $0.y > 8 && $0.x < w - 8 && $0.y < h - 8 }
        guard inside, face.box.width > w * 0.07, abs(face.yaw) < 0.7, let crop = FaceAlign.crop(pb, face.points) else { return r }
        r.luma = crop.meanLuma
        guard r.luma > 6, let e = try? embedder.embed(crop) else { return r }
        r.usable = true
        r.embedding = e
        r.score = templates.map { cosine($0, e) }.max()
        return r
    }
}
