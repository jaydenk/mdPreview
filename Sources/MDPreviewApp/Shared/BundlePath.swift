import Foundation

/// Whether a file lies inside a bundle. Open Recent and ticking both ask (the bundled notices are
/// neither recent nor ticked), so they share this one answer.
enum BundlePath {
    /// Whether `url`, symbolic links resolved, is inside `bundle`, symbolic links resolved.
    static func isInside(_ url: URL, bundle: URL) -> Bool {
        let bundlePath = bundle.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix(bundlePath.hasSuffix("/") ? bundlePath : bundlePath + "/")
    }
}
