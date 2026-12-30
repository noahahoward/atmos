import AtmosCore
import AtmosRendering
import SwiftUI

/// One switch for each effect, with its options while it is on.
struct EffectSection: View {
    @Bindable var model: AppModel
    /// Remembers each effect's options while it is off.
    @State private var remembered: [String: [String: OptionValue]] = [:]

    var body: some View {
        Section("Effects") {
            ForEach(SceneCatalog.effects) { effect in
                Toggle(effect.name, isOn: Binding(get: { values(effect.id) != nil }, set: { set(effect.id, $0 ? remembered[effect.id] ?? [:] : nil) }))
                if let values = values(effect.id) {
                    ForEach(effect.visibleOptions(values)) { option in
                        OptionControl(option: option, values: Binding(get: { self.values(effect.id) ?? [:] }, set: { set(effect.id, $0) })).padding(.leading, 14)
                    }
                }
            }
        }
    }

    private func values(_ id: String) -> [String: OptionValue]? { model.composition.effects.first { $0.sceneID == id }?.values }

    private func set(_ id: String, _ values: [String: OptionValue]?) {
        if values == nil { remembered[id] = self.values(id) }
        var effects = model.composition.effects.filter { $0.sceneID != id }
        if let values { effects.append(LayerSettings(sceneID: id, values: values)) }
        model.composition.effects = effects.sorted { $0.sceneID < $1.sceneID }
    }
}
