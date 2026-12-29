import ClusterMemoryBus
import Darwin

struct Config: Sendable {
    static let usage = """
    fabric-offload --role master --port 9000
    fabric-offload --role worker --host <master IPv4> --port 9000
    [--bind <local IPv4>] [--host <peer IPv4>] [--reverse]
    [--mode auto|direct|slab] [--bytes 67108864] [--rounds 5] [--timeout-ms 3000] [--stall-ms 0]
    [--workload affine|delta|staged|dense|tiles] [--patch-bytes 65536] [--hz 0] [--lead-us 6000] [--retries 1]
    [--peer2 localIPv4,peerIPv4,port] [--link 1|2] [--policy pull|fixed]
    --peer2 on master adds a second independent connection. --bytes is per shard.
    tiles: --rounds is the total job count. --link selects the worker id or solo link.
    lead-us requires hz=120. Set 0 to compare independent timers.
    delta, staged and dense use two fixed slabs and FP32 sizes. hz=0 runs unpaced.
    --reverse on both peers makes the worker listen and the master connect.
    """
    let master, reverse, slab: Bool
    let local, host: String
    let port: UInt16
    let bytes, rounds, timeout, stall: Int
    let workload: String
    let patchBytes, hz, retries, leadUS: Int
    let link: Int
    let policy: ShardQueue.Policy
    var resident: Bool { workload != "affine" && workload != "tiles" }
    var mapped: Bool { workload == "delta" && patchBytes <= ThunderboltChannel.chunk }
    var dense: Bool { workload == "dense" }

    static func endpoints(_ arguments: [String]) throws -> [Config] {
        var args = arguments
        guard let i = args.firstIndex(of: "--peer2") else { return [try Config(args)] }
        guard i + 1 < args.count else { throw BusError(usage) }
        let other = args[i+1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        args.removeSubrange(i...i+1)
        let first = try Config(args)
        guard first.master, first.link == 1, first.workload != "affine", other.count == 3,
              first.host != other[1], first.local != other[0] else { throw BusError(usage) }
        let ips = [first.local, first.host, other[0], other[1]]
        var addr = in_addr()
        guard Set(ips).count == 4, ips.allSatisfy({ inet_pton(AF_INET, $0, &addr) == 1 && addr.s_addr != 0 })
        else { throw BusError("Specify distinct, explicit IPv4 GIDs for both Thunderbolt links") }
        return [first, try Config(args, second: other)]
    }

    private init(_ args: [String], second: [String]? = nil) throws {
        var opts = [String:String]()
        var it = args.dropFirst().makeIterator()
        while let key = it.next() {
            guard opts[key] == nil else { throw BusError("Duplicate \(key)") }
            if key == "--reverse" { opts[key] = "true"; continue }
            guard ["--mode","--role","--host","--bind","--port","--bytes","--rounds","--timeout-ms","--stall-ms","--workload","--patch-bytes","--hz","--lead-us","--retries","--policy","--link"].contains(key),
                  let value = it.next(), !value.hasPrefix("--") else { throw BusError(Self.usage) }
            opts[key] = value
        }
        if let second {
            opts["--bind"] = second[0]
            opts["--host"] = second[1]
            opts["--port"] = second[2]
            opts["--link"] = "2"
        }
        guard let id = Int(opts["--link"] ?? "1"), (1...2).contains(id),
              let selection = ShardQueue.Policy(rawValue: opts["--policy"] ?? "pull"),
              let role = opts["--role"], ["master","worker"].contains(role),
              let p = UInt16(opts["--port"] ?? "9000"), p > 1023,
              let n = Int(opts["--bytes"] ?? "67108864"), n > 0, n/4 <= UInt32.max,
              let r = Int(opts["--rounds"] ?? "5"), (1...100000).contains(r),
              let t = Int(opts["--timeout-ms"] ?? "3000"), (100...60000).contains(t),
              let d = Int(opts["--stall-ms"] ?? "0"), (0...60000).contains(d)
        else { throw BusError(Self.usage) }
        let work = opts["--workload"] ?? "affine"
        link = id
        policy = selection
        let tiles = work == "tiles"
        guard ["affine","dense","delta","staged","tiles"].contains(work),
              tiles || opts["--policy"] == nil, !tiles || (n % 4 == 0 && n >= 4),
              let patch = Int(opts["--patch-bytes"] ?? String(min(65536,n))),
              let pace = Int(opts["--hz"] ?? "0"), (0...1000).contains(pace),
              let lead = Int(opts["--lead-us"] ?? (pace == 120 ? "6000" : "0")),
              (0...8333).contains(lead), lead == 0 || pace == 120,
              let limit = Int(opts["--retries"] ?? "1"), (0...5).contains(limit)
        else { throw BusError(Self.usage) }
        if work != "affine" && !tiles {
            guard n % 4 == 0, patch > 0, patch <= n, patch % 4 == 0, opts["--mode"] != "direct"
            else { throw BusError("Resident mode requires aligned FP32 state, patch <= state, and auto or slab") }
        } else if ["--patch-bytes","--hz","--lead-us","--retries"].contains(where: { opts[$0] != nil }) {
            throw BusError("Patch, pacing and recovery options require --workload delta or dense")
        }
        workload = work
        patchBytes = patch
        hz = pace
        leadUS = lead
        retries = limit
        switch opts["--mode"] ?? "auto" {
        case "auto": slab = (work != "affine" && !tiles) || n > 192 << 20
        case "direct":
            guard n <= 192 << 20 else { throw BusError("Direct registration exceeds 192 MiB") }
            slab = false
        case "slab": slab = true
        default: throw BusError(Self.usage)
        }
        master = role == "master"
        reverse = opts["--reverse"] != nil
        local = opts["--bind"] ?? ""
        host = opts["--host"] ?? ""
        guard master != reverse || !host.isEmpty else { throw BusError(Self.usage) }
        port = p
        bytes = n
        rounds = r
        timeout = t
        stall = d
    }
}
