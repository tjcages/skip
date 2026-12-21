import ApplicationServices
import Cocoa
import IOKit
import ServiceManagement
// Swipe-only adaptation of noswoosh 1.7.8 (ee741ca), https://github.com/mmathys/noswoosh
// MIT License
//
// Copyright (c) 2026 Max Mathys
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
import SwiftUI

// MARK: - Private SkyLight reads (space bookkeeping only)

typealias CGSConnectionID = UInt32

@_silgen_name("SLSMainConnectionID")
func SLSMainConnectionID() -> CGSConnectionID

@_silgen_name("SLSCopyManagedDisplaySpaces")
func SLSCopyManagedDisplaySpaces(_ cid: CGSConnectionID) -> Unmanaged<CFArray>

@_silgen_name("SLSGetActiveSpace")
func SLSGetActiveSpace(_ cid: CGSConnectionID) -> UInt64

let cid = SLSMainConnectionID()

struct SpaceInfo {
  let ids: [UInt64]
  let currentIndex: Int
  // "Display Identifier" of the display this list belongs to, so a prediction
  // made on one display is never applied to another's list.
  let display: String?
}

// UUID string of the display under the mouse cursor, in the same form as the
// "Display Identifier" values in SLSCopyManagedDisplaySpaces. A CGEvent's
// location is already in global CG coordinates, so this needs no flip from
// Cocoa's bottom-left origin.
func cursorDisplayUUID() -> String? {
  guard let location = CGEvent(source: nil)?.location else { return nil }
  var displayID = CGDirectDisplayID()
  var matched: UInt32 = 0
  guard CGGetDisplaysWithPoint(location, 1, &displayID, &matched) == .success,
    matched > 0,
    let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
  else { return nil }
  return CFUUIDCreateString(nil, uuid) as String
}

// Space list for the display the switch will actually land on, plus that
// display's current index in it. The list includes fullscreen spaces, which the
// swipe traverses too.
//
// The Dock routes a Dock-swipe to the display under the *mouse cursor*, not the
// one holding keyboard focus — native Ctrl+arrow routes the same way, so merely
// hovering a display makes it the target. SLSGetActiveSpace tracks keyboard
// focus instead, so clamping against it guards the wrong list whenever cursor
// and focus sit on different displays: it either deadens a legal keypress or
// lets through a swipe that rubber-bands. See issue #3.
func spaceInfo() -> SpaceInfo? {
  guard let displays = SLSCopyManagedDisplaySpaces(cid).takeRetainedValue() as? [[String: Any]]
  else { return nil }

  func info(_ display: [String: Any], current: UInt64) -> SpaceInfo? {
    guard let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
    let ids = spaces.compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
    guard let idx = ids.firstIndex(of: current) else { return nil }
    return SpaceInfo(
      ids: ids, currentIndex: idx,
      display: display["Display Identifier"] as? String)
  }

  // Multi-display: ask the cursor's display for its own current space. Each
  // display dict already carries one, so this costs no extra private call.
  if displays.count > 1, let uuid = cursorDisplayUUID(),
    let display = displays.first(where: { ($0["Display Identifier"] as? String) == uuid }),
    let current = (display["Current Space"] as? [String: Any])?["id64"] as? NSNumber,
    let result = info(display, current: current.uint64Value)
  {
    return result
  }

  // One managed display — a single screen, or "Displays have separate Spaces"
  // off, where every screen shares one list — plus the fallback for a failed
  // cursor lookup. Byte-identical to the behavior before the fix.
  let active = SLSGetActiveSpace(cid)
  for display in displays {
    if let result = info(display, current: active) { return result }
  }
  return nil
}

