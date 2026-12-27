import AppKit

extension AppSettings {
    /// Resolves the effective reduce-motion preference. Pass `systemSetting`
    /// in tests to stay independent of the host's accessibility settings.
    func shouldReduceMotion(systemSetting: Bool? = nil) -> Bool {
        let system = systemSetting ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        return reduceMotionPolicy.shouldReduceMotion(systemSetting: system)
    }
}
