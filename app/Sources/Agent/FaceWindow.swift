// Окно с камерой: запись лица и проверка («узнаёт ли, видит ли моргание»). Ничего не разблокирует.

import AVFoundation
import SwiftUI

final class FaceModel: ObservableObject {
    enum Mode { case enroll(append: Bool), test }

    static let steps = ["Смотри прямо в камеру", "Чуть поверни голову влево", "Чуть поверни голову вправо",
                        "Чуть подними подбородок", "Чуть опусти подбородок"]
    static let perStep = 5

    let mode: Mode
    let camera: Camera
    private let pipeline: FramePipeline
    private let onSave: ([[Float]]) -> Bool
    @Published var title = "Включаю камеру…"
    @Published var detail = ""
    @Published var progress = 0.0
    @Published var good = false
    @Published var finished = false

    // Ниже — только на очереди кадров.
    private var taken: [[Float]] = []
    private var lastTaken = 0.0, stepSince: Double?
    private var step = 0, stop = false
    private var decider = UnlockDecider(requireBlink: Unlocker.requireBlink)
    private var passedAt = -10.0

    init(mode: Mode, camera: Camera, pipeline: FramePipeline, onSave: @escaping ([[Float]]) -> Bool) {
        self.mode = mode; self.camera = camera; self.pipeline = pipeline; self.onSave = onSave
    }

    func start() {
        camera.start { [weak self] pb, t in
            guard let self, !self.stop else { return }
            let r = self.pipeline.process(pb, time: t)
            switch self.mode {
            case .enroll(let append): self.enroll(r, append)
            case .test: self.test(r)
            }
        }
    }

    private func show(_ title: String, _ detail: String = "", progress: Double = 0, good: Bool = false, finished: Bool = false) {
        DispatchQueue.main.async {
            self.title = title; self.detail = detail; self.progress = progress; self.good = good; self.finished = finished
        }
    }

    private func enroll(_ r: FrameResult, _ append: Bool) {
        let total = Double(Self.steps.count * Self.perStep)
        let done = Double(taken.count) / total
        guard r.faces == 1 else {
            stepSince = nil
            return show(r.faces == 0 ? "Не вижу лица" : "В кадре должен быть один человек", Self.steps[step], progress: done)
        }
        guard r.usable, let e = r.embedding, let f = r.face else {
            return show("Лицо должно быть в кадре целиком", "Сядь ближе к центру, добавь света", progress: done)
        }
        // Чужие кадры в эталоны не пускаем: ни к уже записанному лицу, ни к снятому в этом проходе.
        if append, let s = r.score, s < 0.3 { return show("Не похоже на записанное лицо", "Для другого человека запиши лицо заново", progress: done) }
        if let first = taken.first, cosine(first, e) < 0.3 { return show("Держи голову ближе к прямому положению", Self.steps[step], progress: done) }
        if stepSince == nil { stepSince = r.time }
        show(Self.steps[step], "Снято \(taken.count) из \(Int(total))", progress: done, good: true)
        // Секунда на то, чтобы человек успел прочитать и повернуться; глаза открыты.
        guard r.time - stepSince! > 1.2, r.time - lastTaken > 0.18, f.eyeOpenness > 0.12 else { return }
        taken.append(e); lastTaken = r.time
        guard taken.count % Self.perStep == 0 else { return }
        step += 1; stepSince = nil
        guard step == Self.steps.count else { return }
        stop = true
        let result = taken
        DispatchQueue.main.async {
            self.camera.stop()
            let ok = self.onSave(result)
            self.show(ok ? "Готово, лицо записано" : "Keychain не принял запись", ok ? "Проверь пунктом «Проверка» в меню" : "Подробности в логе",
                      progress: 1, good: ok, finished: true)
        }
    }

    private func test(_ r: FrameResult) {
        if decider.feed(r) {
            if r.time - passedAt > 2 { Log.w(String(format: "проверка: пройдено, сходство %.2f", r.score ?? 0)) }
            passedAt = r.time
            decider = UnlockDecider(requireBlink: Unlocker.requireBlink)
        }
        guard let f = r.face else { return show("Не вижу лица") }
        guard let s = r.score else { return show("Лицо не целиком в кадре или слишком темно") }
        let info = String(format: "сходство %.2f (нужно %.2f) · глаза %.2f · свет %.0f", s, UnlockDecider.threshold, f.eyeOpenness, r.luma)
        if r.time - passedAt < 2 { return show("Открыл бы", info, progress: Double(max(0, s)), good: true) }
        show(s >= UnlockDecider.threshold ? Unlocker.requireBlink ? "Узнал, теперь моргни" : "Узнаю…" : "Не узнаю", info, progress: Double(max(0, s)))
    }
}

private struct Preview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let l = AVCaptureVideoPreviewLayer(session: session)
        l.videoGravity = .resizeAspectFill
        l.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        v.layer = l; v.wantsLayer = true
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

struct FaceView: View {
    @ObservedObject var model: FaceModel
    let close: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Preview(session: model.camera.session)
                .frame(width: 480, height: 270)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(model.good ? .green : .secondary.opacity(0.4), lineWidth: 3))
            Text(model.title).font(.title3.weight(.semibold))
            Text(model.detail).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            ProgressView(value: min(1, model.progress))
            Button(model.finished ? "Готово" : "Закрыть", action: close).keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .frame(width: 520)
    }
}
