// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import AVFoundation
import CHortator
import CoreMIDI

/// Vérifie le pont sans fenêtre ni son : les vraies fonctions de l'app, sur le vrai firmware.
enum SelfTest {
    static func play(_ seconds: Double) -> Float {
        var l = [Float](repeating: 0, count: 512), r = l, peak: Float = 0
        for _ in 0..<Int(seconds * 44_100 / 512) {
            hm_render(&l, &r, 512, 0)
            for v in l + r { peak = max(peak, abs(v)) }
        }
        return peak
    }
    static func tap(_ b: Int) { hm_button(UInt32(b), true); _ = play(0.06); hm_button(UInt32(b), false); _ = play(0.06) }
    static func screen() -> [UInt16] { var s = [UInt16](repeating: 0, count: Int(HM_LCD * HM_LCD)); hm_screen(&s); return s }

    static func run() -> Int32 {
        var fails: Int32 = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); if !ok { fails += 1 } }
        var flash = [UInt8](repeating: 0, count: Int(HM_FLASH))

        hm_boot(nil)
        _ = play(0.5)
        check("première mise en marche : projet A chargé, rien à enregistrer", hm_state().loaded == 0 && hm_state().unsaved == 0)
        check("la mémoire est à écrire", hm_take_flash(&flash) && !hm_take_flash(&flash))
        check("silence avant PLAY", play(0.5) < 0.001)
        // appui et relâchement dans le même bloc : le geste ne doit pas se perdre
        hm_button(UInt32(HB_PLAY), true); hm_button(UInt32(HB_PLAY), false)
        check("PLAY très bref : la machine joue", play(1) > 0.01 && hm_state().playing)
        tap(HB_PLAY)
        check("PLAY : elle s'arrête", !hm_state().playing)
        _ = play(3)
        tap(HB_HOME)          // de TRACKS (les touches sont des pas) à HOME (elles jouent les pistes)
        _ = play(0.5)
        hm_key(0, true)
        check("une touche frappe la piste 1", play(0.3) > 0.01)
        hm_key(0, false)
        _ = play(0.5)
        let before = screen()
        tap(HB_EDIT)
        check("EDIT change l'écran", screen() != before)
        let edit = screen()
        hm_encoder(UInt32(HE_K1), 5); _ = play(0.2)
        check("KNOB 1 change l'écran", screen() != edit)
        hm_encoder(UInt32(HE_K2), 9); _ = play(1)
        check("le projet A est à enregistrer", hm_state().unsaved & 1 == 1)
        hm_save(); _ = play(4)
        let edited = screen()
        check("enregistré", hm_state().unsaved == 0 && hm_take_flash(&flash))

        hm_boot(flash)
        _ = play(0.5)
        check("rallumage : projet A, rien à enregistrer", hm_state().loaded == 0 && hm_state().unsaved == 0)
        check("rallumage : aucune écriture inutile", !hm_take_flash(&flash))
        tap(HB_EDIT); _ = play(4)
        check("rallumage : le réglage est revenu à l'écran", similar(screen(), edited))

        // les vrais gestes de la vue : clavier, clic droit, relâchement quand la fenêtre perd la main
        let v = PanelView(frame: CGRect(origin: .zero, size: PanelView.design))
        let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = v
        func key(_ code: UInt16, _ down: Bool) {
            let e = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                     context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: code)!
            if down { v.keyDown(with: e) } else { v.keyUp(with: e) }
        }
        func right(_ c: Control) {
            let r = Panel.box[c]!, p = CGPoint(x: r.midX + PanelView.margin, y: v.bounds.height - r.midY - PanelView.margin)
            v.rightMouseDown(with: NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        key(49, true); key(49, false); _ = play(0.3)
        check("Espace lance la lecture", hm_state().playing)
        key(49, true); key(49, false); _ = play(1)
        check("Espace l'arrête", !hm_state().playing)
        tap(HB_HOME); _ = play(4)
        let calm = screen()
        right(.button(HB_GLO)); _ = play(1)
        check("clic droit sur GLO : l'écran MUTE reste ouvert", screen() != calm)
        v.releaseAll(); _ = play(1)
        check("tout relâcher : on revient à la page", similar(screen(), calm))

        let keys = Panel.keyboard.values.filter { if case .key = $0 { return true }; return false }
        check("les 27 touches sont au clavier", Set(keys).count == 27)
        check("aucune commande ne se chevauche", Panel.boxes.allSatisfy { a in Panel.boxes.allSatisfy { $0.0 == a.0 || !$0.1.intersects(a.1) } })
        check("tout tient dans la façade", Panel.boxes.allSatisfy { CGRect(origin: .zero, size: Panel.size).contains($0.1) })
        print(fails == 0 ? "tout est bon" : "\(fails) échec(s)")
        return fails == 0 ? 0 : 1
    }
    /// Les messages passagers et le témoin de sauvegarde peuvent différer : on compare la zone des valeurs.
    private static func similar(_ a: [UInt16], _ b: [UInt16]) -> Bool {
        let d = zip(a, b).filter { $0 != $1 }.count
        print("      (pixels différents : \(d) sur \(a.count))")
        return d < 600
    }

    /// Ouvre chaque sortie, en muet, et vérifie qu'elle fait vraiment avancer la machine.
    static func outputs() -> Int32 {
        setenv("HORTATOR_MUTE", "1", 1)
        hm_boot(nil)
        let before = UserDefaults.standard.string(forKey: "sortie"), a = Audio()
        var fails: Int32 = 0
        for d in Device.all() {
            a.chosen = d.uid
            _ = hm_state()
            hm_button(UInt32(HB_PLAY), true); hm_button(UInt32(HB_PLAY), false)
            var l: Float = 0, r: Float = 0
            hm_take_peaks(&l, &r)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
            hm_take_peaks(&l, &r)
            let ok = a.device == d && a.problem == nil && hm_state().playing && l > 0.01
            print(ok ? "ok   " : "RATÉ ", d.name, "— niveau \(l), \(a.problem ?? "sans erreur")")
            if !ok { fails += 1 }
            hm_button(UInt32(HB_PLAY), true); hm_button(UInt32(HB_PLAY), false)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        }
        a.stop()
        UserDefaults.standard.set(before, forKey: "sortie")
        return fails
    }

    /// Une prise comparée échantillon par échantillon à ce que la machine a sorti.
    static func takes() -> Int32 {
        // toujours un dossier neuf : jamais celui de vraies prises
        let box = FileManager.default.temporaryDirectory.appendingPathComponent("hortator-" + UUID().uuidString, isDirectory: true)
        setenv("HORTATOR_SUPPORT", box.path, 1)
        guard Recorder.folder.path.hasPrefix(box.path) else { print("dossier d'essai refusé"); return 1 }
        defer { try? FileManager.default.removeItem(at: box) }
        var fails: Int32 = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); if !ok { fails += 1 } }
        hm_boot(nil); _ = play(0.5)
        let r = Recorder()
        var got: [URL] = []
        r.onTake = { got.append($0) }
        func wait(_ s: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) }
        /// fait tourner la machine vingt fois plus vite que le temps réel, en gardant ce qu'elle sort
        func roll(_ seconds: Double) -> [Float] {
            var out: [Float] = [], l = [Float](repeating: 0, count: 512), r = l
            for k in 0..<Int(seconds * 44_100 / 512) {
                hm_render(&l, &r, 512, 0)
                for i in 0..<512 { out.append(l[i]); out.append(r[i]) }
                if k % 40 == 0 { wait(0.02) }
            }
            return out
        }
        func samples(_ u: URL) -> [Float] {
            guard let d = try? Data(contentsOf: u), d.count > 44 else { return [] }
            return stride(from: 44, to: d.count - 2, by: 3).map { i in
                Float((Int32(d[i]) << 8 | Int32(d[i + 1]) << 16 | Int32(d[i + 2]) << 24) >> 8) / 8_388_608
            }
        }
        r.start(); wait(0.1)
        _ = roll(1)
        check("armé, sans son : il attend, aucun fichier", r.state.phase == .waiting && takesOnDisk() == 0)
        hm_button(UInt32(HB_PLAY), true); hm_button(UInt32(HB_PLAY), false)
        var truth = roll(20)
        check("PLAY : la prise part", r.state.phase == .running)
        r.stop(); wait(0.1)
        truth += roll(1); wait(0.3)
        check("une seule prise rangée", got.count == 1 && takesOnDisk() == 1 && r.state.phase == .idle)
        let s = got.first.map(samples) ?? []
        // la prise commence quelque part dans ce qui a été joué : on cherche où, puis tout doit être identique
        let start = stride(from: 0, to: min(truth.count, 44_100), by: 2).first { o in o + s.count <= truth.count && (0..<min(4000, s.count)).allSatisfy { truth[o + $0] == s[$0] } }
        check("durée \(s.count / 2) trames", s.count / 2 > 19 * 44_100)
        check("identique à la sortie, échantillon par échantillon", !s.isEmpty && start.map { o in s.indices.allSatisfy { truth[o + $0] == s[$0] } } == true)
        let first = stride(from: 0, to: s.count, by: 2).first { abs(s[$0]) > 1e-4 || abs(s[$0 + 1]) > 1e-4 } ?? s.count
        check("le premier coup arrive en moins de 10 ms (\(first / 2) trames)", first / 2 < 441)
        if let u = got.first, let f = try? AVAudioFile(forReading: u) {
            check("macOS le lit : \(f.fileFormat.sampleRate) Hz, \(f.fileFormat.channelCount) voies", Int(f.length) == s.count / 2)
        } else { check("macOS le lit", false) }

        // départ et arrêt dans la foulée, avant que le fil audio n'ait bougé
        r.start(); r.stop(); wait(0.1); _ = roll(1); wait(0.2)
        check("armer puis annuler : aucun fichier, prêt à repartir", r.state.phase == .idle && takesOnDisk() == 1)
        r.start(); wait(0.1); _ = roll(2)
        check("il repart", r.state.phase == .running)
        // l'app se ferme pendant une prise : la machine tourne encore, comme dans la vraie app
        let t = Timer(timeInterval: 0.01, repeats: true) { _ in _ = play(0.02) }
        RunLoop.main.add(t, forMode: .common)
        r.finish(); t.invalidate(); wait(0.1)
        check("quitter en pleine prise la garde", got.count == 2 && samples(got[1]).count > 44_100)

        // les pistes séparées : remises ensemble, elles doivent refaire le mix
        func db(_ v: Double) -> String { String(format: "%.1f dB", 20 * log10(max(v, 1e-9))) }
        func rms(_ a: [Float]) -> Double { (a.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, a.count))).squareRoot() }
        func files(_ u: URL) -> [String: [Float]] {
            let d = (try? FileManager.default.contentsOfDirectory(at: Recorder.stemFolder(u), includingPropertiesForKeys: nil)) ?? []
            return Dictionary(uniqueKeysWithValues: d.map { ($0.deletingPathExtension().lastPathComponent, samples($0)) })
        }
        func take(_ seconds: Double) -> URL {
            let n = got.count
            r.start(); wait(0.1); _ = roll(seconds)
            r.stop(); wait(0.1); _ = roll(0.2)
            let end = Date(timeIntervalSinceNow: 20)
            while r.state.phase != .idle, Date() < end { wait(0.05) }
            wait(0.1)
            if let p = r.state.problem { print("      (" + p + ")") }
            return got.count == n + 1 ? got[n] : URL(fileURLWithPath: "/rien")
        }
        var grain = 0.0         // le pire écart, dans l'unité du firmware (son mix est en entiers de 16 bits)
        func gap(_ u: URL, _ stems: [String: [Float]], shift: Int = 0) -> Double {
            let mix = samples(u)
            var sum = [Float](repeating: 0, count: mix.count)
            for s in stems.values { for i in 0..<min(s.count, sum.count - 2 * shift) { sum[i + 2 * shift] += s[i] } }
            let d = zip(mix, sum).map { $0 - tanh(2 * $1) / 2 }      // la saturation douce du mix, seule chose que les pistes n'ont pas
            grain = Double(d.map(abs).max() ?? 9) * 65_536
            return rms(d) / rms(mix)
        }
        check("sans l'option, pas de dossier de pistes", got.allSatisfy { !FileManager.default.fileExists(atPath: Recorder.stemFolder($0).path) })
        hm_master(380); _ = roll(1)                       // assez bas pour que le limiteur du mix ne touche à rien
        r.split = true
        let u = take(8), all = files(u)
        print("      (" + all.sorted { $0.key < $1.key }.map { "\($0.key) \(db(Double($0.value.map(abs).max() ?? 0)))" }.joined(separator: ", ") + ")")
        check("un fichier par piste entendue, tous de la même longueur que le mix", all.count >= 6 && all.values.allSatisfy { $0.count == samples(u).count })
        let e = gap(u, all), worst = grain, late = gap(u, all, shift: 1)
        print("      (somme des pistes contre le mix : écart \(db(e)), au pire \(String(format: "%.1f", worst)) unités sur 65 536 ; décalée d'un seul échantillon : \(db(late)))")
        check("remises ensemble, elles refont le mix", e < 0.01 && worst < 5 && e < late)
        for k in 1..<8 { hm_mute(UInt32(k)) }
        _ = roll(3)
        let one = take(3), solo = files(one)
        check("sept pistes coupées : il ne reste que la première (\(solo.keys.sorted().joined(separator: ", ")))", solo.keys.filter { !$0.hasPrefix("9") }.count == 1 && solo.keys.contains { $0.hasPrefix("1 ") })
        check("et elle refait le mix à elle seule", gap(one, solo) < 0.01 && grain < 5)
        let t1 = Take(one, Date()); t1.stems = [Recorder.stemFolder(one)]
        try? TakesView.move(t1, to: "Mon essai")
        let moved = one.deletingLastPathComponent().appendingPathComponent("Mon essai.wav")
        check("renommer emmène les pistes", samples(moved).count > 0 && files(moved).count == solo.count && files(one).isEmpty)
        hm_master(1023); for k in 1..<8 { hm_mute(UInt32(k)) }
        _ = roll(1)
        let loud = files(take(6)).mapValues { Double($0.map(abs).max() ?? 0) }
        print("      (MASTER à fond, la plus forte : \(db(loud.values.max() ?? 0)))")
        check("MASTER à fond, aucune piste n'écrête", (loud.values.max() ?? 1) < 0.999)
        print(fails == 0 ? "tout est bon" : "\(fails) échec(s)")
        return fails
    }
    private static func takesOnDisk() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: Recorder.folder.path)) ?? []).count }

    /// Des sons fabriqués, importés comme par un dépôt, puis joués par le vrai firmware. HORTATOR_DUMP : garde l'image et ses sources.
    static func samples(keep: Bool = false) -> Int32 {
        var fails: Int32 = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); if !ok { fails += 1 } }
        let box = FileManager.default.temporaryDirectory.appendingPathComponent("hortator-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: box) }
        func file(_ name: String, _ hz: Double, _ seconds: Double, channels: AVAudioChannelCount = 1, _ f: (Double) -> Double) -> URL {
            let u = box.appendingPathComponent(name + ".wav"), format = AVAudioFormat(standardFormatWithSampleRate: hz, channels: channels)!
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hz * seconds))!
            b.frameLength = b.frameCapacity
            for c in 0..<Int(channels) { for i in 0..<Int(b.frameLength) { b.floatChannelData![c][i] = Float(f(Double(i) / hz)) } }
            try! AVAudioFile(forWriting: u, settings: format.settings).write(from: b)
            return u
        }
        /// fait tourner la machine pendant que l'app attend
        func pump(_ until: () -> Bool) {
            let end = Date(timeIntervalSinceNow: 20)
            while !until(), Date() < end { _ = play(0.03); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        }
        let noise = { (t: Double) in Double.random(in: -0.4...0.4) * exp(-t * 12) }
        hm_boot(nil); _ = play(0.5)
        let bank = SampleBank()
        bank.load()
        check("les trois jeux sont vides au départ", bank.sets.allSatisfy(\.isEmpty))
        func add(_ u: [URL], _ k: Int, at: Int? = nil) -> (Int, [String]) {
            var r: (Int, [String])?
            bank.add(u, to: k, at: at) { r = ($0, $1) }
            pump { r != nil }
            return r ?? (-1, ["rien"])
        }
        // du silence devant, en stéréo à 48 kHz : coupé, mélangé, ramené à 44,1 kHz
        let tone = file("Été 440 long", 48_000, 0.6, channels: 2) { t in t < 0.1 ? 0 : 0.5 * sin(2 * .pi * 441 * (t - 0.1)) }
        check("un son entre", add([tone], 0) == (1, []))
        let one = bank.sets[0].first
        check("nom, durée et fréquence : \(one?.name ?? "?") \(one?.seconds ?? 0) s", one?.name == "ETE 440" && abs((one?.seconds ?? 0) - 0.5) < 0.01 && one?.hz == 44_100)
        check("quatre sons à la suite", add([file("kick", 44_100, 0.4) { t in sin(2 * .pi * 50 * t) * exp(-t * 8) }, file("snare", 44_100, 0.3, noise), file("hat", 44_100, 0.1, noise), file("clap", 32_000, 0.3, noise)], 0) == (4, []))
        check("5 sons dans l'ordre", bank.sets[0].map(\.name) == ["ETE 440", "KICK", "SNARE", "HAT", "CLAP"])
        var raw = [UInt8](repeating: 0, count: Int(HM_SAMPLE))
        hm_sample_read(0, &raw)
        check("relu dans la mémoire : identique", SampleSet.parse(raw) == bank.sets[0])
        if let d = ProcessInfo.processInfo.environment["HORTATOR_DUMP"] {
            let list = bank.sets[0].map { ["name": $0.name, "rate": Int($0.rate), "n": $0.count, "pcm": ADPCM.decode($0.data, $0.count).pcm.map(Int.init), "data": $0.data.map(Int.init)] as [String: Any] }
            try? JSONSerialization.data(withJSONObject: ["slots": list, "image": SampleSet.image(bank.sets[0], name: "USR1").map(Int.init)] as [String: Any]).write(to: URL(fileURLWithPath: d))
        }
        if keep { return 0 }

        // la machine le joue : la piste choisie passe en SAMPLE, sa touche fait entendre 441 Hz
        tap(HB_HOME); _ = play(0.5)
        func hit() -> [Float] {
            var out: [Float] = [], l = [Float](repeating: 0, count: 512), r = l
            hm_key(0, true)
            for _ in 0..<34 { hm_render(&l, &r, 512, 0); out += l }
            hm_key(0, false); _ = play(1.5)
            return out
        }
        hm_sample_assign(0, 0); _ = play(0.1)
        let a = hit(), body = Array(a[4_000..<16_000])
        let turns = zip(body, body.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        check("la piste joue le son importé : \(turns) périodes, 120 attendues", abs(turns - 120) <= 1)
        hm_sample_assign(0, 1); _ = play(0.1)
        let low = Array(hit()[2_000..<10_000]), slow = zip(low, low.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        check("une autre case, un autre son : \(slow) périodes, 9 attendues", abs(slow - 9) <= 1)
        check("le projet est à enregistrer", hm_state().unsaved & 1 == 1)
        hm_save(); _ = play(4)

        // en pleine lecture, pendant que la piste joue ce jeu
        tap(HB_PLAY); _ = play(0.5)
        check("remplacer pendant la lecture", add([tone], 0, at: 1) == (1, []) && bank.sets[0].count == 5 && bank.sets[0][1].name == "ETE 440" && hm_state().playing && play(2) > 0.01)
        bank.undo(); pump { !bank.busy }
        check("annuler rend le jeu d'avant", bank.sets[0].map(\.name) == ["ETE 440", "KICK", "SNARE", "HAT", "CLAP"])
        tap(HB_PLAY); _ = play(0.5)

        // la place : un lot trop gros en pleine qualité est allégé, le trop long et le trop nombreux sont refusés
        let big = (1...16).map { i in file("coup \(i)", 44_100, 0.35) { t in sin(2 * .pi * 80 * Double(i) * t) } }
        check("16 sons de 0,35 s dans USR2, allégés", add(big, 1) == (16, []) && bank.sets[1].count == 16 && bank.sets[1][0].hz < 23_000)
        check("le 17e est refusé", { let r = add([tone], 1); return r.0 == 0 && r.1.count == 1 }())
        check("40 s : refusé", { let r = add([file("long", 22_050, 40, { sin($0 * 900) })], 2); return r.0 == 0 && r.1.count == 1 }())
        let text = box.appendingPathComponent("note.wav")
        try? "bonjour".write(to: text, atomically: true, encoding: .utf8)
        check("un faux WAV est refusé, le bon passe", { let r = add([text, tone], 2); return r.0 == 1 && r.1.count == 1 }())
        var emptied = false
        bank.put(2, []) { emptied = $0 == nil }
        pump { !bank.busy }
        check("vider un jeu", emptied && bank.sets[2].isEmpty)

        var flash = [UInt8](repeating: 0, count: Int(HM_FLASH))
        _ = play(0.5)
        check("la mémoire est à écrire", hm_take_flash(&flash))
        hm_boot(flash); _ = play(0.5)
        let again = SampleBank()
        again.load()
        check("rallumage : les jeux sont là", again.sets == bank.sets)
        tap(HB_HOME); _ = play(0.5)
        let b = Array(hit()[2_000..<10_000]), back = zip(b, b.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        check("rallumage : la piste joue toujours son sample (\(back))", abs(back - 9) <= 1)
        print(fails == 0 ? "tout est bon" : "\(fails) échec(s)")
        return fails
    }

    /// Une boucle dont on connaît chaque coup : retrouvée, rangée, puis rejouée par le firmware au même endroit.
    static func chops() -> Int32 {
        var fails: Int32 = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); if !ok { fails += 1 } }
        // 2 mesures à 97 BPM, des coups francs, certains à côté de la grille
        let hz = 44_100.0, bpm = 97.0, step = hz * 60 / bpm / 4, n = Int((step * 32).rounded())
        let places = [0, 2.3, 4, 7, 8.2, 10, 12, 14.7, 16, 18, 20.2, 23, 24, 26.3, 28, 30], at = places.map { Int(($0 * step).rounded()) }
        var x = [Float](repeating: 0, count: n)
        for (i, a) in at.enumerated() {
            let f = [60.0, 900, 220, 3000][i % 4]
            for k in 0..<min(n - a, Int(hz * 0.12)) { x[a + k] += Float(0.8 * sin(2 * .pi * f * (Double(k) + 0.5) / hz) * exp(-Double(k) / hz * 40)) }
        }
        var c = Chop(Source(name: "Break d'essai", x: x, hz: hz))
        check("tempo : \(c.tempo), 97 attendu, \(c.whole) temps", abs(c.tempo - 97) < 0.1 && c.whole == 8)
        let far = zip(c.cuts, at.dropFirst()).map { abs($0 - $1) }.max() ?? .max
        check("les 15 coups après le premier : \(c.cuts.count) trouvés, au pire à \(far) échantillons", c.cuts.count == 15 && far < 90)
        c.method = .equal; c.parts = 8
        check("8 tranches égales", c.slices.count == 8)
        c.method = .beats; c.division = 8
        check("tous les 1/8 : \(c.slices.count) tranches", c.slices.count == 16)
        c.setTempo(48.5)
        check("tempo divisé par deux : \(c.slices.count) tranches", c.slices.count == 8)
        c.setTempo(97); c.method = .hits
        let p = c.pattern(count: 16, first: 0)
        check("motif de 32 pas, coups et décalages justes", p.chop.count == 32 && (0..<16).allSatisfy { i in
            p.chop.firstIndex(of: Int8(i)).map { abs(Double($0) + Double(p.micro[$0]) / 100 - places[i]) < 0.03 } ?? false
        })
        let half = c.pattern(count: 9, first: 3)
        check("9 tranches sur 16 : le motif s'arrête à la mesure (\(half.chop.count) pas)", half.chop.count == 32 || half.chop.count == 16)

        hm_boot(nil); _ = play(0.5)
        var flash = [UInt8](repeating: 0, count: Int(HM_FLASH))
        _ = hm_take_flash(&flash)
        func pump(_ until: () -> Bool) {
            let end = Date(timeIntervalSinceNow: 20)
            while !until(), Date() < end { _ = play(0.03); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        }
        // des locks et un motif existants, qui doivent revenir après annulation
        tap(HB_PLAY); _ = play(2); tap(HB_PLAY); _ = play(5)       // la machine laisse à l'écran la trace d'une lecture
        let before = screen()
        let bank = SampleBank(), view = ChopView(bank)
        bank.load()
        view.open(c.source)
        var answer: String??
        view.store(true) { answer = .some($0) }
        pump { answer != nil }
        _ = play(0.5)
        check("REJOUER : rangé et posé", answer == .some(.none) && bank.sets[0].count == 16 && hm_state().unsaved & 1 == 1)

        // seule la piste 1 joue ; le projet passe au tempo de la boucle
        for k in 1..<8 { eng_test_mute(UInt32(k)) }
        eng_test_bpm(97)
        _ = play(1)
        var out: [Float] = [], l = [Float](repeating: 0, count: 256), r = l
        hm_button(UInt32(HB_PLAY), true); hm_button(UInt32(HB_PLAY), false)
        for _ in 0..<Int((step * 34) / 256) { hm_render(&l, &r, 256, 0); out += l }
        tap(HB_PLAY)
        let heard = Chop.hits([Float](repeating: 0, count: 4410) + out, hz, 50).map { $0 - 4410 }
        let zero = heard.first ?? 0
        // chaque coup de la boucle doit avoir un coup entendu, au même instant
        let errors = at.map { a in heard.map { abs($0 - zero - a) }.min() ?? .max }
        check("la machine rejoue les 16 coups à leur place : au pire \(String(format: "%.1f", Double(errors.max() ?? 0) / 44.1)) ms", (errors.max() ?? .max) < 353)

        bank.undo(); pump { !bank.busy && hm_loop_result() != 0 }
        eng_test_bpm(120); for k in 1..<8 { eng_test_mute(UInt32(k)) }
        _ = play(5)
        check("annuler : le jeu est vide", bank.sets[0].isEmpty)
        check("annuler : le projet est exactement celui d'avant", hm_state().unsaved & 1 == 0)
        check("annuler : l'écran aussi", similar(screen(), before))
        // le trajet de l'app : un fichier déposé sur la fenêtre, l'établi, des gestes de souris, REJOUER, ⌘Z
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("Boucle essai \(UUID().uuidString.prefix(4)).wav")
        defer { try? FileManager.default.removeItem(at: u) }
        let pad = [Float](repeating: 0, count: 2200), long = pad + x + pad       // le blanc d'un MP3
        if let f = try? WavFile(u) { long.flatMap { [$0, $0] }.withUnsafeBufferPointer { try? f.write($0) }; try? f.close() }
        let desk = Desk(frame: CGRect(origin: .zero, size: Desk.design)), w = NSWindow(contentRect: desk.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = desk
        desk.shelf.muted = true; desk.shelf.drawer = .samples
        let v = desk.shelf.samples, b = v.bench
        func click(_ p: CGPoint, _ count: Int = 1, to q: CGPoint? = nil) {
            func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: b.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
            }
            b.mouseDown(with: e(.leftMouseDown, p))
            if let q { b.mouseDragged(with: e(.leftMouseDragged, q)) }
            b.mouseUp(with: e(.leftMouseUp, q ?? p))
        }
        v.drop([u]); pump { !b.isHidden }
        check("la boucle déposée s'ouvre sur l'établi", !b.isHidden && b.chop?.cuts.count == 16)
        check("tempo malgré le blanc : \(b.chop?.tempo ?? 0)", b.chop?.tempo == 97)
        let count = b.chop?.cuts.count ?? 0
        click(CGPoint(x: 27, y: 40), 2)
        check("double-clic : une coupe de plus", b.chop?.cuts.count == count + 1)
        click(CGPoint(x: 27, y: 40), 2)
        check("double-clic dessus : enlevée", b.chop?.cuts.count == count)
        let c1 = b.chop!.cuts[2], px = CGFloat(c1) / CGFloat(long.count) * 490
        click(CGPoint(x: px, y: 40), to: CGPoint(x: px + 6, y: 40))
        check("glisser : la coupe bouge", b.chop!.cuts[2] > c1 && b.chop!.cuts.count == count)
        click(CGPoint(x: 750, y: 26), to: CGPoint(x: 750, y: 6))
        check("le bouton rond : sensibilité \(Int(b.chop!.sensitivity))", b.chop!.sensitivity == 70)
        click(CGPoint(x: ChopView.box(.half).midX, y: ChopView.box(.half).midY)); click(CGPoint(x: ChopView.box(.double).midX, y: ChopView.box(.double).midY))
        check("÷2 puis ×2", b.chop?.tempo == 97)
        let old = v.bank.sets[0].count
        click(CGPoint(x: ChopView.box(.replay).midX, y: ChopView.box(.replay).midY)); pump { b.isHidden }
        check("REJOUER d'un clic : 16 tranches, message « \(desk.machine.guestHint ?? "") »", old == 0 && v.bank.sets[0].count == 16 && desk.machine.guestHint?.contains("projet à 120") == true)
        v.bank.undo(); pump { !v.bank.busy && hm_loop_result() != 0 }; _ = play(1)
        check("⌘Z : tout est rendu", v.bank.sets[0].isEmpty && hm_state().unsaved & 1 == 0)
        // un vrai fichier : HORTATOR_BOUCLES=<dossier>
        if let d = ProcessInfo.processInfo.environment["HORTATOR_BOUCLES"] {
            for u in ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: d), includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path < $1.path }) {
                guard let s = try? Source(u, trim: false) else { continue }
                let t0 = Date(), k = Chop(s), ms = Int(Date().timeIntervalSince(t0) * 1000)
                let parts = k.slices.enumerated().map { k.part($1, $0) }, plan = bank.plan(parts, in: 0)
                print("     ", u.lastPathComponent, String(format: "%.2f s", Double(s.x.count) / s.hz), k.tempo, "BPM", k.whole, "temps,", k.slices.count, "tranches,", plan?.count ?? 0, "rangées à", Int(plan?.hz ?? 0), "Hz,", k.pattern(count: plan?.count ?? 0, first: 0).chop.count, "pas,", ms, "ms")
            }
        }
        print(fails == 0 ? "tout est bon" : "\(fails) échec(s)")
        return fails
    }

    /// Un vrai aller-retour par CoreMIDI, avec le son en marche (muet) : notes, horloge, MIDI LEARN.
    static func midi() -> Int32 {
        setenv("HORTATOR_MUTE", "1", 1)
        var fails: Int32 = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); if !ok { fails += 1 } }
        func wait(_ s: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) }
        func peak(_ s: Double) -> Float { var l: Float = 0, r: Float = 0; hm_take_peaks(&l, &r); wait(s); hm_take_peaks(&l, &r); return max(l, r) }
        hm_boot(nil)
        let a = Audio(), m = MIDI(), kept = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("midi.") }
        defer {
            a.stop(); m.stop()
            for k in ["midi.nom", "midi.id", "midi.aucune"] { UserDefaults.standard.set(kept[k], forKey: k) }
        }
        var client = MIDIClientRef(), source = MIDIEndpointRef(), id: Int32 = 0
        MIDIClientCreateWithBlock("Essai" as CFString, &client, nil)
        MIDISourceCreateWithProtocol(client, "Essai Hortator" as CFString, ._1_0, &source)
        MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &id)
        defer { MIDIClientDispose(client) }
        func send(_ word: UInt32) {
            var list = MIDIEventList(), w = word
            let p = MIDIEventListInit(&list, ._1_0)
            _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, p, mach_absolute_time(), 1, &w)
            MIDIReceivedEventList(source, &list)
        }
        func voice(_ s: UInt32, _ d1: UInt32, _ d2: UInt32) { send(2 << 28 | s << 16 | d1 << 8 | d2) }
        func real(_ s: UInt32) { send(1 << 28 | s << 16) }
        a.start(); m.start()
        m.choice = .one(id, "Essai Hortator")
        wait(1)
        check("silence avant la note", peak(0.4) < 0.001)
        voice(0x99, 36, 110)
        check("la note 36, canal 10, frappe la grosse caisse", peak(0.4) > 0.01)
        check("le voyant l'a vue", hm_state().midi_seen == 1)
        wait(2)
        voice(0x90, 36, 110)
        check("canal 1 : rien (la machine écoute le 10)", peak(0.4) < 0.001)
        m.choice = .none; wait(0.3); voice(0x99, 36, 110)
        check("aucune entrée : rien", peak(0.4) < 0.001)
        m.choice = .one(id, "Essai Hortator"); wait(0.3)

        // une rafale plus grosse que le tampon du firmware, puis une note : rien ne doit être jeté
        for i in 0..<300 { voice(0xB9, 20, UInt32(i & 127)) }
        voice(0x99, 36, 110)
        check("300 messages d'un coup, puis une note : elle sonne", peak(0.6) > 0.01)

        // horloge à 140, depuis un fil à part, départ et arrêt compris
        hm_follow_clock(true); wait(0.3)
        check("CLK suit le MIDI", hm_state().clock == 1)
        let done = DispatchSemaphore(value: 0)
        let th = Thread {
            var t = mach_timebase_info(); mach_timebase_info(&t)
            let tick = 60e9 / 140 / 24 * Double(t.denom) / Double(t.numer), t0 = Double(mach_absolute_time())
            real(0xFA)
            for i in 0..<Int(140.0 / 60 * 24 * 12) { mach_wait_until(UInt64(t0 + Double(i + 1) * tick)); real(0xF8) }
            real(0xFC); done.signal()
        }
        th.qualityOfService = .userInteractive; th.start()
        wait(4)
        check("Start : la machine joue", hm_state().playing)
        var seen = Set<UInt32>()
        for _ in 0..<70 { wait(0.1); seen.insert(hm_state().bpm) }
        check("horloge à 140 : tempo lu \(seen.sorted())", seen.allSatisfy { (139...141).contains($0) })
        while done.wait(timeout: .now()) != .success { wait(0.05) }
        wait(0.3)
        check("Stop : elle s'arrête", !hm_state().playing)
        hm_follow_clock(false); wait(0.3)
        check("retour à son propre tempo", hm_state().clock == 0)

        // MIDI LEARN, comme au manuel : GLO tenu + sol4, tourner KNOB 2 sur EDIT, envoyer un CC
        func press(_ b: Int) { hm_button(UInt32(b), true); wait(0.08); hm_button(UInt32(b), false); wait(0.2) }
        press(HB_EDIT)
        hm_button(UInt32(HB_GLO), true); wait(0.6); hm_key(14, true); wait(0.1); hm_key(14, false); wait(0.2); hm_button(UInt32(HB_GLO), false); wait(0.3)
        hm_encoder(UInt32(HE_K2), 1); wait(0.3)
        voice(0xB0, 74, 64); wait(0.3)
        press(HB_OCTUP); wait(4)
        voice(0xB0, 74, 0); wait(4)
        let low = screen()
        voice(0xB0, 74, 127); wait(4)
        let high = screen()
        voice(0xB0, 74, 0); wait(4)
        check("MIDI LEARN : le CC 74 tourne le réglage appris", low != high && similar(low, screen()))
        print(fails == 0 ? "tout est bon" : "\(fails) échec(s)")
        return fails
    }

    /// La sortie MIDI : d'abord sans CoreMIDI, à l'échantillon, contre le son ; puis pour de vrai, vers une fausse machine.
    static func midiOut() -> Int32 {
        setenv("HORTATOR_MUTE", "1", 1)
        setvbuf(stdout, nil, _IOLBF, 0)
        var fails: Int32 = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); if !ok { fails += 1 } }
        var tb = mach_timebase_info(); mach_timebase_info(&tb)
        let tick = 1e9 / 44_100 * Double(tb.denom) / Double(tb.numer), zero = mach_absolute_time()
        struct Msg { var at: Int, st: Int, d1: Int, d2: Int; var ch: Int { st & 15 }; var on: Bool { st >> 4 == 9 }; var off: Bool { st >> 4 == 8 } }
        var clock = 0
        /// fait tourner la machine ; rend le son, et les messages avec leur place dans ce son
        func roll(_ seconds: Double) -> ([Float], [Msg]) {
            var l = [Float](repeating: 0, count: 256), r = l, all: [Float] = [], out: [Msg] = [], got = [hm_out_t](repeating: hm_out_t(), count: 256)
            let start = clock
            for _ in 0..<Int(seconds * 44_100 / 256) {
                hm_render(&l, &r, 256, zero + UInt64(Double(clock) * tick)); clock += 256
                all += zip(l, r).map { max(abs($0), abs($1)) }
                let n = Int(hm_out_read(&got, 256))
                for e in got.prefix(n) {
                    out.append(Msg(at: Int((Double(Int64(bitPattern: e.time &- zero)) / tick).rounded()) - start, st: Int(e.packet >> 8 & 255), d1: Int(e.packet >> 16 & 127), d2: Int(e.packet >> 24 & 127)))
                }
            }
            return (all, out)
        }
        func press(_ b: Int) { hm_button(UInt32(b), true); _ = roll(0.06); hm_button(UInt32(b), false) }
        hm_boot(nil); _ = roll(0.5)
        var p = hm_pattern_t()
        func lanes() -> [Lane] { _ = roll(0.1); hm_pattern(&p); return withUnsafeBytes(of: &p.track) { b in (0..<8).map { Lane(b.load(fromByteOffset: $0 * MemoryLayout<hm_track_t>.stride, as: hm_track_t.self)) } } }
        func put(_ k: Int, _ i: Int, _ f: (inout hm_step_t) -> Void) { var s = hm_step_t(); f(&s); hm_step(&p, UInt32(k), UInt32(i), s) }
        func empty() { let l = lanes(); for k in 0..<8 { for i in 0..<l[k].length { put(k, i) { _ in } } } }

        check("à l'arrêt, rien ne part", roll(1).1.isEmpty)
        let want = lanes().map { $0.steps.prefix(16).filter { $0.on }.count }
        hm_button(UInt32(HB_PLAY), true)
        var (_, m) = roll(1.98)                          // une mesure à 120, moins un cheveu
        hm_button(UInt32(HB_PLAY), false)
        let ons = Dictionary(grouping: m.filter { $0.on }) { $0.d1 }.mapValues { $0.count }.sorted { $0.key < $1.key }
        print("      (frappes par note : \(ons.map { "\($0.key):\($0.value)" }.joined(separator: " ")), pas allumés : \(want))")
        check("chaque piste envoie autant de notes que de pas", m.allSatisfy { $0.ch == 9 } && m.filter { $0.on }.count == want.reduce(0, +))
        press(HB_PLAY)
        m += roll(1).1
        check("toutes les notes sont refermées", Dictionary(grouping: m.filter { $0.on || $0.off }) { $0.d1 }.values.allSatisfy { $0.filter { $0.on }.count == $0.filter { $0.off }.count })

        // à l'heure du son : une seule piste, on compare au premier échantillon entendu
        empty(); put(0, 0) { $0.on = true; $0.acc = true }; put(0, 6) { $0.on = true }; put(0, 11) { $0.on = true; $0.micro = 30 }
        _ = roll(1)
        hm_button(UInt32(HB_PLAY), true); let (sound, one) = roll(1.9); hm_button(UInt32(HB_PLAY), false)
        press(HB_PLAY); _ = roll(1)
        let hits = one.filter { $0.on }
        let gaps = hits.filter { $0.at + 2000 < sound.count }.map { h -> Int in
            let from = max(0, h.at - 20)
            return (sound[from..<h.at + 2000].firstIndex { $0 > 0.0005 } ?? 99_999) - h.at
        }
        print("      (écart au premier échantillon audible : \(gaps))")
        check("trois frappes, la première accentuée", hits.count == 3 && hits[0].d2 == 127 && hits[1].d2 == 96)
        check("la première part avec le son", !gaps.isEmpty && (0...8).contains(gaps[0]))
        let step = 44_100.0 * 60 / 120 / 4
        check("les pas tombent juste, décalage compris", hits.count == 3 && abs(Double(hits[1].at - hits[0].at) - 6 * step) <= 32 && abs(Double(hits[2].at - hits[0].at) - 11.3 * step) <= 32)

        // couper, puis le MIDI reçu qui ne repart pas
        hm_mute(0); _ = roll(0.2); press(HB_PLAY)
        check("piste coupée : rien ne part", roll(2).1.filter { $0.on }.isEmpty)
        press(HB_PLAY); hm_mute(0); _ = roll(0.5)
        hm_midi(0x09 | 0x99 << 8 | 36 << 16 | 100 << 24, zero + UInt64(Double(clock) * tick))
        let (heard, echo) = roll(0.5)
        check("une note reçue sonne, et n'est pas renvoyée", heard.max()! > 0.01 && echo.isEmpty)

        // une touche tenue tient la note
        press(HB_HOME); _ = roll(0.5)
        hm_key(0, true); let down = roll(0.8).1; hm_key(0, false); let up = roll(0.2).1
        check("une touche tenue tient sa note", down.filter { $0.on }.count == 1 && down.filter { $0.off }.isEmpty && up.filter { $0.off }.count == 1)
        press(HB_HOME); _ = roll(0.5)

        // ACID : durée vraie, glissé, tenu
        eng_test_track(7, 1, 0); empty()
        put(7, 0) { $0.on = true; $0.nt = -24; $0.slide = true }; put(7, 1) { $0.on = true; $0.nt = -12 }; put(7, 4) { $0.on = true; $0.nt = -20 }; put(7, 5) { $0.tie = true }; put(7, 6) { $0.tie = true }
        _ = roll(1); hm_button(UInt32(HB_PLAY), true); m = roll(1.9).1; hm_button(UInt32(HB_PLAY), false); press(HB_PLAY); _ = roll(1)
        let a = m.filter { $0.on || $0.off }
        print("      (ACID : " + a.map { "\($0.on ? "+" : "-")\($0.d1)@\(String(format: "%.2f", Double($0.at - a[0].at) / step))" }.joined(separator: " ") + ")")
        check("ACID sort sur son canal, le 8", !a.isEmpty && a.allSatisfy { $0.ch == 7 })
        check("un glissé enchaîne sans trou", a.count == 6 && a[0].d1 == 36 && a[1].on && a[1].d1 == 48 && a[2].off && a[2].d1 == 36 && a[3].off && a[3].d1 == 48)
        check("un pas tenu dure trois pas", a.count == 6 && a[4].d1 == 40 && a[5].off && abs(Double(a[5].at - a[4].at) / step - 3) < 0.1)

        // un canal par piste, en hauteur
        hm_out_mode(UInt32(HM_OUT_TRACKS)); empty(); put(2, 0) { $0.on = true; $0.nt = 5; $0.rat = 2 }; _ = roll(1)
        hm_button(UInt32(HB_PLAY), true); m = roll(1.9).1.filter { $0.on }; hm_button(UInt32(HB_PLAY), false); press(HB_PLAY); _ = roll(1)
        check("un canal par piste : piste 3, trois frappes en fa", m.count == 3 && m.allSatisfy { $0.ch == 2 && $0.d1 == 65 })
        check("roulé réparti dans le pas", m.count == 3 && abs(Double(m[2].at - m[0].at) - step * 2 / 3) <= 40)
        hm_out_mode(UInt32(HM_OUT_DRUMS))

        // l'horloge
        hm_send_clock(true); _ = roll(0.3)
        check("l'horloge est demandée à la machine (GLO SYNC)", hm_state().sends_clock)
        hm_button(UInt32(HB_PLAY), true); m = roll(4).1; hm_button(UInt32(HB_PLAY), false); press(HB_PLAY); let end = roll(0.5).1
        let rt = m.filter { $0.st >= 0xF8 }, beats = rt.filter { $0.st == 0xF8 }.map { $0.at }
        check("Start d'abord, avant la première note", m.first?.st == 0xFA && m.filter { $0.st == 0xFA }.count == 1)
        let d = zip(beats.dropFirst(), beats).map { $0 - $1 }
        print("      (\(beats.count) tops en 4 s, écarts \(d.min() ?? 0) à \(d.max() ?? 0) échantillons, attendu 918,75)")
        check("24 tops par temps, réguliers", (190...192).contains(beats.count) && d.allSatisfy { (917...920).contains($0) })
        print("      (premier top à \(beats.first ?? -1), première note à \(m.first { $0.on }?.at ?? -1))")
        check("le premier top est sur la première note, à moins d'une milliseconde", abs((beats.first ?? 9999) - (m.first { $0.on }?.at ?? 0)) <= 32)
        check("Stop à l'arrêt, puis plus rien", end.filter { $0.st == 0xFC }.count <= 1 && roll(1).1.isEmpty)
        hm_send_clock(false); _ = roll(0.3)
        check("horloge coupée", !hm_state().sends_clock)

        // pour de vrai : une fausse machine, un faux Logic qui écoute le port virtuel
        let keep = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("midi.") }
        defer { for k in ["midi.nom", "midi.id", "midi.aucune", "midi.vers.nom", "midi.vers.id", "midi.vers.aucune", "midi.vers.canaux"] { UserDefaults.standard.set(keep[k], forKey: k) } }
        final class Ear { let lock = NSLock(); var got: [(word: UInt32, time: UInt64, came: UInt64)] = []
            func hear(_ l: UnsafePointer<MIDIEventList>) { let now = mach_absolute_time(); lock.lock(); for p in l.unsafeSequence() { let n = Int(p.pointee.wordCount), t = p.pointee.timeStamp; withUnsafeBytes(of: p.pointee.words) { for w in $0.bindMemory(to: UInt32.self).prefix(n) { got.append((w, t, now)) } } }; lock.unlock() }
            func take() -> [(word: UInt32, time: UInt64, came: UInt64)] { lock.lock(); defer { got = []; lock.unlock() }; return got } }
        let synth = Ear(), logic = Ear()
        var client = MIDIClientRef(), dest = MIDIEndpointRef(), port = MIDIPortRef(), id: Int32 = 0
        MIDIClientCreateWithBlock("Essai" as CFString, &client, nil); defer { MIDIClientDispose(client) }
        MIDIDestinationCreateWithProtocol(client, "Essai synthé" as CFString, ._1_0, &dest) { l, _ in synth.hear(l) }
        MIDIObjectGetIntegerProperty(dest, kMIDIPropertyUniqueID, &id)
        MIDIInputPortCreateWithProtocol(client, "Écoute" as CFString, ._1_0, &port) { l, _ in logic.hear(l) }
        func wait(_ s: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) }
        let audio = Audio(), midi = MIDI()
        midi.choice = .none; midi.mode = 0; midi.target = .none
        audio.start(); midi.start(); wait(0.5)
        for i in 0..<MIDIGetNumberOfSources() {
            let e = MIDIGetSource(i); var n: Unmanaged<CFString>?, u: Int32 = 0
            MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &n); MIDIObjectGetIntegerProperty(e, kMIDIPropertyUniqueID, &u)
            if n?.takeRetainedValue() as String? == "Hortator", u == 0x484F5255 { MIDIPortConnectSource(port, e, nil) }
        }
        check("la fausse machine est dans la liste, pas nos propres ports", MIDI.destinations().contains { $0.id == id } && !(MIDI.destinations() + MIDI.sources()).contains { $0.name == "Hortator" })
        midi.target = .one(id, "Essai synthé"); wait(0.2)
        _ = synth.take(); _ = logic.take()
        hm_pattern(&p); for i in 0..<16 { put(0, i) { $0.on = true } }
        wait(0.3); hm_button(UInt32(HB_PLAY), true); wait(0.1); hm_button(UInt32(HB_PLAY), false); wait(6)
        print("      (lecture : \(hm_state().playing), notes parties : \(hm_state().midi_sent))")
        let far = synth.take(), near = logic.take(), ms = 1e6 * Double(tb.denom) / Double(tb.numer)
        func report(_ what: String, _ g: [(word: UInt32, time: UInt64, came: UInt64)]) {
            let on = g.filter { $0.word >> 20 == 0x209 && $0.word >> 8 & 127 == 36 }.dropFirst(8)
            let late = on.map { Double(Int64(bitPattern: $0.came &- $0.time)) / ms }.sorted(), gap = zip(on.dropFirst(), on).map { Double($0.time - $1.time) / ms }
            print(String(format: "      (%@ : %d notes ; arrivée après l'heure : médiane %.2f ms, pire %.2f ms ; écart entre pas %.2f à %.2f ms)", what, on.count, late.isEmpty ? 0 : late[late.count / 2], late.last ?? 0, gap.min() ?? 0, gap.max() ?? 0))
            check("\(what) : tout arrive, à l'heure", on.count > 30 && late[late.count / 2] < 2 && late.first! > -1 && gap.allSatisfy { abs($0 - 125) < 1.5 })
        }
        report("vers l'appareil", far); report("par le port virtuel", near)
        // quitter au milieu d'une note tenue : elle ne reste pas ouverte
        hm_button(UInt32(HB_PLAY), true); wait(0.1); hm_button(UInt32(HB_PLAY), false); wait(1)
        hm_button(UInt32(HB_HOME), true); wait(0.1); hm_button(UInt32(HB_HOME), false); wait(0.3); hm_key(0, true); wait(0.3)
        let held = far + synth.take()
        let before = held.reduce(0) { $0 + ($1.word >> 20 == 0x209 ? 1 : $1.word >> 20 == 0x208 ? -1 : 0) }
        audio.stop(); midi.stop(); wait(0.2)
        let rest = synth.take().reduce(before) { $0 + ($1.word >> 20 == 0x209 ? 1 : $1.word >> 20 == 0x208 ? -1 : 0) }
        print("      (ouvertes avant : \(before), après : \(rest) ; dernières : \(held.suffix(4).map { String($0.word, radix: 16) }))")
        check("quitter referme la note en cours", before == 1 && rest == 0)
        print(fails == 0 ? "tout est bon" : "\(fails) échec(s)")
        return fails
    }

    /// Un glisser venu d'ailleurs (source nil) ou de l'app, sans souris.
    private final class Drag: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("hortator-essai-\(UUID().uuidString)")), draggingSource: Any?, draggingLocation: NSPoint
        init(_ u: URL, from s: Any?, at p: NSPoint) { draggingSource = s; draggingLocation = p; super.init(); draggingPasteboard.clearContents(); draggingPasteboard.writeObjects([u as NSURL]) }
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { .copy }
        var draggedImageLocation: NSPoint { draggingLocation }
        var draggedImage: NSImage? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation = NSDraggingFormation.default, animatesToDestination = false, numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to p: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for v: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using f: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }

    /// Allume la machine sur une mémoire, joue 8 s, écrit les échantillons bruts : un processus par allumage, pour comparer à l'échantillon près.
    static func render(_ memory: String, _ out: String) -> Int32 {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: memory)), d.count == Int(HM_FLASH) else { return 1 }
        hm_boot([UInt8](d)); _ = play(0.5)
        hm_button(UInt32(HB_PLAY), true); hm_button(UInt32(HB_PLAY), false)
        var l = [Float](repeating: 0, count: 512), r = l, all: [Float] = []
        for _ in 0..<700 { hm_render(&l, &r, 512, 0); all += l; all += r }
        return (try? all.withUnsafeBytes { try Data($0).write(to: URL(fileURLWithPath: out)) }) == nil ? 1 : 0
    }

    /// Garder, ouvrir, annuler : par les gestes de l'app, dans un dossier neuf.
    static func projects(on given: String? = nil) -> Int32 {
        let box = FileManager.default.temporaryDirectory.appendingPathComponent("hortator-" + UUID().uuidString, isDirectory: true)
        setenv("HORTATOR_SUPPORT", box.path, 1)
        guard Project.folder.path.hasPrefix(box.path) else { print("dossier d'essai refusé"); return 1 }
        try? FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: box) }
        var fails: Int32 = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); if !ok { fails += 1 } }
        func pump(_ until: () -> Bool) {
            let end = Date(timeIntervalSinceNow: 15)
            while !until(), Date() < end { _ = play(0.03); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        }
        func flash() -> [UInt8] { var f = [UInt8](repeating: 0, count: Int(HM_FLASH)); _ = play(0.5); _ = hm_take_flash(&f); return f }
        func read(_ s: Int, _ kits: [[Sample]] = [[], [], []]) -> Project? {
            var r: Project?, ok = false
            Project.read(s, kits: kits) { p, _ in r = p; ok = true }
            pump { ok }
            return r
        }
        func slots() -> [hm_slot_t] { var a = [hm_slot_t](repeating: hm_slot_t(), count: 4); _ = play(1); hm_slots(&a); return a }
        /// ce que la machine joue après un allumage sur cette mémoire
        func sound(_ f: [UInt8]) -> [Float] {
            let a = box.appendingPathComponent("m.bin"), b = box.appendingPathComponent("s.raw"), p = Process()
            try! Data(f).write(to: a)
            p.executableURL = Bundle.main.executableURL; p.arguments = ["--rendu", a.path, b.path]
            try! p.run(); p.waitUntilExit()
            return (try? Data(contentsOf: b))?.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } ?? []
        }

        hm_boot(nil)
        let desk = Desk(frame: CGRect(origin: .zero, size: Desk.design)), w = NSWindow(contentRect: desk.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = desk
        desk.shelf.muted = true; desk.shelf.drawer = .projects
        let v = desk.shelf.projects, bank = v.bank
        var asked: [String] = [], answers: [Int] = []
        v.ask = { t, _, _, s in asked.append(t); return (answers.isEmpty ? 0 : answers.removeFirst(), s ?? 0) }
        func open(_ u: URL, _ s: Int) -> Bool { var r: Bool?; v.open(u, in: s) { r = $0 }; pump { r != nil }; _ = play(0.3); return r ?? false }
        func keep(_ s: Int) -> URL? { var r: URL?, ok = false; v.keep(s) { r = $0; ok = true }; pump { ok }; pump { v.disks.allSatisfy { $0.project != nil || $0.problem != nil } }; return r }
        func undo() { bank.undo(); pump { !bank.busy && !v.busy && !(hm_project_result() == 0) }; _ = play(0.5) }

        let all = (0..<4).map { read($0)! }
        if given == nil { for (i, p) in all.enumerated() { print("      \(ProjectsView.letters[i]) : \(p.info.name), \(p.info.bpm) BPM, \(p.info.variations) variation(s), \(p.info.locks) verrou(s), \(p.info.models.joined(separator: " "))") } }
        check("les quatre projets se lisent, noms et tempos compris", zip(all, slots()).allSatisfy { $0.info.name == Project.text($1.name) && $0.info.bpm == Int($1.bpm) && $1.filled })
        check("lire ne modifie rien", hm_state().unsaved == 0 && !{ var f = [UInt8](repeating: 0, count: Int(HM_FLASH)); _ = hm_take_flash(&f); return hm_take_flash(&f) }())

        // d'autres sons que le projet, pour les conflits
        let tone = (0..<8000).map { (i: Int) -> Int16 in let t = Double(i); return Int16(12_000 * sin(t * 0.05) * exp(-t / 2500)) }
        let mine = [Sample(name: "TON", pcm: tone, hz: 22_050), Sample(name: "BIS", pcm: Array(tone.reversed()), hz: 22_050)]
        if let given {
            let file = URL(fileURLWithPath: given), edited = try! Project(file)
            // sur une machine neuve : les samples suivent, puis repartent
            answers = [1]
            check("machine neuve : le projet apporte ses samples", bank.sets[0].isEmpty && open(file, 1) && bank.sets[0] == mine && read(1, bank.sets)?.same(edited) == true)
            undo()
            check("⌘Z : l'emplacement et le jeu sont rendus", bank.sets[0].isEmpty && read(1)?.same(all[1]) == true)
            // glisser une disquette : seulement sur un emplacement ; un fichier du Finder : partout
            func drag(_ from: Any?, _ p: CGPoint) -> Bool {
                let i = Drag(file, from: from, at: v.convert(CGPoint(x: p.x * v.bounds.width / ProjectsView.design.width, y: p.y * v.bounds.width / ProjectsView.design.width), to: nil))
                guard desk.draggingEntered(i) == .copy, desk.performDragOperation(i) else { desk.draggingExited(i); return false }
                desk.draggingEnded(i)
                pump { v.busy }; pump { !v.busy && !bank.busy }; _ = play(0.3)
                return true
            }
            let b = CGPoint(x: v.plate(1).midX, y: v.plate(1).midY)
            check("une disquette lâchée à côté ne fait rien", !drag(v, CGPoint(x: 600, y: 40)))
            answers = [1]
            check("glissée sur B, elle s'y ouvre", drag(v, b) && read(1, bank.sets)?.same(edited) == true && hm_state().loaded == 1)
            undo()
            answers = [1]
            check("un fichier du Finder s'ouvre dans l'emplacement visé", drag(nil, b) && read(1, bank.sets)?.same(edited) == true)
            undo()
            check("⌘Z rend B", read(1)?.same(all[1]) == true)
            // d'autres sons sont déjà là
            bank.put(0, [mine[1]]); pump { !bank.busy }
            answers = [1, 1]; asked = []
            check("d'autres sons sont là : la question est posée, on garde les siens", open(file, 1) && asked.count == 2 && bank.sets[0] == [mine[1]])
            undo()
            answers = [1, 0]
            check("ou on prend ceux du fichier", open(file, 1) && bank.sets[0] == mine)
            undo()
            check("⌘Z : les autres sons reviennent", bank.sets[0] == [mine[1]] && read(1)?.same(all[1]) == true)
            answers = [2]
            check("annuler la question ne change rien", !open(file, 1) && read(1)?.same(all[1]) == true)

            // en lecture, vers un emplacement vide, et retour
            var done = false
            Project.write(nil, to: 2, load: nil) { _, _ in done = true }; pump { done }
            check("un emplacement vidé l'est", !slots()[2].filled && read(2) == nil)
            asked = []; check("GARDER un emplacement vide : un message, pas de fichier", keep(2) == nil && asked.count == 1)
            tap(HB_PLAY)
            answers = [1]; asked = []
            check("en lecture : la machine s'arrête, le projet s'ouvre sans question sur l'emplacement", hm_state().playing && open(file, 2) && !hm_state().playing && hm_state().loaded == 2 && asked.count == 1)
            // on y travaille, puis ⌘Z : prévenu
            eng_test_fill(); _ = play(1)
            check("(le projet ouvert est modifié)", hm_state().unsaved & 4 == 4)
            answers = [0]; asked = []; undo()
            check("⌘Z après y avoir travaillé : la question protège le travail", asked.count == 1 && slots()[2].filled && hm_state().loaded == 2)
            answers = [1]; undo()
            check("confirmé : l'emplacement est vide de nouveau", !slots()[2].filled)

            // des fichiers abîmés ou étrangers
            let good = try! Data(contentsOf: file)
            func bad(_ n: String, _ d: Data) -> Bool { let u = box.appendingPathComponent(n); try! d.write(to: u); asked = []; answers = []; return !open(u, 1) && asked.count == 1 && read(1)?.same(all[1]) == true }
            var text = String(decoding: good, as: UTF8.self)
            check("un fichier étranger est refusé", bad("a.json", Data("{\"format\":\"autre\",\"version\":1}".utf8)))
            check("un fichier coupé est refusé", bad("b.hortator", good.prefix(good.count / 2)))
            let at = text.range(of: "\"record\"")!.upperBound, q = text.range(of: "\"data\" : \"", range: at..<text.endIndex)!.upperBound, i = text.index(q, offsetBy: 900)
            text.replaceSubrange(i...i, with: text[i] == "A" ? "B" : "A")
            check("un octet changé est refusé", bad("c.hortator", Data(text.utf8)))
            var r = edited.record; r[2000] ^= 1
            check("la machine refuse un enregistrement faux", (try? Project(record: r, locks: edited.locks, vars: edited.vars)) == nil)
            return fails
        }

        // un projet chargé de tout : réglage, verrou de pas, variation 2, samples, rien d'enregistré
        bank.put(0, mine); pump { !bank.busy }
        hm_sample_assign(0, 1); _ = play(0.2)
        tap(HB_HOME); tap(HB_EDIT); hm_encoder(UInt32(HE_K2), 9); _ = play(0.5)
        eng_test_fill(); _ = play(4)
        let pixels = screen(), edited = read(0, bank.sets)!
        check("les modifications en cours sont dans la copie", !edited.same(all[0]) && edited.info.sets == [0] && edited.samples.keys.sorted() == [0])
        check("nom, variation 2 et verrous compris", edited.info.name == "ESSAI" && edited.info.variations == 2 && edited.info.locks == 2 && !edited.vars.isEmpty)
        check("la machine garde les siennes, à enregistrer", hm_state().unsaved & 1 == 1 && similar(screen(), pixels))
        let file = keep(0)
        check("GARDER : un fichier, dans le dossier des projets", file.map { $0.deletingLastPathComponent().path == Project.folder.path } == true && v.disks.count == 1)
        check("le fichier relu est identique", (try? Project(file!))?.same(edited) == true)
        check("GARDER deux fois : pas de doublon", keep(0)?.lastPathComponent == file?.lastPathComponent && v.disks.count == 1)
        if let d = ProcessInfo.processInfo.environment["HORTATOR_COPIE"] { try? FileManager.default.copyItem(at: file!, to: URL(fileURLWithPath: d)) }

        // il part dans l'emplacement D, et doit y jouer exactement comme en A
        hm_save(); _ = play(4)
        let inA = flash()
        answers = [1]; asked = []
        check("ouvert dans D, après une question", open(file!, 3) && asked.count == 1 && hm_state().loaded == 3 && hm_state().unsaved == 0)
        check("D contient le projet, A n'a pas bougé", read(3, bank.sets)?.same(edited) == true && read(0, bank.sets)?.same(edited) == true)
        let inD = flash()
        undo()
        check("⌘Z : D est rendu, on revient sur A", read(3)?.same(all[3]) == true && hm_state().loaded == 0 && bank.sets[0] == mine)
        let kept = flash()

        // la suite sur une machine neuve : un autre processus, comme un premier lancement
        let child = Process()
        fflush(stdout)
        child.executableURL = Bundle.main.executableURL; child.arguments = ["--selftest-projets-neuve", file!.path]
        try! child.run(); child.waitUntilExit()
        fails += child.terminationStatus

        // le son, à l'échantillon près
        let again = sound(inA)
        let a = sound(inA), d = sound(inD), z = sound(kept)
        check("D sonne exactement comme A (\(a.count / 2) échantillons, niveau \(a.map(abs).max()!))", a == again && a == d && a.contains { abs($0) > 0.05 })
        check("après ⌘Z, A sonne toujours pareil", a == z)
        print(fails == 0 ? "tout est bon" : "\(fails) échec(s)")
        return fails == 0 ? 0 : 1
    }

    /// La vue large : des gestes de souris sur la fenêtre, relus dans la machine.
    static func steps() -> Int32 {
        var fails: Int32 = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); if !ok { fails += 1 } }
        hm_boot(nil); _ = play(0.5)
        let desk = Desk(frame: CGRect(origin: .zero, size: Desk.design)), v = desk.steps, bank = desk.shelf.samples.bank
        let w = NSWindow(contentRect: desk.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = desk
        func machine() -> [Lane] {                      // relu à la source, sans passer par la vue
            _ = play(0.15)
            var p = hm_pattern_t(); hm_pattern(&p)
            return withUnsafeBytes(of: &p.track) { b in (0..<8).map { Lane(b.load(fromByteOffset: $0 * MemoryLayout<hm_track_t>.stride, as: hm_track_t.self)) } }
        }
        func settle() { _ = play(0.15); v.refresh() }
        func event(_ t: NSEvent.EventType, _ p: CGPoint, _ f: NSEvent.ModifierFlags = []) -> NSEvent {
            let q = v.convert(CGPoint(x: p.x + PanelView.margin, y: p.y + PanelView.margin), to: nil)
            return NSEvent.mouseEvent(with: t, location: q, modifierFlags: f, timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func mid(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        func click(_ p: CGPoint, to q: CGPoint? = nil, _ f: NSEvent.ModifierFlags = []) {
            v.mouseDown(with: event(.leftMouseDown, p, f))
            if let q { v.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2))); v.mouseDragged(with: event(.leftMouseDragged, q)) }
            v.mouseUp(with: event(.leftMouseUp, q ?? p))
            settle()
        }
        func pad(_ k: Int, _ i: Int) -> CGPoint { mid(v.box(k, i)!) }
        func mode(_ m: StepsView.Layer) { click(mid(v.layerBox(m))) }
        func undo() { bank.undo(); settle() }
        func same(_ a: [Lane], _ b: [Lane]) -> Bool { zip(a, b).allSatisfy { $0.steps == $1.steps && $0.length == $1.length && $0.division == $1.division } }

        desk.machine.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: desk.machine.convert(CGPoint(x: Panel.flip.midX + PanelView.margin, y: Panel.flip.midY + PanelView.margin), to: nil),
                                                        modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        check("la languette retourne la machine", desk.wide && desk.machine.isHidden && !v.isHidden && w.firstResponder === v)
        settle()
        let start = machine()
        check("la vue montre les pas de la machine", same(start, v.lanes))

        // allumer, éteindre, peindre, accentuer
        let off = (0..<16).first { !start[1].steps[$0].on }!
        click(pad(1, off))
        var m = machine()
        check("un clic allume le pas, et choisit la piste", m[1].steps[off].on && !m[1].steps[off].acc && hm_state().track == 1)
        check("rien d'autre n'a bougé", (0..<8).allSatisfy { k in (0..<64).allSatisfy { (k == 1 && $0 == off) || m[k].steps[$0] == start[k].steps[$0] } })
        check("le projet est à enregistrer", { _ = play(1); return hm_state().unsaved & 1 == 1 }())
        click(pad(1, off))
        check("un second l'éteint", same(machine(), start))
        undo(); undo()
        check("⌘Z deux fois : comme au début", same(machine(), start) && !bank.canUndo)
        click(pad(5, 0), to: CGPoint(x: pad(5, 15).x, y: pad(5, 0).y + 90))
        m = machine()
        let fill = !start[5].steps[0].on
        check("glisser peint toute la piste, et elle seule", (0..<16).allSatisfy { m[5].steps[$0].on == fill } && m[6].steps == start[6].steps)
        undo()
        check("un seul ⌘Z rend tout le trait", same(machine(), start))
        click(pad(1, off), .shift)
        check("majuscule-clic : pas accentué", { let s = machine()[1].steps[off]; return s.on && s.acc }())
        undo()
        mode(.accent)
        let hit = (0..<16).first { start[0].steps[$0].on }!
        click(pad(0, hit))
        check("couche ACCENT : l'accent bascule, le pas reste", { let s = machine()[0].steps[hit]; return s.on && s.acc != start[0].steps[hit].acc }())
        undo()

        // les valeurs
        func drag(_ m: StepsView.Layer, _ dx: CGFloat, _ dy: CGFloat) -> hm_step_t {
            mode(m)
            let p = pad(0, hit)
            click(p, to: CGPoint(x: p.x + dx, y: p.y + dy))
            return machine()[0].steps[hit]
        }
        check("NOTE : 20 vers le haut, +5", drag(.note, 0, -20).nt == start[0].steps[hit].nt + 5)
        check("CHANCE : 50 vers le bas, 50 %", drag(.chance, 0, 50).cond == 11 && Chance.text(11) == "50%")
        check("ROULÉ : 3 frappes", drag(.roll, 0, -32).rat == 2)
        check("DÉCALÉ : un quart de pas plus tard", drag(.shift, 912 / 16 / 4, 0).micro == 25)
        v.rightMouseDown(with: event(.rightMouseDown, pad(0, hit))); settle()
        check("clic droit : remis sur la grille", machine()[0].steps[hit].micro == 0)
        for _ in 0..<5 { undo() }
        check("cinq ⌘Z : comme au début", same(machine(), start) && !bank.canUndo)
        check("les codes de chance font l'aller-retour", (0...58).allSatisfy { Chance.position(Chance.code($0)) == $0 } && Chance.text(22) == "1/2" && Chance.text(24) == "1/3" && Chance.text(56) == "8/8" && Chance.text(57) == "FILL")

        // la longueur, la durée du pas, copier et coller
        mode(.step)
        let grip = mid(v.handle(3)!)
        click(grip, to: CGPoint(x: v.box(3, 11)!.maxX, y: grip.y))
        check("la poignée raccourcit la piste à 12", machine()[3].length == 12)
        click(pad(3, 13))
        check("au-delà de la longueur, rien ne s'écrit", machine()[3].steps == start[3].steps)
        undo()
        click(mid(v.pageBox(4)))
        let far = mid(v.handle(2)!)
        click(far, to: CGPoint(x: v.box(2, 47)!.maxX, y: far.y))
        click(pad(2, 40))
        check("vue des 64 : 48 pas, et le 41e s'allume", { let l = machine()[2]; return l.length == 48 && l.steps[40].on }())
        let i2 = NSMenuItem(), i4 = NSMenuItem(); i2.tag = 2; i4.tag = 4
        v.copyLane(i2); v.pasteLane(i4); settle()
        check("coller : pas et longueur", { let m = machine(); return m[4].length == 48 && m[4].steps == m[2].steps }())
        v.clearLane(i4); settle()
        check("vider", machine()[4].steps.allSatisfy { !$0.on })
        undo(); undo(); undo(); undo()
        check("quatre ⌘Z : comme au début", same(machine(), start) && !bank.canUndo)
        v.setDivision(6, 1); settle()
        check("un pas de 1/8", machine()[6].division == 1)
        undo()
        check("puis de nouveau comme avant", same(machine(), start))
        click(mid(v.pageBox(0)))

        // ce qui ne doit pas s'écrire
        eng_test_track(7, 1, 0); eng_test_track(6, 0, 1); settle()
        let grids = machine()[6]
        click(pad(6, 1))
        check("une piste qui suit Grids se montre et ne s'édite pas", grids.grids == 1 && grids.steps.contains { $0.on } && machine()[6].steps == grids.steps && !bank.canUndo)
        eng_test_track(6, 0, 0); settle()
        mode(.tie)
        let a0 = machine()[7].steps[1]
        click(pad(7, 1)); let s1 = machine()[7].steps[1]
        click(pad(7, 1)); let s2 = machine()[7].steps[1]
        click(pad(7, 1)); let s3 = machine()[7].steps[1]
        check("LIÉ sur ACID : glissé, tenu, séparé", s1.on && s1.slide && !s1.tie && s2.tie && !s2.slide && s3.on && !s3.tie && !s3.slide)
        undo(); undo(); undo()
        check("et ⌘Z rend le pas", machine()[7].steps[1] == a0)
        mode(.step)

        // les variations : une écriture en route ne tombe pas dans le mauvais motif
        var old = hm_pattern_t(); hm_pattern(&old)
        click(mid(v.variationBox(1)))
        var now = hm_pattern_t(); hm_pattern(&now)
        check("à l'arrêt, la variation 2 vient tout de suite", now.variation == 1)
        let two = machine()
        var s = two[0].steps[1]; s.on.toggle()
        hm_step(&old, 0, 1, s)
        check("un geste visant la variation 1 est ignoré", machine()[0].steps == two[0].steps)
        click(pad(0, 1))
        check("dans la variation 2, le clic écrit", machine()[0].steps[1].on != two[0].steps[1].on)
        click(mid(v.variationBox(0)))
        let one = machine()
        check("la variation 1 n'a pas changé", one[0].steps == start[0].steps)
        bank.undo(); settle()
        check("⌘Z attend qu'on revienne à la variation 2", bank.canUndo && same(machine(), one))
        click(mid(v.variationBox(1))); undo()
        check("de retour, il annule", machine()[0].steps == two[0].steps && !bank.canUndo)
        click(mid(v.variationBox(0)))

        // en lecture : le pas s'entend, au bon endroit
        for k in 0..<8 { let i = NSMenuItem(); i.tag = k; v.clearLane(i) }
        settle()
        check("tout vidé : silence en lecture", { _ = play(3); tap(HB_PLAY); return play(2.5) < 0.002 && hm_state().playing }())
        click(pad(0, 4))
        check("un pas ajouté pendant la lecture s'entend", play(2.5) > 0.02)
        v.refresh()
        let p1 = v.lanes[0].position; _ = play(0.3); v.refresh()
        check("le pas joué avance", v.lanes[0].position != p1)
        click(mid(v.muteBox(0))); _ = play(0.5)
        check("M coupe la piste", machine()[0].muted && { _ = play(1); return play(2.5) < 0.002 }())
        click(mid(v.muteBox(0)))
        click(mid(v.soloBox(3)))
        check("S isole une autre piste", machine()[3].solo && { _ = play(1); return play(2.5) < 0.002 }())
        click(mid(v.soloBox(3)))
        tap(HB_PLAY)

        // gardé par la machine
        let kept = machine()
        _ = play(1); hm_save(); _ = play(4)
        var flash = [UInt8](repeating: 0, count: Int(HM_FLASH))
        check("enregistré", hm_state().unsaved & 1 == 0 && hm_take_flash(&flash))
        hm_boot(flash); _ = play(0.5)
        check("rallumée, elle a les mêmes pas", same(machine(), kept))
        click(mid(Panel.flip))
        check("la languette ramène la machine", !desk.wide && !desk.machine.isHidden && v.isHidden)
        print(fails == 0 ? "tout est bon" : "\(fails) échec(s)")
        return fails == 0 ? 0 : 1
    }

    static func snapshot(_ path: String) -> Int32 {
        hm_boot(nil)
        if ProcessInfo.processInfo.environment["HORTATOR_DEMO"] != nil { _ = samples(keep: true) }
        let desk = Desk(frame: CGRect(origin: .zero, size: Desk.design)), v = desk.machine
        let w = NSWindow(contentRect: desk.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = desk
        v.output = "Haut-parleurs du Mac"; v.input = "Toutes"; v.target = "Virtuel"
        _ = play(0.5); tap(HB_PLAY); _ = play(2.3)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))   // les ondes des prises se lisent à part
        if CommandLine.arguments.contains("--projets") {
            desk.shelf.drawer = .projects
            for s in 0..<4 { var ok = false; desk.shelf.projects.keep(s) { _ in ok = true }; while !ok { _ = play(0.03); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) } }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        }
        if CommandLine.arguments.contains("--pistes") {
            desk.shelf.recorder.split = true
            for _ in 0..<2 {
                desk.shelf.recorder.start(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)); _ = play(5)
                desk.shelf.recorder.stop(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)); _ = play(0.2)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
                for k in [2, 5] { hm_mute(UInt32(k)) }; _ = play(3)
            }
        }
        if CommandLine.arguments.contains("--samples") { desk.shelf.drawer = .samples }
        if let i = CommandLine.arguments.firstIndex(of: "--boucle"), let s = try? Source(URL(fileURLWithPath: CommandLine.arguments[i + 1]), trim: false) { desk.shelf.samples.open(s) {} }
        if CommandLine.arguments.contains("--pas") {
            for k in [4, 7] { eng_test_track(UInt32(k), k == 7 ? 1 : 0, 0) }
            desk.wide = true
        }
        _ = play(0.5)
        if let i = CommandLine.arguments.firstIndex(of: "--couche"), let c = Int(CommandLine.arguments[i + 1]) { desk.steps.demo(c) ; _ = play(0.3) }
        v.tick(); if desk.wide { desk.steps.refresh() }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(desk.bounds.width) * 2, pixelsHigh: Int(desk.bounds.height) * 2, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 1 }
        rep.size = desk.bounds.size
        desk.cacheDisplay(in: desk.bounds, to: rep)
        do { try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path)) } catch { print(error); return 1 }
        return 0
    }
}
