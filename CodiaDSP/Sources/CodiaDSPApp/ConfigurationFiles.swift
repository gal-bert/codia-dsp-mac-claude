import AppKit
import CodiaKit
import SwiftUI
import UniformTypeIdentifiers

/// The open and save panels for configuration files.
@MainActor enum ConfigurationFiles {
    static func chooseImport(_ c: DeviceController) {
        guard let m = c.model else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Configuration"
        panel.message = "Choose a tune saved by the Windows app (.\(TuneFile.windowsExtension(m))) or exported from this app."
        panel.prompt = "Open"
        panel.canChooseDirectories = false
        // Any file can be picked: a tune for another model then gets a clear message instead of being greyed out.
        if panel.runModal() == .OK, let url = panel.url { c.openConfiguration(url) }
    }

    static func chooseExport(_ c: DeviceController) {
        guard let m = c.model else { return }
        let ext = TuneFile.windowsExtension(m)
        let panel = NSSavePanel()
        panel.title = "Export Configuration"
        panel.message = "Saves the settings on screen in the Windows app's format."
        panel.prompt = "Export"
        panel.allowedContentTypes = [UTType(filenameExtension: ext), .json].compactMap { $0 }
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = "\(m.name) \(Date().formatted(.iso8601.year().month().day())).\(ext)"
        if panel.runModal() == .OK, let url = panel.url { c.exportConfiguration(to: url) }
    }
}

/// What an import will change, shown before anything happens.
struct ImportSheet: View {
    @Environment(DeviceController.self) private var c
    @Environment(\.dismiss) private var dismiss
    let plan: DeviceController.ImportPlan
    @State private var index = 0

    var body: some View {
        if let m = c.model {
            let (tune, adjusted) = m.clamped(tune: plan.file.tunes[index].state)
            let changes = TuneChanges(from: c.state, to: tune)
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Import configuration").font(.system(size: 17, weight: .semibold))
                    Text(plan.fileName).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(2).textSelection(.enabled)
                    Text("\(plan.file.source == .windows ? "Windows app tune" : "Codia DSP for Mac file") · \(plan.file.modelName)")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                if plan.file.tunes.count > 1 {
                    Picker("Tune", selection: $index) {
                        ForEach(plan.file.tunes.indices, id: \.self) { Text(plan.file.tunes[$0].name).tag($0) }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    if changes.isEmpty {
                        Text("This file matches the settings you have now.").font(.system(size: 13)).padding(12)
                    }
                    ForEach(Array(changes.lines.enumerated()), id: \.element.id) { i, l in
                        if i > 0 { Rectangle().fill(Theme.border).frame(height: 1) }
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(l.title).font(.system(size: 12, weight: .medium)).frame(width: 130, alignment: .leading)
                            Text(l.detail).font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(Theme.field, radius: 6)
                if !changes.peq.isEmpty {
                    Text("Numbers after an output are how many EQ bands change.").font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
                if !adjusted.isEmpty {
                    Label("\(adjusted.count) value\(adjusted.count == 1 ? " is" : "s are") outside this model's limits and will be moved to the nearest allowed value: \(adjusted.prefix(4).joined(separator: ", "))\(adjusted.count > 4 ? ", and more" : "").",
                          systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12)).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true)
                }
                Text(c.writesEnabled
                     ? "Writes are on, so the DSP changes right away. Your current settings are backed up first."
                     : "Dry run is on, so this only changes the screen. Your current settings are backed up first.")
                    .font(.system(size: 12)).foregroundStyle(c.writesEnabled ? Theme.danger : Theme.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(c.writesEnabled ? "Import and send to DSP" : "Import") {
                        c.importConfiguration(tune, fileName: plan.fileName)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(changes.isEmpty)
                }
            }
            .padding(20)
            .frame(width: 480)
            .preferredColorScheme(.dark)
        }
    }
}
