import AppKit

let dimension = 12
let space = CGColorSpaceCreateDeviceRGB()
guard let source = CGContext(data: nil, width: dimension, height: dimension, bitsPerComponent: 8,
                             bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError() }
source.setFillColor(NSColor.white.cgColor)
source.fill(CGRect(x: 2, y: 2, width: 8, height: 8))
guard let shape = source.makeImage(), let rim = ChatGlassBubbleRim.image(shape: shape, scale: 1),
      let again = ChatGlassBubbleRim.image(shape: shape, scale: 1), rim === again,
      let output = CGContext(data: nil, width: dimension, height: dimension, bitsPerComponent: 8,
                             bytesPerRow: dimension * 4, space: space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError() }
output.draw(rim, in: CGRect(x: 0, y: 0, width: dimension, height: dimension))
let pixels = output.data!.assumingMemoryBound(to: UInt8.self)
func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * dimension + x) * 4 + 3] }
precondition(alpha(5, 5) == 0)
precondition(alpha(2, 5) > 0)
precondition(alpha(0, 0) == 0)
precondition(ChatGlassBubbleRim.image(shape: shape, scale: .nan) == nil)
print("Glass bubble rim passed")
