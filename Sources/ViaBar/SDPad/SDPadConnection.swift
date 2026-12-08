import Foundation
import IOKit
import IOKit.hid

/// The configuration channel of one plugged-in pad. Requests are serialized:
/// the pad must answer each frame before the next is sent, or it stops
/// accepting frames until replugged.
@MainActor
final class SDPadConnection {
    let device: IOHIDDevice
    let vendorID: Int
    let productID: Int
    let locationID: Int
    let productName: String
    let spec: SDPadSpec

    /// Frames the pad sends on its own (e.g. lighting status), not answers.
    var onUnsolicited: (([UInt8]) -> Void)?

    private(set) var isGone = false
    private var waiter: (expect: UInt8, token: UInt64, continuation: CheckedContinuation<[UInt8], Error>)?
    private var nextToken: UInt64 = 0
    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []

    init(device: IOHIDDevice, spec: SDPadSpec) {
        self.device = device
        self.spec = spec
        vendorID = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int ?? 0
        productID = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
        locationID = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? Int ?? 0
        productName = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "SIDE-KEYBOARD"
    }

    // MARK: - Requests

    /// Send `[0x06] + payload` and wait for the matching `AA <cmd>` reply.
    func request(_ payload: [UInt8], timeout: Double = 1.5) async throws -> [UInt8] {
        await acquire()
        defer { release() }
        guard !isGone else { throw SDPadError.disconnected }

        var frame = [UInt8](repeating: 0, count: 64)
        frame[0] = 0x06
        for (i, byte) in payload.prefix(63).enumerated() { frame[1 + i] = byte }
        let command = payload[0]
        let expect = command == SDPadCommand.readKeys ? SDPadCommand.readKeysReply : command

        nextToken += 1
        let token = nextToken
        return try await withCheckedThrowingContinuation { continuation in
            waiter = (expect, token, continuation)
            let kr = frame.withUnsafeBufferPointer { buf in
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, buf.baseAddress!, buf.count)
            }
            guard kr == kIOReturnSuccess else {
                finish(token: token, with: .failure(SDPadError.writeFailed(kr)))
                return
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                self?.finish(token: token, with: .failure(SDPadError.timeout(command: command)))
            }
        }
    }

    /// Called by discovery for every input report from this device.
    func handleReport(_ bytes: [UInt8]) {
        guard bytes.count >= 2, bytes[0] == 0xAA else { return }
        if let waiter, waiter.expect == bytes[1] {
            finish(token: waiter.token, with: .success(bytes))
        } else {
            onUnsolicited?(bytes)
        }
    }

    func markGone() {
        isGone = true
        if let waiter { finish(token: waiter.token, with: .failure(SDPadError.disconnected)) }
    }

    private func finish(token: UInt64, with result: Result<[UInt8], Error>) {
        guard let waiter, waiter.token == token else { return }
        self.waiter = nil
        waiter.continuation.resume(with: result)
    }

    // MARK: - Serialization

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { queue.append($0) }
    }

    private func release() {
        if queue.isEmpty {
            busy = false
        } else {
            queue.removeFirst().resume()
        }
    }
}

/// Watches USB for SIDE-KEYBOARD pads and reports them as they come and go.
@MainActor
final class SDPadDiscovery {
    var onAdded: ((SDPadConnection) -> Void)?
    var onRemoved: ((SDPadConnection) -> Void)?

    private var manager: IOHIDManager?
    private var connections: [SDPadConnection] = []

    func start() {
        guard manager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        let matches: [[String: Any]] = SDPadCatalog.vendorIDs.map {
            [kIOHIDVendorIDKey as String: $0,
             kIOHIDPrimaryUsagePageKey as String: 0xFF00,
             kIOHIDPrimaryUsageKey as String: 2]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, result, _, device in
            guard let context, result == kIOReturnSuccess else { return }
            let me = Unmanaged<SDPadDiscovery>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { me.deviceMatched(device) }
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let me = Unmanaged<SDPadDiscovery>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { me.deviceRemoved(device) }
        }, ctx)
        IOHIDManagerRegisterInputReportCallback(manager, { context, _, sender, _, _, report, length in
            guard let context, let sender, length > 0 else { return }
            let me = Unmanaged<SDPadDiscovery>.fromOpaque(context).takeUnretainedValue()
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            MainActor.assumeIsolated { me.connection(for: device)?.handleReport(bytes) }
        }, ctx)

        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func connection(for device: IOHIDDevice) -> SDPadConnection? {
        connections.first { CFEqual($0.device, device) }
    }

    private func deviceMatched(_ device: IOHIDDevice) {
        guard connection(for: device) == nil else { return }
        let vid = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int ?? 0
        let pid = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
        guard let spec = SDPadCatalog.spec(vendorID: vid, productID: pid) else { return }
        let connection = SDPadConnection(device: device, spec: spec)
        connections.append(connection)
        NSLog("[ViaBar] pad attached: %@ %04x:%04x", spec.name, vid, pid)
        onAdded?(connection)
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        guard let connection = connection(for: device) else { return }
        connections.removeAll { $0 === connection }
        connection.markGone()
        NSLog("[ViaBar] pad detached: %@", connection.spec.name)
        onRemoved?(connection)
    }
}
