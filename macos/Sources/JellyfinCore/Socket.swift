import Foundation

/// Trvalé spojení, kterým server posílá příkazy na dálku a společné sledování. Po výpadku se samo obnoví.
public enum SocketEvent: Sendable {
    case connected
    case disconnected
    /// Druh zprávy a obsah pole `Data` jako JSON.
    case message(String, Data)
}

extension JellyfinClient {
    var socketRequest: URLRequest {
        var c = URLComponents(url: url("/socket", ["deviceId": identity.deviceId]), resolvingAgainstBaseURL: false)!
        c.scheme = c.scheme?.lowercased() == "https" ? "wss" : "ws"
        var r = URLRequest(url: c.url!)
        // Token jde v hlavičce, ne v adrese, ať nezůstává v logu serveru ani proxy.
        r.setValue(authorization, forHTTPHeaderField: "Authorization")
        return r
    }

    static func parseMessage(_ d: Data) -> (String, Data)? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let t = o["MessageType"] as? String else { return nil }
        let data = o["Data"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) } ?? Data("null".utf8)
        return (t, data)
    }

    public func events() -> AsyncStream<SocketEvent> {
        AsyncStream { out in
            let job = Task {
                var wait = 1.0
                while !Task.isCancelled {
                    let ws = Self.session.webSocketTask(with: socketRequest)
                    ws.maximumMessageSize = 16_000_000
                    ws.resume()
                    var live = false
                    let alive = Task {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .seconds(25))
                            try await ws.send(.string(#"{"MessageType":"KeepAlive"}"#))
                        }
                    }
                    await withTaskCancellationHandler {
                        while let m = try? await ws.receive() {
                            // Server se hlásí první zprávou hned po připojení.
                            if !live { live = true; wait = 1; out.yield(.connected) }
                            let d: Data = switch m { case .string(let s): Data(s.utf8); case .data(let d): d; @unknown default: Data() }
                            if let (t, x) = Self.parseMessage(d) { out.yield(.message(t, x)) }
                        }
                    } onCancel: { ws.cancel(with: .goingAway, reason: nil) }
                    alive.cancel()
                    ws.cancel(with: .goingAway, reason: nil)
                    if live { out.yield(.disconnected) }
                    try? await Task.sleep(for: .seconds(wait))
                    wait = min(60, wait * 2)
                }
                out.finish()
            }
            out.onTermination = { _ in job.cancel() }
        }
    }
}

/// Rozdíl hodin mezi Macem a serverem. Nejpřesnější je měření s nejkratší odezvou.
public struct ServerClock: Sendable {
    private var samples: [(offset: Double, trip: Double)] = []
    public init() {}
    /// Časy v sekundách: odeslání, příjem na serveru, odpověď serveru, příjem tady.
    public mutating func add(_ t0: Double, _ t1: Double, _ t2: Double, _ t3: Double) {
        samples.append((((t1 - t0) + (t2 - t3)) / 2, max(0, (t3 - t0) - (t2 - t1))))
        if samples.count > 8 { samples.removeFirst() }
    }
    private var best: (offset: Double, trip: Double)? { samples.min { $0.trip < $1.trip } }
    public var offset: Double { best?.offset ?? 0 }
    public var ping: Double { (best?.trip ?? 0) / 2 }
    public var isReady: Bool { !samples.isEmpty }
    public func local(_ server: Date) -> Date { server.addingTimeInterval(-offset) }
    public func server(_ local: Date = Date()) -> Date { local.addingTimeInterval(offset) }
}
