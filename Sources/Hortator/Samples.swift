// SPDX-License-Identifier: GPL-3.0-only
// Le format des jeux et le codeur suivent l'éditeur web de Hortator (web/editor/sample.mjs, sampset.mjs, DEADACTIVE 2026).
import AVFoundation
import CHortator

/// Un son dans un jeu USR : de l'ADPCM 4 bits, mono, à sa propre fréquence.
struct Sample: Equatable {
    var name: String, data: [UInt8], count: Int, rate: UInt32       // rate : fréquence / 44100, en 1/65536
    var hz: Double { Double(rate) * 44_100 / 65_536 }
    var seconds: Double { Double(count) / hz }

    init(name: String, pcm: [Int16], hz: Double) {
        self.name = Sample.clean(name); data = ADPCM.encode(pcm); count = pcm.count; rate = UInt32((hz * 65_536 / 44_100).rounded())
    }
    init(name: String, data: [UInt8], count: Int, rate: UInt32) { self.name = name; self.data = data; self.count = count; self.rate = rate }

    /// 8 caractères ASCII en capitales, comme sur la machine.
    static func clean(_ s: String) -> String {
        let plain = s.folding(options: .diacriticInsensitive, locale: nil).uppercased().unicodeScalars.filter { (32...126).contains($0.value) }
        let t = String(String.UnicodeScalarView(plain)).trimmingCharacters(in: .whitespaces).prefix(8).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "SAMPLE" : t
    }
}

enum ADPCM {
    private static let step: [Int32] = [7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173,
        190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660,
        4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767]
    private static let adjust: [Int] = [-1, -1, -1, -1, 2, 4, 6, 8]
    private static func advance(_ p: inout Int32, _ x: inout Int, _ code: Int) {
        let s = step[x]
        var d = s >> 3
        if code & 4 != 0 { d += s }
        if code & 2 != 0 { d += s >> 1 }
        if code & 1 != 0 { d += s >> 2 }
        p = max(-32768, min(32767, p + (code & 8 != 0 ? -d : d)))
        x = max(0, min(88, x + adjust[code & 7]))
    }
    static func encode(_ pcm: [Int16]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: (pcm.count + 1) / 2), p: Int32 = 0, x = 0
        for i in pcm.indices {
            var s = step[x], d = Int32(pcm[i]) - p, code = 0
            if d < 0 { code = 8; d = -d }
            if d >= s { code |= 4; d -= s }
            s >>= 1
            if d >= s { code |= 2; d -= s }
            if d >= s >> 1 { code |= 1 }
            advance(&p, &x, code)
            out[i / 2] |= UInt8(i & 1 == 1 ? code << 4 : code)
        }
        return out
    }
    /// Le son tel que la machine le décode, et l'état du décodeur après chaque échantillon.
    static func decode(_ b: [UInt8], _ n: Int) -> (pcm: [Int16], index: [UInt8]) {
        var pcm = [Int16](repeating: 0, count: n), index = [UInt8](repeating: 0, count: n), p: Int32 = 0, x = 0
        for i in 0..<n {
            advance(&p, &x, Int(i & 1 == 1 ? b[i / 2] >> 4 : b[i / 2] & 15))
            pcm[i] = Int16(p); index[i] = UInt8(x)
        }
        return (pcm, index)
    }
}

/// Un jeu : l'image exacte de sa place dans la flash, en-tête puis données.
enum SampleSet {
    static let most = 16, head = 512
    static let room = [0x14000 - 512, 0xC000 - 512, 0xC000 - 512]
    private static let seek = 127 * 3
    static func bytes(_ s: [Sample]) -> Int { s.reduce(0) { $0 + $1.data.count } + (s.count > 1 ? (seek + 8) * s.count + 5 : 0) }

    static func image(_ slots: [Sample], name: String) -> [UInt8] {
        guard !slots.isEmpty else { return [] }
        var data: [UInt8] = [], zones: [UInt8] = []
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        let n = slots.count
        for (i, s) in slots.enumerated() {
            let root = n == 1 ? 60 : 36 + i, lo = n == 1 || i == 0 ? 0 : 36 + i, hi = i == n - 1 ? 127 : 36 + i
            zones += le(data.count, 4) + le(s.count, 4) + le(0, 4) + le(s.count - 1, 4) + le(Int(s.rate), 4) + le(root * 16, 2) + [0, 0, 0, UInt8(lo), UInt8(hi), 0]
            data += s.data
        }
        var table: Int?
        if n > 1 {      // la table de START, puis les noms
            table = data.count
            for s in slots {
                let d = ADPCM.decode(s.data, s.count)
                for k in 1..<128 {
                    let at = s.count * k / 128
                    data += at == 0 ? [0, 0, 0] : le(Int(d.pcm[at - 1]), 2) + [d.index[at - 1]]
                }
            }
            for s in slots { data += name8(s.name) }
            data += [UInt8(n)] + Array("SLNM".utf8)
        }
        var h = Array("FSMP".utf8)
        h += le(1, 2) + [UInt8(n), 0] + name8(name) + le(data.count, 4) + le(Int(crc(data)), 4)
        h += table.map { Array("SEEK".utf8) + le($0, 4) } ?? le(0, 8)
        h += zones
        h += [UInt8](repeating: 0, count: 480 - h.count) + [UInt8](repeating: 0xFF, count: 32)
        return h + data
    }
    private static func name8(_ s: String) -> [UInt8] { let b = Array(Sample.clean(s).utf8); return b + [UInt8](repeating: 0, count: 8 - b.count) }

