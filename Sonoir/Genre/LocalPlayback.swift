import AppKit
import CoreAudio

// A Web API response identifies an account, not the process feeding BlackHole.
enum LocalPlayback {
    static func permitsTrack(localID: String?, remoteID: String?, audioRunning: Bool, musicPlaying: Bool) -> Bool {
        guard let localID, !localID.isEmpty, audioRunning, !musicPlaying else { return false }
        return remoteID == nil || remoteID == localID
    }

    static func output(on device: AudioDeviceID?, music: Bool) -> Bool {
        guard let device else { return false }
        guard #available(macOS 14.2, *) else {
            return !NSRunningApplication.runningApplications(withBundleIdentifier:music ? "com.apple.Music" : "com.spotify.client").isEmpty
        }
        let processes = ids(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        var found = false
        for process in processes {
            var address = AudioObjectPropertyAddress(mSelector:kAudioProcessPropertyIsRunningOutput,
                mScope:kAudioObjectPropertyScopeGlobal, mElement:kAudioObjectPropertyElementMain)
            var running: UInt32 = 0, size: UInt32 = 4
            guard AudioObjectGetPropertyData(process,&address,0,nil,&size,&running) == noErr, running != 0,
                  let bundle = DeviceInfo.stringProperty(process,kAudioProcessPropertyBundleID)?.lowercased(),
                  ids(process,kAudioProcessPropertyDevices,kAudioObjectPropertyScopeOutput).contains(device)
            else { continue }
            if bundle == "com.apple.music" { if !music { return false }; found = true }
            if bundle == "com.spotify.client" || bundle.hasPrefix("com.spotify.client.") { if music { return false }; found = true }
        }
        return found
    }

    private static func ids(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = AudioObjectPropertyAddress(mSelector:selector,mScope:scope,mElement:kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object,&a,0,nil,&size) == noErr, size > 0, size % 4 == 0 else { return [] }
        var result = [AudioObjectID](repeating:0,count:Int(size/4))
        guard AudioObjectGetPropertyData(object,&a,0,nil,&size,&result) == noErr else { return [] }
        return Array(result.prefix(Int(size/4)))
    }
}
