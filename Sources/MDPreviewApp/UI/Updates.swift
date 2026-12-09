import Foundation

/// What the app asks of its updater. The app target answers it with Sparkle (`SparkleUpdates`); this
/// library never imports Sparkle, so the Swift package has no dependency and tests use a fake.
@MainActor public protocol UpdateChecking: AnyObject {
    /// False when the app was built without what checking needs (`UpdateConfiguration`): then nothing
    /// is ever sent, Check for Updates… is greyed out and Settings' update controls with it.
    var isAvailable: Bool { get }
    /// Whether a check can start now (Sparkle says no while one is already under way).
    var canCheckForUpdates: Bool { get }
    /// The reader's choice; Sparkle asks for it on the second launch, and Settings changes it.
    var automaticallyChecksForUpdates: Bool { get set }
    /// Checks now and shows the result (Sparkle's own window).
    func checkForUpdates()
}

/// Whether an app's Info.plist holds what Sparkle needs to check safely: an `https` feed address and
/// a well-formed EdDSA public key (`SUPublicEDKey`). The key is the one value the owner adds
/// (`docs/releasing.md`); until then the plist holds a placeholder, which is not a key.
public enum UpdateConfiguration {
    /// A key is 32 bytes, written as base64: 44 characters ending in "=" (what `generate_keys` prints).
    /// Thirty-two zero bytes have that shape but are a placeholder, not anyone's key, and are refused.
    public static func isWellFormedPublicKey(_ value: Any?) -> Bool {
        guard let text = value as? String, text.count == 44,
              text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) }),
              let data = Data(base64Encoded: text)
        else { return false }
        return data.count == 32 && data.contains { $0 != 0 }
    }

    /// The plist's feed, when it is an `https` address.
    public static func feedURL(in info: [String: Any]) -> URL? {
        guard let text = info["SUFeedURL"] as? String, let url = URL(string: text), url.scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }

    /// Both are there and well formed.
    public static func isComplete(_ info: [String: Any]) -> Bool {
        feedURL(in: info) != nil && isWellFormedPublicKey(info["SUPublicEDKey"])
    }
}

/// Makes the app's updater.
public enum Updates {
    /// `start()` (which starts Sparkle) is called only when `info` is complete; otherwise the app gets
    /// an updater that is not available and never sends anything, rather than one that would check
    /// without a key to verify what it downloads.
    public static func make(info: [String: Any], start: () -> any UpdateChecking) -> any UpdateChecking {
        UpdateConfiguration.isComplete(info) ? start() : Unavailable()
    }

    /// The updater of a build without a key: greyed out, and silent.
    final class Unavailable: UpdateChecking {
        var isAvailable: Bool { false }
        var canCheckForUpdates: Bool { false }
        var automaticallyChecksForUpdates: Bool {
            get { false }
            set {}
        }
        func checkForUpdates() {}
    }
}
