// mac_ui_helper: the macOS side of the LLM click executor (#164). Compiled on demand by mac_ui.py.
//
//   observe [maxElements]      frontmost window + Accessibility (AX) elements as JSON
//   front                      frontmost app + window title as JSON
//   ocr-screen x y w h         capture that screen rect in memory and OCR it (Apple Vision, on-device)
//   ocr-file path              OCR an image or PDF (first page) from disk
//   click x y [left|right] [1|2]   type <text> [clear] [submit]   hotkey k1+k2   scroll dir amount
//
// Pixels never leave this process: ocr-screen prints only boxes + text. Coordinates are global display
// points (top-left origin of the main display), the same space AX, CGEvent and the Python side use.
import AppKit
import ApplicationServices
import Foundation
import ScreenCaptureKit
import Vision

func emit(_ obj: Any) {
    let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

func fail(_ msg: String, code: String = "error") -> Never {
    emit(["error": msg, "code": code])
    exit(2)
}

// MARK: - frontmost app / window

func mainScreenSize() -> (Int, Int) {
    let b = CGDisplayBounds(CGMainDisplayID())
    return (Int(b.width), Int(b.height))
}

func axAttr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
}

func axString(_ el: AXUIElement, _ name: String) -> String {
    if let s = axAttr(el, name) as? String { return s }
    if let n = axAttr(el, name) as? NSNumber { return n.stringValue }
    return ""
}

func axRect(_ el: AXUIElement) -> CGRect? {
    guard let p = axAttr(el, kAXPositionAttribute), let s = axAttr(el, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    // swiftlint:disable force_cast
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else {
        return nil
    }
    return CGRect(origin: point, size: size)
}

struct Front {
    let app: String
    let pid: pid_t
    let title: String
    let window: CGRect?
    let axWindow: AXUIElement?
}

func frontmost() -> Front {
    guard let app = NSWorkspace.shared.frontmostApplication else { fail("no frontmost application") }
    let pid = app.processIdentifier
    let name = app.localizedName ?? app.bundleIdentifier ?? "unknown"
    var title = "", rect: CGRect? = nil, axWin: AXUIElement? = nil
    if AXIsProcessTrusted() {
        let axApp = AXUIElementCreateApplication(pid)
        if let w = axAttr(axApp, kAXFocusedWindowAttribute) ?? axAttr(axApp, kAXMainWindowAttribute) {
            let win = w as! AXUIElement  // swiftlint:disable:this force_cast
            axWin = win
            title = axString(win, kAXTitleAttribute)
            rect = axRect(win)
        }
    }
    if rect == nil || title.isEmpty,
       let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] {
        // Front-to-back order; skip strips such as toolbars or tab bars (the first real window wins).
        for info in list where (info[kCGWindowOwnerPID as String] as? pid_t) == pid
            && (info[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if r.width < 120 || r.height < 120 { continue }
            if title.isEmpty { title = info[kCGWindowName as String] as? String ?? "" }
            if rect == nil { rect = r }
            break
        }
    }
    return Front(app: name, pid: pid, title: title.isEmpty ? name : title, window: rect, axWindow: axWin)
}

func rectJSON(_ r: CGRect?) -> [Int] {
    guard let r = r else { return [0, 0, 0, 0] }
    return [Int(r.origin.x.rounded()), Int(r.origin.y.rounded()), Int(r.width.rounded()), Int(r.height.rounded())]
}

// AX roles -> the UIA-style role names the model already sees on Windows.
let roleMap: [String: String] = [
    "AXButton": "Button", "AXMenuButton": "Button", "AXTextField": "Edit", "AXTextArea": "Edit",
    "AXSearchField": "Edit", "AXComboBox": "ComboBox", "AXPopUpButton": "ComboBox", "AXCheckBox": "CheckBox",
    "AXRadioButton": "RadioButton", "AXLink": "Hyperlink", "AXStaticText": "Text", "AXMenuItem": "MenuItem",
    "AXTab": "TabItem", "AXCell": "DataItem", "AXRow": "DataItem", "AXSlider": "Slider",
    "AXDisclosureTriangle": "Button", "AXImage": "Image",
]

func axElements(_ root: AXUIElement, max: Int) -> [[String: Any]] {
    var out: [[String: Any]] = []
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var visited = 0
    while !queue.isEmpty && out.count < max && visited < 4000 {
        let (el, depth) = queue.removeFirst()
        visited += 1
        let axRole = axString(el, kAXRoleAttribute)
        if let role = roleMap[axRole], let r = axRect(el), r.width > 0, r.height > 0 {
            var name = axString(el, kAXTitleAttribute)
            if name.isEmpty { name = axString(el, kAXDescriptionAttribute) }
            if name.isEmpty && role == "Text" { name = axString(el, kAXValueAttribute) }
            if name.isEmpty { name = axString(el, kAXPlaceholderValueAttribute) }
            if name.isEmpty { name = axString(el, kAXHelpAttribute) }
            var item: [String: Any] = ["role": role, "name": name, "bounds": rectJSON(r),
                                       "enabled": (axAttr(el, kAXEnabledAttribute) as? Bool) ?? true,
                                       "focused": (axAttr(el, kAXFocusedAttribute) as? Bool) ?? false]
            if role == "Edit" || role == "ComboBox" {
                let v = axString(el, kAXValueAttribute)
                if !v.isEmpty { item["value"] = String(v.prefix(200)) }
            }
            out.append(item)
        }
        if depth < 14, let kids = axAttr(el, kAXChildrenAttribute) as? [AXUIElement] {
            queue.append(contentsOf: kids.map { ($0, depth + 1) })
        }
    }
    return out
}

// MARK: - OCR (Apple Vision, on-device)

func ocr(_ image: CGImage) -> [[String: Any]] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.recognitionLanguages = ["en-US", "de-DE"]
    do {
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    } catch {
        fail("vision OCR failed: \(error.localizedDescription)", code: "ocr")
    }
    var items: [[String: Any]] = []
    for obs in request.results ?? [] {
        guard let top = obs.topCandidates(1).first else { continue }
        let b = obs.boundingBox  // normalized, origin bottom-left -> flip to top-left like OmniParser
        items.append(["type": "text", "content": top.string, "confidence": Double(top.confidence),
                      "interactivity": true,
                      "bbox": [Double(b.minX), Double(1 - b.maxY), Double(b.maxX), Double(1 - b.minY)]])
    }
    return items
}

