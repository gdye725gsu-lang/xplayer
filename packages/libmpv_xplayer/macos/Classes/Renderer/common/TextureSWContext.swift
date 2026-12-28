public class TextureSWContext {
  public let pixelBuffer: CVPixelBuffer

  init?(size: CGSize) {
    guard let buffer = TextureSWContext.createPixelBuffer(size) else {
      return nil
    }
    self.pixelBuffer = buffer
  }

  deinit {
    TextureSWContext.disposePixelBuffer(pixelBuffer)
  }

  private static func createPixelBuffer(_ size: CGSize) -> CVPixelBuffer? {
    let attrs =
      [
        kCVPixelBufferMetalCompatibilityKey: true
      ] as CFDictionary

    var pixelBuffer: CVPixelBuffer?
    let cvret = CVPixelBufferCreate(
      kCFAllocatorDefault,
      Int(size.width),
      Int(size.height),
      kCVPixelFormatType_32BGRA,
      attrs,
      &pixelBuffer
    )
    guard cvret == kCVReturnSuccess, let buffer = pixelBuffer else {
      NSLog("TextureSWContext: CVPixelBufferCreate failed: \(cvret)")
      return nil
    }

    return buffer
  }

  private static func disposePixelBuffer(_ pixelBuffer: CVPixelBuffer) {
    // Core Foundation objects are automatically memory managed
  }
}
