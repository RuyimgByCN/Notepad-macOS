import AppKit

if CommandLineArgs.requestsHelpOnly(CommandLine.arguments.dropFirst()) {
    print(HelpSupport.commandLineArgumentsText(appName: "NotepadMac"))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()

app.setActivationPolicy(.regular)
app.delegate = delegate
withExtendedLifetime(delegate) {
    app.run()
}
