import Cocoa
import ApplicationServices
import Foundation

// MARK: - Lock Manager (/tmp/gemini-bridge.lock)

final class DirLock {
    let lockPath = "/tmp/gemini-bridge.lock"
    let staleSeconds: TimeInterval = 90
    private var acquired = false

    func acquire(timeoutSeconds: TimeInterval = 30) throws {
        let fm = FileManager.default
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while true {
            do {
                try fm.createDirectory(atPath: lockPath, withIntermediateDirectories: false, attributes: nil)
                let meta = "\(ProcessInfo.processInfo.processIdentifier)\n\(Date().timeIntervalSince1970)\n"
                try? meta.write(toFile: lockPath + "/owner", atomically: true, encoding: .utf8)
                acquired = true
                return
            } catch {
                // Check if owner process is already dead (avoid 90s wait after crash/SIGKILL)
                var isStale = false
                if let attrs = try? fm.attributesOfItem(atPath: lockPath),
                   let mod = attrs[.modificationDate] as? Date {
                    let age = Date().timeIntervalSince(mod)
                    if age > staleSeconds {
                        isStale = true
                    } else if age > 1.0,
                              let ownerText = try? String(contentsOfFile: lockPath + "/owner", encoding: .utf8),
                              let firstLine = ownerText.split(separator: "\n").first,
                              let pid = pid_t(firstLine.trimmingCharacters(in: .whitespacesAndNewlines)),
                              pid > 0 {
                        if kill(pid, 0) != 0 && errno == ESRCH {
                            isStale = true
                        }
                    }
                }
                if isStale {
                    try? fm.removeItem(atPath: lockPath)
                    continue
                }
                if Date() >= deadline {
                    throw BridgeError.lockTimeout("等待互斥锁超时（\(Int(timeoutSeconds))s），可能有其他任务正在操作 Gemini.app")
                }
                usleep(200_000)
            }
        }
    }

    func release() {
        if acquired {
            try? FileManager.default.removeItem(atPath: lockPath)
            acquired = false
        }
    }

    deinit {
        release()
    }
}

enum BridgeError: Error, LocalizedError {
    case notTrusted
    case appNotRunning
    case noWindow
    case lockTimeout(String)
    case uiNotFound(String)
    case actionFailed(String)
    case invalidArgs(String)

    var errorDescription: String? {
        switch self {
        case .notTrusted: return "未获得 macOS 辅助功能权限（AXIsProcessTrusted=false），请在「系统设置 → 隐私与安全性 → 辅助功能」中允许当前终端或 AI 客户端进程。"
        case .appNotRunning: return "Gemini.app 未运行，请先打开桌面版 Gemini.app。"
        case .noWindow: return "未找到 Gemini.app 主窗口（可能被关闭或最小化）。"
        case .lockTimeout(let m): return m
        case .uiNotFound(let m): return m
        case .actionFailed(let m): return m
        case .invalidArgs(let m): return m
        }
    }
}

// MARK: - AX Helpers (100% mouse-free, background-safe)

func axStr(_ el: AXUIElement, _ attr: String) -> String {
    var val: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success, let v = val {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
    }
    return ""
}

func axBool(_ el: AXUIElement, _ attr: String) -> Bool {
    var val: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success, let n = val as? NSNumber {
        return n.boolValue
    }
    return false
}

func axChildren(_ el: AXUIElement) -> [AXUIElement] {
    var c: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &c) == .success,
       let arr = c as? [AXUIElement] {
        return arr
    }
    return []
}

func axActions(_ el: AXUIElement) -> [String] {
    var names: CFArray?
    if AXUIElementCopyActionNames(el, &names) == .success, let arr = names as? [String] {
        return arr
    }
    return []
}

@discardableResult
func axPress(_ el: AXUIElement) -> AXError {
    return AXUIElementPerformAction(el, kAXPressAction as CFString)
}

@discardableResult
func axCancel(_ el: AXUIElement) -> AXError {
    return AXUIElementPerformAction(el, kAXCancelAction as CFString)
}

@discardableResult
func axSetValue(_ el: AXUIElement, _ text: String) -> AXError {
    return AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, text as CFString)
}

func findFirst(_ el: AXUIElement, depth: Int = 0, maxDepth: Int = 18, skipSidebar: Bool = false, skipMessageTable: Bool = false, _ pred: (AXUIElement) -> Bool) -> AXUIElement? {
    if pred(el) { return el }
    if depth >= maxDepth { return nil }
    if skipSidebar || skipMessageTable {
        let role = axStr(el, kAXRoleAttribute)
        if skipSidebar && (role == "AXOutline" || role == "AXToolbar") { return nil }
        if skipMessageTable && (role == "AXTable" || role == "AXRow") { return nil }
    }
    for c in axChildren(el) {
        if let found = findFirst(c, depth: depth + 1, maxDepth: maxDepth, skipSidebar: skipSidebar, skipMessageTable: skipMessageTable, pred) {
            return found
        }
    }
    return nil
}

func findAll(_ el: AXUIElement, depth: Int = 0, maxDepth: Int = 18, skipSidebar: Bool = false, _ pred: (AXUIElement) -> Bool) -> [AXUIElement] {
    var out: [AXUIElement] = []
    func walk(_ node: AXUIElement, _ d: Int) {
        if pred(node) { out.append(node) }
        if d >= maxDepth { return }
        if skipSidebar && axStr(node, kAXRoleAttribute) == "AXOutline" { return }
        for c in axChildren(node) {
            walk(c, d + 1)
        }
    }
    walk(el, depth)
    return out
}

// MARK: - Frontmost Focus Guard (auto-restore if macOS menu/popover activates Gemini.app)

func currentFrontmostPID() -> pid_t? {
    let sysWide = AXUIElementCreateSystemWide()
    var focusedApp: CFTypeRef?
    if AXUIElementCopyAttributeValue(sysWide, kAXFocusedApplicationAttribute as CFString, &focusedApp) == .success,
       let appObj = focusedApp {
        var pid: pid_t = 0
        if AXUIElementGetPid(appObj as! AXUIElement, &pid) == .success, pid > 0 {
            return pid
        }
    }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier
}

final class FocusGuard {
    let previousPID: pid_t?
    let geminiPID: pid_t

