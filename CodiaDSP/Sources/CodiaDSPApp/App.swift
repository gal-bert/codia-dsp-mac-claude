import AppKit
import CodiaKit
import SwiftUI

@main
struct CodiaDSPApp: App {
    @State private var controller = DeviceController()

    init() {
        // Running from `swift run` gives no bundle; make the app a regular foreground app anyway.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("Codia DSP") {
            ContentView()
                .environment(controller)
                .frame(minWidth: 1240, minHeight: 860)
                .preferredColorScheme(.dark)
                .onAppear {
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    // `--simulator <ProId>` opens the built-in simulator on launch (for demos and UI work).
                    let a = CommandLine.arguments
                    if let i = a.firstIndex(of: "--simulator"), a.indices.contains(i + 1), let p = UInt8(a[i + 1]), !controller.isConnected {
                        controller.connectSimulator(proId: p)
                    }
                    // `--window-size 1240x860` sets the content size (for layout checks).
                    if let i = a.firstIndex(of: "--window-size"), a.indices.contains(i + 1) {
                        let wh = a[i + 1].split(separator: "x").compactMap { Double($0) }
                        if wh.count == 2 {
                            DispatchQueue.main.async { NSApplication.shared.windows.first?.setContentSize(NSSize(width: wh[0], height: wh[1])) }
                        }
                    }
                }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Import Configuration…") { ConfigurationFiles.chooseImport(controller) }.keyboardShortcut("o").disabled(!controller.canUseFiles)
                Button("Export Configuration…") { ConfigurationFiles.chooseExport(controller) }.keyboardShortcut("e").disabled(!controller.canUseFiles)
                Divider()
                Button("Connect USB DSP") { controller.connectUSB() }.keyboardShortcut("k")
                Button("Read from DSP") { Task { await controller.readAll() } }.keyboardShortcut("r").disabled(!controller.isConnected)
                Button("Disconnect") { controller.disconnect() }.disabled(!controller.isConnected)
            }
        }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case tune = "Tune", mixer = "Mixer", system = "Presets", log = "Log"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .tune: return "slider.vertical.3"
        case .mixer: return "point.3.connected.trianglepath.dotted"
        case .system: return "square.stack.3d.up"
        case .log: return "list.bullet.rectangle"
        }
    }
}

