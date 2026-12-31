// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import CHortator

final class Disk {
    let url: URL, date: Date
    var project: Project?, problem: String?
    init(_ u: URL, _ d: Date) { url = u; date = d }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// Le tiroir à projets : les quatre emplacements de la machine à gauche, les projets gardés à droite, en disquettes.
final class ProjectsView: NSView, NSDraggingSource {
    static let design = CGSize(width: 930, height: 88)
    private static let tile = CGSize(width: 128, height: 84), gap: CGFloat = 9, first: CGFloat = 152
    static let letters = ["A", "B", "C", "D"]

    let bank: SampleBank
    var onHint: ((String?) -> Void)?, onSay: ((String) -> Void)?
    /// Les questions, remplacées pendant les vérifications. Rend le rang du bouton, et l'emplacement choisi s'il y a un menu.
    var ask: (_ title: String, _ text: String, _ buttons: [String], _ slot: Int?) -> (Int, Int) = ProjectsView.question
    private(set) var slot = 0, disks: [Disk] = [], busy = false
    private var slots = [hm_slot_t](repeating: hm_slot_t(), count: 4), state = hm_state(), seen: String?
    private var scroll: CGFloat = 0, pressed: (disk: Disk?, at: CGPoint)?, dragged = false, target: Int?
    private let reading = DispatchQueue(label: "hortator.projets", qos: .userInitiated)

    init(_ b: SampleBank) { bank = b; super.init(frame: .zero); reload(); tick() }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    func tick() {
        let s = hm_state()
        if s.loaded != state.loaded, s.loaded >= 0 { slot = Int(s.loaded) }
        state = s
        hm_slots(&slots)
        let now = "\(slot) \(s.loaded) \(s.unsaved) " + slots.map { "\($0.filled)\($0.bpm)\($0.sets)" + Project.text($0.name) }.joined()
        if now != seen { if seen == nil, s.loaded >= 0 { slot = Int(s.loaded) }; seen = now; needsDisplay = true }
    }
    static func isProject(_ u: URL) -> Bool { [Project.type, "json"].contains(u.pathExtension.lowercased()) }

    // MARK: les fichiers

