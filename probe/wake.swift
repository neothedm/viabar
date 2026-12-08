import Foundation
import IOKit
import IOKit.hid

let vid = 0x342D
let pid = 0xE491

let matchDict: [String: Any] = [
    kIOHIDVendorIDKey as String: vid,
    kIOHIDProductIDKey as String: pid,
]

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, matchDict as CFDictionary)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)

let lock = NSLock()
var responses: [[UInt8]] = []
let sema = DispatchSemaphore(value: 0)
var sawKeyReport = false

let callback: IOHIDReportCallback = { context, _, sender, type, reportID, report, reportLength in
    let buf = UnsafeBufferPointer(start: report, count: reportLength).map { $0 }
    let isKey = type == kIOHIDReportTypeInput && reportID == 1
    if !isKey {
        print("REPORT IN type=\(type) id=\(reportID) len=\(buf.count): \(buf.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " "))")
        lock.lock(); responses.append(buf); lock.unlock()
        sema.signal()
    } else if !sawKeyReport {
        sawKeyReport = true
        print(">>> detected keypress activity from keyboard (device is awake)")
    }
}

IOHIDManagerRegisterInputReportCallback(manager, callback, nil)
IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
RunLoop.current.run(until: Date().addingTimeInterval(0.3))

guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>,
      let dev = devices.first(where: {
        (IOHIDDeviceGetProperty($0, "PrimaryUsagePage" as CFString) as? Int) == 0xFF60
      }) else {
    print("No VIA raw collection found")
    exit(1)
}

print("Waiting 8s — TAP SOME KEYS ON THE KEYBOARD NOW...")
let deadline = Date().addingTimeInterval(8)
while Date() < deadline && !sawKeyReport {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
if !sawKeyReport { print("(no key activity detected — keyboard may be asleep or on battery-off)") }

print("Sending GET_PROTOCOL_VERSION on FF60 collection...")
for round in 1...3 {
    var buf = [UInt8](repeating: 0, count: 32)
    buf[0] = 0x01
    let kr = buf.withUnsafeBytes { raw in
        IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, raw.bindMemory(to: UInt8.self).baseAddress!, 32)
    }
    print("round \(round): send kr=\(kr)")
    if sema.wait(timeout: .now() + 2) == .success {
        lock.lock(); let r = responses; lock.unlock()
        print(">>> RESPONSE: \(r.map { $0.map { String(format: "%02x", $0) }.joined(separator: " ") })")
        exit(0)
    }
}
print("no response after 3 rounds")
exit(1)
