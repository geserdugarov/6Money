import Foundation

/// The tested app's data container, as the test runner can see it.
///
/// In the Simulator every app's container sits in one folder, the runner's own among them,
/// and each names its owner in a metadata file. On a phone the sandbox hides one app's
/// container from another, and `url` is nil.
enum AppContainer {
    /// True where the test runner can look into other containers at all.
    static var isVisible: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// The tested app's bundle ID. The project gives the UI test bundle that ID with
    /// `.uitests` after it.
    static var bundleID: String? {
        let suffix = ".uitests"
        guard let own = Bundle(for: FlowTests.self).bundleIdentifier, own.hasSuffix(suffix) else { return nil }
        return String(own.dropLast(suffix.count))
    }

    /// The container whose metadata names the tested app. Containers of other apps, and of
    /// other installs of this project under another bundle ID, are passed over.
    static var url: URL? {
        guard isVisible, let bundleID else { return nil }
        let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: containers, includingPropertiesForKeys: nil
        )) ?? []
        return folders.first { folder in
            let metadata = folder.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
            guard let data = try? Data(contentsOf: metadata),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let fields = plist as? [String: Any] else { return false }
            return fields["MCMMetadataIdentifier"] as? String == bundleID
        }
    }
}
