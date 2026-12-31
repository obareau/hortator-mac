// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import UniformTypeIdentifiers
import CHortator

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let memory = Memory(), audio = Audio(), midi = MIDI()
    private var window: NSWindow!, desk: Desk!
    private var view: PanelView { desk.machine }
    private var shelf: TakesView { desk.shelf }
    private var lastFlush = 0.0, waiting: [URL] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        memory.boot()
        desk = Desk(frame: CGRect(origin: .zero, size: Desk.design))
        shelf.muted = audio.muted
        shelf.outputUID = { [weak self] in self?.audio.device?.uid }
        view.onTick = { [weak self] in self?.housekeeping() }
        view.outputMenu = { [weak self] in let m = NSMenu(); self?.fillOutputs(m); return m }
        view.inputMenu = { [weak self] in let m = NSMenu(); self?.fillInputs(m); return m }
        view.targetMenu = { [weak self] in let m = NSMenu(); self?.fillTargets(m); return m }
        let room = NSScreen.main?.visibleFrame.size ?? Desk.design
        let k = min(1, (room.width - 40) / Desk.design.width, (room.height - 60) / Desk.design.height)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: Desk.design.width * k, height: Desk.design.height * k),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Hortator"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Ink.black
        window.titlebarAppearsTransparent = true
        window.contentAspectRatio = Desk.design
        window.contentMinSize = CGSize(width: Desk.design.width * 0.5, height: Desk.design.height * 0.5)
        window.contentView = desk
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("machine et prises")
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        audio.start()
        midi.start()
        view.output = audio.label
        view.input = midi.label
        view.target = midi.targetLabel
        if let u = waiting.first { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.openProject(u) } }
    }
    /// Un double-clic dans le Finder ; au lancement, la machine n'est pas encore allumée.
    func application(_ a: NSApplication, open urls: [URL]) {
        guard let u = urls.first(where: ProjectsView.isProject) else { return }
        if desk == nil { waiting = [u] } else { openProject(u) }
    }
    private func openProject(_ u: URL) { shelf.drawer = .projects; shelf.projects.open(u, in: shelf.projects.slot, choose: true) }

    private func housekeeping() {
        let now = CACurrentMediaTime()
        guard now - lastFlush > 0.5 else { return }
        lastFlush = now
        memory.flush()
        view.problem = memory.problem ?? shelf.recorder.state.problem ?? audio.problem
        desk.steps.problem = view.problem
        view.output = audio.label
        view.input = midi.label
        view.target = midi.targetLabel
    }

    func windowDidResignKey(_ n: Notification) { view.releaseAll() }
    func windowDidBecomeKey(_ n: Notification) { shelf.reload(); shelf.projects.reload() }     // des fichiers ont pu bouger dans le Finder
    /// Fermer la fenêtre, c'est quitter : la question se pose donc avant.
    func windowShouldClose(_ w: NSWindow) -> Bool { NSApp.terminate(nil); return false }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        view.releaseAll()
        let s = hm_state()
        guard s.unsaved != 0 else { return finish() }
        let names = ["A", "B", "C", "D"]
        let others = (0..<4).filter { s.unsaved >> UInt32($0) & 1 == 1 && Int32($0) != s.loaded }.map { names[$0] }
        let current = s.loaded >= 0 && s.unsaved >> UInt32(s.loaded) & 1 == 1
        let a = NSAlert()
        if current {
            a.messageText = "Enregistrer le projet \(names[Int(s.loaded)]) avant de quitter ?"
            a.informativeText = "La lecture s'arrêtera, puis le projet sera enregistré à son emplacement."
            a.addButton(withTitle: "Enregistrer et quitter")
        } else {
            a.messageText = others.isEmpty ? "Ce motif n'est dans aucun projet." : "Des modifications ne sont pas enregistrées."
            a.informativeText = "Annule, puis enregistre-le sur la machine avec la touche SAVE, ou quitte sans le garder."
        }
        if !others.isEmpty { a.informativeText += "\nAussi modifié et non enregistré : \(others.joined(separator: ", ")). Il faut le charger pour l'enregistrer." }
        a.addButton(withTitle: "Annuler")
        a.addButton(withTitle: "Quitter sans enregistrer").hasDestructiveAction = true
        let r = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + (current ? 0 : 1)
        if r == 1 { return .terminateCancel }
        if r == 2 { return finish() }
        save { ok in
            guard ok else {
                let e = NSAlert()
                e.messageText = "Le projet n'a pas pu être enregistré."
                e.informativeText = "L'écran de la machine en dit la raison. L'app reste ouverte."
                e.runModal()
                return NSApp.reply(toApplicationShouldTerminate: false)
            }
            NSApp.reply(toApplicationShouldTerminate: self.finish() == .terminateNow)
        }
        return .terminateLater
    }

    private func finish() -> NSApplication.TerminateReply {
        shelf.recorder.finish()
        guard memory.flush() else {
            let a = NSAlert()
            a.messageText = "La mémoire n'a pas pu être écrite sur le disque."
            a.informativeText = memory.problem ?? ""
            a.addButton(withTitle: "Rester")
            a.addButton(withTitle: "Quitter quand même")
            if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            audio.stop(); midi.stop()
            return .terminateNow
        }
        audio.stop(); midi.stop()
        return .terminateNow
    }

    /// Arrête la lecture si besoin, enregistre, et vérifie que le firmware l'a bien fait.
    private func save(_ done: @escaping (Bool) -> Void) {
        let start = CACurrentMediaTime()
        var asked = false, tapped = false
        let t = Timer(timeInterval: 0.05, repeats: true) { t in
            let s = hm_state(), late = CACurrentMediaTime() - start > 4
            if s.playing, !late {
                if !tapped { tapped = true; hm_button(UInt32(HB_PLAY), true); hm_button(UInt32(HB_PLAY), false) }
                return
            }
            if !asked, !late { asked = true; hm_save(); return }
            let ok = s.loaded >= 0 && s.unsaved >> UInt32(s.loaded) & 1 == 0
            if ok || late { t.invalidate(); done(ok) }
        }
        RunLoop.main.add(t, forMode: .common)
        RunLoop.main.add(t, forMode: .modalPanel)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    // MARK: la sortie son

    func menuNeedsUpdate(_ m: NSMenu) { if m.title == "MIDI" {
            m.removeAllItems()
            for (title, fill) in [("Recevoir de", fillInputs), ("Envoyer vers", fillTargets)] {
                let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""), s = NSMenu(title: title)
                fill(s); i.submenu = s; m.addItem(i)
            }
        } else { fillOutputs(m) } }
    private func fillOutputs(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ title: String, _ uid: String?) {
            let i = NSMenuItem(title: title, action: #selector(chooseOutput), keyEquivalent: "")
            i.target = self; i.representedObject = uid; i.state = audio.chosen == uid ? .on : .off
            m.addItem(i)
        }
        let all = Device.all()
        add("Suivre la sortie du Mac" + (Device.standard().map { " (\($0.name))" } ?? ""), nil)
        m.addItem(.separator())
        for d in all { add(d.name, d.uid) }
        if let c = audio.chosen, !all.contains(where: { $0.uid == c }) { add("Sortie choisie, débranchée", c) }
    }
    @objc func chooseOutput(_ i: NSMenuItem) { audio.chosen = i.representedObject as? String; view.output = audio.label }

    // MARK: l'entrée MIDI

    private func fillInputs(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ title: String, _ c: MIDI.Choice) {
            let i = NSMenuItem(title: title, action: #selector(chooseInput), keyEquivalent: "")
            i.target = self; i.representedObject = c; i.state = midi.choice == c ? .on : .off
            m.addItem(i)
        }
        add("Toutes les entrées", .all)
        add("Aucune entrée", .none)
        m.addItem(.separator())
        let all = MIDI.sources()
        for s in all {
            add(s.name, .one(s.id, s.name))
            if case .one(let id, _) = midi.choice, id == s.id { m.items.last?.state = .on }
        }
        if case .one(let id, let n) = midi.choice, !all.contains(where: { $0.id == id }) { add(n + " (débranchée)", midi.choice) }
        m.addItem(.separator())
        let c = NSMenuItem(title: "Suivre l'horloge MIDI", action: #selector(toggleClock), keyEquivalent: "")
        c.target = self; c.state = hm_state().clock == 1 ? .on : .off
        m.addItem(c)
        let info = NSMenuItem(title: "Les autres apps peuvent envoyer au port « Hortator »", action: nil, keyEquivalent: "")
        info.isEnabled = false
        m.addItem(info)
    }
    private func fillTargets(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ title: String, _ a: Selector, _ on: Bool, _ what: Any? = nil) {
            let i = NSMenuItem(title: title, action: a, keyEquivalent: "")
            i.target = self; i.representedObject = what; i.state = on ? .on : .off
            m.addItem(i)
        }
        add("Le port « Hortator » seulement", #selector(chooseTarget), midi.target == .none, MIDI.Choice.none)
        m.addItem(.separator())
        let all = MIDI.destinations()
        var chosen: Int32?
        if case .one(let id, _) = midi.target { chosen = id }
        for d in all { add(d.name, #selector(chooseTarget), d.id == chosen, MIDI.Choice.one(d.id, d.name)) }
        if case .one(let id, let n) = midi.target, !all.contains(where: { $0.id == id }) { add(n + " (débranchée)", #selector(chooseTarget), true, midi.target) }
        m.addItem(.separator())
        add("Batterie : une note par piste, canal 10 ; ACID sur son canal", #selector(chooseMode), midi.mode == 0, 0)
        add("Un canal par piste, 1 à 8, en hauteur", #selector(chooseMode), midi.mode == 1, 1)
        m.addItem(.separator())
        add("Envoyer aussi l'horloge", #selector(toggleSend), hm_state().sends_clock)
        let info = NSMenuItem(title: "Les autres apps reçoivent du port « Hortator », toujours ouvert", action: nil, keyEquivalent: "")
        info.isEnabled = false
        m.addItem(info)
    }
    @objc func chooseTarget(_ i: NSMenuItem) { if let c = i.representedObject as? MIDI.Choice { midi.target = c; view.target = midi.targetLabel } }
    @objc func chooseMode(_ i: NSMenuItem) { if let m = i.representedObject as? Int { midi.mode = m } }
    @objc func toggleSend() { hm_send_clock(!hm_state().sends_clock) }
    @objc func chooseInput(_ i: NSMenuItem) { if let c = i.representedObject as? MIDI.Choice { midi.choice = c; view.input = midi.label } }
    @objc func toggleClock() { hm_follow_clock(hm_state().clock != 1) }

    // MARK: menus

    @objc func saveProject() { hm_save() }              // en lecture, la machine répond STOP TO SAVE
    @objc func keepProject() { shelf.drawer = .projects; 
        let s = Int(hm_state().loaded)
        if s >= 0 { shelf.projects.keep(s) } else { SamplesView.alert("Ce motif n'est dans aucun projet.", "Enregistre-le d'abord sur la machine, avec sa touche SAVE.") }
    }
    @objc func chooseProject() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: Project.type), .json].compactMap { $0 }
        if FileManager.default.fileExists(atPath: Project.folder.path) { p.directoryURL = Project.folder }
        if p.runModal() == .OK, let u = p.url { openProject(u) }
    }
    @objc func revealProjects() {
        try? FileManager.default.createDirectory(at: Project.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Project.folder)
    }
    @objc func record() { shelf.recorder.toggle() }
    @objc func splitTakes() { shelf.toggleSplit() }
    @objc func undo() { shelf.samples.bank.undo() }
    @objc func addSamples() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.allowedContentTypes = [.audio]
        p.message = "Des sons courts, pour le jeu USR\(shelf.samples.set + 1)"
        shelf.drawer = .samples
        if p.runModal() == .OK { shelf.samples.drop(p.urls) }
    }
    @objc func revealTakes() {
        try? FileManager.default.createDirectory(at: Recorder.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Recorder.folder)
    }
    @objc func flip() { desk.wide.toggle() }
    @objc func toggleLegends() { view.showLegends.toggle() }
    @objc func revealMemory() { memory.flush(); NSWorkspace.shared.activateFileViewerSelecting([memory.file]) }
    @objc func manual() { NSWorkspace.shared.open(URL(string: "https://github.com/deadactive/hortator#readme")!) }
    @objc func about() {
        let credits = "Portage Mac non officiel du firmware Hortator (\(String(cString: hm_version()))) de DEADACTIVE, fondé sur Felucca de Leo Kuroshita.\nLogiciel libre, GPL v3, sans garantie."
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: credits, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])])
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(toggleLegends) { i.state = view.showLegends ? .on : .off }
        if i.action == #selector(flip) { i.title = desk.wide ? "Revenir à la machine" : "Les pas en grand" }
        if i.action == #selector(record) { i.title = shelf.recorder.state.phase == .idle ? "Enregistrer une prise" : "Arrêter la prise" }
        if i.action == #selector(splitTakes) { i.state = shelf.recorder.split ? .on : .off; return shelf.recorder.state.phase == .idle }
        if i.action == #selector(undo) { return shelf.samples.bank.canUndo && !shelf.projects.busy }
        if i.action == #selector(chooseProject) || i.action == #selector(keepProject) { return !shelf.projects.busy && !shelf.samples.bank.busy }
        if i.action == #selector(addSamples) { return !shelf.samples.bank.busy }
        if i.action == #selector(saveProject) { return hm_state().loaded >= 0 }
        return true
    }

    static func menu(_ target: AppDelegate) -> NSMenu {
        let bar = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title), i = NSMenuItem()
            items.forEach(m.addItem); i.submenu = m; bar.addItem(i)
            return m
        }
        func item(_ t: String, _ a: Selector, _ k: String = "", mine: Bool = true) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            if mine { i.target = target }
            return i
        }
        _ = sub("Hortator", [item("À propos de Hortator", #selector(about)), .separator(),
                             item("Masquer Hortator", #selector(NSApplication.hide(_:)), "h", mine: false), .separator(),
                             item("Quitter Hortator", #selector(NSApplication.terminate(_:)), "q", mine: false)])
        _ = sub("Machine", [item("Enregistrer le projet", #selector(saveProject), "s"),
                            item("Garder le projet dans un fichier", #selector(keepProject), "S"),
                            item("Ouvrir un projet…", #selector(chooseProject), "O"),
                            item("Ouvrir le dossier des projets", #selector(revealProjects)), .separator(),
                            item("Enregistrer une prise", #selector(record), "r"),
                            item("Prendre aussi les pistes séparées", #selector(splitTakes), "R"),
                            item("Ouvrir le dossier des prises", #selector(revealTakes)), .separator(),
                            item("Ajouter des samples…", #selector(addSamples), "o"),
                            item("Annuler le dernier changement (pas, samples, projet ouvert)", #selector(undo), "z"), .separator(),
                            item("Les pas en grand", #selector(flip), "l"),
                            item("Repères du clavier", #selector(toggleLegends), "k"),
                            item("Montrer le fichier mémoire", #selector(revealMemory))])
        sub("MIDI", []).delegate = target
        sub("Sortie", []).delegate = target
        NSApp.windowsMenu = sub("Fenêtre", [item("Réduire", #selector(NSWindow.performMiniaturize(_:)), "m", mine: false),
                                            item("Fermer", #selector(NSWindow.performClose(_:)), "w", mine: false),
                                            item("Plein écran", #selector(NSWindow.toggleFullScreen(_:)), "f", mine: false)])
        NSApp.helpMenu = sub("Aide", [item("Manuel de la machine (en anglais)", #selector(manual), "?")])
        return bar
    }
}
