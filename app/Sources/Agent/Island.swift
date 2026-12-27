// Анимация Face ID: чёрный «остров» выезжает из выреза камеры, значок ищет лицо и превращается в галочку.
// Чтобы её было видно на экране блокировки, окно кладётся в отдельное пространство SkyLight выше лок-экрана.
// Это закрытый API: если его нет, анимация видна только на открытом экране, на разблокировку не влияет.

import Cocoa
import SwiftUI

enum IslandPhase: Equatable { case hidden, scanning, blink, success, fail }

/// Четыре уголка рамки; morph 0 → 1 смыкает их в круг.
struct Brackets: Shape {
    var morph: Double
    var animatableData: Double { get { morph } set { morph = newValue } }
    func path(in r: CGRect) -> Path {
        let half = r.width / 2, radius = half * (0.5 + 0.5 * morph), straight = half - radius
        let arm = min(straight, half * 0.14 + straight * morph)
        var p = Path()
        for q in 0..<4 {
            var c = Path()
            c.move(to: CGPoint(x: -half, y: -straight + arm))
            c.addLine(to: CGPoint(x: -half, y: -straight))
            c.addArc(center: CGPoint(x: -straight, y: -straight), radius: radius, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
            c.addLine(to: CGPoint(x: -straight + arm, y: -half))
            p.addPath(c, transform: CGAffineTransform(translationX: r.midX, y: r.midY).rotated(by: Double(q) * .pi / 2))
        }
        return p
    }
}

/// Глаза, нос и улыбка в координатах 0…1. closed — прищур моргания.
struct Features: Shape {
    var closed: Double
    var animatableData: Double { get { closed } set { closed = newValue } }
    func path(in r: CGRect) -> Path {
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        var p = Path()
        let eye = 0.045 * (1 - closed) + 0.002
        for x in [0.31, 0.69] { p.move(to: pt(x, 0.37 - eye)); p.addLine(to: pt(x, 0.37 + eye)) }
        p.move(to: pt(0.52, 0.36)); p.addLine(to: pt(0.52, 0.52))
        p.addQuadCurve(to: pt(0.46, 0.57), control: pt(0.52, 0.57))
        p.move(to: pt(0.34, 0.68)); p.addQuadCurve(to: pt(0.66, 0.68), control: pt(0.5, 0.82))
        return p
    }
}

struct Check: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + 0.29 * r.width, y: r.minY + 0.52 * r.height))
        p.addLine(to: CGPoint(x: r.minX + 0.44 * r.width, y: r.minY + 0.67 * r.height))
        p.addLine(to: CGPoint(x: r.minX + 0.72 * r.width, y: r.minY + 0.35 * r.height))
        return p
    }
}

struct Glyph: View {
    let phase: IslandPhase
    /// Секунды от начала — ими крутится «поиск».
    let time: Double
    private let side = 58.0

    var body: some View {
        let ok = phase == .success, scan = phase == .scanning || phase == .blink
        let style = StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
        // Раз в 1.6 с — короткое закрытие глаз, подсказка моргнуть.
        let cycle = time.truncatingRemainder(dividingBy: 1.6)
        let closed = phase == .blink ? max(0, 1 - abs(cycle - 0.8) / 0.14) : 0
        ZStack {
            Brackets(morph: ok ? 1 : 0).stroke(style: style)
            Features(closed: closed).stroke(style: style)
                .rotation3DEffect(.degrees(scan ? sin(time * 2.6) * 32 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .rotation3DEffect(.degrees(scan ? cos(time * 2.6) * 16 : 0), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
                .opacity(ok ? 0 : 1).scaleEffect(ok ? 0.6 : 1)
            Check().trim(from: 0, to: ok ? 1 : 0).stroke(style: style).opacity(ok ? 1 : 0)
        }
        .foregroundStyle(ok ? Color(red: 0.2, green: 0.84, blue: 0.4) : .white)
        .frame(width: side, height: side)
    }
}

struct IslandView: View {
    let phase: IslandPhase
    let notch: CGSize
    var shake: Double = 0
    var time: Double?

    var body: some View {
        let open = phase != .hidden
        let w = open ? max(notch.width, 150) + 24 : notch.width
        let h = open ? notch.height + 92 + (phase == .blink ? 20 : 0) : notch.height
        ZStack(alignment: .top) {
            UnevenRoundedRectangle(bottomLeadingRadius: open ? 34 : 9, bottomTrailingRadius: open ? 34 : 9, style: .continuous)
                .fill(.black)
            VStack(spacing: 8) {
                TimelineView(.animation(paused: !(phase == .scanning || phase == .blink))) { c in
                    Glyph(phase: phase, time: time ?? c.date.timeIntervalSinceReferenceDate)
                }
                if phase == .blink {
                    Text("Моргни").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75)).transition(.opacity)
                }
            }
            .padding(.top, notch.height + 12)
            .modifier(Shake(amount: shake))
            .opacity(open ? 1 : 0).scaleEffect(open ? 1 : 0.4, anchor: .top)
        }
        .frame(width: w, height: h)
        .clipped()
        // Без выреза закрытый остров — полоска у края: прячем.
        .opacity(open || notch.height > 0 ? 1 : 0)
        .frame(width: 320, height: 200, alignment: .top)
    }
}

struct Shake: GeometryEffect {
    var amount: Double
    var animatableData: Double { get { amount } set { amount = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 9 * sin(amount * .pi * 6), y: 0))
    }
}

