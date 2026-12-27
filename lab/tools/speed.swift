import Foundation
import ImageIO
import Vision
@main struct M { static func main() throws {
  let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, nil)!, img = CGImageSourceCreateImageAtIndex(s, 0, nil)!
  func ms(_ f: () -> Void) -> Double { f(); f(); let t = Date(); for _ in 0..<30 { f() }; return Date().timeIntervalSince(t) / 30 * 1000 }
  for w in [1920, 1280, 960, 640] {
    let h = w * 9 / 16, c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)); let pb = pixelBuffer(from: c.makeImage()!)!
    let lm = ms { _ = try? FaceFinder.largest(in: pb) }
    let rect = ms { let r = VNDetectFaceRectanglesRequest(); try? VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([r]) }
    let r = VNDetectFaceRectanglesRequest(); try VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([r])
    let given = ms { let q = VNDetectFaceLandmarksRequest(); q.inputFaceObservations = r.results; try? VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([q]) }
    let seq = VNSequenceRequestHandler(); let sq = ms { let q = VNDetectFaceLandmarksRequest(); try? seq.perform([q], on: pb) }
    let f = try FaceFinder.largest(in: pb).face
    let crop = f == nil ? -1 : ms { _ = FaceAlign.crop(pb, f!.points) }
    print(String(format: "%d: точки %.0f, только рамка %.0f, точки по готовой рамке %.0f, sequence %.0f, кроп %.1f, глаза %.3f", w, lm, rect, given, sq, crop, f?.eyeOpenness ?? -1))
  } } }
