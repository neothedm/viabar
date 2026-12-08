import Foundation
import IOKit
import IOKit.hid

/// Errors surfaced to the UI.
enum VIAError: LocalizedError {
    case noRawCollection
    case deviceLost
    case timeout(command: UInt8)
    case badResponse(command: UInt8, response: [UInt8])

    var errorDescription: String? {
        switch self {
        case .noRawCollection:
            return "Keyboard found but no VIA raw HID collection (usage 0xFF60/0x61). The firmware may not expose a VIA config channel."
        case .deviceLost:
            return "Keyboard disconnected."
        case .timeout(let cmd):
            return "Keyboard did not respond to command 0x\(String(cmd, radix: 16)). If connected via a 2.4G dongle, try a wired (USB cable) connection — some boards only expose the config channel over cable."
        case .badResponse(let cmd, let resp):
            let hex = resp.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ")
            return "Unexpected response to 0x\(String(cmd, radix: 16)): \(hex)"
        }
    }
}

/// Low-level VIA keyboard connection over IOKit raw HID.
///
/// Protocol (verified against the official VIA web app):
/// - Commands: 32-byte payload, first byte = command id, sent as an output
///   report with report id 0 on the collection with usage page 0xFF60 / usage 0x61.
/// - Responses: input report on the same collection. IOKit delivers the 32 bytes
///   without a report-id prefix, so byte 0 echoes the command id and the payload follows.
final class VIAKeyboard: @unchecked Sendable {
    enum ConnectionState: Equatable {
        case disconnected
        case searching
        case connecting
        case connected(vendorID: Int, productID: Int, name: String)
        case failed(String)
    }

    var onStateChange: ((ConnectionState) -> Void)?
    /// Called on `delegateQueue` whenever an unsolicited input report arrives.
    var onInputReport: (([UInt8]) -> Void)?

    private let vendorID: Int
    private let productID: Int
    private let delegateQueue = DispatchQueue(label: "viabar.via.keyboard")

    private var manager: IOHIDManager?
    private var rawDevice: IOHIDDevice?
    /// The request waiting for a reply. `token` is unique per request, so a
    /// late timeout can never resume a newer request (a double resume crashes).
    private var pendingCommand: (token: UInt64, command: UInt8, continuation: CheckedContinuation<[UInt8], Error>)?
    private var nextToken: UInt64 = 0
    private let stateLock = NSLock()

    init(vendorID: Int, productID: Int) {
        self.vendorID = vendorID
        self.productID = productID
    }

    // MARK: - Lifecycle

    func start() {
        delegateQueue.async { [weak self] in
            self?.startInternal()
        }
    }

    func stop() {
        delegateQueue.async { [weak self] in
            guard let self, let manager = self.manager else { return }
            self.manager = nil
            self.rawDevice = nil
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            self.setState(.disconnected)
        }
    }

