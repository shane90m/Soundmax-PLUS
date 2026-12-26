import Foundation
import Network
import CryptoKit
import AppKit
import Security

enum SpotifyError: LocalizedError {
    case noClientID
    case notConnected
    case authFailed(String)
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .noClientID: return "Add your Spotify Client ID first."
        case .notConnected: return "Not connected to Spotify."
        case .authFailed(let message): return "Spotify sign-in failed: \(message)"
        case .http(let code, let body): return "Spotify error \(code): \(body.prefix(200))"
        }
    }
}

struct SpotifyNowPlaying {
    let trackID: String
    let trackName: String
    let artistName: String
    let playlistID: String?
    let artworkURL: URL?
    let isPlaying: Bool
}

/// Minimal Spotify Web API client: PKCE sign-in (no client secret), now playing, your playlists.
final class SpotifyClient {
    static let redirectPort: UInt16 = 43821
    static var redirectURI: String { "http://127.0.0.1:\(redirectPort)/callback" }

    private let scopes = "user-read-currently-playing user-read-playback-state playlist-read-private playlist-read-collaborative"
    private let refreshTokenKey = "spotify_refresh_token"

    var clientID: String = ""
    private var accessToken: String?
    private var accessTokenExpiry = Date.distantPast
    private var listener: NWListener?

    var hasRefreshToken: Bool { Keychain.read(refreshTokenKey) != nil }

    private var sessionID = UUID()
    private var refreshTask: Task<String, Error>?
    private var retryAt = Date.distantPast

    @discardableResult func disconnect() -> Bool {
        guard Keychain.delete(refreshTokenKey) else { return false }
        sessionID = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        accessToken = nil
        accessTokenExpiry = .distantPast
        return true
    }

    // MARK: - Sign-in (Authorization Code with PKCE)