func captureScreen(_ rect: CGRect) -> CGImage {
    // Without the permission macOS returns only the wallpaper: OCR would silently find nothing.
    if !CGPreflightScreenCaptureAccess() {
        fail("grant Screen Recording to this terminal/app (System Settings > Privacy & Security)",
             code: "screen-recording-permission")
    }
    let sema = DispatchSemaphore(value: 0)
    var image: CGImage?
    var problem = ""
    Task {
        do { image = try await SCScreenshotManager.captureImage(in: rect) } catch { problem = "\(error)" }
        sema.signal()
    }
    if sema.wait(timeout: .now() + 10) == .timedOut { fail("screen capture timed out", code: "capture") }
    guard let img = image else {
        fail("screen capture failed (grant Screen Recording to this terminal/app): \(problem)",
             code: "screen-recording-permission")
    }
    return img
}

func loadImage(_ path: String) -> CGImage {
    let url = URL(fileURLWithPath: path)
    guard let ns = NSImage(contentsOf: url), ns.size.width > 0, ns.size.height > 0 else {
        fail("cannot read image \(path)", code: "input")
    }
    // Render at 2x onto white: PDF pages are transparent, and black text on "nothing" reads as black on black.
    let w = Int(ns.size.width * 2), h = Int(ns.size.height * 2)
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fail("cannot allocate bitmap", code: "input")
    }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    ns.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    guard let cg = ctx.makeImage() else { fail("cannot rasterize \(path)", code: "input") }
    return cg
}

// MARK: - input (CGEvent; needs the Accessibility permission)

func requireTrusted() {
    if !AXIsProcessTrusted() {
        fail("grant Accessibility to this terminal/app to click and type", code: "accessibility-permission")
    }
}

