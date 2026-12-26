import CoreAudio
import Foundation

@available(macOS 14.4, *)
final class NativeCapture {
    private var tap: AudioObjectID = 0
    private(set) var device: AudioDeviceID = 0
    func open() throws -> AudioDeviceID {
        func check(_ status: OSStatus, _ message:String) throws {
            if status != noErr {
                throw NSError(domain:NSOSStatusErrorDomain,code:Int(status),
                    userInfo:[NSLocalizedDescriptionKey:"Native capture — \(message) (\(status))"])
            }
        }
        var address = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var pid = getpid(), own: UInt32 = 0, size: UInt32 = 4
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&address,4,&pid,&size,&own),"process lookup")
        guard own != 0 else { throw NSError(domain:"Sonoir",code:-1,userInfo:[NSLocalizedDescriptionKey:"Cannot exclude Sonoir from capture"]) }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses:[own])
        description.name = "Sonoir system audio"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(description,&tap),"check system audio recording permission")
        let spec: [String:Any] = [
            kAudioAggregateDeviceNameKey:"Sonoir private tap",
            kAudioAggregateDeviceUIDKey:UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey:true,
            kAudioAggregateDeviceTapAutoStartKey:true,
            kAudioAggregateDeviceTapListKey:[[kAudioSubTapUIDKey:description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey:true]]]
        try check(AudioHardwareCreateAggregateDevice(spec as CFDictionary,&device),"aggregate creation")
        return device
    }
    deinit {
        if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
    }
}
