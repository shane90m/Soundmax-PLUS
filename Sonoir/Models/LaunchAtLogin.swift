import AppKit
import ServiceManagement

// Read macOS status after each operation. A failed request never triggers its inverse.
final class LaunchAtLogin: NSObject, ObservableObject {
    @Published private(set) var registered=false
    @Published private(set) var status=""
    var isEnabled:Bool {
        get {registered}
        set {
            guard newValue != registered else {return}
            if newValue && !installed {
                status="Move this app to Applications and open it there first."
                return
            }
            do {
                if newValue {try SMAppService.mainApp.register()}
                else {try SMAppService.mainApp.unregister()}
                refresh()
            } catch {
                refresh()
                status="Login setting unchanged. "+error.localizedDescription
            }
        }
    }
    private var installed:Bool {
        let path=Bundle.main.bundleURL.resolvingSymlinksInPath().path
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory()+"/Applications/")
    }
    override init(){
        super.init()
        refresh()
        NotificationCenter.default.addObserver(self,selector:#selector(refresh),name:NSApplication.didBecomeActiveNotification,object:nil)
    }
    @objc func refresh(){
        let state=SMAppService.mainApp.status
        registered=state == .enabled || state == .requiresApproval
        switch state {
        case .enabled: status="Enabled"
        case .requiresApproval: status="Waiting for approval in Login Items"
        case .notRegistered: status=installed ? "Off":"Install in Applications to launch at login"
        default: status="Unavailable. Check Login Items."
        }
    }
    func settings(){SMAppService.openSystemSettingsLoginItems()}
}