    static func parse(_ b: [UInt8]) -> [Sample] {
        func u(_ o: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(b[o + $1]) << (8 * $1) } }
        func text(_ o: Int) -> String { Sample.clean(String(decoding: b[o..<(o + 8)].prefix { $0 != 0 }, as: UTF8.self)) }
        guard b.count > head, Array(b[0..<4]) == Array("FSMP".utf8), u(4, 2) == 1, (1...16).contains(Int(b[6])) else { return [] }
        let len = u(16, 4), nz = Int(b[6])
        guard head + len <= b.count else { return [] }
        var zones: [(off: Int, n: Int, rate: Int, lo: Int)] = []
        for i in 0..<nz {
            let o = 32 + 28 * i, z = (off: u(o, 4), n: u(o + 4, 4), rate: u(o + 16, 4), lo: Int(b[o + 25]))
            guard z.n > 0, z.rate > 0, z.off + (z.n + 1) / 2 <= len else { continue }
            if !zones.contains(where: { $0.off == z.off && $0.n == z.n && $0.rate == z.rate }) { zones.append(z) }
        }
        zones.sort { $0.lo < $1.lo }
        let end = head + len, tail = end - 5 - 8 * zones.count
        let named = zones.count > 1 && tail > head && Array(b[(end - 4)..<end]) == Array("SLNM".utf8) && Int(b[end - 5]) == zones.count
        return zones.enumerated().map { i, z in
            Sample(name: named ? text(tail + 8 * i) : zones.count == 1 ? text(8) : "SLOT \(i + 1)", data: Array(b[(head + z.off)..<(head + z.off + (z.n + 1) / 2)]), count: z.n, rate: UInt32(z.rate))
        }
    }
    static func crc(_ d: [UInt8]) -> UInt32 {
        var c = UInt32.max
        for x in d { c ^= UInt32(x); for _ in 0..<8 { c = c & 1 == 1 ? c >> 1 ^ 0xEDB8_8320 : c >> 1 } }
        return ~c
    }
}

/// Un fichier son préparé : mono, silences coupés, poussé au maximum.
struct Source {
    struct Failure: LocalizedError { let errorDescription: String? }
    static let rates: [Double] = [44_100, 32_000, 22_050, 16_000, 11_025], longest = 30.0
    let name: String, x: [Float], hz: Double

    init(name: String, x: [Float], hz: Double) { self.name = name; self.x = x; self.hz = hz }
    /// trim faux : une boucle garde ses silences, son tempo en dépend.
    init(_ url: URL, trim: Bool = true) throws {
        let title = url.deletingPathExtension().lastPathComponent
        name = title.hasPrefix("Hortator ") ? "PRISE" : title
        let f = try AVAudioFile(forReading: url), format = f.processingFormat
        hz = format.sampleRate
        guard f.length > 0 else { throw Failure(errorDescription: "Le fichier est vide.") }
        guard Double(f.length) / hz <= Source.longest else { throw Failure(errorDescription: "Il dure plus de 30 secondes : la place d'un jeu n'y suffirait pas.") }
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(f.length)) else { throw Failure(errorDescription: "Le fichier est illisible.") }
        try f.read(into: b)
        guard let c = b.floatChannelData else { throw Failure(errorDescription: "Le fichier est illisible.") }
        let n = Int(b.frameLength), channels = Int(format.channelCount)
        var m = [Float](repeating: 0, count: n)
        for ch in 0..<channels { for i in 0..<n { m[i] += c[ch][i] / Float(channels) } }
        let peak = m.reduce(0) { max($0, abs($1)) }
        guard peak > 1e-5, let a = m.firstIndex(where: { abs($0) > peak * 0.003 }), let z = m.lastIndex(where: { abs($0) > peak * 0.001 }) else {
            throw Failure(errorDescription: "Le fichier est silencieux.")
        }
        guard trim else { x = m.map { $0 / peak }; return }
        x = m[max(0, a - Int(hz / 2000))...z].map { $0 / peak }
    }
    /// Ses octets, codé à cette fréquence (jamais au-dessus de la sienne).
    func size(at r: Double) -> Int { (Source.length(x.count, hz, min(r, hz)) + 1) / 2 }
    func sample(at r: Double) -> Sample {
        let to = min(r, hz)
        return Sample(name: name, pcm: Source.resample(x, hz, to).map { Int16(max(-32768, min(32767, ($0 * 32767).rounded()))) }, hz: to)
    }
    static func length(_ n: Int, _ from: Double, _ to: Double) -> Int { from == to ? n : max(1, Int((Double(n) * to / from).rounded())) }
    /// Sinus cardinal fenêtré (Blackman, 12 passages par zéro), comme l'éditeur d'origine.
    static func resample(_ x: [Float], _ from: Double, _ to: Double) -> [Float] {
        guard from != to else { return x }
        let ratio = to / from, scale = min(1, ratio), fc = 0.46 * scale, half = Int((12 / scale).rounded(.up))
        return (0..<length(x.count, from, to)).map { i in
            let t = Double(i) / ratio, c = Int(t)
            var acc = 0.0, sum = 0.0
            for k in max(0, c - half + 1)...max(0, min(x.count - 1, c + half)) {
                let d = t - Double(k), u = d / Double(half)
                if abs(u) >= 1 { continue }
                let w = (d == 0 ? 2 * fc : sin(2 * .pi * fc * d) / (.pi * d)) * (0.42 + 0.5 * cos(.pi * u) + 0.08 * cos(2 * .pi * u))
                acc += Double(x[k]) * w; sum += w
            }
            return sum == 0 ? 0 : Float(acc / sum)
        }
    }
}

