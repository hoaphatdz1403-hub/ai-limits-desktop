import Foundation

/// Reads the sign-in that a service's own program keeps on this Mac. The app never
/// changes it and never renews it: renewing would sign that program out.
enum ProgramCredentials {
    /// Every readable JSON file among the paths, together as one JSON list. A path may hold `*`.
    static func read(files: [String]) -> String? {
        let texts = files.flatMap(matches).compactMap { path -> String? in
            guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber,
                  size.intValue <= 4_194_304, let data = FileManager.default.contents(atPath: path),
                  let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            // Only the dedicated Nous file may supply a token at its root. Ignore all other providers.
            let providers = file["providers"] as? [String: Any]
            let pool = file["credential_pool"] as? [String: Any]
            var entries = pool?["nous"] as? [[String: Any]] ?? []
            if let nous = providers?["nous"] as? [String: Any] { entries.append(nous) }
            if URL(fileURLWithPath: path).lastPathComponent == "nous_auth.json" { entries.append(file) }
            let filtered = entries.map { $0.filter { $0.key == "access_token" || $0.key == "expires_at" } }
            guard !filtered.isEmpty, let encoded = try? JSONSerialization.data(withJSONObject: ["credential_pool": ["nous": filtered]]) else { return nil }
            return String(decoding: encoded, as: UTF8.self)
        }
        return texts.isEmpty ? nil : "[\(texts.joined(separator: ","))]"
    }

    private static func matches(_ pattern: String) -> [String] {
        var found = glob_t()
        defer { globfree(&found) }
        guard glob(NSString(string: pattern).expandingTildeInPath, 0, nil, &found) == 0 else { return [] }
        return (0..<Int(found.gl_pathc)).compactMap { found.gl_pathv[$0].map { String(cString: $0) } }
    }
}
