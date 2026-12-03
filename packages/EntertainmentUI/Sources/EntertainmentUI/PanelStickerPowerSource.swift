import Foundation
import IOKit.ps

enum PanelStickerPowerSource {
    static func hasExternalPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (source as String) == kIOPMACPowerKey
    }
}
