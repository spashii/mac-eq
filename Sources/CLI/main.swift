import Foundation
import DSPCore
import Devices

let usage = """
usage: mac-eq <command> [--trace]

  status            connected device, active slot, active preset
  read              the device's EQ, band by band
  presets           the built-in presets
  devices           supported devices
  write <preset>    write a preset and verify it
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

func message(_ e: Error) -> String { (e as? LocalizedError)?.errorDescription ?? "\(e)" }
func hex(_ d: [UInt8]) -> String { d.map { String(format: "%02x", $0) }.joined(separator: " ") }
func table(_ bands: [Band]) { for (i, b) in bands.enumerated() { print("  \(i + 1)  \(b)") } }

var args = Array(CommandLine.arguments.dropFirst())
let trace = args.contains("--trace")
args.removeAll { $0 == "--trace" }
guard let cmd = args.first else { print(usage); exit(0) }

AudioRoute.recoverParked()
var interrupts: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM, SIGHUP] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
    source.setEventHandler {
        AudioRoute.recoverParked()
        exit(128 + sig)
    }
    source.resume()
    interrupts.append(source)
}

switch cmd {
case "presets":
    for p in Library.presets {
        print(String(format: "%-8@ preamp %+.1f dB", p.id as NSString, p.preamp))
        table(p.bands)
    }
    exit(0)
case "devices":
    for d in Devices.supported { print(String(format: "%-14@ %04X:%04X  %@", d.id as NSString, d.vendorID, d.productID, d.name)) }
    exit(0)
case "status", "read", "write":
    break
default:
    print(usage)
    exit(1)
}

guard let plugin = Devices.connected() else {
    if cmd == "status" { print("not connected"); exit(1) }
    fail(message(DSPError.notConnected))
}
let device = plugin.open()
if trace { device.trace = { print($0, hex($1)) } }

do {
    switch cmd {
    case "status":
        let s = try device.state()
        print("device  \(device.info.name)")
        print("slot    \(s.slot)")
        print("preset  \(s.preset?.id ?? "-")")
    case "read":
        let s = try device.state()
        print("\(device.info.name) · \(s.slot)")
        table(s.bank)
    default:
        guard args.count > 1, let p = Library.preset(args[1]) else {
            fail("unknown preset. one of: \(Library.presets.map(\.id).joined(separator: ", "))")
        }
        let s = try device.write(p) { ph in
            if ph == .restarting { print("saved, waiting for the device to restart") }
            if ph == .verifying { print("reading back") }
        }
        print(String(format: "wrote %@ (preamp %+.1f dB), verified", p.id, p.preamp))
        table(s.bank)
    }
} catch {
    if case DSPError.accessDenied = error { Access.request() }
    fail(message(error))
}