// The macOS 27 posting sign is relative to "Natural scrolling" being ON
// (`com.apple.swipescrolldirection`, the default): with it OFF the Dock reads a
// posted swipe the other way round, so every switch goes backwards. Measured on a
// MacBook Air (M4) running 27.0 (26A428), toggling only this setting between runs:
//
//   natural ON   posting +1e-4 / +9999 -> one space LEFT,  -1e-4 / -9999 -> RIGHT
//   natural OFF  posting +1e-4 / +9999 -> one space RIGHT, -1e-4 / -9999 -> LEFT
//
// Only the posted sign moves. The reading side is right either way: with the setting
// off a rightward 3-finger swipe reports positive progress and natively lands one
// space right, with it on it reports negative and lands one space left — `isRightSwipe`
// maps both correctly, so it is deliberately left alone (see its comment).
//
// Gated to the 27 path: the pre-27 path is untested with the setting off.
var postedSwipeSign: Double {
  let naturalScrolling =
    CFPreferencesCopyAppValue(
      "com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication) as? Bool ?? true
  return naturalScrolling ? 1 : -1
}

// MARK: - Synthetic Dock-swipe gesture (undocumented CGEventFields)

func field(_ n: UInt32) -> CGEventField { unsafeBitCast(n, to: CGEventField.self) }
let fieldCGSEventType = field(55)
let fieldGestureHIDType = field(110)
let fieldSwipeMask = field(115)  // 27 payload
let fieldSwipeMotion = field(123)
let fieldSwipeProgress = field(124)
let fieldSwipePositionX = field(125)  // 27 payload
let fieldSwipePositionY = field(126)  // 27 payload
let fieldSwipeVelocityX = field(129)
let fieldSwipeVelocityY = field(130)
let fieldGesturePhase = field(132)

let kCGSEventGesture: Int64 = 29
let kCGSEventDockControl: Int64 = 30
let kIOHIDEventTypeDockSwipe: Int64 = 23
let kCGGestureMotionHorizontal: Int64 = 1
let kRawIOHIDPayloadTag: Int = 4205  // 0x106D — CGEvent field carrying the blob
let presets = [("Smooth", 61), ("Quick", 63), ("Fast", 65)]

enum GesturePhase: Int64 {
  case began = 1
  case changed = 2
  case ended = 4
  case cancelled = 8
}
let noswooshEventTag: Int64 = 0x4E53_5753  // 'NSWS'
// MARK: macOS 27+ path — IOHID payload + companion pairs

func fixed1616(_ v: Double) -> Int32 {
  let f = Int32(truncatingIfNeeded: Int64(v * 65536.0))
  if f == 0 && v != 0 { return v > 0 ? 1 : -1 }
  return f
}

// Little-endian byte buffer helpers for the packed IOHID structs.
extension Array where Element == UInt8 {
  mutating func le(_ v: UInt16) {
    Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
  }
  mutating func le(_ v: UInt32) {
    Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
  }
  mutating func le(_ v: UInt64) {
    Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
  }
  mutating func le(_ v: Int32) { le(UInt32(bitPattern: v)) }
}

// Serialized IOHID queue payload macOS 27 validates the synthetic swipe against:
// a queue header, a fluid-touch gesture record, and (on motion/end) a velocity
// record. Layout reverse-engineered from joshuarli/iss.
func generateIOHIDPayload(_ ev: CGEvent) -> [UInt8] {
  let phase = ev.getIntegerValueField(fieldGesturePhase)
  let motion = ev.getIntegerValueField(fieldSwipeMotion)
  let progress = ev.getDoubleValueField(fieldSwipeProgress)
  let posX = ev.getDoubleValueField(fieldSwipePositionX)
  let posY = ev.getDoubleValueField(fieldSwipePositionY)
  let velX = ev.getDoubleValueField(fieldSwipeVelocityX)
  let velY = ev.getDoubleValueField(fieldSwipeVelocityY)
  let mask = ev.getIntegerValueField(fieldSwipeMask)
  // The velocity record is required on macOS 27 (dropping it entirely stops the
  // switch), even when the velocities are zero on the non-ended phases.
  let includeVelocity = velX != 0 || velY != 0 || phase == GesturePhase.ended.rawValue

  var p = [UInt8]()
  // IOHIDSystemQueueElementHeader (28 bytes)
  let ts = ev.timestamp
  p.le(ts != 0 ? ts : mach_absolute_time())  // timestamp
  p.le(UInt64(0))  // sender_id
  p.le(UInt32(0))  // options
  p.le(UInt32(0))  // attribute_length
  p.le(UInt32(includeVelocity ? 2 : 1))  // event_count
  // IOHIDFluidTouchGestureData (40 bytes): 16-byte base + fields
  p.le(UInt32(40))  // base.size
  p.le(UInt32(23))  // base.type = fluid-touch gesture
  p.le(UInt32((UInt32(truncatingIfNeeded: phase) & 0xFF) << 24))  // base.options
  p.append(0)
  p.append(0)
  p.append(0)
  p.append(0)  // base.depth + reserved[3]
  p.le(fixed1616(posX))  // position_x
  p.le(fixed1616(posY))  // position_y
  p.le(Int32(0))  // position_z
  p.le(UInt32(truncatingIfNeeded: mask))  // swipe_mask
  p.le(UInt16(truncatingIfNeeded: motion))  // gesture_motion
  p.le(UInt16(3))  // gesture_flavor = Dock primary
  p.le(fixed1616(progress))  // swipe_progress
  if includeVelocity {
    // IOHIDVelocityEventData (28 bytes): 16-byte base + 3 fixed velocities
    p.le(UInt32(28))  // base.size
    p.le(UInt32(9))  // base.type = velocity
    p.le(UInt32(0))  // base.options
    p.append(1)
    p.append(0)
    p.append(0)
    p.append(0)  // base.depth = 1 + reserved
    p.le(fixed1616(velX))  // velocity_x
    p.le(fixed1616(velY))  // velocity_y
    p.le(Int32(0))  // velocity_z
  }
  return p
}

// Round-trip the event through its serialized form to append the raw IOHID
// payload under field 4205, which the plain setters cannot write.
func augment(_ ev: CGEvent) -> CGEvent? {
  guard let cf = ev.data else { return nil }
  var bytes = [UInt8](cf as Data)
  // Serialized-event format must be version 2 (header 00 00 00 02).
  guard bytes.count >= 4, bytes[0] == 0, bytes[1] == 0, bytes[2] == 0, bytes[3] == 2 else {
    return nil
  }
  let payload = generateIOHIDPayload(ev)
  let len = payload.count
  bytes.append(UInt8((len >> 8) & 0xFF))
  bytes.append(UInt8(len & 0xFF))
  bytes.append(UInt8((kRawIOHIDPayloadTag >> 8) & 0xFF))
  bytes.append(UInt8(kRawIOHIDPayloadTag & 0xFF))
  bytes.append(contentsOf: payload)
  return CGEvent(withDataAllocator: nil, data: Data(bytes) as CFData)
}

func makeAugmentedDockEvent(_ phase: GesturePhase) -> CGEvent? {
  guard let ev = CGEvent(source: nil) else { return nil }
  ev.setIntegerValueField(fieldCGSEventType, value: kCGSEventDockControl)
  ev.setIntegerValueField(fieldGestureHIDType, value: kIOHIDEventTypeDockSwipe)
  ev.setIntegerValueField(fieldGesturePhase, value: phase.rawValue)
  ev.setIntegerValueField(fieldSwipeMotion, value: kCGGestureMotionHorizontal)
  ev.setDoubleValueField(fieldSwipePositionX, value: 0.1)
  return ev
}

// Post a DockControl event paired with its companion gesture event.
func postPair(_ dock: CGEvent) {
  guard let companion = CGEvent(source: nil) else { return }
  companion.setIntegerValueField(.eventSourceUserData, value: noswooshEventTag)
  companion.setIntegerValueField(fieldCGSEventType, value: kCGSEventGesture)
  dock.post(tap: .cgSessionEventTap)
  companion.post(tap: .cgSessionEventTap)
}
// Built-in Force Touch actuator. Only use Apple's factory pulses.
enum Motor {
  typealias Handle = UnsafeMutableRawPointer
  static let library = dlopen(
    "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)
  static func pulse(_ strong: Bool) -> Bool {
    guard let library, let make = dlsym(library, "MTActuatorCreateFromDeviceID"),
      let open = dlsym(library, "MTActuatorOpen"), let close = dlsym(library, "MTActuatorClose"),
      let play = dlsym(library, "MTActuatorActuate")
    else { return false }
    var devices: io_iterator_t = 0
    guard
      IOServiceGetMatchingServices(
        kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &devices) == 0
    else { return false }
    defer { IOObjectRelease(devices) }
    while true {
      let device = IOIteratorNext(devices)
      guard device != 0 else { return false }
      defer { IOObjectRelease(device) }
      func get(_ key: String) -> NSNumber? {
        IORegistryEntryCreateCFProperty(device, key as CFString, nil, 0)?.takeRetainedValue()
          as? NSNumber
      }
      guard get("ActuationSupported")?.boolValue == true, get("MT Built-In")?.boolValue == true,
        let id = get("Multitouch ID")?.uint64Value,
        let handle = unsafeBitCast(make, to: (@convention(c) (UInt64) -> Handle?).self)(id)
      else { continue }
      defer { Unmanaged<AnyObject>.fromOpaque(handle).release() }
      guard unsafeBitCast(open, to: (@convention(c) (Handle, UInt32) -> Int32).self)(handle, 0) == 0
      else { continue }
      defer { _ = unsafeBitCast(close, to: (@convention(c) (Handle) -> Int32).self)(handle) }
      return unsafeBitCast(
        play, to: (@convention(c) (Handle, Int32, UInt32, Float, Float) -> Int32).self)(
          handle, 3, 0, strong ? 1.0 : 0.72, 1.0) == 0
    }
  }
}
let prefs = UserDefaults.standard
let factory: [String: Any] = [
  "speedScale": 1.0, "sensitivity": 0.8, "magnetic": true, "inertia": false, "elastic": true,
  "shortcuts": true, "wrap": false, "pace": 63, "sweep": true, "adaptive": true, "haptics": true, "peek": true,
]
prefs.register(defaults: factory)
func restoreGestureDefaults() {
  clearMotion()
  for (key, value) in factory { prefs.set(value, forKey: key) }
}
var swipeTap: CFMachPort?
var now: Double { ProcessInfo.processInfo.systemUptime }
let pulseQueue = DispatchQueue(label: "Skip.haptic", qos: .userInteractive)
func pulse(_ strong: Bool = true, preview: Bool = false) {
  guard preview || prefs.bool(forKey: "haptics") else { return }
  pulseQueue.async {
    if !Motor.pulse(strong) {
      DispatchQueue.main.async {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
      }
    }
  }
}
// The Dock supports one adjacent pair at a time. Move the origin after each
// confirmed landing, retaining any travel recorded while Dock was settling.
final class Scrub {
  let layout: SpaceInfo
  let sensitivity = min(2, max(0.5, prefs.double(forKey: "sensitivity")))
  lazy var gain = sensitivity * (prefs.bool(forKey: "sweep") ? 1.95 : 1)
  let postingSign = postedSwipeSign
  let magnetic = prefs.bool(forKey: "magnetic")
  let pace = prefs.integer(forKey: "pace")
  var index: Int
  var target: Int?
  var pending: Int?
  var buffered = false
  var releasedAt: Double?
  var rapid = false
  var queuedDirection = 0
  var direction = 0
  var travel = 0.0, peak = 0.0, moved = now, started = now, lastTick = 0.0
  var speed = 0.0, lastFrame = 0.0, rawPosition = 0.0
  var samples: [(Double, Double)] = []
  var winding = false, edge = false, pressed = true
  var launch = 60.0, hops = 0
  var current: Double { Double(layout.currentIndex) + travel }
  var end: Int { layout.ids.count - 1 }
  var base: Double { pace == 61 ? 49 : pace == 63 ? 53 : 66 }
  var instant: Bool { pace == TransitionStyle.instant.rawValue }
  var keyboard = false
  func scaled(_ speed: Double) -> Double {
    min(86, max(24, speed + log2(max(0.6, prefs.double(forKey: "speedScale"))) * 18))
  }
  // Both discrete inputs commit only once, even if the fingers stay down.
  func step(_ dir: Int, keyboard: Bool = false) {
    self.keyboard = keyboard
    pressed = false
    releasedAt = now
    launch = scaled(base)
    let delta = max(-1, min(1, queuedDirection + dir))
    let next = index + delta
    winding = !(0...end).contains(next) && prefs.bool(forKey: "wrap")
    target = winding ? (delta > 0 ? 0 : end) : min(end, max(0, next))
    if !buffered { pump() }
  }
  init(_ data: SpaceInfo) {
    layout = data
    index = data.currentIndex
    samples = [(started, 0)]
  }
  func tick(_ strong: Bool) {
    if now - lastTick > 0.085 {
      lastTick = now
      pulse(strong)
    }
  }
  func send(_ phase: GesturePhase, _ amount: Double, _ velocity: Double = 0) {
    guard direction != 0, let e = makeAugmentedDockEvent(phase) else { return }
    let sign = -Double(direction) * postingSign
    e.setDoubleValueField(fieldSwipeProgress, value: sign * max(0.0001, min(0.995, amount)))
    e.setDoubleValueField(fieldSwipeVelocityX, value: sign * velocity)
    guard let output = augment(e) else { return }
    output.setIntegerValueField(.eventSourceUserData, value: noswooshEventTag)
    postPair(output)
  }
  func cancel() {
    if direction != 0 {
      send(.cancelled, 0.0001)
      direction = 0
    }
    if session === self {
      session = nil
      waiting = nil
    }
  }
  func drag(_ x: Double) {
    if instant {
      if pressed && abs(x) * sensitivity >= 0.05 {
        step(x > 0 ? 1 : -1)
      }
      return
    }
    let t = now
    if abs(x - rawPosition) > 0.001 { moved = t }
    rawPosition = x
    // Preserve the short stroke. Extend only the far half of a long drag
    // so a full trackpad can still traverse two Spaces at 0.8x.
    let extensionWidth = prefs.bool(forKey: "sweep") ? max(0, abs(x) - 0.48) * 0.54 : 0
    travel = (x + (x < 0 ? -extensionWidth : extensionWidth)) * gain
    if abs(travel) > abs(peak) { peak = travel }
    samples.append((t, x))
    while samples.count > 2 && samples[1].0 < t - 0.095 { samples.removeFirst() }
    if let first = samples.first, t - first.0 > 0.012 { speed = (x - first.1) / (t - first.0) }
    if !buffered { pump() }
  }
  func release(_ velocity: Double) {
    if instant {
      if pressed { step(0) }
      return
    }
    pressed = false
    releasedAt = now
    lastLift = now
    let idle = now - moved
    let rest = idle > 0.14
    let sign = travel >= 0 ? 1 : -1
    let magnitude = abs(travel)
    let reversal = abs(peak) > 0.14 && magnitude < abs(peak) * 0.64 && magnitude < 0.5
    let back = velocity * travel < 0 && abs(velocity) > 0.55
    let rate = rest ? 0 : min(abs(velocity), abs(speed) * 1.35)
    let quick = (rate > 0.7 || (!rest && abs(velocity) > 1.1)) && !back && !reversal
    let x = min(1, max(0, (rate - 0.4) / 2.1))
    let blend = x * x * (3 - 2 * x)
    let coast = min(46, 34 + rate * 16)
    launch = prefs.bool(forKey: "adaptive") ? coast + (base - coast) * blend : base
    launch = scaled(launch)
    // Keep a single slow drag on the user's chosen curve. A burst
    // should finish promptly enough to accept the next finger stroke.
    if quick && (rapid || now - started < 0.24) {
      launch = max(launch, rapid ? 81 : (rate > 2.4 ? 68 : 61))
    }
    let movingOut = layout.currentIndex + sign < 0 || layout.currentIndex + sign > end
    if movingOut && prefs.bool(forKey: "wrap") && magnitude >= 0.56 && !back && !reversal {
      target = sign > 0 ? 0 : end
      winding = true
    } else if movingOut {
      target = layout.currentIndex
    } else {
      var steps = Int(min(Double(end), magnitude + (magnetic ? 0.55 : 0.50)))
      if quick && magnitude > 0.065 { steps = max(1, steps) }
      if prefs.bool(forKey: "peek") && (reversal || ((rest || back) && magnitude < 0.61)) {
        steps = 0
      }
      if prefs.bool(forKey: "inertia") && prefs.bool(forKey: "sweep") && quick
        && abs(velocity) > 5.5 && abs(speed) > 1.5 && magnitude > 0.34 && speed * travel > 0
      {
        steps = max(steps, min(end, Int(magnitude + (min(abs(velocity), 11) - 4) * 0.34 + 0.7)))
      }
      // A second desktop needs a sustained stroke, even with high sensitivity.
      if !prefs.bool(forKey: "sweep")
        || (!prefs.bool(forKey: "inertia") && (now - started < 0.23 || abs(rawPosition) < 0.74))
      {
        steps = min(1, steps)
      }
      target = min(end, max(0, layout.currentIndex + sign * steps))
    }
    // Collapse opposing intents while the Dock owns a release.
    // A queued flick can only request one adjacent landing.
    if queuedDirection != 0 && !winding {
      let delta = quick && magnitude > 0.065 ? sign : (target ?? index) - index
      target = min(end, max(0, index + max(-1, min(1, queuedDirection + delta))))
    }
    if !buffered { pump() }
  }
  func pump() {
    guard session === self, pending == nil else { return }
    if instant && target == nil { return }
    var offset = current - Double(index)
    // Neutral zone prevents a reverse swipe when resting just past a landing.
    if target == nil && index != layout.currentIndex && magnetic {
      let gap = offset * Double(index - layout.currentIndex) < 0 ? 0.15 : 0.045
      offset = (offset < 0 ? -1 : 1) * max(0, abs(offset) - gap) / (1 - gap)
    }
    if let goal = target, goal == index {
      cancel()
      return
    }
    let dir = target.map { $0 > index ? 1 : -1 } ?? (offset > 0 ? 1 : -1)
    let outside = !(0...end).contains(index + dir)
    let d = abs(offset)
    if direction != 0 && (direction != dir || (target == nil && d < 0.012)) {
      send(.cancelled, 0.0001)
      direction = 0
      lastFrame = 0
    }
    if target == nil && d < 0.012 { return }
    if outside {
      guard prefs.bool(forKey: "elastic") else { return }
      if d > 0.12 { edge = true }
      if direction == 0 {
        direction = dir
        send(.began, 0.0001)
      }
      send(.changed, 0.28 * (1 - exp(-d * 3.5)))
      return
    }
    edge = false
    if direction == 0 {
      direction = dir
      send(.began, 0.0001)
      send(.changed, 0.001)
    }
    let onward = (index - layout.currentIndex) * dir >= 0
    let traversing = index != layout.currentIndex && onward
    let deliberate = now - started >= 0.18 && (!traversing || abs(rawPosition) >= 0.74)
    if target != nil || (prefs.bool(forKey: "sweep") && d >= 0.88 && (deliberate || !onward)) {
      let speed: Double = winding || instant ? 9999 : pressed ? 76 : max(25, launch - Double(hops) * 3)
      if !keyboard && (!winding || target == index + dir) { tick(true) }

      send(.ended, lastFrame > 0 ? lastFrame : 0.10, speed)
      direction = 0
      lastFrame = 0
      pending = index + dir
      if !pressed { hops += 1 }
      waitForDock(now + 1.1)
    } else {
      let u = min(d, 0.91)
      let pull = magnetic ? u - 0.34 * sin(u * 2 * Double.pi) / (2 * Double.pi) : u
      lastFrame = pull
      send(.changed, pull)
    }
  }
  func waitForDock(_ deadline: Double) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.010) { [weak self] in
      guard let self, session === self, let next = self.pending else { return }
      guard now < deadline, let info = spaceInfo(), info.display == self.layout.display,
        info.ids == self.layout.ids
      else {
        self.cancel()
        return
      }
      if info.currentIndex == self.index {
        self.waitForDock(deadline)
        return
      }
      guard info.currentIndex == next else {
        self.cancel()
        return
      }
      self.index = next
      DispatchQueue.main.asyncAfter(deadline: .now() + (self.pressed ? 0.026 : 0.016)) {
        [weak self] in
        guard let self, session === self else { return }
        self.pending = nil
        if let newer = waiting {
          waiting = nil
          if let lift = newer.releasedAt, now - lift > 0.23 {
            self.cancel()
            return
          }
          session = newer
          newer.buffered = false
          newer.pump()
        } else {
          self.pump()
        }
      }
    }
  }
}
var lastLift = -Double.infinity
var session: Scrub?
var waiting: Scrub?
var consuming = false
var activeInput: Scrub? { waiting ?? session }
func clearMotion() {
  session?.cancel()
  waiting = nil
  consuming = false
}
// A sent release belongs to Dock. Keep at most one new gesture, and merge
// opposite unposted flicks before any new gesture is emitted.
func beginInput(_ layout: SpaceInfo, gesture: Bool = true) {
  if let old = session, let next = old.pending, old.layout.ids == layout.ids,
    old.layout.display == layout.display
  {
    let base = SpaceInfo(ids: layout.ids, currentIndex: next, display: layout.display)
    let nextInput = Scrub(base)
    nextInput.buffered = true
    nextInput.rapid = true
    if let prior = waiting, let lift = prior.releasedAt, now - lift < 0.15,
      let target = prior.target
    {
      nextInput.queuedDirection = max(-1, min(1, target - next))
    }
    waiting = nextInput
  } else {
    clearMotion()
    session = Scrub(layout)
    session?.rapid = now - lastLift < 0.22
  }
  consuming = gesture
}
// Respect disabled or rebound Mission Control shortcuts. Arrow keys can
// include the numeric pad and function bits even on a laptop keyboard.
func usesSpaceShortcut(_ key: Int64) -> Bool {
  guard prefs.bool(forKey: "shortcuts") else { return false }
  let shortcuts = CFPreferencesCopyAppValue(
    "AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any]
  guard let entry = shortcuts?[key == 123 ? "79" : "81"] as? [String: Any] else {
    return true  // Unmodified system defaults may have no stored entry.
  }
  guard entry["enabled"] as? Bool == true, let value = entry["value"] as? [String: Any],
    let params = value["parameters"] as? [Int], params.count == 3
  else { return false }
  return params[1] == Int(key) && (params[2] & 0x1e0000) == 0x40000
}
var handledArrows = Set<Int64>()
let swipeCallback: CGEventTapCallBack = { _, type, ev, _ in
  let pass = Unmanaged.passUnretained(ev)
  if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
    clearMotion()
    if type == .tapDisabledByTimeout, AXIsProcessTrusted(), let tap = swipeTap {
      CGEvent.tapEnable(tap: tap, enable: true)
    }
    return pass
  }
  guard ev.getIntegerValueField(.eventSourceUserData) != noswooshEventTag else { return pass }
  if type == .keyDown || type == .keyUp {
    let key = ev.getIntegerValueField(.keyboardEventKeycode)
    guard key == 123 || key == 124 else { return pass }
    if type == .keyUp { return handledArrows.remove(key) == nil ? pass : nil }
    let repeated = ev.getIntegerValueField(.keyboardEventAutorepeat) != 0
    if !repeated { handledArrows.remove(key) }
    let modifiers: CGEventFlags = [.maskControl, .maskShift, .maskAlternate, .maskCommand]
    guard ev.flags.intersection(modifiers) == .maskControl, !consuming,
      usesSpaceShortcut(key), let layout = spaceInfo(), layout.ids.count > 1,
      let probe = makeAugmentedDockEvent(.began), augment(probe) != nil
    else { return pass }
    handledArrows.insert(key)
    if repeated && session?.pending != nil { return nil }
    beginInput(layout, gesture: false)
    activeInput?.step(key == 123 ? -1 : 1, keyboard: true)
    return nil
  }
  if type.rawValue == 29 { return consuming ? nil : pass }
  guard ev.getIntegerValueField(fieldGestureHIDType) == 23,
    ev.getIntegerValueField(fieldSwipeMotion) == 1
  else { return pass }
  let p = ev.getDoubleValueField(fieldSwipeProgress)
  let v = ev.getDoubleValueField(fieldSwipeVelocityX)
  guard p.isFinite, v.isFinite, abs(p) < 100, abs(v) < 100000 else {
    clearMotion()
    return pass
  }
  switch ev.getIntegerValueField(fieldGesturePhase) {
  case 1:
    guard let layout = spaceInfo(), layout.ids.count > 1,
      let probe = makeAugmentedDockEvent(.began), augment(probe) != nil
    else { return pass }
    beginInput(layout)
    activeInput?.drag(p)
  case 2 where consuming: activeInput?.drag(p)
  case 4 where consuming:
    consuming = false
    activeInput?.release(v)
    return nil
  case 8 where consuming:
    consuming = false
    if waiting != nil { waiting = nil } else { session?.cancel() }
    return nil
  default: return pass
  }
  return consuming ? nil : pass
}
let swipeMask = (CGEventMask(1) << 30) | (CGEventMask(1) << 29)
  | (CGEventMask(1) << CGEventType.keyDown.rawValue)
  | (CGEventMask(1) << CGEventType.keyUp.rawValue)
