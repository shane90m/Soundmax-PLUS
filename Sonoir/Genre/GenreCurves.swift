import Foundation

/// The EQ curves. Gains are for the 10 bands: 32, 64, 125, 250, 500, 1K, 2K, 4K, 8K, 16K.
enum EQCurve: String, CaseIterable, Identifiable, Codable {
    case hipHop, ukRap, house, deepHouse, mellow, bassMusic, metal, darkRnB, indie

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hipHop: return "Hip hop / Trap"
        case .ukRap: return "UK rap & grime"
        case .house: return "House"
        case .deepHouse: return "Deep house"
        case .mellow: return "Mellow / soul"
        case .bassMusic: return "Bass music (DnB, dubstep)"
        case .metal: return "Metal"
        case .darkRnB: return "Dark / modern R&B"
        case .indie: return "Indie / alt rock"
        }
    }

    var defaultGains: [Float] {
        switch self {
        case .hipHop:    return [2, 5, 4, 1, 0, 0, 0, 0, 1, 1]
        case .ukRap:     return [1, 4, 3, 0, -1, 0, 1, 2, 1, 1]
        case .house:     return [1, 4, 3, 0, -1, 0, 0, 1, 2, 2]
        case .deepHouse: return [2, 4, 3, 1, 0, -1, 0, 0, 1, 1]
        case .mellow:    return [1, 3, 2, 1, 0, 0, 0, -1, 0, 1]
        case .bassMusic: return [3, 4, 2, -1, -1, 0, 1, 2, 2, 1]
        case .metal:     return [0, 2, 3, -1, -1, 0, 1, 1, 1, 0]
        // Sub weight, clean upper bass, smooth (not bright) top: SZA, Brent Faiyaz, trip hop, darkwave.
        case .darkRnB:   return [2, 4, 2, 0, -1, -1, 0, 0, 0, 0]
        // Guitars and vocals live in the mids, so no scoop; modest bass, a little air.
        case .indie:     return [1, 2, 2, 0, 0, 0, 1, 1, 1, 1]
        }
    }
}

/// What to do for a playlist.
enum PlaylistRule {
    static let byGenre = "genre"     // look up each track's genre tags
    static let ignore = "ignore"     // use your normal (device profile) curve

    static let defaults: [(name:String, rule:String)] = []
    static let defaultFallbacks:[String:String] = [:]
}

/// Maps genre tags (most popular first) to a curve.
enum GenreRules {
    // Exact tag matches, most specific genres first.
    private static let exact: [(EQCurve, Set<String>)] = [
        (.metal, ["metal", "heavy metal", "metalcore", "thrash metal", "death metal", "nu metal",
                  "black metal", "djent", "deathcore", "hard rock", "post-hardcore"]),
        (.bassMusic, ["drum and bass", "drum n bass", "drum & bass", "dnb", "d&b", "jungle", "liquid funk",
                      "liquid drum and bass", "neurofunk", "dubstep", "brostep", "riddim", "bass music",
                      "uk bass", "breakbeat", "breaks", "jump up", "halftime", "phonk", "drift phonk",
                      "brazilian phonk"]),
        (.deepHouse, ["deep house", "deep tech", "organic house", "melodic house", "afro house",
                      "progressive house", "lo-fi house", "minimal", "minimal house", "amapiano", "afro tech",
                      "deep tech house", "melodic techno", "balearic", "tribal", "dub techno", "minimal techno",
                      "ambient house", "tribal house"]),
        (.house, ["house", "tech house", "uk garage", "garage", "speed garage", "bassline", "uk funky",
                  "disco house", "electro house", "funky house", "chicago house", "techno", "garage house"]),
        (.ukRap, ["grime", "uk rap", "uk drill", "drill", "uk hip hop", "british hip hop", "afroswing", "road rap"]),
        (.hipHop, ["hip-hop", "hip hop", "hiphop", "rap", "trap", "southern hip hop", "cloud rap", "west coast rap",
                   "east coast hip hop", "pop rap", "trap music", "conscious hip hop", "gangsta rap", "hardcore hip hop",
                   "afrobeats", "afrobeat", "afropop", "afro-fusion", "dancehall", "reggaeton", "emo rap"]),
        (.darkRnB, ["rnb", "r&b", "contemporary r&b", "alternative r&b", "alt r&b", "pbr&b", "trip hop", "trip-hop",
                    "darkwave", "coldwave", "dark pop", "witch house", "dark r&b", "trap soul"]),
        (.indie, ["indie rock", "alternative rock", "indie", "post-punk", "grunge", "garage rock", "shoegaze", "emo",
                  "britpop", "rock", "punk", "punk rock", "new wave", "synth-pop", "synthpop", "dream pop",
                  "indie pop", "alternative", "art rock", "post-rock", "pop rock", "glam rock", "noise pop"]),
        (.mellow, ["soul", "neo-soul", "neo soul", "contemporary r&b", "jazz", "chillout", "chill",
                   "lo-fi", "lofi", "downtempo", "ambient", "acoustic", "singer-songwriter", "funk"])
    ]

