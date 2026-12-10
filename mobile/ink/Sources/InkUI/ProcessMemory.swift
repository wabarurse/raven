#if canImport(UIKit)
import Foundation
import Darwin

/// The app's memory as iOS counts it against its limit: `phys_footprint` (what the jetsam limit is checked against), not resident size.
enum ProcessMemory {
  static func footprintBytes() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
  }
}
#endif
