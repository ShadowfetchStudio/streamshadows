import Darwin

/// Reads how much of the stream is still waiting on the publisher's connection.
///
/// A slow uplink fills the kernel's send queue (and the network path,
/// whose bytes stay unacknowledged) without StreamShadows seeing any delay of its own. That hidden backlog
/// later drains at link speed and reaches the ingest server as several seconds of media in one second,
/// which YouTube rejects as "sending data faster than realtime". The send queue's byte count covers both
/// the unsent and the unacknowledged bytes, so it measures the whole backlog below FFmpeg.
enum SocketBacklog {
    /// Largest send-queue byte count over the process's established TCP connections, or `nil` when it
    /// cannot be read (the process exited, or it has not connected yet).
    static func queuedBytes(pid: pid_t, localPort: UInt16? = nil, remotePort: UInt16? = nil) -> Int? {
        guard pid > 0 else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return nil }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 8)
        let filled = fds.withUnsafeMutableBytes { raw in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(raw.count))
        }
        guard filled > 0 else { return nil }
        var largest: Int?
        for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP),
                  info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_ESTABLISHED else { continue }
            let tcp = info.psi.soi_proto.pri_tcp.tcpsi_ini
            if let localPort, UInt16(truncatingIfNeeded: tcp.insi_lport).bigEndian != localPort { continue }
            if let remotePort, UInt16(truncatingIfNeeded: tcp.insi_fport).bigEndian != remotePort { continue }
            largest = max(largest ?? 0, Int(info.psi.soi_snd.sbi_cc))
        }
        return largest
    }

    /// Milliseconds of stream the backlog holds at the given total bitrate.
    static func milliseconds(bytes: Int, totalKbps: Int) -> Double {
        guard bytes > 0, totalKbps > 0 else { return 0 }
        return Double(bytes) * 8 / Double(totalKbps)
    }
}
