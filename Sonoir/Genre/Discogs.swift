import Foundation

/// Genre lookup via Discogs (free personal token from discogs.com/settings/developers).
/// Discogs tags releases with detailed styles ("Deep House", "Tech House", "Progressive House"),
/// which covers niche electronic music that ListenBrainz and MusicBrainz have no tags for.
enum Discogs {
    private static let userAgent = "Sonoir/1.2 ( personal EQ app )"
    private static var cache: [String: [String]] = [:]
    private static let lock = NSLock()

    /// Styles first (most common first), then broad genres, all lowercased.
    /// Returns [] when Discogs has nothing for this track, and also when the request fails.
    static func genreTags(artist: String, title: String, token: String) async -> [String] {
        let cleanTitle = title.lowercased().contains("mix") ? title : clean(title)
        let key = artist.lowercased() + "|" + cleanTitle.lowercased()
        if let cached = cachedTags(key) { return cached }

        // First try the structured artist + track search, then a looser free-text search.
        var result = await search(params: [
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "track", value: title)
        ], artist: artist, token: token)

        if let tags = result, tags.isEmpty {
            result = await search(params: [
                URLQueryItem(name: "q", value: "\(artist) \(cleanTitle)")
            ], artist: artist, token: token)
        }

        // nil means the request failed (rate limit, offline): don't cache that.
        guard let tags = result else { return [] }
        storeTags(tags, key: key)
        return tags
    }

    // Synchronous helpers so the lock is never held across an await.
    private static func cachedTags(_ key: String) -> [String]? {
        lock.lock(); defer { lock.unlock() }
        return cache[key]
    }

    private static func storeTags(_ tags: [String], key: String) {
        lock.lock(); defer { lock.unlock() }
        cache[key] = tags
    }

    /// "Song - Original Mix" / "Song (Extended Mix)" / "Song (feat. X)" -> "Song"
    private static func clean(_ title: String) -> String {
        var result = title.components(separatedBy: " - ").first ?? title
        for marker in [" (", " [", " feat.", " ft."] {
            if let range = result.range(of: marker, options: .caseInsensitive) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    private static func search(params: [URLQueryItem], artist: String, token: String) async -> [String]? {
        guard var components = URLComponents(string: "https://api.discogs.com/database/search") else { return nil }
        components.queryItems = params + [
            URLQueryItem(name: "type", value: "release"),
            URLQueryItem(name: "per_page", value: "12")
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("Discogs token=\(token)", forHTTPHeaderField: "Authorization")
        guard let result = try? await URLSession.shared.data(for: request),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }

        struct Response: Decodable {
            struct Item: Decodable {
                let title: String?
                let style: [String]?
                let genre: [String]?
            }
            let results: [Item]?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: result.0) else { return nil }

        // Discogs release titles look like "Artist - Release name". Only trust releases that
        // actually name this artist, so a similarly named compilation can't pick the genre.
        let artistKey = artist.lowercased()
        let relevant = (response.results ?? []).filter { ($0.title ?? "").lowercased().contains(artistKey) }

        var styleCounts: [String: Int] = [:]
        var genreCounts: [String: Int] = [:]
        for item in relevant {
            for style in item.style ?? [] { styleCounts[style.lowercased(), default: 0] += 1 }
            for genre in item.genre ?? [] { genreCounts[genre.lowercased(), default: 0] += 1 }
        }
        let styles = styleCounts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { $0.key }
        let genres = genreCounts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { $0.key }
        return styles + genres
    }
}

