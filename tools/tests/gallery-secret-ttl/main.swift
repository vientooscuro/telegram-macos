import Foundation

func require(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
let running = GallerySecretTTLPolicy.Timer(kind: .autoclear, begin: 123, timeout: 30)
let stopped = GallerySecretTTLPolicy.Timer(kind: .autoremove, begin: nil, timeout: 30)
require(GallerySecretTTLPolicy.action(secret: true, enabled: true, expected: running, current: running) == .expire, "started timer")
require(GallerySecretTTLPolicy.action(secret: true, enabled: false, expected: running, current: running) == .tooltip, "disabled")
require(GallerySecretTTLPolicy.action(secret: true, enabled: true, expected: stopped, current: stopped) == .tooltip, "not started")
require(GallerySecretTTLPolicy.action(secret: false, enabled: true, expected: running, current: running) == .ignore, "non-secret")
require(GallerySecretTTLPolicy.action(secret: true, enabled: true, expected: running, current: stopped) == .ignore, "changed timer")
require(GallerySecretTTLPolicy.action(secret: true, enabled: true, expected: running, current: nil) == .ignore, "removed timer")
require(GallerySecretTTLPolicy.label(timer: running, now: 130) == "00:23", "remaining seconds")
require(GallerySecretTTLPolicy.label(timer: running, now: 999) == "00:00", "expired clamp")
print("gallery secret TTL policy passed")
require(GallerySecretTTLPolicy.canExpire(timer: running, enabled: true), "accessibility active")
require(!GallerySecretTTLPolicy.canExpire(timer: running, enabled: false), "accessibility disabled")
require(!GallerySecretTTLPolicy.canExpire(timer: stopped, enabled: true), "accessibility not started")
require(GallerySecretTTLPolicy.label(timer: running, now: 140, videoDuration: 120, videoStart: 130) == "01:50", "long video uses duration from viewer opening")
require(GallerySecretTTLPolicy.label(timer: running, now: 140, videoDuration: 10, videoStart: 130) == "00:20", "short video uses TTL from viewer opening")
