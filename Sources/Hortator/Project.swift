// SPDX-License-Identifier: GPL-3.0-only
// Le fichier suit celui de l'éditeur web de Hortator (web/editor/proto.mjs, « hortator-project », DEADACTIVE 2026), avec en plus
// les jeux de samples que le projet fait jouer.
import AppKit
import CHortator

/// Un projet de la machine et ses samples, hors de la machine.
struct Project: Equatable {
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Info: Equatable { var name = "", bpm = 0, sets: Set<Int> = [], variations = 1, locks = 0, models: [String] = [], steps: [UInt16] = [] }
    static let folder = Recorder.folder.appendingPathComponent("Projets", isDirectory: true), type = "hortator"

    let record: [UInt8], locks: [UInt8], vars: [UInt8], info: Info
    var samples: [Int: [UInt8]] = [:]          // l'image de chaque jeu USR, 0 à 2

    init(record: [UInt8], locks: [UInt8], vars: [UInt8]) throws {
        self.record = record; self.locks = locks; self.vars = vars
        var i = hm_info_t()
        guard hm_project_info(record, locks, vars, [UInt32(record.count), UInt32(locks.count), UInt32(vars.count)], &i) else {
            throw Failure(errorDescription: "Son contenu est abîmé, ou vient d'une version trop ancienne ou trop récente de Hortator.")
        }
        let models = withUnsafeBytes(of: i.model) { b in (0..<8).map { k in String(decoding: b[(8 * k)..<(8 * k + 8)].prefix { $0 != 0 }, as: UTF8.self) } }
        info = Info(name: Project.text(i.name), bpm: Int(i.bpm), sets: Project.bits(i.sets), variations: Int(i.variations), locks: Int(i.locks),
                    models: models, steps: withUnsafeBytes(of: i.steps) { Array($0.bindMemory(to: UInt16.self)) })
    }
    static func text<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
    static func bits(_ m: UInt32) -> Set<Int> { Set((0..<3).filter { m >> UInt32($0) & 1 == 1 }) }

    /// Le même travail : la piste choisie ne compte pas.
    func same(_ o: Project) -> Bool { hm_project_same(record, o.record) && locks == o.locks && vars == o.vars && samples == o.samples }

    // MARK: le fichier

    private struct Block: Codable { var size: Int, crc32: String, data: String }
    private struct Kit: Codable { var set: String, size: Int, crc32: String, data: String }
    private struct Objects: Codable { var record: Block, locks: Block?, variations: Block? }
    private struct Summary: Encodable { var name: String, models: [String]?, locks: Int?, format: String? }
    private struct File: Encodable {
        var format: String, version: Int, firmware: String?, `protocol`: Int?, created: String?, slot: String?, summary: Summary?, objects: Objects, samples: [Kit]?
    }
    private static func hex(_ b: [UInt8]) -> String { String(format: "%08x", SampleSet.crc(b)) }
    private static func block(_ b: [UInt8]) -> Block? { b.isEmpty ? nil : Block(size: b.count, crc32: hex(b), data: Data(b).base64EncodedString()) }
    private static func bytes(_ data: String, _ size: Int, _ crc: String) throws -> [UInt8] {
        guard let d = Data(base64Encoded: data), d.count == size, hex([UInt8](d)) == crc.lowercased() else { throw Failure(errorDescription: "Le fichier est abîmé : une somme de contrôle est fausse.") }
        return [UInt8](d)
    }