func installTap() {
  if let tap = CGEvent.tapCreate(
    tap: .cgSessionEventTap, place: .headInsertEventTap,
    options: .defaultTap, eventsOfInterest: swipeMask,
    callback: swipeCallback, userInfo: nil)
  {
    swipeTap = tap
    let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
  }
}

// A non-key panel keeps System Settings in control of authentication.
final class GuidePanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
final class AppTile: NSView, NSDraggingSource {
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  override func draw(_ dirtyRect: NSRect) {
    NSApp.applicationIconImage.draw(in: bounds)
  }
  override func mouseDown(with event: NSEvent) {}
  override func mouseDragged(with event: NSEvent) {
    let url = Bundle.main.bundleURL
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
    item.setDraggingFrame(bounds, contents: NSWorkspace.shared.icon(forFile: url.path))
    beginDraggingSession(with: [item], event: event, source: self)
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    context == .outsideApplication ? .copy : []
  }
}
final class AccessGuide {
  let panel = GuidePanel(
    contentRect: NSRect(x: 0, y: 0, width: 276, height: 204),
    styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView], backing: .buffered,
    defer: false)
  var awaitingGrant = false
  init() {
    panel.title = "Skip Accessibility"
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.isReleasedWhenClosed = false
    panel.isMovableByWindowBackground = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    func label(_ text: String, _ y: CGFloat, _ size: CGFloat, _ bold: Bool) {
      let l = NSTextField(labelWithString: text)
      l.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
      l.textColor = bold ? .labelColor : .secondaryLabelColor
      l.alignment = .center
      l.frame = NSRect(x: 6, y: y, width: 264, height: 22)
      panel.contentView?.addSubview(l)
    }
    label("Drag Skip into the list", 146, 15, true)
    label("Then turn on its switch.", 125, 13, false)
    let tile = AppTile(frame: NSRect(x: 97, y: 37, width: 82, height: 82))
    tile.toolTip = "Drag into the Accessibility list"
    tile.setAccessibilityElement(true)
    tile.setAccessibilityLabel("Drag Skip into Accessibility")
    tile.setAccessibilityRole(.image)
    panel.contentView?.addSubview(tile)
    label("Skip", 12, 12, true)
  }
  func show() {
    awaitingGrant = !AXIsProcessTrusted()
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    if let frame =
      (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?
      .visibleFrame
    {
      panel.setFrameOrigin(
        NSPoint(x: frame.maxX - panel.frame.width - 24, y: frame.midY - panel.frame.height / 2))
    }
    panel.orderFrontRegardless()
  }
}

