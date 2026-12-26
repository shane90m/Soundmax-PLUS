import AppKit
import Foundation
import SwiftUI
import Combine

/// Watches Spotify, works out the right curve for each track, and fades the EQ to it.
/// Order of decision: playlist rule → ListenBrainz track tags → Discogs styles → MusicBrainz artist tags → your normal device profile.
final class GenreRouter: ObservableObject {
    @Published var localOnly = UserDefaults.standard.bool(forKey:"sm_local") {
        didSet { defaults.set(localOnly,forKey:"sm_local"); leaveTrack() }
    }
    // Settings (persisted)
    @Published var enabled: Bool = false {
        didSet {
            defaults.set(enabled, forKey: Keys.enabled)
            eqModel.pauseSaving = enabled
            if !enabled {
                leaveTrack()
                track = nil
                matchSource = nil
                activity = .none
                temporarilyAdjusted = false
                adjustmentCleared = false
            }
            updateAnalyzerActive()
            if enabled { setBase(eqModel.baseline, key:"browser", perTrack:false); refreshNow() } else { returnToDefault(reason: "Auto EQ off") }
        }
    }
    @Published var clientID: String = "" {
        didSet {
            defaults.set(clientID, forKey: Keys.clientID)
            spotify.clientID = clientID
        }
    }

    /// ListenBrainz user token (kept in the keychain).
    @Published var listenBrainzToken: String = "" {
        didSet {
            let token = listenBrainzToken.trimmingCharacters(in: .whitespacesAndNewlines)
            scheduleCredential("listenbrainz_token", token)
        }
    }

    /// Discogs personal token (kept in the keychain). Best source for niche electronic music.
    @Published var discogsToken: String = "" {
        didSet {
            let token = discogsToken.trimmingCharacters(in: .whitespacesAndNewlines)
            scheduleCredential("discogs_token", token)
        }
    }

    private var pendingTokens: [String:String] = [:]
    private func scheduleCredential(_ key:String, _ token:String) {
        pendingTokens[key] = token
        DispatchQueue.main.asyncAfter(deadline:.now()+0.8) { [weak self] in
            guard self?.pendingTokens[key] == token else { return }
            self?.commitCredential(key)
        }
    }

    private func commitCredential(_ key:String) {
        guard let value = pendingTokens.removeValue(forKey:key) else { return }
        let success = value.isEmpty ? Keychain.delete(key) : Keychain.save(key,value)
        if !success { lastError = "Could not update the credential in Keychain." }
    }

    /// Measure each track and nudge the curve to suit that recording.
    @Published var adaptiveEnabled: Bool = true {
        didSet {
            defaults.set(adaptiveEnabled, forKey: Keys.adaptive)
            updateAnalyzerActive()
            if independent {
                finishRecording()
                if enabled,let id=currentTrackID {beginRecording(id)}
                return
            }
            if adaptiveEnabled {
                restartAdaptiveForCurrentTrack()
            } else if let base = baseGains {
                applyCorrection(AdaptiveReferences.zeros, base: base, note: "", duration: 1.2, then: .curveApplied)
            }
        }
    }
    @Published var adaptiveNote = ""
    @Published var learnedSummary = ""

    // State shown in the UI
    @Published var isConnected = false
    @Published var isConnecting = false
    @Published var status = "Off"
    @Published var lastError: String?
    @Published var activeCurve: EQCurve?

    // Read-only values for the main panel. Set on the main thread only; no effect on the sound.
    struct TrackDisplay: Equatable {
        var id: String
        var title: String
        var artist: String
        var artworkURL: URL?
        var alternateURL: URL? = nil
    }
    enum Activity {
        case none, identifying, matching, curveApplied, learning, fineTuning, remembered, systemAudio
    }
    @Published private(set) var track: TrackDisplay?
    @Published private(set) var activity: Activity = .none
    @Published private(set) var matchSource: String?
    /// The user changed the EQ while Auto EQ is on, and it is still in place.
    @Published private(set) var temporarilyAdjusted = false
    /// Why the last Spotify Web API check failed; nil while it is working.
    @Published private(set) var spotifyProblem: String?
    /// True for a few seconds after an automatic change has replaced that adjustment.
    @Published private(set) var adjustmentCleared = false
    private var clearedGeneration = 0
    /// The curve chosen for this track, before the per-track correction.
    @Published private(set) var baseGains: [Float]?
    @Published var playlistNames: [String] = []
    @Published var showingSettings = false
    @Published var editingCurve: EQCurve = .house
    @Published private(set) var mapping: [String: String] = [:]   // lowercased playlist name -> rule
    @Published private(set) var curves: [String: [Float]] = [:]   // curve rawValue -> gains
    @Published private(set) var fallbacks: [String: String] = [:] // lowercased playlist name -> curve rawValue

