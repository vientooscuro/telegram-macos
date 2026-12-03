import Foundation

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}

var mode = LiteMode.standart
mode.lowBatteryPercent = 30
mode.keys.removeAll { $0 == .gif }
mode.liquidGlassEnabled = true
let original = mode
mode.updateEnhancedPowerSaving(true)
check(mode.enhancedPowerSaving, "enabled")
check(mode.keys.isEmpty && !mode.liquidGlassEnabled, "effects disabled")
check(mode.lowBatteryPercent == 30, "battery threshold unchanged")
mode.keys.append(.video)
mode = try JSONDecoder().decode(LiteMode.self, from: JSONEncoder().encode(mode))
mode.updateEnhancedPowerSaving(false)
check(mode.keys == original.keys, "keys restored")
check(mode.liquidGlassEnabled == original.liquidGlassEnabled, "glass restored")
check(mode.lowBatteryPercent == 30, "battery threshold restored independently")
check(!mode.enhancedPowerSaving && mode.enhancedPowerSavingSnapshot == nil, "snapshot cleared")
let persisted = mode
check(mode.isLite(key: .video, batteryLevel: 100, systemLowPower: true), "system low power enables runtime override")
check(!mode.isLite(key: .video, batteryLevel: 100, systemLowPower: false), "runtime override ends")
check(mode.isLite(key: .video, batteryLevel: 20, systemLowPower: false), "battery threshold remains independent")
check(mode == persisted, "runtime override does not change persisted state")