    static func curve(forTags tags: [String]) -> (curve: EQCurve, tag: String)? {
        // Pass 1: exact match, in tag popularity order.
        for tag in tags {
            for (curve, names) in exact where names.contains(tag) {
                return (curve, tag)
            }
        }
        // Pass 2: looser "contains" match.
        for tag in tags {
            if tag.contains("metal") { return (.metal, tag) }
            if tag.contains("dubstep") || tag.contains("jungle") || (tag.contains("drum") && tag.contains("bass")) { return (.bassMusic, tag) }
            if tag.contains("deep") && tag.contains("house") { return (.deepHouse, tag) }
            if (tag.contains("house") || tag.contains("garage")) && !tag.contains("rock") { return (.house, tag) }
            if tag.contains("grime") || tag.contains("drill") { return (.ukRap, tag) }
            if tag.contains("phonk") { return (.bassMusic, tag) }
            if tag.contains("r&b") || tag.contains("rnb") || tag.contains("trip hop") || tag.contains("darkwave") { return (.darkRnB, tag) }
            if tag.contains("hip") || tag.contains("rap") || tag.contains("trap") { return (.hipHop, tag) }
            if tag.contains("soul") { return (.mellow, tag) }
            if tag.contains("rock") || tag.contains("punk") || tag.contains("indie") { return (.indie, tag) }
        }
        // Pass 3: broad families, so fewer tracks fall through.
        let broad: [(EQCurve, [String])] = [
            (.house, ["electronic", "dance", "edm", "electro", "club", "electronica", "disco", "nu disco"]),
            (.mellow, ["pop", "folk", "jazz", "blues", "gospel", "chill", "lounge", "bossa nova",
                       "classical", "soundtrack", "new age", "neoclassical", "modern classical", "piano"])
        ]
        for tag in tags {
            for (curve, names) in broad where names.contains(tag) {
                return (curve, tag)
            }
        }
        return nil
    }
}

/// Genre lookup via ListenBrainz (free account; needs your user token from listenbrainz.org/settings).
/// Finds the exact recording, then combines its tags with the album's and the artist's.
enum ListenBrainz {
    private static let userAgent = "Sonoir/1.1 ( personal EQ app )"
    private static var cache: [String: [String]] = [:]
    private static let lock = NSLock()

    static func genreTags(artist: String, title: String, token: String) async -> [String] {
        let cleanTitle = clean(title)
        let key = artist.lowercased() + "|" + title.lowercased()
        if let cached = cachedTags(key) { return cached }

        var recording = await lookupRecording(artist:artist,title:title,token:token)
        if recording == nil && title != cleanTitle && !title.lowercased().contains("mix") {
            recording = await lookupRecording(artist:artist,title:cleanTitle,token:token)
        }
        guard let mbid = recording else { return [] }
        let tags = await recordingTags(mbid: mbid, token: token)
        storeTags(tags, key: key)
        return tags
    }

    /// "Song - Remastered 2011" / "Song (feat. X)" -> "Song"
    private static func clean(_ title: String) -> String {
        var result = title.components(separatedBy: " - ").first ?? title
        for marker in [" (feat", " (with", " [feat", " (ft", " ft. ", " feat. "] {
            if let range = result.range(of: marker, options: .caseInsensitive) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    private static func get(_ url: URL, token: String) async -> Data? {
        var request = URLRequest(url: url)
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: request) else { return nil }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            NSLog("Sonoir: ListenBrainz HTTP %ld", status)
            return nil
        }
        return result.0
    }

