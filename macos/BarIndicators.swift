import AppKit

struct BarIndicator {
    var control: DesktopRow.Control
    var lines: [String] = []
    var chats: [Chat] = []
}

extension Snapshot {
    struct Quota: Decodable {
        struct Limit: Decodable { let key, name: String; let left: Double; let expired: Bool?; let resets_at: Double? }
        let as_of: Double
        let limits: [Limit]
    }
    struct QueueCount: Decodable { let done, total: Int }
    struct Messages: Decodable { let stranded: [String]? }
    struct Tickets: Decodable {
        struct Ticket: Decodable {
            let body: String
            let project, deliver_to, delivery_error: String?
            let ready: Bool?
            let waitingConditions: Bool
            enum CodingKeys: String, CodingKey { case body, project, ready, deliver_to, delivery_error, after }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                body = try c.decode(String.self, forKey: .body)
                project = try c.decodeIfPresent(String.self, forKey: .project)
                ready = try c.decodeIfPresent(Bool.self, forKey: .ready)
                deliver_to = try c.decodeIfPresent(String.self, forKey: .deliver_to)
                delivery_error = try c.decodeIfPresent(String.self, forKey: .delivery_error)
                waitingConditions = (try? c.nestedUnkeyedContainer(forKey: .after).isAtEnd) == false
            }
        }
        let open: [Ticket]
    }

    func indicators(now: Double) -> [BarIndicator] {
        var items: [BarIndicator] = []
        for provider in ["claude", "codex"] {
            guard let quota = usage?[provider], let weekly = quota.limits.first(where: { $0.key == "weekly" }) else { continue }
            let stale = now - quota.as_of > 21600 || weekly.expired == true
            let title = "\(Int(weekly.left.rounded(.down)))%" + (stale ? " ?" : "")
            let help = "\(provider.capitalized) weekly quota remaining"
            var lines = quota.limits.map { limit in
                "\(limit.name) · " + (limit.expired == true ? "Reset since reading" : "\(Int(limit.left.rounded(.down)))% left")
            }
            lines.append("Last reading · " + DateFormatter.localizedString(from: Date(timeIntervalSince1970: quota.as_of), dateStyle: .short, timeStyle: .short))
            items.append(BarIndicator(control: .init(id: "quota." + provider, title: title, help: help, provider: provider), lines: lines))
        }
        if let counts {
            for (state, count, symbol) in [("working", counts.working, "circle.fill"), ("waiting", counts.waiting, "circle.dashed")] {
                guard let count, state == "working" || count > 0 else { continue }
                items.append(BarIndicator(control: .init(id: state, title: String(count), help: "\(count) chats \(state)", symbol: symbol),
                                          chats: rows.filter { $0.state == state }))
            }
        }
        if let keys = messages?.stranded, !keys.isEmpty {
            let set = Set(keys)
            items.append(BarIndicator(control: .init(id: "mail", title: String(set.count), help: "Chats awaiting an agent message", symbol: "envelope"),
                                      chats: rows.filter { set.contains($0.key) }))
        }
        let due = tickets?.open.filter { $0.deliver_to != nil ? $0.delivery_error?.isEmpty == false : $0.ready == true && $0.waitingConditions } ?? []
        if !due.isEmpty {
            items.append(BarIndicator(control: .init(id: "tickets", title: String(due.count), help: "Due tickets and failed deliveries", symbol: "ticket"),
                                      lines: due.map { [$0.project, $0.body, $0.delivery_error].compactMap { $0 }.joined(separator: " · ") }))
        }
        if scheduler == "on", let done = counts?.done, let total = counts?.queues {
            let stale = now - (queue_updated ?? 0) > 120
            let details = (queue_counts ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) · \($0.value.done)/\($0.value.total) finished" }
            items.append(BarIndicator(control: .init(id: "queues", title: "Q \(done)/\(total)" + (stale ? " ?" : ""), help: "Queues finished since each project's last turn"),
                                      lines: details.isEmpty ? ["No tracked queues"] : details))
        }
        items.append(BarIndicator(control: .init(id: "windows", title: "", help: "VS Code windows and saved chats", symbol: "macwindow")))
        return items
    }
}

/// The optional ROTA collector writes this file independently of the chat collector.
struct ClusterReading: Decodable {
    struct Disk: Decodable { let root_free_bytes, root_total_bytes, free_bytes, total_bytes: Double? }
    struct Host: Decodable {
        struct CPU: Decodable { let cores, busy_pct: Double }
        struct Memory: Decodable { let total_bytes, used_bytes: Double?; let pressure: String? }
        struct Mount: Decodable { let ok: Bool? }
        let id: String; let ok: Bool; let slots: Double?; let cpu: CPU?; let memory: Memory?; let disk: Disk?; let mount: Mount?
    }
    struct Shared: Decodable { let ok: Bool?; let disk: Disk? }
    let updated: Double
    let hosts: [Host]
    let shared: Shared?

    func indicator(now: Double) -> BarIndicator {
        var busy = 0.0, slots = 0.0, used = 0.0, memory = 0.0
        var lines: [String] = [], warnings: [String] = []
        func disk(_ name: String, _ free: Double?, _ total: Double?) {
            if let free, let total, total > 0 {
                let pct = 100 * (1 - free / total)
                if pct >= 90 { warnings.append("\(name) · Disk \(Int(pct.rounded()))% full") }
            }
        }
        for host in hosts {
            guard host.ok else { warnings.append("\(host.id) · Unreachable"); continue }
            if host.mount?.ok == false { warnings.append("\(host.id) · Shared drive unmounted") }
            if let pressure = host.memory?.pressure, ["warn", "critical"].contains(pressure) {
                warnings.append("\(host.id) · \(pressure == "warn" ? "Elevated" : "Critical") memory pressure")
            }
            disk(host.id, host.disk?.root_free_bytes, host.disk?.root_total_bytes)
            if let cpu = host.cpu {
                let limit = host.slots ?? cpu.cores
                slots += limit
                busy += min(limit, max(0, cpu.cores * cpu.busy_pct / 100 - (cpu.cores - limit)))
                used += host.memory?.used_bytes ?? 0
                memory += host.memory?.total_bytes ?? 0
                lines.append("\(host.id) · CPU \(Int(cpu.busy_pct.rounded()))% · \(Int(limit)) slots")
            }
        }
        if shared?.ok == true { disk("Shared drive", shared?.disk?.free_bytes, shared?.disk?.total_bytes) }
        let stale = now - updated > 30
        let title = (slots > 0 ? "\(Int((100 * busy / slots).rounded()))%" : "?") + (stale ? " ?" : "")
        if memory > 0 { lines.insert("Cluster memory · \(Int((100 * used / memory).rounded()))% used", at: 0) }
        if stale { lines.insert("Last cluster reading is stale", at: 0) }
        return BarIndicator(control: .init(id: "cluster", title: title + (warnings.isEmpty ? "" : " ⚠"), help: "Cluster CPU over job slots and host warnings", symbol: "waveform.path.ecg"),
                            lines: warnings + lines)
    }
}
