// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import CHortator

// Les verrous de réglage n’en font pas partie : ils ne s’écrivent pas ici.
extension hm_step_t: Equatable {
    public static func == (a: hm_step_t, b: hm_step_t) -> Bool {
        a.on == b.on && a.acc == b.acc && a.slide == b.slide && a.tie == b.tie && a.rat == b.rat && a.cond == b.cond && a.nt == b.nt && a.micro == b.micro
    }
}

/// Une piste, telle que la machine la montre.
struct Lane {
    var model = "", kind = 0, grids = 0, length = 16, division = 2, position = 0
    var newNote: Int8 = 0, muted = false, solo = false, waiting = false
    var steps = [hm_step_t](repeating: hm_step_t(), count: 64)

    init(_ t: hm_track_t) {
        var t = t
        model = withUnsafeBytes(of: &t.model) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        kind = Int(t.kind); grids = Int(t.grids); length = max(1, min(64, Int(t.length))); division = Int(t.division); position = Int(t.position)
        newNote = t.new_note; muted = t.muted; solo = t.solo; waiting = t.mute_waiting
        steps = withUnsafeBytes(of: &t.step) { Array($0.bindMemory(to: hm_step_t.self)) }
    }
}

/// Les probabilités de la machine : l'ordre de son bouton, 0 à 100 %, puis 1-SHOT, 1/2 … 8/8, FILL, !FILL.
enum Chance {
    static let last = 58
    static func position(_ c: UInt8) -> Int { c == 0 ? 20 : c <= 20 ? Int(c) - 1 : min(last, Int(c)) }
    static func code(_ p: Int) -> UInt8 { UInt8(p == 20 ? 0 : p < 20 ? max(0, p) + 1 : min(last, p)) }
    static func text(_ c: UInt8) -> String {
        switch Int(c) {
        case 0: return "100%"
        case 1...20: return "\((Int(c) - 1) * 5)%"
        case 21: return "1-SHOT"
        case 57: return "FILL"
        case 58...: return "!FILL"
        default:
            var i = Int(c) - 22, n = 2
            while i >= n { i -= n; n += 1 }
            return "\(i + 1)/\(n)"
        }
    }
    /// La part de la touche qui s'allume.
    static func level(_ c: UInt8) -> CGFloat { c >= 1 && c <= 20 ? CGFloat(c - 1) / 20 : 1 }
}

/// Le dos de la machine : les huit pistes et leurs pas, à la souris.
final class StepsView: NSView {
    enum Layer: Int, CaseIterable {
        case step, accent, note, chance, roll, shift, tie
        var name: String { ["PAS", "ACCENT", "NOTE", "CHANCE", "ROULÉ", "DÉCALÉ", "LIÉ"][rawValue] }
        var hint: String {
            ["clic : allumer, éteindre ; glisser : peindre ; clic droit : accent",
             "clic : accentuer ; glisser : peindre ; clic droit : enlever",
             "glisser en hauteur : la note du pas ; clic droit : note d'origine",
             "glisser en hauteur : la probabilité, puis 1-SHOT, 1/2 à 8/8, FILL ; clic droit : 100 %",
             "glisser en hauteur : 1 à 4 frappes dans le pas ; clic droit : une seule",
             "glisser de côté : avancer ou retarder la frappe ; clic droit : sur la grille",
             "clic : séparé, glissé, tenu (pistes ACID ; SAMPL : tenu)"][rawValue]
        }
    }
    static let divisions = ["1/4", "1/8", "1/16", "1/32", "8T", "16T", "1/2", "1/1", "2BAR", "4BAR"]
    private static let grid = CGRect(x: 28, y: 116, width: 1144, height: 566), cells = CGRect(x: 238, y: 144, width: 912, height: 528), pitch: CGFloat = 66
    private static let layerTray = CGRect(x: 28, y: 56, width: 1144, height: 50), footTray = CGRect(x: 28, y: 692, width: 1144, height: 50)
    private static let play = CGRect(x: 38, y: 699, width: 96, height: 32)

    var onFlip: (() -> Void)?
    var guestHint: String? { didSet { if guestHint != oldValue { touch(captionBox) } } }
    var problem: String? { didSet { if problem != oldValue { touch(captionBox) } } }
    private(set) var mode = Layer.step { didSet { needsDisplay = true } }
    /// 0 à 3 : seize pas ; 4 : les soixante-quatre.
    private(set) var page = 0 { didSet { needsDisplay = true } }
    private(set) var lanes: [Lane] = []

    private let machine: PanelView, bank: SampleBank
    private var seen = hm_pattern_t(), state = hm_state()
    private struct Cell: Hashable { var track: Int, step: Int }
    private var pending: [Cell: (hm_step_t, Double)] = [:]      // écrit, pas encore relu
    private enum Drag { case paint(Bool), value(Cell, hm_step_t, CGPoint), length(Int, Int) }
    private var drag: Drag?, edit: Edit?, said: (String, Double)?, hover: String?
    private var clipboard: (steps: [hm_step_t], length: Int)?
    private var face: CGImage?, faceScale: CGFloat = 0, timer: Timer?

