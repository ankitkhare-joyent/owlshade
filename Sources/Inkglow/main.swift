import AppKit

let args = Array(CommandLine.arguments.dropFirst())
do {
    if args.first == "--render" {
        try Offline.render(Array(args.dropFirst()))
        exit(0)
    }
    if args.first == "--self-test" {
        exit(try Offline.selfTest(savingTo: args.dropFirst().first) ? 0 : 1)
    }
} catch {
    print("error: \(error)")
    exit(1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
if let path = Diagnose.path {
    DispatchQueue.main.async { Diagnose.run(delegate, to: path) }
}
app.run()