// Settings and preview adapted from cnrad/interspace 87c1c34
// MIT License
//
// Copyright (c) 2026 cnrad
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
//

// MARK: - Window

/// Opens the settings window. The window is made new each time, so its previews run only while it is open.
///
/// The window has no title bar. It is a rounded panel that shows a blur of what is behind it, with a tint
/// on top. A Close button is along the bottom, and the band around the divider line moves the window.
final class SettingsWindowController: NSObject, NSWindowDelegate {
  static let cornerRadius: CGFloat = 22

  private var window: NSWindow?

  func show() {
    if window == nil {
      let host = NSHostingView(
        rootView: SettingsView { [weak self] in
          self?.window?.close()
        })
      let frame = CGRect(origin: .zero, size: host.fittingSize)

      let window = SettingsWindow(
        contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.title = "Skip Settings"
      window.isOpaque = false
      window.backgroundColor = .clear
      window.hasShadow = true
      // Only two empty areas move the window. See `SettingsWindow.sendEvent`.
      window.isMovableByWindowBackground = false
      window.isReleasedWhenClosed = false
      window.delegate = self

      // The blur of what is behind the window. The tint and the edge are part of the SwiftUI content.
      let blur = NSVisualEffectView(frame: frame)
      blur.material = .hudWindow
      blur.blendingMode = .behindWindow
      // Stay blurred when another app is in front.
      blur.state = .active
      blur.autoresizingMask = [.width, .height]

      host.frame = frame
      host.autoresizingMask = [.width, .height]

      let container = NSView(frame: frame)
      container.wantsLayer = true
      container.layer?.cornerRadius = Self.cornerRadius
      container.layer?.cornerCurve = .continuous
      container.layer?.masksToBounds = true
      container.addSubview(blur)
      container.addSubview(host)

      window.contentView = container
      // Some controls measure larger before they are in a window, so the first size can be too tall.
      // Measure again now. The blur and the content follow the window.
      host.layoutSubtreeIfNeeded()
      window.setContentSize(host.fittingSize)
      window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      self.window = window
    }

    guard let window else { return }
    if !window.isOnActiveSpace { window.orderOut(nil) }
    if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
      ?? NSScreen.main
    {
      let size = window.frame.size
      let origin = NSPoint(x: round(screen.frame.midX - size.width / 2),
                           y: round(screen.frame.midY - size.height / 2))
      window.setFrame(window.constrainFrameRect(NSRect(origin: origin, size: size), to: screen),
                      display: false)
    }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.invalidateShadow()
  }

  func windowWillClose(_ notification: Notification) {
    // Not during the close itself: the window is still in use there.
    DispatchQueue.main.async { [weak self] in
      self?.window = nil
      // Back to a menu bar app, with no Dock icon.
      NSApp.setActivationPolicy(.accessory)
    }
  }
}

private final class SettingsWindow: NSWindow {
  // A window with no title bar does not take the keyboard unless it says so.
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  /// The app has no menu bar, so Command-W has no menu item to go through.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let command = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
    if command, event.charactersIgnoringModifiers == "w" {
      close()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  /// Escape.
  override func cancelOperation(_ sender: Any?) {
    close()
  }

  /// The window has no title bar. It moves by the band around the line between the list and the
  /// controls, and by the thin strip above the list. The drag starts here, before the content gets the click.
  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown, isInDragBar(event.locationInWindow) {
      // A click on a window that is behind others also brings it to the front.
      NSApp.activate(ignoringOtherApps: true)
      makeKeyAndOrderFront(nil)
      performDrag(with: event)
      return
    }
    super.sendEvent(event)
  }