/// Les trois jeux USR, et leur écriture dans la machine. Fil principal.
final class SampleBank {
    private(set) var sets: [[Sample]] = [[], [], []]
    /// Un changement à défaire : les jeux d'avant, la piste (REJOUER), et ce qu'un projet ouvert a remplacé.
    private struct Step { var sets: [(Int, [Sample])], loop = false, back: ((@escaping (Bool) -> Void) -> Void)? = nil }
    private var past: [Step] = []
    private(set) var busy = false
    var onChange: (() -> Void)?
    private let work = DispatchQueue(label: "hortator.samples", qos: .userInitiated)

    func load() {
        var b = [UInt8](repeating: 0, count: Int(HM_SAMPLE))
        for k in 0..<3 { hm_sample_read(UInt32(k), &b); sets[k] = SampleSet.parse(b) }
        onChange?()
    }
    func free(_ k: Int) -> Int { max(0, SampleSet.room[k] - SampleSet.bytes(sets[k])) }
    var canUndo: Bool { !past.isEmpty && !busy }
    func undo() { 
        guard canUndo, let was = past.last else { return }
        func sets(_ i: Int) {
            guard i < was.sets.count else { past.removeLast(); if was.loop { _ = hm_loop_undo() }; return }
            put(was.sets[i].0, was.sets[i].1, remember: false) { if $0 == nil { sets(i + 1) } }
        }
        guard let back = was.back else { return sets(0) }
        back { if $0 { sets(0) } }
    }
    /// Un changement fait ailleurs (les pas) prend sa place dans la même suite d'annulations.
    func remember(back: @escaping (@escaping (Bool) -> Void) -> Void) { past.append(Step(sets: [], back: back)) }
    /// Remplace plusieurs jeux d'un coup, à la suite d'un projet ouvert ; `back` rend le projet d'avant.
    func replace(_ new: [(Int, [Sample])], back: @escaping (@escaping (Bool) -> Void) -> Void, _ done: @escaping (String?) -> Void) {
        var was: [(Int, [Sample])] = []
        func next(_ i: Int) {
            guard i < new.count else { past.append(Step(sets: was, back: back)); return done(nil) }
            let old = sets[new[i].0]
            put(new[i].0, new[i].1, remember: false) { e in
                if let e { self.past.append(Step(sets: was, back: back)); return done(e) }
                was.append((new[i].0, old)); next(i + 1)
            }
        }
        next(0)
    }
    /// La dernière écriture a aussi changé la piste : l'annulation la rendra.
    func markLoop() { if !past.isEmpty { past[past.count - 1].loop = true } }

