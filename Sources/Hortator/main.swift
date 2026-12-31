// SPDX-License-Identifier: GPL-3.0-only
import AppKit

let app = NSApplication.shared
if CommandLine.arguments.contains("--selftest") { exit(SelfTest.run()) }
if CommandLine.arguments.contains("--selftest-sorties") { exit(SelfTest.outputs()) }
if CommandLine.arguments.contains("--selftest-midi") { exit(SelfTest.midi()) }
if CommandLine.arguments.contains("--selftest-prises") { exit(SelfTest.takes()) }
if CommandLine.arguments.contains("--selftest-samples") { exit(SelfTest.samples()) }
if CommandLine.arguments.contains("--selftest-decoupe") { exit(SelfTest.chops()) }
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count { exit(SelfTest.snapshot(CommandLine.arguments[i + 1])) }
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.mainMenu = AppDelegate.menu(delegate)
app.delegate = delegate
app.run()
