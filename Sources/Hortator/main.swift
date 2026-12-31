// SPDX-License-Identifier: GPL-3.0-only
import AppKit

let app = NSApplication.shared
if CommandLine.arguments.contains("--selftest") { exit(SelfTest.run()) }
if CommandLine.arguments.contains("--selftest-sorties") { exit(SelfTest.outputs()) }
if CommandLine.arguments.contains("--selftest-midi") { exit(SelfTest.midi()) }
if CommandLine.arguments.contains("--selftest-prises") { exit(SelfTest.takes()) }
if CommandLine.arguments.contains("--selftest-samples") { exit(SelfTest.samples()) }
if CommandLine.arguments.contains("--selftest-decoupe") { exit(SelfTest.chops()) }
if CommandLine.arguments.contains("--selftest-projets") { exit(SelfTest.projects()) }
if CommandLine.arguments.contains("--selftest-midi-sortie") { exit(SelfTest.midiOut()) }
if CommandLine.arguments.contains("--selftest-pas") { exit(SelfTest.steps()) }
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count { exit(SelfTest.snapshot(CommandLine.arguments[i + 1])) }
if let i = CommandLine.arguments.firstIndex(of: "--selftest-projets-neuve"), i + 1 < CommandLine.arguments.count { exit(SelfTest.projects(on: CommandLine.arguments[i + 1])) }
if let i = CommandLine.arguments.firstIndex(of: "--rendu"), i + 2 < CommandLine.arguments.count { exit(SelfTest.render(CommandLine.arguments[i + 1], CommandLine.arguments[i + 2])) }
// une vérification inconnue ne doit jamais ouvrir l'app sur la vraie mémoire
if let a = CommandLine.arguments.first(where: { $0.hasPrefix("--") }) { print("option inconnue : \(a)"); exit(2) }
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.mainMenu = AppDelegate.menu(delegate)
app.delegate = delegate
app.run()