    /// Écrit le jeu dans la machine ; `done` reçoit l'erreur, ou nil.
    func put(_ k: Int, _ slots: [Sample], remember: Bool = true, _ done: ((String?) -> Void)? = nil) {
        guard !busy else { done?("Une écriture est déjà en cours."); return }
        busy = true
        work.async {
            let image = SampleSet.image(slots, name: slots.count == 1 ? slots[0].name : "USR\(k + 1)")
            DispatchQueue.main.async { self.send(k, slots, image, remember, done) }
        }
    }
    private func send(_ k: Int, _ slots: [Sample], _ image: [UInt8], _ remember: Bool, _ done: ((String?) -> Void)?) {
        guard image.count <= SampleSet.room[k] + SampleSet.head, hm_sample_write(UInt32(k), image, UInt32(image.count)) else {
            busy = false; done?("Le jeu est trop gros."); return
        }
        let start = Date()
        let t = Timer(timeInterval: 0.02, repeats: true) { t in
            let r = hm_sample_result(), late = Date().timeIntervalSince(start) > 3
            guard r != 0 || late else { return }
            t.invalidate()
            self.busy = false
            if r == 1 {
                if remember { self.past.append(Step(sets: [(k, self.sets[k])])) }
                self.sets[k] = slots
            }
            done?(r == 1 ? nil : late ? "La machine ne répond pas." : "La machine a refusé ce jeu.")
            self.onChange?()
        }
        RunLoop.main.add(t, forMode: .common)
    }

    /// Ajoute des fichiers à la suite, ou un seul à la place du son `at`. La meilleure qualité qui tient est choisie pour tout le lot.
    func add(_ urls: [URL], to k: Int, at: Int? = nil, _ done: @escaping (_ added: Int, _ problems: [String]) -> Void) {
        guard !busy else { return done(0, ["Une écriture est déjà en cours."]) }
        busy = true
        let old = sets[k]
        work.async {
            var problems: [String] = [], sources: [Source] = []
            for u in urls {
                do { sources.append(try Source(u)) } catch {
                    problems.append(u.lastPathComponent + " : " + ((error as? Source.Failure)?.errorDescription ?? "ce n'est pas un son lisible."))
                }
            }
            var base = old
            let place = at.flatMap { $0 < old.count && sources.count == 1 ? $0 : nil }
            if let p = place { base.remove(at: p) }
            if sources.count > SampleSet.most - base.count {
                for s in sources[max(0, SampleSet.most - base.count)...] { problems.append(s.name + " : un jeu contient 16 sons au plus.") }
                sources = Array(sources.prefix(max(0, SampleSet.most - base.count)))
            }
            /// la plus haute fréquence où tout tient
            func fit(_ list: [Source]) -> Double? {
                let n = base.count + list.count, fixed = base.reduce(0) { $0 + $1.data.count } + (n > 1 ? 389 * n + 5 : 0)
                return Source.rates.first { r in fixed + list.reduce(0) { $0 + $1.size(at: r) } <= SampleSet.room[k] }
            }
            while !sources.isEmpty, fit(sources) == nil { problems.append(sources.removeLast().name + " : plus assez de place dans USR\(k + 1), même en basse qualité.") }
            guard !sources.isEmpty, let r = fit(sources) else { return DispatchQueue.main.async { self.busy = false; done(0, problems) } }
            let fresh = sources.map { $0.sample(at: r) }
            if let p = place { base.insert(fresh[0], at: p) } else { base += fresh }
            DispatchQueue.main.async {
                self.busy = false
                self.put(k, base) { e in done(e == nil ? fresh.count : 0, problems + (e.map { [$0] } ?? [])) }
            }
        }
    }
    /// Combien de tranches entrent dans le jeu k, à la suite, et à quelle fréquence. Toutes si possible, la qualité baisse d'abord.
    func plan(_ parts: [Source], in k: Int) -> (count: Int, hz: Double)? {
        let base = sets[k], fixed = base.reduce(0) { $0 + $1.data.count }
        var n = min(parts.count, SampleSet.most - base.count)
        while n > 0 {
            let total = base.count + n, head = fixed + (total > 1 ? 389 * total + 5 : 0)
            if let r = Source.rates.first(where: { r in head + parts[0..<n].reduce(0) { $0 + $1.size(at: r) } <= SampleSet.room[k] }) { return (n, min(r, parts[0].hz)) }
            n -= 1
        }
        return nil
    }
    /// Range les tranches à la suite du jeu k ; `done` reçoit la première case, ou l'erreur.
    func append(_ parts: [Source], to k: Int, _ done: @escaping (_ first: Int, _ problem: String?) -> Void) {
        guard !busy else { return done(0, "Une écriture est déjà en cours.") }
        guard let p = plan(parts, in: k) else { return done(0, "USR\(k + 1) est plein.") }
        let base = sets[k]
        busy = true
        work.async {
            let fresh = parts[0..<p.count].map { $0.sample(at: p.hz) }
            DispatchQueue.main.async { self.busy = false; self.put(k, base + fresh) { done(base.count, $0) } }
        }
    }

    /// Le même son à une fréquence plus basse, pour gagner de la place.
    static func lighter(_ s: Sample, _ hz: Double) -> Sample {
        Source(name: s.name, x: ADPCM.decode(s.data, s.count).pcm.map { Float($0) / 32767 }, hz: s.hz).sample(at: hz)
    }
}
