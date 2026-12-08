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

var responses: [[UInt8]] = []
let sema = DispatchSemaphore(value: 0)
let lock = NSLock()

let callback: IOHIDReportCallback = { context, _, sender, type, reportID, report, reportLength in
    let buf = UnsafeBufferPointer(start: report, count: reportLength).map { $0 }
    print("REPORT IN type=\(type) id=\(reportID) len=\(buf.count): \(buf.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " "))")
    lock.lock(); responses.append(buf); lock.unlock()
    sema.signal()
}

IOHIDManagerRegisterInputReportCallback(manager, callback, nil)
IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
RunLoop.current.run(until: Date().addingTimeInterval(0.5))

guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
    print("no devices set"); exit(1)
}
print("device count: \(devices.count)")

for dev in devices {
    print("---- IOHIDDevice ----")
    for key in ["Product", "Transport", "PrimaryUsagePage", "PrimaryUsage", "UsagePage", "Usage", "ReportInterval", "MaxInputReportLength", "MaxFeatureReportLength", "MaxOutputReportLength"] {
        if let v = IOHIDDeviceGetProperty(dev, key as CFString) {
            print("  \(key): \(v)")
        }
    }
    if let elements = IOHIDDeviceCopyMatchingElements(dev, nil, IOOptionBits(kIOHIDOptionsTypeNone)) {
        let arr = elements as! [IOHIDElement]
        print("  report elements: \(arr.count)")
        var seen = Set<String>()
        for elem in arr {
            let line = "   type=\(IOHIDElementGetType(elem)) reportID=\(IOHIDElementGetReportID(elem)) size=\(IOHIDElementGetReportSize(elem)) count=\(IOHIDElementGetReportCount(elem))"
            if !seen.contains(line) { seen.insert(line); print(line) }
        }
    }
}

// Try sending GET_PROTOCOL_VERSION (0x01) with device-level seize + device callback
for dev in devices {
    let page = IOHIDDeviceGetProperty(dev, "PrimaryUsagePage" as CFString) as? Int ?? 0
    let usage = IOHIDDeviceGetProperty(dev, "PrimaryUsage" as CFString) as? Int ?? 0
    if page != 0xFF60 || usage != 0x61 { continue }
    print("Found VIA raw collection; seizing + device-level callback...")
    let openKr = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
    print("seize open kr=\(openKr)")
    let devBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: 1024)
    devBuf.initialize(repeating: 0, count: 1024)
    IOHIDDeviceRegisterInputReportCallback(dev, devBuf, 1024, callback, nil)
    IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    for (typeName, rtype) in [("output", kIOHIDReportTypeOutput), ("feature", kIOHIDReportTypeFeature)] {
        var buf = [UInt8](repeating: 0, count: 32)
        buf[0] = 0x01 // GET_PROTOCOL_VERSION
        let kr = buf.withUnsafeBytes { raw in
            IOHIDDeviceSetReport(dev, rtype, 0, raw.bindMemory(to: UInt8.self).baseAddress!, 32)
        }
        print("sent \(typeName) -> kr=\(kr)")
        if sema.wait(timeout: .now() + 3) == .success {
            print(">>> RESPONSE via \(typeName)")
            lock.lock(); let r = responses; lock.unlock()
            print(r.map { $0.map { String(format: "%02x", $0) }.joined(separator: " ") })
            exit(0)
        }
    }
    // Also try polling a feature report
    var rbuf = [UInt8](repeating: 0, count: 32)
    var rlen = 32
    let gr = rbuf.withUnsafeMutableBytes { raw in
        IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, 0, raw.bindMemory(to: UInt8.self).baseAddress!, &rlen)
    }
    print("getReport feature kr=\(gr) len=\(rlen): \(rbuf.map { String(format: "%02x", $0) }.joined(separator: " "))")
}
print("no response anywhere")