    /// Un geste entier, pour l'annuler d'un coup.
    private struct Edit { var steps: [Cell: (was: hm_step_t, now: hm_step_t)] = [:], track = 0, length: (was: Int, now: Int)?, division: (was: Int, now: Int)? }

    init(_ machine: PanelView, _ bank: SampleBank) {
        self.machine = machine; self.bank = bank
        super.init(frame: machine.frame)
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in if let self, !self.isHidden { self.refresh() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    // le clavier joue toujours la machine
    override func keyDown(with e: NSEvent) { machine.keyDown(with: e) }
    override func keyUp(with e: NSEvent) { machine.keyUp(with: e) }

    // MARK: ce que dit la machine

    func refresh() {
        var p = hm_pattern_t()
        hm_pattern(&p)
        let s = hm_state(), now = CACurrentMediaTime()
        if s.loaded != state.loaded || s.unsaved != state.unsaved { touch(captionBox) }
        if s.track != state.track { touch(Self.grid) }
        if s.playing != state.playing { touch(Self.footTray); touch(Self.grid) }
        state = s
        if let t = said, now > t.1 { said = nil; touch(captionBox) }
        if p.variation != seen.variation || p.loaded != seen.loaded { pending = [:]; drag = nil; edit = nil }
        if p.variation != seen.variation || p.variations != seen.variations || p.queued != seen.queued || p.song != seen.song || p.loaded != seen.loaded { touch(Self.footTray) }
        if withUnsafeBytes(of: &p.name, { a in withUnsafeBytes(of: &seen.name) { !a.elementsEqual($0) } }) || p.variation != seen.variation || p.loaded != seen.loaded { touch(CGRect(x: 0, y: 0, width: 830, height: 54)) }
        let flash = Int(now * 4) != blink
        if flash { blink = Int(now * 4); if p.queued != 0 { touch(Self.footTray) } }
        let first = lanes.isEmpty, size = MemoryLayout<hm_track_t>.stride
        withUnsafeBytes(of: &p.track) { new in
            withUnsafeBytes(of: &seen.track) { old in
                for k in 0..<8 where first || !pending.isEmpty || (flash && lanes[k].waiting) || !new[k * size..<(k + 1) * size].elementsEqual(old[k * size..<(k + 1) * size]) {
                    var l = Lane(new.load(fromByteOffset: k * size, as: hm_track_t.self))
                    for (c, v) in pending where c.track == k {
                        if l.steps[c.step] == v.0 || now > v.1 { pending[c] = nil } else { l.steps[c.step] = v.0 }
                    }
                    if case .length(k, let n)? = drag { l.length = n }
                    if first { lanes.append(l); continue }
                    let was = lanes[k]
                    lanes[k] = l
                    // le pas joué avance sans cesse : ne redessiner que ses deux touches
                    var a = l, b = was
                    a.position = 0; b.position = 0
                    if a.steps == b.steps, zip(a.steps, b.steps).allSatisfy({ $0.locked == $1.locked }), a.model == b.model, a.kind == b.kind, a.grids == b.grids, a.length == b.length,
                       a.division == b.division, a.muted == b.muted, a.solo == b.solo, a.waiting == b.waiting, !(flash && a.waiting) {
                        for i in [l.position, was.position] { if let r = box(k, i) { touch(r) } }
                    } else { touch(row(k)); touch(Self.footTray) }
                }
            }
        }
        if first { needsDisplay = true }
        seen = p
    }
    private var blink = 0

    private func say(_ s: String) { said = (s, CACurrentMediaTime() + 4); touch(captionBox) }

    // MARK: géométrie

    private var scale: CGFloat { min(bounds.width / PanelView.design.width, bounds.height / PanelView.design.height) }
    private var origin: CGPoint {
        CGPoint(x: (bounds.width - PanelView.design.width * scale) / 2 + PanelView.margin * scale, y: (bounds.height - PanelView.design.height * scale) / 2 + PanelView.margin * scale)
    }
    private func area(_ r: CGRect) -> CGRect {
        CGRect(x: origin.x + r.minX * scale, y: origin.y + r.minY * scale, width: r.width * scale, height: r.height * scale).insetBy(dx: -3, dy: -3)
    }
    private func touch(_ r: CGRect) { setNeedsDisplay(area(r)) }
    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale)
    }
    private let captionBox = CGRect(x: 0, y: Panel.size.height + 6, width: Panel.size.width, height: 36)
    private var start: Int { page == 4 ? 0 : page * 16 }
    private var count: Int { page == 4 ? 64 : 16 }
    private var width: CGFloat { Self.cells.width / CGFloat(count) }
    private func row(_ k: Int) -> CGRect { CGRect(x: Self.grid.minX, y: Self.cells.minY + CGFloat(k) * Self.pitch, width: Self.grid.width, height: Self.pitch) }
    /// La touche d'un pas, si elle est visible.
    func box(_ k: Int, _ i: Int) -> CGRect? {
        guard i >= start, i < start + count else { return nil }
        return CGRect(x: Self.cells.minX + CGFloat(i - start) * width, y: row(k).minY, width: width, height: Self.pitch)
    }
    func layerBox(_ l: Layer) -> CGRect { CGRect(x: 38 + CGFloat(l.rawValue) * 161, y: 63, width: 157, height: 32) }
    func variationBox(_ v: Int) -> CGRect { CGRect(x: 250 + CGFloat(v) * 42, y: 699, width: 38, height: 32) }
    func pageBox(_ p: Int) -> CGRect { CGRect(x: 696 + CGFloat(p) * 94, y: 699, width: 90, height: 32) }
    func muteBox(_ k: Int) -> CGRect { CGRect(x: 118, y: row(k).minY + 34, width: 26, height: 22) }
    func soloBox(_ k: Int) -> CGRect { CGRect(x: 148, y: row(k).minY + 34, width: 26, height: 22) }
    func divisionBox(_ k: Int) -> CGRect { CGRect(x: 178, y: row(k).minY + 34, width: 48, height: 22) }
    /// La poignée de longueur, au bout de la piste.
    func handle(_ k: Int) -> CGRect? {
        let n = lanes[k].length - start
        guard n > 0, n <= count, lanes[k].grids == 0 else { return nil }
        return CGRect(x: Self.cells.minX + CGFloat(n) * width - 3, y: row(k).minY + 3, width: 6, height: Self.pitch - 8)
    }
    private func track(_ p: CGPoint) -> Int? { Self.grid.contains(p) && p.y >= Self.cells.minY && p.y < Self.cells.maxY ? Int((p.y - Self.cells.minY) / Self.pitch) : nil }
    private func cell(_ p: CGPoint) -> Cell? {
        guard let k = track(p), p.x >= Self.cells.minX, p.x < Self.cells.maxX else { return nil }
        return Cell(track: k, step: start + min(count - 1, Int((p.x - Self.cells.minX) / width)))
    }