    private let eqModel: EQModel
    private let analyzer: SpectrumAnalyzer
    private var references = AdaptiveReferences.load()
    private var correction = AdaptiveReferences.zeros
    private var adaptiveKey = "default"
    private var adaptiveGeneration = 0
    var matchingID:String? { enabled && adaptiveEnabled && trackPlaying ? currentTrackID : nil }
    var auditNote:String {
        if independent { return adaptiveNote.isEmpty ? "Independent recording" : adaptiveNote }
        let peak = correction.map { abs($0) }.max() ?? 0
        return String(format:"%@ · adaptive peak %.1f dB · %d references",adaptiveKey,peak,references.count(for:adaptiveKey))
    }
    @Published private(set) var independent = UserDefaults.standard.object(forKey:"sm16_independent") as? Bool ?? true
    let recordings=RecordingStore()
    @Published var signature=UserDefaults.standard.object(forKey:"sm163_tone") as? Bool ?? true {
        didSet {defaults.set(signature,forKey:"sm163_tone");lastSections=0;recordingTick()}
    }
    private var recordingID:String?
    private var lastSections=0
    private(set) var recordingLevel:Float=0
    private(set) var recordingPeak:Float=0
    var resetMix:()->Void = {}
    func switchMode() {
        if ambient {ambient=false;analyzer.captureRecording(false)}
        if independent {finishRecording()} else {finishMeasuring()}
        measuringID=nil; measuringKey=nil
        adaptiveGeneration+=1; requestGeneration+=1
        independent.toggle()
        defaults.set(independent,forKey:"sm16_independent")
        resetMix()
        analyzer.reset()
        if enabled {
            if trackPlaying { refreshNow() }
            else { setBase(eqModel.baseline,key:"browser",perTrack:false) }
        }
    }
    // General audio is deliberately transient. Keep no identity or persistent data.
    private var ambient=false
    private var ambientWindows=0
    private var ambientTarget=AdaptiveReferences.zeros
    private func ambientTick(){
        guard enabled, independent, adaptiveEnabled, !trackPlaying,candidate==nil,
              let device=inputDevice(), !LocalPlayback.output(on:device,music:false),
              !LocalPlayback.output(on:device,music:true) else {
            if ambient {
                ambient=false
                if recordingID==nil {
                    analyzer.captureRecording(false)
                    if enabled && independent && !temporarilyAdjusted {fade(to:AdaptiveReferences.zeros)}
                }
            }
            return
        }
        if !ambient {
            ambient=true;ambientWindows=0
            ambientTarget=AdaptiveReferences.zeros
            analyzer.captureRecording(true)
        }
        guard let live=analyzer.recordingSnapshot(), live.sections.count>ambientWindows else {return}
        ambientWindows=live.sections.count
        guard ambientWindows>=2 else {return}
        var recent=live
        recent.sections=Array(live.sections.suffix(6))
        let target=signature ? TonePreference.personal.apply(recent).map{$0*0.55}:recent.cuts
        if !temporarilyAdjusted && zip(target,ambientTarget).contains(where:{abs($0-$1)>0.2}) {
            fade(to:target,duration:3)
            ambientTarget=target
        }
        activity = .systemAudio
        adaptiveNote="Temporary adjustment · no recording saved"
        if ambientWindows>=12 {analyzer.captureRecording(true);ambientWindows=0}
    }
    private func beginRecording(_ id:String) {
        ambient=false
        guard recordingID != id else {return}
        resetMix()
        recordingID=id; lastSections=0
        recordings.open(id)
        analyzer.captureRecording(adaptiveEnabled)
        activeCurve=nil; matchSource=nil
        baseGains=AdaptiveReferences.zeros
        correction=AdaptiveReferences.zeros
        status="Independent recording"
        adaptiveNote=adaptiveEnabled ? "Measuring this recording" : "Learning off"
        activity=adaptiveEnabled ? .learning : .curveApplied
        fade(to:AdaptiveReferences.zeros,duration:0.8)
    }
    private func finishRecording(discard:Bool=false) {
        guard let id=recordingID else {return}
        if !discard,let live=analyzer.recordingSnapshot(){recordings.save(id,live)}
        analyzer.captureRecording(false)
        recordingID=nil; recordingLevel=0; recordingPeak=0
        resetMix()
    }
    private func recordingTick(){
        guard independent,enabled,adaptiveEnabled,let id=recordingID,id==matchingID,
              let live=analyzer.recordingSnapshot(),live.sections.count != lastSections else {return}
        lastSections=live.sections.count
        let saved=recordings.match(id,live)
        let chosen=saved ?? live
        let trusted=saved != nil || live.sections.count>=6
        if !trusted {recordingLevel=0; recordingPeak=0}
        if trusted {
            recordingLevel=chosen.levelCut
            recordingPeak=max(live.peakCut,chosen.peakCut)
        }
        let target: [Float]
        if signature && (saved != nil || live.sections.count>=2) {
            target=TonePreference.personal.apply(chosen)
        } else {target=trusted ? chosen.cuts : AdaptiveReferences.zeros}
        let note=String(format:"%d windows · %.1f LUFS · %.1f dBTP est. · stereo %.2f",lastSections,live.lufs,live.peak,live.correlation)
        adaptiveNote=recordings.writable ? note : "Profile read-only · "+note
        status=String(format:"Dynamics %.1f dB · crest %.1f dB · %d prior plays",live.spread,live.peak-live.lufs,saved?.plays ?? 0)
        activity=saved != nil ? .remembered : trusted ? .fineTuning : .learning
        if !temporarilyAdjusted && target != correction {
            correction=target
            fade(to:target,duration:3)
        }
    }
    private var trackPlaying = false
    private var lastSpotifyActivity = Date.distantPast
    private var continuousTimer: Timer?
    private let spotify = SpotifyClient()
    private let defaults = UserDefaults.standard
    private var playlistIDToName: [String: String] = [:]
    private var lastPlaylistFetch = Date.distantPast
    private var requestGeneration = 0
    private let memory = TrackMemory()
    private let oldMemory = TrackMemory(legacy:true)
    private var oldReferences = AdaptiveReferences.load(legacy:true)
    private var measuringID: String?               // the Spotify track the analyser is currently hearing
    private var measuringKey: String?              // its curve, once chosen
    private var currentTrackID: String?
    private var fadeTimer: Timer?
    private var spotifyObserver: NSObjectProtocol?
    private var pollTimer: Timer?
    private var sourceTimer: Timer?
    private var musicObserver: NSObjectProtocol?
    @Published var musicStatus = "Music — waiting for playback"
    @Published private(set) var musicCover: NSImage?
    private var musicEpoch = 0
    private var musicBusy = false
    private var nextRead = Date.distantPast
    private var musicGenre = ""
    private var musicPlaylist:String?
    var isMusic: Bool { candidate?.id.hasPrefix("applemusic:") == true }