  /// The views that mark an empty area of the content as a place to hold the window. See `WindowDragRegion`.
  let dragRegions = NSHashTable<NSView>.weakObjects()

  private func isInDragBar(_ point: CGPoint) -> Bool {
    // The thin strip above the list. The origin of a window is at the bottom left.
    let fromTop = frame.height - point.y
    if fromTop >= 0, fromTop <= SettingsLayout.padding { return true }
    // The marked areas, wherever the layout has put them.
    return dragRegions.allObjects.contains {
      $0.window === self && $0.convert($0.bounds, to: nil).contains(point)
    }
  }
}

/// Marks the area behind it as a place to hold and move the window. It draws nothing.
private struct WindowDragRegion: NSViewRepresentable {
  final class RegionView: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      (window as? SettingsWindow)?.dragRegions.add(self)
    }
  }

  func makeNSView(context: Context) -> RegionView { RegionView() }
  func updateNSView(_ view: RegionView, context: Context) {}
}

/// Sizes that the content and the window must agree on.
enum SettingsLayout {
  /// Space between the edge of the window and the content.
  static let padding: CGFloat = 10
  /// The corner radius of a row in the list. The rows are `padding` inside the window on the top and on
  /// the sides, so this makes their corners concentric with the corners of the window.
  static let rowRadius = SettingsWindowController.cornerRadius - padding
  static let closeButtonHeight: CGFloat = 40
  /// Space left and right of the text and the controls, inside the padding.
  static let inset: CGFloat = 16
}

/// Dark and slightly blue in dark mode, white in light mode. See-through, so the blur shows.
private let panelTint = NSColor(name: nil) { appearance in
  appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    ? NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 0.62)
    : NSColor(white: 1, alpha: 0.5)
}

// MARK: - Content

