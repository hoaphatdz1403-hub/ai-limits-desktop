import AppKit

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
// The app lives in the menu bar and has no Dock icon.
application.setActivationPolicy(.accessory)
application.run()
