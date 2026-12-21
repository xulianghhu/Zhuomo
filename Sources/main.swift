import SwiftUI

@MainActor final class DeskApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let studio = Studio()
    var window: NSWindow!
    private var pending: URL?
    private var closing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        func group(_ title:String) -> NSMenu {
            let child = NSMenu(title:title)
            let item = NSMenuItem()
            menu.addItem(item); item.submenu = child
            return child
        }
        let app = group("着墨")
        app.addItem(withTitle:"关于着墨",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        app.addItem(withTitle:"使用说明",action:#selector(help),keyEquivalent:"?").target = self
        app.addItem(.separator())
        app.addItem(withTitle:"隐藏着墨",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"退出着墨",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file = group("文件")
        file.addItem(withTitle:"打开图片或漫画…",action:#selector(pick),keyEquivalent:"o").target = self
        file.addItem(withTitle:"选择彩图成书…",action:#selector(collect),keyEquivalent:"").target = self
        file.addItem(withTitle:"导出 PNG…",action:#selector(save),keyEquivalent:"s").target = self
        file.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit = group("编辑")
        edit.addItem(withTitle:"剪切",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
        edit.addItem(withTitle:"拷贝",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"粘贴",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"全选",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        NSApp.mainMenu = menu
        let height = min(840,(NSScreen.main?.visibleFrame.height ?? 820)-55)
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:1120,height:height),
                          styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "着墨 · 漫画上色台"
        window.appearance = NSAppearance(named:.aqua)
        window.contentView = NSHostingView(rootView:StudioWindow(model:studio))
        window.contentMinSize = NSSize(width:945,height:670)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        if let pending { studio.open(pending); self.pending = nil }
        #if UI_TEST
        exercise(self)
        #endif
    }
    @objc func pick() { if !studio.busy && !studio.enlarged { studio.choose() } }
    @objc func collect() { if !studio.busy && window.attachedSheet == nil { studio.makeBook(selectFiles:true) } }
    @objc func save() { if !studio.busy && studio.draft == nil && studio.result != nil { studio.save(.finished) } }
    @objc func help() {
        if let url = Bundle.main.url(forResource:"使用说明",withExtension:"txt") { NSWorkspace.shared.open(url) }
    }
    func application(_ application:NSApplication, open urls:[URL]) {
        guard let url = urls.first else { return }
        if window == nil { pending = url }
        else if !studio.busy && !studio.enlarged { studio.open(url) }
        else { studio.error = "请等待处理结束或关闭放大预览后再打开文件。" }
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        if studio.busy { studio.error = "当前操作尚未完成，请稍后退出。"; return false }
        if studio.dirty && !studio.confirm("关闭着墨？","尚有未保存的彩稿，请先另存。","关闭") { return false }
        closing = true
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification:Notification) { studio.clearCollection() }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        closing || windowShouldClose(window) ? .terminateNow : .terminateCancel
    }
}

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { DeskApp() }
application.setActivationPolicy(.regular)
application.delegate = delegate
application.run()
