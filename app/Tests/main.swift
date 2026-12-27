// Проверка решения: придуманные последовательности + настоящие кадры зонда (если есть) через настоящую модель.
import Foundation
import ImageIO

var bad = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "ok  " : "FAIL", name); if !ok { bad += 1 } }

func frame(_ t: Double, score: Float?, eyes: Double = 0.3, x: Double = 500, face: Bool = true) -> FrameResult {
    var r = FrameResult(time: t)
    guard face else { return r }
    r.faces = 1; r.usable = score != nil; r.score = score
    r.face = FaceObservation(confidence: 1, box: CGRect(x: x, y: 300, width: 300, height: 300), points: [], eyeOpenness: eyes, yaw: 0, pitch: 0, roll: 0)
    return r
}
/// 15 кадров/с, 3 с; глаза закрыты на кадрах `closed`.
func run(blink: Bool, closed: Range<Int> = 0..<0, _ make: (Int, Double, Double) -> FrameResult) -> Int? {
    var d = UnlockDecider(requireBlink: blink)
    for i in 0..<45 { if d.feed(make(i, Double(i) / 15, closed.contains(i) ? 0.08 : 0.3)) { return i } }
    return nil
}
check(run(blink: false) { _, t, e in frame(t, score: 0.6, eyes: e) } == 2, "владелец без моргания — третий кадр")
check(run(blink: true) { _, t, e in frame(t, score: 0.6, eyes: e) } == nil, "фото владельца не моргает — нет")
check(run(blink: true, closed: 20..<23) { _, t, e in frame(t, score: 0.6, eyes: e) } == 23, "владелец моргнул — да")
check(run(blink: true, closed: 20..<40) { _, t, e in frame(t, score: 0.6, eyes: e) } == nil, "глаза закрыты больше секунды — нет")
check(run(blink: false) { _, t, e in frame(t, score: 0.32, eyes: e) } == nil, "чужой — нет")
check(run(blink: true, closed: 20..<23) { i, t, e in frame(t, score: i < 18 ? 0.6 : 0.1, eyes: e) } == nil, "показали фото, моргнул чужой — нет")
check(run(blink: true, closed: 20..<23) { i, t, e in frame(t, score: i < 26 ? 0.1 : 0.6, eyes: e) } == nil, "моргнул чужой, потом фото — нет")
check(run(blink: true, closed: 20..<23) { i, t, e in frame(t, score: i < 24 ? 0.3 : 0.6, eyes: e, x: i < 24 ? 200 : 900) } == nil, "скачок рамки сбрасывает моргание")
check(run(blink: false) { i, t, e in frame(t, score: i % 9 == 0 ? 0.6 : 0.3, eyes: e) } == nil, "редкие случайные совпадения — нет")
check(run(blink: false) { i, t, e in frame(t, score: nil, eyes: e, face: i % 2 == 0) } == nil, "негодные кадры — нет")

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let framesDir = root.appendingPathComponent("probe/out/frames")
let pipe = FramePipeline(embedder: try FaceEmbedder(modelURL: root.appendingPathComponent("app/Models/FaceEmbedder.mlmodelc")), templates: [])
func load(_ u: URL, _ t: Double) -> FrameResult? {
    guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil), let pb = pixelBuffer(from: i) else { return nil }
    return pipe.process(pb, time: t)
}
func session(_ s: String) -> [FrameResult] {
    let f = ((try? FileManager.default.contentsOfDirectory(at: framesDir.appendingPathComponent(s), includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
    return f.enumerated().compactMap { load($1, Double($0) * 0.33) }
}
// Чужие лица: фото LFW удалены, рядом лежат их эмбеддинги. Сменишь модель или кроп — верни фото (lab/README.md) и удали strangers.bin.
let strangersFile = root.appendingPathComponent("app/Tests/strangers.bin")
let strangers: [[Float]] = {
    if let d = try? Data(contentsOf: strangersFile) {
        let f = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        return stride(from: 0, to: f.count, by: 512).map { Array(f[$0..<$0 + 512]) }
    }
    guard let list = try? String(contentsOf: root.appendingPathComponent("lab/work/lfw.txt"), encoding: .utf8) else { return [] }
    let e = list.split(separator: "\n").filter { $0.hasSuffix("_0.jpg") }.prefix(1500).compactMap { load(URL(fileURLWithPath: String($0)), 0)?.embedding }
    try? e.flatMap { $0 }.withUnsafeBytes { Data($0) }.write(to: strangersFile)
    return e
}()
let a = session("1115-202839"), b = session("1115-203354")
if !a.isEmpty, !b.isEmpty {
    for (name, ref, probe) in [("A→B", a, b), ("B→A", b, a)] {
        pipe.templates = ref.compactMap(\.embedding).suffix(25)
        let s = probe.compactMap(\.embedding).map { e in pipe.templates.map { cosine($0, e) }.max()! }.sorted()
        var d = UnlockDecider(requireBlink: false), when: Double?
        for var r in probe { r.score = r.embedding.map { e in pipe.templates.map { cosine($0, e) }.max()! }; if when == nil, d.feed(r) { when = r.time } }
        print(String(format: "%@: годных кадров %d из %d, сходство мин %.2f мед %.2f, выше порога %d", name, s.count, probe.count, s.first ?? 0, s[s.count / 2], s.filter { $0 >= UnlockDecider.threshold }.count))
        check(when != nil, "\(name): владелец узнан в другой сессии (на \(String(format: "%.1f", when ?? -1)) с записи)")
        let o = probe.filter(\.usable).compactMap { $0.face?.eyeOpenness }
        let m = o.sorted()[o.count / 2]
        print(String(format: "   глаза: медиана %.3f, мин %.3f, макс %.3f, ниже порога закрытия %d", m, o.min()!, o.max()!, o.filter { $0 < m * 0.55 }.count))
        // Чужие лица против тех же эталонов — тем же путём, что в агенте.
        if !strangers.isEmpty {
            let top = strangers.map { e in pipe.templates.map { cosine($0, e) }.max()! }.max()!
            print(String(format: "   чужие: %d человек, макс %.2f", strangers.count, top))
            check(top < UnlockDecider.threshold, "\(name): ни один чужой не выше порога")
        }
    }
    let src = CGImageSourceCreateWithURL(framesDir.appendingPathComponent("1115-203354/00264_c2_base.jpg") as CFURL, nil)!
    let pb = pixelBuffer(from: CGImageSourceCreateImageAtIndex(src, 0, nil)!)!
    func ms(_ f: () -> Void) -> Double { f(); let t = Date(); for _ in 0..<20 { f() }; return Date().timeIntervalSince(t) * 50 }
    let f = try FaceFinder.largest(in: pb).face!, c = FaceAlign.crop(pb, f.points)!
    print(String(format: "мс на кадр 1080p: Vision %.0f, кроп %.0f, модель %.0f", ms { _ = try? FaceFinder.largest(in: pb) },
                 ms { _ = FaceAlign.crop(pb, f.points) }, ms { _ = try? pipe.embedder.embed(c) }))
}
print(bad == 0 ? "ВСЁ ОК" : "ПРОВАЛОВ: \(bad)")
exit(bad == 0 ? 0 : 1)
