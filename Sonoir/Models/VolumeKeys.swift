import AppKit
import ApplicationServices

enum VolumeCommand: Equatable {
    case up, down, mute
    static func decode(_ data:Int) -> VolumeCommand? {
        switch (data >> 16) & 65535 {
        case 0: return .up
        case 1: return .down
        case 7: return .mute
        default: return nil
        }
    }
    static func pressed(_ data:Int) -> Bool {
        ((data >> 8) & 255) == 10 && !(decode(data) == .mute && data & 1 != 0)
    }
    func next(_ value:Float, fine:Bool) -> Float {
        let step:Float = fine ? 0.01 : 0.05
        let result = value + (self == .up ? step : -step)
        return min(1,max(0,(result*100).rounded()/100))
    }
}

extension EQModel {
    func toggleSoftwareMute() {
        guard let uid = currentDeviceUID else { return }
        let key = "mute_previous_volume_" + uid
        if volume > 0 {
            UserDefaults.standard.set(volume,forKey:key)
            volume = 0
        } else {
            let previous = UserDefaults.standard.float(forKey:key)
            volume = previous > 0 ? min(1,previous) : 0.25
        }
    }
}

// Main run loop only. Only system-defined media events are requested.
final class VolumeKeys {
    var onFailure:(()->Void)?
    private var generation=0
    weak var model: EQModel?
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var panel: NSPanel?
    private var hide: Timer?
    var active:Bool { port.map { CGEvent.tapIsEnabled(tap:$0) } ?? false }

    private var failure = "Volume keys waiting to start"
    private var received = false
    var status: String {
        if !active { return port == nil ? failure : "Volume listener disabled by macOS" }
        return received ? "Volume keys active — key received" : "Volume keys active — waiting for a key"
    }

    func stop() {
        generation &+= 1
        received = false
        failure = "Volume keys waiting to start"
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes) }
        if let port { CFMachPortInvalidate(port) }
        source = nil
        port = nil
        hide?.invalidate()
        panel?.orderOut(nil)
    }
    deinit { stop() }

    func start() {
        guard !active else { return }
        stop()
        // Let Core Graphics check the requested media-only mask directly.
        for location in [CGEventTapLocation.cgSessionEventTap, .cgAnnotatedSessionEventTap] {
            if install(at: location) { return }
        }
        failure = AXIsProcessTrusted() ? "macOS refused both volume listeners" : "Listener unavailable — permission needed"
    }

    private func install(at location: CGEventTapLocation) -> Bool {
        guard let tap = CGEvent.tapCreate(tap:location,
            place:.headInsertEventTap, options:.defaultTap,
            eventsOfInterest:CGEventMask(1) << NSEvent.EventType.systemDefined.rawValue,
            callback:{ _,type,event,ref in
                let pass = Unmanaged.passUnretained(event)
                guard let ref else { return pass }
                let owner = Unmanaged<VolumeKeys>.fromOpaque(ref).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    let token=owner.generation
                    DispatchQueue.main.async { [weak owner] in
                        guard let owner,owner.generation==token else {return}
                        owner.onFailure?()
                    }
                    return pass
                }
                guard let e = NSEvent(cgEvent:event), e.type == .systemDefined, e.subtype.rawValue == 8,
                      let command = VolumeCommand.decode(e.data1), let model = owner.model else { return pass }
                if VolumeCommand.pressed(e.data1) {
                    let token=owner.generation
                    let fine=e.modifierFlags.contains(.shift)
                    DispatchQueue.main.async { [weak owner] in
                    guard let owner,owner.generation==token else {return}
                    owner.received = true
                    if command == .mute { model.toggleSoftwareMute() }
                    else { model.volume = command.next(model.volume,fine:fine) }
                    owner.show(model.volume)
                    }
                }
                return nil
            }, userInfo:Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let runSource = CFMachPortCreateRunLoopSource(nil,tap,0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        port = tap
        source = runSource
        CFRunLoopAddSource(CFRunLoopGetMain(),runSource,.commonModes)
        CGEvent.tapEnable(tap:tap,enable:true)
        if active { return true }
        stop()
        return false
    }

    private func show(_ value:Float) {
        guard let screen = NSScreen.main else { return }
        let window = panel ?? NSPanel(contentRect:NSRect(x:0,y:0,width:200,height:46),
            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        if panel == nil {
            panel = window
            window.level = .statusBar
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
            window.isOpaque = false
            window.backgroundColor = .clear
            let label = NSTextField(labelWithString:"")
            label.frame = NSRect(x:0,y:0,width:200,height:46)
            label.wantsLayer = true
            label.layer?.cornerRadius = 15
            label.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
            label.font = .monospacedDigitSystemFont(ofSize:14,weight:.medium)
            label.textColor = .white
            label.alignment = .center
            window.contentView = label
        }
        let percent = Int((value*100).rounded())
        (window.contentView as? NSTextField)?.stringValue = "\nSonoir   " + (percent == 0 ? "Muted" : "\(percent)%")
        window.setFrameOrigin(NSPoint(x:screen.visibleFrame.midX-100,y:screen.visibleFrame.minY+76))
        window.orderFrontRegardless()
        hide?.invalidate()
        let timer = Timer(timeInterval:1.1,repeats:false) { [weak window] _ in window?.orderOut(nil) }
        RunLoop.main.add(timer,forMode:.common)
        hide = timer
    }
}
