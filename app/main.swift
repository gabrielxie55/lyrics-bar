import AppKit
import WebKit
import Vision
// 桌面歌词条：读 Spotify、苹果音乐、网易云、QQ 音乐这些正在放的歌 → 去歌词库取带时间的歌词 → 画面交给 lyrics.html
let D = UserDefaults.standard
struct Song: Equatable { var id = "", name = "", artist = "", album = ""; var length = 0.0 }
final class Handle: NSView {            // 「挪位置」时盖在上面，负责拖动和拉大小
    override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }
    override func draw(_ r: NSRect) {
        NSColor.black.withAlphaComponent(0.28).setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 3), xRadius: 18, yRadius: 18).fill()
        let b = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 3), xRadius: 18, yRadius: 18); b.setLineDash([9, 7], count: 2, phase: 0); b.lineWidth = 2; NSColor.white.withAlphaComponent(0.9).setStroke(); b.stroke()
        let s = "拉边角改大小，按住也能拖，好了去右上角 ♪ 里点「改好了」" as NSString
        s.draw(at: NSPoint(x: 22, y: bounds.height - 34), withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white])
    }
}
final class Grip: NSView {              // 盖在头像上的透明小把手：按住就能拖，右键出菜单；头像不放的时候盖在 ♪ 上，点一下也出菜单
    var tap = false
    var from = NSPoint.zero, at = NSPoint.zero; var moved: () -> Void = {}; var pop: () -> NSMenu? = { nil }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func draw(_ r: NSRect) { NSColor.white.withAlphaComponent(0.012).setFill(); bounds.fill() }   // 全透明的窗口收不到鼠标，留一点点
    override func mouseDown(with e: NSEvent) { from = NSEvent.mouseLocation; at = window!.parent!.frame.origin; NSCursor.closedHand.push() }
    override func mouseDragged(with e: NSEvent) {   // 铺满整屏时只上下走，左右贴齐屏幕；拖到另一块屏幕就换过去
        let p = NSEvent.mouseLocation, w = window!.parent!; var x = at.x + p.x - from.x
        if let s = NSScreen.screens.first(where: { $0.frame.contains(p) })?.frame, w.frame.width > s.width * 0.95 { x = s.minX }
        w.setFrameOrigin(NSPoint(x: x, y: at.y + p.y - from.y))
    }
    override func mouseUp(with e: NSEvent) {
        NSCursor.pop(); let p = NSEvent.mouseLocation, still = hypot(p.x - from.x, p.y - from.y) < 4
        if tap, still { window!.parent?.setFrameOrigin(at); pop()?.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self) } else { moved() }
    }
    override func menu(for e: NSEvent) -> NSMenu? { pop() }
}
@MainActor final class Later<T> { var value: T, done = false; init(_ v: T, _ f: @escaping @MainActor () async -> T) { value = v; Task { value = await f(); done = true } } }     // 先放着跑，到了再用
@MainActor final class App: NSObject, NSApplicationDelegate, WKNavigationDelegate, NSMenuDelegate {
    let test = CommandLine.arguments.firstIndex(of: "--selftest").map { CommandLine.arguments[$0 + 1] }
    let pod = HomePod()
    var loading: Task<Void, Never>?
    func applicationWillTerminate(_ notification: Notification) {
        loading?.cancel()
        pod.stop()
    }
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
    let web = WKWebView(frame: .zero), handle = Handle(), grip = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false), item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var fonts: [String] = [], song = Song(), playing = false, busy = false, shots = 0, ready = false, cover: [String: String] = [:], look = "", demo = false, art0: String?, fails: [String: Int] = [:], status = "还没在放歌"
    // 用户自己的 AI：连的哪家、正在问哪几张、上次问是什么时候；halt 是钥匙或模型有问题，等用户改
    var link: Link?, setup: Setup?, asking: Set<String> = [], tried: [String: Date] = [:], halt = false, aiSay = "", faces: [[String]] = [], drawn: [String] = [], genre: [String] = []
    var font: String { get { D.string(forKey: "font") ?? "娅娅新专辑" } set { D.set(newValue, forKey: "font") } }
    // 五张中文专辑的背景横幅：auto 只有黄专带，on 都带，off 都不带
    var banner: String { get { D.string(forKey: "banner") ?? "auto" } set { D.set(newValue, forKey: "banner") } }
    var layout: String { get { D.string(forKey: "layout") ?? "left" } set { D.set(newValue, forKey: "layout") } }
    var auto: Bool { get { D.object(forKey: "auto") as? Bool ?? true } set { D.set(newValue, forKey: "auto") } }   // 样子跟着专辑走
    let other = Other(); lazy var mate = Mate(self); var scripted = true
    var owned: Bool { auto && look != "跟着封面" && look != "AI 配的" }     // 这张专辑软件里单独做过
    let log = CommandLine.arguments.firstIndex(of: "--log").map { CommandLine.arguments[$0 + 1] }
    func note(_ s: String) { guard let log else { return }; let h = FileHandle(forWritingAtPath: log) ?? { FileManager.default.createFile(atPath: log, contents: nil); return FileHandle(forWritingAtPath: log)! }(); h.seekToEndOfFile(); h.write((s + "\n").data(using: .utf8)!); try? h.close() }
    // 整条一起变淡，不是每张纸各自变淡，叠在一起的地方不会花
    var alpha: Double { get { D.object(forKey: "alpha") as? Double ?? 0.9 } set { D.set(newValue, forKey: "alpha") } }
    var size: Double { get { D.object(forKey: "size") as? Double ?? 1 } set { D.set(newValue, forKey: "size") } }

    func barH(_ w: CGFloat) -> CGFloat { min(320, w * (layout == "top" ? 0.2 : 0.16)) }
    func applicationDidFinishLaunching(_ n: Notification) {
        // 横着铺满一条，压矮，默认贴在桌面最上面；旧版拖过位置的，上沿留在原来那么高
        let s = NSScreen.main!.visibleFrame, h = barH(s.width), old = D.string(forKey: "frame").map(NSRectFromString)
        let top = old.map { min($0.maxY, s.maxY) } ?? s.maxY - 2, def = NSRect(x: s.minX, y: max(s.minY, top - h), width: s.width, height: h)
        var f = D.string(forKey: "bar").map(NSRectFromString) ?? def; if !D.bool(forKey: "tall"), f.height < h { f.origin.y -= h - f.height; f.size.height = h; D.set(NSStringFromRect(f), forKey: "bar") }; D.set(true, forKey: "tall")   // 5.5 版起字放大，老窗口加高一次，上沿不动
        panel.setFrame(NSScreen.screens.contains { $0.frame.intersects(f) } ? f : def, display: false)
        panel.level = .floating; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false; panel.isMovableByWindowBackground = false; panel.minSize = NSSize(width: 320, height: 110)
        panel.alphaValue = test != nil ? 0.02 : alpha
        let box = NSView(frame: NSRect(origin: .zero, size: panel.frame.size)); panel.contentView = box
        for v in [web, handle] as [NSView] { v.frame = box.bounds; v.autoresizingMask = [.width, .height]; box.addSubview(v) }
        handle.isHidden = true; web.setValue(false, forKey: "drawsBackground"); web.navigationDelegate = self
        let u = Bundle.main.url(forResource: "lyrics", withExtension: "html")!; web.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent())
        if layout == "none", !D.bool(forKey: "toldKnob") { tell = Date() + 12; D.set(true, forKey: "toldKnob") }     // 以前就关掉头像的，更新后第一次打开也说一声
        item.button?.title = "♪"; let m = NSMenu(); m.delegate = self; item.menu = m; panel.orderFrontRegardless()
        let g = Grip(); grip.contentView = g; grip.isOpaque = false; grip.backgroundColor = .clear; grip.hasShadow = false; grip.level = .floating; grip.hidesOnDeactivate = false; grip.collectionBehavior = panel.collectionBehavior
        g.moved = { [unowned self] in D.set(NSStringFromRect(panel.frame), forKey: "bar") }; g.pop = { [unowned self] in item.menu }
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { _ in Task { @MainActor in await self.placeGrip() } }
        let mm = NSMenu(), ei = NSMenuItem(), em = NSMenu(title: "编辑"); mm.addItem(NSMenuItem()); for (t, a, k) in [("剪切", "cut:", "x"), ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] { em.addItem(withTitle: t, action: Selector((a)), keyEquivalent: k) }; ei.submenu = em; mm.addItem(ei); NSApp.mainMenu = mm   // 没有这个，贴钥匙时 ⌘V 没反应
        NSFontManager.shared.target = self; NSFontManager.shared.action = #selector(pickFont(_:))
    }
    @discardableResult func js(_ f: String, _ a: Any...) async -> Any? { try? await web.callAsyncJavaScript("return await api.\(f)(...a)", arguments: ["a": a], contentWorld: .page) }
    // 网页里默认用不了用户自己装的字体，读出来送进去；系统自带的不用送
    var shipped: Set<String> = []
    @discardableResult func ship(_ family: String) async -> Bool {
        guard !family.isEmpty else { return false }; if shipped.contains(family) { return true }
        let q = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        for d in (CTFontDescriptorCreateMatchingFontDescriptors(q, NSSet(object: kCTFontFamilyNameAttribute)) as? [CTFontDescriptor]) ?? [] {
            guard let u = CTFontDescriptorCopyAttribute(d, kCTFontURLAttribute) as? URL, !u.path.hasPrefix("/System/"), let b = try? Data(contentsOf: u), b.count < 30_000_000 else { continue }
            let ok = await js("addFont", family, b.base64EncodedString()); note("字体 \(family) \(ok ?? "没读到")"); if ok as? Bool == true { shipped.insert(family); return true }
        }
        return false
    }
    // 娅娅新专辑的原版字不随软件发（条款不许公开发布字体文件），带用户去下载页自己装；装完自动换上，不用重启
    static let own = "Just Like Heaven", ownAlbum = "娅娅新专辑", ownPage = "https://www.1001fonts.com/just-like-heaven-font.html"
    var waiting = false
    func offerFont() {
        guard test == nil, log == nil, !shipped.contains(App.own), !D.bool(forKey: "askedFont") else { return }; D.set(true, forKey: "askedFont"); getFont()
    }
    @objc func getFont() {
        let a = NSAlert(); a.messageText = "娅娅这张专辑有自己的手写字"
        a.informativeText = "装上以后，歌词会换成专辑上那款字（Just Like Heaven，作者 Jes Sheldon，个人用免费）\n\n1. 点「去下载」，在打开的网页里点 Download\n2. 打开下载好的压缩包，双击里面的字体，点「安装」\n\n装完不用重启，歌词会自己换过来；不装也能用，先用普通手写体"
        a.addButton(withTitle: "去下载"); a.addButton(withTitle: "先不用"); NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { waiting = true; NSWorkspace.shared.open(URL(string: App.ownPage)!) }
    }
    func placeGrip() async {
        // 头像不放的时候没有头像可按，改成盯着鼠标，停在歌词上就放一个 ♪ 出来
        if layout == "none", handle.isHidden { if watch == nil { watch = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { self.peek(NSEvent.mouseLocation) } } } } else { watch?.invalidate(); watch = nil; knob = 0; await js("knob", 0) }
        guard handle.isHidden, let g = await js(layout == "none" ? "knob" : "grip", knob) as? [Double] else { panel.removeChildWindow(grip); grip.orderOut(nil); return }
        (grip.contentView as! Grip).tap = layout == "none"
        let f = panel.frame; grip.setFrame(NSRect(x: f.minX + g[0], y: f.maxY - g[1] - g[3], width: g[2], height: g[3]), display: true); if test != nil { grip.alphaValue = 0.02 }; if grip.parent == nil { panel.addChildWindow(grip, ordered: .above) }
    }
    // ♪ 什么时候出来：鼠标到歌词左边半秒、或者在别处的字上停住，就出来；离开一秒多或者三秒没动就收，免得干活时老冒出来；刚选「不放」时带着说明先亮八秒
    var watch: Timer?, knob = 0, inside = 0, away = 0, rest = 0, spot = NSPoint.zero, tell = Date.distantPast
    func peek(_ p: NSPoint) {
        let on = grip.isVisible && grip.frame.insetBy(dx: -6, dy: -6).contains(p), near = on || (panel.isVisible && panel.frame.contains(p))
        rest = p == spot ? rest + 1 : 0; spot = p; inside = near ? inside + 1 : 0; away = near ? 0 : away + 1
        let left = p.x < panel.frame.minX + panel.frame.width / 3, out = near && rest < 12 && (knob == 1 || (left ? inside >= 2 : rest >= 3))
        let want = tell > Date() ? 2 : on || out || (knob == 1 && !near && away < 5) ? 1 : 0
        if want != knob { knob = want; Task { await placeGrip() } }
    }
    // 右上角图标多的时候 ♪ 会被挤掉，再打开一次软件就在鼠标旁边弹出菜单
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        note("又打开了一次"); if test == nil { DispatchQueue.main.async { self.item.menu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) } }; return false
    }
    // 样子跟着专辑走：单独做过的专辑用专门那套，其他的从封面配；用户自己固定了一套就用固定的
