import Foundation

enum LANProbe {
    static func run(now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                    send: () -> Void, listenUntil: (TimeInterval) -> Bool) {
        let start = now()
        let end = start + 4.7
        send()
        for delay in [0.6, 1.6, 3.1] {
            if listenUntil(start + delay) || now() >= end { return }
            send()
        }
        _ = listenUntil(end)
    }
}
