// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import AVFoundation
import CHortator

/// Le tiroir à samples : trois cartouches à gauche (USR1 à 3), les seize cases de la cartouche choisie à droite.
final class SamplesView: NSView {
    static let design = CGSize(width: 930, height: 88)
    let bank = SampleBank()
    lazy var bench = ChopView(bank)
    private var whole: (() -> Void)?
    var onHint: ((String?) -> Void)?
    /// Une nouvelle à lire : le survol ne l'efface pas tout de suite.
    var onSay: ((String) -> Void)?
    var play: ((Data) -> AVAudioPlayer?)?
    private(set) var set = 0
    private var waves: [[[Float]]] = [[], [], []]
    private var player: AVAudioPlayer?, playing: (Int, Int)?
    private var target: (set: Int, cell: Int?)?       // là où un fichier va tomber

    override init(frame: NSRect) {
        super.init(frame: frame)
        bank.onChange = { [weak self] in self?.refresh() }
        bank.load()
        bench.isHidden = true
        bench.onHint = { [weak self] in self?.onHint?($0) }
        bench.onSay = { [weak self] in self?.onSay?($0) }
        bench.play = { [weak self] in self?.play?($0) }
        bench.onClose = { [weak self] in self?.bench.isHidden = true; self?.needsDisplay = true }
        bench.onWhole = { [weak self] in let w = self?.whole; self?.bench.close(); w?() }
        addSubview(bench)
    }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        bench.frame = CGRect(x: 152 * scale, y: 0, width: ChopView.design.width * scale, height: ChopView.design.height * scale)
    }
    /// Ouvre l'établi. Les tranches iront dans la cartouche affichée si elle est vide, sinon dans une vide, sinon à la suite.
    func open(_ s: Source, whole: @escaping () -> Void) {
        stop()
        self.whole = whole
        if !bank.sets[set].isEmpty, let k = bank.sets.firstIndex(where: \.isEmpty) { set = k }
        bench.set = set
        bench.open(s)
        bench.isHidden = false
        needsDisplay = true
        onSay?("\(s.name) sur l'établi · clic : écouter une tranche · RANGER ou REJOUER quand les coupes te vont")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    private func refresh() {
        waves = bank.sets.map { $0.map { s in
            let pcm = ADPCM.decode(s.data, s.count).pcm
            return (0..<40).map { k in
                let a = k * pcm.count / 40, b = max(a + 1, (k + 1) * pcm.count / 40)
                return Float(pcm[min(a, pcm.count - 1)..<min(b, pcm.count)].reduce(0) { max($0, abs(Int($1))) }) / 32768
            }
        } }
        bench.refresh()
        needsDisplay = true
    }
    func tick() {
        bench.tick()
        if let p = player, !p.isPlaying { player = nil; playing = nil; needsDisplay = true }
        if player != nil { needsDisplay = true }
    }

    // MARK: géométrie

    private var scale: CGFloat { bounds.width / Self.design.width }
    private func point(_ e: NSEvent) -> CGPoint { let p = convert(e.locationInWindow, from: nil); return CGPoint(x: p.x / scale, y: p.y / scale) }
    private func cartridge(_ k: Int) -> CGRect { CGRect(x: 0, y: 4 + CGFloat(k) * 29, width: 140, height: 26) }
    private func cell(_ i: Int) -> CGRect { CGRect(x: 152 + CGFloat(i % 8) * 97.5, y: 4 + CGFloat(i / 8) * 43.5, width: 92.5, height: 40.5) }
    private func cell(at p: CGPoint) -> Int? { (0..<16).first { cell($0).contains(p) } }
    private func cartridge(at p: CGPoint) -> Int? { (0..<3).first { cartridge($0).insetBy(dx: 0, dy: -1.5).contains(p) } }
    private func filled(_ p: CGPoint) -> Int? { cell(at: p).flatMap { $0 < bank.sets[set].count ? $0 : nil } }

    // MARK: gestes

    override func mouseDown(with e: NSEvent) {
        let p = point(e)
        if e.modifierFlags.contains(.control) { return rightMouseDown(with: e) }
        if let k = cartridge(at: p) { set = k; bench.set = k; needsDisplay = true; return }
        guard let i = filled(p) else { return }
        if e.clickCount == 2 { assign(i) } else if e.clickCount == 1 { listen(i) }
    }
    private func assign(_ i: Int) {
        hm_sample_assign(UInt32(set), UInt32(i))
        onSay?("\(bank.sets[set][i].name) est sur la piste \(hm_state().track + 1)")
    }
    /// Le son tel que la machine le joue.
    func listen(_ i: Int) {
        let same = playing.map { $0 == (set, i) } ?? false
        player?.stop(); player = nil; playing = nil
        needsDisplay = true
        guard !same else { return }
        let s = bank.sets[set][i]
        player = play?(SamplesView.wav(ADPCM.decode(s.data, s.count).pcm, Int(s.hz.rounded())))
        playing = player == nil ? nil : (set, i)
    }
    static func wav(_ pcm: [Int16], _ hz: Int) -> Data {
        var d = Data()
        func le(_ v: Int, _ n: Int) { for k in 0..<n { d.append(UInt8(truncatingIfNeeded: v >> (8 * k))) } }
        d.append(contentsOf: Array("RIFF".utf8)); le(36 + 2 * pcm.count, 4); d.append(contentsOf: Array("WAVEfmt ".utf8))
        le(16, 4); le(1, 2); le(1, 2); le(hz, 4); le(2 * hz, 4); le(2, 2); le(16, 2)
        d.append(contentsOf: Array("data".utf8)); le(2 * pcm.count, 4)
        pcm.forEach { le(Int($0), 2) }
        return d
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let p = point(e)
        if let k = cartridge(at: p) {
            onHint?("USR\(k + 1) : \(bank.sets[k].count) sur 16 · reste \(bank.free(k) / 1024) Ko, soit \(String(format: "%.1f", Double(bank.free(k)) * 2 / 44_100)) s en pleine qualité")
        } else if let i = filled(p) {
            let s = bank.sets[set][i]
            onHint?(String(format: "%.2f s à %.0f kHz · clic : écouter · double-clic : sur la piste choisie · clic droit : la suite", s.seconds, s.hz / 1000))
        } else { onHint?("glisse ici un ou plusieurs sons : WAV, AIFF, MP3, M4A…") }
    }
    override func mouseExited(with e: NSEvent) { onHint?(nil) }

    override func rightMouseDown(with e: NSEvent) {
        let p = point(e), m = NSMenu()
        guard !bank.busy else { return }
        func add(_ title: String, _ on: Bool = true, to menu: NSMenu? = nil, _ f: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: on ? #selector(run) : nil, keyEquivalent: "")
            item.target = self; item.representedObject = f; (menu ?? m).addItem(item)
        }
        if let k = cartridge(at: p) {
            add("Vider USR\(k + 1)", !bank.sets[k].isEmpty) { self.empty(k) }
            return NSMenu.popUpContextMenu(m, with: e, for: self)
        }
        guard let i = filled(p) else { return }
        let s = bank.sets[set][i], k = set
        add("Mettre sur la piste \(hm_state().track + 1)") { self.assign(i) }
        m.addItem(.separator())
        add("Renommer…") { self.rename(i) }
        add("Déplacer à gauche", i > 0) { self.edit(k) { $0.swapAt(i, i - 1) } }
        add("Déplacer à droite", i + 1 < bank.sets[k].count) { self.edit(k) { $0.swapAt(i, i + 1) } }
        let lower = Source.rates.filter { $0 < s.hz * 0.95 }, sub = NSMenu(), parent = NSMenuItem(title: "Alléger", action: nil, keyEquivalent: "")
        for r in lower {
            add(String(format: "%.0f kHz : %.1f Ko au lieu de %.1f", r / 1000, Double(s.data.count) / 1024 * r / s.hz, Double(s.data.count) / 1024), to: sub) { self.edit(k) { $0[i] = SampleBank.lighter(s, r) } }
        }
        if !lower.isEmpty { parent.submenu = sub; m.addItem(parent) }
        add("Découper…") { self.open(Source(name: s.name, x: ADPCM.decode(s.data, s.count).pcm.map { Float($0) / 32767 }, hz: s.hz)) {} }
        m.addItem(.separator())
        add("Retirer") { self.remove(i) }
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }
    @objc private func run(_ i: NSMenuItem) { (i.representedObject as? () -> Void)?() }

    private func edit(_ k: Int, _ f: (inout [Sample]) -> Void) {
        var s = bank.sets[k]
        f(&s)
        stop()
        bank.put(k, s) { if let e = $0 { SamplesView.alert("Le jeu n'a pas été changé.", e) } }
    }
    private func stop() { player?.stop(); player = nil; playing = nil }
    private func rename(_ i: Int) {
        let a = NSAlert(), f = NSTextField(string: bank.sets[set][i].name), k = set
        f.frame = CGRect(x: 0, y: 0, width: 200, height: 24)
        a.messageText = "Renommer le son"; a.informativeText = "8 caractères au plus, sans accents."
        a.accessoryView = f
        a.addButton(withTitle: "Renommer"); a.addButton(withTitle: "Annuler")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn, i < bank.sets[k].count else { return }
        edit(k) { $0[i].name = Sample.clean(f.stringValue) }
    }
    private func remove(_ i: Int) {
        if i + 1 < bank.sets[set].count {
            let a = NSAlert()
            a.messageText = "Retirer \(bank.sets[set][i].name) ?"
            a.informativeText = "Les sons suivants avancent d'une case : une piste qui en utilise un jouera son voisin. ⌘Z annule."
            a.addButton(withTitle: "Retirer"); a.addButton(withTitle: "Annuler")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        edit(set) { $0.remove(at: i) }
    }
    private func empty(_ k: Int) {
        let a = NSAlert()
        a.messageText = "Vider USR\(k + 1) ?"
        a.informativeText = "Ses \(bank.sets[k].count) sons quittent la machine. Les pistes de tous les projets qui les utilisent se tairont. ⌘Z annule."
        a.addButton(withTitle: "Vider"); a.addButton(withTitle: "Annuler")
        if a.runModal() == .alertFirstButtonReturn { edit(k) { $0 = [] } }
    }
    static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.runModal()
    }

    // MARK: dépôt (la fenêtre entière le reçoit et le transmet ; p dans les unités du tiroir, nil : ailleurs)

    func dragMoved(_ p: CGPoint?) {
        let t: (Int, Int?) = p.flatMap { cartridge(at: $0) }.map { ($0, nil) } ?? (set, p.flatMap { filled($0) })
        if target?.set != t.0 || target?.cell != t.1 { target = t; needsDisplay = true }
    }
    func dragEnded() { target = nil; needsDisplay = true }
    func drop(_ urls: [URL], _ done: (() -> Void)? = nil) {
        let t = target ?? (set, nil)
        target = nil; set = t.set; bench.set = t.set
        if !bench.isHidden { bench.close() }
        stop(); needsDisplay = true
        onSay?("je prépare \(urls.count) son\(urls.count > 1 ? "s" : "")…")
        // un seul fichier, long et plein de coups : c'est une boucle, elle passe par l'établi
        guard urls.count == 1, t.cell == nil, let url = urls.first else { return add(urls, t, done) }
        DispatchQueue.global(qos: .userInitiated).async {
            let s = try? Source(url, trim: false), loop = s.map { Double($0.x.count) / $0.hz >= 1 && Chop.hits($0.x, $0.hz, 50).count >= 3 } ?? false
            DispatchQueue.main.async {
                guard let s, loop else { return self.add(urls, t, done) }
                self.open(s) { self.add(urls, (self.set, nil), nil) }
                done?()
            }
        }
    }
    private func add(_ urls: [URL], _ t: (set: Int, cell: Int?), _ done: (() -> Void)?) {
        bank.add(urls, to: t.set, at: urls.count == 1 ? t.cell : nil) { [weak self] n, problems in
            if n > 0 { self?.onSay?("\(n) son\(n > 1 ? "s" : "") dans USR\(t.set + 1) · double-clic : sur la piste choisie · ⌘Z annule") } else { self?.onHint?(nil) }
            self?.needsDisplay = true
            done?()
            if !problems.isEmpty, done == nil { SamplesView.alert(n > 0 ? "Des sons n'ont pas été ajoutés." : "Rien n'a été ajouté.", problems.prefix(8).joined(separator: "\n")) }
        }
    }

    // MARK: dessin

    override func draw(_ dirty: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        Ink.black.setFill(); bounds.fill()
        g.saveGState(); g.scaleBy(x: scale, y: scale)
        for k in 0..<3 { drawCartridge(k) }
        if bench.isHidden { for i in 0..<16 { drawCell(i) } }
        g.restoreGState()
    }
    private func drawCartridge(_ k: Int) {
        let r = cartridge(k), on = k == set, hot = target.map { $0.set == k } ?? false
        (on ? Ink.paper : Ink.cap).setFill()
        let p = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5); p.fill()
        (hot ? Ink.orange : Ink.edge).setStroke(); p.lineWidth = hot ? 2.5 : 1; p.stroke()
        Ink.text("USR\(k + 1)", 11, on ? Ink.black : Ink.paper, bold: true).draw(at: CGPoint(x: r.minX + 8, y: r.minY + 6))
        // la jauge : 16 crans, remplis selon la place prise
        let used = Double(SampleSet.bytes(bank.sets[k])) / Double(SampleSet.room[k]), lit = used == 0 ? 0 : max(1, Int((used * 16).rounded()))
        for i in 0..<16 {
            (i < lit ? Ink.orange : on ? Ink.c(0x0A0A0A, 0.18) : Ink.slot).setFill()
            CGRect(x: r.minX + 46 + CGFloat(i) * 5.4, y: r.minY + 8, width: 3.8, height: 10).fill()
        }
    }
    private func drawCell(_ i: Int) {
        let r = cell(i).insetBy(dx: 0.5, dy: 0.5), p = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5), slots = bank.sets[set], number = Ink.text("\(i + 1)", 9, Ink.c(0xE8E4DC, 0.4))
        let into = target.map { $0.set == set && ($0.cell == i || $0.cell == nil && i == slots.count) } ?? false
        guard i < slots.count else {
            (into ? Ink.orange : Ink.edge).setStroke()
            p.setLineDash([3, 3], count: 2, phase: 0); p.lineWidth = into ? 2 : 1; p.stroke()
            return number.draw(at: CGPoint(x: r.minX + 6, y: r.minY + 4))
        }
        Ink.paper.setFill(); p.fill()
        if into { Ink.orange.setStroke(); p.lineWidth = 3; p.stroke() }
        let on = playing.map { $0 == (set, i) } ?? false, at = on ? (player.map { $0.duration > 0 ? $0.currentTime / $0.duration : 0 } ?? 0) : 0
        Ink.text("\(i + 1)", 9, Ink.orange, bold: true).draw(at: CGPoint(x: r.minX + 6, y: r.minY + 4))
        Ink.text(slots[i].name, 9.5, Ink.black, bold: true).draw(at: CGPoint(x: r.minX + 21, y: r.minY + 3.5))
        for (k, v) in waves[set][i].enumerated() {
            let h = max(1, CGFloat(v) * 18), w = (r.width - 12) / 40
            (on && Double(k) / 40 <= at ? Ink.orange : Ink.black).setFill()
            CGRect(x: r.minX + 6 + CGFloat(k) * w, y: r.minY + 27 - h / 2, width: w - 0.6, height: h).fill()
        }
    }
}