let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
    "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26,
    "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    "enter": 36, "return": 36, "tab": 48, "space": 49, "backspace": 51, "esc": 53, "escape": 53,
    "delete": 117, "del": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    "left": 123, "right": 124, "down": 125, "up": 126,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
    "f11": 103, "f12": 111,
]
let modifierFlags: [String: CGEventFlags] = [
    "cmd": .maskCommand, "command": .maskCommand, "meta": .maskCommand, "ctrl": .maskControl,
    "control": .maskControl, "alt": .maskAlternate, "option": .maskAlternate, "shift": .maskShift,
]

func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}

func click(x: Double, y: Double, right: Bool, count: Int) {
    let p = CGPoint(x: x, y: y)
    let (down, up, button): (CGEventType, CGEventType, CGMouseButton) =
        right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: button)?
        .post(tap: .cghidEventTap)
    for n in 1...max(1, count) {
        for type in [down, up] {
            let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)
            e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            e?.post(tap: .cghidEventTap)
        }
    }
}

func typeText(_ text: String) {
    let units = Array(text.utf16)
    var i = 0
    while i < units.count {  // CGEvent carries at most 20 UTF-16 units per event
        let chunk = Array(units[i..<min(i + 20, units.count)])
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            e?.post(tap: .cghidEventTap)
        }
        i += 20
    }
}

// MARK: - main

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail("usage: mac_ui_helper <command> ...", code: "usage") }
func num(_ i: Int) -> Double {
    guard args.count > i, let v = Double(args[i]) else { fail("argument \(i) must be a number", code: "usage") }
    return v
}

switch command {
case "front":
    let f = frontmost()
    emit(["app": f.app, "title": f.title])
case "observe":
    let maxElements = args.count > 1 ? Int(args[1]) ?? 120 : 120
    let f = frontmost()
    let (w, h) = mainScreenSize()
    let els = f.axWindow.map { axElements($0, max: maxElements) } ?? []
    emit(["app": f.app, "title": f.title, "screen": [w, h], "window": rectJSON(f.window),
          "ax_trusted": AXIsProcessTrusted(), "elements": els])
case "ocr-screen":
    let rect = CGRect(x: num(1), y: num(2), width: num(3), height: num(4))
    if rect.width < 1 || rect.height < 1 { fail("empty capture rect", code: "usage") }
    emit(["items": ocr(captureScreen(rect))])
case "ocr-file":
    guard args.count > 1 else { fail("ocr-file needs a path", code: "usage") }
    emit(["items": ocr(loadImage(args[1]))])
case "click":
    requireTrusted()
    click(x: num(1), y: num(2), right: args.count > 3 && args[3] == "right", count: args.count > 4 ? Int(args[4]) ?? 1 : 1)
    emit(["ok": true])
case "type":
    requireTrusted()
    guard args.count > 1 else { fail("type needs text", code: "usage") }
    if args.dropFirst(2).contains("clear") { postKey(0, flags: .maskCommand); postKey(51) }
    typeText(args[1])
    if args.dropFirst(2).contains("submit") { postKey(36) }
    emit(["ok": true])
case "hotkey":
    requireTrusted()
    guard args.count > 1 else { fail("hotkey needs keys", code: "usage") }
    var flags: CGEventFlags = []
    var key: CGKeyCode? = nil
    for k in args[1].lowercased().split(separator: "+").map(String.init) {
        if let m = modifierFlags[k] { flags.insert(m) } else if let c = keyCodes[k], key == nil { key = c } else {
            fail("unsupported key \(k)", code: "usage")
        }
    }
    guard let code = key else { fail("hotkey needs a non-modifier key", code: "usage") }
    postKey(code, flags: flags)
    emit(["ok": true])
case "scroll":
    requireTrusted()
    let dir = args.count > 1 ? args[1] : "down"
    let amount = Int32(args.count > 2 ? Int(args[2]) ?? 3 : 3)
    let dy: Int32 = dir == "up" ? amount : (dir == "down" ? -amount : 0)
    let dx: Int32 = dir == "left" ? amount : (dir == "right" ? -amount : 0)
    CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)?
        .post(tap: .cghidEventTap)
    emit(["ok": true])
default:
    fail("unknown command \(command)", code: "usage")
}