    func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        let version = String(cString: hm_version()).replacingOccurrences(of: "DRUM-", with: "")
        return try e.encode(File(format: "hortator-project", version: 2, firmware: version, protocol: 1, created: ISO8601DateFormatter().string(from: Date()), slot: "A",
                                 summary: Summary(name: info.name, models: info.models, locks: info.locks, format: "FDRG"),
                                 objects: Objects(record: Project.block(record)!, locks: Project.block(locks), variations: Project.block(vars)),
                                 samples: samples.isEmpty ? nil : samples.sorted { $0.key < $1.key }.map { Kit(set: "USR\($0.key + 1)", size: $0.value.count, crc32: Project.hex($0.value), data: Data($0.value).base64EncodedString()) }))
    }
    init(_ url: URL) throws {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size < 4_000_000 else { throw Failure(errorDescription: "Ce n'est pas un projet Hortator.") }
        let d = try Data(contentsOf: url)
        struct Head: Decodable { var format: String, version: Int }
        guard let h = try? JSONDecoder().decode(Head.self, from: d), h.format == "hortator-project" else { throw Failure(errorDescription: "Ce n'est pas un projet Hortator.") }
        guard h.version <= 2 else { throw Failure(errorDescription: "Il vient d'une version plus récente.") }
        struct Body: Decodable { var objects: Objects, samples: [Kit]? }
        guard let f = try? JSONDecoder().decode(Body.self, from: d) else { throw Failure(errorDescription: "Le fichier est abîmé.") }
        func open(_ b: Block?) throws -> [UInt8] { try b.map { try Project.bytes($0.data, $0.size, $0.crc32) } ?? [] }
        try self.init(record: open(f.objects.record), locks: open(f.objects.locks), vars: open(f.objects.variations))
        for k in f.samples ?? [] {
            guard let i = ["USR1", "USR2", "USR3"].firstIndex(of: k.set) else { continue }
            let b = try Project.bytes(k.data, k.size, k.crc32)
            guard !SampleSet.parse(b).isEmpty else { throw Failure(errorDescription: "Les samples du fichier sont illisibles.") }
            samples[i] = b
        }
    }
    static func fileName(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return String(t.drop { $0 == "." }.prefix(120))
    }

    // MARK: l'échange avec la machine (fil principal)

    private static func poll(_ value: @escaping () -> Int32?, _ done: @escaping (Int32) -> Void) {
        let start = Date()
        let t = Timer(timeInterval: 0.02, repeats: true) { t in
            let v = value()
            guard v != nil || Date().timeIntervalSince(start) > 3 else { return }
            t.invalidate(); done(v ?? 0)
        }
        RunLoop.main.add(t, forMode: .common)
    }
    private static func message(_ r: Int32) -> String {
        switch r {
        case 0: return "La machine ne répond pas."
        case -2: return "La machine est occupée. Arrête la lecture, puis recommence."
        case -3: return "Cet emplacement est vide."
        case -4: return "La mémoire de la machine a refusé l'écriture."
        default: return "La machine a refusé ce projet."
        }
    }
    /// Le projet d'un emplacement, tel qu'on l'entend ; `kits` : les jeux de samples de la machine. Emplacement vide : nil, sans erreur.
    static func read(_ slot: Int, kits: [[Sample]], _ done: @escaping (Project?, String?) -> Void) {
        guard hm_project_read(UInt32(slot)) else { return done(nil, message(-2)) }
        poll({ let r = hm_project_result(); return r == 0 ? nil : r }) { r in
            guard r == 1 else { return done(nil, r == -3 ? nil : message(r)) }
            var a = [UInt8](repeating: 0, count: Int(HM_RECORD)), b = [UInt8](repeating: 0, count: Int(HM_LOCKS)), c = [UInt8](repeating: 0, count: Int(HM_VARS)), n: [UInt32] = [0, 0, 0]
            hm_project_take(&a, &b, &c, &n)
            do {
                var p = try Project(record: Array(a.prefix(Int(n[0]))), locks: Array(b.prefix(Int(n[1]))), vars: Array(c.prefix(Int(n[2]))))
                for k in p.info.sets where !kits[k].isEmpty { p.samples[k] = image(kits[k], k) }
                done(p, nil)
            } catch { done(nil, error.localizedDescription) }
        }
    }
    static func image(_ s: [Sample], _ k: Int) -> [UInt8] { SampleSet.image(s, name: s.count == 1 ? s[0].name : "USR\(k + 1)") }
    /// Arrête la machine, écrit (nil : vide l'emplacement), puis charge l'emplacement `load`. `done` : chargé ou non, et l'erreur.
    static func write(_ p: Project?, to slot: Int, load: Int?, _ done: @escaping (_ loaded: Bool, _ problem: String?) -> Void) {
        if hm_state().playing { hm_button(UInt32(HB_PLAY), true); hm_button(UInt32(HB_PLAY), false) }
        poll({ hm_state().playing ? nil : 1 }) { _ in
            let n = [p?.record.count ?? 0, p?.locks.count ?? 0, p?.vars.count ?? 0].map(UInt32.init)
            guard hm_project_write(UInt32(slot), p?.record ?? [0], p?.locks ?? [0], p?.vars ?? [0], n, Int32(load ?? -1)) else { return done(false, message(-2)) }
            poll({ let r = hm_project_result(); return r == 0 ? nil : r }) { r in done(r == 1, r > 0 ? nil : message(r)) }
        }
    }
}
