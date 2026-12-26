import SwiftUI
import AVFoundation

final class PlayerPanel:NSPanel {
    override var canBecomeKey:Bool {true}
    override func cancelOperation(_ sender:Any?){orderOut(nil)}
}
struct PlayerViewport:View {
    let player:AnyView
    let size:CGSize
    let natural:CGSize
    var body:some View {
        Group {
            if size.height<natural.height || size.width<natural.width {
                ScrollView([.horizontal,.vertical]) {player}
            } else {player}
        }.frame(width:size.width,height:size.height,alignment:.top)
    }
}

@main
final class SonoirApp:NSObject, NSApplicationDelegate {
    static let shared=SonoirApp()
    static func main(){
        let app=NSApplication.shared
        app.delegate=shared
        app.setActivationPolicy(.accessory)
        app.run()
    }
    let engine=AudioEngine()
    let model=EQModel()
    lazy var router=GenreRouter(eqModel:model,analyzer:engine.analyzer)
    let login=LaunchAtLogin()
    let panel=PlayerPanel(contentRect:.zero,styleMask:[.borderless],backing:.buffered,defer:false)
    private var outside:Any?
    private var local:Any?
    private var anchor=NSRect.zero
    private lazy var player=AnyView(ContentView().environmentObject(engine).environmentObject(model).environmentObject(router).environmentObject(login).fixedSize())
    private lazy var host=NSHostingView(rootView:PlayerViewport(player:player,size:CGSize(width:434,height:620),natural:.zero))
    private lazy var natural=NSHostingView(rootView:player).fittingSize
    var settings:NSWindow?
    var item:NSStatusItem!
    func applicationDidFinishLaunching(_ notification:Notification){
        let engine=self.engine,model=self.model,router=self.router
        engine.attach(eqModel:model)
        router.resetMix = { [weak engine] in engine?.clearTrackPlan() }
        engine.trackPlan = { [weak router] in
            guard let router,router.independent else {return nil}
            return (router.recordingLevel,router.recordingPeak)
        }
        engine.matchingID = { [weak router] in router?.matchingID }
        engine.automatic = { [weak router] in router?.enabled == true }
        router.inputDevice = { [weak engine] in
            guard let engine, engine.isRunning else { return nil }
            return engine.sourceDevice
        }
        model.deviceChanged = { [weak router] in router?.outputChanged() }

        let bar=NSMenu()
        let appMenu=NSMenu()
        appMenu.addItem(withTitle:"Settings…",action:#selector(preferences),keyEquivalent:",").target=self
        appMenu.addItem(withTitle:"Quit Sonoir",action:#selector(quit),keyEquivalent:"q").target=self
        bar.addItem(withTitle:"Sonoir",action:nil,keyEquivalent:"").submenu=appMenu
        let edit=NSMenu(title:"Edit")
        for (name,key,action) in [("Cut","x","cut:"),("Copy","c","copy:"),("Paste","v","paste:"),("Select All","a","selectAll:")] {
            edit.addItem(withTitle:name,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        bar.addItem(withTitle:"Edit",action:nil,keyEquivalent:"").submenu=edit
        NSApp.mainMenu=bar
        item=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        guard let b=item.button else {return}
        b.image=NSImage(named:"SonoirMenu")
        b.image?.isTemplate=true
        b.setAccessibilityLabel("Sonoir")
        b.target=self; b.action=#selector(click)
        b.sendAction(on:[.leftMouseUp,.rightMouseUp])
        panel.level = .popUpMenu
        panel.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
        panel.isOpaque=false
        panel.backgroundColor = .clear
        panel.hasShadow=true
        panel.isReleasedWhenClosed=false
        let background=NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer=true
        background.layer?.cornerRadius=18
        background.layer?.masksToBounds=true
        panel.contentView=background
        host.sizingOptions=[]
        background.addSubview(host)
        let mask:NSEvent.EventTypeMask=[.leftMouseDown,.rightMouseDown,.otherMouseDown]
        outside=NSEvent.addGlobalMonitorForEvents(matching:mask){[weak self] _ in self?.dismissPlayer()}
        local=NSEvent.addLocalMonitorForEvents(matching:mask){[weak self] event in
            if let self,event.window !== self.item.button?.window,event.window !== self.panel,
                event.window?.parent !== self.panel,event.window?.sheetParent !== self.panel,
                event.window === self.settings {self.dismissPlayer()}
            return event
        }
        NotificationCenter.default.addObserver(self,selector:#selector(layoutChanged),name:NSApplication.didChangeScreenParametersNotification,object:nil)
        #if PUBLIC_RELEASE
        if !UserDefaults.standard.bool(forKey:"sm164_setup"){
            DispatchQueue.main.async { self.open("Welcome") }
        }
        #endif
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        engine.confirmRelease() ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification:Notification){router.shutdown();engine.shutdown()}
    @objc func click(){
        guard let b=item.button else {return}
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control)==true {
            dismissPlayer()
            let m=NSMenu()
            func add(_ title:String,_ action:Selector,_ key:String=""){
                m.addItem(withTitle:title,action:action,keyEquivalent:key).target=self
            }
            add("Open Sonoir",#selector(showPanel))
            add("Auto EQ",#selector(autoEQ));m.items.last?.state=router.enabled ? .on:.off
            if engine.isRunning && engine.outputDeviceNeedsVolumeControl {add(model.volume==0 ? "Unmute":"Mute",#selector(mute))}
            add(engine.isRunning ? "Stop processing":"Start processing",#selector(process))
            m.addItem(.separator());add("Settings…",#selector(preferences),",")
            add("Quit Sonoir",#selector(quit),"q")
            m.popUp(positioning:nil,at:NSPoint(x:0,y:b.bounds.minY),in:b)
        } else if panel.isVisible {dismissPlayer()} else {showPanel()}
    }
    func dismissPlayer(){if panel.attachedSheet==nil {panel.orderOut(nil)}}
    @objc func layoutChanged(){if panel.isVisible {showPanel()}}
    @objc func showPanel(){
        guard let b=item.button,let window=b.window else {return}
        anchor=window.convertToScreen(b.convert(b.bounds,to:nil))
        let screens=NSScreen.screens
        let cursor=NSEvent.mouseLocation
        let underMouse=screens.first{$0.frame.contains(cursor)}
        guard let screen=underMouse ?? window.screen ?? NSScreen.main else {return}
        if !screen.frame.intersects(anchor) {
            anchor=NSRect(x:cursor.x,y:screen.frame.maxY,width:1,height:1)
        }
        let measured=CGSize(width:434,height:max(1,ceil(natural.height)))
        let frame=PanelPlacement.frame(anchor:anchor,visible:screen.visibleFrame,size:measured)
        host.rootView=PlayerViewport(player:player,size:frame.size,natural:measured)
        panel.setFrame(frame,display:false)
        host.frame=NSRect(origin:.zero,size:frame.size)
        NSApp.activate(ignoringOtherApps:true)
        panel.makeKeyAndOrderFront(nil)
    }
    @objc func autoEQ(){router.enabled.toggle()}
    @objc func mute(){model.toggleSoftwareMute()}
    @objc func quit(){NSApp.terminate(nil)}
    @objc func process(){if engine.isRunning {if engine.confirmRelease(){engine.stop()}} else {engine.start()}}
    @objc func preferences(){open("General")}
    func open(_ page:String){
        dismissPlayer()
        let w=settings ?? NSWindow(contentRect:NSRect(x:0,y:0,width:680,height:540),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false
        w.title="Sonoir Settings"
        w.contentView=NSHostingView(rootView:Preferences(selection:Page(page)).environmentObject(engine).environmentObject(router).environmentObject(model).environmentObject(login))
        if settings==nil {w.center()}
        settings=w;NSApp.activate(ignoringOtherApps:true);w.makeKeyAndOrderFront(nil)
    }
}
