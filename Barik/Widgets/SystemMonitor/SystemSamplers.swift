import AppKit
import Darwin
import Foundation
import SystemConfiguration

// MARK: - Samples

struct CPUSample {
    /// Busy fraction (0...1) across all cores.
    let usage: Double
    let user: Double
    let system: Double
    /// Busy fraction (0...1) per logical core.
    let cores: [Double]
    /// 1, 5 and 15 minute load averages.
    let loadAverage: [Double]
}

enum MemoryPressure {
    case normal
    case warning
    case critical
}

struct MemorySample {
    let total: UInt64
    let app: UInt64
    let wired: UInt64
    let compressed: UInt64
    let cached: UInt64
    let swapUsed: UInt64
    let pressure: MemoryPressure

    /// Matches Activity Monitor's "Memory Used".
    var used: UInt64 { app + wired + compressed }
    var usedFraction: Double { total > 0 ? min(Double(used) / Double(total), 1) : 0 }
}

struct InterfaceThroughput: Identifiable {
    let name: String
    /// Bytes per second.
    let down: Double
    /// Bytes per second.
    let up: Double

    var id: String { name }
}

struct NetworkSample {
    let interfaces: [InterfaceThroughput]
    let primaryInterface: String?

    /// Resolves `"auto"` to the primary interface; any other value names an interface.
    func interfaceName(for selection: String) -> String? {
        selection == "auto" ? primaryInterface : selection
    }

    func throughput(for selection: String) -> InterfaceThroughput? {
        guard let name = interfaceName(for: selection) else { return nil }
        return interfaces.first { $0.name == name }
    }
}

struct ProcessUsage: Identifiable {
    let pid: pid_t
    let name: String
    /// Percent of one core, as reported by `ps`.
    let cpu: Double
    /// Resident memory in bytes.
    let memory: UInt64

    var id: pid_t { pid }
}

struct ProcessSnapshot {
    let topCPU: [ProcessUsage]
    let topMemory: [ProcessUsage]
}

// MARK: - CPU

/// Diffs per-core Mach tick counters between calls.
struct CPUSampler {
    private struct Ticks {
        var user: UInt32
        var system: UInt32
        var idle: UInt32
        var nice: UInt32
    }

    private var previous: [Ticks]?

    mutating func reset() {
        previous = nil
    }

    /// Reads the counters without producing a sample.
    mutating func prime() {
        previous = Self.readTicks()
    }

    mutating func sample() -> CPUSample? {
        guard let now = Self.readTicks() else { return nil }
        defer { previous = now }
        guard let previous, previous.count == now.count else { return nil }

        var cores: [Double] = []
        cores.reserveCapacity(now.count)
        var user = 0.0
        var system = 0.0
        var total = 0.0
        for (current, last) in zip(now, previous) {
            // Tick counters are 32-bit and may wrap.
            let coreUser = Double(current.user &- last.user) + Double(current.nice &- last.nice)
            let coreSystem = Double(current.system &- last.system)
            let coreTotal = coreUser + coreSystem + Double(current.idle &- last.idle)
            cores.append(coreTotal > 0 ? min((coreUser + coreSystem) / coreTotal, 1) : 0)
            user += coreUser
            system += coreSystem
            total += coreTotal
        }

        var load = [Double](repeating: 0, count: 3)
        if getloadavg(&load, 3) != 3 {
            load = []
        }

        guard total > 0 else {
            return CPUSample(usage: 0, user: 0, system: 0, cores: cores, loadAverage: load)
        }
        return CPUSample(
            usage: min((user + system) / total, 1),
            user: user / total,
            system: system / total,
            cores: cores,
            loadAverage: load)
    }

    private static func readTicks() -> [Ticks]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(
            mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard result == KERN_SUCCESS, let info else { return nil }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: info),
                vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        let states = Int(CPU_STATE_MAX)
        return (0..<Int(cpuCount)).map { core in
            let base = core * states
            return Ticks(
                user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }
    }
}

// MARK: - Memory

enum MemorySampler {
    static func sample() -> MemorySample? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let pageSize = UInt64(vm_kernel_page_size)
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let app = internalPages > purgeable ? internalPages - purgeable : 0

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapUsed: UInt64 =
            sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 ? swap.xsu_used : 0

        var level: Int32 = 0
        var levelSize = MemoryLayout<Int32>.size
        let pressure: MemoryPressure
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0) == 0 {
            switch level {
            case 4: pressure = .critical
            case 2: pressure = .warning
            default: pressure = .normal
            }
        } else {
            pressure = .normal
        }

        return MemorySample(
            total: ProcessInfo.processInfo.physicalMemory,
            app: app * pageSize,
            wired: UInt64(stats.wire_count) * pageSize,
            compressed: UInt64(stats.compressor_page_count) * pageSize,
            cached: (UInt64(stats.external_page_count) + purgeable) * pageSize,
            swapUsed: swapUsed,
            pressure: pressure)
    }
}

