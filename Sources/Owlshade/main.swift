import AppKit

let args = Array(CommandLine.arguments.dropFirst())
do {
    if args.first == "--render" {
        try Offline.render(Array(args.dropFirst()))
        exit(0)
    }
    if args.first == "--bench" { try Offline.bench(Array(args.dropFirst())); exit(0) }
    if args.first == "--audit", args.count > 1 { exit(try Offline.audit(args[1], part: args.count > 3 ? Int(args[2]) ?? 0 : 0,
                                                                               of: args.count > 3 ? max(1, Int(args[3]) ?? 1) : 1) ? 0 : 1) }
    if args.first == "--self-test" {
        exit(try Offline.selfTest(savingTo: args.dropFirst().first) ? 0 : 1)
    }
} catch {
    print("error: \(error)")
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
if let folder = UITest.folder {
    #if DEMO // pictures and videos for the README; see scripts/demo.sh
    DispatchQueue.main.async { Task { @MainActor in await Demo(delegate, folder: folder).run() } }
    #else
    DispatchQueue.main.async { Task { @MainActor in await UITest(delegate, folder: folder).run() } }
    #endif
}
app.run()
