import Foundation

/// Version and build stamp shown in About. The commit comes from
/// Contents/Resources/BuildInfo.json, generated into the app bundle
/// by the "Stamp Build Info" build phase
/// (Scripts/stamp-build-info.sh). It must live in Resources, not in
/// the bundle root: unsealed files in the .app root fail code
/// signing.
enum BuildInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "1.0.0"
    }

    static var build: String {
        if let stamped = stampValue(forKey: "build"), !stamped.isEmpty {
            return stamped
        }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion")
            as? String ?? "3"
    }

    static var commit: String {
        if let stamped = stampValue(forKey: "commit"), !stamped.isEmpty {
            return stamped
        }
        return "unknown"
    }

    static var displayString: String {
        "Version \(version) (Build \(build), \(commit))"
    }

    private static func stampValue(forKey key: String) -> String? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/BuildInfo.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any],
              let value = dictionary[key] as? String else {
            return nil
        }
        return value
    }
}
