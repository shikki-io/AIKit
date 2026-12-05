import Foundation

package extension Duration {
    /// The seconds a `TimeInterval` API takes.
    var timeIntervalValue: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }

    /// Whole milliseconds, truncated: the unit latencies are reported in.
    var wholeMilliseconds: Int {
        Int(self / .milliseconds(1))
    }
}