    func reload() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: Project.folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        let old = Dictionary(disks.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        disks = files.filter(Self.isProject).map { u in
            let d = (try? u.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
            if let k = old[u.path], k.date == d { return k }
            return Disk(u, d)
        }.sorted { ($0.date, $0.name) > ($1.date, $1.name) }
        for d in disks where d.project == nil && d.problem == nil {
            reading.async { [weak self] in
                let r = Result { try Project(d.url) }
                DispatchQueue.main.async {
                    switch r { case .success(let p): d.project = p; case .failure(let e): d.problem = e.localizedDescription }
                    self?.needsDisplay = true
                }
            }
        }
        clampScroll(); needsDisplay = true
    }
    private func label(_ s: Int) -> String { let n = Project.text(slots[s].name); return Self.letters[s] + (n.isEmpty ? "" : " (\(n))") }
    private func fail(_ title: String, _ text: String) { busy = false; needsDisplay = true; onHint?(nil); _ = ask(title, text, ["OK"], nil) }

    /// Garde un emplacement dans un fichier. `done` : le fichier, neuf ou déjà là.
    func keep(_ s: Int, _ done: ((URL?) -> Void)? = nil) {
        guard !busy, !bank.busy else { done?(nil); return }
        busy = true
        Project.read(s, kits: bank.sets) { [weak self] p, e in
            guard let self else { return }
            guard let p else {
                self.fail("Rien n'a été gardé.", e ?? "L'emplacement \(Self.letters[s]) est vide. Enregistre d'abord ton motif sur la machine, avec sa touche SAVE.")
                done?(nil); return
            }
            self.busy = false
            if let d = self.disks.first(where: { $0.project?.same(p) == true }), FileManager.default.fileExists(atPath: d.url.path) {
                self.onSay?("le projet \(Self.letters[s]) est déjà gardé, tel quel : « \(d.name) »")
                done?(d.url); return
            }
            do {
                try FileManager.default.createDirectory(at: Project.folder, withIntermediateDirectories: true)
                let base = Project.fileName(p.info.name).isEmpty ? "Projet \(Self.letters[s])" : Project.fileName(p.info.name)
                func at(_ n: String) -> URL { Project.folder.appendingPathComponent(n).appendingPathExtension(Project.type) }
                var url = at(base)
                if FileManager.default.fileExists(atPath: url.path) {
                    let r = self.ask("« \(base) » existe déjà.", "Tu peux garder les deux, ou remplacer l'ancien : il ira à la corbeille.", ["Garder les deux", "Remplacer", "Annuler"], nil).0
                    if r == 2 { done?(nil); return }
                    if r == 1 { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } else {
                        var n = 2
                        while FileManager.default.fileExists(atPath: at("\(base) \(n)").path) { n += 1 }
                        url = at("\(base) \(n)")
                    }
                }
                try p.encoded().write(to: url, options: .withoutOverwriting)
                self.scroll = 0
                self.reload()
                let kits = p.samples.keys.sorted().map { "USR\($0 + 1)" }.joined(separator: ", ")
                self.onSay?("gardé : « \(url.deletingPathExtension().lastPathComponent) »" + (kits.isEmpty ? "" : ", avec les samples de \(kits)"))
                done?(url)
            } catch { self.fail("Le projet n'a pas pu être gardé.", error.localizedDescription); done?(nil) }
        }
    }

    /// Ouvre un fichier dans un emplacement ; `choose` : l'emplacement est demandé.
    func open(_ url: URL, in wanted: Int, choose: Bool = false, _ done: ((Bool) -> Void)? = nil) {
        guard !busy, !bank.busy else { done?(false); return }
        let p: Project
        do { p = try Project(url) } catch { fail("« \(url.lastPathComponent) » n'a pas été ouvert.", error.localizedDescription); done?(false); return }
        busy = true
        let title = url.deletingPathExtension().lastPathComponent
        var s = wanted
        if choose {
            let (r, k) = ask("Ouvrir « \(title) »", "Dans quel emplacement de la machine ?", ["Ouvrir", "Annuler"], (0..<4).first { !slots[$0].filled } ?? wanted)
            if r != 0 { busy = false; done?(false); return }
            s = k
        }
        // ce qui s'y trouve : redemandé seulement s'il n'est gardé nulle part
        Project.read(s, kits: bank.sets) { [weak self] was, e in
            guard let self else { return }
            func stop() { self.busy = false; self.needsDisplay = true; done?(false) }
            if let e { self.fail("« \(title) » n'a pas été ouvert.", e); done?(false); return }
            if let was, !was.same(p), !self.disks.contains(where: { $0.project?.same(was) == true }) {
                switch self.ask("Remplacer le projet \(self.label(s)) ?", "Il n'est gardé dans aucun fichier. ⌘Z peut le rendre, tant que l'app reste ouverte.", ["Le garder, puis ouvrir", "Remplacer", "Annuler"], nil).0 {
                case 0:
                    self.busy = false
                    return self.keep(s) { u in if u == nil { done?(false) } else { self.open(url, in: s, done) } }
                case 1: break
                default: return stop()
                }
            }
            // ses samples : la machine n'a que trois jeux, communs aux quatre projets
            var kits: [(Int, [Sample])] = []
            let theirs = p.samples.sorted { $0.key < $1.key }.map { ($0.key, SampleSet.parse($0.value)) }.filter { $0.1 != self.bank.sets[$0.0] }
            let clash = theirs.filter { !self.bank.sets[$0.0].isEmpty }.map { $0.0 }
            if clash.isEmpty { kits = theirs } else {
                let names = clash.map { "USR\($0 + 1)" }.joined(separator: " et ")
                let users = (0..<4).filter { k in k != s && self.slots[k].filled && !Project.bits(self.slots[k].sets).isDisjoint(with: clash) }.map { Self.letters[$0] }
                let text = "La machine a déjà d'autres sons dans \(names)" + (users.isEmpty ? "." : ", utilisés par \(users.count > 1 ? "les projets" : "le projet") \(users.joined(separator: ", ")).")
                switch self.ask("« \(title) » vient avec ses samples.", text + " ⌘Z annule.", ["Prendre ceux du fichier", "Garder ceux de la machine", "Annuler"], nil).0 {
                case 0: kits = theirs
                case 1: kits = theirs.filter { !clash.contains($0.0) }
                default: return stop()
                }
            }
            let before = Int(hm_state().loaded)
            Project.write(p, to: s, load: s) { loaded, e in
                if let e { self.fail("« \(title) » n'a pas été ouvert.", e); done?(false); return }
                self.bank.replace(kits, back: { back in self.giveBack(was, s, p, before, back) }) { e in
                    self.busy = false
                    self.slot = s; self.needsDisplay = true
                    if let e { self.fail("Le projet est ouvert, mais pas tous ses samples.", e) } else {
                        self.onSay?("« \(title) » est dans l'emplacement \(Self.letters[s])" + (loaded ? "" : ", pas encore chargé : l'écran de la machine dit pourquoi") + " · ⌘Z annule")
                        let missing = p.info.sets.filter { p.samples[$0] == nil && self.bank.sets[$0].isEmpty }.sorted().map { "USR\($0 + 1)" }
                        if !missing.isEmpty { self.onSay?("« \(title) » est ouvert, mais ses samples \(missing.joined(separator: ", ")) ne sont pas dans le fichier : leurs pistes se taisent") }
                    }
                    done?(e == nil)
                }
            }
        }
    }
    /// ⌘Z : l'emplacement redevient ce qu'il était, sauf si on y a travaillé depuis et qu'on y tient.
    private func giveBack(_ was: Project?, _ s: Int, _ opened: Project, _ before: Int, _ done: @escaping (Bool) -> Void) {
        guard !busy else { return done(false) }
        busy = true
        Project.read(s, kits: [[], [], []]) { [weak self] now, e in
            guard let self else { return }
            func end(_ ok: Bool) { self.busy = false; self.needsDisplay = true; done(ok) }
            if let e { self.fail("L'annulation n'a pas eu lieu.", e); return done(false) }
            var plain = opened; plain.samples = [:]
            var there = now; there?.samples = [:]
            if there?.same(plain) != true, self.ask("Le projet \(Self.letters[s]) a changé depuis son ouverture.", "Annuler l'ouverture perdrait ces changements.", ["Garder les changements", "Annuler l'ouverture"], nil).0 == 0 { return end(false) }
            Project.write(was, to: s, load: before >= 0 ? before : nil) { _, e in
                if let e { self.fail("L'annulation n'a pas eu lieu.", e); return done(false) }
                self.onSay?("l'emplacement \(Self.letters[s]) est redevenu comme avant")
                end(true)
            }
        }
    }

    static func question(_ title: String, _ text: String, _ buttons: [String], _ slot: Int?) -> (Int, Int) {
        let a = NSAlert(), menu = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 260, height: 26))
        a.messageText = title; a.informativeText = text
        buttons.forEach { a.addButton(withTitle: $0) }
        if let slot {
            var all = [hm_slot_t](repeating: hm_slot_t(), count: 4)
            hm_slots(&all)
            for (i, s) in all.enumerated() { let n = Project.text(s.name); menu.menu?.addItem(withTitle: letters[i] + " : " + (!s.filled ? "vide" : n.isEmpty ? "sans nom" : n), action: nil, keyEquivalent: "") }
            menu.selectItem(at: slot)
            a.accessoryView = menu
        }
        return (a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue, menu.indexOfSelectedItem)
    }

