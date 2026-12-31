// SPDX-License-Identifier: GPL-3.0-only
// La recherche des coups et du tempo suit l'éditeur web de Hortator (web/editor/chop.mjs, DEADACTIVE 2026).
import Foundation

/// Une boucle sur l'établi : ses coupes, en échantillons (ni 0 ni la fin).
struct Chop {
    enum Method { case hits, beats, equal }
    let source: Source
    private(set) var tempo: Double, whole: Int
    var method = Method.hits { didSet { recut() } }
    var sensitivity = 50.0 { didSet { if method == .hits { recut() } } }
    var division = 8 { didSet { if method == .beats { recut() } } }
    var parts = 8 { didSet { if method == .equal { recut() } } }
    private(set) var cuts: [Int] = []

    init(_ s: Source) {
        source = s
        (tempo, whole) = Chop.tempo(s.x, s.hz)
        recut()
    }
    mutating func setTempo(_ b: Double) { tempo = max(40, min(300, (b * 10).rounded() / 10)); whole = 0; if method == .beats { recut() } }

    private mutating func recut() {
        let n = source.x.count
        switch method {
        case .hits: cuts = clean(Chop.hits(source.x, source.hz, sensitivity)).filter { n - $0 > Int(source.hz * 0.03) }     // la fin du fichier n'est pas un coup
        case .beats:
            let step = source.hz * 60 / tempo * 4 / Double(division)
            cuts = clean(Array(stride(from: step, to: Double(n) - step * 0.1, by: step)).map { Int($0.rounded()) })
        case .equal: cuts = clean((1..<max(2, parts)).map { n * $0 / parts })
        }
    }
    private func clean(_ c: [Int]) -> [Int] { Array(Set(c)).filter { $0 > 0 && $0 < source.x.count }.sorted() }
    mutating func add(_ at: Int) { cuts = clean(cuts + [at]) }
    mutating func remove(_ i: Int) { cuts.remove(at: i) }
    /// Déplace une coupe sans dépasser ses voisines.
    mutating func move(_ i: Int, _ at: Int) {
        let lo = i > 0 ? cuts[i - 1] : 0, hi = i + 1 < cuts.count ? cuts[i + 1] : source.x.count
        cuts[i] = max(lo + 64, min(hi - 64, at))
    }

    /// Les tranches. Du silence avant le premier coup n'en fait pas une.
    var slices: [Range<Int>] {
        let c = [0] + cuts + [source.x.count]
        var s = zip(c, c.dropFirst()).map { $0..<$1 }
        if s.count > 1, !source.x[s[0]].contains(where: { abs($0) > 0.02 }) { s.removeFirst() }
        return s
    }
    /// Une tranche prête à ranger : la fin muette coupée, une milliseconde de fondu.
    func part(_ r: Range<Int>, _ i: Int) -> Source {
        var x = Array(source.x[r])
        x.removeLast(x.count - max(min(64, x.count), (x.lastIndex { abs($0) > 0.001 } ?? 0) + 1))
        let f = min(x.count / 2, Int(source.hz / 1000))
        for k in 0..<f { x[x.count - 1 - k] *= Float(k) / Float(f) }
        return Source(name: Sample.clean(String(Sample.clean(source.name).prefix(5))) + " \(i + 1)", x: x, hz: source.hz)
    }

    /// Les pas qui rejouent les `count` premières tranches, rangées à partir de la case `first`.
    func pattern(count: Int, first: Int) -> (chop: [Int8], micro: [Int8]) {
        let s = slices, used = s.prefix(count), step = source.hz * 60 / tempo / 4
        // le blanc d'un MP3 : devant, il ne décale pas le motif ; derrière, il n'ajoute pas de pas
        let start = used.first.map { Double($0.lowerBound) < 0.6 * step ? $0.lowerBound : 0 } ?? 0
        let raw = Double(source.x.count - start) / step, beat = (raw / 4).rounded() * 4
        let full = max(1, Int(abs(raw - beat) < 0.9 && beat > 0 ? beat : raw.rounded()))
        // une boucle rangée en partie s'arrête à la fin de la mesure
        var len = used.count == s.count ? full : (Int((Double((used.last?.upperBound ?? 0) - start) / step - 0.25).rounded(.up)) + 15) / 16 * 16
        len = max(1, min(64, len))
        var chop = [Int8](repeating: -1, count: len), micro = [Int8](repeating: 0, count: len)
        for (i, r) in used.enumerated() {
            let at = Double(r.lowerBound - start) / step
            var k = min(len - 1, Int(at.rounded()))
            guard at < Double(len) else { break }
            if chop[k] >= 0 { k += 1 }                  // deux coups dans le même pas : le second prend le suivant, en avance
            guard k < len, chop[k] < 0 else { continue }
            chop[k] = Int8(first + i)
            micro[k] = Int8(max(-50, min(50, ((at - Double(k)) * 100).rounded())))
        }
        return (chop, micro)
    }

    // MARK: l'analyse

