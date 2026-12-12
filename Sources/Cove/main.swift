import AppKit

signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
let controller = MainActor.assumeIsolated { Controller() }
app.delegate = controller
app.run()
