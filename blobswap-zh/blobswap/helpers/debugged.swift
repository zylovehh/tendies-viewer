//
//  debugged.swift
//  opium
//
//  Created by ruter on 19.09.26.
//

import Darwin

@_cdecl("debugged")
public func debugged() -> Int32 {
    return is_debugged() ? 1 : 0
}

func is_debugged() -> Bool {
    var info = kinfo_proc()
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    var size = MemoryLayout<kinfo_proc>.stride

    let rc = sysctl(&mib, u_int(mib.count), &info, &size, nil, 0)
    if rc != 0 { return false }

    let P_TRACED: Int32 = 0x00000800
    return (info.kp_proc.p_flag & P_TRACED) != 0
}
