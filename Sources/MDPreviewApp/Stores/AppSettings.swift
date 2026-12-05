import Foundation

/// The reader's preferences, kept in `UserDefaults`.
///
/// Nothing is cached: every read goes to the defaults, so two instances over one suite always agree.
/// Setting a property to a value it does not already have (after clamping or validation) writes it
/// and posts `didChange` once; setting the same value posts nothing.
@MainActor public final class AppSettings {
    nonisolated public static let didChange = Notification.Name("MDPreviewAppSettingsDidChange")

    /// The theme used until the reader picks another. (The theme catalogue owns the identifier's
    /// meaning; this is the value it must recognise.)
    nonisolated public static let defaultThemeID = "builtin:system"

    nonisolated public static let zoomRange: ClosedRange<Double> = 0.5...3.0
    private static let defaultZoom = 1.0

    private enum Key {
        static let themeID = "themeID"
        static let alwaysLoadRemoteImages = "alwaysLoadRemoteImages"
        static let zoom = "zoom"
        static let editorURL = "editorURL"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public var themeID: String {
        get {
            guard let stored = defaults.string(forKey: Key.themeID), !stored.isEmpty else { return Self.defaultThemeID }
            return stored
        }
        set {
            let value = newValue.isEmpty ? Self.defaultThemeID : newValue
            guard value != themeID else { return }
            defaults.set(value, forKey: Key.themeID)
            notify()
        }
    }

    public var alwaysLoadRemoteImages: Bool {
        get { defaults.bool(forKey: Key.alwaysLoadRemoteImages) }
        set {
            guard newValue != alwaysLoadRemoteImages else { return }
            defaults.set(newValue, forKey: Key.alwaysLoadRemoteImages)
            notify()
        }
    }

    /// Page zoom, clamped to `0.5 ... 3.0`. A stored value that is not a finite number reads as 1.0.
    public var zoom: Double {
        get {
            guard let stored = defaults.object(forKey: Key.zoom) as? Double, stored.isFinite else { return Self.defaultZoom }
            return Self.clamp(stored)
        }
        set {
            guard newValue.isFinite else { return }   // NaN and infinities are ignored, as when read back
            let value = Self.clamp(newValue)
            guard value != zoom else { return }
            defaults.set(value, forKey: Key.zoom)
            notify()
        }
    }

    /// The application the reader chose for editing; nil means the system default. Only file URLs
    /// are accepted or read back.
    public var editorURL: URL? {
        get {
            guard let stored = defaults.string(forKey: Key.editorURL),
                  let url = URL(string: stored), url.isFileURL
            else { return nil }
            return url
        }
        set {
            let value = newValue.flatMap { $0.isFileURL ? $0 : nil }
            guard value != editorURL else { return }
            if let value {
                defaults.set(value.absoluteString, forKey: Key.editorURL)
            } else {
                defaults.removeObject(forKey: Key.editorURL)
            }
            notify()
        }
    }

    public func zoomIn() { stepZoom(by: 1) }
    public func zoomOut() { stepZoom(by: -1) }
    public func resetZoom() { zoom = Self.defaultZoom }

    /// Steps in whole tenths so repeated steps never accumulate floating-point error
    /// (ten steps up from 1.0 is exactly 2.0).
    private func stepZoom(by tenths: Int) {
        let current = Int((zoom * 10).rounded())
        zoom = Double(current + tenths) / 10
    }

    private static func clamp(_ value: Double) -> Double {
        return min(max(value, zoomRange.lowerBound), zoomRange.upperBound)
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
