// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import AVFoundation
import CHortator

/// L'établi : la boucle et ses coupes à gauche, la façon de couper à droite. Il prend la place des seize cases.
final class ChopView: NSView {
    static let design = CGSize(width: 778, height: 88)
    let bank: SampleBank
    var chop: Chop? { didSet { replan() } }
    /// La cartouche qui recevra les tranches.
    var set = 0 { didSet { replan() } }
    var onHint: ((String?) -> Void)?
    /// Une nouvelle à lire : le survol ne l'efface pas tout de suite.
    var onSay: ((String) -> Void)?
    var play: ((Data) -> AVAudioPlayer?)?
    var onClose: (() -> Void)?
    /// Garder le son entier, sans le découper.
    var onWhole: (() -> Void)?

    private var slices: [Range<Int>] = [], parts: [Source] = [], plan: (count: Int, hz: Double)?
    private var columns: [Float] = []
    private var player: AVAudioPlayer?, heard: Range<Int>?
    private var drag: Drag?, last = CGPoint.zero, pressed: Button?
    private enum Drag { case cut(Int), knob, tempo }
    enum Button: CaseIterable { case hits, beats, equal, half, double, cancel, whole, store, replay }

    init(_ b: SampleBank) { bank = b; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    func open(_ s: Source) {
        let n = Int(Self.wave.width), x = s.x
        columns = (0..<n).map { i in
            let a = i * x.count / n, b = max(a + 1, (i + 1) * x.count / n)
            return x[min(a, x.count - 1)..<min(b, x.count)].reduce(0) { max($0, abs($1)) }
        }
        chop = Chop(s)
    }
    func close() { stop(); chop = nil; onClose?() }
    func tick() { if let p = player { if !p.isPlaying { stop() }; needsDisplay = true } }
    func stop() { player?.stop(); player = nil; heard = nil; needsDisplay = true }

    private func replan() {
        slices = chop?.slices ?? []
        parts = slices.enumerated().map { chop!.part($1, $0) }
        plan = parts.isEmpty ? nil : bank.plan(parts, in: set)
        needsDisplay = true
    }
    func refresh() { replan() }

    // MARK: géométrie

    private static let wave = CGRect(x: 0, y: 4, width: 490, height: 70), dial = CGRect(x: 730, y: 6, width: 40, height: 40)
    private var scale: CGFloat { bounds.width / Self.design.width }
    private func point(_ e: NSEvent) -> CGPoint { let p = convert(e.locationInWindow, from: nil); return CGPoint(x: p.x / scale, y: p.y / scale) }
    static func box(_ b: Button) -> CGRect {
        switch b {
        case .hits: return CGRect(x: 502, y: 4, width: 70, height: 25)
        case .beats: return CGRect(x: 575, y: 4, width: 70, height: 25)
        case .equal: return CGRect(x: 648, y: 4, width: 70, height: 25)
        case .half: return CGRect(x: 502, y: 33, width: 34, height: 23)
        case .double: return CGRect(x: 684, y: 33, width: 34, height: 23)
        case .cancel: return CGRect(x: 502, y: 61, width: 28, height: 27)
        case .whole: return CGRect(x: 534, y: 61, width: 62, height: 27)
        case .store: return CGRect(x: 600, y: 61, width: 76, height: 27)
        case .replay: return CGRect(x: 680, y: 61, width: 98, height: 27)
        }
    }
    private static let tempo = CGRect(x: 540, y: 33, width: 140, height: 23)
    private func x(_ sample: Int) -> CGFloat { Self.wave.minX + CGFloat(sample) / CGFloat(max(1, chop?.source.x.count ?? 1)) * Self.wave.width }
    private func sample(_ x: CGFloat) -> Int { Int((x - Self.wave.minX) / Self.wave.width * CGFloat(chop?.source.x.count ?? 0)) }
    private func cut(near p: CGPoint) -> Int? {
        guard let c = chop?.cuts, Self.wave.contains(p) else { return nil }
        return c.indices.filter { abs(x(c[$0]) - p.x) < 5 }.min { abs(x(c[$0]) - p.x) < abs(x(c[$1]) - p.x) }
    }
    private func button(_ p: CGPoint) -> Button? { Button.allCases.first { Self.box($0).contains(p) } }

    // MARK: gestes

    override func mouseDown(with e: NSEvent) {
        let p = point(e)
        guard chop != nil, !bank.busy else { return }
        last = p; drag = nil; pressed = button(p)
        if let b = pressed { needsDisplay = true; return press(b) }
        if Self.dial.insetBy(dx: -8, dy: -8).contains(p) { drag = .knob; return }
        if Self.tempo.contains(p) { drag = .tempo; return }
        guard Self.wave.contains(p) else { return }
        if e.clickCount == 2 {
            stop()
            if let i = cut(near: p) { chop!.remove(i) } else { chop!.add(sample(p.x)) }
        } else if let i = cut(near: p) { drag = .cut(i) } else if let r = slices.first(where: { $0.contains(sample(p.x)) }) { listen(r) }
    }
    override func mouseDragged(with e: NSEvent) {
        let p = point(e)
        switch drag {
        case .cut(let i): if i < chop?.cuts.count ?? 0 { chop!.move(i, sample(p.x)) }
        case .knob: turn(Double(last.y - p.y)); last = p
        case .tempo: chop?.setTempo((chop?.tempo ?? 120) + Double(last.y - p.y + p.x - last.x) * 0.1); last = p
        case nil: break
        }
    }
    override func mouseUp(with e: NSEvent) {
        if case .cut(let i) = drag, let s = chop?.cuts[safe: i], abs(point(e).x - last.x) > 1, let r = slices.first(where: { $0.lowerBound == s }) { listen(r) }
        drag = nil; pressed = nil; rest = 0; needsDisplay = true
    }
    override func scrollWheel(with e: NSEvent) {
        let p = point(e), d = Double(e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 0.3 : 2)
        if Self.tempo.contains(p) { chop?.setTempo((chop?.tempo ?? 120) + d * 0.1) } else if Self.dial.insetBy(dx: -8, dy: -8).contains(p) { turn(d) }
    }
    private var rest = 0.0
    /// Le bouton rond : sensibilité, division ou nombre de tranches, selon la méthode.
    private func turn(_ d: Double) {
        guard let c = chop else { return }
        if c.method == .hits { chop!.sensitivity = max(0, min(100, c.sensitivity + d)); return }
        rest += d / 10
        let n = Int(rest)
        guard n != 0 else { return }
        rest -= Double(n)
        if c.method == .equal { chop!.parts = max(2, min(16, c.parts + n)) } else {
            let all = [4, 8, 16], i = all.firstIndex(of: c.division)!
            chop!.division = all[max(0, min(2, i + n))]
        }
    }
    private func press(_ b: Button) {
        switch b {
        case .hits: chop!.method = .hits
        case .beats: chop!.method = .beats
        case .equal: chop!.method = .equal
        case .half: chop!.setTempo(chop!.tempo / 2)
        case .double: chop!.setTempo(chop!.tempo * 2)
        case .cancel: close()
        case .whole: stop(); onWhole?()
        case .store: store(false)
        case .replay: store(true)
        }
    }
    func listen(_ r: Range<Int>) {
        stop()
        guard let s = chop?.source else { return }
        player = play?(SamplesView.wav(s.x[r].map { Int16(max(-32768, min(32767, $0 * 32767))) }, Int(s.hz.rounded())))
        heard = player == nil ? nil : r
    }

    /// Range les tranches, et si on le demande pose le motif qui les rejoue sur la piste choisie.
    func store(_ replay: Bool, _ done: ((String?) -> Void)? = nil) {
        guard let c = chop else { return }
        stop()
        let k = set, n = plan?.count ?? 0, total = slices.count
        func fail(_ s: String) { if let done { done(s) } else { SamplesView.alert("La boucle n'a pas été découpée.", s) } }
        bank.append(parts, to: k) { first, problem in
            if let problem { return fail(problem) }
            let kept = "\(n)\(n < total ? " tranches sur \(total)" : " tranches") dans USR\(k + 1)"
            guard replay else { self.close(); self.onSay?(kept + " · double-clic : sur la piste choisie · ⌘Z annule"); done?(nil); return }
            let p = c.pattern(count: n, first: first), track = hm_state().track + 1
            guard hm_loop_write(UInt32(k), UInt32(p.chop.count), p.chop, p.micro) else { return fail("La machine est occupée.") }
            let start = Date()
            RunLoop.main.add(Timer(timeInterval: 0.02, repeats: true) { t in
                let r = hm_loop_result(), late = Date().timeIntervalSince(start) > 3
                guard r != 0 || late else { return }
                t.invalidate()
                self.close()
                guard r == 1 else { return fail("Les tranches sont rangées, mais la machine refuse le motif pendant que SONG joue.") }
                self.bank.markLoop()
                let bpm = Double(hm_state().bpm)
                self.onSay?("\(kept), rejouées par la piste \(track)" + (abs(bpm - c.tempo) < 0.6 ? "" : String(format: " · boucle à %.0f BPM, projet à %.0f", c.tempo, bpm)) + " · ⌘Z annule")
                done?(nil)
            }, forMode: .common)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseExited(with e: NSEvent) { onHint?(nil) }
    override func mouseMoved(with e: NSEvent) { onHint?(hint(point(e))) }
    private func hint(_ p: CGPoint) -> String {
        if let b = button(p) {
            switch b {
            case .hits: return "couper sur les coups ; le bouton rond règle la sensibilité"
            case .beats: return "couper à chaque 1/4, 1/8 ou 1/16 du tempo"
            case .equal: return "couper en 2 à 16 tranches égales"
            case .half, .double: return "le tempo trouvé est le double, ou la moitié ? corrige-le ici"
            case .cancel: return "ranger l'établi sans rien garder"
            case .whole: return "ajouter le son entier dans une seule case"
            case .store: return "ranger les tranches dans USR\(set + 1), une par case"
            case .replay: return "ranger, et remplacer le motif de la piste \(hm_state().track + 1) par la boucle ; ⌘Z annule"
            }
        }
        if Self.tempo.contains(p) { return "le tempo de la boucle : glisser ou molette pour l'ajuster" }
        if Self.dial.insetBy(dx: -8, dy: -8).contains(p) { return "glisser ou molette : sensibilité, division ou nombre de tranches" }
        if cut(near: p) != nil { return "glisser : déplacer la coupe · double-clic : l'enlever" }
        return "clic : écouter la tranche · double-clic : ajouter une coupe · cartouches à gauche : où ranger"
    }

    // MARK: dessin

    override func draw(_ dirty: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext, let c = chop else { return }
        Ink.black.setFill(); bounds.fill()
        g.saveGState(); g.scaleBy(x: scale, y: scale)
        drawWave(c)
        for b in Button.allCases { drawButton(b, c) }
        Ink.slot.setFill(); let t = NSBezierPath(roundedRect: Self.tempo, xRadius: 4, yRadius: 4); t.fill(); Ink.edge.setStroke(); t.stroke()
        Ink.center(Ink.text(String(format: "%.1f BPM", c.tempo) + (c.whole > 0 ? " · \(c.whole) temps" : ""), 10.5, Ink.orange, bold: true), CGPoint(x: Self.tempo.midX, y: Self.tempo.midY))
        drawDial(c, g)
        g.restoreGState()
    }
    private func drawWave(_ c: Chop) {
        let w = Self.wave, n = plan?.count ?? 0
        Ink.paper.setFill(); NSBezierPath(roundedRect: w, xRadius: 6, yRadius: 6).fill()
        let end = n > 0 && n <= slices.count ? x(slices[n - 1].upperBound) : w.minX, begin = slices.first.map { x($0.lowerBound) } ?? 0
        let at = heard.map { r in r.lowerBound + Int(Double(r.count) * (player.map { $0.duration > 0 ? $0.currentTime / $0.duration : 0 } ?? 0)) }
        for (i, v) in columns.enumerated() {
            let px = w.minX + CGFloat(i), h = max(1, CGFloat(v) * 50)
            let on = heard.map { px >= x($0.lowerBound) && px <= x(at ?? 0) } ?? false
            (on ? Ink.orange : px < begin || px > end ? Ink.c(0x0A0A0A, 0.25) : Ink.black).setFill()
            CGRect(x: px, y: w.minY + 42 - h / 2, width: 0.8, height: h).fill()
        }
        for (i, r) in slices.enumerated() {
            let a = x(r.lowerBound)
            (i < n ? Ink.orange : Ink.c(0xF97316, 0.35)).setFill()
            CGRect(x: a - 0.75, y: w.minY, width: 1.5, height: w.height).fill()
            let label = Ink.text("\(i + 1)", 8, i < n ? Ink.paper : Ink.c(0x0A0A0A, 0.4), bold: true), s = label.size()
            guard x(r.upperBound) - a > s.width + 5 else { continue }
            if i < n { CGRect(x: a, y: w.minY, width: s.width + 5, height: 12).fill() }
            label.draw(at: CGPoint(x: a + 2.5, y: w.minY + 1))
        }
        let ko = Double(parts.prefix(n).reduce(0) { $0 + $1.size(at: plan?.hz ?? 0) }) / 1024
        let line = n == 0 ? "USR\(set + 1) est plein : choisis une autre cartouche" :
            String(format: "%@ → USR%d, cases %d à %d · %.0f kHz · %.0f Ko", n < slices.count ? "\(n) tranches sur \(slices.count)" : "\(n) tranches", set + 1, bank.sets[set].count + 1, bank.sets[set].count + n, (plan?.hz ?? 0) / 1000, ko)
        Ink.text(line, 9.5, n < slices.count ? Ink.orange : Ink.c(0xE8E4DC, 0.7)).draw(at: CGPoint(x: 2, y: 76))
        let name = Ink.text(String(c.source.name.prefix(24)), 9.5, Ink.c(0xE8E4DC, 0.45))
        if name.size().width < 150 { name.draw(at: CGPoint(x: w.maxX - name.size().width - 2, y: 76)) }
    }
    private func drawButton(_ b: Button, _ c: Chop) {
        let r = Self.box(b).offsetBy(dx: 0, dy: pressed == b ? 1.5 : 0), p = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        let chosen = b == .hits && c.method == .hits || b == .beats && c.method == .beats || b == .equal && c.method == .equal, go = b == .store || b == .replay
        let alive = !(go && plan == nil) && !bank.busy
        (chosen ? Ink.paper : b == .replay && alive ? Ink.orange : Ink.cap).setFill(); p.fill()
        Ink.edge.setStroke(); p.stroke()
        let title: String
        switch b {
        case .hits: title = "COUPS"
        case .beats: title = "TEMPS"
        case .equal: title = "ÉGAL"
        case .half: title = "÷2"
        case .double: title = "×2"
        case .cancel: title = "×"
        case .whole: title = "ENTIER"
        case .store: title = "RANGER"
        case .replay: title = "REJOUER"
        }
        Ink.center(Ink.text(title, b == .cancel ? 14 : 10.5, chosen || b == .replay && alive ? Ink.black : Ink.c(0xE8E4DC, alive ? 1 : 0.35), bold: true), CGPoint(x: r.midX, y: r.midY))
    }
    private func drawDial(_ c: Chop, _ g: CGContext) {
        let r = Self.dial, v: Double, text: String
        switch c.method {
        case .hits: v = c.sensitivity / 100; text = "\(Int(c.sensitivity))"
        case .beats: v = c.division == 4 ? 0 : c.division == 8 ? 0.5 : 1; text = "1/\(c.division)"
        case .equal: v = Double(c.parts - 2) / 14; text = "\(c.parts)"
        }
        Ink.tray.setFill(); let o = NSBezierPath(ovalIn: r); o.fill(); Ink.edge.setStroke(); o.lineWidth = 2; o.stroke()
        Ink.cap.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 5, dy: 5)).fill()
        g.saveGState()
        g.translateBy(x: r.midX, y: r.midY); g.rotate(by: (-135 + 270 * CGFloat(v)) * .pi / 180)
        Ink.orange.setFill(); NSBezierPath(roundedRect: CGRect(x: -1.5, y: -r.width / 2 + 1, width: 3, height: 12), xRadius: 1.5, yRadius: 1.5).fill()
        g.restoreGState()
        Ink.center(Ink.text(text, 10, Ink.paper, bold: true), CGPoint(x: r.midX, y: 53))
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