    // MARK: écrire

    private func open(_ k: Int) -> Bool {
        if seen.song { say("Une SONG joue ou attend : arrête-la pour modifier les pas."); return false }
        if lanes[k].grids != 0 { say("La piste \(k + 1) suit Grids : remets SRC sur STEP pour jouer ses propres pas."); return false }
        return true
    }
    private func write(_ c: Cell, _ v: hm_step_t) {
        let was = lanes[c.track].steps[c.step]
        guard c.step < lanes[c.track].length, v != was else { return }
        hm_step(&seen, UInt32(c.track), UInt32(c.step), v)
        var shown = v
        shown.locked = was.locked
        lanes[c.track].steps[c.step] = shown
        pending[c] = (shown, CACurrentMediaTime() + 0.4)
        let first = edit?.steps[c]?.was ?? was
        edit?.steps[c] = (first, shown)
        if let r = box(c.track, c.step) { touch(r) }
    }
    private func setLength(_ k: Int, _ n: Int) {
        guard n != lanes[k].length else { return }
        hm_length(&seen, UInt32(k), UInt32(n))
        lanes[k].length = n
        touch(row(k))
    }
    /// Le geste est fini : il prend place dans les annulations.
    private func commit() {
        guard var e = edit else { return }
        edit = nil
        e.steps = e.steps.filter { $0.value.was != $0.value.now }
        if let l = e.length, l.was == l.now { e.length = nil }
        if let d = e.division, d.was == d.now { e.division = nil }
        guard !e.steps.isEmpty || e.length != nil || e.division != nil else { return }
        let v = seen.variation, s = seen.loaded
        bank.remember { [weak self] done in
            guard let self else { return done(true) }
            self.refresh()
            guard self.seen.variation == v, self.seen.loaded == s else {
                if s < 0 { return done(true) }
                self.say("Ce changement est dans le projet \(["A", "B", "C", "D"][Int(s) & 3]), variation \(v + 1) : reviens-y pour l'annuler.")
                return done(false)
            }
            if self.seen.song { self.say("Arrête la SONG pour annuler ce changement."); return done(false) }
            let full = max(e.length?.was ?? 0, e.length?.now ?? 0)
            if full > 0 { self.setLength(e.track, full) }       // la machine n'écrit pas au-delà de la longueur
            for (c, x) in e.steps { self.write(c, x.was) }
            if let l = e.length { self.setLength(e.track, l.was) }
            if let d = e.division { hm_division(&self.seen, UInt32(e.track), UInt32(d.was)) }
            self.say("Annulé.")
            done(true)
        }
    }