    init(geminiPID: pid_t) {
        self.geminiPID = geminiPID
        if let pid = currentFrontmostPID(), pid != geminiPID {
            self.previousPID = pid
        } else {
            self.previousPID = nil
        }
    }

    func restoreIfNeeded() {
        guard let prevPID = previousPID else { return }
        guard let prevApp = NSRunningApplication(processIdentifier: prevPID), !prevApp.isTerminated else { return }
        // Wait briefly in case macOS NSMenu/popover dismissal activates Gemini.app with slight delay,
        // and fall back to LaunchServices openApplication on macOS 14/15 where cooperative activate()
        // from a background CLI process can be ignored by WindowServer.
        for attempt in 0..<5 {
            if currentFrontmostPID() != geminiPID {
                if attempt == 0 {
                    usleep(80_000)
                    if currentFrontmostPID() != geminiPID {
                        return
                    }
                } else {
                    return
                }
            }
            let prevEl = AXUIElementCreateApplication(prevPID)
            _ = AXUIElementSetAttributeValue(prevEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            var targetWin: CFTypeRef?
            if AXUIElementCopyAttributeValue(prevEl, kAXFocusedWindowAttribute as CFString, &targetWin) != .success {
                _ = AXUIElementCopyAttributeValue(prevEl, kAXMainWindowAttribute as CFString, &targetWin)
            }
            if let winObj = targetWin {
                _ = AXUIElementPerformAction(winObj as! AXUIElement, kAXRaiseAction as CFString)
            }
            if #available(macOS 14.0, *) {
                _ = prevApp.activate()
                if attempt >= 1, let appURL = prevApp.bundleURL {
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    cfg.createsNewApplicationInstance = false
                    NSWorkspace.shared.openApplication(at: appURL, configuration: cfg, completionHandler: nil)
                }
            } else {
                _ = prevApp.activate(options: [.activateIgnoringOtherApps])
            }
            usleep(80_000)
        }
    }
}

// MARK: - Gemini Window Controller

final class GeminiBridge {
    let app: NSRunningApplication
    let appEl: AXUIElement