    // MARK: géométrie

    private var scale: CGFloat { bounds.width / Self.design.width }
    private func point(_ e: NSEvent) -> CGPoint { let p = convert(e.locationInWindow, from: nil); return CGPoint(x: p.x / scale, y: p.y / scale) }
    func plate(_ s: Int) -> CGRect { CGRect(x: 0, y: 4 + CGFloat(s) * 21.6, width: 140, height: 19.2) }
    private func plate(at p: CGPoint) -> Int? { (0..<4).first { plate($0).insetBy(dx: 0, dy: -1.2).contains(p) } }
    private var shelf: CGRect { CGRect(x: Self.first, y: 0, width: Self.design.width - Self.first, height: Self.design.height) }
    /// La place i : 0 est la disquette vierge.
    func box(_ i: Int) -> CGRect { CGRect(x: Self.first + CGFloat(i) * (Self.tile.width + Self.gap) - scroll, y: 4, width: Self.tile.width, height: Self.tile.height - 1) }
    private func disk(at p: CGPoint) -> Disk? { shelf.contains(p) ? disks.indices.first { box($0 + 1).contains(p) }.map { disks[$0] } : nil }
    private func blank(_ p: CGPoint) -> Bool { shelf.contains(p) && box(0).contains(p) }
    private func clampScroll() { scroll = max(0, min(scroll, CGFloat(disks.count + 1) * (Self.tile.width + Self.gap) - Self.gap - shelf.width)) }

