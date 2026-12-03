import Foundation

let cameras = [RoundVideoCameraOption(id: "front", isPreferred: true), RoundVideoCameraOption(id: "external", isPreferred: false)]
precondition(RoundVideoCameraPolicy.select(cameras, remembered: "external", remembers: true) == "external")
precondition(RoundVideoCameraPolicy.select(cameras, remembered: "gone", remembers: true) == "front")
precondition(RoundVideoCameraPolicy.select(cameras, remembered: "external", remembers: false) == "front")
precondition(RoundVideoCameraPolicy.select([], remembered: nil, remembers: true) == nil)
precondition(RoundVideoCameraPolicy.zoom(1.5, magnification: 0.5) == 2.25)
precondition(RoundVideoCameraPolicy.zoom(1, magnification: -0.9) == 1)
precondition(RoundVideoCameraPolicy.zoom(4, magnification: 2) == 4)
precondition(RoundVideoCameraPolicy.resetsZoom(alwaysReset: true, keepZoom: true, cancelled: false, duration: 0.1))
precondition(!RoundVideoCameraPolicy.resetsZoom(alwaysReset: false, keepZoom: true, cancelled: true, duration: 2))
precondition(!RoundVideoCameraPolicy.resetsZoom(alwaysReset: false, keepZoom: false, cancelled: false, duration: 0.5))
precondition(RoundVideoCameraPolicy.resetsZoom(alwaysReset: false, keepZoom: false, cancelled: false, duration: 0.51))
print("round video camera policy passed")
var events: [String] = []
let failed = RoundVideoCameraPolicy.switchCamera(apply: { events.append("restore"); return false }, configure: { events.append("configure") }, refreshConnection: { events.append("refresh") })
precondition(!failed && events == ["restore", "refresh"])
events = []
let succeeded = RoundVideoCameraPolicy.switchCamera(apply: { events.append("install"); return true }, configure: { events.append("configure") }, refreshConnection: { events.append("refresh") })
precondition(succeeded && events == ["install", "configure", "refresh"])