    private func lit(_ c: Cell) -> hm_step_t {
        var s = lanes[c.track].steps[c.step]
        if !s.on { s.on = true; s.acc = false; s.tie = false; s.nt = lanes[c.track].newNote }
        return s
    }
    private func accent(_ c: Cell, _ on: Bool) {
        let was = lanes[c.track].steps[c.step]
        if !on && !was.on { return }
        var s = lit(c)
        s.acc = on
        write(c, s)
    }
    private func paint(_ c: Cell, _ on: Bool) {
        if mode == .accent { return accent(c, on) }
        let s = lanes[c.track].steps[c.step]
        if s.on != on { write(c, on ? lit(c) : hm_step_t()) }
    }
    private func cycle(_ c: Cell) {
        let k = lanes[c.track].kind
        guard k != Int(HM_PLAIN) else { return say("Seules les pistes ACID et SAMPL peuvent lier leurs pas.") }
        var s = lanes[c.track].steps[c.step]
        if s.tie { s = lit(Cell(track: c.track, step: c.step)); s.tie = false; s.slide = false; s.on = true }
        else if s.slide || k != Int(HM_ACID) { s.slide = false; s.tie = true; s.on = false }
        else { s = lit(c); s.slide = true }
        write(c, s)
        say(describe(c))
    }
    /// La valeur suit la souris depuis l'endroit du clic.
    private func pull(_ c: Cell, _ was: hm_step_t, _ d: CGPoint) {
        var s = was
        func move(_ v: Int, _ px: CGFloat, _ r: ClosedRange<Int>) -> Int { max(r.lowerBound, min(r.upperBound, v + Int((-d.y / px).rounded()))) }
        switch mode {
        case .note:
            let chop = lanes[c.track].kind == Int(HM_CHOP)
            s.nt = Int8(chop ? move(Int(s.nt), 8, 0...15) : move(Int(s.nt), 4, -60...67))
        case .chance: s.cond = Chance.code(move(Chance.position(s.cond), 5, 0...Chance.last))
        case .roll: s.rat = UInt8(move(Int(s.rat), 16, 0...3))
        case .shift: s.micro = Int8(max(-50, min(50, Int(s.micro) + Int((d.x * (page == 4 ? 1 : 100 / width)).rounded()))))
        default: return
        }
        write(c, s)
        say(describe(c))
    }
    private func reset(_ c: Cell) {
        var s = lanes[c.track].steps[c.step]
        switch mode {
        case .step: return accent(c, !(s.on && s.acc))
        case .accent: return accent(c, false)
        case .note: s.nt = 0
        case .chance: s.cond = 0
        case .roll: s.rat = 0
        case .shift: s.micro = 0
        case .tie: s.slide = false; if s.tie { s.tie = false; s.on = true }
        }
        write(c, s)
    }

    // MARK: dire