    init() throws {
        guard AXIsProcessTrusted() else { throw BridgeError.notTrusted }
        if let a = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.GeminiMacOS").first {
            self.app = a
        } else if let a = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "Gemini" }) {
            self.app = a
        } else {
            throw BridgeError.appNotRunning
        }
        self.appEl = AXUIElementCreateApplication(app.processIdentifier)
    }

    func mainWindow() throws -> AXUIElement {
        var wins: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &wins) == .success,
              let arr = wins as? [AXUIElement], !arr.isEmpty else {
            throw BridgeError.noWindow
        }
        if let standard = arr.first(where: { axStr($0, kAXSubroleAttribute) == "AXStandardWindow" }) {
            return standard
        }
        return arr[0]
    }

    func windowTitle(_ win: AXUIElement) -> String {
        return axStr(win, kAXTitleAttribute)
    }

    func currentTaskTitle(_ win: AXUIElement) -> String {
        let wt = windowTitle(win)
        if wt.hasPrefix("Gemini - ") {
            return String(wt.dropFirst("Gemini - ".count))
        }
        return wt
    }

    func dismissOverlays(_ win: AXUIElement) {
        if let pop = findFirst(win, maxDepth: 7, skipSidebar: true, skipMessageTable: true, { axStr($0, kAXRoleAttribute) == "AXPopover" }) {
            axCancel(pop)
            usleep(60_000)
        }
        if let menu = findFirst(win, maxDepth: 7, skipSidebar: true, skipMessageTable: true, { axStr($0, kAXRoleAttribute) == "AXMenu" }) {
            axCancel(menu)
            usleep(60_000)
        }
    }

    func ensureSidebarVisible(_ win: AXUIElement) {
        let convs = findAll(win, maxDepth: 12, { axStr($0, "AXIdentifier").hasPrefix("sidebar.conversation.") })
        if !convs.isEmpty { return }
        if let toggle = findFirst(win, maxDepth: 10, { axStr($0, "AXIdentifier") == "sidebar_toggle" }) {
            axPress(toggle)
            usleep(300_000)
        }
    }

    func listTasks(_ win: AXUIElement, limit: Int = 50) -> [[String: Any]] {
        ensureSidebarVisible(win)
        let cur = currentTaskTitle(win)
        let btns = findAll(win, maxDepth: 12, {
            axStr($0, kAXRoleAttribute) == "AXButton" && axStr($0, "AXIdentifier").hasPrefix("sidebar.conversation.")
        })
        var items: [[String: Any]] = []
        for b in btns.prefix(limit) {
            let id = axStr(b, "AXIdentifier")
            let title = axStr(b, kAXDescriptionAttribute)
            items.append([
                "id": id,
                "title": title,
                "isCurrent": (!cur.isEmpty && title == cur)
            ])
        }
        return items
    }

    func switchToTask(_ win: AXUIElement, query: String) throws -> String {
        let cur = currentTaskTitle(win)
        if !query.isEmpty && (cur.localizedCaseInsensitiveCompare(query) == .orderedSame || cur.localizedCaseInsensitiveContains(query)) {
            return cur
        }
        ensureSidebarVisible(win)
        let btns = findAll(win, maxDepth: 12, {
            axStr($0, kAXRoleAttribute) == "AXButton" && axStr($0, "AXIdentifier").hasPrefix("sidebar.conversation.")
        })
        let target = btns.first(where: { axStr($0, kAXDescriptionAttribute) == query })
            ?? btns.first(where: { axStr($0, kAXDescriptionAttribute).localizedCaseInsensitiveContains(query) })
            ?? btns.first(where: { axStr($0, "AXIdentifier") == query })
        guard let btn = target else {
            throw BridgeError.uiNotFound("侧边栏中未找到匹配任务：「\(query)」")
        }
        let targetTitle = axStr(btn, kAXDescriptionAttribute)
        let err = axPress(btn)
        if err != .success {
            throw BridgeError.actionFailed("点击侧边栏任务「\(targetTitle)」失败（AXError=\(err.rawValue)）")
        }
        for _ in 0..<20 {
            usleep(100_000)
            let nowTitle = currentTaskTitle(win)
            if nowTitle == targetTitle || (!query.isEmpty && nowTitle.localizedCaseInsensitiveContains(query)) {
                break
            }
        }
        usleep(150_000)
        return currentTaskTitle(win)
    }

    func startNewTask(_ win: AXUIElement) throws {
        dismissOverlays(win)
        // Fast path: if already on "新对话" with mode toggle visible, just ensure "任务" mode
        if let assignBtn = findFirst(win, maxDepth: 9, skipSidebar: true, skipMessageTable: true, { axStr($0, "AXIdentifier") == "chat-input-mode-assign" }) {
            _ = axPress(assignBtn)
            usleep(40_000)
            return
        }
        guard let newBtn = findFirst(win, maxDepth: 8, skipSidebar: true, skipMessageTable: true, {
            guard axStr($0, kAXRoleAttribute) == "AXButton" else { return false }
            let d = axStr($0, kAXDescriptionAttribute)
            return d == "发起新对话" || d.localizedCaseInsensitiveContains("new chat")
        }) else {
            throw BridgeError.uiNotFound("未找到「发起新对话」按钮")
        }
        let err = axPress(newBtn)
        if err != .success {
            throw BridgeError.actionFailed("点击「发起新对话」失败（AXError=\(err.rawValue)）")
        }
        var assignBtn: AXUIElement?
        for _ in 0..<40 {
            usleep(25_000)
            if let btn = findFirst(win, maxDepth: 9, skipSidebar: true, skipMessageTable: true, { axStr($0, "AXIdentifier") == "chat-input-mode-assign" }) {
                assignBtn = btn
                break
            }
        }
        // Ensure "任务" mode is selected (not "对话" mode)
        if let btn = assignBtn {
            _ = axPress(btn)
            usleep(40_000)
        }
    }

    func currentModel(_ win: AXUIElement) -> String {
        if let mBtn = findFirst(win, maxDepth: 9, skipSidebar: true, skipMessageTable: true, { axStr($0, "AXIdentifier") == "tab_stop_model_selector" }) {
            return axStr(mBtn, kAXDescriptionAttribute)
        }
        return ""
    }

    func ensureModel(_ win: AXUIElement, desired: String) throws -> String {
        guard let mBtn = findFirst(win, maxDepth: 9, skipSidebar: true, skipMessageTable: true, { axStr($0, "AXIdentifier") == "tab_stop_model_selector" }) else {
            throw BridgeError.uiNotFound("未找到模型选择器（tab_stop_model_selector）")
        }
        let curDesc = axStr(mBtn, kAXDescriptionAttribute)
        if curDesc.localizedCaseInsensitiveContains(desired) {
            return curDesc
        }
        let focusGuard = FocusGuard(geminiPID: app.processIdentifier)
        defer { focusGuard.restoreIfNeeded() }
        _ = axPress(mBtn)
        var popover: AXUIElement?
        for _ in 0..<15 {
            usleep(100_000)
            if let p = findFirst(win, maxDepth: 10, skipSidebar: true, { axStr($0, kAXRoleAttribute) == "AXPopover" }) {
                popover = p
                break
            }
        }
        guard let pop = popover else {
            throw BridgeError.uiNotFound("点击模型选择器后未弹出模型菜单")
        }
        let targetBtn = findFirst(pop, maxDepth: 10, {
            axStr($0, kAXRoleAttribute) == "AXButton" &&
            (axStr($0, kAXDescriptionAttribute).localizedCaseInsensitiveContains(desired) ||
             axStr($0, kAXTitleAttribute).localizedCaseInsensitiveContains(desired))
        })
        guard let btn = targetBtn else {
            axCancel(pop)
            throw BridgeError.uiNotFound("模型菜单中未找到「\(desired)」")
        }
        _ = axPress(btn)
        usleep(250_000)
        let after = currentModel(win)
        if !after.localizedCaseInsensitiveContains(desired) {
            throw BridgeError.actionFailed("切换模型为「\(desired)」后校验失败，当前为：\(after)")
        }
        return after
    }

    func currentFolder(_ win: AXUIElement) -> String? {
        // When a folder is attached, there is a "移除" / "Remove" button right next to the folder pill button
        if let rmBtn = findFirst(win, maxDepth: 14, skipSidebar: true, {
            guard axStr($0, kAXRoleAttribute) == "AXButton" else { return false }
            let d = axStr($0, kAXDescriptionAttribute)
            return d == "移除" || d.localizedCaseInsensitiveCompare("Remove") == .orderedSame
        }) {
            var parentRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(rmBtn, kAXParentAttribute as CFString, &parentRef) == .success,
               let parent = parentRef {
                let siblings = axChildren(parent as! AXUIElement)
                if let idx = siblings.firstIndex(where: { CFEqual($0, rmBtn) }), idx + 1 < siblings.count {
                    let next = siblings[idx + 1]
                    if axStr(next, kAXRoleAttribute) == "AXButton" {
                        let d = axStr(next, kAXDescriptionAttribute)
                        if !d.isEmpty && d != "共享屏幕" && d != "附加" && d != "Share screen" && d != "Attach" {
                            return d
                        }
                    }
                }
            }
        }
        return nil
    }

    func selectFolder(_ win: AXUIElement, folderQuery: String) throws -> String {
        let cleanQuery = (folderQuery as NSString).lastPathComponent
        if let cur = currentFolder(win),
           cur.localizedCaseInsensitiveCompare(cleanQuery) == .orderedSame || cur.localizedCaseInsensitiveCompare(folderQuery) == .orderedSame {
            return cur
        }
        guard let fBtn = findFirst(win, maxDepth: 14, skipSidebar: true, {
            guard axStr($0, kAXRoleAttribute) == "AXButton" else { return false }
            let d = axStr($0, kAXDescriptionAttribute)
            return d == "文件夹" || d.localizedCaseInsensitiveCompare("Folder") == .orderedSame || d.localizedCaseInsensitiveCompare("Folders") == .orderedSame
        }) else {
            // If a different folder is already attached, check if we can click it or remove it first
            if let rmBtn = findFirst(win, maxDepth: 14, skipSidebar: true, {
                guard axStr($0, kAXRoleAttribute) == "AXButton" else { return false }
                let d = axStr($0, kAXDescriptionAttribute)
                return d == "移除" || d.localizedCaseInsensitiveCompare("Remove") == .orderedSame
            }) {
                _ = axPress(rmBtn)
                usleep(250_000)
                return try selectFolder(win, folderQuery: folderQuery)
            }
            throw BridgeError.uiNotFound("未找到「文件夹」选择按钮（已有对话可能不支持中途更换文件夹）")
        }

        let focusGuard = FocusGuard(geminiPID: app.processIdentifier)
        defer { focusGuard.restoreIfNeeded() }

        // Open modal NSMenu asynchronously so we don't block 6s on AXPress timeout
        DispatchQueue.global().async {
            _ = axPress(fBtn)
        }
        var menu: AXUIElement?
        for _ in 0..<25 {
            usleep(100_000)
            if let m = findFirst(win, maxDepth: 10, skipSidebar: true, { axStr($0, kAXRoleAttribute) == "AXMenu" }) {
                menu = m
                break
            }
        }
        guard let m = menu else {
            throw BridgeError.uiNotFound("点击「文件夹」按钮后未弹出文件夹菜单")
        }

        func findFolderItem(in menuEl: AXUIElement) -> AXUIElement? {
            let items = findAll(menuEl, maxDepth: 10, {
                axStr($0, kAXRoleAttribute) == "AXMenuItem" && !axStr($0, kAXTitleAttribute).isEmpty && axStr($0, "AXIdentifier") != "performAction"
            })
            return items.first(where: { axStr($0, kAXTitleAttribute).localizedCaseInsensitiveCompare(cleanQuery) == .orderedSame })
                ?? items.first(where: { axStr($0, kAXValueAttribute).localizedCaseInsensitiveContains(folderQuery) })
                ?? items.first(where: { axStr($0, kAXTitleAttribute).localizedCaseInsensitiveContains(cleanQuery) })
        }

        var targetItem = findFolderItem(in: m)
        if targetItem == nil {
            // Try typing in the search field inside the menu
            if let searchField = findFirst(m, maxDepth: 8, { axStr($0, kAXRoleAttribute) == "AXTextField" }) {
                _ = axSetValue(searchField, cleanQuery)
                usleep(300_000)
                targetItem = findFolderItem(in: m)
            }
        }

        guard let item = targetItem else {
            axCancel(m)
            throw BridgeError.uiNotFound("文件夹列表中未找到「\(folderQuery)」，请先在 Gemini.app 文件夹菜单中「添加新文件夹…」一次。")
        }

        let chosenTitle = axStr(item, kAXTitleAttribute)
        let err = axPress(item)
        if err != .success {
            axCancel(m)
            throw BridgeError.actionFailed("选中文件夹「\(chosenTitle)」失败（AXError=\(err.rawValue)）")
        }
        // Verify pill appeared
        for _ in 0..<15 {
            usleep(100_000)
            if let cur = currentFolder(win), cur == chosenTitle {
                return cur
            }
            if findFirst(win, maxDepth: 14, skipSidebar: true, {
                axStr($0, kAXRoleAttribute) == "AXButton" && axStr($0, kAXDescriptionAttribute) == chosenTitle
            }) != nil {
                return chosenTitle
            }
        }
        return chosenTitle
    }

    func findComposerTextArea(_ win: AXUIElement) -> AXUIElement? {
        if let direct = findFirst(win, maxDepth: 10, skipSidebar: true, skipMessageTable: true, {
            guard axStr($0, kAXRoleAttribute) == "AXTextArea" else { return false }
            let d = axStr($0, kAXDescriptionAttribute)
            return d == "分配任务" || d == "接下来做什么？" || d.contains("Gemini") || d.contains("任务") || d.contains("问")
        }) {
            return direct
        }
        let areas = findAll(win, maxDepth: 12, skipSidebar: true, { axStr($0, kAXRoleAttribute) == "AXTextArea" })
        return areas.first(where: { !axStr($0, kAXValueAttribute).contains("已为本次任务备份") })
    }

    // MARK: - Conversation Extraction & State Inspection

    struct Turn {
        let role: String // "user" or "assistant"
        let text: String
        let hasCopyButton: Bool
        let hasImages: Bool
        let summary: String
    }

    func extractTurns(_ win: AXUIElement) -> [Turn] {
        let rows = findAll(win, maxDepth: 16, skipSidebar: true, {
            axStr($0, kAXRoleAttribute) == "AXRow" && axStr($0, kAXSubroleAttribute) == "AXTableRow"
        })
        var turns: [Turn] = []
        for row in rows {
            // Check assistant markers FIRST (because some assistant replies also contain an AXHeading action summary)
            let hasCopy = findFirst(row, maxDepth: 8, { axStr($0, "AXIdentifier") == "copy-button" }) != nil
            let hasThumb = findFirst(row, maxDepth: 8, { axStr($0, "AXIdentifier").hasPrefix("thumb-up") }) != nil
            let buttons = findAll(row, maxDepth: 8, { axStr($0, kAXRoleAttribute) == "AXButton" })
            let hasRichCard = buttons.contains(where: { axStr($0, "AXIdentifier").contains("rich_image_card") })
            let statics = findAll(row, maxDepth: 8, { axStr($0, kAXRoleAttribute) == "AXStaticText" })
            let hasReplyText = statics.contains(where: {
                let t = !axStr($0, kAXDescriptionAttribute).isEmpty ? axStr($0, kAXDescriptionAttribute) : axStr($0, kAXValueAttribute)
                return !t.isEmpty && t != "info" && !t.contains("Gemini 是一款 AI 工具")
            })

            // Pure user prompt row: has AXHeading and NO assistant markers
            if !hasCopy && !hasThumb && !hasRichCard && !hasReplyText {
                if let heading = findFirst(row, maxDepth: 6, { axStr($0, kAXRoleAttribute) == "AXHeading" }) {
                    let q = axStr(heading, kAXDescriptionAttribute)
                    if !q.isEmpty {
                        turns.append(Turn(role: "user", text: q, hasCopyButton: false, hasImages: false, summary: ""))
                        continue
                    }
                }
            }

            // Collect collapsible thought summary or heading summary if any
            var summary = ""
            for b in buttons {
                let v = axStr(b, kAXValueAttribute)
                if v == "已收起" || v == "已展开" {
                    summary = axStr(b, kAXDescriptionAttribute)
                }
            }
            if summary.isEmpty, let heading = findFirst(row, maxDepth: 6, { axStr($0, kAXRoleAttribute) == "AXHeading" }) {
                summary = axStr(heading, kAXDescriptionAttribute)
            }

            // Rich image card button contains full markdown in desc
            var texts: [String] = []
            var hasImages = false
            for b in buttons {
                let bid = axStr(b, "AXIdentifier")
                if bid.contains("rich_image_card") {
                    hasImages = true
                    let d = axStr(b, kAXDescriptionAttribute)
                    if !d.isEmpty { texts.append(d) }
                }
            }
            // Static text blocks in reply
            for st in statics {
                let d = axStr(st, kAXDescriptionAttribute)
                let v = axStr(st, kAXValueAttribute)
                let t = !d.isEmpty ? d : v
                if t.isEmpty || t == "info" || t.contains("Gemini 是一款 AI 工具") { continue }
                // Avoid duplicating text already inside rich_image_card
                if !texts.contains(where: { $0.contains(t) }) {
                    texts.append(t)
                }
            }
            // Also check AXTextArea inside reply rows (some markdown/code blocks use AXTextArea)
            let tas = findAll(row, maxDepth: 8, { axStr($0, kAXRoleAttribute) == "AXTextArea" })
            for ta in tas {
                let v = axStr(ta, kAXValueAttribute)
                if v.isEmpty || v.contains("已为本次任务备份") { continue }
                if !texts.contains(where: { $0.contains(v) }) {
                    texts.append(v)
                }
            }

            let joined = texts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty || hasCopy || hasThumb {
                turns.append(Turn(role: "assistant", text: joined, hasCopyButton: hasCopy || hasThumb, hasImages: hasImages, summary: summary))
            }
        }
        return turns
    }

    func isGenerating(_ win: AXUIElement) -> Bool {
        // Look for "停止回答" / "停止" / stop_button (avoid matching tab_stop_*)
        let stop = findFirst(win, maxDepth: 16, skipSidebar: true, {
            let role = axStr($0, kAXRoleAttribute)
            if role != "AXButton" { return false }
            let id = axStr($0, "AXIdentifier").lowercased()
            let desc = axStr($0, kAXDescriptionAttribute)
            let title = axStr($0, kAXTitleAttribute)
            let idMatch = (id == "stop_button" || id == "stop-button" || id == "stopbutton" || id.hasPrefix("stop_"))
            return idMatch || desc.contains("停止回答") || desc == "停止" || title.contains("停止回答") || desc.lowercased().contains("stop responding")
        })
        return stop != nil
    }

    // MARK: - Clarification & Permission Popup Detection

    func detectClarification(_ win: AXUIElement) -> [String: Any]? {
        guard let group = findFirst(win, maxDepth: 16, skipSidebar: true, {
            let desc = axStr($0, kAXDescriptionAttribute)
            return desc.contains("澄清性问题") || desc.contains("Clarifying question")
        }) else {
            return nil
        }

        func readCurrentPage(_ g: AXUIElement) -> [String: Any] {
            var texts: [String] = []
            for st in findAll(g, maxDepth: 10, { axStr($0, kAXRoleAttribute) == "AXStaticText" || axStr($0, kAXRoleAttribute) == "AXHeading" }) {
                let t = !axStr(st, kAXValueAttribute).isEmpty ? axStr(st, kAXValueAttribute) : axStr(st, kAXDescriptionAttribute)
                if !t.isEmpty && !texts.contains(t) { texts.append(t) }
            }
            var options: [[String: Any]] = []
            var navButtons: [String] = []
            for b in findAll(g, maxDepth: 10, {
                let r = axStr($0, kAXRoleAttribute)
                return r == "AXButton" || r == "AXCheckBox" || r == "AXRadioButton"
            }) {
                let role = axStr(b, kAXRoleAttribute)
                let title = axStr(b, kAXTitleAttribute)
                let desc = axStr(b, kAXDescriptionAttribute)
                let val = axStr(b, kAXValueAttribute)
                let label = !desc.isEmpty ? desc : title
                if label.isEmpty { continue }
                if label == "上一个问题" || label == "下一个问题" || label == "提交" || label == "跳过" {
                    navButtons.append(label)
                } else {
                    options.append([
                        "index": options.count + 1,
                        "role": role,
                        "label": label,
                        "selected": (val == "1" || val == "已选中")
                    ])
                }
            }
            return [
                "texts": texts,
                "options": options,
                "navButtons": navButtons
            ]
        }

        // Collect all pages by stepping through "下一个问题", then return to first page
        var pages: [[String: Any]] = []
        var stepsForward = 0
        while stepsForward < 10 {
            pages.append(readCurrentPage(group))
            guard let nextBtn = findFirst(group, maxDepth: 10, {
                axStr($0, kAXRoleAttribute) == "AXButton" &&
                (axStr($0, kAXDescriptionAttribute) == "下一个问题" || axStr($0, kAXTitleAttribute) == "下一个问题") &&
                axBool($0, kAXEnabledAttribute)
            }) else {
                break
            }
            _ = axPress(nextBtn)
            usleep(250_000)
            stepsForward += 1
        }
        // Step back to question 1
        for _ in 0..<stepsForward {
            if let prevBtn = findFirst(group, maxDepth: 10, {
                axStr($0, kAXRoleAttribute) == "AXButton" &&
                (axStr($0, kAXDescriptionAttribute) == "上一个问题" || axStr($0, kAXTitleAttribute) == "上一个问题")
            }) {
                _ = axPress(prevBtn)
                usleep(180_000)
            }
        }
        return [
            "questionCount": pages.count,
            "questions": pages
        ]
    }

    struct PermissionPrompt {
        let contextText: String
        let allowButton: AXUIElement
        let allowLabel: String
        let isDangerous: Bool
        let dangerReason: String
    }

    func detectPermissionPrompt(_ win: AXUIElement) -> PermissionPrompt? {
        // Look for in-window confirmation buttons like 允许 / 始终允许 / 同意 / Allow / Approve / Run
        let allowLabels = ["允许", "始终允许", "同意", "允许一次", "批准", "Allow", "Always Allow", "Approve"]
        let dangerKeywords = ["删除", "移除", "清空", "rm -rf", "delete", "remove", "drop", "合并", "merge", "发布", "publish", "deploy", "对外发送", "发送邮件", "send email", "支付", "付款", "购买", "pay", "purchase"]

        let buttons = findAll(win, maxDepth: 16, skipSidebar: true, {
            axStr($0, kAXRoleAttribute) == "AXButton"
        })
        for b in buttons {
            let desc = axStr(b, kAXDescriptionAttribute)
            let title = axStr(b, kAXTitleAttribute)
            let label = !title.isEmpty ? title : desc
            guard allowLabels.contains(where: { label.localizedCaseInsensitiveCompare($0) == .orderedSame }) else {
                continue
            }
            // Read surrounding parent text to judge safety
            var context = ""
            var cur: AXUIElement = b
            for _ in 0..<3 {
                var pRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(cur, kAXParentAttribute as CFString, &pRef) == .success, let p = pRef {
                    cur = p as! AXUIElement
                }
            }
            let statics = findAll(cur, maxDepth: 6, { axStr($0, kAXRoleAttribute) == "AXStaticText" || axStr($0, kAXRoleAttribute) == "AXTextArea" })
            context = statics.map { !axStr($0, kAXValueAttribute).isEmpty ? axStr($0, kAXValueAttribute) : axStr($0, kAXDescriptionAttribute) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")

            let lower = context.lowercased()
            let hitDanger = dangerKeywords.first(where: { lower.contains($0.lowercased()) })
            return PermissionPrompt(
                contextText: context,
                allowButton: b,
                allowLabel: label,
                isDangerous: hitDanger != nil,
                dangerReason: hitDanger ?? ""
            )
        }
        return nil
    }

    // MARK: - Actions: Send & Choose

    func send(message: String, task: String?, isNew: Bool, folder: String?, model: String) throws -> [String: Any] {
        let t0 = Date()
        let focusGuard = FocusGuard(geminiPID: app.processIdentifier)
        defer { focusGuard.restoreIfNeeded() }
        let win = try mainWindow()
        dismissOverlays(win)

        var routeMode = "current"
        if isNew {
            try startNewTask(win)
            routeMode = "new"
        } else if let t = task, !t.isEmpty {
            _ = try switchToTask(win, query: t)
            routeMode = "existing"
        }

        let confirmedModel = try ensureModel(win, desired: model)

        var confirmedFolder = currentFolder(win) ?? ""
        if let f = folder, !f.isEmpty {
            confirmedFolder = try selectFolder(win, folderQuery: f)
        }

        let turnsBefore = isNew ? 0 : extractTurns(win).count

        guard let ta = findComposerTextArea(win) else {
            throw BridgeError.uiNotFound("未找到 Gemini.app 输入框（AXTextArea）")
        }

        let setErr = axSetValue(ta, message)
        if setErr != .success {
            throw BridgeError.actionFailed("向输入框写入内容失败（AXError=\(setErr.rawValue)）")
        }

        // Wait briefly for send_button to appear & enable
        var sendBtn: AXUIElement?
        for _ in 0..<30 {
            usleep(25_000)
            if let sb = findFirst(win, maxDepth: 9, skipSidebar: true, skipMessageTable: true, {
                axStr($0, "AXIdentifier") == "send_button" ||
                (axStr($0, kAXRoleAttribute) == "AXButton" && axStr($0, kAXDescriptionAttribute) == "提交")
            }) {
                sendBtn = sb
                break
            }
        }
        guard let sb = sendBtn else {
            throw BridgeError.uiNotFound("写入消息后未找到发送按钮（send_button）")
        }

        let pressErr = axPress(sb)
        if pressErr != .success {
            throw BridgeError.actionFailed("点击发送按钮失败（AXError=\(pressErr.rawValue)）")
        }

        // Brief pause for submission to register
        usleep(150_000)
        let afterTitle = currentTaskTitle(win)
        let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)

        return [
            "ok": true,
            "route": routeMode,
            "windowTitle": windowTitle(win),
            "taskTitle": afterTitle,
            "model": confirmedModel,
            "folder": confirmedFolder,
            "turnsBefore": turnsBefore,
            "elapsedMs": elapsedMs
        ]
    }

    func pollOnce(task: String?, minTurns: Int, autoAllowSafe: Bool) throws -> [String: Any] {
        let win = try mainWindow()
        dismissOverlays(win)
        if let t = task, !t.isEmpty, t != "新对话", t.localizedCaseInsensitiveCompare("New chat") != .orderedSame {
            let cur = currentTaskTitle(win)
            let matchesCurrent = !cur.isEmpty && (
                cur.localizedCaseInsensitiveCompare(t) == .orderedSame ||
                cur.localizedCaseInsensitiveContains(t) ||
                t.localizedCaseInsensitiveContains(cur)
            )
            if !matchesCurrent {
                _ = try switchToTask(win, query: t)
            }
        }

        var autoAllowed: [String] = []
        if let perm = detectPermissionPrompt(win) {
            if perm.isDangerous || !autoAllowSafe {
                return [
                    "ok": true,
                    "status": "permission_blocked",
                    "taskTitle": currentTaskTitle(win),
                    "allowLabel": perm.allowLabel,
                    "context": perm.contextText,
                    "dangerReason": perm.dangerReason
                ]
            } else {
                let focusGuard = FocusGuard(geminiPID: app.processIdentifier)
                _ = axPress(perm.allowButton)
                autoAllowed.append("\(perm.allowLabel): \(perm.contextText.prefix(120))")
                usleep(300_000)
                focusGuard.restoreIfNeeded()
            }
        }

        if let clar = detectClarification(win) {
            return [
                "ok": true,
                "status": "clarification",
                "taskTitle": currentTaskTitle(win),
                "clarification": clar,
                "autoAllowed": autoAllowed
            ]
        }

        let generating = isGenerating(win)
        let turns = extractTurns(win)
        let lastAssistant = turns.last(where: { $0.role == "assistant" })
        let lastUser = turns.last(where: { $0.role == "user" })
        let lastTurnIsAssistant = (turns.last?.role == "assistant")

        let isDone = !generating &&
            turns.count >= minTurns &&
            lastTurnIsAssistant &&
            (lastAssistant?.hasCopyButton == true || !(lastAssistant?.text.isEmpty ?? true))

        return [
            "ok": true,
            "status": isDone ? "done" : "running",
            "generating": generating,
            "taskTitle": currentTaskTitle(win),
            "model": currentModel(win),
            "folder": currentFolder(win) ?? "",
            "turnCount": turns.count,
            "minTurns": minTurns,
            "lastUser": lastUser?.text ?? "",
            "reply": lastAssistant?.text ?? "",
            "replySummary": lastAssistant?.summary ?? "",
            "hasImages": lastAssistant?.hasImages ?? false,
            "hasCopyButton": lastAssistant?.hasCopyButton ?? false,
            "autoAllowed": autoAllowed
        ]
    }

    func choose(task: String?, picks: [String], skip: Bool, submit: Bool) throws -> [String: Any] {
        let focusGuard = FocusGuard(geminiPID: app.processIdentifier)
        defer { focusGuard.restoreIfNeeded() }
        let win = try mainWindow()
        dismissOverlays(win)
        if let t = task, !t.isEmpty {
            _ = try switchToTask(win, query: t)
        }
        guard let group = findFirst(win, maxDepth: 16, skipSidebar: true, {
            let desc = axStr($0, kAXDescriptionAttribute)
            return desc.contains("澄清性问题") || desc.contains("Clarifying question")
        }) else {
            throw BridgeError.uiNotFound("当前任务窗口中未找到澄清性问题卡片")
        }

        if skip {
            guard let skipBtn = findFirst(group, maxDepth: 10, {
                axStr($0, kAXRoleAttribute) == "AXButton" &&
                (axStr($0, kAXDescriptionAttribute) == "跳过" || axStr($0, kAXTitleAttribute) == "跳过")
            }) else {
                throw BridgeError.uiNotFound("未找到「跳过」按钮")
            }
            _ = axPress(skipBtn)
            usleep(250_000)
            return ["ok": true, "action": "skipped", "taskTitle": currentTaskTitle(win)]
        }

        var clicked: [String] = []
        // picks can be per-page separated by ";" and within a page separated by ","
        // e.g. "1,3;2" means page 1 pick #1 & #3, next page, page 2 pick #2
        for (pageIdx, pageSpec) in picks.enumerated() {
            if pageIdx > 0 {
                if let nextBtn = findFirst(group, maxDepth: 10, {
                    axStr($0, kAXRoleAttribute) == "AXButton" &&
                    (axStr($0, kAXDescriptionAttribute) == "下一个问题" || axStr($0, kAXTitleAttribute) == "下一个问题")
                }) {
                    _ = axPress(nextBtn)
                    usleep(250_000)
                }
            }
            let optionButtons = findAll(group, maxDepth: 10, {
                let r = axStr($0, kAXRoleAttribute)
                if r != "AXButton" && r != "AXCheckBox" && r != "AXRadioButton" { return false }
                let label = !axStr($0, kAXDescriptionAttribute).isEmpty ? axStr($0, kAXDescriptionAttribute) : axStr($0, kAXTitleAttribute)
                return !label.isEmpty && label != "上一个问题" && label != "下一个问题" && label != "提交" && label != "跳过"
            })
            let items = pageSpec.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            for item in items where !item.isEmpty {
                var btn: AXUIElement?
                if let idx = Int(item), idx >= 1, idx <= optionButtons.count {
                    btn = optionButtons[idx - 1]
                } else {
                    btn = optionButtons.first(where: {
                        axStr($0, kAXDescriptionAttribute).localizedCaseInsensitiveContains(item) ||
                        axStr($0, kAXTitleAttribute).localizedCaseInsensitiveContains(item)
                    })
                }
                if let b = btn {
                    _ = axPress(b)
                    let lbl = !axStr(b, kAXDescriptionAttribute).isEmpty ? axStr(b, kAXDescriptionAttribute) : axStr(b, kAXTitleAttribute)
                    clicked.append("Q\(pageIdx + 1): \(lbl)")
                    usleep(180_000)
                }
            }
        }

        var submitted = false
        if submit {
            if let subBtn = findFirst(group, maxDepth: 10, {
                axStr($0, kAXRoleAttribute) == "AXButton" &&
                (axStr($0, kAXDescriptionAttribute) == "提交" || axStr($0, kAXTitleAttribute) == "提交")
            }) {
                _ = axPress(subBtn)
                submitted = true
                usleep(300_000)
            }
        }

        return [
            "ok": true,
            "taskTitle": currentTaskTitle(win),
            "clicked": clicked,
            "submitted": submitted
        ]
    }
}

