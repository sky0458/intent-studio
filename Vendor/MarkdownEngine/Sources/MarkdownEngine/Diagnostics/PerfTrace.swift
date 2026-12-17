//
//  PerfTrace.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 07.07.26.
//
//  TEMP diagnostics (typing performance). Prints one compact line per keystroke
//  with a per-phase breakdown plus the current document length, so we can see
//  which costs grow with file size instead of staying constant. The whole point:
//  type in a short file, then a long one, and compare `total` for the same edit.
//
//  Toggle: set the env var MD_PERF=0 in the run scheme to silence.
//  Debug-only — the whole thing compiles out in Release.
//  Remove before shipping (this file + the `PerfTrace.` call sites).
//

// Modified for Intent Studio: opt-in tracing with no shared mutable diagnostic state.

import Foundation

enum PerfTrace {
#if DEBUG
    static let enabled = ProcessInfo.processInfo.environment["MD_PERF"] == "1"
    /// Opt-in for the sampled full-rebuild verifier asserts (wiki splice,
    /// backtick census, parse buffer). They run 3× O(doc) work synchronously
    /// on every 64th keystroke — periodic spikes that pollute the PERF
    /// numbers — so they stay off unless explicitly requested.
    static let verifyEnabled = ProcessInfo.processInfo.environment["MD_PERF_VERIFY"] == "1"
#else
    static let enabled = false
    static let verifyEnabled = false
#endif

    private final class Frame {
        var active = false
        var frameStart: UInt64 = 0
        var docLength = 0
        var phases: [(String, Double)] = []
        var notes: [String] = []
        var accumulated: [(String, Double, Int)] = []
    }

    private static var frame: Frame {
        let values = Thread.current.threadDictionary
        let key = "MarkdownEngine.PerfTrace.Frame"
        if let frame = values[key] as? Frame { return frame }
        let frame = Frame()
        values[key] = frame
        return frame
    }

    private static func nowMs() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000
    }

    /// Open a per-keystroke frame. Every `measure`/`note` until `end()` attaches to it.
    /// A frame already opened this keystroke is CONTINUED, not reset:
    /// shouldChangeTextIn opens the frame (so the pre-edit parse and the
    /// smart-input interceptors are counted — they used to run before the
    /// frame and were invisible), the mid-edit selection change and
    /// textDidChange attach to it. A frame left open by an edit that never
    /// reached textDidChange is considered stale after 1s and reset.
    static func begin(docLength len: Int) {
        guard enabled else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let frame = Self.frame
        frame.docLength = len
        if frame.active, Double(now - frame.frameStart) / 1_000_000 < 1_000 { return }
        frame.active = true
        frame.phases.removeAll(keepingCapacity: true)
        frame.notes.removeAll(keepingCapacity: true)
        frame.accumulated.removeAll(keepingCapacity: true)
        frame.frameStart = now
    }

    /// Like `measure`, but SUMS repeated calls under one label instead of
    /// appending a phase per call — for work triggered from inside AppKit
    /// (caret reveal, spell-checker callbacks) that can fire several times
    /// per keystroke and would otherwise stay invisible in the frame.
    @discardableResult
    static func accumulate<T>(_ label: String, _ body: () -> T) -> T {
        guard enabled else { return body() }
        let frame = Self.frame
        guard frame.active else { return body() }
        let t0 = nowMs()
        let result = body()
        let dt = nowMs() - t0
        if let i = frame.accumulated.firstIndex(where: { $0.0 == label }) {
            frame.accumulated[i].1 += dt
            frame.accumulated[i].2 += 1
        } else {
            frame.accumulated.append((label, dt, 1))
        }
        return result
    }

    /// Time one sequential top-level phase of the current frame.
    @discardableResult
    static func measure<T>(_ label: String, _ body: () -> T) -> T {
        guard enabled else { return body() }
        let frame = Self.frame
        guard frame.active else { return body() }
        let t0 = nowMs()
        let result = body()
        frame.phases.append((label, nowMs() - t0))
        return result
    }

    /// Attach a free-form detail line (e.g. how many tables were re-rendered).
    /// The closure only runs when tracing is active, so it costs nothing when off.
    static func note(_ make: () -> String) {
        guard enabled else { return }
        let frame = Self.frame
        guard frame.active else { return }
        frame.notes.append(make())
    }

    /// Record a named timestamp (offset from frame start) inline in the
    /// breakdown, printed as `@label=12.34`. The gaps BETWEEN checkpoints and
    /// the measured spans locate work the spans don't cover (AppKit edit
    /// application, layout, notification dispatch between our callbacks).
    static func checkpoint(_ label: String) {
        guard enabled else { return }
        let frame = Self.frame
        guard frame.active else { return }
        frame.phases.append(("@" + label, Double(DispatchTime.now().uptimeNanoseconds - frame.frameStart) / 1_000_000))
    }

    /// Close the frame and print total + per-phase breakdown + notes.
    /// `other` = total − Σ(phases + accumulated): time inside the frame that
    /// no span covers (AppKit edit processing, layout, unmeasured code).
    static func end() {
        guard enabled else { return }
        let frame = Self.frame
        guard frame.active else { return }
        frame.active = false
        let total = Double(DispatchTime.now().uptimeNanoseconds - frame.frameStart) / 1_000_000
        var breakdown = frame.phases.map { String(format: "%@=%.2f", $0.0, $0.1) }.joined(separator: " ")
        if !frame.accumulated.isEmpty {
            breakdown += " " + frame.accumulated.map { String(format: "+%@=%.2f(×%d)", $0.0, $0.1, $0.2) }.joined(separator: " ")
        }
        let covered = frame.phases.filter { !$0.0.hasPrefix("@") }.reduce(0) { $0 + $1.1 }
            + frame.accumulated.reduce(0) { $0 + $1.1 }
        print(String(format: "⌨️ PERF doc=%dch total=%.2fms | %@ other=%.2f", frame.docLength, total, breakdown, total - covered))
        for note in frame.notes { print("    └─ \(note)") }
    }

    /// Standalone timing print for a cost that runs *outside* the keystroke frame
    /// (e.g. the async wide-table overlay reconcile fired after the edit settles).
    static func stamp(_ label: String, _ ms: Double, _ detail: @autoclosure () -> String = "") {
        guard enabled else { return }
        print(String(format: "⏱️ PERF %@ %.2fms %@", label, ms, detail()))
    }
}
