import Foundation

let atmosChoiceID = "atmos"

/// The single tile Atmos adds to System Settings > Wallpaper.
func atmosTile(thumbnail: URL, provider: String) -> SettingsViewModels {
    let providerID = ChoiceProviderID(rawValue: provider)
    let choiceID = ChoiceID(id: atmosChoiceID, descriptor: ChoiceIDDescriptor(
        provider: providerID, identifier: atmosChoiceID, files: [], configuration: Data(atmosChoiceID.utf8)))
    let choice = ChoiceDescriptor(
        id: choiceID, provider: providerID, identifier: atmosChoiceID, name: "Atmos",
        localizedDescription: "Set up in the Atmos app", thumbnail: .image(url: thumbnail), isDownloaded: true, options: [])
    let item = SettingsItem(
        id: choiceID, localizedName: "Atmos", thumbnail: .image(url: thumbnail), choice: choice,
        contentBadge: .dynamic, showInTopLevel: true, sortOrder: 0, disposability: .none, contextMenu: nil)
    let group = SettingsGroup(
        id: GroupID(id: "atmos"), items: [item], localizedName: "Atmos", disposability: .none, sortOrder: -100,
        sortID: GroupSortID(id: "com.apple.wallpaper.aerials"), allChoiceID: nil, shouldHideItemLabels: false, contextMenu: nil, thumbnail: nil)
    let model = SettingsViewModel(groups: [group], refreshPolicy: .default, isModificationDisabled: false)
    return SettingsViewModels(desktop: model, screenSaver: model)
}