final class IslandModel: ObservableObject {
    @Published var phase = IslandPhase.hidden
    @Published var shake = 0.0
}

private struct IslandHost: View {
    @ObservedObject var model: IslandModel
    let notch: CGSize
    var body: some View { IslandView(phase: model.phase, notch: notch, shake: model.shake) }
}

/// Все вызовы — с main.
final class Island {
    private let model = IslandModel()
    private var window: NSWindow?
    private var generation = 0

    func show(_ p: IslandPhase) {
        if p == .hidden { return hide(after: 0) }
        if window == nil { open() }
        guard model.phase != p else { return }
        generation += 1
        withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) { model.phase = p }
        switch p {
        case .success: hide(after: 1.2)
        case .fail:
            model.shake = 0
            withAnimation(.linear(duration: 0.45)) { model.shake = 1 }
            hide(after: 0.8)
        default: break
        }
    }

    private func hide(after s: Double) {
        guard window != nil else { return }
        generation += 1
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + s) {
            guard g == self.generation else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { self.model.phase = .hidden }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard g == self.generation else { return }
                self.window?.orderOut(nil); self.window = nil
            }
        }
    }

    private func open() {
        // Экран с вырезом, иначе — первый.
        guard let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first else { return }
        var notch = CGSize(width: 160, height: 0)
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea { notch = CGSize(width: r.minX - l.maxX, height: s.safeAreaInsets.top) }
        let size = CGSize(width: 320, height: 200)
        let w = NSPanel(contentRect: NSRect(x: s.frame.midX - size.width / 2, y: s.frame.maxY - size.height, width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.ignoresMouseEvents = true; w.isReleasedWhenClosed = false; w.hidesOnDeactivate = false
        w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.contentView = NSHostingView(rootView: IslandHost(model: model, notch: notch))
        w.orderFrontRegardless()
        LockSpace.shared?.add(w)
        window = w
    }
}

/// Пространство SkyLight поверх экрана блокировки.
private final class LockSpace {
    static let shared = LockSpace()
    private typealias Conn = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias Level = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias Show = @convention(c) (Int32, CFArray) -> Int32
    private typealias Add = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32
    private let conn: Int32, space: Int32, addFn: Add

    private init?() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
              let a = dlsym(h, "SLSMainConnectionID"), let b = dlsym(h, "SLSSpaceCreate"), let c = dlsym(h, "SLSSpaceSetAbsoluteLevel"),
              let d = dlsym(h, "SLSShowSpaces"), let e = dlsym(h, "SLSSpaceAddWindowsAndRemoveFromSpaces")
        else { Log.w("анимация: SkyLight недоступен, на блокировке её не будет"); return nil }
        conn = unsafeBitCast(a, to: Conn.self)()
        space = unsafeBitCast(b, to: Create.self)(conn, 1, 0)
        addFn = unsafeBitCast(e, to: Add.self)
        let l = unsafeBitCast(c, to: Level.self)(conn, space, 400)
        let s = unsafeBitCast(d, to: Show.self)(conn, [space] as CFArray)
        Log.w("анимация: пространство \(space), уровень \(l), показ \(s)")
    }

    func add(_ w: NSWindow) { _ = addFn(conn, space, [w.windowNumber] as CFArray, 7) }
}
