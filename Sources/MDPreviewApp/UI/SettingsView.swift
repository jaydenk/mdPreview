import Observation
import SwiftUI

/// What the Settings form shows, copied from `AppSettings` and the theme catalogue and refreshed
/// whenever either may have changed. Every change goes straight to `AppSettings`, whose
/// notification brings it to every window at once (and back here).
@MainActor @Observable final class SettingsModel {
    private(set) var themes: [Theme] = []
    /// The theme the picker shows: the chosen one, or the default when the chosen one no longer loads.
    private(set) var shownThemeID = ThemeCatalog.defaultID
    private(set) var alwaysLoadRemoteImages = false
    /// The editor "Open in Editor" would use, or nil when there is none.
    private(set) var editorName: String?
    /// Whether the reader chose an editor (rather than using the default for plain text).
    private(set) var hasChosenEditor = false

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let catalog: ThemeCatalog
    @ObservationIgnored private let resolveEditor: (URL?) -> URL?
    @ObservationIgnored var onChooseEditor: () -> Void = {}
    @ObservationIgnored var onOpenThemesFolder: () -> Void = {}
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(settings: AppSettings, catalog: ThemeCatalog,
         resolveEditor: @escaping (URL?) -> URL? = { Editor.current(chosen: $0) })
    {
        self.settings = settings
        self.catalog = catalog
        self.resolveEditor = resolveEditor
        refresh()
        observer = NotificationCenter.default.addObserver(
            forName: AppSettings.didChange, object: settings, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Reads everything again, the theme folder included.
    func refresh() {
        themes = catalog.themes()
        let chosen = settings.themeID
        shownThemeID = themes.contains { $0.id == chosen } ? chosen : catalog.resolve(id: chosen).theme.id
        alwaysLoadRemoteImages = settings.alwaysLoadRemoteImages
        hasChosenEditor = settings.editorURL != nil
        editorName = resolveEditor(settings.editorURL).map(Editor.displayName(of:))
    }

    func selectTheme(_ id: String) { settings.themeID = id }
    func setAlwaysLoadRemoteImages(_ value: Bool) { settings.alwaysLoadRemoteImages = value }
    func chooseEditor(_ url: URL) { settings.editorURL = url }
    func useDefaultEditor() { settings.editorURL = nil }
}

/// The Settings form: theme, remote images and editor.
struct SettingsView: View {
    static let remoteImagesCaption = "Loading an image tells its host that you opened the document."

    let model: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker("Theme", selection: Binding(get: { model.shownThemeID }, set: { model.selectTheme($0) })) {
                    ForEach(model.themes) { theme in
                        Text(theme.name).tag(theme.id)
                    }
                }
                Button("Open Themes Folder") { model.onOpenThemesFolder() }
                    .accessibilityHint("Shows the folder where your own themes go")
            }
            Section {
                Toggle(isOn: Binding(get: { model.alwaysLoadRemoteImages },
                                     set: { model.setAlwaysLoadRemoteImages($0) }))
                {
                    Text("Always load remote images")
                    Text(Self.remoteImagesCaption)
                }
            }
            Section {
                LabeledContent("Editor") {
                    Text(editorDescription)
                        .foregroundStyle(model.editorName == nil ? .secondary : .primary)
                }
                .accessibilityElement(children: .combine)
                HStack {
                    Spacer()
                    Button("Use Default") { model.useDefaultEditor() }
                        .disabled(!model.hasChosenEditor)
                        .accessibilityLabel("Use the default editor")
                    Button("Choose…") { model.onChooseEditor() }
                        .accessibilityLabel("Choose an editor")
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var editorDescription: String {
        guard let name = model.editorName else { return "None found" }
        return model.hasChosenEditor ? name : "\(name) (default)"
    }
}