enum TransitionStyle: Int, CaseIterable, Identifiable {
  case gentle = 61
  case balanced = 63
  case snappy = 65
  case instant = 67
  var id: Int { rawValue }
  var title: String {
    switch self {
    case .gentle: return "Gentle"
    case .balanced: return "Balanced"
    case .snappy: return "Snappy"
    case .instant: return "Instant"
    }
  }
  var detail: String {
    switch self {
    case .gentle: return "A long, soft landing"
    case .balanced: return "A shorter glide"
    case .snappy: return "A quick, crisp finish"
    case .instant: return "One Space per swipe, no slide or peek"
    }
  }
}
final class Startup: ObservableObject {
  static let shared = Startup()
  @Published var enabled = false
  @Published var needsApproval = false
  func sync() {
    let state = SMAppService.mainApp.status
    needsApproval = state == .requiresApproval
    enabled = state == .enabled || needsApproval
  }
  func change(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
      let alert = NSAlert(error: error)
      alert.runModal()
    }
    sync()
  }
}
struct SettingsView: View {
  @ObservedObject var control = controller
  @ObservedObject var startup = Startup.shared
  @AppStorage("pace") var pace = 63
  @AppStorage("sensitivity") var sensitivity = 0.8
  @AppStorage("speedScale") var speed = 1.0
  @AppStorage("sweep") var sweep = true
  @AppStorage("inertia") var inertia = false
  @AppStorage("magnetic") var magnetic = true
  @AppStorage("elastic") var elastic = true
  @AppStorage("adaptive") var adaptive = true
  @AppStorage("wrap") var wrap = false
  @AppStorage("haptics") var haptics = true
  @AppStorage("shortcuts") var shortcuts = true
  private var instant: Bool { pace == TransitionStyle.instant.rawValue }
  @AppStorage("peek") var peek = true
  var close: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(spacing: 4) {
        ForEach(TransitionStyle.allCases) { style in
          TransitionRow(
            style: style, speed: speed, dockMovesWithSpace: false,
            isSelected: pace == style.rawValue
          ) { pace = style.rawValue }
        }
      }
      Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1)
        .padding(.horizontal, SettingsLayout.inset).padding(.vertical, 16).background(
          WindowDragRegion())
      VStack(spacing: 9) {
        SliderRow(title: "Release speed", value: $speed, range: 0.6...1.6).disabled(instant)
        SliderRow(title: "Swipe sensitivity", value: $sensitivity, range: 0.5...2)
        SwitchRow(title: "Follow flick speed", isOn: $adaptive).disabled(instant)
        SwitchRow(title: "Hold to peek", isOn: $peek).help(
          "Hold a partial swipe, then lift to return.").disabled(instant)
        SwitchRow(title: "Scrub across Spaces", isOn: $sweep).help(
          "Keep dragging to cross several desktops, or reverse before lifting.").disabled(instant)
        SwitchRow(title: "Carry momentum after a flick", isOn: $inertia).disabled(instant || !sweep)
        SwitchRow(title: "Magnetic snapping", isOn: $magnetic).help(
          "Pull the slide toward the nearest desktop and steady it at the center.").disabled(instant)
        SwitchRow(title: "Elastic edges", isOn: $elastic).help(
          "Resist an outward swipe at the first or last desktop.").disabled(instant)
        SwitchRow(title: "Wrap between first and last", isOn: $wrap).help(
          "Swipe outward at either end to reach the opposite desktop.")
        HStack {
          Text("Trackpad haptics")
          Spacer()
          Button("Test") { controller.testHaptics() }.controlSize(.small)
          Toggle("Trackpad haptics", isOn: $haptics).labelsHidden().toggleStyle(.switch)
            .controlSize(.small)
        }
        Divider().padding(.vertical, 2)
        SwitchRow(title: "Use this speed for Control + ← / →", isOn: $shortcuts)
          .help("Applies to the default Move left and Move right shortcuts in Mission Control.")
        SwitchRow(
          title: "Launch at login",
          isOn: Binding(get: { startup.enabled }, set: { startup.change($0) }))
        if startup.needsApproval {
          Button("Allow in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
        }
        HStack {
          Button("Restore gesture defaults") {
            restoreGestureDefaults()
            controller.refresh()
          }.controlSize(.small)
          Spacer()
          Button(control.paused ? "Resume" : control.running ? "Pause" : "Accessibility…") {
            control.change()
          }.controlSize(.small)
          Button("Quit Skip") { NSApp.terminate(nil) }.controlSize(.small)
        }
      }
      // In line with the names in the list on the left, and with the previews on the right.
      .padding(.horizontal, SettingsLayout.inset)
      .padding(.bottom, 18)

      // As wide as the rows and the same distance from the edges, so its corners are concentric
      // with the corners of the window too. Escape and Command-W do the same.
      CloseBar(action: close)
    }
    .padding(SettingsLayout.padding)
    .frame(width: 540)
    // The tint and the edge always fill the window, also if the window is not exactly as tall as the content.
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Color(nsColor: panelTint))
    .overlay(
      // A thin light edge, so the shape of the panel reads on any background.
      RoundedRectangle(cornerRadius: SettingsWindowController.cornerRadius, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        .allowsHitTesting(false)
    )
  }
}

/// The button along the bottom of the window. Quiet: a thin edge at rest, a fill under the pointer.
private struct CloseBar: View {
  let action: () -> Void
  @StateObject private var hover = HoverState()

  var body: some View {
    Button("Close", action: action)
      .buttonStyle(Style(isHovered: hover.isHovered))
      .onHover { hover.isHovered = $0 }
  }

  private struct Style: ButtonStyle {
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
      let shape = RoundedRectangle(cornerRadius: SettingsLayout.rowRadius, style: .continuous)
      configuration.label
        .font(.system(size: 13, weight: .medium))
        .frame(maxWidth: .infinity)
        .frame(height: SettingsLayout.closeButtonHeight)
        .background(
          shape
            .fill(Color.primary.opacity(configuration.isPressed ? 0.11 : (isHovered ? 0.06 : 0)))
            // The fill is there at once and fades when the pointer leaves.
            .animation(isHovered ? nil : .easeOut(duration: 0.15), value: isHovered)
        )
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        .contentShape(shape)
    }
  }
}

/// A setting with a range: the name, a slider, and the value as a multiple of normal.
/// The slider moves in equal steps of "twice as much", so each doubling takes the same distance on it.
private struct SliderRow: View {
  let title: String
  @Binding var value: Double
  let range: ClosedRange<Double>
  @Environment(\.isEnabled) private var isEnabled

  /// The names have one width, so the sliders of two rows start and end on the same lines.
  static let titleWidth: CGFloat = 112

  private var exponent: Binding<Double> {
    Binding(
      get: { log2(value) },
      set: { newValue in
        // A small catch at normal, which is hard to find by hand.
        let snapped = abs(newValue) < 0.05 ? 0 : newValue
        value = min(max(pow(2, snapped), range.lowerBound), range.upperBound)
      }
    )
  }

  var body: some View {
    HStack(spacing: 12) {
      Text(title)
        .frame(width: Self.titleWidth, alignment: .leading)
      GlassSlider(value: exponent, range: log2(range.lowerBound)...log2(range.upperBound))
        .accessibilityLabel(title)
        .accessibilityValue(String(format: "%.1f times", value))
      Text(String(format: "%.1f×", value))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(width: 34, alignment: .trailing)
    }
    .opacity(isEnabled ? 1 : 0.45)
  }
}

