import CoreText
import CoreFoundation

// MoonBit string objects carry an 8-byte header (rc, meta) before the data;
// meta is the length in UTF-16 units for array-kind objects.
func moonbitStringLen(_ ptr: UnsafePointer<UInt16>) -> Int {
  let meta = UnsafeRawPointer(ptr).advanced(by: -8).load(fromByteOffset: 4, as: UInt32.self)
  return Int(meta)
}

// Text measurement for the framework's layout engine, via CoreText.
// Protocol: width×64 fixed-point in high 32 bits, height×64 in low 32.
@_cdecl("deng_measure_text")
public func deng_measure_text(
  _ textPtr: UnsafePointer<UInt16>,
  _ size: Double,
  _ bold: Int32,
  _ maxW: Double
) -> Int64 {
  let len = moonbitStringLen(textPtr)
  guard len > 0 else {
    // empty text still has line height
    let h = measureHeight(text: "", size: size, bold: bold != 0, maxW: maxW)
    return pack(w: 0, h: h)
  }
  let string = String(utf16CodeUnits: textPtr, count: len)
  let (w, h) = measureCoreText(string, size: size, bold: bold != 0, maxW: maxW)
  return pack(w: w, h: h)
}

private func measureHeight(text: String, size: Double, bold: Bool, maxW: Double) -> Double {
  measureCoreText(text, size: size, bold: bold, maxW: maxW).1
}

private func pack(w: Double, h: Double) -> Int64 {
  let wi = Int64((w * 64).rounded()) & 0xffffffff
  let hi = Int64((h * 64).rounded()) & 0xffffffff
  return (wi << 32) | hi
}

private func measureCoreText(_ text: String, size: Double, bold: Bool, maxW: Double) -> (Double, Double) {
  let weight = bold ? UIFontWeightBold : UIFontWeightRegular
  _ = weight
  let font = CTFontCreateWithName(".AppleSystemUIFont" as CFString, size, nil)
  let attrs: [CFString: Any] = [kCTFontAttributeName: font]
  let astr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
  let framesetter = CTFramesetterCreateWithAttributedString(astr)
  let constraint = CGSize(width: maxW > 0 && maxW < 100000 ? maxW : .greatestFiniteMagnitude,
                          height: .greatestFiniteMagnitude)
  var fit = CFRange()
  let measured = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), nil, constraint, &fit)
  return (Double(measured.width), Double(measured.height))
}

// UIFontWeight* are UIKit; use a simple stand-in to keep this file CoreText-only.
private let UIFontWeightBold: Double = 0.4
private let UIFontWeightRegular: Double = 0.0
