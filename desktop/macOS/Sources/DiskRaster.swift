import CoreGraphics
import CoreImage
import Darwin
import Foundation
import zlib

/// A temporary premultiplied sRGB RGBA8 raster. File offsets increase from bottom to top.
final class DiskRaster: NSObject, @unchecked Sendable {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let tileWidth = 2048
    private static let tileHeight = 128
    private static let stripBudget = 16 * 1024 * 1024

    let width: Int
    let height: Int
    let extent: CGRect
    private let file: Int32
    private let url: URL
    private let rowBytes: Int
    private let errorLock = NSLock()
    private var firstReadError: Error?

    init(width: Int, height: Int, url: URL) throws {
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        let (fileBytes, fileOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, !rowOverflow, !fileOverflow else {
            throw DiskRasterError.invalidSize
        }
        let fd = open(url.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.fileError() }
        guard ftruncate(fd, off_t(fileBytes)) == 0 else {
            let error = Self.fileError()
            close(fd)
            unlink(url.path)
            throw error
        }
        self.width = width
        self.height = height
        extent = CGRect(x: 0, y: 0, width: width, height: height)
        self.url = url
        file = fd
        self.rowBytes = rowBytes
        super.init()
    }

    deinit {
        close(file)
        unlink(url.path)
    }

    var image: CIImage {
        CIImage(
            imageProvider: self, size: width, height, format: .RGBA8, colorSpace: Self.colorSpace,
            options: [.providerTileSize: CIVector(x: 512, y: 128)]
        )
    }

    func write(_ image: CIImage, in region: CGRect, context: CIContext, colorSpace: CGColorSpace) throws {
        guard let x = Int(exactly: region.minX), let y = Int(exactly: region.minY),
              let regionWidth = Int(exactly: region.width), let regionHeight = Int(exactly: region.height),
              Self.contains(x: x, y: y, width: regionWidth, height: regionHeight, inWidth: width, height: height) else {
            throw DiskRasterError.invalidSize
        }
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: min(regionWidth, Self.tileWidth) * min(regionHeight, Self.tileHeight) * 4, alignment: 64
        )
        defer { buffer.deallocate() }
        for tileY in stride(from: y, to: y + regionHeight, by: Self.tileHeight) {
            let tileHeight = min(Self.tileHeight, y + regionHeight - tileY)
            for tileX in stride(from: x, to: x + regionWidth, by: Self.tileWidth) {
                try Task.checkCancellation()
                let tileWidth = min(Self.tileWidth, x + regionWidth - tileX)
                let tileRowBytes = tileWidth * 4
                try Self.render(
                    image, in: CGRect(x: tileX, y: tileY, width: tileWidth, height: tileHeight),
                    to: buffer, context: context, colorSpace: colorSpace
                )
                // Core Image delivers top-down rows even though the rectangle uses a lower-left origin.
                for row in 0..<tileHeight {
                    let fileOffset = (tileY + tileHeight - 1 - row) * rowBytes + tileX * 4
                    try transfer(bytes: buffer + row * tileRowBytes, count: tileRowBytes, offset: fileOffset, writing: true)
                }
            }
        }
    }

    override func provideImageData(
        _ data: UnsafeMutableRawPointer, bytesPerRow: Int, origin x: Int, _ y: Int,
        size tileWidth: Int, _ tileHeight: Int, userInfo: Any?
    ) {
        do {
            guard Self.contains(x: x, y: y, width: tileWidth, height: tileHeight, inWidth: width, height: height) else {
                throw DiskRasterError.invalidSize
            }
            let tileRowBytes = tileWidth * 4
            guard bytesPerRow >= tileRowBytes else { throw DiskRasterError.invalidSize }
            for row in 0..<tileHeight {
                // Unlike render bounds, the provider's rectangle is relative to the upper-left corner.
                let fileOffset = (height - 1 - y - row) * rowBytes + x * 4
                try transfer(bytes: data + row * bytesPerRow, count: tileRowBytes, offset: fileOffset, writing: false)
            }
        } catch {
            errorLock.withLock {
                if firstReadError == nil { firstReadError = error }
            }
            let (size, overflow) = tileHeight.multipliedReportingOverflow(by: bytesPerRow)
            if tileHeight > 0 && bytesPerRow > 0 && !overflow { memset(data, 0, size) }
        }
    }

    func checkReadError() throws {
        if let error = errorLock.withLock({ firstReadError }) { throw error }
    }

    private static func contains(x: Int, y: Int, width: Int, height: Int, inWidth fullWidth: Int, height fullHeight: Int) -> Bool {
        x >= 0 && x <= fullWidth && y >= 0 && y <= fullHeight &&
        width > 0 && width <= fullWidth - x && height > 0 && height <= fullHeight - y
    }