// MARK: - CLI Entrypoint

func printJSON(_ obj: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
       let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

func usage() -> String {
    return """
    gemini-bridge — macOS 原生辅助功能 Gemini.app 静默桥接工具（零鼠标抢占）

    用法:
      gemini-bridge status
      gemini-bridge list [--limit 30]
      gemini-bridge ask (--message <文本> | --message-file <路径>) [--new | --task <标题>] [--folder <目录名>] [--model Neon] [--wait 120] [--interval 3] [--no-auto-allow]
      gemini-bridge send (--message <文本> | --message-file <路径>) [--new | --task <标题>] [--folder <目录名>] [--model Neon]
      gemini-bridge poll [--task <标题>] [--min-turns 0] [--wait <秒>] [--interval 3] [--no-auto-allow]
      gemini-bridge choose [--task <标题>] (--answers "1,3;2" | --skip) [--no-submit]
    """
}

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args[0] == "-h" || args[0] == "--help" {
    print(usage())
    exit(0)
}

let cmd = args[0]
func argVal(_ flag: String) -> String? {
    if let i = args.firstIndex(of: flag), i + 1 < args.count {
        return args[i + 1]
    }
    return nil
}
func hasFlag(_ flag: String) -> Bool {
    return args.contains(flag)
}

do {
    switch cmd {
    case "status":
        let lock = DirLock()
        try lock.acquire(timeoutSeconds: 15)
        defer { lock.release() }
        let bridge = try GeminiBridge()
        let win = try bridge.mainWindow()
        let turns = bridge.extractTurns(win)
        printJSON([
            "ok": true,
            "pid": bridge.app.processIdentifier,
            "windowTitle": bridge.windowTitle(win),
            "taskTitle": bridge.currentTaskTitle(win),
            "model": bridge.currentModel(win),
            "folder": bridge.currentFolder(win) ?? "",
            "turnCount": turns.count,
            "generating": bridge.isGenerating(win),
            "hasClarification": bridge.detectClarification(win) != nil,
            "hasPermissionPrompt": bridge.detectPermissionPrompt(win) != nil
        ])

    case "list":
        let limit = Int(argVal("--limit") ?? "30") ?? 30
        let lock = DirLock()
        try lock.acquire(timeoutSeconds: 15)
        defer { lock.release() }
        let bridge = try GeminiBridge()
        let win = try bridge.mainWindow()
        let tasks = bridge.listTasks(win, limit: limit)
        printJSON([
            "ok": true,
            "currentTask": bridge.currentTaskTitle(win),
            "model": bridge.currentModel(win),
            "folder": bridge.currentFolder(win) ?? "",
            "count": tasks.count,
            "tasks": tasks
        ])

    case "ask":
        var msg = argVal("--message") ?? ""
        if let f = argVal("--message-file") {
            msg = try String(contentsOfFile: f, encoding: .utf8)
        }
        if msg.isEmpty {
            throw BridgeError.invalidArgs("必须提供 --message 或 --message-file")
        }
        let task = argVal("--task")
        let isNew = hasFlag("--new") || (task == nil)
        let folder = argVal("--folder")
        let model = argVal("--model") ?? "Neon"
        let waitSec = Int(argVal("--wait") ?? "120") ?? 120
        let intervalSec = max(2, Int(argVal("--interval") ?? "3") ?? 3)
        let autoAllow = !hasFlag("--no-auto-allow")

        // 1. Acquire lock, send, release lock immediately
        let sendRes: [String: Any]
        do {
            let lock = DirLock()
            try lock.acquire(timeoutSeconds: 30)
            defer { lock.release() }
            let bridge = try GeminiBridge()
            sendRes = try bridge.send(message: msg, task: task, isNew: isNew, folder: folder, model: model)
        }
        let sendElapsedMs = sendRes["elapsedMs"] as? Int ?? 0
        let turnsBefore = sendRes["turnsBefore"] as? Int ?? 0
        // For new tasks, Gemini.app initially shows "新对话" or a truncated prefix of the user prompt
        // before renaming the window to the AI-generated title 1-5s later. Avoid locking onto a
        // transient placeholder/prompt-prefix title that would fail sidebar lookup on the next poll.
        func isTransientTitle(_ title: String, message: String) -> Bool {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "新对话" || trimmed.localizedCaseInsensitiveCompare("New chat") == .orderedSame {
                return true
            }
            let cleanTitle = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "….")).trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanMsg = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTitle.isEmpty && cleanMsg.hasPrefix(cleanTitle) && cleanMsg.count > cleanTitle.count {
                return true
            }
            return false
        }
        var trackTitle: String? = isNew ? nil : ((sendRes["taskTitle"] as? String) ?? task)
        if !isNew, let t = trackTitle, isTransientTitle(t, message: msg) {
            trackTitle = task
        }
        // Each Q&A adds 1 user turn + 1 assistant turn (= +2 turns)
        let minTurns = turnsBefore + 2

        // 2. Poll until done / popup / timeout (lock held only during brief check)
        let deadline = Date().addingTimeInterval(TimeInterval(waitSec))
        sleep(2)
        while true {
            let lock = DirLock()
            try lock.acquire(timeoutSeconds: 20)
            var res: [String: Any]
            do {
                let bridge = try GeminiBridge()
                res = try bridge.pollOnce(task: trackTitle, minTurns: minTurns, autoAllowSafe: autoAllow)
                lock.release()
            } catch {
                lock.release()
                throw error
            }
            if let updatedTitle = res["taskTitle"] as? String, !isTransientTitle(updatedTitle, message: msg) {
                trackTitle = updatedTitle
            }
            res["sendElapsedMs"] = sendElapsedMs
            res["route"] = sendRes["route"] ?? (isNew ? "new" : "existing")
            res["expectedMinTurns"] = minTurns
            let status = res["status"] as? String ?? "running"
            if status != "running" || waitSec <= 0 || Date() >= deadline {
                printJSON(res)
                break
            }
            sleep(UInt32(intervalSec))
        }

    case "send":
        var msg = argVal("--message") ?? ""
        if let f = argVal("--message-file") {
            msg = try String(contentsOfFile: f, encoding: .utf8)
        }
        if msg.isEmpty {
            throw BridgeError.invalidArgs("必须提供 --message 或 --message-file")
        }
        let task = argVal("--task")
        let isNew = hasFlag("--new") || (task == nil)
        let folder = argVal("--folder")
        let model = argVal("--model") ?? "Neon"

        let lock = DirLock()
        try lock.acquire(timeoutSeconds: 30)
        defer { lock.release() }
        let bridge = try GeminiBridge()
        let res = try bridge.send(message: msg, task: task, isNew: isNew, folder: folder, model: model)
        printJSON(res)

    case "poll":
        let task = argVal("--task")
        let minTurns = Int(argVal("--min-turns") ?? "0") ?? 0
        let waitSec = Int(argVal("--wait") ?? "0") ?? 0
        let intervalSec = max(2, Int(argVal("--interval") ?? "3") ?? 3)
        let autoAllow = !hasFlag("--no-auto-allow")
        let deadline = Date().addingTimeInterval(TimeInterval(waitSec))

        while true {
            let lock = DirLock()
            try lock.acquire(timeoutSeconds: 20)
            let res: [String: Any]
            do {
                let bridge = try GeminiBridge()
                res = try bridge.pollOnce(task: task, minTurns: minTurns, autoAllowSafe: autoAllow)
                lock.release()
            } catch {
                lock.release()
                throw error
            }
            let status = res["status"] as? String ?? "running"
            if status != "running" || waitSec <= 0 || Date() >= deadline {
                printJSON(res)
                break
            }
            sleep(UInt32(intervalSec))
        }

    case "choose":
        let task = argVal("--task")
        let skip = hasFlag("--skip")
        let submit = !hasFlag("--no-submit")
        let ansStr = argVal("--answers") ?? ""
        if !skip && ansStr.isEmpty {
            throw BridgeError.invalidArgs("必须提供 --answers（如 \"1,3;2\"）或 --skip")
        }
        let picks = ansStr.split(separator: ";").map { String($0) }
        let lock = DirLock()
        try lock.acquire(timeoutSeconds: 20)
        defer { lock.release() }
        let bridge = try GeminiBridge()
        let res = try bridge.choose(task: task, picks: picks, skip: skip, submit: submit)
        printJSON(res)

    default:
        throw BridgeError.invalidArgs("未知子命令：\(cmd)\n\(usage())")
    }
} catch {
    printJSON([
        "ok": false,
        "error": error.localizedDescription
    ])
    exit(1)
}
