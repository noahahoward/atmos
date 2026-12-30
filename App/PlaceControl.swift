import AtmosCore
import SwiftUI

/// Finds a city by name. Nothing is sent until the user presses Return.
struct PlaceControl: View {
    let label: String
    @Binding var text: String
    @State private var query = ""
    @State private var results: [Place] = []
    @State private var message: String?
    @State private var search: Task<Void, Never>?

    var body: some View {
        if let place = Place(text) { LabeledContent(label, value: place.name) }
        TextField(Place(text) == nil ? label : "Change city", text: $query, prompt: Text("Type a name, then Return"))
            .onSubmit(find)
        ForEach(results, id: \.self) { place in
            Button { text = place.text; results = []; query = "" } label: {
                Label(place.name, systemImage: "mappin").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        Text(message ?? "Weather by [Open-Meteo](https://open-meteo.com). Atmos sends them the city you choose.")
            .font(.caption).foregroundStyle(.secondary)
            .onDisappear { search?.cancel() }
    }

    private func find() {
        let name = query.trimmingCharacters(in: .whitespaces)
        guard name.count >= 2 else { return }
        search?.cancel()
        results = []
        message = "Searching…"
        search = Task {
            do {
                let found = try await OpenMeteo.places(named: name)
                guard !Task.isCancelled else { return }
                results = found
                message = found.isEmpty ? "No city found. Try just its name, without the region." : nil
            } catch {
                guard !Task.isCancelled else { return }
                message = "Couldn't search. Check your internet connection and try again."
            }
        }
    }
}