// MARK: - Network

/// Diffs 64-bit per-interface byte counters (`NET_RT_IFLIST2`) between calls.
struct NetworkSampler {
    private struct Counters {
        var received: UInt64
        var sent: UInt64
    }

    private var previous: [String: Counters]?
    private var previousTime: TimeInterval = 0
    private var buffer: [UInt8] = []
    private let store = SCDynamicStoreCreate(nil, "Barik.NetworkSampler" as CFString, nil, nil)

    mutating func reset() {
        previous = nil
    }

    mutating func prime() {
        previous = readCounters()
        previousTime = ProcessInfo.processInfo.systemUptime
    }

    mutating func sample() -> NetworkSample? {
        guard let now = readCounters() else { return nil }
        let time = ProcessInfo.processInfo.systemUptime
        defer {
            previous = now
            previousTime = time
        }
        let elapsed = time - previousTime
        guard let previous, elapsed > 0 else { return nil }

        let interfaces = now.compactMap { name, counters -> InterfaceThroughput? in
            guard let last = previous[name] else { return nil }
            // Counters reset when an interface goes down; treat that as no traffic.
            let received = counters.received >= last.received ? counters.received - last.received : 0
            let sent = counters.sent >= last.sent ? counters.sent - last.sent : 0
            return InterfaceThroughput(
                name: name, down: Double(received) / elapsed, up: Double(sent) / elapsed)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        return NetworkSample(interfaces: interfaces, primaryInterface: primaryInterface())
    }

    private func primaryInterface() -> String? {
        guard let store else { return nil }
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                let name = value["PrimaryInterface"] as? String
            {
                return name
            }
        }
        return nil
    }

    /// Byte counters of every interface that is up and not a loopback.
    private mutating func readCounters() -> [String: Counters]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, u_int(mib.count), nil, &length, nil, 0) == 0 else { return nil }
        if buffer.count < length {
            buffer = [UInt8](repeating: 0, count: length)
        }
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }

        var counters: [String: Counters] = [:]
        var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                defer { offset += Int(header.ifm_msglen) }
                guard header.ifm_msglen > 0 else {
                    offset = length
                    return
                }
                guard Int32(header.ifm_type) == RTM_IFINFO2,
                    offset + MemoryLayout<if_msghdr2>.size <= length
                else { continue }

                let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                let flags = message.ifm_flags
                guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                    if_indextoname(UInt32(message.ifm_index), &nameBuffer) != nil
                else { continue }

                counters[String(cString: nameBuffer)] = Counters(
                    received: message.ifm_data.ifi_ibytes,
                    sent: message.ifm_data.ifi_obytes)
            }
        }
        return counters
    }
}

// MARK: - Processes

/// Lists the busiest processes with `ps`, which can read every process
/// (it is setuid root), unlike `proc_pidinfo` from an unprivileged app.
enum ProcessSampler {
    static func sample(limit: Int) -> ProcessSnapshot? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Acwwxo", "pid=,pcpu=,rss=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
            let output = String(data: data, encoding: .utf8)
        else { return nil }

        let ownPID = process.processIdentifier
        var entries: [(pid: pid_t, cpu: Double, memory: UInt64, command: Substring)] = []
        for line in output.split(separator: "\n") {
            let fields = line.split(
                separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4,
                let pid = pid_t(fields[0]), pid != ownPID,
                let cpu = Double(fields[1]),
                let rssKB = UInt64(fields[2])
            else { continue }
            entries.append((pid, cpu, rssKB * 1024, fields[3]))
        }

        let byCPU = entries.sorted { $0.cpu > $1.cpu }.prefix(limit)
        let byMemory = entries.sorted { $0.memory > $1.memory }.prefix(limit)
        var names: [pid_t: String] = [:]
        func usage(_ entry: (pid: pid_t, cpu: Double, memory: UInt64, command: Substring))
            -> ProcessUsage
        {
            let name =
                names[entry.pid]
                ?? displayName(pid: entry.pid, fallback: String(entry.command))
            names[entry.pid] = name
            return ProcessUsage(pid: entry.pid, name: name, cpu: entry.cpu, memory: entry.memory)
        }
        return ProcessSnapshot(topCPU: byCPU.map(usage), topMemory: byMemory.map(usage))
    }

    /// `ps -c` truncates names to 16 characters; prefer the app name or the
    /// executable's file name.
    private static func displayName(pid: pid_t, fallback: String) -> String {
        if let name = NSRunningApplication(processIdentifier: pid)?.localizedName {
            return name
        }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            return URL(fileURLWithPath: String(cString: path)).lastPathComponent
        }
        return fallback
    }
}
