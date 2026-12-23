import CoreGraphics
import Foundation
import IOKit

/// A display's own controls: the backlight of built-in and Apple displays, and
/// brightness, contrast and volume of monitors that answer DDC/CI commands.
/// The calls are undocumented, so each is looked up at runtime and a display
/// without them simply has no controls.
final class Hardware {
    enum Control: String, CaseIterable {
        case brightness, contrast, volume
        var code: UInt8 { switch self { case .brightness: return 0x10; case .contrast: return 0x12; case .volume: return 0x62 } }
    }
    private enum Route { case none, apple, ddc(CFTypeRef) }

    let display: CGDirectDisplayID
    let isBuiltin: Bool
    /// Off-screen tests keep the numbers here and never reach the display.
    private let real: Bool
    private static let queue = DispatchQueue(label: "owlshade.hardware", qos: .userInitiated)

    // Main thread only.
    private(set) var values: [Control: Double] = [:]
    private let lock = NSLock()
    private var waiting: [Control: Double] = [:]
    // Hardware queue only.
    private var route = Route.none
    private var top: [Control: Int] = [:]

    init(display: CGDirectDisplayID, real: Bool) {
        self.display = display
        self.real = real
        isBuiltin = CGDisplayIsBuiltin(display) != 0
        if !real { values = [.brightness: 0.8] }
    }

    /// Finds out what the display can do. Slow monitors take a moment.
    func load(_ done: @escaping () -> Void) {
        guard real else { return done() }
        Self.queue.async { [self] in
            var found: [Control: Double] = [:]
            if Apple.can(display) {
                route = .apple
                found[.brightness] = Apple.read(display)
            } else if !isBuiltin, let service = DDC.service(for: display) {
                route = .ddc(service)
                for c in Control.allCases {
                    guard let r = DDC.read(service, c.code), r.top > 0 else { continue }
                    top[c] = r.top
                    found[c] = min(1, Double(r.now) / Double(r.top))
                }
            }
            DispatchQueue.main.async { self.values = found; done() }
        }
    }

    /// The backlight as it is now, since macOS and the user change it too.
    func refresh() {
        guard real, values[.brightness] != nil, Apple.can(display), let now = Apple.read(display) else { return }
        values[.brightness] = now
    }

    func set(_ control: Control, _ value: Double) {
        guard values[control] != nil else { return }
        let v = min(1, max(0, value))
        values[control] = v
        guard real else { return }
        lock.lock()
        let idle = waiting[control] == nil
        waiting[control] = v
        lock.unlock()
        // While one command is on its way, only the newest value waits.
        if idle { Self.queue.async { self.send(control) } }
    }

    private func send(_ control: Control) {
        lock.lock()
        let value = waiting.removeValue(forKey: control)
        lock.unlock()
        guard let value else { return }
        switch route {
        case .none: break
        case .apple: if control == .brightness { Apple.write(display, value) }
        case .ddc(let service): DDC.write(service, control.code, Int((value * Double(top[control] ?? 100)).rounded()))
        }
    }

    /// Waits for commands on their way, before quitting.
    static func flush() { queue.sync {} }