    @MainActor func connect() async throws {
        let clientID = self.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else { throw SpotifyError.noClientID }

        let verifier = Self.randomString(length: 64)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomString(length: 16)

        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "state", value: state)
        ]
        guard let authorizeURL = components.url else { throw SpotifyError.authFailed("bad authorize URL") }

        let code = try await waitForCallback(expectedState: state) {
            NSWorkspace.shared.open(authorizeURL)
        }

        try await requestToken(form: [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": Self.redirectURI,
            "client_id": clientID,
            "code_verifier": verifier
        ])
    }

    /// Runs a one-shot web server on 127.0.0.1 to catch Spotify's redirect after you approve access.
    @MainActor private func waitForCallback(expectedState: String, onReady: @escaping () -> Void) async throws -> String {
        listener?.cancel()

        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        guard let port = NWEndpoint.Port(rawValue: Self.redirectPort) else {
            throw SpotifyError.authFailed("bad port")
        }
        let listener = try NWListener(using: params, on: port)
        self.listener = listener

        return try await withCheckedThrowingContinuation { continuation in
            var finished = false
            let finish: (Result<String, Error>) -> Void = { result in
                if finished { return }
                finished = true
                listener.newConnectionHandler = nil
                listener.stateUpdateHandler = nil
                listener.cancel()
                continuation.resume(with: result)
            }

            listener.newConnectionHandler = { connection in
                connection.start(queue: .main)
                var bytes = Data()
                func receiveLine() {
                    connection.receive(minimumIncompleteLength:1, maximumLength:16_384 - bytes.count) { data, _, done, error in
                    guard !finished, let data, error == nil else { connection.cancel(); return }
                    bytes.append(data)
                    guard bytes.range(of: Data("\r\n".utf8)) != nil else {
                        if done || bytes.count >= 16_384 { connection.cancel() } else { receiveLine() }
                        return
                    }
                    let request = String(decoding:bytes, as:UTF8.self)
                    let firstLine = request.components(separatedBy: "\r\n").first ?? ""
                    let parts = firstLine.split(separator: " ")
                    let path = parts.count >= 2 ? String(parts[1]) : ""
                    let isCallback = parts.first == "GET" && path.split(separator:"?").first == "/callback"

                    var code: String?
                    var state: String?
                    var error: String?
                    if isCallback, let comps = URLComponents(string: "http://127.0.0.1" + path) {
                        code = comps.queryItems?.first(where: { $0.name == "code" })?.value
                        state = comps.queryItems?.first(where: { $0.name == "state" })?.value
                        error = comps.queryItems?.first(where: { $0.name == "error" })?.value
                    }
                    let ok = code != nil && state == expectedState

                    let body = ok
                        ? "<html><body><h2>Authorisation received.</h2><p>Check Sonoir for connection status.</p></body></html>"
                        : "<html><body style='font-family:-apple-system;padding:40px'><h2>Spotify sign-in didn't complete.</h2><p>Go back to Sonoir and try again.</p></body></html>"
                    let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                        connection.cancel()
                    })

                    if isCallback && state == expectedState {
                        if ok, let code {
                            finish(.success(code))
                        } else {
                            finish(.failure(SpotifyError.authFailed(error ?? "state mismatch")))
                        }
                    }
                }
                }
                receiveLine()
                DispatchQueue.main.asyncAfter(deadline:.now()+10) { connection.cancel() }
            }

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    onReady()
                case .failed(let error):
                    finish(.failure(SpotifyError.authFailed("couldn't listen on port \(Self.redirectPort): \(error)")))
                default:
                    break
                }
            }

            listener.start(queue: .main)

            DispatchQueue.main.asyncAfter(deadline: .now() + 180) {
                finish(.failure(SpotifyError.authFailed("timed out waiting for approval")))
            }
        }
    }

    @MainActor private func requestToken(form: [String: String]) async throws {
        let session = sessionID
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncode(form).data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw SpotifyError.http(status, String(data: data, encoding: .utf8) ?? "")
        }

        struct TokenResponse: Decodable {
            let access_token: String
            let expires_in: Int
            let refresh_token: String?
        }
        let token = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard session == sessionID, !Task.isCancelled else { throw SpotifyError.notConnected }
        if let refresh = token.refresh_token, !Keychain.save(refreshTokenKey, refresh) {
            throw SpotifyError.authFailed("Could not save the refresh token in Keychain.")
        }
        accessToken = token.access_token
        accessTokenExpiry = Date().addingTimeInterval(TimeInterval(max(1, token.expires_in - 60)))
    }

    @MainActor private func validAccessToken() async throws -> String {
        if let token = accessToken, Date() < accessTokenExpiry { return token }
        if let task = refreshTask { return try await task.value }
        let session = sessionID
        let task = Task { @MainActor in try await self.refresh() }
        refreshTask = task
        defer { if sessionID == session { refreshTask = nil } }
        return try await task.value
    }

    @MainActor private func refresh() async throws -> String {
        guard let refresh = Keychain.read(refreshTokenKey) else { throw SpotifyError.notConnected }
        let clientID = self.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else { throw SpotifyError.noClientID }
        try await requestToken(form: [
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": clientID
        ])
        guard let token = accessToken else { throw SpotifyError.notConnected }
        return token
    }

    // MARK: - API

    /// Returns nil for HTTP 204 (nothing playing).
    @MainActor private func get(_ pathAndQuery: String, retry: Bool = true) async throws -> Data? {
        let session = sessionID
        guard Date() >= retryAt else { throw SpotifyError.http(429,"Waiting before retry") }
        let token = try await validAccessToken()
        guard session == sessionID else { throw SpotifyError.notConnected }
        guard let url = URL(string: "https://api.spotify.com/v1" + pathAndQuery) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard session == sessionID else { throw SpotifyError.notConnected }
        if status == 204 { return nil }
        if status == 429 {
            let wait = (response as? HTTPURLResponse)?.value(forHTTPHeaderField:"Retry-After")
            retryAt = Date().addingTimeInterval(max(1,Double(wait ?? "") ?? 30))
        }
        if status == 401 && retry {
            if accessToken == token { accessToken = nil }
            return try await get(pathAndQuery, retry:false)
        }
        guard (200..<300).contains(status) else {
            throw SpotifyError.http(status, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    /// Spotify's public lookup for one track's cover. Needs no sign-in, so it covers the case
    /// where the Web API is unavailable. Returns nil if Spotify has no thumbnail.
    static func publicCover(trackID: String) async -> URL? {
        var parts = URLComponents(string: "https://open.spotify.com/oembed")
        parts?.queryItems = [URLQueryItem(name: "url", value: "https://open.spotify.com/track/" + trackID)]
        guard let url = parts?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        struct Embed: Decodable { let thumbnail_url: String? }
        guard let address = (try? JSONDecoder().decode(Embed.self, from: data))?.thumbnail_url else { return nil }
        return URL(string: address)
    }

    func currentlyPlaying() async throws -> SpotifyNowPlaying? {
        guard let data = try await get("/me/player/currently-playing") else { return nil }

        struct Response: Decodable {
            struct Context: Decodable { let type: String?; let uri: String? }
            struct Artist: Decodable { let name: String? }
            struct Cover: Decodable { let url: String?; let width: Int? }
            struct Album: Decodable { let images: [Cover]? }
            struct Item: Decodable { let id: String?; let name: String?; let artists: [Artist]?; let album: Album? }
            let context: Context?
            let item: Item?
            let is_playing: Bool?
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard let item = response.item, let id = item.id else { return nil }

        var playlistID: String?
        if response.context?.type == "playlist", let uri = response.context?.uri {
            playlistID = uri.components(separatedBy: ":").last
        }
        // Smallest cover that is still sharp at 49 pt on a Retina screen.
        let covers = item.album?.images ?? []
        let cover = covers.filter { ($0.width ?? 0) >= 98 }.min { ($0.width ?? 0) < ($1.width ?? 0) } ?? covers.first

        return SpotifyNowPlaying(
            trackID: id,
            trackName: item.name ?? "",
            artistName: item.artists?.first?.name ?? "",
            playlistID: playlistID,
            artworkURL: cover?.url.flatMap { URL(string: $0) },
            isPlaying: response.is_playing ?? false
        )
    }

    /// Your playlists (owned and followed) as id -> name.
    func myPlaylists() async throws -> [String: String] {
        struct Page: Decodable {
            struct Playlist: Decodable { let id: String; let name: String }
            let items: [Playlist?]
            let next: String?
        }
        var result: [String: String] = [:]
        var path: String? = "/me/playlists?limit=50"
        var pages = 0
        while let current = path, pages < 20 {
            pages += 1
            guard let data = try await get(current) else { break }
            let page = try JSONDecoder().decode(Page.self, from: data)
            for playlist in page.items.compactMap({ $0 }) {
                result[playlist.id] = playlist.name
            }
            if let next = page.next, let range = next.range(of: "/v1") {
                path = String(next[range.upperBound...])
            } else {
                path = nil
            }
        }
        return result
    }

    // MARK: - Helpers

    private static func randomString(length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<length).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formEncode(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }
}

/// Stores the Spotify refresh token in your login keychain.
enum Keychain {
    #if PUBLIC_RELEASE
    private static let service="SoundMax Beta"
    #else
    private static let service = "SoundMax"
    #endif

    private static func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }

    @discardableResult static func save(_ key: String, _ value: String) -> Bool {
        let query = baseQuery(key)
        let fields = [kSecValueData as String: Data(value.utf8)]
        let result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if result == errSecSuccess { return true }
        guard result == errSecItemNotFound else { return false }
        return SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }

    static func read(_ key: String) -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult static func delete(_ key: String) -> Bool {
        let result = SecItemDelete(baseQuery(key) as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }
}

