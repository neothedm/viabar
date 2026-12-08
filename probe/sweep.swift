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

let callback: IOHIDReportCallback = { context, _, sender, type, reportID, report, reportLength in
    let buf = UnsafeBufferPointer(start: report, count: reportLength).map { $0 }
    if type == kIOHIDReportTypeInput && reportID == 1 && buf.count >= 8 {
        // standard keyboard report (8 bytes); VIA response would be 32+ bytes
        if buf.count >= 32 {
            print("LONG INPUT id=\(reportID): \(buf.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " "))")
            lock.lock(); responses.append(buf); lock.unlock(); sema.signal()
        }
        return
    }
    print("REPORT IN type=\(type) id=\(reportID) len=\(buf.count): \(buf.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " "))")
    lock.lock(); responses.append(buf); lock.unlock(); sema.signal()
}

IOHIDManagerRegisterInputReportCallback(manager, callback, nil)
IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
RunLoop.current.run(until: Date().addingTimeInterval(0.3))

guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { exit(1) }
let rawDev = devices.first { (IOHIDDeviceGetProperty($0, "PrimaryUsagePage" as CFString) as? Int) == 0xFF60 }!
let kbDev = devices.first { (IOHIDDeviceGetProperty($0, "PrimaryUsagePage" as CFString) as? Int) == 1 &&
                          (IOHIDDeviceGetProperty($0, "PrimaryUsage" as CFString) as? Int) == 6 &&
                          (IOHIDDeviceGetProperty($0, "MaxInputReportLength" as CFString) as? Int ?? 0) >= 64 }

func trySend(_ dev: IOHIDDevice, _ type: IOHIDReportType, _ rid: Int, _ payload: [UInt8], _ label: String) -> Bool {
    var buf = payload + [UInt8](repeating: 0, count: max(0, 32 - payload.count))
    let kr = buf.withUnsafeBytes { raw in
        IOHIDDeviceSetReport(dev, type, rid, raw.bindMemory(to: UInt8.self).baseAddress!, 32)
    }
    if kr != 0 { return false }
    if sema.wait(timeout: .now() + 0.4) == .success {
        lock.lock(); let r = responses; lock.unlock()
        print(">>> RESPONSE for \(label): \(r.last!.map { String(format: "%02x", $0) }.joined(separator: " "))")
        return true
    }
    return false
}

// Sweep: various first bytes on FF60 output+feature, plus keyboard collection feature
if let kb = kbDev {
    print("keyboard dev with big reports found")
    for cmd: UInt8 in [0x00, 0x01, 0x02, 0x7e, 0x7f, 0xfe] {
        _ = trySend(kb, kIOHIDReportTypeFeature, 0, [cmd], "kb feature 0x\(String(cmd, radix: 16))")
        _ = trySend(kb, kIOHIDReportTypeFeature, 3, [cmd], "kb feature3 0x\(String(cmd, radix: 16))")
        _ = trySend(kb, kIOHIDReportTypeOutput, 0, [cmd], "kb output 0x\(String(cmd, radix: 16))")
    }
}

for cmd: UInt8 in [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x11, 0x12, 0x7e, 0x7f, 0xfe] {
    if trySend(rawDev, kIOHIDReportTypeOutput, 0, [cmd], "raw out 0x\(String(cmd, radix: 16))") { exit(0) }
    if trySend(rawDev, kIOHIDReportTypeFeature, 0, [cmd], "raw feat 0x\(String(cmd, radix: 16))") { exit(0) }
    // variant with leading zero byte
    if trySend(rawDev, kIOHIDReportTypeOutput, 0, [0x00, cmd], "raw out 00,0x\(String(cmd, radix: 16))") { exit(0) }
}
print("sweep done, no response")
