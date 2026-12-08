import Foundation

/// Colours pad keys by the state of the action they're wired to.
///
/// A key is managed when its pad entry sends an action's hotkey and that action
/// has `colors`. Its colour is `colors[state]`, or dark for any other state.
/// Until a state is known the key is left alone, so launching ViaBar doesn't
/// rewrite every key. Writes go through the pad's debounced colour writer and
/// only happen when the colour actually changes.
@MainActor
final class KeyLights {
    static let shared = KeyLights()

    /// Connected pads; set by DeviceHub.
    var pads: () -> [SDPadModel] = { [] }

    private var scheduled = false
    private let dark = SDPadRGB(r: 0, g: 0, b: 0)

    private init() {}

    /// Recompute key colours soon (coalesces bursts of state changes).
    func refresh() {
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor in
            self.scheduled = false
            self.apply()
        }
    }

    /// The colour a key should have, if it's managed and its state is known.
    func colour(for action: Action) -> SDPadRGB? {
        guard let colors = action.colors, !colors.isEmpty,
              let state = ActionLibrary.shared.states[action.id] else { return nil }
        guard let hex = colors[state] ?? colors.first(where: { $0.key.caseInsensitiveCompare(state) == .orderedSame })?.value
        else { return dark }
        return PadSnapshot.colour(hex) ?? dark
    }

    private func apply() {
        let library = ActionLibrary.shared
        for pad in pads() where pad.isConnected && !pad.isBusy && !pad.isLoading {
            let keys = min(pad.spec.keyCount, pad.keyColours.count)
            var managed = false
            for index in 0..<keys {
                guard let action = library.action(forPad: pad.entry(at: index)),
                      let colors = action.colors, !colors.isEmpty else { continue }
                managed = true
                if let colour = colour(for: action) {
                    pad.setKeyColour(colour, at: index)
                }
            }
            // Key colours only show in the pad's per-key mode.
            if managed, let light = pad.light, light.mode != SDPadLight.Mode.perKey.rawValue {
                NSLog("[ViaBar] %@: switching lighting to per-key colours for key lights", pad.name)
                pad.setMode(.perKey)
            }
        }
    }
}