/// A setting that is on or off: the name on the left, a switch on the right, in line with the previews.
private struct SwitchRow: View {
  let title: String
  @Binding var isOn: Bool
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    Toggle(isOn: $isOn) {
      Text(title)
        .opacity(isEnabled ? 1 : 0.45)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .toggleStyle(.switch)
    .controlSize(.small)
  }
}

// MARK: - Slider

/// A slider with a Liquid Glass thumb. The thumb gets larger while it is held, and the track shows through it.
private struct GlassSlider: View {
  @Binding var value: Double
  let range: ClosedRange<Double>

  @Environment(\.isEnabled) private var isEnabled
  @StateObject private var press = PressState()

  private static let thumbSize = CGSize(width: 26, height: 16)
  private static let trackHeight: CGFloat = 4
  private static let height: CGFloat = 22

  private var fraction: CGFloat {
    CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
  }

  var body: some View {
    GeometryReader { geometry in
      // The thumb stays inside the track, so its centre moves over this distance.
      let travel = max(geometry.size.width - Self.thumbSize.width, 1)
      let thumbX = travel * min(max(fraction, 0), 1)

      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.primary.opacity(0.14))
          .frame(height: Self.trackHeight)
        Capsule()
          .fill(Color.accentColor)
          .frame(width: thumbX + Self.thumbSize.width / 2, height: Self.trackHeight)
        thumb
          .scaleEffect(press.isPressed ? 1.3 : 1)
          // Larger at once under the pointer, and back with a small bounce when it lets go.
          .animation(
            press.isPressed
              ? .easeOut(duration: 0.1) : .spring(response: 0.3, dampingFraction: 0.6),
            value: press.isPressed
          )
          .offset(x: thumbX)
      }
      .frame(height: geometry.size.height)
      .overlay(
        PointerTracker(isEnabled: isEnabled) { phase, x in
          track(phase, x: x, thumbCentre: thumbX + Self.thumbSize.width / 2, travel: travel)
        }
      )
    }
    .frame(height: Self.height)
    .accessibilityRepresentation {
      Slider(value: $value, in: range)
    }
  }

  @ViewBuilder private var thumb: some View {
    if #available(macOS 26.0, *) {
      Color.clear
        .frame(width: Self.thumbSize.width, height: Self.thumbSize.height)
        .glassEffect(press.isPressed ? .clear : .regular, in: Capsule())
    } else {
      Capsule()
        .fill(Color.white)
        .frame(width: Self.thumbSize.width, height: Self.thumbSize.height)
        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
    }
  }

  private func track(
    _ phase: PointerTracker.Phase, x: CGFloat, thumbCentre: CGFloat, travel: CGFloat
  ) {
    switch phase {
    case .began:
      // A press on the thumb keeps the thumb where it is. A press on the track brings the thumb there.
      let distance = x - thumbCentre
      press.grabOffset = abs(distance) <= Self.thumbSize.width / 2 ? distance : 0
      press.isPressed = true
      if press.grabOffset != 0 { return }
    case .changed:
      break
    case .ended:
      press.isPressed = false
      return
    }
    let centre = x - press.grabOffset
    let fraction = min(max((centre - Self.thumbSize.width / 2) / travel, 0), 1)
    value = range.lowerBound + Double(fraction) * (range.upperBound - range.lowerBound)
  }
}

private final class PressState: ObservableObject {
  @Published var isPressed = false
  /// Where on the thumb the pointer took hold, from the centre of the thumb.
  var grabOffset: CGFloat = 0
}

/// Reports a press and a drag, with the horizontal position in the view.
///
/// An AppKit view and not a SwiftUI gesture, so a drag here can never be taken for a drag of the window.
private struct PointerTracker: NSViewRepresentable {
  enum Phase {
    case began, changed, ended
  }

  var isEnabled: Bool
  var onEvent: (Phase, CGFloat) -> Void

  final class TrackerView: NSView {
    var isEnabled = true
    var onEvent: (Phase, CGFloat) -> Void = { _, _ in }
    private var isTracking = false

    override var mouseDownCanMoveWindow: Bool { false }
    // The first click on a window that is not in front already moves the thumb.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
      guard isEnabled else { return }
      isTracking = true
      send(.began, event)
    }

    override func mouseDragged(with event: NSEvent) {
      guard isTracking else { return }
      send(.changed, event)
    }

    override func mouseUp(with event: NSEvent) {
      guard isTracking else { return }
      isTracking = false
      send(.ended, event)
    }

    private func send(_ phase: Phase, _ event: NSEvent) {
      onEvent(phase, convert(event.locationInWindow, from: nil).x)
    }
  }

  func makeNSView(context: Context) -> TrackerView { TrackerView() }

  func updateNSView(_ view: TrackerView, context: Context) {
    view.isEnabled = isEnabled
    view.onEvent = onEvent
  }
}

/// The Command Line Tools have no support for `@State`, so the hover state is an object.
private final class HoverState: ObservableObject {
  @Published var isHovered = false
}

private struct TransitionRow: View {
  let style: TransitionStyle
  let speed: Double
  let dockMovesWithSpace: Bool
  let isSelected: Bool
  let select: () -> Void

  @StateObject private var hover = HoverState()