    // MARK: gestes

    override func mouseDown(with e: NSEvent) {
        let p = point(e)
        if e.modifierFlags.contains(.control) { return rightMouseDown(with: e) }
        dragged = false; pressed = nil
        if let s = plate(at: p) { slot = s; needsDisplay = true; return }
        if let d = disk(at: p) {
            if e.clickCount == 2 { open(d.url, in: slot) } else { pressed = (d, p) }
        } else if blank(p) { pressed = (nil, p); needsDisplay = true }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let (d, at) = pressed, let d, !dragged, hypot(point(e).x - at.x, point(e).y - at.y) > 5, let i = disks.firstIndex(where: { $0 === d }) else { return }
        dragged = true
        let item = NSDraggingItem(pasteboardWriter: d.url as NSURL), r = box(i + 1)
        let f = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
        item.setDraggingFrame(f, contents: NSImage(size: f.size, flipped: true) { [weak self] _ in
            guard let self, let g = NSGraphicsContext.current?.cgContext else { return false }
            g.scaleBy(x: self.scale, y: self.scale)
            self.drawDisk(d, CGRect(origin: .zero, size: r.size))
            return true
        })
        beginDraggingSession(with: [item], event: e, source: self)
    }
    override func mouseUp(with e: NSEvent) {
        if let (d, _) = pressed, !dragged {
            if let d { onSay?(describe(d)) } else if blank(point(e)) { keep(slot) }
        }
        pressed = nil; needsDisplay = true
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { pressed = nil; needsDisplay = true }
    private func describe(_ d: Disk) -> String {
        guard let i = d.project?.info else { return d.problem ?? "lecture…" }
        return i.models.joined(separator: " ") + (i.variations > 1 ? " · \(i.variations) variations" : "") + " · double-clic : ouvrir dans \(Self.letters[slot])"
    }

    override func scrollWheel(with e: NSEvent) {
        let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
        scroll -= e.hasPreciseScrollingDeltas ? d : d * 30
        clampScroll(); needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let p = point(e)
        if let s = plate(at: p) {
            onHint?("emplacement \(label(s))" + (slots[s].filled ? " · \(slots[s].bpm) BPM" : " : vide") + (state.unsaved >> UInt32(s) & 1 == 1 ? " · modifié" : "") + " · glisse une disquette dessus pour l'ouvrir ici")
        } else if blank(p) { onHint?("garder le projet \(Self.letters[slot]) et ses samples dans un fichier (⇧⌘S)") } else if disk(at: p) != nil {
            onHint?("double-clic : ouvrir dans \(Self.letters[slot]) · glisser : sur un emplacement, ou vers le Finder · clic droit : la suite")
        } else { onHint?(nil) }
    }
    override func mouseExited(with e: NSEvent) { onHint?(nil) }

    override func rightMouseDown(with e: NSEvent) {
        guard let d = disk(at: point(e)), !busy else { return }
        let m = NSMenu()
        func add(_ title: String, _ f: @escaping () -> Void) {
            let i = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
            i.target = self; i.representedObject = f; m.addItem(i)
        }
        for s in 0..<4 { add("Ouvrir dans \(label(s))" + (slots[s].filled ? "" : " (vide)")) { self.open(d.url, in: s) } }
        m.addItem(.separator())
        add("Renommer…") { self.rename(d) }
        add("Montrer dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([d.url]) }
        add("Mettre à la corbeille") { self.attempt("Le projet n'a pas pu être mis à la corbeille.") { try FileManager.default.trashItem(at: d.url, resultingItemURL: nil) } }
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }
    @objc private func run(_ i: NSMenuItem) { (i.representedObject as? () -> Void)?() }
    private func rename(_ d: Disk) {
        let a = NSAlert(), f = NSTextField(string: d.name)
        f.frame = CGRect(x: 0, y: 0, width: 320, height: 24)
        a.messageText = "Renommer le fichier"; a.informativeText = "Le nom affiché par la machine ne change pas."
        a.accessoryView = f
        a.addButton(withTitle: "Renommer"); a.addButton(withTitle: "Annuler")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let n = Project.fileName(f.stringValue)
        guard !n.isEmpty, n != d.name else { return }
        attempt("Le fichier n'a pas pu être renommé.") { try FileManager.default.moveItem(at: d.url, to: d.url.deletingLastPathComponent().appendingPathComponent(n).appendingPathExtension(d.url.pathExtension)) }
    }
    private func attempt(_ title: String, _ f: () throws -> Void) {
        do { try f() } catch { _ = ask(title, error.localizedDescription, ["OK"], nil) }
        reload()
    }

    // MARK: dépôt (p dans les unités du tiroir) ; mine : une disquette de l'étagère, qui ne s'ouvre que sur un emplacement

    func dragMoved(_ p: CGPoint?, mine: Bool) -> Bool {
        let t = p.flatMap { plate(at: $0) } ?? (mine ? nil : slot)
        if t != target { target = t; needsDisplay = true }
        return t != nil && !busy
    }
    func dragEnded() { target = nil; needsDisplay = true }
    /// Le dépôt est accepté : l'emplacement visé devient l'emplacement choisi.
    func settle() { slot = target ?? slot; target = nil; needsDisplay = true }
    func drop(_ u: URL) { open(u, in: slot) }

    // MARK: dessin

    override func draw(_ dirty: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        Ink.black.setFill(); bounds.fill()
        g.saveGState(); g.scaleBy(x: scale, y: scale)
        for s in 0..<4 { drawPlate(s) }
        NSBezierPath(rect: shelf).addClip()
        drawBlank(box(0))
        for (i, d) in disks.enumerated() where box(i + 1).intersects(shelf) { drawDisk(d, box(i + 1)) }
        if disks.isEmpty {
            Ink.text("Tes projets gardés se rangeront ici, avec leurs samples.", 12, Ink.c(0xE8E4DC, 0.5)).draw(at: CGPoint(x: box(1).minX + 14, y: 28))
            Ink.text("Autant que tu veux : la machine, elle, n'en tient que quatre.", 12, Ink.c(0xE8E4DC, 0.5)).draw(at: CGPoint(x: box(1).minX + 14, y: 46))
        }
        g.restoreGState()
    }
    private func fitted(_ s: String, _ size: CGFloat, _ c: NSColor, bold: Bool = false, in r: CGRect) {
        let t = NSMutableAttributedString(attributedString: Ink.text(s, size, c, bold: bold)), st = NSMutableParagraphStyle()
        st.lineBreakMode = .byTruncatingTail
        t.addAttribute(.paragraphStyle, value: st, range: NSRange(location: 0, length: t.length))
        t.draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
    private func drawPlate(_ s: Int) {
        let r = plate(s), on = s == slot, p = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4), ink = on ? Ink.black : Ink.paper
        (on ? Ink.paper : Ink.cap).setFill(); p.fill()
        (target == s ? Ink.orange : Ink.edge).setStroke(); p.lineWidth = target == s ? 2.5 : 1; p.stroke()
        Ink.text(Self.letters[s], 11, ink, bold: true).draw(at: CGPoint(x: r.minX + 8, y: r.minY + 2.5))
        let name = Project.text(slots[s].name)
        fitted(!slots[s].filled ? "vide" : name.isEmpty ? "sans nom" : name, 10, name.isEmpty ? ink.withAlphaComponent(0.5) : ink, in: CGRect(x: r.minX + 24, y: r.minY + 3, width: 92, height: 14))
        // le voyant : plein, le projet qui joue ; en anneau, des modifications à enregistrer
        let lamp = CGRect(x: r.maxX - 16, y: r.midY - 4, width: 8, height: 8)
        if Int(state.loaded) == s { Ink.orange.setFill(); NSBezierPath(ovalIn: lamp).fill() }
        if state.unsaved >> UInt32(s) & 1 == 1 { Ink.orange.setStroke(); let o = NSBezierPath(ovalIn: lamp.insetBy(dx: -2.2, dy: -2.2)); o.lineWidth = 1.2; o.stroke() }
    }
    /// Le contour d'une disquette, coin coupé.
    private func shell(_ r: CGRect) -> NSBezierPath {
        let p = NSBezierPath(), c: CGFloat = 9, q: CGFloat = 4
        p.move(to: CGPoint(x: r.minX + q, y: r.minY)); p.line(to: CGPoint(x: r.maxX - c, y: r.minY)); p.line(to: CGPoint(x: r.maxX, y: r.minY + c))
        p.appendArc(from: CGPoint(x: r.maxX, y: r.maxY), to: CGPoint(x: r.minX, y: r.maxY), radius: q)
        p.appendArc(from: CGPoint(x: r.minX, y: r.maxY), to: CGPoint(x: r.minX, y: r.minY), radius: q)
        p.appendArc(from: CGPoint(x: r.minX, y: r.minY), to: CGPoint(x: r.maxX, y: r.minY), radius: q)
        p.close()
        return p
    }
    private func drawBlank(_ r: CGRect) {
        let down = pressed != nil && pressed?.disk == nil, p = shell(r.insetBy(dx: 1, dy: 1))
        if down { Ink.cap.setFill(); p.fill() }
        p.setLineDash([4, 4], count: 2, phase: 0); p.lineWidth = 1.2; (down ? Ink.orange : Ink.c(0x7A736B)).setStroke(); p.stroke()
        Ink.center(Ink.text("GARDER \(Self.letters[slot])", 13, Ink.orange, bold: true), CGPoint(x: r.midX, y: r.midY - 7))
        Ink.center(Ink.text("dans un fichier", 9.5, Ink.c(0xE8E4DC, 0.55)), CGPoint(x: r.midX, y: r.midY + 11))
    }
    private func drawDisk(_ d: Disk, _ r: CGRect) {
        let body = shell(r.insetBy(dx: 0.5, dy: 0.5))
        Ink.cap.setFill(); body.fill(); Ink.c(0x5A544E).setStroke(); body.lineWidth = 1; body.stroke()
        // le volet
        let v = CGRect(x: r.midX - 28, y: r.minY + 1, width: 56, height: 15)
        Ink.c(0xA39C92).setFill(); v.fill()
        Ink.cap.setFill(); CGRect(x: v.maxX - 19, y: v.minY + 3, width: 9, height: 10).fill()
        // l'étiquette : le motif des huit pistes, le nom, le tempo
        let l = CGRect(x: r.minX + 8, y: r.minY + 20, width: r.width - 16, height: r.height - 21)
        Ink.paper.setFill(); l.fill(); Ink.orange.setFill(); CGRect(x: l.minX, y: l.minY, width: l.width, height: 3).fill()
        if let i = d.project?.info {
            for (k, m) in i.steps.enumerated() { for s in 0..<16 {
                (m >> UInt16(s) & 1 == 1 ? Ink.black : Ink.c(0x0A0A0A, 0.1)).setFill()
                CGRect(x: l.minX + 5 + CGFloat(s) * 6.4 + CGFloat(s / 4), y: l.minY + 6 + CGFloat(k) * 3.4, width: 5, height: 2.5).fill()
            } }
        } else { Ink.text(d.problem == nil ? "…" : "ILLISIBLE", 10, Ink.black, bold: true).draw(at: CGPoint(x: l.minX + 5, y: l.minY + 12)) }
        fitted(d.name, 9.5, Ink.black, bold: true, in: CGRect(x: l.minX + 5, y: l.minY + 35, width: l.width - 10, height: 13))
        if let i = d.project?.info {
            let s = (d.project?.samples.keys.sorted() ?? []).map { "\($0 + 1)" }.joined(separator: "+")
            Ink.text("\(i.bpm) BPM" + (s.isEmpty ? "" : " · USR\(s)"), 8.5, Ink.c(0x0A0A0A, 0.65)).draw(at: CGPoint(x: l.minX + 5, y: l.minY + 48))
        }
    }
}
