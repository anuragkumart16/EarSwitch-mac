// EarSwitch for Mac - entry point.
// A menu bar app (no Dock icon) that hands Bluetooth earphones between
// this Mac and a paired Android phone.

import AppKit

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
