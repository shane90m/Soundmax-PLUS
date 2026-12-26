import SwiftUI

/// Settings popover.
struct GenreSettingsView: View {
    @EnvironmentObject var router: GenreRouter
    @EnvironmentObject var eqModel: EQModel

    var learning=false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !learning {
                Toggle("Local music lookups only", isOn:$router.localOnly)
                Text("When off, song details may be sent to genre providers and Spotify. Audio stays on this Mac.").font(.caption)
                spotifySection.disabled(router.localOnly)
                Divider()
                lastFMSection
                Divider()
                discogsSection
                Divider()
                } else {
                adaptiveSection
                Divider()
                curvesSection.disabled(router.independent)
                Divider()
                playlistSection.disabled(router.independent)
                }
            }
            .padding()
        }
        .frame(width: 400, height: 420)
    }

    private var spotifySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Spotify").font(.headline)
            TextField("Client ID", text: $router.clientID)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 4) {
                Text("Redirect URI:").font(.caption).foregroundColor(.secondary)
                Text(SpotifyClient.redirectURI).font(.caption.monospaced()).textSelection(.enabled)
            }
            HStack {
                Button(router.isConnected ? "Disconnect" : (router.isConnecting ? "Waiting for browser…" : "Connect Spotify")) {
                    router.connectOrDisconnect()
                }
                .disabled(router.isConnecting || (!router.isConnected && router.clientID.isEmpty))
                if router.isConnected {
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(.green)
                    Spacer()
                    Button("Refresh playlists") { router.loadPlaylists(force: true) }
                        .font(.caption)
                }
            }
            if let error = router.lastError {
                Text(error).font(.caption).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var lastFMSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ListenBrainz (genre for mixed playlists)").font(.headline)
            SecureField("User token", text: $router.listenBrainzToken)
                .textFieldStyle(.roundedBorder)
            Text("Free: sign in at listenbrainz.org, then copy the token from Settings. Without it, Sonoir falls back to artist-only genres from MusicBrainz.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var discogsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Discogs (niche house and electronic)").font(.headline)
            SecureField("Personal access token", text: $router.discogsToken)
                .textFieldStyle(.roundedBorder)
            Text("Free: sign in at discogs.com, open Settings > Developers, and choose Generate new token. Used when ListenBrainz has no match.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var adaptiveSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Adapt to each track", isOn: $router.adaptiveEnabled)
                .font(.headline)
            Text(router.independent ? "Independent mode uses only this recording. Genre and playlist rules are paused. Profiles are stored separately on this Mac." : "Nudges the curve (±3 dB max) towards what's typical for that genre in your own listening. A new song is checked at 0:12 and every 30 s after; house, deep house and bass music only add bass after 1:15. Songs you've heard for over a minute or so start with their EQ already worked out, and each full play refines it. Chrome/YouTube audio is adjusted but never learned from.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(router.independent ? "Previous genre learning is preserved." : router.learnedSummary)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Reset genre learning") { router.confirmReset(learning:true) }
                    .font(.caption)
            }
        }
    }

    private var curvesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Curves").font(.headline)
            Picker("Curve", selection: $router.editingCurve) {
                ForEach(EQCurve.allCases) { curve in
                    Text(curve.title).tag(curve)
                }
            }
            HStack {
                Button("Load into sliders") { router.loadCurveIntoSliders() }
                Button("Save sliders to curve") { router.saveSlidersToCurve() }
                Spacer()
                Button("Reset all") { router.confirmReset(learning:false) }
            }
            .font(.caption)
            Text("To tweak a curve: load it, adjust the sliders, then save. While Auto EQ is on, slider changes don't touch your normal LG curve; turn Auto EQ off to edit that.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var playlistSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Playlists").font(.headline)
            ForEach(router.playlistNames, id: \.self) { name in
                VStack(alignment: .trailing, spacing: 2) {
                    HStack {
                        Text(name).lineLimit(1)
                        Spacer()
                        Picker("", selection: router.ruleBinding(for: name)) {
                            Text("By track genre").tag(PlaylistRule.byGenre)
                            Text("Normal curve").tag(PlaylistRule.ignore)
                            Divider()
                            ForEach(EQCurve.allCases) { curve in
                                Text(curve.title).tag(curve.rawValue)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                    if router.rule(forPlaylist: name) == PlaylistRule.byGenre {
                        HStack {
                            Text("if no genre found").font(.caption2).foregroundColor(.secondary)
                            Picker("", selection: router.fallbackBinding(for: name)) {
                                Text("Normal curve").tag(PlaylistRule.ignore)
                                Divider()
                                ForEach(EQCurve.allCases) { curve in
                                    Text(curve.title).tag(curve.rawValue)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 170)
                        }
                    }
                }
            }
            Text("Music playlists appear when Music reports their names. Unmatched songs use genre or the output baseline.")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}

