import Foundation
import AppKit

/// All actions: loaded from ~/.config/viabar/actions, their hotkeys registered,
/// and run when a key sends one.
@MainActor
final class ActionLibrary: ObservableObject {
    static let shared = ActionLibrary()

    @Published private(set) var actions: [Action] = []
    @Published private(set) var fileWarnings: [String] = []
    /// Hotkeys that couldn't be registered (usually taken by another app), by action.
    @Published private(set) var hotkeyProblems: [UUID: String] = [:]
    @Published private(set) var lastRuns: [UUID: RunRecord] = [:]
    @Published private(set) var runningCount: [UUID: Int] = [:]
    @Published private(set) var shortcutNames: [String] = []
    /// Last reported state per action ("on", "mac", …), from "@state" lines,
    /// status checks or `viabar state`.
    @Published private(set) var states: [UUID: String] = [:]

    private var files: [UUID: URL] = [:]
    private var registrations: [UUID: (hotkey: Hotkey, token: UInt32)] = [:]
    private var processes: [UUID: [Process]] = [:]
    private var waiting: [UUID: Int] = [:]
    /// Status commands: when each last ran, and which are running now.
    private var statusLastRun: [String: Date] = [:]
    private var statusRunning: Set<String> = []
    private var statusTimer: Timer?
    /// Runs whose output included an "@state" line.
    private var reportedState: Set<UUID> = []

    nonisolated static let stateNotification = Notification.Name("local.viabar.state")

    struct RunRecord: Equatable {
        var started: Date
        var finished: Date?
        var exitCode: Int32?
        var output: String
        var succeeded: Bool { exitCode == 0 }
    }

    static var directory: URL { ConfigPaths.root.appendingPathComponent("actions", isDirectory: true) }
    private var folder: JSONDirectory { JSONDirectory(url: Self.directory, fallbackName: "action") }

