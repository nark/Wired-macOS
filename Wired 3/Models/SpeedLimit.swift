import Foundation

/// A limit of speed as the protocol holds it, in bytes per second, and as people type it, in KB/s.
///
/// One KB is 1000 bytes, as everywhere else in the application and in macOS. Zero means no limit.
struct SpeedLimit: Equatable {
    private(set) var bytesPerSecond: UInt32 = 0

    /// The most the protocol can hold, in KB/s.
    static let largest = Int(UInt32.max / 1000)

    init(bytesPerSecond: UInt32 = 0) {
        self.bytesPerSecond = bytesPerSecond
    }

    /// Never shows zero for a limit that exists: saving it back would lift the limit.
    var kilobytesPerSecond: Int {
        get { bytesPerSecond == 0 ? 0 : max(1, Int((Double(bytesPerSecond) / 1000).rounded())) }
        set {
            // Another client may have set a finer value: it stays unless somebody changes what is shown.
            guard newValue != kilobytesPerSecond else { return }
            bytesPerSecond = UInt32(min(max(0, newValue), Self.largest)) * 1000
        }
    }

    static func isSpeedLimit(_ field: String) -> Bool {
        field.hasSuffix("_speed_limit")
    }
}