    private func transfer(bytes: UnsafeMutableRawPointer, count: Int, offset: Int, writing: Bool) throws {
        var completed = 0
        while completed < count {
            let remaining = count - completed
            let fileOffset = off_t(offset + completed)
            let size = writing
                ? pwrite(file, bytes + completed, remaining, fileOffset)
                : pread(file, bytes + completed, remaining, fileOffset)
            if size < 0 && errno == EINTR { continue }
            guard size > 0 else { throw size == 0 ? POSIXError(.EIO) : Self.fileError() }
            completed += size
        }
    }

    private static func fileError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func render(
        _ image: CIImage, in region: CGRect, to buffer: UnsafeMutableRawPointer,
        context: CIContext, colorSpace: CGColorSpace
    ) throws {
        try autoreleasepool {
            let width = Int(region.width)
            let destination = CIRenderDestination(
                bitmapData: buffer, width: width, height: Int(region.height), bytesPerRow: width * 4, format: .RGBA8
            )
            destination.colorSpace = colorSpace
            destination.alphaMode = .premultiplied
            destination.isFlipped = true
            _ = try context.startTask(toRender: image, from: region, to: destination, at: .zero).waitUntilCompleted()
        }
    }

    /// Encodes a lazy, premultiplied sRGB Core Image graph without a full-sized output bitmap.
    static func save(
        _ image: CIImage, to url: URL, format: OutputFormat, context: CIContext, colorSpace: CGColorSpace,
        progress: @escaping @Sendable (Double) -> Void = { _ in }, check: () throws -> Void = {}
    ) throws {
        guard format == .png else { throw DiskRasterError.unsupportedFormat }
        guard let width = Int(exactly: image.extent.width), let height = Int(exactly: image.extent.height),
              let minX = Int(exactly: image.extent.minX), let minY = Int(exactly: image.extent.minY),
              width > 0, width <= Int32.max, height > 0, height <= Int32.max,
              Int(exactly: image.extent.maxY) != nil, Int(exactly: image.extent.maxX) != nil else {
            throw DiskRasterError.invalidSize
        }
        try Task.checkCancellation()
        let stage = url.deletingLastPathComponent().appendingPathComponent(".shurup-\(UUID().uuidString)")
        let fd = open(stage.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw fileError() }
        defer { unlink(stage.path) }
        let writer = try StreamedPNG(file: FileHandle(fileDescriptor: fd, closeOnDealloc: true), width: width, height: height)
        let stripeRowBytes = width * 4
        let rows = max(1, min(tileHeight, stripBudget / stripeRowBytes))
        let tile = UnsafeMutableRawPointer.allocate(byteCount: min(tileWidth, width) * rows * 4, alignment: 64)
        defer { tile.deallocate() }
        // Very wide images can exceed the strip budget even with one row. Stream their row in fragments.
        let stripe = stripeRowBytes <= stripBudget
            ? UnsafeMutableRawPointer.allocate(byteCount: stripeRowBytes * rows, alignment: 64) : nil
        defer { stripe?.deallocate() }

        for top in stride(from: 0, to: height, by: rows) {
            let rowCount = min(rows, height - top)
            if stripe == nil { try writer.beginRow() }
            for left in stride(from: 0, to: width, by: tileWidth) {
                try Task.checkCancellation()
                let columns = min(tileWidth, width - left)
                let tileRowBytes = columns * 4
                let region = CGRect(x: minX + left, y: minY + height - top - rowCount, width: columns, height: rowCount)
                try render(image, in: region, to: tile, context: context, colorSpace: colorSpace)
                if let stripe {
                    for row in 0..<rowCount {
                        memcpy(stripe + row * stripeRowBytes + left * 4, tile + row * tileRowBytes, tileRowBytes)
                    }
                } else {
                    try writer.writePixels(tile, count: columns)
                }
            }
            if let stripe {
                for row in 0..<rowCount {
                    try writer.beginRow()
                    try writer.writePixels(stripe + row * stripeRowBytes, count: width)
                }
            }
            progress(Double(top + rowCount) / Double(height))
        }
        try writer.finish()
        try Task.checkCancellation()
        try check()
        guard rename(stage.path, url.path) == 0 else { throw fileError() }
    }
}

private enum DiskRasterError: LocalizedError {
    case invalidSize, unsupportedFormat, compressionFailed

    var errorDescription: String? {
        switch self {
        case .invalidSize: "Размер изображения превышает технические пределы выбранного формата."
        case .unsupportedFormat: "Для очень больших изображений доступно сохранение в PNG."
        case .compressionFailed: "Не удалось сохранить большой PNG."
        }
    }
}

