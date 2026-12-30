import AtmosCore
import SwiftUI
import UniformTypeIdentifiers

/// Looks kept under a name, and a schedule that changes them by the time of day.
struct SavedLooksSection: View {
    @Bindable var model: AppModel
    @State private var isNaming = false
    @State private var name = ""
    @State private var isImporting = false
    @State private var removing: SavedLook?

    var body: some View {
        Section("Saved Looks") {
            if let scheduled = model.scheduledLook, model.editedDisplay == nil {
                Text("The schedule is showing “\(scheduled.name)”. Changes you make are kept in it.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.savedLooks) { saved in
                HStack {
                    Text(saved.name).lineLimit(1)
                    Spacer()
                    if model.look == saved.look { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityLabel("In use") } else { Button("Use") { model.use(saved) } }
                    Menu {
                        Button("Replace with Current Look") { model.replace(saved) }
                        Button("Export…") { model.export(saved) }
                        Divider()
                        Button("Delete…", role: .destructive) { removing = saved }
                    } label: { Image(systemName: "ellipsis") }
                    .menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(saved.name)")
                }
            }
            HStack {
                Button("Save Current Look…") { name = ""; isNaming = true }
                Spacer()
                Button("Import…") { isImporting = true }
            }
            if !model.savedLooks.isEmpty { schedule }
        }
        .alert("Save This Look", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Save") { model.saveLook(named: name) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Keeps the scene, clock, widgets and effects, for the desktop and the lock screen.") }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [UTType(filenameExtension: LookFile.fileExtension) ?? .json, .json]) { result in
            if case .success(let url) = result { model.importLook(from: url) }
        }
        .confirmationDialog("Delete “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { saved in
            Button("Delete", role: .destructive) { model.remove(saved) }
        }
    }

    @ViewBuilder private var schedule: some View {
        Toggle(isOn: Binding(get: { model.schedule.isOn }, set: { isOn in
            var schedule = model.schedule
            if isOn, schedule.entries.isEmpty, let first = model.savedLooks.first {
                schedule.entries = [.init(look: first.id, start: .sunrise), .init(look: (model.savedLooks.dropFirst().first ?? first).id, start: .sunset)]
            }
            schedule.isOn = isOn
            model.schedule = schedule
        })) {
            Text("Change by time of day")
            Text("Works even when Atmos is closed.")
        }
        if model.schedule.isOn {
            ForEach(model.schedule.entries) { entry in ScheduleRow(entry: binding(entry), looks: model.savedLooks) { model.schedule.entries.removeAll { $0.id == entry.id } } }
            Button("Add a Time") {
                if let look = model.savedLooks.first { model.schedule.entries.append(.init(look: look.id, start: .time(12 * 60))) }
            }
        }
    }

    private func binding(_ entry: LookSchedule.Entry) -> Binding<LookSchedule.Entry> {
        Binding(get: { model.schedule.entries.first { $0.id == entry.id } ?? entry }, set: { changed in
            if let index = model.schedule.entries.firstIndex(where: { $0.id == entry.id }) { model.schedule.entries[index] = changed }
        })
    }
}

private struct ScheduleRow: View {
    @Binding var entry: LookSchedule.Entry
    let looks: [SavedLook]
    let remove: () -> Void

    private enum Kind: Hashable { case sunrise, sunset, time }
    private var kind: Binding<Kind> {
        Binding(get: { switch entry.start { case .sunrise: .sunrise; case .sunset: .sunset; case .time: .time } },
                set: { entry.start = switch $0 { case .sunrise: .sunrise; case .sunset: .sunset; case .time: .time(12 * 60) } })
    }

    var body: some View {
        HStack {
            Picker("From", selection: kind) {
                Text("Sunrise").tag(Kind.sunrise)
                Text("Sunset").tag(Kind.sunset)
                Text("Time").tag(Kind.time)
            }
            .labelsHidden().fixedSize()
            if case .time(let minutes) = entry.start {
                DatePicker("Time", selection: Binding(
                    get: { Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date() },
                    set: { entry.start = .time(Calendar.current.component(.hour, from: $0) * 60 + Calendar.current.component(.minute, from: $0)) }), displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }
            Spacer()
            Picker("Look", selection: $entry.look) { ForEach(looks) { Text($0.name).tag($0.id) } }.labelsHidden()
            Button("Remove", systemImage: "minus.circle", action: remove).labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }
}
