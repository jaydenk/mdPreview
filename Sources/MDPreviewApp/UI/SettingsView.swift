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
    /// Whether the editor in use is the reader's choice (not the default for plain text).
    private(set) var isUsingChosenEditor = false
    /// Whether a choice is stored at all, even one that no longer exists (so Use Default can clear it).
    private(set) var hasStoredChoice = false
    /// Whether the app has an updater (the app Xcode builds does; the package alone does not).
    var showsUpdates: Bool { updates != nil }
    /// False in a build without the update key: the controls are there, greyed out.
    private(set) var updatesAvailable = false
    /// The updater's own setting, which Sparkle's second-launch prompt also sets.
    private(set) var checksAutomatically = false
    private(set) var canCheckNow = false

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let catalog: ThemeCatalog
    @ObservationIgnored private let resolveEditor: (URL?) -> URL?
    @ObservationIgnored private let usableChoice: (URL?) -> URL?
    @ObservationIgnored private let updates: (any UpdateChecking)?
    @ObservationIgnored var onChooseEditor: () -> Void = {}
    @ObservationIgnored var onOpenThemesFolder: () -> Void = {}
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(settings: AppSettings, catalog: ThemeCatalog, updates: (any UpdateChecking)? = nil,
         resolveEditor: @escaping (URL?) -> URL? = { Editor.current(chosen: $0) },
         usableChoice: @escaping (URL?) -> URL? = { Editor.usableChoice($0) })
    {
        self.settings = settings
        self.catalog = catalog
        self.resolveEditor = resolveEditor
        self.usableChoice = usableChoice
        self.updates = updates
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
        let editor = settings.editorURL
        hasStoredChoice = editor != nil
        isUsingChosenEditor = usableChoice(editor) != nil
        editorName = resolveEditor(editor).map(Editor.displayName(of:))
        updatesAvailable = updates?.isAvailable ?? false
        checksAutomatically = updatesAvailable && updates?.automaticallyChecksForUpdates == true
        canCheckNow = updatesAvailable && updates?.canCheckForUpdates == true
    }

    func selectTheme(_ id: String) { settings.themeID = id }
    func setAlwaysLoadRemoteImages(_ value: Bool) { settings.alwaysLoadRemoteImages = value }
    func chooseEditor(_ url: URL) { settings.editorURL = url }
    func useDefaultEditor() { settings.editorURL = nil }

    /// The updater is not `AppSettings`, so nothing notifies: Settings reads it back straight away.
    func setChecksAutomatically(_ value: Bool) {
        guard let updates, updates.isAvailable else { return }
        updates.automaticallyChecksForUpdates = value
        refresh()
    }

    func checkNow() {
        guard let updates, updates.isAvailable, updates.canCheckForUpdates else { return }
        updates.checkForUpdates()
        refresh()
    }
}

/// The Settings form: theme, remote images, editor and, in the app, updates.
struct SettingsView: View {
    static let remoteImagesCaption = "Loading an image tells its host that you opened the document."
    /// What an automatic check sends: Sparkle's request carries the user agent "mdPreview/<version> Sparkle/<version>"
    /// (SPUUserAgent+Private.m) and, like any request, the Mac's IP address and preferred languages; no system profile
    /// (SUEnableSystemProfiling is NO). Installing stays the reader's choice (SUAllowsAutomaticUpdates is NO).
    static let updatesCaption = "Asks GitHub once a day whether a newer version is out, and tells you; nothing is installed unless you choose. Like any web request, it shows GitHub your IP address and language, and which version you have."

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
                        .disabled(!model.hasStoredChoice)
                        .accessibilityHint("Opens documents in the default application for plain text")
                    Button("Choose…") { model.onChooseEditor() }
                        .accessibilityHint("Chooses the application to open documents in")
                }
            }
            if model.showsUpdates {
                Section {
                    Toggle(isOn: Binding(get: { model.checksAutomatically },
                                         set: { model.setChecksAutomatically($0) }))
                    {
                        Text("Check for updates automatically")
                        Text(Self.updatesCaption)
                    }
                    .disabled(!model.updatesAvailable)
                    HStack {
                        Spacer()
                        Button("Check Now") { model.checkNow() }
                            .disabled(!model.canCheckNow)
                            .accessibilityHint("Checks for a newer version of mdPreview")
                    }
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
        return model.isUsingChosenEditor ? name : "\(name) (default)"
    }
}
