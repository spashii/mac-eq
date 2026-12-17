import SwiftUI
import AppKit
import DSPCore
import Devices
import AppCore

@main
struct MacEQApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store.shared
    @StateObject private var updates = Updates(gate: Store.shared.gate)

    var body: some Scene {
        WindowGroup("mac-eq") {
            ContentView().environmentObject(store)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updates.check() }
                    .disabled(!updates.canCheck)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var termination: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ n: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let store = Store.shared
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    if i + 2 < args.count { store.send(.hover(args[i + 2])) }
                    let r = ImageRenderer(content: ContentView().environmentObject(store))
                    r.scale = 2
                    if let tiff = r.nsImage?.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: args[i + 1]))
                    }
                    exit(0)
                }
            }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { AudioRoute.recoverParked() }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        termination = source
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let gate = Store.shared.gate
        if gate.isIdle { return .terminateNow }
        gate.runOnce { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

final class Store: ObservableObject {
    static let shared = Store()

    @Published private(set) var state = AppState()

    private let watcher = Devices.watcher()
    private var open: [String: DSPDevice] = [:]
    private let io = DispatchQueue(label: "mac-eq.io")
    let gate = IdleGate()

    init() {
        watcher.onChange = { [weak self] in self?.send(.presence(Devices.connected()?.info)) }
        watcher.start()
        send(.presence(Devices.connected()?.info))
    }

    func send(_ e: Event) {
        let (next, effects) = reduce(state, e)
        if next != state { state = next }
        gate.set(idle: next.activity == .idle)
        effects.forEach(run)
    }

    private func device(_ info: DeviceInfo) -> DSPDevice? {
        if let d = open[info.id] { return d }
        let d = Devices.plugins.first { $0.info == info }?.open()
        open[info.id] = d
        return d
    }

    private func onMain(_ e: Event) { DispatchQueue.main.async { self.send(e) } }

    private func run(_ effect: Effect) {
        switch effect {
        case .read(let info):
            guard let d = device(info) else { return }
            io.async {
                self.onMain(.readFinished(Result { try d.state() }.mapError(Failure.init)))
            }

        case .write(let info, let preset):
            guard let d = device(info) else { return }
            let route = AudioRoute(vendorID: info.vendorID, productID: info.productID)
            io.async {
                let wasPlaying = route.isPlaying
                let r = Result { try d.write(preset) { ph in self.onMain(.writePhase(ph)) } }.mapError(Failure.init)
                var resumed = true
                if wasPlaying, case .success = r {
                    let end = Date().addingTimeInterval(2.5)
                    while !route.isPlaying && Date() < end { usleep(100_000) }
                    resumed = route.isPlaying
                }
                self.onMain(.writeFinished(r, playbackResumed: resumed))
            }

        case .checkPresence:
            onMain(.presence(Devices.connected()?.info))

        case .requestAccess:
            Access.request()
        }
    }
}

enum Ink {
    static let paper = Color.white
    static let ink = Color(white: 0.07)
    static let grey = Color(white: 0.55)
    static let hairline = Color(white: 0.88)
    static let red = Color(red: 0.886, green: 0.137, blue: 0.102)
    static let green = Color(red: 0.0, green: 0.60, blue: 0.32)
}

extension Font {
    static func helvetica(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Helvetica Neue", size: size).weight(weight)
    }
}

enum Grid {
    static let margin: CGFloat = 24
    static let label: CGFloat = 64
    static let width: CGFloat = 340
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Ink.hairline).frame(height: 1) }
}

struct ContentView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let s = store.state
        VStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 40)
            DeviceTable(state: s)
            Spacer().frame(height: 24)
            Hairline()
            Response(curve: s.curve)
                .padding(.horizontal, Grid.margin).padding(.vertical, 20)
            Hairline()
            ForEach(Array(Library.presets.enumerated()), id: \.element.id) { i, p in
                PresetRow(number: i + 1, preset: p, state: s)
                Hairline()
            }
            if let n = s.notice { NoticeView(notice: n) }
        }
        .frame(width: Grid.width)
        .background(Ink.paper)
        .environment(\.colorScheme, .light)
    }
}

struct DeviceTable: View {
    let state: AppState

    var body: some View {
        let status = state.status
        VStack(alignment: .leading, spacing: 6) {
            row("Device") {
                Text(state.device?.name ?? Devices.supported.map(\.name).joined(separator: ", "))
                    .foregroundStyle(state.device == nil ? Ink.grey : Ink.ink)
            }
            row("Status") {
                HStack(spacing: 6) {
                    Circle().fill(color(status.tone)).frame(width: 7, height: 7)
                    Text(status.text).foregroundStyle(Ink.ink)
                }
            }
            if let playing = state.playing {
                row("Playing") { Text(playing).foregroundStyle(Ink.ink) }
            }
        }
        .font(.helvetica(13))
        .padding(.horizontal, Grid.margin)
    }

    func row<V: View>(_ label: String, @ViewBuilder _ value: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label).font(.helvetica(11)).foregroundStyle(Ink.grey).frame(width: Grid.label, alignment: .leading)
            value()
        }
    }

    func color(_ t: Tone) -> Color {
        switch t {
        case .neutral: Ink.hairline
        case .ok: Ink.green
        case .problem: Ink.red
        case .busy: Ink.ink
        }
    }
}