    private init() {
        reload()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { ActionLibrary.shared.pollStatuses() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            // Give the network a moment to come back.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                ActionLibrary.shared.pollStatuses(force: true)
            }
        }
        // `viabar state <action> <state>` from the command line.
        DistributedNotificationCenter.default().addObserver(
            forName: Self.stateNotification, object: nil, queue: .main) { note in
            let info = note.userInfo
            guard let target = info?["action"] as? String, let state = info?["state"] as? String else { return }
            MainActor.assumeIsolated { ActionLibrary.shared.setState(state, forActionNamed: target) }
        }
    }

    // MARK: - Files

    func reload() {
        var warnings: [String] = []
        let found = folder.load(Action.self, warn: { warnings.append($0) })
        let owners = JSONDirectory.idOwners(found, id: \.id)
        var loaded: [Action] = []
        var newFiles: [UUID: URL] = [:]
        for (url, file) in found {
            var action = file
            if action.name.isEmpty { action.name = url.deletingPathExtension().lastPathComponent }
            if owners[action.id] != url || newFiles[action.id] != nil { action.id = UUID() }
            newFiles[action.id] = url
            loaded.append(action)
            // Normalise the file (adds a missing id so it stays stable); no-op if unchanged.
            try? JSONFile.write(action, to: url)
        }
        files = newFiles
        if actions != loaded { actions = loaded }
        if fileWarnings != warnings { fileWarnings = warnings }
        registerHotkeys()
        pollStatuses()
        KeyLights.shared.refresh()
    }

    private func store(_ action: Action) {
        let current = files[action.id]
        let others = files.filter { $0.key != action.id }.map(\.value)
        let url = folder.file(for: action.name, keeping: current, taken: others)
        do {
            try JSONFile.write(action, to: url)
            if let current, current.standardizedFileURL != url.standardizedFileURL {
                try? FileManager.default.removeItem(at: current)
            }
            files[action.id] = url
        } catch {
            NSLog("[ViaBar] couldn't save action %@: %@", action.name, error.localizedDescription)
        }
    }

    func fileURL(for id: UUID) -> URL? { files[id] }

    // MARK: - Editing

    /// A new shell action with the next free hotkey.
    @discardableResult
    func create(name: String = "New Action") -> Action {
        var action = Action(name: uniqueName(name), run: .shell(command: ""))
        action.hotkey = nextFreeHotkey()
        actions.append(action)
        store(action)
        registerHotkeys()
        return action
    }

    func update(_ action: Action) {
        guard let index = actions.firstIndex(where: { $0.id == action.id }), actions[index] != action else { return }
        actions[index] = action
        store(action)
        registerHotkeys()
        pollStatuses()
        KeyLights.shared.refresh()
    }

    func delete(_ id: UUID) {
        actions.removeAll { $0.id == id }
        if let url = files.removeValue(forKey: id) { try? FileManager.default.removeItem(at: url) }
        lastRuns[id] = nil
        registerHotkeys()
    }

    func action(_ id: UUID) -> Action? { actions.first { $0.id == id } }

    private func uniqueName(_ base: String) -> String {
        let names = Set(actions.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// The first combination from the pool that no action uses and macOS lets us register.
    func nextFreeHotkey(excluding id: UUID? = nil) -> Hotkey? {
        let used = Set(actions.filter { $0.id != id }.compactMap(\.hotkey))
        for candidate in Hotkey.pool where !used.contains(candidate) {
            // Probe: a combination another app holds can't be registered.
            if let token = HotkeyCenter.shared.register(candidate, handler: {}) {
                HotkeyCenter.shared.unregister(token)
                return candidate
            }
        }
        return nil
    }

    // MARK: - Lookup for key labels

    func action(for hotkey: Hotkey?) -> Action? {
        guard let hotkey else { return nil }
        return actions.first { $0.hotkey == hotkey }
    }

    func action(forQMK value: UInt16) -> Action? {
        action(for: Hotkey(qmkKeycode: value))
    }

    func action(forPad entry: SDPadKeyEntry) -> Action? {
        guard entry.kind == .keystroke else { return nil }
        return action(for: Hotkey(hidModifiers: entry.modifiers, usage: entry.usage))
    }

    // MARK: - Hotkeys

    private func registerHotkeys() {
        var problems: [UUID: String] = [:]
        var claimed: [Hotkey: UUID] = [:]
        let wanted = Dictionary(actions.compactMap { a in a.hotkey.map { (a.id, $0) } },
                                uniquingKeysWith: { first, _ in first })

        // Drop registrations that changed or whose action is gone.
        for (id, registration) in registrations where wanted[id] != registration.hotkey {
            HotkeyCenter.shared.unregister(registration.token)
            registrations[id] = nil
        }
        for action in actions {
            guard let hotkey = action.hotkey else { continue }
            if let other = claimed[hotkey] {
                problems[action.id] = "Same hotkey as “\(self.action(other)?.name ?? "another action")”"
                continue
            }
            claimed[hotkey] = action.id
            if registrations[action.id] != nil { continue }
            let id = action.id
            if let token = HotkeyCenter.shared.register(hotkey, handler: { [weak self] in self?.trigger(id) }) {
                registrations[id] = (hotkey, token)
            } else {
                problems[id] = "\(hotkey.display) is in use by another app or macOS"
            }
        }
        if hotkeyProblems != problems { hotkeyProblems = problems }
    }

    // MARK: - Running

    /// A key sent the action's hotkey (or Run Now was clicked).
    func trigger(_ id: UUID) {
        guard let action = action(id) else { return }
        let running = runningCount[id, default: 0] > 0
        if running {
            switch action.whileRunning {
            case .runAgain:
                break
            case .ignore:
                return
            case .wait:
                waiting[id, default: 0] += 1
                return
            case .restart:
                processes[id]?.forEach { $0.terminate() }
                waiting[id] = 0
            }
        }
        start(action)
    }

    private func start(_ action: Action) {
        let id = action.id
        let hud = action.hud
        if hud.enabled, hud.source == .fixed, !hud.text.isEmpty {
            HUDController.shared.show(title: hud.title, line: hud.text)
        }

        let process = Process()
        var outputFile: URL?
        switch action.run {
        case .shell(let command):
            guard !command.trimmingCharacters(in: .whitespaces).isEmpty else {
                record(id, RunRecord(started: Date(), finished: Date(), exitCode: -1, output: "No command set."))
                return
            }
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", command]
        case .shortcut(let name, let input):
            guard !name.isEmpty else {
                record(id, RunRecord(started: Date(), finished: Date(), exitCode: -1, output: "No shortcut chosen."))
                return
            }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("viabar-\(UUID().uuidString).txt")
            outputFile = out
            var args = ["run", name, "--output-path", out.path, "--output-type", "public.plain-text"]
            if let input, !input.isEmpty {
                let inURL = FileManager.default.temporaryDirectory.appendingPathComponent("viabar-in-\(UUID().uuidString).txt")
                try? input.write(to: inURL, atomically: true, encoding: .utf8)
                args += ["--input-path", inURL.path]
            }
            process.arguments = args
        }

        process.environment = Self.environment
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        reportedState.remove(id)
        let started = Date()
        var record = RunRecord(started: started, output: "")
        lastRuns[id] = record

        // Stream stdout: each complete line can update the HUD.
        let lineBuffer = LineBuffer()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let lines = lineBuffer.append(data)
            Task { @MainActor [weak self] in
                self?.received(id, text: String(decoding: data, as: UTF8.self), lines: lines, hud: hud)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.received(id, text: String(decoding: data, as: UTF8.self), lines: [], hud: nil)
            }
        }
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            let reason = finished.terminationReason
            let rest = lineBuffer.flush()
            Task { @MainActor [weak self] in
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                self?.finished(id, process: finished, status: reason == .uncaughtSignal ? -1 : status,
                               remaining: rest, outputFile: outputFile, hud: hud, name: action.name)
            }
        }

        do {
            try process.run()
            processes[id, default: []].append(process)
            runningCount[id, default: 0] += 1
        } catch {
            record.finished = Date()
            record.exitCode = -1
            record.output = "Couldn't start: \(error.localizedDescription)"
            lastRuns[id] = record
            if hud.enabled { HUDController.shared.show(title: hud.title, big: "⚠︎", small: "Failed", isError: true) }
        }
    }

    private func received(_ id: UUID, text: String, lines: [String], hud: Action.HUDSettings?) {
        if var run = lastRuns[id] {
            run.output = String((run.output + text).suffix(8000))
            lastRuns[id] = run
        }
        let shown = handleStateLines(id, lines)
        if let hud, hud.enabled, hud.source == .output, let line = shown.last(where: { !$0.isEmpty }) {
            HUDController.shared.show(title: hud.title, line: line)
        }
    }

    private func finished(_ id: UUID, process: Process, status: Int32, remaining: String,
                          outputFile: URL?, hud: Action.HUDSettings, name: String) {
        processes[id]?.removeAll { $0 === process }
        runningCount[id] = max(0, runningCount[id, default: 1] - 1)

        var shortcutOutput: String?
        if let outputFile {
            shortcutOutput = try? String(contentsOf: outputFile, encoding: .utf8)
            try? FileManager.default.removeItem(at: outputFile)
        }
        if var run = lastRuns[id] {
            if let shortcutOutput { run.output += shortcutOutput }
            run.finished = Date()
            run.exitCode = status
            lastRuns[id] = run
        }

        if hud.enabled {
            if status != 0 {
                HUDController.shared.show(title: hud.title.isEmpty ? name : hud.title,
                                          big: "⚠︎", small: "Failed", isError: true)
            } else if hud.source == .output {
                let last = handleStateLines(id, (shortcutOutput ?? remaining).components(separatedBy: "\n"))
                    .last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if let last { HUDController.shared.show(title: hud.title, line: last) }
            }
        } else {
            _ = handleStateLines(id, (shortcutOutput ?? remaining).components(separatedBy: "\n"))
        }
        // No "@state" from the run itself: ask the status command.
        if status == 0, !reportedState.contains(id), let command = action(id)?.status?.shell {
            runStatus(command)
        }
        if status != 0 {
            NSLog("[ViaBar] action “%@” exited with %d", name, status)
        }

        if waiting[id, default: 0] > 0, let action = action(id) {
            waiting[id, default: 0] -= 1
            start(action)
        }
    }

    /// The environment commands run in: ~/.bin and Homebrew added to PATH.
    nonisolated static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        environment["PATH"] = ["\(home)/.bin", "\(home)/bin", "\(home)/.local/bin", "/opt/homebrew/bin",
                               "/usr/local/bin", environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
            .joined(separator: ":")
        return environment
    }

    private func record(_ id: UUID, _ record: RunRecord) {
        lastRuns[id] = record
    }

    // MARK: - State and key lights

    /// Applies "@state" lines and returns the others (for the HUD).
    private func handleStateLines(_ id: UUID, _ lines: [String]) -> [String] {
        var rest: [String] = []
        for line in lines {
            if let state = Self.state(in: line) {
                reportedState.insert(id)
                setState(state, for: id)
            } else if !line.hasPrefix("@") {
                rest.append(line)
            }
        }
        return rest
    }

    nonisolated static func state(in line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("@state ") else { return nil }
        let state = trimmed.dropFirst(7).trimmingCharacters(in: .whitespaces)
        return state.isEmpty ? nil : state
    }

    /// Set an action's state. Actions sharing its status command share the state
    /// (e.g. three input keys reading one monitor).
    func setState(_ state: String, for id: UUID) {
        guard let action = action(id) else { return }
        let group = action.status.map { status in actions.filter { $0.status?.shell == status.shell } } ?? [action]
        var changed = false
        for member in group where states[member.id] != state {
            states[member.id] = state
            changed = true
        }
        if changed { KeyLights.shared.refresh() }
    }

    /// From `viabar state`: the action's name (case-insensitive) or id.
    func setState(_ state: String, forActionNamed target: String) {
        let match = actions.first { $0.id.uuidString.caseInsensitiveCompare(target) == .orderedSame }
            ?? actions.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
        guard let match else {
            NSLog("[ViaBar] viabar state: no action named “%@”", target)
            return
        }
        setState(state, for: match.id)
    }

    /// Run status commands that are due (all of them when forced).
    func pollStatuses(force: Bool = false) {
        var intervals: [String: Double] = [:]
        for action in actions {
            guard let status = action.status, !status.shell.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            intervals[status.shell] = min(intervals[status.shell] ?? .infinity, status.interval)
        }
        let now = Date()
        for (command, interval) in intervals {
            if !force, let last = statusLastRun[command], now.timeIntervalSince(last) < interval { continue }
            runStatus(command)
        }
    }

    private func runStatus(_ command: String) {
        guard !statusRunning.contains(command) else { return }
        statusRunning.insert(command)
        statusLastRun[command] = Date()
        let environment = Self.environment
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", command]
            process.environment = environment
            process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            var state: String?
            if (try? process.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    state = lines.compactMap(ActionLibrary.state(in:)).last
                        ?? lines.last.flatMap { $0.hasPrefix("@") || $0.contains("|") ? nil : $0 }
                }
            }
            let result = state
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let library = ActionLibrary.shared
                library.statusRunning.remove(command)
                guard let result, let first = library.actions.first(where: { $0.status?.shell == command }) else {
                    if result == nil { NSLog("[ViaBar] status command failed: %@", command) }
                    return
                }
                library.setState(result, for: first.id)
            } }
        }
    }

    // MARK: - Shortcuts

    func refreshShortcuts() {
        Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["list"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let names = String(decoding: data, as: UTF8.self)
                .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            await MainActor.run { ActionLibrary.shared.shortcutNames = names }
        }
    }
}

/// Splits streamed output into complete lines (thread-safe; used from pipe callbacks).
final class LineBuffer: @unchecked Sendable {
    private var pending = ""
    private let lock = NSLock()

    /// Append data; returns the lines it completed.
    func append(_ data: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        pending += String(decoding: data, as: UTF8.self)
        var lines = pending.components(separatedBy: "\n")
        pending = lines.removeLast()
        return lines
    }

    /// Whatever is left once the process has ended.
    func flush() -> String {
        lock.lock(); defer { lock.unlock() }
        defer { pending = "" }
        return pending
    }
}