    /// Le niveau de chaque trame, en dB : le signal et sa différence.
    private static func levels(_ x: [Float], _ hop: Int) -> [Double] {
        let n = max(0, (x.count - hop) / hop)
        return x.withUnsafeBufferPointer { x in
            (0..<n).map { k in
                let a = k * hop, b = min(x.count, a + 2 * hop)
                var e = 0.0
                for i in a..<b { let v = Double(x[i]), d = v - (i > 0 ? Double(x[i - 1]) : 0); e += v * v + d * d }
                return 10 * log10(e / Double(b - a) + 1e-12)
            }
        }
    }
    static func hits(_ x: [Float], _ hz: Double, _ sensitivity: Double) -> [Int] {
        let hop = max(16, Int((hz * 0.003).rounded())), L = levels(x, hop), n = L.count
        guard n >= 4, let top = L.max(), top > -100 else { return [] }
        let threshold = 18 - 0.14 * max(0, min(100, sensitivity)), gap = Int((0.04 * hz).rounded())
        var R = [Double](repeating: 0, count: n), out: [Int] = []
        for k in 2..<n { R[k] = L[k] - min(L[k - 1], L[k - 2]) }
        for k in 2..<n where R[k] >= threshold && L[k] >= top - 60 {
            if (max(2, k - 3)...min(n - 1, k + 3)).contains(where: { R[$0] > R[k] || R[$0] == R[k] && $0 < k }) { continue }
            let at = place(x, (k - 2) * hop, (k + 3) * hop, hz)
            if at > 0, out.isEmpty || at - out.last! >= gap { out.append(at) }
        }
        return out
    }
    /// Le début du coup : un dixième de sa crête, puis le passage par zéro juste avant.
    private static func place(_ x: [Float], _ a: Int, _ b: Int, _ hz: Double) -> Int {
        let a = max(0, a), b = min(x.count, b), peak = x[a..<b].reduce(0) { max($0, abs($1)) }
        let i = (a..<b).first { abs(x[$0]) >= 0.1 * peak } ?? b, low = max(0, i - Int((hz * 0.001).rounded()))
        var j = min(i, x.count - 1)
        while j > low { if (x[j] >= 0) != (x[j - 1] >= 0) { return j }; j -= 1 }
        return i
    }
    /// Le tempo, et le nombre de temps quand la durée tombe juste (sinon 0).
    static func tempo(_ x: [Float], _ hz: Double) -> (Double, Int) {
        let hop = max(16, Int((hz / 200).rounded())), fps = hz / Double(hop), L = levels(x, hop), n = L.count
        guard n >= 16 else { return (120, 0) }
        var o = [Double](repeating: 0, count: n)
        for k in 1..<n { o[k] = max(0, L[k] - L[k - 1]) }
        let mean = o.reduce(0, +) / Double(n)
        for k in 0..<n { o[k] -= mean }
        let most = min(n - 1, Int((2 * fps).rounded(.up)) + 2)
        var ac = [Double](repeating: 0, count: most + 1)
        for l in 1...most { var s = 0.0; for k in l..<n { s += o[k] * o[k - l] }; ac[l] = s / Double(n - l) }
        func at(_ l: Double) -> Double {
            guard l >= 1, l < Double(most) else { return 0 }
            let i = Int(l), f = l - Double(i)
            return ac[i] * (1 - f) + ac[i + 1] * f
        }
        func score(_ b: Double) -> Double {
            let l = 60 * fps / b
            func near(_ l: Double) -> Double { max(at(l - 0.7), at(l), at(l + 0.7)) }
            return exp(-0.5 * pow(log2(b / 120), 2)) * (near(l) + 0.5 * near(2 * l) + 0.5 * near(l / 2))
        }
        var best = 120.0, top = -Double.infinity
        for i in 0...2800 { let b = 60 + Double(i) * 0.05, s = score(b); if s > top { top = s; best = b } }
        // une boucle dure presque toujours un nombre rond de temps : ces tempos-là gagnent s'ils sont plausibles (ajout de ce portage).
        // Un MP3 ou un AAC ajoute jusqu'à 0,1 s de blanc : le vrai tempo est alors un peu plus rapide que ne le dit la durée.
        let seconds = Double(x.count) / hz
        var pick: (beats: Int, bpm: Double, score: Double)?
        for beats in [4, 8, 16, 32, 64] {
            let exact = Double(beats) * 60 / seconds, most = Double(beats) * 60 / max(0.5, seconds - 0.13)
            guard (60...200).contains(exact) else { continue }
            var b = exact, s = score(exact) * 1.1
            for t in stride(from: exact, through: most, by: 0.05) where score(t) > s { s = score(t); b = t }
            if s > pick?.score ?? 0 { pick = (beats, b, s) }
        }
        if let p = pick, p.score > 0.35 * top {
            let exact = Double(p.beats) * 60 / seconds
            return p.bpm - exact < 0.004 * exact ? ((exact * 100).rounded() / 100, p.beats) : (p.bpm.rounded(), p.beats)
        }
        let beats = Double(x.count) / hz * best / 60
        func off(_ w: Int) -> Double { abs(beats - Double(w)) / Double(w) }
        if let w = [1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64].filter({ off($0) < 0.04 }).min(by: { off($0) < off($1) }) {
            return ((Double(w) * 60 * hz / Double(x.count) * 100).rounded() / 100, w)
        }
        return ((best * 10).rounded() / 10, 0)
    }
}