    private func note(_ s: hm_step_t, _ kind: Int) -> String {
        if kind == Int(HM_CHOP) { return "\(Int(s.nt) + 1)" }
        if kind == Int(HM_ACID) { let n = Int(s.nt) + 60; return ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"][((n % 12) + 12) % 12] + "\(n / 12 - 1)" }
        return s.nt > 0 ? "+\(s.nt)" : "\(s.nt)"
    }
    private func describe(_ c: Cell) -> String {
        let l = lanes[c.track], s = l.steps[c.step]
        var t = ["Piste \(c.track + 1) \(l.model), pas \(c.step + 1)"]
        if c.step >= l.length { return t[0] + " — au-delà de la longueur : tire la poignée crème" }
        if l.grids != 0 { return t[0] + " — motif de Grids, il ne s'édite pas ici" }
        if s.tie { t.append("tenu") } else if !s.on { return t[0] + " — éteint" }
        if s.acc { t.append("accent") }
        if s.nt != 0 || mode == .note || l.kind == Int(HM_ACID) { t.append((l.kind == Int(HM_CHOP) ? "tranche " : "note ") + note(s, l.kind)) }
        if s.cond != 0 || mode == .chance { t.append("chance " + Chance.text(s.cond)) }
        if s.rat != 0 || mode == .roll { t.append("\(s.rat + 1) frappe" + (s.rat > 0 ? "s" : "")) }
        if s.micro != 0 || mode == .shift { t.append("décalé de \(s.micro > 0 ? "+" : "")\(s.micro) %") }
        if s.slide { t.append("glissé vers le suivant") }
        if s.locked { t.append("réglages verrouillés") }
        return t.joined(separator: " · ")
    }
    private func hint(_ p: CGPoint) -> String? {
        if Panel.flip.contains(p) { return "Retourner la machine (⌘L)" }
        for l in Layer.allCases where layerBox(l).contains(p) { return "\(l.name) — \(l.hint)" }
        for v in 0..<8 where variationBox(v).contains(p) { return "Variation \(v + 1)" + (seen.variations >> UInt8(v) & 1 == 1 ? "" : ", vide : elle reprendra le motif en cours") + " — en lecture, elle part à la mesure ; recliquer : au pas suivant" }
        for g in 0..<5 where pageBox(g).contains(p) { return g == 4 ? "Les 64 pas d'un coup" : "Les pas \(g * 16 + 1) à \(g * 16 + 16)" }
        if Self.play.contains(p) { return "PLAY — lecture / arrêt (Espace)" }
        guard let k = track(p), k < lanes.count else { return nil }
        if muteBox(k).contains(p) { return "Couper la piste \(k + 1)" }
        if soloBox(k).contains(p) { return "Écouter la piste \(k + 1) seule" }
        if divisionBox(k).contains(p) { return "La durée d'un pas de la piste \(k + 1)" }
        if let h = handle(k), h.insetBy(dx: -4, dy: 0).contains(p) { return "Longueur de la piste \(k + 1) : \(lanes[k].length) pas — glisser" }
        if let c = cell(p) { return describe(c) }
        return "Piste \(k + 1) — clic : la choisir ; clic droit : copier, coller, vider"
    }

    // MARK: gestes

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        if e.modifierFlags.contains(.control) { return rightMouseDown(with: e) }
        let p = point(e)
        said = nil; touch(captionBox)
        if Panel.flip.contains(p) { onFlip?(); return }
        for l in Layer.allCases where layerBox(l).contains(p) { mode = l; return }
        for v in 0..<8 where variationBox(v).contains(p) {
            if seen.loaded < 0 { say("Enregistre d'abord ce motif dans un projet : les variations y vivent.") } else { hm_variation(UInt32(v)) }
            return
        }
        for g in 0..<5 where pageBox(g).contains(p) { page = g; return }
        if Self.play.contains(p) { hm_button(UInt32(HB_PLAY), true); hm_button(UInt32(HB_PLAY), false); return }
        guard let k = track(p) else { return }
        if muteBox(k).contains(p) { hm_mute(UInt32(k)); return }
        if soloBox(k).contains(p) { hm_solo(UInt32(k)); return }
        if divisionBox(k).contains(p) {
            divisionMenu(k).popUp(positioning: nil, at: CGPoint(x: area(divisionBox(k)).minX, y: area(divisionBox(k)).maxY), in: self)
            return
        }
        if Int(state.track) != k { hm_select(UInt32(k)) }
        let grip: CGFloat = page == 4 ? 0 : 4
        if let h = handle(k), h.insetBy(dx: -grip, dy: 0).contains(p) {
            guard open(k) else { return }
            edit = Edit(track: k, length: (lanes[k].length, lanes[k].length))
            drag = .length(k, lanes[k].length)
            return
        }
        guard let c = cell(p), open(k) else { return }
        guard c.step < lanes[k].length else { return say(describe(c)) }
        edit = Edit(track: k)
        let s = lanes[k].steps[c.step]
        if e.modifierFlags.contains(.shift) { accent(c, !(s.on && s.acc)); return commit() }
        switch mode {
        case .step, .accent:
            let on = mode == .step ? !s.on : !(s.on && s.acc)
            drag = .paint(on); lastPainted = c.step
            paint(c, on)
        case .tie: cycle(c); commit()
        default:
            write(c, lit(c))            // comme sur la machine : tenir un pas éteint l'allume
            drag = .value(c, lanes[k].steps[c.step], p)
            say(describe(c))
        }
    }
    override func mouseDragged(with e: NSEvent) {
        let p = point(e)
        switch drag {
        case .paint(let on)?:
            // tous les pas traversés, même si la souris va vite ; on reste sur la piste du départ
            guard let k = edit?.track else { return }
            let q = CGPoint(x: max(Self.cells.minX, min(Self.cells.maxX - 1, p.x)), y: row(k).midY)
            guard let c = cell(q) else { return }
            let from = lastPainted ?? c.step
            for i in min(from, c.step)...max(from, c.step) where i < lanes[k].length { paint(Cell(track: k, step: i), on) }
            lastPainted = c.step
        case .value(let c, let s, let from)?: pull(c, s, CGPoint(x: p.x - from.x, y: p.y - from.y))
        case .length(let k, _)?:
            let n = max(start + 1, min(start + count, start + Int(((p.x - Self.cells.minX) / width).rounded())))
            drag = .length(k, n)
            setLength(k, n)
            edit?.length?.now = n
            say("Longueur de la piste \(k + 1) : \(n) pas" + (n == start + count && page < 3 ? " — pour aller plus loin, affiche les 64 pas" : ""))
        case nil: break
        }
    }
    private var lastPainted: Int?
    override func mouseUp(with e: NSEvent) { drag = nil; lastPainted = nil; commit() }
    override func rightMouseDown(with e: NSEvent) {
        let p = point(e)
        guard drag == nil, let k = track(p) else { return }
        guard let c = cell(p) else { return NSMenu.popUpContextMenu(laneMenu(k), with: e, for: self) }
        guard open(k), c.step < lanes[k].length else { return }
        edit = Edit(track: k)
        reset(c)
        commit()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { let h = hint(point(e)); if h != hover { hover = h; touch(captionBox) } }
    override func mouseExited(with e: NSEvent) { hover = nil; touch(captionBox) }

    private func item(_ t: String, _ a: Selector, _ tag: Int, _ what: Int = 0) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: a, keyEquivalent: "")
        i.target = self; i.tag = tag; i.representedObject = what
        return i
    }
    private func divisionMenu(_ k: Int) -> NSMenu {
        let m = NSMenu()
        for d in [9, 8, 7, 6, 0, 1, 4, 2, 5, 3] {               // du plus lent au plus rapide
            let i = item(Self.divisions[d], #selector(chooseDivision), k, d)
            i.state = lanes[k].division == d ? .on : .off
            m.addItem(i)
        }
        return m
    }
    @objc private func chooseDivision(_ i: NSMenuItem) { if let d = i.representedObject as? Int { setDivision(i.tag, d) } }
    func setDivision(_ k: Int, _ d: Int) {
        guard open(k) else { return }
        edit = Edit(track: k, division: (lanes[k].division, d))
        hm_division(&seen, UInt32(k), UInt32(d))
        commit()
    }
    private func laneMenu(_ k: Int) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        m.addItem(item("Copier les pas", #selector(copyLane), k))
        m.addItem(item("Coller les pas", #selector(pasteLane), k))
        m.items[1].isEnabled = clipboard != nil
        m.addItem(.separator())
        m.addItem(item("Vider les pas", #selector(clearLane), k))
        return m
    }
    @objc func copyLane(_ i: NSMenuItem) { clipboard = (lanes[i.tag].steps, lanes[i.tag].length); say("Pas de la piste \(i.tag + 1) copiés.") }
    @objc func pasteLane(_ i: NSMenuItem) {
        guard let b = clipboard, open(i.tag) else { return }
        let was = lanes[i.tag].length
        edit = Edit(track: i.tag, length: (was, b.length))
        setLength(i.tag, max(was, b.length))
        for n in 0..<b.length { write(Cell(track: i.tag, step: n), b.steps[n]) }
        setLength(i.tag, b.length)
        commit()
        say("Pas collés sur la piste \(i.tag + 1), longueur comprise. Les verrous de réglage ne sont pas copiés.")
    }
    @objc func clearLane(_ i: NSMenuItem) {
        guard open(i.tag) else { return }
        edit = Edit(track: i.tag)
        for n in 0..<lanes[i.tag].length { write(Cell(track: i.tag, step: n), hm_step_t()) }
        commit()
        say("Piste \(i.tag + 1) vidée. ⌘Z la rend.")
    }

    /// Pour l'image de la documentation : de quoi voir chaque signe.
    func demo(_ l: Int) {
        refresh()
        func set(_ k: Int, _ i: Int, _ f: (inout hm_step_t) -> Void) { var s = lit(Cell(track: k, step: i)); f(&s); write(Cell(track: k, step: i), s) }
        set(0, 0) { $0.acc = true }; set(1, 4) { $0.rat = 2 }; set(2, 2) { $0.cond = 11 }; set(2, 6) { $0.cond = 22 }; set(3, 10) { $0.micro = 25 }
        for (i, n) in [(0, -24), (3, -12), (4, -24), (6, -21), (10, -17), (11, -12)] { set(7, i) { $0.nt = Int8(n) } }
        set(7, 6) { $0.slide = true }; set(7, 12) { $0.tie = true; $0.on = false }
        if lanes[5].grids == 0 { setLength(5, 12) }
        mode = Layer(rawValue: l % 7) ?? .step
        if l >= 7 { page = 4 }
    }

    // MARK: dessin

    override func viewDidChangeBackingProperties() { face = nil; needsDisplay = true }

    override func draw(_ dirty: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext, lanes.count == 8 else { return }
        Ink.black.setFill(); dirty.fill()
        g.saveGState()
        g.translateBy(x: origin.x, y: origin.y)
        g.scaleBy(x: scale, y: scale)
        let px = scale * (window?.backingScaleFactor ?? 2)
        if face == nil || faceScale != px { face = drawFace(px); faceScale = px }
        if let f = face { PanelView.image(f, CGRect(origin: .zero, size: Panel.size), g, smooth: true) }
        if needsToDraw(area(CGRect(x: 0, y: 0, width: 830, height: 54))) { drawTitle() }
        if needsToDraw(area(Self.layerTray)) { for l in Layer.allCases { key(layerBox(l), l.name, lit: l == mode) } }
        if needsToDraw(area(CGRect(x: Self.grid.minX, y: Self.grid.minY, width: Self.grid.width, height: 28))) { drawNumbers() }
        for k in 0..<8 where needsToDraw(area(row(k))) {
            if needsToDraw(area(CGRect(x: 28, y: row(k).minY, width: 206, height: Self.pitch))) { drawHead(k) }
            for i in start..<(start + count) { if let r = box(k, i), needsToDraw(area(r)) { drawStep(k, i, r) } }
            if let h = handle(k), needsToDraw(area(h)) {
                Ink.paper.setFill(); NSBezierPath(roundedRect: h, xRadius: 3, yRadius: 3).fill()
            }
        }
        if needsToDraw(area(Self.footTray)) { drawFoot() }
        if needsToDraw(area(captionBox)) { drawCaption() }
        g.restoreGState()
    }

    private func drawFace(_ px: CGFloat) -> CGImage? {
        let w = Int((Panel.size.width * px).rounded(.up)), h = Int((Panel.size.height * px).rounded(.up))
        guard w > 0, let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        g.translateBy(x: 0, y: CGFloat(h))
        g.scaleBy(x: CGFloat(w) / Panel.size.width, y: -CGFloat(h) / Panel.size.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: true)
        PanelView.drawBody(g)
        PanelView.tray(Self.layerTray, 14); PanelView.tray(Self.grid, 18); PanelView.tray(Self.footTray, 14)
        PanelView.drawFlip("LA MACHINE")
        return g.makeImage()
    }
    private func key(_ r: CGRect, _ text: String, lit: Bool, size: CGFloat = 12, dim: Bool = false) {
        let top = PanelView.cap(r, 7, down: lit, fill: lit ? Ink.orange : Ink.cap)
        Ink.center(Ink.text(text, size, lit ? Ink.black : Ink.c(0xE8E4DC, dim ? 0.35 : 1), bold: true), CGPoint(x: top.midX, y: top.midY))
    }
    private func drawTitle() {
        var n = seen.name
        let name = withUnsafeBytes(of: &n) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        Ink.text("LES PAS", 22, Ink.black, bold: true, kern: 4).draw(at: CGPoint(x: 36, y: 18))
        Ink.orange.setFill(); CGRect(x: 178, y: 25, width: 44, height: 5).fill(); CGRect(x: 178, y: 34, width: 22, height: 5).fill()
        let slot = seen.loaded >= 0 ? "PROJET " + ["A", "B", "C", "D"][Int(seen.loaded) & 3] : "HORS PROJET"
        Ink.text([slot, name, "VARIATION \(seen.variation + 1)"].filter { !$0.isEmpty }.joined(separator: " · "), 12, Ink.black, bold: true, kern: 1).draw(at: CGPoint(x: 244, y: 25))
    }
    private func drawNumbers() {
        for i in start..<(start + count) where count == 16 || i % 4 == 0 {
            let x = Self.cells.minX + (CGFloat(i - start) + 0.5) * width
            Ink.center(Ink.text("\(i + 1)", 10, i % 4 == 0 ? Ink.orange : Ink.c(0xE8E4DC, 0.5), bold: i % 4 == 0), CGPoint(x: x, y: Self.cells.minY - 12))
        }
    }
    private func drawHead(_ k: Int) {
        let l = lanes[k], r = row(k), mine = Int(state.track) == k
        if mine { Ink.orange.setFill(); NSBezierPath(roundedRect: CGRect(x: 36, y: r.minY + 8, width: 4, height: r.height - 18), xRadius: 2, yRadius: 2).fill() }
        Ink.text("\(k + 1)", 26, mine ? Ink.orange : Ink.c(0xE8E4DC, 0.6), bold: true).draw(at: CGPoint(x: 52, y: r.minY + 15))
        Ink.text(l.model, 14, Ink.c(0xE8E4DC, l.muted ? 0.35 : 1), bold: true, kern: 1).draw(at: CGPoint(x: 118, y: r.minY + 9))
        let tag = l.grids != 0 ? "GRIDS" : "\(l.length)", t = Ink.text(tag, 11, l.grids != 0 ? Ink.orange : Ink.c(0xE8E4DC, 0.5))
        t.draw(at: CGPoint(x: 226 - t.size().width, y: r.minY + 11))
        key(muteBox(k), "M", lit: l.waiting ? (blink & 1 == 0) != l.muted : l.muted, size: 11)
        key(soloBox(k), "S", lit: l.solo, size: 11)
        key(divisionBox(k), Self.divisions[min(9, l.division)], lit: false, size: 11)
    }
    private func drawStep(_ k: Int, _ i: Int, _ full: CGRect) {
        let l = lanes[k], s = l.steps[i], big = count == 16, gap: CGFloat = big ? 2.5 : 1, radius: CGFloat = big ? 8 : 3
        let r = CGRect(x: full.minX + gap, y: full.minY + 4, width: full.width - 2 * gap, height: full.height - 12)
        guard i < l.length else {
            Ink.c(0x2A2725, 0.45).setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            return
        }
        let quiet = l.muted || (!l.solo && lanes.contains { $0.solo }), ink = quiet ? Ink.c(0x8A4A1C) : Ink.orange
        let top = PanelView.cap(r, radius, down: false, fill: i % 4 == 0 ? Ink.c(0x403B36) : Ink.cap), inner = top.insetBy(dx: big ? 4 : 1.5, dy: big ? 4 : 2)
        if s.on && !s.tie {
            // la hauteur dit la chance, les fentes disent les frappes, le bandeau crème l'accent
            let h = max(4, inner.height * Chance.level(s.cond)), lit = CGRect(x: inner.minX, y: inner.maxY - h, width: inner.width, height: h)
            ink.setFill(); NSBezierPath(roundedRect: lit, xRadius: radius - 3 > 0 ? radius - 3 : 1, yRadius: radius - 3 > 0 ? radius - 3 : 1).fill()
            if s.acc { Ink.paper.setFill(); CGRect(x: inner.minX, y: lit.minY, width: inner.width, height: min(h, big ? 7 : 6)).fill() }
            Ink.tray.setFill()
            for n in 1..<(Int(s.rat) + 1) where s.rat > 0 {
                CGRect(x: inner.minX + inner.width * CGFloat(n) / CGFloat(s.rat + 1) - (big ? 1.5 : 0.75), y: inner.maxY - min(h, 16), width: big ? 3 : 1.5, height: min(h, 16)).fill()
            }
            if s.micro != 0 || mode == .shift {
                Ink.paper.setFill()
                CGRect(x: inner.midX - 1.5 + CGFloat(s.micro) / 100 * inner.width, y: inner.maxY - (big ? 14 : 10), width: big ? 3 : 2, height: big ? 14 : 10).fill()
            }
        }
        if s.tie { ink.setFill(); CGRect(x: full.minX, y: inner.midY - 4, width: full.width, height: 8).fill() }
        if s.slide {
            let p = NSBezierPath()
            p.move(to: CGPoint(x: inner.maxX - inner.width * 0.45, y: inner.maxY)); p.line(to: CGPoint(x: full.maxX, y: inner.maxY)); p.line(to: CGPoint(x: full.maxX, y: inner.maxY - 16)); p.close()
            Ink.paper.setFill(); p.fill()
        }
        if s.locked { Ink.paper.setFill(); NSBezierPath(ovalIn: CGRect(x: inner.maxX - (big ? 8 : 5), y: inner.minY + (big ? 11 : 9), width: big ? 6 : 4, height: big ? 6 : 4)).fill() }
        if big, let t = label(s, l.kind), s.on || s.tie {
            let low = s.on && Chance.level(s.cond) <= 0.6
            Ink.center(Ink.text(t, t.count > 5 ? 9.5 : 12, low || s.tie ? Ink.paper : Ink.black, bold: true), CGPoint(x: inner.midX, y: low || s.tie ? inner.minY + 10 : inner.midY))
        }
        if state.playing, i == l.position {
            Ink.paper.setStroke()
            let p = NSBezierPath(roundedRect: top.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            p.lineWidth = big ? 3 : 2; p.stroke()
        }
    }
    /// Ce qui s'écrit sur la touche : la valeur de la couche ; sur PAS, seulement ce qui ne se voit pas.
    private func label(_ s: hm_step_t, _ kind: Int) -> String? {
        switch mode {
        case .note: return s.tie ? nil : note(s, kind)
        case .chance: return s.tie ? nil : Chance.text(s.cond)
        case .roll: return s.tie ? nil : "×\(s.rat + 1)"
        case .shift: return s.tie ? nil : s.micro > 0 ? "+\(s.micro)" : "\(s.micro)"
        case .tie: return s.tie ? "TENU" : s.slide ? "GLISSÉ" : nil
        case .step, .accent: return s.tie ? nil : s.cond > 20 ? Chance.text(s.cond) : kind == Int(HM_ACID) || kind == Int(HM_CHOP) || s.nt != 0 ? note(s, kind) : nil
        }
    }
    private func drawFoot() {
        key(Self.play, "PLAY", lit: state.playing)
        Ink.center(Ink.text("VARIATION", 10, Ink.c(0xE8E4DC, 0.6), bold: true, kern: 1), CGPoint(x: 198, y: 716))
        for v in 0..<8 {
            let waits = Int(seen.queued) == v + 1
            key(variationBox(v), "\(v + 1)", lit: waits ? blink & 1 == 0 : Int(seen.variation) == v, dim: seen.variations >> UInt8(v) & 1 == 0)
        }
        Ink.center(Ink.text("PAS", 10, Ink.c(0xE8E4DC, 0.6), bold: true, kern: 1), CGPoint(x: 664, y: 716))
        for g in 0..<5 {
            let used = g == 4 || lanes.contains { $0.length > g * 16 }
            key(pageBox(g), g == 4 ? "LES 64" : "\(g * 16 + 1)-\(g * 16 + 16)", lit: g == page, dim: !used)
        }
    }
    private func drawCaption() {
        let text = said?.0 ?? guestHint ?? hover ?? "\(mode.name) — \(mode.hint)", y = captionBox.minY + 9
        var (right, color) = PanelView.status(state)
        if let p = problem { right = p; color = Ink.orange }
        let t = Ink.text(right, 11.5, color, bold: true)
        t.draw(at: CGPoint(x: captionBox.maxX - 10 - t.size().width, y: y))
        Ink.text(text, 11.5, Ink.c(0xE8E4DC, said == nil && guestHint == nil && hover == nil ? 0.5 : 0.95)).draw(at: CGPoint(x: 10, y: y))
    }
}
