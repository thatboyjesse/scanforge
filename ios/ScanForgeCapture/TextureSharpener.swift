import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Optional sharpening after an iPhone build (the Sharpness setting in BuildSettingsView; off by
/// default). iPhone builds only support Apple's `.reduced` detail, whose 2048 colour texture can be
/// soft. Rewrites model.usdz with an unsharp mask on the colour texture only (normal, AO and roughness
/// maps are data, not pictures). Plain Foundation + Core Image so it can be tested on the Mac.
enum TextureSharpener {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Unsharp mask radius tuned on a real phone build; `amount` (0...1) scales the intensity, where
    /// 0.5 is the mild setting that looked crisp without halos.
    static let radius: Double = 1.5
    static func intensity(for amount: Double) -> Double { amount * 1.2 }

    /// Sharpen the colour texture(s) in a USDZ, replacing the file. Returns how many were sharpened.
    @discardableResult
    static func sharpen(usdz url: URL, amount: Double) throws -> Int {
        guard amount > 0 else { return 0 }
        var entries = try USDZArchive.read(url)
        var count = 0
        for index in entries.indices where isColorTexture(entries[index].name) {
            entries[index].data = try sharpenPNG(entries[index].data, intensity: intensity(for: amount))
            count += 1
        }
        guard count > 0 else { return 0 }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).usdz")
        try USDZArchive.write(entries, to: tmp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        return count
    }

    /// Object Capture names textures <mesh>_tex0.png (colour), _norm0, _ao0, _roughness0.
    static func isColorTexture(_ name: String) -> Bool {
        let file = (name as NSString).lastPathComponent.lowercased()
        return (file.hasSuffix(".png") || file.hasSuffix(".jpg") || file.hasSuffix(".jpeg")) && file.contains("_tex")
    }

    static func sharpenPNG(_ data: Data, intensity: Double) throws -> Data {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: false]) else {
            throw Failure(errorDescription: "Couldn't read the model's texture.")
        }
        let filter = CIFilter.unsharpMask()
        filter.inputImage = image
        filter.radius = Float(radius)
        filter.intensity = Float(intensity)
        // Unsharp mask samples outside the edges; crop back to the texture's exact size.
        guard let output = filter.outputImage?.cropped(to: image.extent) else {
            throw Failure(errorDescription: "Couldn't sharpen the texture.")
        }
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CIContext(options: [.workingColorSpace: colorSpace])
        guard let png = context.pngRepresentation(of: output, format: .RGBA8, colorSpace: colorSpace) else {
            throw Failure(errorDescription: "Couldn't save the sharpened texture.")
        }
        return png
    }
}

/// Minimal USDZ (uncompressed zip, 64-byte aligned file data) reader and writer.
enum USDZArchive {
    struct Entry {
        var name: String
        var data: Data
    }

    static func read(_ url: URL) throws -> [Entry] {
        let zip = try Data(contentsOf: url, options: .mappedIfSafe)
        func u16(_ o: Int) -> Int { Int(zip[zip.startIndex + o]) | Int(zip[zip.startIndex + o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }

        // End of central directory: last occurrence of PK\5\6 (comment can follow it).
        var eocd = zip.count - 22
        while eocd >= 0 && u32(eocd) != 0x0605_4b50 { eocd -= 1 }
        guard eocd >= 0 else { throw TextureSharpener.Failure(errorDescription: "model.usdz isn't a valid USDZ.") }

        var entries: [Entry] = []
        var cd = u32(eocd + 16)
        for _ in 0..<u16(eocd + 10) {
            guard u32(cd) == 0x0201_4b50, u16(cd + 10) == 0 else {
                throw TextureSharpener.Failure(errorDescription: "model.usdz uses compression, which USDZ doesn't allow.")
            }
            let size = u32(cd + 20)
            let nameLength = u16(cd + 28), extraLength = u16(cd + 30), commentLength = u16(cd + 32)
            let local = u32(cd + 42)
            let name = String(decoding: zip[(zip.startIndex + cd + 46)..<(zip.startIndex + cd + 46 + nameLength)], as: UTF8.self)
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            entries.append(Entry(name: name, data: Data(zip[(zip.startIndex + start)..<(zip.startIndex + start + size)])))
            cd += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    /// Order is kept: USDZ requires the root layer (.usdc) to be the first file.
    static func write(_ entries: [Entry], to url: URL) throws {
        var out = Data()
        var central = Data()
        func put16(_ d: inout Data, _ v: Int) { d.append(UInt8(v & 0xff)); d.append(UInt8(v >> 8 & 0xff)) }
        func put32(_ d: inout Data, _ v: Int) { put16(&d, v & 0xffff); put16(&d, v >> 16 & 0xffff) }

        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = CRC32.checksum(entry.data)
            let offset = out.count
            // Pad with an extra field so the file data starts on a 64-byte boundary.
            var padding = (64 - (offset + 30 + name.count) % 64) % 64
            if padding > 0 && padding < 4 { padding += 64 } // an extra field needs at least its 4-byte header

            put32(&out, 0x0403_4b50); put16(&out, 20); put16(&out, 0); put16(&out, 0) // version, flags, stored
            put16(&out, 0); put16(&out, 0x21) // time, date (1980-01-01)
            put32(&out, crc); put32(&out, entry.data.count); put32(&out, entry.data.count)
            put16(&out, name.count); put16(&out, padding)
            out.append(name)
            if padding > 0 {
                put16(&out, 0x1986); put16(&out, padding - 4) // unregistered id, ignored by readers
                out.append(Data(count: padding - 4))
            }
            out.append(entry.data)

            put32(&central, 0x0201_4b50); put16(&central, 20); put16(&central, 20); put16(&central, 0); put16(&central, 0)
            put16(&central, 0); put16(&central, 0x21)
            put32(&central, crc); put32(&central, entry.data.count); put32(&central, entry.data.count)
            put16(&central, name.count); put16(&central, 0); put16(&central, 0) // extra, comment
            put16(&central, 0); put16(&central, 0); put32(&central, 0) // disk, internal, external attributes
            put32(&central, offset)
            central.append(name)
        }

        let centralOffset = out.count
        out.append(central)
        put32(&out, 0x0605_4b50); put16(&out, 0); put16(&out, 0)
        put16(&out, entries.count); put16(&out, entries.count)
        put32(&out, central.count); put32(&out, centralOffset); put16(&out, 0)
        try out.write(to: url, options: .atomic)
    }
}

private enum CRC32 {
    static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func checksum(_ data: Data) -> Int {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { bytes in
            for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8) }
        }
        return Int(crc ^ 0xFFFF_FFFF)
    }
}
