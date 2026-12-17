// Intent Studio: opt-in timings; source text and paths are never logged.
import Foundation

enum ViewportTiming {
    static let enabled = ProcessInfo.processInfo.environment["INTENT_V4_TRACE_PHASES"] == "1"
    static func begin() -> UInt64 { enabled ? DispatchTime.now().uptimeNanoseconds : 0 }
    static func end(_ phase: String, _ start: UInt64) {
        guard start != 0 else { return }
        let duration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        if duration >= 0.75 { print(String(format: "V4PHASE %@ %.2f", phase, duration)) }
    }
}
