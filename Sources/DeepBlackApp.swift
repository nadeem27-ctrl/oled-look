import SwiftUI

@main
struct DeepBlackApp: App {
    @StateObject private var state: AppState

    init() {
        let s = AppState()
        _state = StateObject(wrappedValue: s)
        // Dev hook: DEEPBLACK_SNAPSHOT=1 briefly shows the panel in a window a few seconds after launch.
        if ProcessInfo.processInfo.environment["DEEPBLACK_SNAPSHOT"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Snapshot.show(PanelView().environmentObject(s)) }
        }
    }

    var body: some Scene {
        MenuBarExtra("Deep Black", systemImage: "circle.lefthalf.filled") {
            PanelView().environmentObject(state)
        }
        .menuBarExtraStyle(.window)
    }
}

struct PanelView: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "circle.lefthalf.filled").font(.title3)
                Text("Deep Black").font(.headline)
                Spacer()
                Text(s.displays.isEmpty ? "No external monitors" : "\(s.displays.count) monitor\(s.displays.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("OLED look", isOn: $s.oledOn).toggleStyle(.switch).font(.body.weight(.medium))
                    Picker("Strength", selection: $s.level) {
                        ForEach(AppState.Level.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().disabled(!s.oledOn)
                    Text("Deeper blacks, darker shadows, richer color.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Follow MacBook brightness", isOn: $s.syncOn).toggleStyle(.switch).font(.body.weight(.medium))
                    Group {
                        Picker("Method", selection: $s.method) {
                            ForEach(AppState.Method.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        LabeledSlider(title: "Darkest", value: $s.low, range: 0...90)
                        LabeledSlider(title: "Brightest", value: $s.high, range: 10...100)
                        Text(statusLine).font(.caption).foregroundStyle(.secondary)
                    }
                    .disabled(!s.syncOn)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }

            if !s.displays.isEmpty {
                Text(s.displays.map(\.name).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let e = s.profileError {
                Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                Toggle("Open at login", isOn: Binding(get: { s.launchAtLogin }, set: { s.launchAtLogin = $0 }))
                    .toggleStyle(.checkbox)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            Text("Quitting restores the monitors' original colors. Your MacBook screen is never changed.")
                .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 330)
    }

    private var statusLine: String {
        guard let b = s.builtinPercent else { return "MacBook brightness unavailable (lid closed?)" }
        guard s.syncOn, let m = s.sentPercent else { return "MacBook \(b)%" }
        return "MacBook \(b)%  →  monitors \(m)%"
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        HStack {
            Text(title).frame(width: 64, alignment: .leading)
            Slider(value: $value, in: range, step: 1)
            Text("\(Int(value))%").monospacedDigit().frame(width: 38, alignment: .trailing)
        }.font(.callout)
    }
}
