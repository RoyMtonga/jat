import Foundation
import os

enum JatPerformance {
    static let enabled = ProcessInfo.processInfo.environment["JAT_PERFORMANCE"] == "1"
    static let log = OSSignposter(subsystem: "dev.royy.jat", category: "Performance")

    static func begin(_ name: StaticString) -> OSSignpostIntervalState? {
        enabled ? log.beginInterval(name, id: log.makeSignpostID()) : nil
    }

    static func end(_ name: StaticString, _ state: OSSignpostIntervalState?) {
        if let state { log.endInterval(name, state) }
    }

    static func event(_ name: StaticString) {
        if enabled { log.emitEvent(name) }
    }
}
