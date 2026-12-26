import SwiftUI
import Combine

class EQModel: ObservableObject {
    @Published var bands: [Float] = Array(repeating: 0, count: 10) {
        didSet {
            guard ready, !pauseSaving, !isLoadingProfile, !automatic, Self.valid(bands) else { return }
            baseline = bands
            saveSettings()
            autoSaveToDeviceProfile()
        }
    }
    @Published var isEnabled: Bool = true {
        didSet {
            guard ready, !isLoadingProfile else { return }
            UserDefaults.standard.set(isEnabled, forKey:"eq_enabled")
            autoSaveToDeviceProfile()
        }
    }
    @Published var volume: Float = 1.0 {
        didSet {
            guard ready, !isLoadingProfile, let uid = currentDeviceUID else { return }
            UserDefaults.standard.set(volume, forKey: "sm_volume_" + uid)
            autoSaveToDeviceProfile()
        }
    }
    private(set) var baseline = [Float](repeating:0, count:10)
    private var ready = false
    private var automatic = false
    var deviceChanged: (() -> Void)?
    static func valid(_ values: [Float]) -> Bool {
        values.count == 10 && values.allSatisfy { $0.isFinite && abs($0) <= 12 }
    }
    @Published var selectedBuiltInPreset: BuiltInPreset? = .flat
    @Published var selectedCustomPreset: CustomPreset? = nil

    // Current device profile tracking
    @Published var currentDeviceUID: String?
    @Published var currentDeviceName: String?
    @Published var hasDeviceProfile: Bool = false
    @Published var autoSaveEnabled: Bool = true

    static let frequencyLabels = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]

    private let profileManager = DeviceProfileManager.shared
    private var isLoadingProfile = false
    /// True while Auto EQ is on: slider changes are temporary and don't touch your normal curve.
    var pauseSaving = false

    /// Used by Auto EQ: moves the sliders without saving them as your normal curve.
    func applyAutomatic(_ newBands: [Float]) {
        guard Self.valid(newBands) else { return }
        automatic = true
        bands = newBands
        automatic = false
    }

    init() {
        loadSettings()
        baseline = bands
        ready = true
    }

    // MARK: - Device Profile Management

    func onDeviceChanged(deviceUID: String, deviceName: String) {
        isLoadingProfile = true
        currentDeviceUID = deviceUID
        currentDeviceName = deviceName
        if let profile = profileManager.profile(for: deviceUID), Self.valid(profile.eqBands.map(Float.init)) {
            bands = profile.eqBands.map(Float.init)
            volume = min(1,max(0,profile.volume))
            isEnabled = profile.isEQEnabled
            hasDeviceProfile = true
        } else {
            bands = AdaptiveReferences.zeros
            loadSettings()
            volume = (UserDefaults.standard.object(forKey:"sm_volume_" + deviceUID) as? Float) ?? 1
            hasDeviceProfile = false
        }
        clearPresetSelection()
        baseline = bands
        isLoadingProfile = false
        deviceChanged?()
    }

    func saveCurrentAsDeviceProfile() {
        guard let uid = currentDeviceUID, let name = currentDeviceName else { return }

        let bandsAsDouble = baseline.map(Double.init)
        profileManager.saveCurrentSettings(
            for: uid,
            deviceName: name,
            eqBands: bandsAsDouble,
            volume: volume,
            isEQEnabled: isEnabled
        )
        hasDeviceProfile = true
    }

    func deleteCurrentDeviceProfile() {
        guard let uid = currentDeviceUID else { return }
        profileManager.deleteProfile(for: uid)
        hasDeviceProfile = false
    }

    private func autoSaveToDeviceProfile() {
        guard autoSaveEnabled,
              !isLoadingProfile,
              hasDeviceProfile,
              let uid = currentDeviceUID,
              let name = currentDeviceName else { return }

        let bandsAsDouble = baseline.map(Double.init)
        profileManager.saveCurrentSettings(
            for: uid,
            deviceName: name,
            eqBands: bandsAsDouble,
            volume: volume,
            isEQEnabled: isEnabled
        )
    }

    func applyBuiltInPreset(_ preset: BuiltInPreset) {
        selectedBuiltInPreset = preset
        selectedCustomPreset = nil
        bands = preset.values
    }

    func applyCustomPreset(_ preset: CustomPreset) {
        guard Self.valid(preset.values) else { return }
        selectedCustomPreset = preset
        selectedBuiltInPreset = nil
        bands = preset.values
    }

    func reset() {
        applyBuiltInPreset(.flat)
    }

    func clearPresetSelection() {
        selectedBuiltInPreset = nil
        selectedCustomPreset = nil
    }

    private func saveSettings() {
        guard !pauseSaving else { return }
        UserDefaults.standard.set(bands, forKey: "eq_bands")
        UserDefaults.standard.set(isEnabled, forKey: "eq_enabled")
        if let preset = selectedBuiltInPreset {
            UserDefaults.standard.set(preset.rawValue, forKey: "eq_builtin_preset")
            UserDefaults.standard.removeObject(forKey: "eq_custom_preset_id")
        } else if let preset = selectedCustomPreset {
            UserDefaults.standard.set(preset.id.uuidString, forKey: "eq_custom_preset_id")
            UserDefaults.standard.removeObject(forKey: "eq_builtin_preset")
        }
    }

    private func loadSettings() {
        if let savedBands = UserDefaults.standard.array(forKey: "eq_bands") as? [Float], Self.valid(savedBands) {
            bands = savedBands
        }
        isEnabled = UserDefaults.standard.object(forKey: "eq_enabled") as? Bool ?? true

        if let presetName = UserDefaults.standard.string(forKey: "eq_builtin_preset"),
           let preset = BuiltInPreset(rawValue: presetName) {
            selectedBuiltInPreset = preset
        }
    }
}