func dress(_ s: Song, _ art: String?) async {
        look = ""; aiSay = ""; await ship(App.own)
        if auto, !s.id.isEmpty {
            look = await js("skin", s.artist, s.album, s.name, "", "") as? String ?? ""
            if look.isEmpty, let o = AI.kept[AI.tag(s)] { await wear(o, false) }
            if look.isEmpty { look = await js("skin", s.artist, s.album, s.name, art ?? "", Match.font(genre)) as? String ?? ""; ask(s, art) }
        }
        if look.isEmpty { look = font; await js("font", font) }
    }
    static func tidy(_ s: String) -> String { String(s.replacingOccurrences(of: "。", with: "，").prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "，, \n")) }
    func wear(_ o: [String: Any], _ later: Bool) async {
        var p: [String: String] = [:]; for k in ["icon", "icon2"] { if let n = o[k] as? String, let u = AI.picture(n) { p[n] = u } }
        look = await js("wear", o, p, later) as? String ?? ""; let w = App.tidy(o["why"] as? String ?? ""); aiSay = look.isEmpty ? "" : "AI 配的" + (w.isEmpty ? "" : "：" + w)
    }
    // 先用兜底的样子顶着，AI 看完了等这句唱完再换；没配成就一直用兜底的
    func ask(_ s: Song, _ art: String?, again: Bool = false) {
        guard !Task.isCancelled, let l = link, auto, again || !halt, let art, let d = Data(base64Encoded: String(art.dropFirst(23))) else { return }
        let t = AI.tag(s); guard !asking.contains(t), again || Date().timeIntervalSince(tried[t] ?? .distantPast) > 600 else { return }; asking.insert(t); tried[t] = Date(); aiSay = "AI 正在看这张专辑"
        Task { defer { asking.remove(t) }
            do { let o = try await AI.look(l, s, d, faces, drawn); AI.keep(s, o, save: test == nil); note("AI 配好了 \(s.album)"); guard AI.tag(song) == t, auto else { return }; await wear(o, true) }
            catch { let e = error as? AIError; if e?.stop == true { halt = true }; note("AI 没配成 \(e?.say ?? "")"); if AI.tag(song) == t { aiSay = "AI 没配成：" + (e?.say ?? "过会儿再试") } }
        }
    }
    // 设置窗口里试一下：正在放歌就拿这张专辑试，没放就拿软件图标当封面
    func tryLink(_ l: Link) async throws -> [String: Any] {
        let s = song, now = !s.id.isEmpty && art0 != nil, sample = NSApp.applicationIconImage.tiffRepresentation ?? Data()
        let o = try await AI.look(l, now ? s : Song(id: "试", name: "示例歌曲", artist: "示例歌手", album: "桌面歌词条"), now ? Data(base64Encoded: String(art0!.dropFirst(23))) ?? sample : sample, faces, drawn)
        if now { await put(s, o) }; return o
    }
    func put(_ s: Song, _ o: [String: Any]) async { AI.keep(s, o, save: test == nil); if AI.tag(song) == AI.tag(s), auto, await js("skin", s.artist, s.album, s.name, "", "") as? String == "" { await wear(o, false) } }
    @objc func openAI() { if setup == nil { setup = Setup(self) }; setup!.show() }
    @objc func byHand() { if setup == nil { setup = Setup(self) }; setup!.show(mate.on ? 0 : 2) }
    @objc func redo() { if link == nil, mate.here { mate.again() } else { ask(song, art0, again: true) } }
    func webView(_ v: WKWebView, didFinish n: WKNavigation!) { Task {
        fonts = await js("fonts") as? [String] ?? []; faces = await js("faces") as? [[String]] ?? []; drawn = await js("drawn") as? [String] ?? []; ready = true; if test == nil { link = Link.saved() }
        for n in ["Just Like Heaven", "Citadel Script", D.string(forKey: "family") ?? ""] { await ship(n) }
        await js("ready"); await js("font", font); await js("size", size); await js("layout", layout); await js("banner", banner); if let n = D.string(forKey: "family") { await js("family", n) }
        // 自查：没装原版字时先用普通手写体，装上以后自己换过来
        if test != nil, CommandLine.arguments.contains("--fonttest") {
            await showDemo(); await js("clock", 9, true, 0); print("一开始有原版字", shipped.contains(App.own)); menuNeedsUpdate(item.menu!); print("菜单里有安装入口", item.menu!.items.contains { $0.action == #selector(getFont) }); fflush(stdout); try? await Task.sleep(nanoseconds: 1_000_000_000); await snap("没装")
            waiting = true; for i in 0..<40 { if await ship(App.own) { print("第 \(i) 秒认到了"); break }; try? await Task.sleep(nanoseconds: 1_000_000_000) }
            menuNeedsUpdate(item.menu!); print("装完入口消失", !item.menu!.items.contains { $0.action == #selector(getFont) }); try? await Task.sleep(nanoseconds: 1_000_000_000); await snap("装上"); fflush(stdout); NSApp.terminate(nil); return
        }
        #if TEST
        if test != nil, CommandLine.arguments.contains("--np") { await npTest(); return }
        if test != nil, CommandLine.arguments.contains("--am") { await amTest(); return }
        if test != nil, CommandLine.arguments.contains("--mate") { await mateTest(); return }
        if test != nil, CommandLine.arguments.contains("--look") { await lookTest(); return }
        if test != nil, CommandLine.arguments.contains("--mark") { await markTest(); return }
        if test != nil, CommandLine.arguments.contains("--exit") { await exitTest(); return }
        if test != nil, CommandLine.arguments.contains("--win") { await winTest(); return }
        if test != nil, CommandLine.arguments.contains("--auto") { await autoTest(); return }
        if test != nil, CommandLine.arguments.contains("--aitest") { await aitest(); return }
        #endif
        if test != nil { await selftest(); return }
        pod.start()
        await js("mark"); await poll(); if song.id.isEmpty, log == nil { await showDemo() }
        // 自测用：--play 歌1,歌2 每首放 20 秒，放完暂停
        if let i = CommandLine.arguments.firstIndex(of: "--play") { Task { @MainActor in
            for (n, id) in CommandLine.arguments[i + 1].split(separator: ",").enumerated() {
                var e: NSDictionary?; NSAppleScript(source: "tell application \"Spotify\" to play track \"spotify:track:\(id)\"")!.executeAndReturnError(&e); note("放第 \(n + 1) 首 \(e?[NSAppleScript.errorMessage] as? String ?? "成功")")
                for k in [7, 7, 6] { try? await Task.sleep(nanoseconds: UInt64(k) * 1_000_000_000); if let im = try? await web.takeSnapshot(configuration: WKSnapshotConfiguration()), let d = NSBitmapImageRep(data: im.tiffRepresentation!)?.representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: log! + "_\(n)_\(k == 6 ? 2 : (n * 0 + shots % 3)).png")); shots += 1 } }
            }
            NSAppleScript(source: "tell application \"Spotify\" to pause")!.executeAndReturnError(nil); note("放完了，已暂停")
        } }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in Task { @MainActor in await self.poll() } }
    } }
    // —— 读正在放的歌；只问已经开着的播放器，不会把播放器叫起来
    static let src = ["com.spotify.client": ("Spotify", "id of current track"), "com.apple.Music": ("Music", "persistent ID of current track")]
    static func script(_ b: String) -> NSAppleScript { let (n, id) = src[b]!; return NSAppleScript(source: "tell application \"\(n)\"\nset s to player state as text\nif s is \"stopped\" then return {s}\nreturn {s, player position, \(id), name of current track, artist of current track, album of current track, duration of current track\(n == "Spotify" ? ", artwork url of current track" : "")}\nend tell")! }
    static func quick(_ b: String) -> NSAppleScript { let (n, id) = src[b]!; return NSAppleScript(source: "tell application \"\(n)\"\nset s to player state as text\nif s is \"stopped\" then return {s}\nreturn {s, player position, \(id)}\nend tell")! }
    // 手动调的快慢只算这一首，记在用户自己电脑里，下次放还算数
    var shift: Double { get { (UserDefaults.standard.dictionary(forKey: "shifts") as? [String: Double])?[song.name + "|" + song.artist] ?? 0 } set { guard !song.name.isEmpty else { return }; var d = UserDefaults.standard.dictionary(forKey: "shifts") as? [String: Double] ?? [:]; d[song.name + "|" + song.artist] = newValue == 0 ? nil : newValue; UserDefaults.standard.set(d, forKey: "shifts") } }
    lazy var quicks = Dictionary(uniqueKeysWithValues: App.src.keys.map { ($0, App.quick($0)) }); var known: [String: Song] = [:], offs: [Double] = []
    lazy var scripts = Dictionary(uniqueKeysWithValues: App.src.keys.map { ($0, App.script($0)) })
    func poll() async {
        guard ready, !busy else { return }; busy = true; defer { busy = false }; await mate.look(); if waiting, await ship(App.own) { waiting = false }; var hit: Playback?, when: Double?, rough = false, denied = false; other.look()
        for b in ["com.spotify.client", "com.apple.Music"] where scripted && !NSRunningApplication.runningApplications(withBundleIdentifier: b).isEmpty {
            var e: NSDictionary?; let a = Date(), q = quicks[b]!.executeAndReturnError(&e), mid = (a.timeIntervalSince1970 + Date().timeIntervalSince1970) * 500, same = known[b].flatMap { $0.id == q.atIndex(3)?.stringValue ? $0 : nil }
            let r = e == nil && same == nil ? scripts[b]!.executeAndReturnError(&e) : q
            // 没给权限，或者 macOS 26 早期版本放资料库以外的歌，直接问会读不到，改从系统的「正在播放」里看
            if let c = e?[NSAppleScript.errorNumber] as? Int { if c == -1743 { denied = true }; fails[b, default: 0] += 1; if fails[b]! > 1 { other.also.insert(b) }; continue }
            if let s = same { fails[b] = 0; other.also.remove(b); denied = false; let on = q.atIndex(1)?.stringValue == "playing"; if hit == nil || (on && !hit!.2) { hit = (s, q.atIndex(2)!.doubleValue, on); when = mid }; continue }
            guard r.numberOfItems >= 7, let id = r.atIndex(3)?.stringValue, !id.hasPrefix("spotify:ad") else { continue }   // 免费版的广告跳过
            fails[b] = 0; other.also.remove(b); denied = false
            let len = r.atIndex(7)!.doubleValue, s = Song(id: id, name: r.atIndex(4)?.stringValue ?? "", artist: r.atIndex(5)?.stringValue ?? "", album: r.atIndex(6)?.stringValue ?? "", length: b == "com.spotify.client" ? len / 1000 : len)
            if r.numberOfItems >= 8, let u = r.atIndex(8)?.stringValue { cover = [id: u] }
            let on = r.atIndex(1)?.stringValue == "playing"; known[b] = s; if hit == nil || (on && !hit!.2) { hit = (s, q.atIndex(3)?.stringValue == id ? q.atIndex(2)!.doubleValue : r.atIndex(2)!.doubleValue, on); when = mid }
        }
        if let o = other.hit, Date().timeIntervalSince1970 * 1000 - o.stamp < 6000, hit == nil || (o.on && !hit!.2) { hit = (o.song, o.pos, o.on); when = o.stamp; rough = o.rough }
        // 优先跟随本机（含系统“正在播放”和 AirPlay 投放）。HomePod 已按当前时间推算进度，
        // 不能沿用本机暂停曲目的采样时间或整秒校准。
        let timestamp = Date().timeIntervalSince1970
        if let remote = pod.latest?.preferred(over: hit, current: song, now: timestamp) {
            hit = remote
            when = timestamp * 1000
            rough = false
        }
        if hit == nil, demo, (await js("pos", 0) as? Double ?? 0) > 92 { demo = false; await js("song", ""); await js("card", ""); await placeGrip(); await js("clock", 0, false) }
        guard let (s, said, on) = hit else { if denied { status = "没有权限读播放器，去系统设置 → 隐私与安全性 → 自动化里打开" }; if !song.id.isEmpty { loading?.cancel(); loading = nil; art0 = nil; song = Song(); playing = false; if !denied { status = "还没在放歌" };  await js("song", ""); await js("card", ""); await placeGrip(); await js("clock", 0, false); mate.lay() }; return }
        demo = false; let stamp = when ?? Date().timeIntervalSince1970 * 1000
        if loading == nil, s != song, !s.id.hasPrefix("homepod:"), !song.id.hasPrefix("homepod:"), s.name == song.name, s.artist == song.artist, s.id.contains("|") != song.id.contains("|") { song = s }     // 同一首歌，只是换了条路读到
        if s != song {
            loading?.cancel()
            song = s; offs = []; playing = on; art0 = nil; genre = []; aiSay = ""
            status = "\(s.name) · 找歌词中"
            await js("song", ""); await js("card", ""); await placeGrip()
            await js("clock", said + shift, on, stamp)
            let own = other.pics[s.id] ?? App.ownArt(s), link0 = cover[s.id]
            loading = Task { await self.loadTrack(s, link0, own) }
        }
        // 每次读到的都有一点点晃，取最近几次的中间值；一下子差很多就是拖了进度条，重新算
        let raw = said - stamp / 1000; if !on || on != playing || (offs.count > 0 && abs(raw - Clock.mid(offs)) > 0.6) { offs = [] }; offs = (offs + [raw]).suffix(5); let pos = Clock.mid(offs) + stamp / 1000
        let now = (await js("pos", stamp) as? Double ?? 0), gap = log == nil ? 0 : (await js("gap") as? Double ?? 0)
        note(String(format: "播放器 %.2f 秒，歌词条 %.2f 秒，%@，最长一帧 %.0f 毫秒", pos, now, on ? "在放" : "暂停", gap))
        if on != playing || abs(now - pos - shift) > (rough ? 0.6 : 0.07) { playing = on; await js("clock", pos + shift, on, stamp) }
    }
    // 加载图片时仍要能响应换歌、暂停、断线和进度跳转。
    func loadTrack(_ s: Song, _ link0: String?, _ own: Data?) async {
        defer { if !Task.isCancelled { loading = nil } }
        async let lx = App.lyrics(s), ax = App.art(s, link0, own)
        let fb = Later<String?>(nil) { await App.face(s) }, gb = Later<[String]>([]) { await App.genres(s) }, t0 = Date()
        let l = await lx
        guard !Task.isCancelled, song == s else { return }
        status = "\(s.name) · \(s.artist)" + (l == nil ? "（歌词库里没有）" : "")
        await js("song", l ?? "")
        let art = await ax
        while !(fb.done && gb.done), Date().timeIntervalSince(t0) < 3, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard !Task.isCancelled, song == s else { return }
        genre = gb.value; art0 = art
        await dress(s, art)
        guard !Task.isCancelled, song == s else { return }
        mate.lay(); setup?.fresh()
        let img = fb.value ?? art, waitingForFace = !fb.done
        await js("card", s.name, s.artist, img ?? ""); await placeGrip()
        if look == App.ownAlbum { offerFont() }
        note("换歌：\(s.name) / \(s.artist)，样子 \(look)，头像 \(img == nil ? "没有" : "有")，歌词 \(await js("count") ?? 0) 行")
        if waitingForFace {
            while !fb.done, !Task.isCancelled { try? await Task.sleep(nanoseconds: 200_000_000) }
            if !Task.isCancelled, song == s, let f = fb.value { await js("card", s.name, s.artist, f); await placeGrip() }
        }
    }
    // —— 歌词只在放歌时去公开歌词库 LRCLIB 取，不存到电脑里
    static func lyrics(_ s: Song) async -> String? {
        let name = s.name.replacingOccurrences(of: #"\s*(\(|\[|- ).*?(feat|with|remaster|version|edit|live|explicit).*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        func get(_ p: String, _ q: [String: String]) async -> Any? {
            var c = URLComponents(string: "https://lrclib.net/api/" + p)!; c.queryItems = q.map { URLQueryItem(name: $0, value: $1) }
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            var r = URLRequest(url: c.url!, timeoutInterval: 20); r.setValue("lyrics-bar/1.0", forHTTPHeaderField: "User-Agent")
            guard let (d, h) = try? await URLSession.shared.data(for: r), (h as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try? JSONSerialization.jsonObject(with: d)
        }
        if let j = await get("get", ["artist_name": s.artist, "track_name": s.name, "album_name": s.album, "duration": String(Int(s.length.rounded()))]) as? [String: Any], let l = j["syncedLyrics"] as? String, !l.isEmpty { return l }
        let gap = { (x: [String: Any]) in abs((x["duration"] as? Double ?? 0) - s.length) }
        // 先照原样找；国内软件常把几个歌手写在一起，再只用第一个找；中文歌再换成繁体找一遍
        let one = main(s.artist), bare = name.replacingOccurrences(of: #"\s*[（(].*$"#, with: "", options: .regularExpression)
        let hant = { (x: String) in x.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? x }; var seen: Set<String> = []
        for (a, n) in [(s.artist, name), (one, bare), (hant(one), hant(bare))] where !n.isEmpty && seen.insert(a + "|" + n).inserted {
            let l = (await get("search", ["artist_name": a, "track_name": n]) as? [[String: Any]] ?? []).filter { !(($0["syncedLyrics"] as? String) ?? "").isEmpty }
            if let b = l.min(by: { gap($0) < gap($1) }), s.length == 0 || gap(b) < 8 { return b["syncedLyrics"] as? String }
        }
        return nil
    }
    // —— 图片：歌手头像用 Spotify 上那张（从歌曲的公开页面找到歌手，再取公开的歌手图），取不到再按名字去 Deezer 找
    static var down: [String: Date] = [:]
    static func get(_ u: String) async -> Data? {
        guard let u = URL(string: u), let host = u.host, down[host, default: .distantPast] < Date() else { return nil }; var r = URLRequest(url: u, timeoutInterval: 8); r.setValue("lyrics-bar/1.0", forHTTPHeaderField: "User-Agent"); 
        do { let (d, h) = try await URLSession.shared.data(for: r); return (h as? HTTPURLResponse)?.statusCode == 200 ? d : nil }
        catch { if [.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed, .networkConnectionLost].contains((error as? URLError)?.code) { down[host] = Date() + 300 }; return nil }     // 连不上的先歇五分钟，免得每首歌都干等
    }
    static func json(_ u: String) async -> [String: Any]? { guard let d = await get(u) else { return nil }; return try? JSONSerialization.jsonObject(with: d) as? [String: Any] }
    static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
    static func pack(_ d: Data) -> String { "data:image/jpeg;base64," + d.base64EncodedString() }
    static var faces: [String: String] = [:]
    static func art(_ s: Song, _ u: String?, _ own: Data? = nil) async -> String? {
        if let own, let r = NSBitmapImageRep(data: own), let j = r.representation(using: .jpeg, properties: [.compressionFactor: 0.88]) { return pack(j) }   // 播放器自己给了封面就用
        if let u, let d = await get(u) { return pack(d) }
        if !s.id.hasPrefix("spotify:"), let u = await apple(s), let d = await get(u) { return pack(d) }
        guard let a = await json("https://api.deezer.com/search?limit=5&q=" + enc(s.artist + " " + s.name))?["data"] as? [[String: Any]], let u = (a.first?["album"] as? [String: Any])?["cover_big"] as? String, let d = await get(u) else { return nil }
        return pack(d)
    }
    // Apple Music 自己手里的封面，直接问它要；资料库以外的歌有时候要不到
    static func ownArt(_ s: Song) -> Data? {
        guard !s.id.isEmpty, !s.id.contains("|"), !s.id.contains(":"), !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty else { return nil }
        let d = NSAppleScript(source: "tell application \"Music\" to get raw data of artwork 1 of current track")!.executeAndReturnError(nil).data; return d.count > 1000 ? AI.small(d) : nil
    }
    // 没有封面地址的，去苹果的公开搜索里按歌名、歌手、时长对；繁体简体当成一样
    static func plain(_ x: String) -> String { (x.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? x).lowercased().replacingOccurrences(of: #"\s*[（(\[].*$|\s"#, with: "", options: .regularExpression) }
    static func main(_ a: String) -> String { a.components(separatedBy: CharacterSet(charactersIn: "/、,，;&")).first!.trimmingCharacters(in: .whitespaces) }
    static func apple(_ s: Song) async -> String? {
        let who = plain(main(s.artist)), what = plain(s.name); guard !what.isEmpty else { return nil }
        let l = (await json("https://itunes.apple.com/search?country=hk&media=music&entity=song&limit=15&term=" + enc(main(s.artist) + " " + s.name.replacingOccurrences(of: #"\s*[（(].*$"#, with: "", options: .regularExpression)))?["results"] as? [[String: Any]] ?? []).filter { x in
            let a = plain(x["artistName"] as? String ?? ""), n = plain(x["trackName"] as? String ?? ""); return n.hasPrefix(what) && (who.isEmpty || a.contains(who) || (!a.isEmpty && who.contains(a))) }
        let far = { (x: [String: Any]) in (plain(x["collectionName"] as? String ?? "") == plain(s.album) ? 0.0 : 3) + (plain(x["trackName"] as? String ?? "") == what ? 0 : 5) + (s.length == 0 ? 0 : min(20, abs((x["trackTimeMillis"] as? Double ?? 0) / 1000 - s.length))) }
        return (l.min { far($0) < far($1) }?["artworkUrl100"] as? String)?.replacingOccurrences(of: "100x100bb", with: "600x600bb")
    }
    static func genres(_ s: Song) async -> [String] {     // 曲风，兜底挑字体用
        guard let a = (await json("https://api.deezer.com/search?limit=1&q=" + enc(s.artist + " " + s.name))?["data"] as? [[String: Any]])?.first?["album"] as? [String: Any], let id = a["id"] as? Int, let g = (await json("https://api.deezer.com/album/\(id)")?["genres"] as? [String: Any])?["data"] as? [[String: Any]] else { return [] }
        return g.compactMap { $0["name"] as? String }
    }
    static func face(_ s: Song) async -> String? {
        if let f = faces[s.artist] { return f }; var d: Data?
        if s.id.hasPrefix("spotify:track:"), let p = await get("https://open.spotify.com/track/" + s.id.dropFirst(14)), let h = String(data: p, encoding: .utf8),
           let r = h.range(of: #"music:musician" content="https://open\.spotify\.com/artist/[A-Za-z0-9]+"#, options: .regularExpression), let a = h[r].split(separator: "/").last,
           let u = await json("https://open.spotify.com/oembed?url=spotify:artist:" + a)?["thumbnail_url"] as? String { d = await get(u.replacingOccurrences(of: "ab67616100005174", with: "ab6761610000e5eb")); if d == nil { d = await get(u) } }
        if d == nil, let a = await json("https://api.deezer.com/search/artist?limit=5&q=" + enc(s.artist))?["data"] as? [[String: Any]], let hit = a.first(where: { ($0["name"] as? String)?.lowercased() == s.artist.lowercased() }), let p = hit["picture_xl"] as? String { d = await get(p) }
        guard let d, let cg = NSBitmapImageRep(data: d)?.cgImage else { return nil }
        // 自动对准脸
        let r = VNDetectFaceRectanglesRequest(); try? VNImageRequestHandler(cgImage: cg).perform([r]); let W = CGFloat(cg.width), H = CGFloat(cg.height); var box = CGRect(x: 0, y: 0, width: min(W, H), height: min(W, H))
        if let f = r.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width })?.boundingBox { let s = min(W, H, max(f.width * W * 2.7, min(W, H) * 0.5)); box = CGRect(x: max(0, min(W - s, f.midX * W - s / 2)), y: max(0, min(H - s, (1 - f.midY) * H - f.height * H * 0.05 - s / 2)), width: s, height: s) }
        guard let c = cg.cropping(to: box), let o = NSBitmapImageRep(cgImage: c).representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else { return nil }
        faces[s.artist] = pack(o); return faces[s.artist]
    }
    // —— 右上角 ♪ 菜单
    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ a: Selector?, _ on: Bool = false, _ o: Any? = nil, to: NSMenu? = nil) { let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; i.state = on ? .on : .off; i.representedObject = o; (to ?? m).addItem(i) }
        add((song.id.hasPrefix("homepod:") ? "HomePod · " : "") + status, nil)
        if pod.available {
            let submenu = NSMenu()
            let label = pod.enabled ? pod.status : "已关闭"
            let entry = NSMenuItem(title: "HomePod · " + label, action: nil, keyEquivalent: "")
            add("自动跟随 HomePod", #selector(togglePod), pod.enabled, to: submenu)
            if pod.enabled {
                add("本机播放时优先跟随本机", nil, to: submenu)
                for (id, room) in pod.choices.sorted(by: { $0.value < $1.value }) {
                    add(room, #selector(choosePod(_:)), id == pod.target, id, to: submenu)
                }
                add("重新连接", #selector(reconnectPod), to: submenu)
            }
            entry.submenu = submenu; m.addItem(entry)
        }
        if !aiSay.isEmpty { add(aiSay, nil) }; m.addItem(.separator()); let own = D.string(forKey: "family")
        add("样子跟着专辑走", #selector(autoTap), auto)
        let k = NSMenu(), ki = NSMenuItem(title: "固定用一套", action: nil, keyEquivalent: ""); for f in fonts { add(f, #selector(setFont(_:)), !auto && f == font, f, to: k) }; k.addItem(.separator())
        add(own == nil ? "换成我电脑里的字体…" : "换成我电脑里的字体…（\(own!)）", #selector(openFonts), own != nil, to: k); if own != nil { add("换回自带的字体", #selector(clearFont), to: k) }; ki.submenu = k; ki.state = auto ? .off : .on; m.addItem(ki)
        if let l = link { add("AI 看专辑来配（\(l.maker.name.components(separatedBy: "（")[0])）…", #selector(openAI), true); if auto, !song.id.isEmpty, look == "AI 配的" || look == "跟着封面" { add("让 AI 重新配这张", #selector(redo)) } } else { let by = mate.here; add(by ? "AI 看专辑来配（电脑上的助手在盯着）…" : "连上我的 AI，每张专辑单独配…", #selector(openAI), by); if auto, !song.id.isEmpty, look == "AI 配的" || look == "跟着封面" { add(by ? "让 AI 重新配这张" : look == "AI 配的" ? "这张重新拿给 AI 配…" : "把这张专辑拿给 AI 配…", by ? #selector(redo) : #selector(byHand)) } }
        if !shipped.contains(App.own) { add("装上娅娅专辑的原版字…", #selector(getFont)) }
        m.addItem(.separator())
        let y = NSMenu(), yi = NSMenuItem(title: "歌手头像和歌名", action: nil, keyEquivalent: ""); for (t, v) in [("放左边", "left"), ("放上面", "top"), ("不放", "none")] { add(t, #selector(setLayout(_:)), layout == v, v, to: y) }; yi.submenu = y; m.addItem(yi)
        let b = NSMenu(), bi = NSMenuItem(title: "中文专辑的背景横幅", action: nil, keyEquivalent: ""); for (t, v) in [("只有陶喆黄专带", "auto"), ("都带上", "on"), ("都不带", "off")] { add(t, #selector(setBanner(_:)), banner == v, v, to: b) }; bi.submenu = b; m.addItem(bi)
        let z = NSMenu(), zi = NSMenuItem(title: "字的大小", action: nil, keyEquivalent: ""); for (t, v) in [("小", 0.7), ("正常", 1.0), ("大", 1.3)] { add(t, #selector(setSize(_:)), size == v, v, to: z) }; zi.submenu = z; m.addItem(zi)
        let t = NSMenu(), ti = NSMenuItem(title: "透明度", action: nil, keyEquivalent: ""); for (n, v) in [("不透明", 1.0), ("稍微透明", 0.9), ("更透明", 0.75), ("很淡", 0.5)] { add(n, #selector(setAlpha(_:)), alpha == v, v, to: t) }; ti.submenu = t; m.addItem(ti)
        let o = NSMenu(), oi = NSMenuItem(title: "这首歌词快了或慢了", action: nil, keyEquivalent: ""); add("早半秒出来", #selector(nudge(_:)), false, 0.5, to: o); add("晚半秒出来", #selector(nudge(_:)), false, -0.5, to: o); add("早 3 秒出来", #selector(nudge(_:)), false, 3.0, to: o); add("晚 3 秒出来", #selector(nudge(_:)), false, -3.0, to: o); add("不调", #selector(nudge(_:)), shift == 0, 0.0, to: o); oi.submenu = o; m.addItem(oi)
        add(layout == "none" ? "鼠标停在歌词上，左边会出来 ♪，按住能拖" : "按住头像就能拖到别处", nil); add(handle.isHidden ? "改大小" : "改好了", #selector(move)); add("不放歌也看看效果", #selector(demoTap), demo)
        m.addItem(.separator()); add("作者：小红书 @盖比Gabe", #selector(author)); add("退出", #selector(quit))
    }
    @objc func togglePod() {
        D.set(pod.enabled, forKey: "disableHomePod")
        reconnectPod()
    }
    @objc func choosePod(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        D.set(id, forKey: "homePodID")
        reconnectPod()
    }
    @objc func reconnectPod() { pod.stop(); pod.start() }
    @objc func setFont(_ i: NSMenuItem) { font = i.representedObject as! String; auto = false; Task { await js("font", font); await placeGrip(); await ship(App.own); if font == App.ownAlbum { offerFont() } } }
    @objc func setBanner(_ i: NSMenuItem) { banner = i.representedObject as! String; Task { await js("banner", banner); await placeGrip() } }
    @objc func setLayout(_ i: NSMenuItem) { layout = i.representedObject as! String; tell = layout == "none" ? Date() + 8 : .distantPast; D.set(true, forKey: "toldKnob")
        var f = panel.frame; let h = barH(f.width); f.origin.y += f.height - h; f.size.height = h; panel.setFrame(f, display: true); D.set(NSStringFromRect(f), forKey: "bar"); Task { await js("layout", layout); await placeGrip() } }
    @objc func autoTap() { auto.toggle(); if auto { D.removeObject(forKey: "family") }; Task { await js("family", auto ? "" : (D.string(forKey: "family") ?? "")); await dress(song, art0); await placeGrip() } }
    @objc func setSize(_ i: NSMenuItem) { size = i.representedObject as! Double; Task { await js("size", size) } }
    @objc func setAlpha(_ i: NSMenuItem) { alpha = i.representedObject as! Double; panel.animator().alphaValue = alpha }
    @objc func nudge(_ i: NSMenuItem) { let v = i.representedObject as! Double; shift = v == 0 ? 0 : shift + v }
    @objc func openFonts() { NSApp.activate(ignoringOtherApps: true); NSFontManager.shared.orderFrontFontPanel(nil); auto = false; if font == "剪报" { font = "杂志"; Task { await js("font", font) } } }
    @objc func pickFont(_ m: NSFontManager) { use(m.convert(.systemFont(ofSize: 20)).familyName) }
    func use(_ n: String?) { D.set(n, forKey: "family"); Task { await ship(n ?? ""); await js("family", n ?? "") } }
    @objc func clearFont() { D.removeObject(forKey: "family"); use(nil) }
    @objc func move() { let on = handle.isHidden; handle.isHidden = !on; panel.ignoresMouseEvents = !on; if !on { D.set(NSStringFromRect(panel.frame), forKey: "bar") }; Task { await placeGrip() } }
    @objc func demoTap() { Task { if demo { demo = false; await js("song", ""); await js("card", ""); await placeGrip(); song = Song() } else { await showDemo() } } }
    @objc func author() { NSWorkspace.shared.open(URL(string: "https://www.xiaohongshu.com/user/profile/5e30224d0000000001002b1b")!) }
    @objc func quit() { other.stop(); if mate.on { mate.drop("need.txt") }; D.set(NSStringFromRect(panel.frame), forKey: "bar"); NSApp.terminate(nil) }
    func showDemo() async { demo = true; await js("card", "示例歌曲", "歌手名", ""); await placeGrip(); await js("song", try! String(contentsOf: Bundle.main.url(forResource: "demo", withExtension: "lrc")!, encoding: .utf8)); await js("clock", 0, true) }
    func snap(_ n: String) async { guard let im = try? await web.takeSnapshot(configuration: WKSnapshotConfiguration()), let d = NSBitmapImageRep(data: im.tiffRepresentation!)?.representation(using: .png, properties: [:]) else { print("截不到图"); return }; try? d.write(to: URL(fileURLWithPath: test! + "/\(n).png")) }
    // —— 几乎全透明地自查，不打扰用户
    func selftest() async {
        await showDemo(); try? await Task.sleep(nanoseconds: 1_500_000_000)
        print("样子", fonts, "窗口层", panel.level.rawValue, "鼠标穿透", panel.ignoresMouseEvents, "抢焦点", NSApp.isActive)
        func shot(_ n: String) async { let im = try! await web.takeSnapshot(configuration: WKSnapshotConfiguration()); try! NSBitmapImageRep(data: im.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: test! + "/\(n).png")) }
        for b in App.src.keys { var e: NSDictionary?; print(b, "脚本能编译", scripts[b]!.compileAndReturnError(&e), e?[NSAppleScript.errorMessage] ?? "") }
        for f in fonts.prefix(3) { await js("font", f); print(f, "画一整句", Int(await js("bench", "remember to fold the paper before you say goodnight") as? Double ?? 0), "毫秒") }
        await js("font", fonts[0]); await js("song", try! String(contentsOf: Bundle.main.url(forResource: "demo", withExtension: "lrc")!, encoding: .utf8)); await js("clock", 0, true, 0); try? await Task.sleep(nanoseconds: 700_000_000); await js("gap"); try? await Task.sleep(nanoseconds: 9_000_000_000); print("连放 9 秒，最长一帧", Int(await js("gap") as? Double ?? 0), "毫秒")
        // 自查：头像把手的位置、拖动，再过六首歌
        await placeGrip(); let f0 = panel.frame; print("把手", grip.frame, "能点", !grip.ignoresMouseEvents, "跟着窗口", grip.parent == panel)
        let g = grip.contentView as! Grip; g.at = f0.origin; let dy: CGFloat = f0.midY > NSScreen.main!.visibleFrame.midY ? -300 : 300, g0 = grip.frame.minY; panel.setFrameOrigin(NSPoint(x: f0.minX, y: f0.minY + dy)); print("窗口移动 \(Int(dy))，窗口实际移了", Int(panel.frame.minY - f0.minY), "把手移了", Int(grip.frame.minY - g0)); panel.setFrameOrigin(f0.origin)
        let L = [("4ZtFanR9U6ndgddUvNcjcG", "the cure", "Olivia Rodrigo", "the cure"), ("2qSkIjg1o9h3YT9RAgYN75", "Espresso", "Sabrina Carpenter", "Espresso"), ("4w2GLmK2wnioVnb5CPQeex", "360", "Charli xcx", "BRAT"), ("4ZtFanR9U6ndgddUvNcjcG", "good 4 u", "Olivia Rodrigo", "SOUR"), ("6dOtVTDdiauQNBQEDOtlAB", "BIRDS OF A FEATHER", "Billie Eilish", "HIT ME HARD AND SOFT"), ("", "晴天", "周杰伦", "叶惠美"), ("", "爱很简单", "陶喆", "David Tao"), ("", "普通朋友", "陶喆", "I'm OK"), ("", "地下铁", "萧亚轩", "第5大道"), ("", "红豆", "王菲", "唱游"), ("", "爱情", "莫文蔚", "我要说"), ("", "这首歌不存在啊啊", "没有这个人啊啊", "")]
        for (i, x) in L.enumerated() {
            let s = Song(id: x.0.isEmpty ? "\(i)" : "spotify:track:" + x.0, name: x.1, artist: x.2, album: x.3); async let l = App.lyrics(s), a = App.art(s, nil), f = App.face(s); let (t, art, img) = await (l, a, f)
            await dress(s, art); await js("card", s.name, s.artist, img ?? art ?? ""); await js("layout", i == 1 ? "top" : "left"); await js("song", t ?? ""); let n = await js("count") as? Int ?? 0
            await js("song", try! String(contentsOf: Bundle.main.url(forResource: "demo", withExtension: "lrc")!, encoding: .utf8)); await js("clock", 9, true, 0); try? await Task.sleep(nanoseconds: 900_000_000); await shot("\(i)"); print(s.name, "|", look, "| 头像", img != nil, "封面", art != nil, "歌词", n, "行")
        }
        NSApp.terminate(nil)
    }
}
MainActor.assumeIsolated {
    let app = NSApplication.shared, me = App(); app.delegate = me; app.setActivationPolicy(.accessory)
    withExtendedLifetime(me) { app.run() }
}