    private func acceptMusic(_ song: MusicTrack) {
        guard enabled else { return }
        if candidate?.id != song.id {
            leaveTrack(discard: candidate != nil && !isMusic, restore:false)
            musicGenre = song.genre
            candidate = (song.id,song.artist,song.title)
            candidateTime = Date()
        }
        let originalPlaylist = musicPlaylist
        if let playlist = song.playlist {
            musicPlaylist = playlist
            if !playlistNames.contains(playlist) { playlistNames.append(playlist) }
        }
        if musicGenre.isEmpty { musicGenre = song.genre }
        if originalPlaylist != musicPlaylist && currentTrackID == song.id { refreshNow() }
        if let data = song.artwork, let image = NSImage(data:data), image.isValid {
            musicCover = image
            coverStatus = "Loaded from Music"
        }
        musicStatus = musicCover == nil ? "Music — metadata only" : "Music — local artwork"
        checkSource()
    }

    #if PUBLIC_RELEASE
    private static let defaultMusic=false
    #else
    private static let defaultMusic=true
    #endif
    @Published var musicDetails=UserDefaults.standard.object(forKey:"sm164_music") as? Bool ?? GenreRouter.defaultMusic {
        didSet {
            defaults.set(musicDetails,forKey:"sm164_music")
            musicEpoch+=1
            if musicDetails {readMusic(force:true)}
            else {musicStatus="Music · notifications only";musicCover=nil}
        }
    }
    private func readMusic(force:Bool = false) {
        guard musicDetails else {return}
        guard enabled, !musicBusy, inputDevice() != nil, force || Date() >= nextRead,
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.Music").first?.processIdentifier else { return }
        if !force && !isMusic && !LocalPlayback.output(on:inputDevice(),music:true) { return }
        musicBusy = true
        nextRead = Date().addingTimeInterval(6)
        let epoch = musicEpoch
        let cover = force || musicCover == nil
        DispatchQueue.global(qos:.utility).async {
            let result = Result { try MusicReader.read(pid,cover:cover) }
            DispatchQueue.main.async {
                self.musicBusy = false
                guard self.enabled, self.musicEpoch == epoch else { self.nextRead = .distantPast; return }
                switch result {
                case .success(let song?):
                    if LocalPlayback.output(on:self.inputDevice(),music:true) { self.acceptMusic(song) }
                case .success(nil):
                    if self.isMusic { self.leaveTrack() }
                case .failure(let error):
                    let denied = (error as NSError).code == -1743
                    self.musicStatus = denied ? "Music — allow Automation in System Settings" : "Music — using notifications"
                    self.nextRead = Date().addingTimeInterval(denied ? 300 : 12)
                }
            }
        }
    }
    private var candidate: (id:String, artist:String, title:String)?
    private var candidateTime = Date.distantPast
    private var polling = false
    var inputDevice: () -> UInt32? = { nil }
    @Published var coverStatus = "Waiting for address"

    private enum Keys {
        static let enabled = "genre_enabled"
        static let clientID = "genre_spotify_client_id"
        static let mapping = "genre_playlist_mapping"
        static let curves = "genre_curves"
        static let adaptive = "genre_adaptive"
        static let fallbacks = "genre_playlist_fallbacks"
    }

    init(eqModel: EQModel, analyzer: SpectrumAnalyzer) {
        self.eqModel = eqModel
        self.analyzer = analyzer

        // Property observers don't fire during init, so these just load.
        #if PUBLIC_RELEASE
        enabled=defaults.object(forKey:Keys.enabled) as? Bool ?? true
        localOnly=true
        independent=true
        musicStatus=musicDetails ? "Music · waiting for playback":"Music · notifications only"
        #else
        enabled = defaults.bool(forKey: Keys.enabled)
        #endif
        eqModel.pauseSaving = enabled
        adaptiveEnabled = defaults.object(forKey: Keys.adaptive) as? Bool ?? true
        analyzer.isActive = enabled && adaptiveEnabled
        #if !PUBLIC_RELEASE
        clientID = defaults.string(forKey: Keys.clientID) ?? ""
        listenBrainzToken = Keychain.read("listenbrainz_token") ?? ""
        discogsToken = Keychain.read("discogs_token") ?? ""
        spotify.clientID = clientID
        isConnected = spotify.hasRefreshToken
        #endif

        mapping = Self.loadJSON([String: String].self, key: Keys.mapping)
            ?? Dictionary(uniqueKeysWithValues: PlaylistRule.defaults.map { ($0.name.lowercased(), $0.rule) })
        curves = Self.loadJSON([String: [Float]].self, key: Keys.curves)
            ?? Dictionary(uniqueKeysWithValues: EQCurve.allCases.map { ($0.rawValue, $0.defaultGains) })
        fallbacks = Self.loadJSON([String: String].self, key: Keys.fallbacks) ?? PlaylistRule.defaultFallbacks
        playlistNames = PlaylistRule.defaults.map { $0.name }

        // Spotify's desktop app announces every play/pause/track change.
        #if !PUBLIC_RELEASE
        spotifyObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleSpotifyNotification(note)
        }

