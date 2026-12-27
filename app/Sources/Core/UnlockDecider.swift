// Решение «открывать или нет» по потоку кадров. Без камеры и UI — проверяется тестами (Tests/main.swift).

import Foundation

/// Моргание: открытость глаз упала относительно своей же медианы и вернулась.
struct BlinkDetector {
    private var open: [Double] = []
    private var closedSince: Double?
    private var closedFrames = 0

    var baseline: Double? {
        guard open.count >= 5 else { return nil }
        return open.sorted()[open.count / 2]
    }

    mutating func feed(_ t: Double, _ openness: Double) -> Bool {
        guard let base = baseline else { open.append(openness); return false }
        if openness < base * 0.55 {
            if closedSince == nil { closedSince = t }
            closedFrames += 1
            return false
        }
        if let s = closedSince {
            // Между порогами — веко ещё движется, ждём.
            guard openness > base * 0.75 else { return false }
            let dt = t - s
            closedSince = nil
            defer { closedFrames = 0 }
            return dt > 0.03 && dt < 0.8
        }
        open.append(openness)
        if open.count > 20 { open.removeFirst() }
        return false
    }
}

struct UnlockDecider {
    /// Замер в lab/bench.py: чужие не выше 0.32, свои в другой сессии — медиана 0.64.
    static let threshold: Float = 0.45
    static let framesNeeded = 3

    let requireBlink: Bool
    private(set) var bestScore: Float = -1
    private(set) var blinked = false
    private(set) var sawFace = false
    /// Годные кадры последних двух секунд: время и узнан ли.
    private var recent: [(t: Double, match: Bool)] = []
    private var matches: Int { recent.filter(\.match).count }
    private var blinkAt: Double?
    private var blink = BlinkDetector()
    private var last: (t: Double, box: CGRect)?

    init(requireBlink: Bool) { self.requireBlink = requireBlink }

    private mutating func reset() {
        recent = []; blinkAt = nil; blinked = false; blink = BlinkDetector()
    }

    /// true — это владелец, и он живой.
    mutating func feed(_ r: FrameResult) -> Bool {
        guard let f = r.face else {
            if let l = last, r.time - l.t > 0.6 { reset(); last = nil }
            return false
        }
        // Лицо подменили (скачок рамки или разрыв) — копим доказательства заново.
        if let l = last {
            let jump = hypot(f.box.midX - l.box.midX, f.box.midY - l.box.midY)
            let ratio = f.box.width / max(1, l.box.width)
            if r.time - l.t > 0.6 || jump > l.box.width * 0.5 || ratio > 1.5 || ratio < 0.67 { reset() }
        }
        last = (r.time, f.box)
        guard r.usable, let s = r.score else { return false }
        sawFace = true
        bestScore = max(bestScore, s)
        if s < 0.2 { reset(); return false }
        recent.removeAll { r.time - $0.t > 2 }
        recent.append((r.time, s >= Self.threshold))
        // Моргание засчитываем только лицу, которое уже узнано.
        if blink.feed(r.time, f.eyeOpenness), matches >= 2 { blinkAt = r.time; blinked = true }
        if let b = blinkAt, r.time - b > 3 { blinkAt = nil; blinked = false }
        guard s >= Self.threshold, matches >= Self.framesNeeded,
              matches * 2 > recent.count else { return false }
        return !requireBlink || blinkAt != nil
    }
}
