import CoreText
import CoreFoundation

// MoonBit string objects: 8-byte header (rc, meta) before UTF-16 data;
// meta is the length in units. Shared by every link unit in this shell.
func moonbitStringLen(_ ptr: UnsafePointer<UInt16>) -> Int {
  let meta = UnsafeRawPointer(ptr).advanced(by: -8).load(fromByteOffset: 4, as: UInt32.self)
  return Int(meta)
}

// Text measurement for the layout engine, via CoreText.
// Protocol: width×64 fixed-point in high 32 bits, height×64 in low 32.
// The measure implementation is the ONLY font knowledge in the system
// outside the drawing pass — layout correctness depends on its honesty.
// Drawing uses NSFont.systemFont; measuring must use the same face or
// bubbles will size against a different font than they render with.
private func makeFont(_ size: Double, _ bold: Bool) -> CTFont {
  let base = CTFontCreateWithName(".AppleSystemUIFont" as CFString, size, nil)
  guard bold else { return base }
  let traits = CTFontSymbolicTraits.boldTrait
  return CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) ?? base
}

@_cdecl("deng_measure_text")
public func deng_measure_text(
  _ textPtr: UnsafePointer<UInt16>,
  _ size: Double,
  _ bold: Int32,
  _ maxW: Double
) -> Int64 {
  let len = moonbitStringLen(textPtr)
  let string = len > 0 ? String(utf16CodeUnits: textPtr, count: len) : ""
  let font = makeFont(size, bold != 0)
  let attrs: [CFString: Any] = [kCTFontAttributeName: font]
  let astr = CFAttributedStringCreate(nil, string as CFString, attrs as CFDictionary)!
  let framesetter = CTFramesetterCreateWithAttributedString(astr)
  let constraint = CGSize(
    width: maxW > 0 && maxW < 100000 ? maxW : .greatestFiniteMagnitude,
    height: .greatestFiniteMagnitude
  )
  var fit = CFRange()
  let measured = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), nil, constraint, &fit)
  // empty text still occupies a line — layout depends on it for spacing
  var height = Double(measured.height)
  if len == 0 {
    height = size * 1.4
  }
  let wi = Int64((Double(measured.width) * 64).rounded()) & 0xffffffff
  let hi = Int64((height * 64).rounded()) & 0xffffffff
  return (wi << 32) | hi
}