    private func startInternal() {
        guard manager == nil else { return }
        setState(.searching)

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        // We want all interfaces of the device; filter by VID/PID only.
        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: vendorID,
            kIOHIDProductIDKey as String: productID,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        let ctx = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, result, _, device in
            guard let context else { return }
            let kb = Unmanaged<VIAKeyboard>.fromOpaque(context).takeUnretainedValue()
            kb.delegateQueue.async { kb.handleDeviceMatched(result, device) }
        }, ctx)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let kb = Unmanaged<VIAKeyboard>.fromOpaque(context).takeUnretainedValue()
            kb.delegateQueue.async { kb.handleDeviceRemoved(device) }
        }, ctx)

        IOHIDManagerRegisterInputReportCallback(manager, { context, _, _, _, reportID, report, reportLength in
            guard let context, reportLength > 0 else { return }
            let kb = Unmanaged<VIAKeyboard>.fromOpaque(context).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
            kb.delegateQueue.async { kb.handleInputReport(UInt32(reportID), bytes) }
        }, ctx)

        // Callbacks are dispatched to delegateQueue; the main run loop suffices.
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func handleDeviceMatched(_ result: IOReturn, _ device: IOHIDDevice) {
        guard result == kIOReturnSuccess, rawDevice == nil else { return }
        let page = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? 0
        let usage = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? Int ?? 0
        guard page == 0xFF60, usage == 0x61 else { return }

        let name = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) ?? "VIA Keyboard"
        rawDevice = device
        setState(.connecting)

        // Give the device a moment, then verify the protocol answers.
        delegateQueue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.rawDevice != nil else { return }
            Task { [weak self] in
                guard let self else { return }
                do {
                    _ = try await VIAProtocol(self).getProtocolVersion()
                    self.setState(.connected(vendorID: self.vendorID, productID: self.productID, name: name))
                } catch {
                    // Still mark connected if we at least have the device, but surface the problem.
                    self.setState(.failed("\(error.localizedDescription)"))
                }
            }
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        guard let rawDevice else { return }
        if CFHash(rawDevice) == CFHash(device) {
            self.rawDevice = nil
            setState(.searching)
        }
    }

    private func handleInputReport(_ reportID: UInt32, _ bytes: [UInt8]) {
        // VIA responses are raw reports (report id 0). Keyboard typing reports
        // come with their own ids; ignore anything that is not a raw report.
        guard reportID == 0, bytes.count >= 1 else {
            onInputReport?(bytes)
            return
        }
        stateLock.lock()
        var toResume: (token: UInt64, command: UInt8, continuation: CheckedContinuation<[UInt8], Error>)?
        if let pending = pendingCommand, pending.command == bytes[0] {
            pendingCommand = nil
            toResume = pending
        }
        stateLock.unlock()
        toResume?.continuation.resume(returning: bytes)
        // Non-matching raw reports are ignored (stale responses etc).
    }

    private func setState(_ state: ConnectionState) {
        NSLog("[ViaBar] state: \(state)")
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(state)
        }
    }

    // MARK: - Commands

    /// Send a VIA command and wait for the echoed response.
    func command(_ cmd: UInt8, args: [UInt8] = [], timeout: TimeInterval = 2.0) async throws -> [UInt8] {
        NSLog("[ViaBar] -> cmd 0x%02x args=%@", cmd, args.map { String(format: "%02x", $0) }.joined(separator: " "))
        guard !Task.isCancelled else { throw CancellationError() }
        guard let device = rawDevice else { throw VIAError.deviceLost }

        var payload = [UInt8](repeating: 0, count: 32)
        payload[0] = cmd
        for (i, arg) in args.prefix(31).enumerated() {
            payload[1 + i] = arg
        }

        return try await withCheckedThrowingContinuation { continuation in
            stateLock.lock()
            if pendingCommand != nil {
                stateLock.unlock()
                continuation.resume(throwing: VIAError.timeout(command: cmd))
                return
            }
            nextToken &+= 1
            let token = nextToken
            pendingCommand = (token, cmd, continuation)
            stateLock.unlock()

            let kr = payload.withUnsafeBytes { raw in
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0,
                                     raw.bindMemory(to: UInt8.self).baseAddress!, 32)
            }
            guard kr == kIOReturnSuccess else {
                stateLock.lock()
                let mine = pendingCommand?.token == token
                if mine { pendingCommand = nil }
                stateLock.unlock()
                if mine { continuation.resume(throwing: VIAError.timeout(command: cmd)) }
                return
            }

            // Timeout watchdog.
            delegateQueue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                var stale: CheckedContinuation<[UInt8], Error>?
                if let pending = self.pendingCommand, pending.token == token {
                    self.pendingCommand = nil
                    stale = pending.continuation
                }
                self.stateLock.unlock()
                stale?.resume(throwing: VIAError.timeout(command: cmd))
            }
        }
    }

    /// Validate that a response echoes our command (byte 0) and return its payload.
    static func payload(of response: [UInt8], command: UInt8) throws -> [UInt8] {
        guard response.count >= 1, response[0] == command else {
            throw VIAError.badResponse(command: command, response: response)
        }
        return Array(response)
    }
}
