import SwiftUI
final class Page:ObservableObject {
    @Published var name:String
    init(_ name:String){self.name=name}
}
struct Preferences:View {
    @ObservedObject var selection:Page
    @EnvironmentObject var e:AudioEngine
    @EnvironmentObject var m:EQModel
    @EnvironmentObject var r:GenreRouter
    @EnvironmentObject var login:LaunchAtLogin
    var body:some View {
        HStack(spacing:0){
            VStack(alignment:.leading,spacing:5){
                ForEach(["General","Audio","Intelligence","Personalisation","Accounts","Storage","Diagnostics"],id:\.self){ page in
                    Button {selection.name=page} label:{
                        Text(page).frame(maxWidth:.infinity,alignment:.leading).padding(8)
                            .background(selection.name==page ? Color.accentColor.opacity(0.23):Color.clear,in:RoundedRectangle(cornerRadius:7))
                    }.buttonStyle(.plain)
                }
                Spacer()
                Text("Sonoir 16.4.1 beta").foregroundStyle(.secondary).font(.caption)
            }.padding(14).frame(width:175).background(.bar)
            Divider()
            VStack(alignment:.leading,spacing:16) {
                Text(selection.name).font(.title2.bold())
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        pageBody
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(3)
                }
            }.padding(22)
        }.frame(width:680,height:540)
    }
    func feature(_ id:String,_ title:String)->some View{
        Toggle(title,isOn:Binding(get:{e.feature(id)},set:{_ in e.toggleFeature(id);e.objectWillChange.send()}))
    }
    @ViewBuilder var pageBody:some View {
        switch selection.name {
        case "Welcome":
            Text("1. Choose your speakers or headphones in Mac Sound settings. Pause playback and set a comfortable hardware volume before starting.")
            Text("2. Allow system audio capture when asked. On macOS before 14.4, install BlackHole 2ch first and allow audio input. If asked to restart, reopen the app.")
            Button(e.isRunning ? "Continue":"Start processing"){
                e.startDefault()
                if e.isRunning {UserDefaults.standard.set(true,forKey:"sm164_setup");selection.name="Audio"}
            }
            if let error=e.errorMessage {Text(error).foregroundStyle(.red)}
            Text("3. Play a new track in Apple Music. Balanced adjusts automatically. For artwork or missing details, enable Music access in Accounts. No API keys needed.")
            Text("Use the sliders icon in the menu bar to control playback. Pause before stopping EQ or quitting as volume may rise.")
        case "General":
            #if PUBLIC_RELEASE
            Button("Setup guide"){selection.name="Welcome"}
            #endif
            Button("Open Login Items"){login.settings()}
            Text("Updates are manual. Pause playback, quit and replace the same edition in Applications.")
            Toggle("Launch at login",isOn:$login.isEnabled)
            Text(login.status).foregroundStyle(.secondary)
            Text("Left-click the menu bar icon for playback controls. Right-click for quick actions and Quit.")
            Button("Show running app in Finder"){NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])}
        case "Audio":
            Text(e.outputDeviceName ?? "Select an output").font(.headline)
            #if PUBLIC_RELEASE
            Picker("Equipment",selection:Binding(get:{e.equipment},set:{e.equipment=$0})){
                ForEach(["Automatic","Built-in speakers","Headphones","External speakers","Unknown / display"],id:\.self){Text($0)}
            }.disabled(e.outputDeviceUID==nil)
            Text("Using "+e.detectedEquipment)
            #endif
            if m.hasDeviceProfile {
                Button("Delete output profile…",role:.destructive){
                    let a=NSAlert();a.messageText="Delete the saved profile for this output?"
                    a.addButton(withTitle:"Cancel");a.addButton(withTitle:"Delete")
                    if a.runModal() == .alertSecondButtonReturn {m.deleteCurrentDeviceProfile()}
                }
            } else {Button("Save output profile"){m.saveCurrentAsDeviceProfile()}.disabled(m.currentDeviceUID==nil)}
            Divider()
            if #available(macOS 14.4,*) {
                Toggle("Native capture",isOn:Binding(get:{e.native},set:{e.selectNative($0)})).disabled(e.isRunning)
                if e.isRunning { Text("Stop processing to change capture mode.").foregroundStyle(.secondary)}
            }
            if e.native && e.outputDeviceUID != nil {
                Toggle("Use volume keys for this output",isOn:Binding(get:{e.keysWanted},set:{_ in e.toggleKeys();e.objectWillChange.send()}))
            }
            feature("mr4","Edifier MR4 correction for this output").disabled(e.outputDeviceUID==nil)
        case "Intelligence":
            #if !PUBLIC_RELEASE
            Toggle("Learn recordings independently",isOn:Binding(get:{r.independent},set:{_ in r.switchMode()}))
            #endif
            feature("enhanced","Output enhancements with Auto EQ")
            Group {
                feature("match","Track level matching")
                feature("contour","Quiet listening compensation")
                feature("reserve","Predictive headroom")
            }.disabled(!e.feature("enhanced"))
            #if PUBLIC_RELEASE
            Toggle("Adapt to each track",isOn:$r.adaptiveEnabled)
            #else
            GenreSettingsView(learning:true)
            #endif
        case "Personalisation":
            Text("Depth and warmth").font(.headline)
            Toggle("Adapt bass and warmth to each recording",isOn:$r.signature)
            Text("Uses the recording’s own low-frequency energy and dynamics. Leaves absent bass alone. Requires Auto EQ, independent learning and track adaptation.")
            Text("Individual listening calibration is planned for v17.").foregroundStyle(.secondary)
        case "Accounts":
            Text("Apple Music").font(.headline)
            Toggle("Read Music details and artwork",isOn:$r.musicDetails)
            Text("Play a song in the Mac Music app. Allow Automation if prompted. Without permission, Sonoir relies on playback notifications.")
            Text(r.musicStatus)
            #if !PUBLIC_RELEASE
            GenreSettingsView()
            #else
            Text("No account required. Other apps receive system EQ. Spotify account integration is unavailable in this beta.")
            #endif
        case "Storage":
            let db=r.recordings.database
            Text(db.summary).font(.headline)
            Text(db.message)
            Text(db.total)
            Text("Older learning files stay available for rollback. No raw audio is saved.")
            Button("Back up database"){db.backup();selection.objectWillChange.send()}.disabled(!db.ready)
            Button("Show profiles and backups"){NSWorkspace.shared.open(db.root)}
        default:
            Text(e.isRunning ? "Processing · "+(e.outputDeviceName ?? ""):"Processing stopped").font(.headline)
            if let error=e.errorMessage {Text(error).foregroundStyle(.red)}
            if e.native && e.keysWanted {
                Text(e.volumeKeys.status)
                if !e.volumeKeys.active {Text("Privacy & Security → "+e.permissionLabel)}
                Button("Retry volume keys"){e.retryKeys()}.disabled(!e.isRunning)
            }
            Divider()
            Text("Recording").font(.headline)
            Text(r.status);Text(r.auditNote)
            Divider()
            Text("Engine and protection").font(.headline)
            if e.isRunning {ForEach(e.audioDiagnostics,id:\.self){Text($0).monospacedDigit()}}
            Divider()
            #if !PUBLIC_RELEASE
            Text(r.spotifyProblem ?? (r.isConnected ? "Spotify connected":"Spotify disconnected"))
            #endif
            Button("Save technical report…"){
                let panel=NSSavePanel()
                panel.nameFieldStringValue="Sonoir-report.txt"
                if panel.runModal() == .OK,let url=panel.url {
                    let rows=["Sonoir 16.4.1",ProcessInfo.processInfo.operatingSystemVersionString,e.native ? "Native":"Virtual input",e.isRunning ? "Active":"Stopped"]+e.audioDiagnostics
                    do {try rows.joined(separator:"\n").write(to:url,atomically:true,encoding:.utf8)}
                    catch {NSAlert(error:error).runModal()}
                }
            }
            Text(r.musicStatus)
            if r.track != nil {Text("Cover art · "+r.coverStatus)}
        }
    }
}
