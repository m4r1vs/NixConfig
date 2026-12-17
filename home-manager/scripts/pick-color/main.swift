import AppKit

// Shows the system loupe; a click copies the color as #rrggbb, Escape cancels.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.activate(ignoringOtherApps: true)
NSColorSampler().show { picked in
    guard let c = picked?.usingColorSpace(.sRGB) else { exit(1) }
    let hex = String(format: "#%02x%02x%02x",
                     Int((c.redComponent * 255).rounded()),
                     Int((c.greenComponent * 255).rounded()),
                     Int((c.blueComponent * 255).rounded()))
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(hex, forType: .string)
    print(hex)
    exit(0)
}
app.run()