  var body: some View {
    Button(action: select) {
      HStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(style.title).font(.system(size: 15, weight: .medium))
            if isSelected {
              Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            }
          }
          Text(style.detail).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        Spacer(minLength: 12)

        TransitionPreview(
          style: style, speed: speed, dockMovesWithSpace: dockMovesWithSpace
        )
      }
      // The same space left of the text as right of the preview.
      .padding(.horizontal, SettingsLayout.inset)
      .padding(.vertical, 3)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: SettingsLayout.rowRadius, style: .continuous)
          .fill(Color.primary.opacity(isSelected ? 0.07 : (hover.isHovered ? 0.045 : 0)))
          // The highlight is there at once and fades when the pointer leaves.
          .animation(hover.isHovered ? nil : .easeOut(duration: 0.15), value: hover.isHovered)
      )
      .overlay(
        // Only the selected row has an edge, so it stays apart from a row that is hovered.
        RoundedRectangle(cornerRadius: SettingsLayout.rowRadius, style: .continuous)
          .strokeBorder(Color.primary.opacity(isSelected ? 0.16 : 0), lineWidth: 1)
      )
      .contentShape(RoundedRectangle(cornerRadius: SettingsLayout.rowRadius, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hover.isHovered = $0 }
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}
struct TransitionPreview: View {
  let style: TransitionStyle
  let speed: Double
  var dockMovesWithSpace = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 45, paused: reduceMotion)) { timeline in
      Canvas { context, size in
        let time = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6.4)
        let leg = Int(time / 1.6)
        let stops: [Double] = [0, 1, 2, 1, 0]
        let duration: Double = style == .gentle ? 0.75 : style == .balanced ? 0.42 : 0.23
        let t = min(1, (time - 1.6 * Double(leg)) * speed / duration)
        let blend = style == .instant ? 1 : t * t * (3 - 2 * t)
        let value = stops[leg] + (stops[leg + 1] - stops[leg]) * blend
        drawSlide(in: &context, size: size, position: reduceMotion ? 1 : value)
      }
    }.frame(width: 188, height: 56).accessibilityHidden(true)
  }
  // MARK: - Shared drawing

  // The spaces have the shape of the display, and the same size in every preview.
  private static let spaceWidth: CGFloat = 60
  private static let spaceHeight: CGFloat = 60 / 1.52
  /// The corner radius of the display frame and of every space. The spaces are round in all previews,
  /// also for a transition with square corners and when the "Rounded corners" setting is off: the
  /// previews are there to show the motion, and they read better as one set.
  /// Larger than life: at this size the real radius is about 1 point.
  private static let cornerRadius: CGFloat = 5

  private static let skeleton = Color.primary

  /// True when the Dock is drawn in each space and moves with it. False when it is drawn on the display:
  /// in the macOS transition the Dock stays there and only the desktops move below it.
  private var dockInSpace: Bool {
    false
  }

  /// A bar at the bottom centre of a screen. Its size follows the screen, so it grows with the display.
  private static func dock(in screen: CGRect) -> Path {
    let width = screen.width * 0.4
    let height = screen.height * 0.1
    let rect = CGRect(
      x: screen.midX - width / 2, y: screen.maxY - height - screen.height * 0.075,
      width: width, height: height
    )
    return Path(roundedRect: rect, cornerRadius: height * 0.4, style: .continuous)
  }

  /// A small pill at the top centre of the display.
  private static func island(in screen: CGRect) -> Path {
    let width = screen.width * 0.15
    let height = screen.height * 0.085
    let rect = CGRect(
      x: screen.midX - width / 2, y: screen.minY + screen.height * 0.07,
      width: width, height: height
    )
    return Path(roundedRect: rect, cornerRadius: height / 2, style: .circular)
  }

  /// One dot for space 1, two for space 2, three for space 3, in the middle of the screen.
  private static func dots(for index: Int, in screen: CGRect) -> Path {
    let count = index + 1
    let radius = screen.width * 0.03
    let step = screen.width * 0.11
    var path = Path()
    for dot in 0..<count {
      let x = screen.midX + (CGFloat(dot) - CGFloat(count - 1) / 2) * step
      path.addEllipse(
        in: CGRect(x: x - radius, y: screen.midY - radius, width: radius * 2, height: radius * 2))
    }
    return path
  }

  /// The blue display frame with its island, and its Dock when the Dock does not move with the spaces.
  private func drawDisplay(in context: inout GraphicsContext, frame: CGRect, scale: CGFloat = 1) {
    let path = Path(
      roundedRect: frame.insetBy(dx: 0.75, dy: 0.75), cornerRadius: Self.cornerRadius * scale,
      style: .continuous)
    context.fill(path, with: .color(.accentColor.opacity(0.22)))
    context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
    // The island is part of the display in every transition.
    context.fill(Self.island(in: frame), with: .color(.accentColor))
    if !dockInSpace {
      context.fill(Self.dock(in: frame), with: .color(.accentColor.opacity(0.85)))
    }
  }
  private func drawSlide(in context: inout GraphicsContext, size: CGSize, position: Double) {
    let gap: CGFloat = 3
    let spaceRadius = Self.cornerRadius

    let total = Self.spaceWidth * 3 + gap * 2
    let originX = (size.width - total) / 2
    let centreY = size.height / 2

    for index in 0..<3 {
      let rect = CGRect(
        x: originX + CGFloat(index) * (Self.spaceWidth + gap), y: centreY - Self.spaceHeight / 2,
        width: Self.spaceWidth, height: Self.spaceHeight
      )
      let path = Path(
        roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: spaceRadius, style: .continuous)

      context.fill(path, with: .color(Self.skeleton.opacity(0.2)))
      context.stroke(path, with: .color(Self.skeleton.opacity(0.3)), lineWidth: 1)
      context.fill(Self.dots(for: index, in: rect), with: .color(Self.skeleton.opacity(0.35)))
      if dockInSpace {
        context.fill(Self.dock(in: rect), with: .color(Self.skeleton.opacity(0.3)))
      }
    }
    let scale: CGFloat = 1
    let width = Self.spaceWidth * scale
    let height = Self.spaceHeight * scale
    let centreX = originX + Self.spaceWidth / 2 + CGFloat(position) * (Self.spaceWidth + gap)
    let display = CGRect(
      x: centreX - width / 2, y: centreY - height / 2, width: width, height: height)
    drawDisplay(in: &context, frame: display, scale: scale)
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
final class SkipController: NSObject, NSApplicationDelegate, ObservableObject {
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    customize()
    return true
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    let event = NSAppleEventManager.shared().currentAppleEvent
    let login =
      event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
      == OSType(keyAELaunchedAsLogInItem)
    if !login && !CommandLine.arguments.contains("--background") && AXIsProcessTrusted() {
      customize()
    }
  }
  lazy var guide = AccessGuide()
  @objc func showGuide() { guide.show() }
  @Published var paused = false
  @Published var running = false
  override init() {
    super.init()
    refresh()
    let workspace = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
      workspace.addObserver(self, selector: #selector(recover), name: name, object: nil)
    }
    workspace.addObserver(
      self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(recover), name: NSApplication.didChangeScreenParametersNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(syncLogin), name: NSApplication.didBecomeActiveNotification,
      object: nil)
    let watch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      guard let self else { return }
      if !self.running || !AXIsProcessTrusted() || self.guide.awaitingGrant || self.swipeDisabled {
        self.refresh()
      }
    }
    watch.tolerance = 0.5
  }
  var swipeDisabled: Bool { swipeTap.map { !CGEvent.tapIsEnabled(tap: $0) } ?? true }
  @objc func syncLogin() { Startup.shared.sync() }
  @objc func sleeping() {
    clearMotion()
    if let tap = swipeTap {
      CFMachPortInvalidate(tap)
      swipeTap = nil
    }
  }
  @objc func recover() {
    sleeping()
    refresh()
  }
  let settings = SettingsWindowController()
  @objc func customize() {
    syncLogin()
    settings.show()
    if !AXIsProcessTrusted() { showGuide() }
  }
  @objc func testHaptics() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { pulse(false, preview: true) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { pulse(true, preview: true) }
  }
  func refresh() {
    let trusted = AXIsProcessTrusted()
    if let port = swipeTap, !CFMachPortIsValid(port) {
      clearMotion()
      swipeTap = nil
    }
    if trusted && !paused && swipeTap == nil { installTap() }
    if let t = swipeTap {
      let enable = trusted && !paused
      if CGEvent.tapIsEnabled(tap: t) != enable {
        clearMotion()
        CGEvent.tapEnable(tap: t, enable: enable)
      }
    }
    running = trusted && !paused && (swipeTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false)
    if trusted && guide.awaitingGrant {
      guide.awaitingGrant = false
      guide.panel.orderOut(nil)
    }
  }
  @objc func change() {
    if running || paused {
      paused.toggle()
      clearMotion()
      refresh()
    } else {
      showGuide()
    }
  }
}
let controller = SkipController()
app.delegate = controller
if CommandLine.arguments.contains("--check") {
  print("Tap active:", controller.running)
  if controller.running {
    controller.change()
    precondition(!controller.running)
    controller.change()
    print("Resumed:", controller.running)
  }
  controller.sleeping()
  precondition(swipeTap == nil)
  controller.recover()
  print("Recovery:", controller.running)
  exit(controller.running ? 0 : 1)
}
if CommandLine.arguments.contains("--enable-login") {
  Startup.shared.sync()
  if !Startup.shared.enabled { Startup.shared.change(true) }
}
if CommandLine.arguments.contains("--guide") || !AXIsProcessTrusted() {
  DispatchQueue.main.async { controller.showGuide() }
}

app.run()
