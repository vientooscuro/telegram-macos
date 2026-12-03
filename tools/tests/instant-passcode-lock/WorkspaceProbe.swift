import AppKit
import Foundation

@main
struct WorkspaceProbe {
    static func main() {
        let app = NSApplication.shared
        let helper = CommandLine.arguments.dropFirst().first
        app.setActivationPolicy(helper == "accessory" ? .accessory : .regular)
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 160, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Instant Lock Test"
        if helper != nil {
            DispatchQueue.main.async {
                window.makeKeyAndOrderFront(nil)
                app.activate(ignoringOtherApps: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { app.terminate(nil) }
            }
            app.run()
            return
        }
        var visibility = InstantPasscodeVisibility()
        var otherActivations = 0
        var panelActivations = 0
        var checkingPanel = true
        var helperProcessID: pid_t?
        var interrupted = false
        let observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard let other = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if other.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                visibility.becameActive()
            } else if visibility.activatedOther(isInteractive: other.activationPolicy != .prohibited, isSystemUI: InstantPasscodeVisibility.isSystemUI(bundleIdentifier: other.bundleIdentifier), enabled: true) {
                if checkingPanel {
                    panelActivations += 1
                } else if other.processIdentifier == helperProcessID {
                    otherActivations += 1
                } else {
                    interrupted = true
                }
            }
        }
        func launchHelper(_ mode: String) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            task.arguments = [mode]
            try! task.run()
            helperProcessID = task.processIdentifier
        }
        DispatchQueue.main.async {
            window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            visibility.becameActive()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let panel = NSOpenPanel()
                panel.beginSheetModal(for: window) { _ in
                    checkingPanel = false
                    visibility.becameActive()
                    launchHelper("regular")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                        app.activate(ignoringOtherApps: true)
                        visibility.becameActive()
                        launchHelper("accessory")
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) {
                        NSWorkspace.shared.notificationCenter.removeObserver(observer)
                        print("open_panel_other_activations=\(panelActivations) regular_and_accessory_locks=\(otherActivations)")
                        if interrupted { print("inconclusive: another application became active"); exit(2) }
                        exit(panelActivations == 0 && otherActivations == 2 ? 0 : 1)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { panel.cancel(nil) }
            }
        }
        app.run()
    }
}