        #endif
        musicObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"), object:nil, queue:.main
        ) { [weak self] note in
            guard let self, let state = note.userInfo?["Player State"] as? String else { return }
            guard self.enabled else { return }
            self.musicEpoch += 1
            if state == "Playing" {
                if let song = MusicTrack(note.userInfo ?? [:]) { self.acceptMusic(song) }
                self.readMusic(force:true)
            } else if self.isMusic { self.leaveTrack() }
        }
        let monitor = Timer(timeInterval: 1, repeats:true) { [weak self] _ in self?.checkSource(); self?.ambientTick(); self?.recordingTick(); self?.readMusic() }
        RunLoop.main.add(monitor, forMode:.common)
        sourceTimer = monitor
        let poll = Timer(timeInterval: 10.0, repeats: true) { [weak self] _ in
            self?.pollForTrackChange()
        }
        RunLoop.main.add(poll, forMode: .common)
        pollTimer = poll

        // Adaptive EQ for audio that isn't from Spotify (Chrome, YouTube…).
        let continuous = Timer(timeInterval: 20.0, repeats: true) { [weak self] _ in
            self?.continuousTick()
        }
        RunLoop.main.add(continuous, forMode: .common)
        continuousTimer = continuous
        updateLearnedSummary()

        if enabled {
            if independent {eqModel.applyAutomatic(AdaptiveReferences.zeros)}
            status = "Waiting for local playback…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.loadPlaylists(force: true)
                self?.refreshNow()
            }
        }
    }

    deinit {
        sourceTimer?.invalidate()
        if let musicObserver { DistributedNotificationCenter.default().removeObserver(musicObserver) }
        pollTimer?.invalidate()
        continuousTimer?.invalidate()
        if let observer = spotifyObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    // MARK: - Spotify connection

    func connectOrDisconnect() {
        if isConnected {
            guard spotify.disconnect() else { lastError = "Could not remove the Spotify credential"; return }
            isConnected = false
            if !isMusic { leaveTrack() }
            playlistIDToName.removeAll()
            playlistNames = PlaylistRule.defaults.map { $0.name }
            spotifyProblem = nil
            status = enabled ? "Spotify disconnected — using genre tags only" : "Off"
            return
        }
        isConnecting = true
        lastError = nil
        Task {
            do {
                try await spotify.connect()
                await MainActor.run {
                    self.isConnecting = false
                    self.isConnected = true
                    self.loadPlaylists(force: true)
                    self.refreshNow()
                }
            } catch {
                await MainActor.run {
                    self.isConnecting = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func loadPlaylists(force: Bool = false) {
        guard isConnected, !localOnly else { return }
        guard force || Date().timeIntervalSince(lastPlaylistFetch) > 60 else { return }
        lastPlaylistFetch = Date()
        Task {
            do {
                let lists = try await spotify.myPlaylists()
                await MainActor.run {
                    guard self.isConnected else { return }
                    self.playlistIDToName = lists
                    var names = Set(lists.values).union(self.playlistNames.filter { $0.hasPrefix("Music · ") })
                    // Keep your configured playlists visible even if not returned.
                    for entry in PlaylistRule.defaults { names.insert(entry.name) }
                    self.playlistNames = names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                }
            } catch {
                await MainActor.run { self.lastError = error.localizedDescription }
            }
        }
    }

    // MARK: - Track changes

    private func handleSpotifyNotification(_ note: Notification) {
        guard enabled else { return }
        if isMusic {
            guard note.userInfo?["Player State"] as? String == "Playing",
                  LocalPlayback.output(on:inputDevice(),music:false) else { return }
        }
        let info = note.userInfo ?? [:]
        guard let state = info["Player State"] as? String else { return }
        guard state == "Playing" else { if candidate != nil { leaveTrack() }; return }
        guard let uri = info["Track ID"] as? String, uri.hasPrefix("spotify:track:") else {
            leaveTrack(); return
        }
        let id = String(uri.dropFirst("spotify:track:".count))
        guard id.count == 22, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            leaveTrack(); return
        }
        if currentTrackID != id {
            // Finalise the old track, but avoid a second audible fade via flat EQ.
            leaveTrack(restore:false)
        }
        candidate = (id, info["Artist"] as? String ?? "", info["Name"] as? String ?? "")
        candidateTime = Date()
        checkSource()
    }

    private func checkSource() {
        guard enabled, let local = candidate else { return }
        guard LocalPlayback.output(on:inputDevice(),music:isMusic) else {
            if trackPlaying || Date().timeIntervalSince(candidateTime) > 4 {
                leaveTrack(discard:true)
            } else if adaptiveKey != "browser" {
                setBase(eqModel.baseline, key:"browser", perTrack:false)
            }
            return
        }
        guard !trackPlaying || currentTrackID != local.id else { return }
        trackPlaying = true
        lastSpotifyActivity = Date()
        evaluate(trackID:local.id, artist:local.artist, title:local.title)
    }

    private func leaveTrack(discard: Bool = false, restore: Bool = true) {
        if ambient {ambient=false;analyzer.captureRecording(false)}
        musicEpoch += 1
        musicCover = nil
        musicGenre = ""
        musicPlaylist = nil
        candidate = nil
        requestGeneration += 1
        adaptiveGeneration += 1
        finishRecording(discard:discard)
        if discard { measuringID = nil; measuringKey = nil } else { finishMeasuring() }
        trackPlaying = false
        lastSpotifyActivity = .distantPast
        currentTrackID = nil
        track = nil
        activeCurve = nil
        matchSource = nil
        analyzer.reset()
        updateAnalyzerActive()
        if enabled && restore {
            status = "Normal curve — system audio"
            setBase(eqModel.baseline, key:"browser", perTrack:false)
            adaptiveNote = adaptiveEnabled ? "Adaptive: listening…" : ""
        }
    }

    func outputChanged() {
        fadeTimer?.invalidate()
        guard enabled else { return }
        if let local = candidate, trackPlaying {
            finishRecording()
            adaptiveGeneration += 1
            analyzer.reset()
            evaluate(trackID: local.id, artist:local.artist, title:local.title)
        } else {
            setBase(eqModel.baseline, key:"browser", perTrack:false)
        }
    }

    func shutdown() {
        requestGeneration += 1
        adaptiveGeneration += 1
        fadeTimer?.invalidate()
        analyzer.isActive = false
        finishRecording()
        if trackPlaying { finishMeasuring() }
        for key in Array(pendingTokens.keys) { commitCredential(key) }
        memory.flush()
    }

    private func pollForTrackChange() {
        guard enabled, !localOnly, isConnected, !isMusic, !polling else { return }
        polling = true
        let generation = requestGeneration
        Task { @MainActor in
            defer { self.polling = false }
            do {
                let now = try await self.spotify.currentlyPlaying()
                guard self.enabled, self.isConnected, generation == self.requestGeneration else { return }
                self.spotifyProblem = nil
                if self.independent,self.currentTrackID==nil,self.candidate==nil,let now,now.isPlaying,
                   LocalPlayback.output(on:self.inputDevice(),music:false) {
                    self.candidate=(now.trackID,now.artistName,now.trackName)
                    self.candidateTime=Date()
                    self.checkSource()
                }
                guard !self.isMusic, let id = self.currentTrackID else { return }
                guard let now, now.isPlaying, now.trackID == id else {
                    if Date().timeIntervalSince(self.lastSpotifyActivity) > 4 { self.leaveTrack(discard:true) }
                    return
                }
                self.setArtwork(now.artworkURL, trackID:id)
            } catch {
                if self.isConnected { self.spotifyProblem = error.localizedDescription }
            }
        }
    }

    func refreshNow() {
        guard enabled else { return }
        if let local = candidate, trackPlaying {
            evaluate(trackID:local.id, artist:local.artist, title:local.title)
        } else {
            status = "Waiting for local playback"
            checkSource()
        }
    }

    private func evaluate(trackID: String, artist: String, title: String) {
        requestGeneration += 1
        let generation = requestGeneration
        if !independent { fadeTimer?.invalidate() }
        if !independent && trackID != measuringID {
            // Save what was heard of the last track, and start listening to this one from its
            // first second, without waiting for the genre lookup.
            finishMeasuring()
            adaptiveGeneration += 1          // cancels the last track's pending checks
            updateAnalyzerActive()
            analyzer.reset()
            measuringID = trackID
        }
        currentTrackID = trackID
        if track?.id != trackID {
            coverStatus = "Looking up artwork"
            track = TrackDisplay(id: trackID, title: title, artist: artist, artworkURL: nil)
            if isMusic {
                coverStatus = musicCover == nil ? "Waiting for Music artwork" : "Loaded from Music"
            } else if !localOnly {
            Task {
                let cover = await SpotifyClient.publicCover(trackID: trackID)
                await MainActor.run {
                    self.setArtwork(cover, trackID:trackID)
                    if self.track?.id == trackID, self.track?.artworkURL == nil { self.coverStatus = "No address found" }
                }
            }
        }
        }
        if independent { beginRecording(trackID); return }
        matchSource = nil
        activity = .identifying
        let connected = isConnected && !isMusic && !localOnly
        let musicTag = musicGenre.lowercased()
        let localPlaylist = musicPlaylist
        let offline = localOnly
        let mappingSnapshot = mapping
        let fallbackSnapshot = fallbacks
        let lbToken = listenBrainzToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let discogsKey = discogsToken.trimmingCharacters(in: .whitespacesAndNewlines)
        status = "Checking \(artist)…"

        Task {
            if let name = localPlaylist, let rule = mappingSnapshot[name.lowercased()], rule != PlaylistRule.byGenre {
                await self.finish(generation:generation,curve:EQCurve(rawValue:rule),reason:name,source:"Music playlist")
                return
            }
            if let match = GenreRules.curve(forTags:[musicTag]) {
                await self.finish(generation:generation,curve:match.curve,reason:musicTag,source:"Apple Music")
                return
            }
            if offline {
                await self.finish(generation:generation,curve:nil,reason:"Local only")
                return
            }
            // 1. Which playlist is this playing from?
            var playlistID: String?
            if connected {
                try? await Task.sleep(nanoseconds: 600_000_000)
                for _ in 0..<3 {
                    guard await MainActor.run(body: { self.isConnected && self.requestGeneration == generation }) else { return }
                    if let now = try? await self.spotify.currentlyPlaying(), now.trackID == trackID {
                        playlistID = now.playlistID
                        await MainActor.run { self.setArtwork(now.artworkURL, trackID: trackID) }
                        break
                    }
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }
            }

            guard await MainActor.run(body: { self.enabled && self.requestGeneration == generation }) else { return }
            var playlistName: String? = localPlaylist
            if let id = playlistID {
                playlistName = await self.playlistName(for: id)
            }

            if let name = playlistName, localPlaylist == nil {
                let rule = mappingSnapshot["id:" + (playlistID ?? "")] ?? mappingSnapshot[name.lowercased()] ?? PlaylistRule.byGenre
                if rule == PlaylistRule.ignore {
                    await self.finish(generation: generation, curve: nil, reason: name, source: "Playlist")
                    return
                }
                if let curve = EQCurve(rawValue: rule) {
                    await self.finish(generation: generation, curve: curve, reason: name, source: "Playlist")
                    return
                }
            }

            // 2. Per-track genre tags: ListenBrainz (track + album + artist), Discogs (release styles),
            //    then MusicBrainz (artist).
            var seenTags: [String] = []
            await MainActor.run {
                if generation == self.requestGeneration, self.enabled { self.activity = .matching }
            }
            if !artist.isEmpty {
                if !lbToken.isEmpty {
                    var tags = self.memory.tags(trackID: trackID, source: "lb") ?? []
                    if tags.isEmpty {
                        tags = await ListenBrainz.genreTags(artist: artist, title: title, token: lbToken)
                        self.memory.setTags(tags, trackID: trackID, source: "lb")
                    }
                    seenTags = tags
                    if let match = GenreRules.curve(forTags: tags) {
                        await self.finish(generation: generation, curve: match.curve, reason: "\(artist) · \(match.tag)", source: "Genre")
                        return
                    }
                }
                if !discogsKey.isEmpty {
                    var styles = self.memory.tags(trackID: trackID, source: "discogs") ?? []
                    if styles.isEmpty {
                        styles = await Discogs.genreTags(artist: artist, title: title, token: discogsKey)
                        self.memory.setTags(styles, trackID: trackID, source: "discogs")
                    }
                    if seenTags.isEmpty { seenTags = styles }
                    if let match = GenreRules.curve(forTags: styles) {
                        await self.finish(generation: generation, curve: match.curve,
                                          reason: "\(artist) · \(match.tag) (Discogs)", source: "Genre")
                        return
                    }
                }
                var artistTags = self.memory.tags(trackID: trackID, source: "mb") ?? []
                if artistTags.isEmpty {
                    artistTags = await MusicBrainz.genreTags(artist: artist)
                    self.memory.setTags(artistTags, trackID: trackID, source: "mb")
                }
                if seenTags.isEmpty { seenTags = artistTags }
                if let match = GenreRules.curve(forTags: artistTags) {
                    await self.finish(generation: generation, curve: match.curve, reason: "\(artist) · \(match.tag)", source: "Artist")
                    return
                }
            }

            // 3. Nothing matched: use the playlist's fallback curve if it has one.
            let shown = seenTags.prefix(4).joined(separator: ", ")
            if let name = playlistName,
               let raw = fallbackSnapshot["id:" + (playlistID ?? "")] ?? fallbackSnapshot[name.lowercased()],
               let curve = EQCurve(rawValue: raw) {
                let why = shown.isEmpty ? "no tags for \(artist)" : "no match (\(shown))"
                await self.finish(generation: generation, curve: curve, reason: "\(name) fallback · \(why)", source: "Playlist fallback")
                return
            }
            await self.finish(generation: generation, curve: nil,
                              reason: shown.isEmpty ? "no tags found for \(artist)" : "no match for \(artist) (\(shown))")
        }
    }

    private func playlistName(for id: String) async -> String? {
        let cached = await MainActor.run { self.playlistIDToName[id] }
        if let cached { return cached }
        // Unknown playlist: refresh the list once and try again.
        if let lists = try? await spotify.myPlaylists() {
            await MainActor.run { if self.isConnected { self.playlistIDToName = lists } }
            return lists[id]
        }
        return nil
    }

    private func finish(generation: Int, curve: EQCurve?, reason: String, source: String? = nil) async {
        await MainActor.run {
            guard generation == self.requestGeneration, self.enabled else { return }
            self.matchSource = source
            if let curve {
                self.activeCurve = curve
                self.status = "\(curve.title) — \(reason)"
                let confidence:Float = source == "Artist" ? 0.55 : source == "Playlist fallback" ? 0.75 : 1
                let baseline = self.eqModel.baseline
                var target = zip(baseline,self.gains(for:curve)).map { $0 + ($1-$0)*confidence }
                let name = self.eqModel.currentDeviceName?.lowercased() ?? ""
                if name.contains("lg ultrafine"), confidence == 1, [.house,.deepHouse,.darkRnB].contains(curve),
                   self.gains(for:curve) == curve.defaultGains {
                    target[1] = min(12,target[1]+0.5)
                }
                self.setBase(target, key:curve.rawValue, perTrack:true)
            } else {
                self.returnToDefault(reason: reason)
            }
        }
    }

    // MARK: - Applying curves

    private func returnToDefault(reason: String) {
        activeCurve = nil
        status = enabled ? "Normal curve — \(reason)" : "Off"
        let gains = eqModel.baseline
        setBase(gains, key: "default", perTrack: enabled)
        if !enabled { adaptiveNote = "" }
    }

    // MARK: - Adaptive (per-track) correction

    private func updateAnalyzerActive() {
        analyzer.isActive = enabled && adaptiveEnabled
    }

    /// New base curve for a new track: drop the old correction, then measure this track.
    private func setBase(_ gains: [Float], key: String, perTrack: Bool) {
        let gains = independent && enabled ? AdaptiveReferences.zeros : gains
        baseGains = gains
        adaptiveKey = key
        correction = AdaptiveReferences.zeros
        adaptiveGeneration += 1
        activity = enabled ? .matching : .none
        fade(to: gains) { [weak self] in
            guard let self, self.activity == .matching else { return }
            self.activity = .curveApplied
        }
        guard !independent,perTrack, enabled, adaptiveEnabled else {
            if !adaptiveEnabled { adaptiveNote = "" }
            return
        }
        let id = currentTrackID
        if let id {
            measuringID = id
            measuringKey = key
        }

        // Heard enough of it before: work the correction out again from the stored fingerprint,
        // against what has been learned since, and hold it steady for the whole song.
        if let id, let stored = memory.fingerprint(trackID: id), stored.isComplete,
           references.hasReference(for: key) {
            let result = references.correction(for: stored.levels, key: key, learn: false)
            let note = result.note.replacingOccurrences(of: "Adaptive:", with: "Adaptive (from past plays):")
            applyCorrection(result.correction, base: gains, note: note, duration: 2.0, then: .remembered)
            return
        }
        // Saved by v10, no full fingerprint yet: use its saved EQ and measure quietly.
        if let id, let saved = memory.correction(trackID: id, key: key), EQModel.valid(saved) {
            let note = AdaptiveReferences.describe(saved).replacingOccurrences(of: "Adaptive:", with: "Adaptive (remembered):")
            applyCorrection(saved, base: gains, note: note, duration: 2.0, then: .remembered)
            return
        }
        // Only compare legacy fingerprints against the matching legacy reference.
        if let id, !defaults.bool(forKey:"sm_ignore_legacy") {
            var old = oldMemory.correction(trackID:id,key:key)
            if let fp = oldMemory.fingerprint(trackID:id), fp.isComplete, oldReferences.hasReference(for:key) {
                old = oldReferences.correction(for:fp.levels,key:key,learn:false).correction
            }
            if let old, EQModel.valid(old) {
                applyCorrection(old,base:gains,note:"Adaptive: prior library",duration:2,then:.remembered)
            }
        }
        adaptiveNote = "Adaptive: listening…"
        scheduleCheckpoint(generation: adaptiveGeneration, key: key, after: 12, trackStart: Date())
    }

    /// Stores the fingerprint of the track that just ended, and learns from it once.
    private func finishMeasuring() {
        guard let id = measuringID else { return }
        let key = measuringKey
        measuringID = nil
        measuringKey = nil
        guard adaptiveEnabled else { return }

        let snapshot = analyzer.snapshot()
        guard snapshot.frames >= 40 else { return }          // under ~7 s: ignore
        let merged = TrackMemory.Fingerprint.merge(memory.fingerprint(trackID: id),
                                                   levels: AdaptiveReferences.relative(snapshot.levels),
                                                   frames: snapshot.frames)
        memory.setFingerprint(merged, trackID: id)

        guard let key else { return }
        // Skipped tracks don't shape the references; each track counts once.
        let learn = merged.isComplete && !memory.isLearned(trackID: id)
        let result = references.correction(for: merged.levels, key: key, learn: learn)
        if references.hasReference(for: key), merged.isComplete {
            memory.setCorrection(result.correction, trackID: id, key: key)
        }
        if learn {
            references.save()
            memory.markLearned(trackID: id)
            updateLearnedSummary()
        }
    }

    private func restartAdaptiveForCurrentTrack() {
        guard enabled, let base = baseGains else { return }
        setBase(base, key: adaptiveKey, perTrack: adaptiveKey != "browser")
    }

    /// A new or barely-heard track is checked at 12 s and then every 30 s until it ends.
    /// The analyser keeps accumulating, so each check covers everything heard so far.
    /// Electronic tracks often open with beats and no bassline, so bass boosts wait until 1:15.
    private func scheduleCheckpoint(generation: Int, key: String, after delay: TimeInterval, trackStart: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self,
                  generation == self.adaptiveGeneration,
                  self.enabled, self.adaptiveEnabled,
                  let base = self.baseGains else { return }
            let elapsed = Date().timeIntervalSince(trackStart)
            guard elapsed < 20 * 60 else { return }          // long mixes: stop after 20 minutes
            let heard = Double(self.analyzer.snapshot().frames) / 6
            let wait = heard < 12 ? max(1,12-heard) : (heard < 75 ? min(30,max(1,75-heard)) : 30)
            self.scheduleCheckpoint(generation:generation,key:key,after:wait,trackStart:trackStart)
            guard heard >= 12 else { return }

            // Need ~7 s of actual (non-silent) audio before judging anything.
            let snapshot = self.analyzer.snapshot()
            guard snapshot.frames >= 40 else { return }

            // "Learning" is only claimed once real (non-silent) audio has been measured.
            if self.activity == .curveApplied { self.activity = .learning }
            let result = self.references.correction(for: snapshot.levels, key: key, learn: false)
            var target = result.correction
            var note = result.note
            let electronic: Set<String> = [EQCurve.house.rawValue, EQCurve.deepHouse.rawValue, EQCurve.bassMusic.rawValue]
            if electronic.contains(key), heard < 75, self.references.hasReference(for: key) {
                for band in 0..<3 { target[band] = min(0, target[band]) }
                note = AdaptiveReferences.describe(target)
            }

            // Only move the EQ when the estimate has really changed, and glide slowly mid-track.
            let biggestChange = zip(target, self.correction).map { abs($0 - $1) }.max() ?? 0
            let firstMove = self.correction == AdaptiveReferences.zeros
            if biggestChange >= 0.5 {
                self.applyCorrection(target, base: base, note: note, duration: firstMove ? 2.0 : 5.0, then: .learning)
            } else {
                self.adaptiveNote = note
            }
        }
    }

    private func applyCorrection(_ newCorrection: [Float], base: [Float], note: String, duration: Double,
                                 then finished: Activity) {
        correction = newCorrection
        adaptiveNote = note
        let target = zip(base, newCorrection).map { max(-12, min(12, $0 + $1)) }
        activity = finished == .remembered ? .matching : .fineTuning
        fade(to: target, duration: duration) { [weak self] in self?.activity = finished }
    }

    /// Non-Spotify audio has no track changes to hook into, so re-measure every 20 s
    /// and only move the EQ when the sound has clearly changed (≥1 dB in some band).
    private func continuousTick() {
        guard !independent else {return}
        guard enabled, adaptiveEnabled else { return }
        guard !trackPlaying, candidate == nil else { return }
        if adaptiveKey != "browser" || baseGains == nil {
            leaveTrack()
            return
        }

        let snapshot = analyzer.snapshot()
        guard snapshot.frames >= 60, let base = baseGains else { return }
        analyzer.reset()
        // Compare against your overall library; don't learn from browser audio (could be speech).
        let result = references.correction(for: snapshot.levels, key: AdaptiveReferences.globalKey, learn: false)
        let change = zip(result.correction, correction).map { abs($0 - $1) }.max() ?? 0
        if change < 1.0 { activity = .systemAudio }
        if change >= 1.0 {
            applyCorrection(result.correction, base: base, note: result.note, duration: 3.0, then: .systemAudio)
        } else if adaptiveNote == "Adaptive: listening…" {
            adaptiveNote = result.note
        }
    }

    private func updateLearnedSummary() {
        let legacy = defaults.bool(forKey:"sm_ignore_legacy") ? 0 : oldReferences.totalTracks
        let total = references.totalTracks
        guard total > 0 else {
            learnedSummary = legacy > 0 ? "Prior library: \(legacy) tracks · stereo learning starts after 5 new measurements." : "Nothing learned yet. It needs \(AdaptiveReferences.minTracks) tracks to start."
            return
        }
        let perCurve = EQCurve.allCases.compactMap { curve -> String? in
            let n = references.count(for: curve.rawValue)
            return n > 0 ? "\(curve.title) \(n)" : nil
        }
        learnedSummary = "Learned from \(total) tracks" + (perCurve.isEmpty ? "" : ": " + perCurve.joined(separator: ", "))
            + " · \(memory.count) tracks remembered"
    }

    func confirmReset(learning:Bool) {
        let alert = NSAlert()
        alert.messageText = learning ? "Reset adaptive learning?" : "Restore factory curves?"
        alert.informativeText = learning ? "Clears v14 corrections and ignores prior references. Stored fingerprints remain." : "Replaces all customised genre curves."
        alert.addButton(withTitle:"Cancel")
        alert.addButton(withTitle:"Reset")
        if alert.runModal() == .alertSecondButtonReturn {
            if learning { resetLearning() } else { resetCurves() }
        }
    }

    func resetLearning() {
        finishMeasuring()
        defaults.set(true,forKey:"sm_ignore_legacy")
        references.reset()
        memory.clearLearning()
        updateLearnedSummary()
        restartAdaptiveForCurrentTrack()
    }

    /// Your normal curve = the profile saved for the current output (e.g. LG ULTRAFINE).
    func gains(for curve: EQCurve) -> [Float] {
        let stored = curves[curve.rawValue] ?? curve.defaultGains
        return EQModel.valid(stored) ? stored : curve.defaultGains
    }

    /// Glides the sliders to the new curve over ~1.2s so there's no click or jump.
    private func fade(to target: [Float], duration: Double = 1.2, completion: (() -> Void)? = nil) {
        fadeTimer?.invalidate()
        let start = eqModel.bands
        if temporarilyAdjusted {
            temporarilyAdjusted = false
            let moves = zip(start, target).contains { abs($0 - $1) >= 0.05 }
            if enabled, moves { showAdjustmentCleared() }
        }
        guard start.count == target.count else {
            eqModel.applyAutomatic(target)
            completion?()
            return
        }
        if zip(start, target).allSatisfy({ abs($0 - $1) < 0.01 }) {
            completion?()
            return
        }

        let steps = max(24,Int(duration*30))
        var step = 0
        let timer = Timer(timeInterval: duration / Double(steps), repeats: true) { [weak self] timer in
            step += 1
            let t = min(1,Float(step) / Float(steps))
            let fraction = t*t*(3-2*t)
            let bands = zip(start, target).map { $0 + ($1 - $0) * fraction }
            self?.eqModel.applyAutomatic(bands)
            if step >= steps {
                timer.invalidate()
                completion?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    // MARK: - Editing

    /// The user moved a band, or picked a preset: stop any glide so it doesn't pull against them.
    /// As before, the next track (or a later adaptive change) takes over again.
    func userDidAdjust() {
        fadeTimer?.invalidate()
        guard enabled else { return }
        temporarilyAdjusted = true
        adjustmentCleared = false
    }

    private func showAdjustmentCleared() {
        adjustmentCleared = true
        clearedGeneration += 1
        let generation = clearedGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, generation == self.clearedGeneration else { return }
            self.adjustmentCleared = false
        }
    }

    private func setArtwork(_ url: URL?, trackID: String) {
        guard let url, url.scheme == "https", track?.id == trackID else { return }
        if track?.artworkURL == nil {
            track?.artworkURL = url
            coverStatus = "Address found"
        } else if track?.artworkURL != url { track?.alternateURL = url }
    }

    private func playlistKey(_ name:String) -> String {
        let ids = playlistIDToName.filter { $0.value == name }.keys
        return ids.count == 1 ? "id:" + ids.first! : name.lowercased()
    }
    func rule(forPlaylist name: String) -> String {
        mapping[playlistKey(name)] ?? mapping[name.lowercased()] ?? PlaylistRule.byGenre
    }

    func setRule(_ rule: String, forPlaylist name: String) {
        mapping[playlistKey(name)] = rule
        Self.saveJSON(mapping, key: Keys.mapping)
        refreshNow()
    }

    func ruleBinding(for name: String) -> Binding<String> {
        Binding(
            get: { self.rule(forPlaylist: name) },
            set: { self.setRule($0, forPlaylist: name) }
        )
    }

    func fallbackBinding(for name: String) -> Binding<String> {
        Binding(
            get: { self.fallbacks[self.playlistKey(name)] ?? self.fallbacks[name.lowercased()] ?? PlaylistRule.ignore },
            set: { value in
                if value == PlaylistRule.ignore {
                    self.fallbacks[self.playlistKey(name)] = PlaylistRule.ignore
                } else {
                    self.fallbacks[self.playlistKey(name)] = value
                }
                Self.saveJSON(self.fallbacks, key: Keys.fallbacks)
                self.refreshNow()
            }
        )
    }

    func loadCurveIntoSliders() {
        fadeTimer?.invalidate()
        // Editing a curve: stop any pending per-track correction so it doesn't land mid-edit.
        adaptiveGeneration += 1
        correction = AdaptiveReferences.zeros
        adaptiveNote = "Editing \(editingCurve.title)"
        userDidAdjust()
        eqModel.applyAutomatic(gains(for: editingCurve))
    }

    func saveSlidersToCurve() {
        // Save the curve itself, without any per-track correction on top.
        curves[editingCurve.rawValue] = zip(eqModel.bands, correction).map { $0 - $1 }
        Self.saveJSON(curves, key: Keys.curves)
        if activeCurve == editingCurve { status = "\(editingCurve.title) — saved" }
    }

    func resetCurves() {
        curves = Dictionary(uniqueKeysWithValues: EQCurve.allCases.map { ($0.rawValue, $0.defaultGains) })
        Self.saveJSON(curves, key: Keys.curves)
    }

    // MARK: - Persistence helpers

    private static func loadJSON<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func saveJSON<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

