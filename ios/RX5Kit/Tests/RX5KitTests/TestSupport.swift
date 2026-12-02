import Foundation
import CoreGraphics
import XCTest

enum Fixture {
    static func url(_ name: String) throws -> URL {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        guard let url = Bundle.module.url(forResource: parts[0], withExtension: parts[1], subdirectory: "Fixtures") else {
            throw XCTSkip("missing fixture \(name)")
        }
        return url
    }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: url(name))
    }

    /// Real full-length samples (not in git). Skips the test when absent: that is visible as a skip in
    /// the summary, and full-file remux is not verified until these tests have actually run.
    static func fullSample(_ name: String) throws -> URL {
        var dir = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { dir.deleteLastPathComponent() } // Tests/RX5KitTests -> RX5Kit -> ios -> RX5
        let url = dir.appendingPathComponent("samples/\(name)")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("\(name) is not in samples/: full-file acceptance NOT verified")
        }
        return url
    }
}

func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("RX5KitTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}


/// Mean of 0.299 R + 0.587 G + 0.114 B over the raw pixels of `image` (0...255), read without any
/// colour-space conversion (VideoToolbox hands out 32-bit BGRA; drawing into a gray context would shift
/// the value by ~10 because of the image's colour profile).
func meanLuminance(of image: CGImage) -> Double {
    precondition(image.bitsPerPixel == 32 && image.bitsPerComponent == 8, "expected 8-bit BGRA/RGBA")
    let data = image.dataProvider!.data! as Data
    let bgr = image.bitmapInfo.contains(.byteOrder32Little)
    var sum = 0.0
    for y in 0 ..< image.height {
        let row = data.startIndex + y * image.bytesPerRow
        for x in 0 ..< image.width {
            let p = row + x * 4
            let (r, b) = bgr ? (Double(data[p + 2]), Double(data[p])) : (Double(data[p]), Double(data[p + 2]))
            sum += 0.299 * r + 0.587 * Double(data[p + 1]) + 0.114 * b
        }
    }
    return sum / Double(image.width * image.height)
}

/// Frame 0 of `020A_head_2MB.ts`: `ffmpeg -i 020A_head_2MB.ts -frames:v 1 -pix_fmt rgb24 -f rawvideo`, then
/// 0.299 R + 0.587 G + 0.114 B averaged over all pixels = 121.35 (our decode differs from ffmpeg's by
/// about 49 dB PSNR, i.e. well under 1 level). An all-black or garbage decode is far from this.
let frame0ReferenceLuminance = 121.35
let frame0LuminanceTolerance = 2.0

func assertMatchesFrame0Luminance(_ image: CGImage, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(meanLuminance(of: image), frame0ReferenceLuminance, accuracy: frame0LuminanceTolerance,
                   "thumbnail does not look like frame 0", file: file, line: line)
}
