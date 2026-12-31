import AtmosCore
import AtmosRendering
import SwiftUI
import UniformTypeIdentifiers

/// Chooses the user's own photo, video, page or link.
struct MediaControl: View {
    @Binding var text: String
    /// Whether anything saved still shows the item, which removing it would break.
    let isUsed: (MediaReference) -> Bool
    @State private var items: [MediaReference] = []
    @State private var link = ""
    @State private var message: String?
    @State private var isChoosing = false
    @State private var isAdding = false
    @State private var isTargeted = false
    @State private var removing: MediaReference?
    private let library = MediaLibrary.standard

    var body: some View {
        Group {
            if let current = MediaReference(text) {
                LabeledContent("Showing") { Label(current.name, systemImage: Self.symbol(current.kind)).lineLimit(1).truncationMode(.middle) }
            }
            HStack {
                Button(isAdding ? "Adding…" : "Choose File or Folder…") { isChoosing = true }.disabled(isAdding)
                if !items.isEmpty {
                    Spacer()
                    Menu("Recent") {
                        ForEach(items, id: \.self) { item in Button { show(item) } label: { Label(item.name, systemImage: Self.symbol(item.kind)) } }
                        Divider()
                        Menu("Remove from Atmos") { ForEach(items, id: \.self) { item in Button(item.name) { removing = item } } }
                    }
                    .fixedSize()
                }
            }
            TextField("Link", text: $link, prompt: Text("Web page or YouTube link, then Return")).onSubmit(useLink)
            if let message { Label(message, systemImage: "exclamationmark.triangle").font(.callout) }
            if isTargeted { Text("Drop to use it as your wallpaper.").font(.callout) }
            Text("Photos, videos, GIFs, HTML pages and Wallpaper Engine's web or video wallpapers. Sound is always off.").font(.caption).foregroundStyle(.secondary)
            if let current = MediaReference(text), YouTubeVideo(current.place) != nil, let url = URL(string: current.place) {
                Link("Watch on YouTube", destination: url)
                Text("Plays in YouTube's own player, without sound. Clicks, keys and media keys can't reach it, so it won't pause by accident.").font(.caption).foregroundStyle(.secondary)
            }
            if MediaReference(text)?.kind == .link {
                Text("This page loads from the internet, and its site can see that your Mac is showing it.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { items = library.items() }
        .onDrop(of: [.fileURL, .url], isTargeted: $isTargeted, perform: drop)
        .onReceive(NotificationCenter.default.publisher(for: MediaStatus.changed)) { note in
            if note.userInfo?["source"] as? String == text { message = note.userInfo?["message"] as? String }
        }
        .onChange(of: text) { message = nil }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.image, .movie, .html, .folder]) { result in
            switch result {
            case .success(let url): add(url)
            case .failure(let error): message = error.localizedDescription
            }
        }
        .confirmationDialog("Remove “\(removing?.name ?? "")” from Atmos?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("Remove", role: .destructive) { remove(item) }
        } message: { item in
            Text(isUsed(item) ? "One of your looks uses it and will be empty. Your original file isn't touched." : "Your original file isn't touched.")
        }
    }

    static func symbol(_ kind: MediaReference.Kind) -> String {
        switch kind { case .photo: "photo"; case .video: "film"; case .page: "doc.richtext"; case .link: "link" }
    }

    private func show(_ item: MediaReference) {
        text = item.text
        try? library.remember(item)
        items = library.items()
    }

    private func useLink() {
        guard !link.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let item = MediaReference(link: link) else { message = "That isn't a web address Atmos can open."; return }
        link = ""
        show(item)
    }

    private func add(_ url: URL) {
        isAdding = true
        message = nil
        Task {
            let result = await Task.detached { [library] in Result { try library.add(url) } }.value
            isAdding = false
            switch result {
            case .success(let item): show(item)
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    private func remove(_ item: MediaReference) {
        do { try library.remove(item) } catch { message = "Couldn't remove it: \(error.localizedDescription)" }
        if text == item.text { text = "" }
        items = library.items()
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in
                if url.isFileURL { add(url) } else if let item = MediaReference(link: url.absoluteString) { show(item) } else { message = "That isn't a web address Atmos can open." }
            }
        }
        return true
    }
}