private final class StreamedPNG {
    private let file: FileHandle
    private var stream = z_stream()
    private var compressed = [UInt8](repeating: 0, count: 64 * 1024)
    private let filtered = UnsafeMutablePointer<UInt8>.allocate(capacity: 64 * 1024)
    private var previous = SIMD4<UInt8>.zero

    init(file: FileHandle, width: Int, height: Int) throws {
        self.file = file
        // Favor a faster lossless write for large PNGs. The filtered pixels are unchanged.
        let compressionLevel: Int32 = 3
        guard deflateInit_(&stream, compressionLevel, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw DiskRasterError.compressionFailed
        }
        try file.write(contentsOf: Data([137, 80, 78, 71, 13, 10, 26, 10]))
        var header = Data()
        for dimension in [width, height] {
            var value = UInt32(dimension).bigEndian
            withUnsafeBytes(of: &value) { header.append(contentsOf: $0) }
        }
        header.append(contentsOf: [8, 6, 0, 0, 0]) // 8-bit RGBA, deflate, PNG filters, no interlacing.
        try header.withUnsafeBytes { try writeChunk("IHDR", bytes: $0) }
        try Data([0]).withUnsafeBytes { try writeChunk("sRGB", bytes: $0) }
    }

    deinit {
        deflateEnd(&stream)
        filtered.deallocate()
    }

    func beginRow() throws {
        previous = .zero
        var subFilter: UInt8 = 1
        try withUnsafeMutablePointer(to: &subFilter) { try compress($0, count: 1) }
    }

    func writePixels(_ buffer: UnsafeRawPointer, count: Int) throws {
        let input = buffer.assumingMemoryBound(to: UInt8.self)
        let chunkPixels = 16 * 1024
        for start in stride(from: 0, to: count, by: chunkPixels) {
            let length = min(chunkPixels, count - start)
            for index in 0..<length {
                let offset = (start + index) * 4
                let alpha = input[offset + 3]
                var pixel = SIMD4(input[offset], input[offset + 1], input[offset + 2], alpha)
                // PNG stores straight alpha rather than the Core Image premultiplied channels.
                if alpha == 0 {
                    pixel = .zero
                } else if alpha != 255 {
                    let a = Int(alpha)
                    for component in 0..<3 {
                        pixel[component] = UInt8(min(255, (Int(pixel[component]) * 255 + a / 2) / a))
                    }
                }
                let delta = pixel &- previous
                filtered[index * 4] = delta[0]
                filtered[index * 4 + 1] = delta[1]
                filtered[index * 4 + 2] = delta[2]
                filtered[index * 4 + 3] = delta[3]
                previous = pixel
            }
            try compress(filtered, count: length * 4)
        }
    }

    func finish() throws {
        try compress(nil, count: 0, flush: Z_FINISH)
        try writeChunk("IEND", bytes: UnsafeRawBufferPointer(start: nil, count: 0))
        try file.close()
    }

    private func compress(_ input: UnsafeMutablePointer<UInt8>?, count: Int, flush: Int32 = Z_NO_FLUSH) throws {
        stream.next_in = input
        stream.avail_in = uInt(count)
        while true {
            let (status, written) = compressed.withUnsafeMutableBufferPointer { destination in
                stream.next_out = destination.baseAddress
                stream.avail_out = uInt(destination.count)
                let status = deflate(&stream, flush)
                return (status, destination.count - Int(stream.avail_out))
            }
            if written > 0 {
                try compressed.withUnsafeBytes { bytes in
                    try writeChunk("IDAT", bytes: UnsafeRawBufferPointer(rebasing: bytes[..<written]))
                }
            }
            if status == Z_STREAM_END { return }
            guard status == Z_OK else { throw DiskRasterError.compressionFailed }
            if flush == Z_NO_FLUSH && stream.avail_in == 0 { return }
        }
    }

    private func writeChunk(_ type: String, bytes: UnsafeRawBufferPointer) throws {
        let name = Array(type.utf8)
        var length = UInt32(bytes.count).bigEndian
        var header = withUnsafeBytes(of: &length) { Data($0) }
        header.append(contentsOf: name)
        try file.write(contentsOf: header)
        if !bytes.isEmpty { try file.write(contentsOf: Data(bytes)) }

        let nameCRC = name.withUnsafeBufferPointer { crc32(0, $0.baseAddress, uInt($0.count)) }
        let checksum = bytes.isEmpty ? nameCRC : crc32(nameCRC, bytes.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count))
        var bigEndianCRC = UInt32(checksum).bigEndian
        try withUnsafeBytes(of: &bigEndianCRC) { try file.write(contentsOf: Data($0)) }
    }
}
