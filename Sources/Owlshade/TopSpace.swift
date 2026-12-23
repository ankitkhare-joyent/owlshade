import AppKit

/// A private Space that sits above every other one. Windows in it stay put
/// during Space swipes, Mission Control and full-screen transitions, where an
/// ordinary overlay disappears for a moment and flashes the user.
///
/// These are undocumented SkyLight calls, looked up at runtime. If any is
/// missing, the overlay falls back to joining all Spaces the documented way.
final class TopSpace {
    static let shared = TopSpace()
    private typealias Connection = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias Spaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, CFArray, CFArray) -> Int32

    private var connection: Int32 = 0
    private var space: UInt64 = 0
    private var addWindows: AddWindows?
    var isAvailable: Bool { space != 0 }

    private init() {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        else { return }
        func find<T>(_ name: String, _ type: T.Type) -> T? {
            dlsym(lib, name).map { unsafeBitCast($0, to: type) }
        }
        guard let main = find("CGSMainConnectionID", Connection.self),
              let create = find("CGSSpaceCreate", Create.self),
              let setLevel = find("CGSSpaceSetAbsoluteLevel", SetLevel.self),
              let show = find("CGSShowSpaces", Spaces.self),
              let add = find("CGSAddWindowsToSpaces", AddWindows.self) else { return }
        connection = main()
        space = create(connection, 1, nil)
        guard space != 0 else { return }
        _ = setLevel(connection, space, Int32.max)
        _ = show(connection, [NSNumber(value: space)] as CFArray)
        addWindows = add
    }

    func add(_ window: NSWindow) {
        guard isAvailable, window.windowNumber > 0 else { return }
        _ = addWindows?(connection, [NSNumber(value: window.windowNumber)] as CFArray,
                        [NSNumber(value: space)] as CFArray)
    }
}
