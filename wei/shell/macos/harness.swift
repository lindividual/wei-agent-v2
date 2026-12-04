import Foundation

// Harness: drives the FFI surface directly, no event loop.
// Verifies everything MoonBit-side of the shell boundary.
func len16(_ ptr: UnsafePointer<UInt16>) -> Int {
  Int(UnsafeRawPointer(ptr).advanced(by: -8).load(fromByteOffset: 4, as: UInt32.self))
}
func take(_ ptr: UnsafePointer<UInt16>?) -> String {
  guard let ptr else { return "" }
  let s = String(utf16CodeUnits: ptr, count: len16(ptr))
  moonbit_decref(UnsafeMutablePointer(mutating: ptr))
  return s
}
func make(_ s: String) -> moonbit_string_t? {
  let units = Array(s.utf16)
  guard let ptr = moonbit_make_string_raw(Int32(units.count)) else { return nil }
  for (i, u) in units.enumerated() { ptr[i] = u }
  return ptr
}

moonbit_init()
_ = wei_init()

let json = take(deng_frame(520, 680))
print("FRAME:", json.prefix(2000))