    private static func lookupRecording(artist: String, title: String, token: String) async -> String? {
        guard var components = URLComponents(string: "https://api.listenbrainz.org/1/metadata/lookup/") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "recording_name", value: title)
        ]
        guard let url = components.url, let data = await get(url, token: token) else { return nil }
        struct Response: Decodable { let recording_mbid: String? }
        return (try? JSONDecoder().decode(Response.self, from: data))?.recording_mbid
    }

    private static func recordingTags(mbid: String, token: String) async -> [String] {
        guard var components = URLComponents(string: "https://api.listenbrainz.org/1/metadata/recording/") else { return [] }
        components.queryItems = [
            URLQueryItem(name: "recording_mbids", value: mbid),
            URLQueryItem(name: "inc", value: "tag")
        ]
        guard let url = components.url, let data = await get(url, token: token) else { return [] }

        struct Tag: Decodable { let tag: String; let count: Int? }
        struct TagGroups: Decodable { let recording: [Tag]?; let release_group: [Tag]?; let artist: [Tag]? }
        struct Entry: Decodable { let tag: TagGroups? }
        guard let response = try? JSONDecoder().decode([String: Entry].self, from: data),
              let groups = response[mbid]?.tag ?? response.values.first?.tag else { return [] }

        // Track tags first, then album, then artist; most-voted first within each.
        func sorted(_ tags: [Tag]?) -> [Tag] { (tags ?? []).sorted { ($0.count ?? 0) > ($1.count ?? 0) } }
        var seen = Set<String>()
        var result: [String] = []
        for tag in sorted(groups.recording) + sorted(groups.release_group) + sorted(groups.artist) {
            let name = tag.tag.lowercased()
            if seen.insert(name).inserted { result.append(name) }
        }
        return Array(result.prefix(20))
    }

    private static func cachedTags(_ key: String) -> [String]? {
        lock.lock(); defer { lock.unlock() }
        return cache[key]
    }

    private static func storeTags(_ tags: [String], key: String) {
        lock.lock(); defer { lock.unlock() }
        cache[key] = tags
    }
}

/// Genre lookup via MusicBrainz (free, no account or key). Results are cached per artist.
/// MusicBrainz asks for at most ~1 request per second and a descriptive User-Agent.
enum MusicBrainz {
    private static let userAgent = "Sonoir/1.1 ( personal EQ app )"
    private static var cache: [String: [String]] = [:]
    private static let lock = NSLock()

    static func genreTags(artist: String) async -> [String] {
        let key = artist.lowercased()
        if let cached = cachedTags(key) { return cached }

        guard let artistID = await findArtistID(name: artist) else { return [] }
        try? await Task.sleep(nanoseconds: 1_100_000_000)   // respect the rate limit
        let tags = await fetchTags(artistID: artistID)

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

    private static func request(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let result = try? await URLSession.shared.data(for: request),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return result.0
    }

    private static func findArtistID(name: String) async -> String? {
        // Quote the name for MusicBrainz's search syntax.
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\")
                          .replacingOccurrences(of: "\"", with: "\\\"")
        guard var components = URLComponents(string: "https://musicbrainz.org/ws/2/artist/") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "query", value: "artist:\"\(escaped)\""),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "3")
        ]
        guard let url = components.url, let data = await request(url) else { return nil }

        struct Response: Decodable {
            struct Artist: Decodable { let id: String; let name: String; let score: Int? }
            let artists: [Artist]?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let artists = response.artists, !artists.isEmpty else { return nil }
        // Prefer an exact name match, otherwise the top result if it's a confident match.
        if let exact = artists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return exact.id
        }
        if let top = artists.first, (top.score ?? 0) >= 90 { return top.id }
        return nil
    }

    private static func fetchTags(artistID: String) async -> [String] {
        guard let url = URL(string: "https://musicbrainz.org/ws/2/artist/\(artistID)?inc=genres+tags&fmt=json"),
              let data = await request(url) else { return [] }

        struct Response: Decodable {
            struct Tag: Decodable { let name: String; let count: Int? }
            let genres: [Tag]?
            let tags: [Tag]?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        // Curated genres first (most-voted first), then free-form tags.
        let genres = (response.genres ?? []).sorted { ($0.count ?? 0) > ($1.count ?? 0) }
        let tags = (response.tags ?? []).sorted { ($0.count ?? 0) > ($1.count ?? 0) }
        var seen = Set<String>()
        var result: [String] = []
        for tag in genres + tags {
            let name = tag.name.lowercased()
            if seen.insert(name).inserted { result.append(name) }
        }
        return Array(result.prefix(15))
    }
}