    private static func find<T>(_ library: String, _ name: String, _ type: T.Type) -> T? {
        dlopen(library, RTLD_LAZY).flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: type) }
    }

    private enum Apple {
        private static let library = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        private static let canChange = find(library, "DisplayServicesCanChangeBrightness", (@convention(c) (UInt32) -> Bool).self)
        private static let get = find(library, "DisplayServicesGetBrightness", (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)
        private static let set = find(library, "DisplayServicesSetBrightness", (@convention(c) (UInt32, Float) -> Int32).self)

        static func can(_ d: CGDirectDisplayID) -> Bool { get != nil && set != nil && canChange?(d) == true }
        static func read(_ d: CGDirectDisplayID) -> Double? {
            var f: Float = 0
            return get?(d, &f) == 0 ? Double(f) : nil
        }
        static func write(_ d: CGDirectDisplayID, _ v: Double) { _ = set?(d, Float(v)) }
    }

    /// DDC/CI over the display cable, on Apple silicon.
    enum DDC {
        private static let library = "/System/Library/Frameworks/IOKit.framework/IOKit"
        private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32
        private static let create = find(library, "IOAVServiceCreateWithService",
                                         (@convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?).self)
        private static let readI2C = find(library, "IOAVServiceReadI2C", Transfer.self)
        private static let writeI2C = find(library, "IOAVServiceWriteI2C", Transfer.self)
        private static let chip: UInt32 = 0x37, offset: UInt32 = 0x51

        static func setPacket(_ code: UInt8, _ value: Int) -> [UInt8] {
            let v = UInt16(clamping: value)
            let p: [UInt8] = [0x84, 0x03, code, UInt8(v >> 8), UInt8(v & 255)]
            return p + [p.reduce(0x6E ^ 0x51, ^)]
        }
        static func getPacket(_ code: UInt8) -> [UInt8] {
            let p: [UInt8] = [0x82, 0x01, code]
            return p + [p.reduce(0x6E, ^)]
        }
        static func parse(_ r: [UInt8], _ code: UInt8) -> (now: Int, top: Int)? {
            guard r.count >= 11, r[2] == 0x02, r[3] == 0, r[4] == code, r[..<10].reduce(0x50, ^) == r[10] else { return nil }
            return (Int(r[8]) << 8 | Int(r[9]), Int(r[6]) << 8 | Int(r[7]))
        }

        static func write(_ s: CFTypeRef, _ code: UInt8, _ value: Int) {
            var p = setPacket(code, value)
            for _ in 0..<2 { // monitors miss a command now and then
                usleep(10_000)
                _ = writeI2C?(s, chip, offset, &p, UInt32(p.count))
            }
        }

        static func read(_ s: CFTypeRef, _ code: UInt8) -> (now: Int, top: Int)? {
            guard let readI2C, let writeI2C else { return nil }
            for _ in 0..<3 {
                var p = getPacket(code), r = [UInt8](repeating: 0, count: 11)
                usleep(10_000)
                guard writeI2C(s, chip, offset, &p, UInt32(p.count)) == 0 else { continue }
                usleep(50_000)
                if readI2C(s, chip, 0, &r, UInt32(r.count)) == 0, let v = parse(r, code) { return v }
            }
            return nil
        }

        /// The registry lists each screen's description just before its cable.
        static func service(for display: CGDirectDisplayID) -> CFTypeRef? {
            guard let create, readI2C != nil, writeI2C != nil else { return nil }
            var iterator: io_iterator_t = 0
            guard IORegistryEntryCreateIterator(IORegistryGetRootEntry(kIOMainPortDefault), kIOServicePlane,
                                                IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return nil }
            defer { IOObjectRelease(iterator) }
            var matches = false, cables: [CFTypeRef] = []
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                defer { IOObjectRelease(entry) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                if IOObjectConformsTo(entry, "AppleCLCD2") != 0 || IOObjectConformsTo(entry, "IOMobileFramebufferShim") != 0 {
                    let product = (property("DisplayAttributes") as? [String: Any])?["ProductAttributes"] as? [String: Any] ?? [:]
                    func number(_ key: String) -> UInt32? { (product[key] as? NSNumber)?.uint32Value }
                    matches = number("LegacyManufacturerID") == CGDisplayVendorNumber(display)
                        && number("ProductID") == CGDisplayModelNumber(display)
                        && (number("SerialNumber") ?? 0) == CGDisplaySerialNumber(display)
                } else if IOObjectConformsTo(entry, "DCPAVServiceProxy") != 0, property("Location") as? String == "External",
                          let s = create(kCFAllocatorDefault, entry)?.takeRetainedValue() {
                    if matches { return s }
                    cables.append(s)
                }
            }
            // With a single monitor there is nothing to mix up.
            var count: UInt32 = 0, ids = [CGDirectDisplayID](repeating: 0, count: 16)
            CGGetOnlineDisplayList(16, &ids, &count)
            let external = ids[..<Int(count)].filter { CGDisplayIsBuiltin($0) == 0 }
            return cables.count == 1 && external.count == 1 ? cables[0] : nil
        }
    }
}
