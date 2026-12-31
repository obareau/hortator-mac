// SPDX-License-Identifier: GPL-3.0-only
import CHortator
import CoreMIDI
import Foundation

/// L'entrée MIDI. Les messages partent tels quels vers le firmware, avec leur heure d'arrivée.
/// Un port virtuel « Hortator » est toujours ouvert : les autres apps (Logic, Arpège…) peuvent y envoyer.
final class MIDI {
    struct Source: Equatable { let ref: MIDIEndpointRef, id: Int32, name: String }
    enum Choice: Equatable { case all, none, one(Int32, String) }

    private var client = MIDIClientRef(), port = MIDIPortRef(), inlet = MIDIEndpointRef()
    private var connected: [Source] = []
    private(set) var problem: String?

    var choice: Choice = MIDI.stored() { didSet { MIDI.store(choice); connect() } }

    // Une seule horloge à la fois : la première qui bat garde la main tant qu'elle ne se tait pas une seconde.
    private let clockLock = NSLock()
    private var clockOwner = 0, clockSeen: UInt64 = 0
    private static let second: UInt64 = {
        var t = mach_timebase_info(); mach_timebase_info(&t)
        return 1_000_000_000 * UInt64(t.denom) / UInt64(t.numer)
    }()

    func start() {
        let e = MIDIClientCreateWithBlock("Hortator" as CFString, &client) { [weak self] n in
            if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.connect() } }
        }
        guard e == noErr else { problem = "MIDI INDISPONIBLE"; return }
        MIDIInputPortCreateWithProtocol(client, "Entrée" as CFString, ._1_0, &port) { [weak self] list, from in
            self?.receive(list, Int(bitPattern: from))
        }
        MIDIDestinationCreateWithProtocol(client, "Hortator" as CFString, ._1_0, &inlet) { [weak self] list, _ in self?.receive(list, -1) }
        connect()
    }
    func stop() { if client != 0 { MIDIClientDispose(client); client = 0 } }

    static func sources() -> [Source] {
        (0..<MIDIGetNumberOfSources()).map { i in
            let e = MIDIGetSource(i)
            var s: Unmanaged<CFString>?, id: Int32 = 0
            MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s)
            MIDIObjectGetIntegerProperty(e, kMIDIPropertyUniqueID, &id)
            return Source(ref: e, id: id, name: (s?.takeRetainedValue() as String?) ?? "Sans nom")
        }
    }

    private func connect() {
        guard port != 0 else { return }
        let want = MIDI.sources().filter { s in
            switch choice { case .all: return true; case .none: return false; case .one(let id, _): return s.id == id }
        }
        for s in connected where !want.contains(s) { MIDIPortDisconnectSource(port, s.ref) }
        for s in want where !connected.contains(s) { MIDIPortConnectSource(port, s.ref, UnsafeMutableRawPointer(bitPattern: Int(s.ref))) }
        connected = want
    }

    var label: String {
        if let p = problem { return p }
        switch choice {
        case .all: return "Toutes les entrées"
        case .none: return "Aucune entrée"
        case .one(_, let n): return connected.isEmpty ? n + " (débranchée)" : n
        }
    }

    private static func stored() -> Choice {
        let d = UserDefaults.standard
        if let n = d.string(forKey: "midi.nom") { return .one(Int32(truncatingIfNeeded: d.integer(forKey: "midi.id")), n) }
        return d.bool(forKey: "midi.aucune") ? .none : .all
    }
    private static func store(_ c: Choice) {
        let d = UserDefaults.standard
        d.removeObject(forKey: "midi.nom"); d.removeObject(forKey: "midi.id"); d.set(c == .none, forKey: "midi.aucune")
        if case .one(let id, let n) = c { d.set(n, forKey: "midi.nom"); d.set(Int(id), forKey: "midi.id") }
    }

    // MARK: réception (fil CoreMIDI)

    private func receive(_ list: UnsafePointer<MIDIEventList>, _ from: Int) {
        for p in list.unsafeSequence() {
            let time = p.pointee.timeStamp == 0 ? mach_absolute_time() : p.pointee.timeStamp, n = Int(p.pointee.wordCount)
            withUnsafeBytes(of: p.pointee.words) { raw in
                let words = raw.bindMemory(to: UInt32.self)
                var i = 0
                while i < min(n, words.count) {
                    let w = words[i], kind = w >> 28, status = (w >> 16) & 0xFF, d1 = (w >> 8) & 0x7F, d2 = w & 0x7F
                    if kind == 1, [0xF8, 0xFA, 0xFB, 0xFC].contains(status), ownsClock(from, time) {
                        hm_midi(0xF | status << 8, time)
                    } else if kind == 2 {
                        hm_midi(status >> 4 | status << 8 | d1 << 16 | d2 << 24, time)
                    }
                    i += kind < 3 ? 1 : kind < 5 ? 2 : 4        // la longueur d'un message dépend de son type
                }
            }
        }
    }
    private func ownsClock(_ from: Int, _ t: UInt64) -> Bool {
        clockLock.lock(); defer { clockLock.unlock() }
        if from != clockOwner, clockSeen != 0, t < clockSeen + MIDI.second { return false }
        clockOwner = from
        clockSeen = t
        return true
    }
}
