// align <список файлов> <out.bin> <out.tsv> — кропы uint8 112×112×3 подряд и строка на каждый файл.
import Foundation
import ImageIO

@main struct Main {
    static func main() throws {
        let a = CommandLine.arguments
        let files = try String(contentsOfFile: a[1], encoding: .utf8).split(separator: "\n").map(String.init)
        var crops = [Data?](repeating: nil, count: files.count), rows = [String](repeating: "", count: files.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            autoreleasepool {
                var row = "\(files[i])\t0\t0\t0\t0\t0", data: Data?
                if let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: files[i]) as CFURL, nil),
                   let img = CGImageSourceCreateImageAtIndex(s, 0, nil), let pb = pixelBuffer(from: img),
                   let f = try? FaceFinder.largest(in: pb).face, let c = FaceAlign.crop(pb, f.points) {
                    data = Data(c.rgb.map { UInt8(max(0, min(255, $0.rounded()))) })
                    row = "\(files[i])\t1\t\(f.confidence)\t\(f.eyeOpenness)\t\(f.yaw)\t\(c.meanLuma)"
                }
                lock.lock(); crops[i] = data; rows[i] = row; lock.unlock()
            }
        }
        var out = Data()
        for c in crops { out.append(c ?? Data(count: 112 * 112 * 3)) }
        try out.write(to: URL(fileURLWithPath: a[2]))
        try rows.joined(separator: "\n").write(toFile: a[3], atomically: true, encoding: .utf8)
    }
}
