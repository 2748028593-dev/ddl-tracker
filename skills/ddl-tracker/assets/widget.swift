import Cocoa
import ScreenCaptureKit
import WebKit

// DDLWidget：把 ~/.ddl-tracker/dashboard.html 渲染成桌面小组件。
// 无边框面板、桌面文件图标层级之上（普通窗口之下）、跨空间常驻、不抢焦点。
// 伸缩式：点标题/"最近"条收起 / 展开；可拖动，位置记忆在 ~/.ddl-tracker/widget_pos.json。
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private var panel: NSPanel!
    private var webView: WKWebView!
    private var reloadTimer: Timer?
    private var themeTimer: Timer?
    private var eventMonitor: Any?
    private var statusItem: NSStatusItem?
    private var showHideItem: NSMenuItem?
    private let htmlPath = NSHomeDirectory() + "/.ddl-tracker/dashboard.html"
    private let posPath = NSHomeDirectory() + "/.ddl-tracker/widget_pos.json"
    private let hCollapsed: CGFloat = 120
    // 宽高可在右/下边缘拖拽调节，记忆在 widget_pos.json
    private var userW: CGFloat = 360
    private var userH: CGFloat = 640
    private var resizing = ""          // "" / "h" / "v" / "hv"
    private var downSize: NSSize?
    private var didBackupTodos = false
    // 启动参数带 --collapsed 时初始收起（调试用），默认展开
    private var expanded = !CommandLine.arguments.contains("--collapsed")

    // 拖动状态
    private var downGlobal: NSPoint?
    private var downOrigin: NSPoint?
    private var dragging = false
    private var lastDragEnd: Date?
    private var themeBusy = false
    private var askedScreenPermission = false

    private func defaultFrame(expanded: Bool, screen: NSRect) -> NSRect {
        let h = expanded ? userH : hCollapsed
        // 默认右上角：x 固定靠右，y 以 visibleFrame 顶部对齐（避开菜单栏）
        return NSRect(x: screen.maxX - userW - 12,
                      y: screen.maxY - h - 12,
                      width: userW, height: h)
    }

    private func clamp(_ p: NSPoint, size: NSSize) -> NSPoint {
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = min(max(p.x, vf.minX + 4), vf.maxX - size.width - 4)
        let y = min(max(p.y, vf.minY + 4), vf.maxY - size.height - 4)
        return NSPoint(x: x, y: y)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let config = WKWebViewConfiguration()
        // 页面里点击伸缩条/标题会 postMessage("toggle") 到这里
        config.userContentController.add(self, name: "ddlwidget")

        var rect = defaultFrame(expanded: expanded, screen: screen)
        // 有位置/尺寸记忆就用记忆值（重新夹进屏幕内）
        if let data = FileManager.default.contents(atPath: posPath),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Double],
           let x = obj["x"], let y = obj["y"] {
            if let ww = obj["w"], ww >= 280, ww <= 640 { userW = ww }
            if let hh = obj["h"], hh >= 160, hh <= 1100 { userH = hh }
            rect = defaultFrame(expanded: expanded, screen: screen)
            rect.origin = clamp(NSPoint(x: x, y: y), size: rect.size)
        }

        panel = NSPanel(contentRect: rect,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.title = "DDLWidget"
        // 桌面文件图层层级 +1：浮在桌面文件上方、壁纸之上、普通窗口之下
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false

        // 毛玻璃底：fx 作为 contentView 做圆角，WebView 叠在上面（内容是跨进程图层，
        // screencapture -l 截不到它，验证要用 ScreenCaptureKit 抓窗口）
        let fx = NSVisualEffectView(frame: rect)
        fx.material = .popover
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 40
        fx.layer?.masksToBounds = true
        fx.autoresizingMask = [.width, .height]

        webView = WKWebView(frame: fx.bounds, configuration: config)
        // 面板靠 customUserAgent 让页面进入"小组件模式"（透明背景等）
        webView.customUserAgent = "Mozilla/5.0 DDLWidget/1.0"
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        webView.autoresizingMask = [.width, .height]
        fx.addSubview(webView)
        panel.contentView = fx

        load()
        panel.orderFrontRegardless()

        // 拖动：面板内按下→移动超过阈值开始拖；松手存位置；拖完立刻的 click 当作误触忽略。
        // 右/下边缘 10pt 内按下 → 拉伸模式（收起状态只能横向拉），松手存尺寸。
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] ev in
            guard let self = self, ev.window === self.panel else { return ev }
            switch ev.type {
            case .leftMouseDown:
                self.downGlobal = NSEvent.mouseLocation
                self.downOrigin = self.panel.frame.origin
                self.downSize = self.panel.frame.size
                self.dragging = false
                let f = self.panel.frame
                let loc = NSEvent.mouseLocation
                let nearR = abs(loc.x - f.maxX) < 10 && loc.y > f.minY && loc.y < f.maxY
                let nearB = abs(loc.y - f.minY) < 10 && loc.x > f.minX && loc.x < f.maxX
                self.resizing = (nearR ? "h" : "") + ((nearB && self.expanded) ? "v" : "")
            case .leftMouseDragged:
                guard let d0 = self.downGlobal, let o0 = self.downOrigin else { return ev }
                let cur = NSEvent.mouseLocation
                if !self.resizing.isEmpty, let s0 = self.downSize {
                    var nw = s0.width
                    var nh = s0.height
                    if self.resizing.contains("h") { nw = min(max(s0.width + (cur.x - d0.x), 280), 640) }
                    if self.resizing.contains("v") { nh = min(max(s0.height + (d0.y - cur.y), 160), 1100) }
                    self.userW = nw
                    if self.resizing.contains("v") { self.userH = nh }
                    self.panel.setFrame(NSRect(x: o0.x,
                                               y: self.resizing.contains("v") ? o0.y + s0.height - nh : o0.y,
                                               width: nw, height: nh), display: true)
                } else {
                    if !self.dragging && abs(cur.x - d0.x) + abs(cur.y - d0.y) > 6 { self.dragging = true }
                    if self.dragging {
                        let next = NSPoint(x: o0.x + (cur.x - d0.x), y: o0.y + (cur.y - d0.y))
                        self.panel.setFrameOrigin(self.clamp(next, size: self.panel.frame.size))
                    }
                }
            case .leftMouseUp:
                if self.dragging {
                    self.dragging = false
                    self.lastDragEnd = Date()
                }
                if !self.resizing.isEmpty {
                    self.resizing = ""
                    self.lastDragEnd = Date()
                }
                self.savePosition()
                self.downGlobal = nil
                self.downOrigin = nil
                self.downSize = nil
            default:
                break
            }
            return ev
        }

        // 每 5 分钟强制重载一次；页面自身 meta refresh 每 2 分钟也会重载
        reloadTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.load()
        }
        // 每 5 分钟跟着壁纸换一次主题色
        themeTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.applyTheme()
        }

        setupMenuBar()
        // 别的进程（双击 App）发现已有实例时发这个通知，让我们把面板带到前台
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.user.ddlwidget.show"),
                                                            object: nil, queue: .main) { [weak self] _ in
            self?.showPanel()
        }
    }

    // ===== 菜单栏图标：独立打开 / 关闭 / 退出 =====

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "🌱"
        let menu = NSMenu()
        menu.delegate = self
        let showHide = NSMenuItem(title: panel.isVisible ? "隐藏面板" : "显示面板",
                                  action: #selector(togglePanelVisibility), keyEquivalent: "")
        showHide.target = self
        menu.addItem(showHide)
        let web = NSMenuItem(title: "打开网页面板", action: #selector(openWebDashboard), keyEquivalent: "")
        web.target = self
        menu.addItem(web)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 DDLWidget", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
        statusItem = item
        showHideItem = showHide
        dlog("[DDLWidget] menu bar item installed")
    }

    func menuWillOpen(_ menu: NSMenu) {
        showHideItem?.title = panel.isVisible ? "隐藏面板" : "显示面板"
    }

    private func showPanel() {
        panel.orderFrontRegardless()
        showHideItem?.title = "隐藏面板"
    }

    @objc private func togglePanelVisibility() {
        if panel.isVisible { panel.orderOut(nil) } else { showPanel() }
    }

    @objc private func openWebDashboard() {
        NSWorkspace.shared.open(URL(fileURLWithPath: htmlPath))
    }

    @objc private func quitApp() {
        dlog("[DDLWidget] quit requested by user")
        NSApp.terminate(nil)
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: htmlPath) else { return }
        let url = URL(fileURLWithPath: htmlPath)
        webView.loadFileURL(url,
                            allowingReadAccessTo: URL(fileURLWithPath: NSHomeDirectory() + "/.ddl-tracker"))
    }

    private func savePosition() {
        let o = panel.frame.origin
        let s = String(format: "{\"x\":%.1f,\"y\":%.1f,\"w\":%.1f,\"h\":%.1f}",
                       o.x, o.y, panel.frame.width, panel.frame.height)
        try? s.write(toFile: posPath, atomically: true, encoding: .utf8)
    }

    private func jsStateExpr() -> String {
        return "window.__setCollapsed && window.__setCollapsed(\(expanded ? "false" : "true"))"
    }

    private func applyState() {
        // 顶边固定，只改宽高（保持用户拖出来的位置）
        let cur = panel.frame
        let h = expanded ? userH : hCollapsed
        let rect = NSRect(x: cur.origin.x, y: cur.maxY - h, width: userW, height: h)
        panel.setFrame(rect, display: true, animate: true)
        dlog("[DDLWidget] applyState expanded=\(expanded)")
        webView.evaluateJavaScript(jsStateExpr()) { _, err in
            if let e = err { dlog("[DDLWidget] evaluate err: \(e)") } else { dlog("[DDLWidget] evaluate ok") }
        }
    }

    // 页面消息：toggle 伸缩；done/undo/snooze/del 改 todos.json 后回推最新清单
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "ddlwidget", let body = message.body as? String else { return }
        if body == "toggle" {
            if let t = lastDragEnd, Date().timeIntervalSince(t) < 0.35 { return }
            expanded.toggle()
            applyState()
            return
        }
        let parts = body.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else { return }
        let act = parts[0], id = parts[1]
        let extra: Double = (act == "snooze" && parts.count >= 3) ? (Double(parts[2]) ?? 3600) : 0
        mutateTodo(id: id, action: act, extra: extra)
    }

    // ===== todos.json 变更（完成/撤销/顺延/删除）=====

    private func mutateTodo(id: String, action: String, extra: Double) {
        let path = NSHomeDirectory() + "/.ddl-tracker/todos.json"
        guard var arr = (try? JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: path) ?? Data())) as? [[String: Any]] else {
            dlog("[DDLWidget] mutateTodo: todos.json unreadable")
            return
        }
        // 首次写文件前留一份备份
        if !didBackupTodos {
            didBackupTodos = true
            try? FileManager.default.copyItem(atPath: path, toPath: path + ".bak")
        }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        df.locale = Locale(identifier: "en_US_POSIX")
        var changed = false
        for i in arr.indices where (arr[i]["id"] as? String) == id {
            switch action {
            case "done":
                arr[i]["status"] = "done"
                arr[i]["done_at"] = df.string(from: Date())
                changed = true
            case "undo":
                arr[i]["status"] = "open"
                arr[i].removeValue(forKey: "done_at")
                changed = true
            case "del":
                arr[i]["status"] = "deleted"
                arr[i]["deleted_at"] = df.string(from: Date())
                changed = true
            case "snooze":
                if let s = arr[i]["ddl"] as? String, let d = df.date(from: s) {
                    arr[i]["ddl"] = df.string(from: d.addingTimeInterval(extra))
                    changed = true
                }
            default:
                break
            }
            break // 只处理第一条匹配
        }
        guard changed else {
            dlog("[DDLWidget] mutateTodo: no item \(id) / action \(action)")
            return
        }
        guard JSONSerialization.isValidJSONObject(arr),
              let out = try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? out.write(to: URL(fileURLWithPath: path), options: .atomic)
        dlog("[DDLWidget] mutateTodo ok: \(action) \(id)")
        pushData()
    }

    // 把最新 todos.json 推给页面（页面 __setDDLData 重渲染）
    private func pushData() {
        let path = NSHomeDirectory() + "/.ddl-tracker/todos.json"
        guard let data = FileManager.default.contents(atPath: path),
              let obj = (try? JSONSerialization.jsonObject(with: data)),
              JSONSerialization.isValidJSONObject(obj),
              let compact = try? JSONSerialization.data(withJSONObject: obj),
              let json = String(data: compact, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__setDDLData && window.__setDDLData(\(json))") { _, err in
            if let e = err { dlog("[DDLWidget] pushData err: \(e)") }
        }
    }

    // meta refresh / 强制重载后按当前状态恢复收起/展开、推送最新清单，并套用壁纸主题
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        dlog("[DDLWidget] didFinish, expanded=\(expanded)")
        pushData()
        webView.evaluateJavaScript(jsStateExpr()) { _, err in
            if let e = err { dlog("[DDLWidget] didFinish evaluate err: \(e)") } else { dlog("[DDLWidget] didFinish evaluate ok") }
        }
        applyTheme()
    }

    // ===== 壁纸取色主题 =====

    /// SCK 截取壁纸窗口（桌面层级那扇），裁出小组件背后那块取均色。
    /// 壁纸照片轮换也能跟上；需要屏幕录制权限，没权限时走文件兜底。
    private func wallpaperAvg(completion: @escaping ((CGFloat, CGFloat, CGFloat)?) -> Void) {
        // 没权限时不反复戳系统（否则每 2 分钟弹一次授权框）：每次运行只请求一次，其余走文件兜底
        guard CGPreflightScreenCaptureAccess() else {
            if !askedScreenPermission {
                askedScreenPermission = true
                dlog("[DDLWidget] no screen-recording permission → ask once, fallback until granted")
                _ = CGRequestScreenCaptureAccess()
            } else {
                dlog("[DDLWidget] no screen-recording permission → fallback theme")
            }
            DispatchQueue.main.async { completion(nil) }
            return
        }
        Task.detached { [weak self] in
            let done: ((CGFloat, CGFloat, CGFloat)?) -> Void = { r in
                DispatchQueue.main.async { completion(r) }
            }
            guard let self = self else { done(nil); return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let wall = content.windows.first(where: { (w: SCWindow) -> Bool in
                    let isDock = w.owningApplication?.bundleIdentifier == "com.apple.dock"
                    let isWallTitle = w.title?.hasPrefix("Wallpaper") ?? false
                    return (isWallTitle || (isDock && w.title == nil)) && w.frame.width > 800 && w.frame.height > 600
                })
                guard let wall = wall else { done(nil); return }
                let conf = SCStreamConfiguration()
                conf.width = Int(wall.frame.width) * 2
                conf.height = Int(wall.frame.height) * 2
                conf.showsCursor = false
                let filter = SCContentFilter(desktopIndependentWindow: wall)
                let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: conf)
                done(self.avgFromWallpaperCG(img, wallpaperFrame: wall.frame))
            } catch {
                dlog("[DDLWidget] SCK capture error: \(error)")
                done(nil)
            }
        }
    }

    private func avgFromWallpaperCG(_ img: CGImage, wallpaperFrame: CGRect) -> (CGFloat, CGFloat, CGFloat)? {
        let scrH = NSScreen.screens.first?.frame.height ?? 900
        let f = panel.frame
        // panel.frame（Cocoa 左下原点）→ 全局 CG 顶左坐标，再换算成壁纸窗口内的相对区域
        let panelCG = CGRect(x: f.origin.x, y: scrH - f.maxY, width: f.width, height: f.height)
        let rel = panelCG.offsetBy(dx: -wallpaperFrame.origin.x, dy: -wallpaperFrame.origin.y)
        let scale = CGFloat(img.width) / max(wallpaperFrame.width, 1)
        let crop = CGRect(x: rel.origin.x * scale, y: rel.origin.y * scale,
                          width: rel.width * scale, height: rel.height * scale).integral
        guard crop.width > 4, crop.height > 4,
              let cropped = img.cropping(to: crop) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cropped)
        var rS: CGFloat = 0, gS: CGFloat = 0, bS: CGFloat = 0, n: CGFloat = 0
        var lum: [CGFloat] = []
        let step = 4
        var y = 0
        while y < rep.pixelsHigh {
            var x = 0
            while x < rep.pixelsWide {
                if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.9 {
                    rS += c.redComponent; gS += c.greenComponent; bS += c.blueComponent
                    lum.append(0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent)
                    n += 1
                }
                x += step
            }
            y += step
        }
        guard n > 20 else { return nil }
        let mean = lum.reduce(0, +) / n
        let variance = lum.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / n
        guard variance > 0.0005 else {
            dlog("[DDLWidget] wallpaper capture blank (screen-recording permission missing?)")
            return nil
        }
        return (rS / n, gS / n, bS / n)
    }

    private func wallpaperFileFromIndex() -> String? {
        let idx = NSHomeDirectory() + "/Library/Application Support/com.apple.wallpaper/Store/Index.plist"
        guard FileManager.default.fileExists(atPath: idx) else { return nil }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
        task.arguments = ["-convert", "xml1", "-o", "-", idx]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        guard (try? task.run()) != nil else { return nil }
        let xml = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard let dataRe = try? NSRegularExpression(pattern: "<data>([\\s\\S]*?)</data>") else { return nil }
        let ns = xml as NSString
        for m in dataRe.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            let b64 = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "\\s", with: "", options: .regularExpression)
            guard let bytes = Data(base64Encoded: b64),
                  let s = String(data: bytes, encoding: .utf8) else { continue }
            guard let urlRe = try? NSRegularExpression(pattern: "file://[^\\x00\\s\"<]*\\.(?:heic|png|jpe?g|tiff?)") else { continue }
            if let um = urlRe.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
                var p = (s as NSString).substring(with: um.range)
                p = String(p.dropFirst("file://".count)).removingPercentEncoding ?? p
                if FileManager.default.fileExists(atPath: p) { return p }
            }
        }
        return nil
    }

    private func avgColor(of image: NSImage) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        let w = 24, h = 24
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h),
                   from: NSRect(x: 0, y: 0, width: image.size.width, height: image.size.height),
                   operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        var rS: CGFloat = 0, gS: CGFloat = 0, bS: CGFloat = 0, n: CGFloat = 0
        for y in 0..<h {
            for x in 0..<w {
                guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
                rS += c.redComponent; gS += c.greenComponent; bS += c.blueComponent; n += 1
            }
        }
        guard n > 0 else { return nil }
        return (rS / n, gS / n, bS / n)
    }

    private func mix(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat), _ t: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        return (a.0 * (1 - t) + b.0 * t, a.1 * (1 - t) + b.1 * t, a.2 * (1 - t) + b.2 * t)
    }

    private func hex(_ c: (CGFloat, CGFloat, CGFloat)) -> String {
        func v(_ x: CGFloat) -> Int { Int(round(min(max(x, 0), 1) * 255)) }
        return String(format: "#%02x%02x%02x", v(c.0), v(c.1), v(c.2))
    }

    /// 从壁纸均色推导 5 个 CSS 变量（bg/card/ink/sub/line），档位徽章颜色保持语义色不动。
    /// 先把均色的饱和度提起来（绕亮度拉色彩），再往白/黑混，保证壁纸色调肉眼可见。
    private func themeFromAvg(_ avg: (r: CGFloat, g: CGFloat, b: CGFloat)) -> [String: String] {
        func clamp01(_ x: CGFloat) -> CGFloat { min(max(x, 0), 1) }
        let lum = 0.2126 * avg.r + 0.7152 * avg.g + 0.0722 * avg.b
        let k: CGFloat = 1.5
        let a = (clamp01(lum + (avg.r - lum) * k),
                 clamp01(lum + (avg.g - lum) * k),
                 clamp01(lum + (avg.b - lum) * k))
        let white = (CGFloat(1), CGFloat(1), CGFloat(1))
        let black = (CGFloat(0), CGFloat(0), CGFloat(0))
        let gray = (CGFloat(0.55), CGFloat(0.53), CGFloat(0.5))
        if lum < 0.45 {
            let ink = mix(a, white, 0.90)
            return ["bg": hex(mix(a, black, 0.72)),
                    "card": hex(mix(a, black, 0.60)),
                    "ink": hex(ink),
                    "sub": hex(mix(ink, gray, 0.4)),
                    "line": hex(mix(a, white, 0.22))]
        }
        let ink = mix(a, black, 0.74)
        return ["bg": hex(mix(a, white, 0.78)),
                "card": hex(mix(a, white, 0.90)),
                "ink": hex(ink),
                "sub": hex(mix(ink, gray, 0.42)),
                "line": hex(mix(a, white, 0.62))]
    }

    private func applyTheme() {
        guard !themeBusy else { return }
        themeBusy = true
        wallpaperAvg { [weak self] avg in
            guard let self = self else { return }
            self.themeBusy = false
            var theme: [String: String]?
            if let avg = avg {
                theme = self.themeFromAvg(avg)
                dlog("[DDLWidget] theme from screen capture: \(theme ?? [:])")
            } else if let path = self.wallpaperFileFromIndex(),
                      let img = NSImage(contentsOfFile: path),
                      let a = self.avgColor(of: img) {
                dlog("[DDLWidget] theme fallback file: \(path)")
                theme = self.themeFromAvg(a)
            }
            guard let t = theme else {
                dlog("[DDLWidget] theme: wallpaper unavailable, keep default")
                return
            }
            let json = t.map { "\"\($0)\":\"\($1)\"" }.joined(separator: ",")
            self.webView.evaluateJavaScript("window.__setTheme && window.__setTheme({\(json)})") { _, _ in }
        }
    }

}

func dlog(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

// 单实例保护：已有实例在跑时，重复启动（双击 App）的进程退出，只发通知让旧实例把面板带到前台。
// 先重试 2.5s 再下结论，避免 launchd 崩溃重启时旧进程还没注销干净被误判。
var other: NSRunningApplication? = nil
for _ in 0..<5 {
    let me = ProcessInfo.processInfo.processIdentifier
    let list = NSRunningApplication.runningApplications(withBundleIdentifier: "com.user.ddlwidget").filter { $0.processIdentifier != me }
    if let f = list.first { other = f; usleep(500_000) } else { other = nil; break }
}
if let o = other {
    dlog("[DDLWidget] already running (pid \(o.processIdentifier)) → ask it to show panel, exit")
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("com.user.ddlwidget.show"), object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