struct Response: View {
    let curve: AppState.Curve

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                switch curve {
                case .preset(let p): PresetLabel(preset: p, size: 26, weight: .bold)
                case .custom: Text("Custom EQ").font(.helvetica(26, .bold)).kerning(-0.6).foregroundStyle(Ink.ink)
                case .none: Text("–").font(.helvetica(26, .bold)).foregroundStyle(Ink.hairline)
                }
                Spacer()
                if case .preset(let p) = curve {
                    Text(String(format: "%.1f dB", p.preamp).replacingOccurrences(of: "-", with: "−"))
                        .font(.helvetica(11).monospacedDigit()).foregroundStyle(Ink.grey)
                }
            }
            Curve(bands: bands).frame(height: 100)
        }
    }

    var bands: [Band]? {
        switch curve {
        case .preset(let p): p.bands
        case .custom(let b): b
        case .none: nil
        }
    }
}

struct Curve: View {
    let bands: [Band]?

    var body: some View {
        Canvas { ctx, size in
            let range = 9.0
            func x(_ f: Double) -> CGFloat { CGFloat(log10(f / 20) / 3) * size.width }
            func y(_ db: Double) -> CGFloat { size.height / 2 - CGFloat(db / range) * size.height / 2 }

            for f in [100.0, 1000, 10000] {
                var p = Path(); p.move(to: CGPoint(x: x(f), y: 0)); p.addLine(to: CGPoint(x: x(f), y: size.height))
                ctx.stroke(p, with: .color(Ink.hairline), lineWidth: 1)
            }
            var zero = Path(); zero.move(to: CGPoint(x: 0, y: y(0))); zero.addLine(to: CGPoint(x: size.width, y: y(0)))
            ctx.stroke(zero, with: .color(Ink.grey.opacity(0.6)), lineWidth: 1)
            for (f, l) in [(20.0, "20"), (100, "100"), (1000, "1k"), (10000, "10k")] {
                ctx.draw(Text(l).font(.helvetica(9).monospacedDigit()).foregroundStyle(Ink.grey),
                         at: CGPoint(x: f == 20 ? 0 : x(f) + 4, y: size.height), anchor: .bottomLeading)
            }

            guard let bands else { return }
            var line = Path()
            var peak = (f: 20.0, db: -Double.infinity)
            for i in 0...200 {
                let f = 20 * pow(1000, Double(i) / 200)
                let v = DSP.response(bands, at: f)
                if v > peak.db { peak = (f, v) }
                let pt = CGPoint(x: x(f), y: y(v))
                i == 0 ? line.move(to: pt) : line.addLine(to: pt)
            }
            ctx.stroke(line, with: .color(Ink.ink), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if peak.db > 0.5 {
                let c = CGPoint(x: x(peak.f), y: y(peak.db))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)), with: .color(Ink.red))
            }
        }
    }
}

struct PresetLabel: View {
    let preset: Preset
    let size: CGFloat
    let weight: Font.Weight

    var body: some View {
        if preset.id == "schranz" {
            ZStack {
                Rectangle().fill(Ink.ink)
                Image(systemName: "heart.fill").font(.system(size: size * 0.62, weight: .bold)).foregroundStyle(.white)
            }
            .frame(width: size * 1.75, height: size * 1.2)
            .accessibilityLabel(preset.name)
        } else {
            Text(preset.name).font(.helvetica(size, weight)).kerning(size > 20 ? -0.6 : 0).foregroundStyle(Ink.ink)
        }
    }
}

struct PresetRow: View {
    @EnvironmentObject var store: Store
    let number: Int
    let preset: Preset
    let state: AppState
    @State private var hover = false

    var body: some View {
        let onDevice = state.active == preset
        let busy = state.writing == preset
        let enabled = state.canSelect
        Button { store.send(.select(preset)) } label: {
            HStack(spacing: 0) {
                Text(String(format: "%02d", number))
                    .font(.helvetica(11).monospacedDigit())
                    .foregroundStyle(onDevice ? Ink.red : Ink.grey)
                    .frame(width: Grid.label, alignment: .leading)
                PresetLabel(preset: preset, size: 15, weight: .medium)
                Spacer()
                if busy {
                    ProgressView().controlSize(.mini)
                } else if onDevice {
                    Text("On device").font(.helvetica(11)).foregroundStyle(Ink.red)
                }
            }
            .padding(.horizontal, Grid.margin)
            .frame(height: 44)
            .background(hover && enabled ? Color(white: 0.965) : Ink.paper)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(state.device == nil ? 0.35 : 1)
        .onHover { h in
            hover = h
            if h { store.send(.hover(preset.id)) } else if state.hovered == preset.id { store.send(.hover(nil)) }
        }
    }
}

struct NoticeView: View {
    @EnvironmentObject var store: Store
    let notice: Notice

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(notice.text)
                .foregroundStyle(notice.kind == .error ? Ink.red : Ink.grey)
                .fixedSize(horizontal: false, vertical: true)
            if let action = notice.action {
                Button(title(action)) { perform(action) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Ink.ink)
                    .underline()
            }
        }
        .font(.helvetica(11))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, Grid.margin + Grid.label).padding(.trailing, Grid.margin)
        .padding(.top, 14).padding(.bottom, 18)
    }

    func title(_ a: Notice.Action) -> String {
        switch a {
        case .retryRead: "Try again"
        case .openPrivacySettings: "Open Privacy & Security"
        }
    }

    func perform(_ a: Notice.Action) {
        switch a {
        case .retryRead: store.send(.retryRead)
        case .openPrivacySettings:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        }
    }
}