struct ContentView: View {
    @Environment(DeviceController.self) private var c
    @SceneStorage("page") private var page: Page = .tune
    @State private var confirmWrites = false

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            Group {
                if c.isBusy && !c.hasFullRead {
                    VStack(spacing: 14) {
                        ProgressView(value: Double(c.progress.done), total: Double(max(c.progress.total, 1))).frame(width: 280)
                        Text("Reading the DSP… \(c.progress.done)/\(c.progress.total)").font(Theme.mono(12)).foregroundStyle(Theme.muted)
                    }
                    .padding(28)
                    .surface()
                } else if c.model == nil && page != .log {
                    ConnectView()
                } else {
                    switch page {
                    case .tune: TuneView()
                    case .mixer: MixerView()
                    case .system: SystemView()
                    case .log: LogView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottom) {
            if c.errorMessage == nil, let n = c.notice {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle").foregroundStyle(Theme.boost)
                    Text(n).font(.system(size: 12)).textSelection(.enabled).lineLimit(3)
                    Button("Dismiss") { c.dismissNotice() }.controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .floatingGlass(cornerRadius: 10)
                .padding(20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let e = c.errorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.danger)
                    Text(e).font(.system(size: 12)).textSelection(.enabled).lineLimit(3)
                    Button("Dismiss") { c.errorMessage = nil }.controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .floatingGlass(cornerRadius: 10)
                .padding(20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.15), value: c.errorMessage)
        .animation(.easeOut(duration: 0.15), value: c.notice)
        .sheet(item: Binding(get: { c.importPlan }, set: { c.importPlan = $0 })) { ImportSheet(plan: $0) }
        .hideWindowTitle()
        .toolbar {
            ToolbarItem(placement: .navigation) { StatusChip() }
            ToolbarItem(placement: .principal) {
                Picker("Page", selection: $page) {
                    ForEach(Page.allCases) { p in Text(p.rawValue).tag(p) }
                }
                .pickerStyle(.segmented)
                .frame(width: 300)
                .disabled(c.model == nil)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if c.isConnected {
                    Button { Task { await c.readAll() } } label: { Label("Read from DSP", systemImage: "arrow.down.circle") }
                        .disabled(c.isBusy)
                        .help("Read every setting from the DSP (read-only)")
                    Menu {
                        Button("Import Configuration…") { ConfigurationFiles.chooseImport(c) }
                        Button("Export Configuration…") { ConfigurationFiles.chooseExport(c) }
                    } label: { Label("Configuration file", systemImage: "doc") }
                        .disabled(!c.canUseFiles)
                        .help("Import or export a configuration file")
                    if c.writesEnabled {
                        Button { c.disableWrites() } label: { Label("Writes on", systemImage: "lock.open.fill") }
                            .tint(Theme.danger)
                            .help("Changes are being sent to the DSP. Click to go back to dry run.")
                    } else {
                        Button { confirmWrites = true } label: { Label("Dry run", systemImage: "lock.fill") }
                            .disabled(!c.hasFullRead)
                            .help("Writes are off: changes are shown and logged but not sent. Click to start sending changes to the DSP.")
                    }
                    Button { c.disconnect() } label: { Label("Disconnect", systemImage: "eject") }
                        .help("Disconnect")
                }
            }
        }
        .alert("Send changes to the DSP?", isPresented: $confirmWrites) {
            if c.unsentChanges.isEmpty {
                Button("Enable writes", role: .destructive) { c.enableWrites(sendEdits: false) }
            } else {
                Button("Enable and send my changes", role: .destructive) { c.enableWrites(sendEdits: true) }
                Button("Enable and drop my changes") { c.enableWrites(sendEdits: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
            From now on every change you make is sent to the DSP immediately.\(unsent)
            Before you continue, make sure you have a backup of your tune from the Windows app and a way to run it (Windows PC or Parallels).
            This app will also save what it read from the DSP as a backup file.
            \(c.isSimulated ? "\n(You are connected to the simulator, so nothing reaches real hardware.)" : "")
            """)
        }
    }
}

extension ContentView {
    /// Edits made in dry run are on screen but not in the DSP, so turning writes on has to settle them.
    private var unsent: String {
        let l = c.unsentChanges.lines
        return l.isEmpty ? "" : "\n\nYou have changes on screen that the DSP doesn't have yet: \(l.map { $0.title == "EQ" ? "EQ" : $0.title.lowercased() }.joined(separator: "; "))."
    }
}

/// Connection, model and write state, shown at the leading edge of the toolbar.
struct StatusChip: View {
    @Environment(DeviceController.self) private var c

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(subtitle).font(.system(size: 10)).foregroundStyle(c.writesEnabled ? Theme.danger : Theme.muted)
            }
        }
        .padding(.horizontal, 8)
        .help(c.transportDescription)
    }

    private var title: String {
        guard c.isConnected else { return c.connection == .connecting ? "Connecting…" : "Codia DSP" }
        return (c.model?.name ?? "Unknown model") + (c.isSimulated ? " · Simulator" : "")
    }
    private var subtitle: String {
        guard c.isConnected else { return "Not connected" }
        return c.writesEnabled ? "Writes on: changes go to the DSP" : "Dry run: changes are not sent"
    }
    private var color: Color {
        switch c.connection {
        case .disconnected: return Theme.faint
        case .connecting: return Theme.caution
        case .connected: return c.writesEnabled ? Theme.danger : Theme.text
        }
    }
}

struct ConnectView: View {
    @Environment(DeviceController.self) private var c
    @State private var simModel: UInt8 = 141

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect a Codia DSP").font(.system(size: 20, weight: .semibold))
            Text("Plug the DSP in with USB, then click Connect. The app reads every setting first and starts in dry run: nothing is written until you turn writes on.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted).frame(maxWidth: 440, alignment: .leading)
            Button { c.connectUSB() } label: { Label("Connect USB DSP", systemImage: "cable.connector") }
                .buttonStyle(.borderedProminent).tint(Theme.text).foregroundStyle(.black).controlSize(.large)
            HStack {
                Picker("Simulator model", selection: $simModel) {
                    ForEach(ModelCatalog.shared.models.values.sorted { $0.proId < $1.proId }, id: \.proId) { m in
                        Text("\(m.name) (ProId \(m.proId))").tag(m.proId)
                    }
                }
                .frame(width: 260)
                Button("Open simulator") { c.connectSimulator(proId: simModel) }
            }
            .padding(.top, 4)
            Rectangle().fill(Theme.border).frame(height: 1)
            let found = HIDTransport.list()
            Text(found.isEmpty ? "No USB device with vendor ID 28E9 is visible right now." : "Visible: \(found.map(\.description).joined(separator: "\n"))")
                .font(Theme.mono(11)).foregroundStyle(Theme.faint).textSelection(.enabled)
        }
        .padding(28)
        .frame(width: 520)
        .surface()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// The status chip already names the device, so the window title is hidden where the OS allows it.
    @ViewBuilder func hideWindowTitle() -> some View {
        if #available(macOS 15.0, *) { toolbar(removing: .title) } else { self }
    }
}
