import ApplicationServices
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
let source = CGEventSource(stateID: .hidSystemState)
func flag(_ spec: String?) -> CGEventFlags {
    let pieces = spec?.split(separator: "+") ?? []
    var flags: CGEventFlags = []
    if pieces.contains("shift") { flags.insert(.maskShift) }
    if pieces.contains("cmd") { flags.insert(.maskCommand) }
    if pieces.contains("alt") { flags.insert(.maskAlternate) }
    if pieces.contains("ctrl") { flags.insert(.maskControl) }
    return flags
}
func post(_ event: CGEvent?, _ flags: CGEventFlags = []) {
    event?.flags = flags
    event?.post(tap: .cghidEventTap)
}
func point(_ index: Int) -> CGPoint {
    CGPoint(x: Double(args[index])!, y: Double(args[index + 1])!)
}
func mouse(_ kind: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left, _ flags: CGEventFlags = []) {
    let event = CGEvent(mouseEventSource: source, mouseType: kind, mouseCursorPosition: p, mouseButton: button)
    switch kind {
    case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp:
        event?.setIntegerValueField(.mouseEventClickState, value: 1)
    default:
        break
    }
    post(event, flags)
}
func key(_ value: UInt16, _ flags: CGEventFlags = []) {
    post(CGEvent(keyboardEventSource: source, virtualKey: value, keyDown: true), flags)
    usleep(50000)
    post(CGEvent(keyboardEventSource: source, virtualKey: value, keyDown: false), flags)
}

func withModifiers(_ spec: String?, _ action: (CGEventFlags) -> Void) {
    let modifiers: [(String, UInt16)] = [("shift", 56), ("ctrl", 59), ("alt", 58), ("cmd", 55)]
    let selected = spec?.split(separator: "+").map(String.init) ?? []
    let keys = modifiers.filter { selected.contains($0.0) }
    var pressed: [String] = []
    func signal(_ code: UInt16, _ down: Bool) {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        event?.type = .flagsChanged
        post(event, flag(pressed.joined(separator: "+")))
        usleep(25000)
    }
    for (name, code) in keys {
        pressed.append(name)
        signal(code, true)
    }
    action(flag(spec))
    for (name, code) in keys.reversed() {
        pressed.removeAll { $0 == name }
        signal(code, false)
    }
}

switch args.first {
case "trusted": print(AXIsProcessTrusted())
case "move":
    let destination = point(1)
    CGWarpMouseCursorPosition(destination)
    mouse(.mouseMoved, destination)
    usleep(50000)
case "click", "right":
    let p = point(1)
    let right = args[0] == "right"
    CGWarpMouseCursorPosition(p)
    mouse(.mouseMoved, p)
    usleep(42000)
    withModifiers(args.count > 3 ? args[3] : nil) { f in
        mouse(right ? .rightMouseDown : .leftMouseDown, p, right ? .right : .left, f)
        usleep(50000)
        mouse(right ? .rightMouseUp : .leftMouseUp, p, right ? .right : .left, f)
    }
case "drag":
    let start = point(1), end = point(3)
    CGWarpMouseCursorPosition(start)
    mouse(.mouseMoved, start)
    usleep(42000)
    withModifiers(args.count > 5 ? args[5] : nil) { f in
        mouse(.leftMouseDown, start, .left, f)
        usleep(75000)
        for step in 1...12 {
            let fraction = CGFloat(step) / 12
            let next = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            mouse(.leftMouseDragged, next, .left, f)
            usleep(22000)
        }
        usleep(35000)
        mouse(.leftMouseUp, end, .left, f)
    }
case "scroll":
    mouse(.mouseMoved, point(1))
    post(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: Int32(args[3])!, wheel2: 0, wheel3: 0))
case "key":
    withModifiers(args.count > 2 ? args[2] : nil) { f in key(UInt16(args[1])!, f) }
case "hold":
    guard args.count == 3, let code = UInt16(args[1]), let duration = Double(args[2]),
          duration > 0, duration <= 3 else { exit(2) }
    post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true))
    usleep(UInt32(duration * 1_000_000))
    post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false))
case "type":
    for character in args[1] {
        let characters = Array(String(character).utf16)
        for pressed in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: pressed)
            characters.withUnsafeBufferPointer { event?.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            post(event)
        }
        usleep(15000)
    }
default:
    exit(2)
}
