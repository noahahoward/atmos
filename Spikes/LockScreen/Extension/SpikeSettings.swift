import Foundation

let spikeChoiceID = "atmos-live-spike"

/// The single tile the spike adds to System Settings > Wallpaper.
func spikeSettings(thumbnail: URL, provider: String) -> SettingsViewModels {
    let providerID = ChoiceProviderID(rawValue: provider)
    let choiceID = ChoiceID(id: spikeChoiceID, descriptor: ChoiceIDDescriptor(
        provider: providerID, identifier: spikeChoiceID, files: [], configuration: Data(spikeChoiceID.utf8)))
    let choice = ChoiceDescriptor(
        id: choiceID, provider: providerID, identifier: spikeChoiceID, name: "Atmos Live Spike",
        localizedDescription: "Live Metal test scene", thumbnail: .image(url: thumbnail), isDownloaded: true, options: [])
    let item = SettingsItem(
        id: choiceID, localizedName: "Atmos Live Spike", thumbnail: .image(url: thumbnail), choice: choice,
        contentBadge: .dynamic, showInTopLevel: true, sortOrder: 0, disposability: .none, contextMenu: nil)
    let group = SettingsGroup(
        id: GroupID(id: "atmos-spike"), items: [item], localizedName: "Atmos", disposability: .none, sortOrder: -100,
        sortID: GroupSortID(id: "com.apple.wallpaper.aerials"), allChoiceID: nil, shouldHideItemLabels: false, contextMenu: nil, thumbnail: nil)
    let model = SettingsViewModel(groups: [group], refreshPolicy: .default, isModificationDisabled: false)
    return SettingsViewModels(desktop: model, screenSaver: model)
}
