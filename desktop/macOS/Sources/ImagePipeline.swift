import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum UpscaleModel: String, CaseIterable, Identifiable, Sendable {
    case photo
    case illustration
    case restore
    case photoDetail = "photo-detail"
    case photoRestore = "photo-restore"
    case lanczos

    var id: Self { self }
    static let photoModels: [Self] = [.photo, .photoDetail, .photoRestore]
    static let neuralModels: [Self] = Self.allCases.filter { $0 != .lanczos }
    var filenameSuffix: String { modelName ?? "lanczos" }

    fileprivate var modelName: String? {
        switch self {
        case .photo: "realesrgan-x4plus"
        case .illustration: "realesrgan-x4plus-anime"
        case .restore: "realesrnet-x4plus"
        case .photoDetail: "realesrgan-x4plus-photo-detail"
        case .photoRestore: "realesrgan-x4plus-photo-restore"
        case .lanczos: nil
        }
    }
}

enum UpscaleResult: Hashable, Identifiable, Sendable {
    case ensemble
    case model(UpscaleModel)

    var id: Self { self }
    var filenameSuffix: String {
        switch self {
        case .ensemble: "combined"
        case .model(let model): model.filenameSuffix
        }
    }
}

enum BatchPhase: Equatable, Sendable {
    case model(UpscaleModel)
    case parallel(Int)
    case retrying
    case combining
}

private final class ParallelProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var fractions: [UpscaleModel: Double] = [:]
    private let total: Int

    init(total: Int) { self.total = total }

    func record(_ fraction: Double, for model: UpscaleModel) -> Double {
        lock.lock()
        defer { lock.unlock() }
        fractions[model] = max(fractions[model] ?? 0, fraction)
        return fractions.values.reduce(0, +) / Double(total)
    }
}

enum OutputFormat: String, CaseIterable, Identifiable, Sendable {
    case png
    case jpeg
    case tiff

    var id: Self { self }

    var fileExtension: String {
        self == .jpeg ? "jpg" : rawValue
    }

    var contentType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .tiff: .tiff
        }
    }
}

struct ProcessingSettings: Equatable, Sendable {
    static let outputScales = [2, 3, 4, 6, 8, 16, 32]

    var models: Set<UpscaleModel> = [.photo]
    var outputScale: Int = 2
    var doublePass = false
    var noise: Double = 0
    var sharpness: Double = 0
    var saturation: Double = 0
    var extraDetail = false
    var preserveTexture = false

    var supportsSecondPass: Bool { outputScale >= 4 }
    fileprivate var usesCompactModelResults: Bool { outputScale >= 16 }
    var hasValidScale: Bool {
        Self.outputScales.contains(outputScale) && (!doublePass || supportsSecondPass)
    }

    mutating func selectOutputScale(_ multiplier: Int) {
        guard Self.outputScales.contains(multiplier) else { return }
        outputScale = multiplier
        if !supportsSecondPass { doublePass = false }
    }

    var orderedModels: [UpscaleModel] {
        UpscaleModel.allCases.filter(models.contains)
    }

    fileprivate func matchesInference(_ other: Self) -> Bool {
        let sameModelSize = outputScale == other.outputScale || (usesCompactModelResults && other.usesCompactModelResults)
        return models == other.models && sameModelSize &&
        doublePass == other.doublePass && noise == other.noise && extraDetail == other.extraDetail
    }
}

final class RenderedBatch: Sendable {
    private final class TiledPlanes: Sendable {
        let directory: URL
        let images: [UpscaleResult: DiskRaster]

        init(directory: URL, images: [UpscaleResult: DiskRaster]) {
            self.directory = directory
            self.images = images
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private enum Storage: Sendable {
        case image(CGImage, plane: CIImage?, settings: ProcessingSettings)
        case files(directory: URL, adjustments: ProcessingSettings)
        case tiled(TiledPlanes, settings: ProcessingSettings)
    }

    let results: [UpscaleResult]
    private let storage: Storage
    private let original: CGImage?

    fileprivate init(model: UpscaleModel, image: CGImage, plane: CIImage?, original: CGImage, settings: ProcessingSettings) {
        results = [.model(model)]
        storage = .image(image, plane: plane, settings: settings)
        self.original = original
    }

    fileprivate init(models: [UpscaleModel], settings: ProcessingSettings, original: CGImage) throws {
        precondition(models.count > 1)
        results = [.ensemble] + models.map(UpscaleResult.model)
        // Multiple full-resolution outputs stay on disk; the studio loads only the selected one.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Shurup-Results-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        storage = .files(directory: directory, adjustments: settings)
        self.original = original
    }

    fileprivate convenience init(directory: URL, original: CGImage, planes: [UpscaleResult: DiskRaster], settings: ProcessingSettings) {
        self.init(original: original, planes: TiledPlanes(directory: directory, images: planes), settings: settings)
    }

    private init(original: CGImage, planes: TiledPlanes, settings: ProcessingSettings) {
        results = (settings.models.count > 1 ? [.ensemble] : []) + settings.orderedModels.map(UpscaleResult.model)
        storage = .tiled(planes, settings: settings)
        self.original = original
    }

    fileprivate func reusingTiled(for image: CGImage, settings: ProcessingSettings) -> RenderedBatch? {
        guard original === image, case .tiled(let planes, let previous) = storage,
              previous.matchesInference(settings),
              !settings.models.contains(.lanczos) || !settings.doublePass || settings.outputScale == previous.outputScale
        else { return nil }
        return RenderedBatch(original: image, planes: planes, settings: settings)
    }

    fileprivate func reusableSettings(for image: CGImage, settings: ProcessingSettings) -> ProcessingSettings? {
        guard original === image, case .files(_, let previous) = storage, previous.matchesInference(settings),
              results.allSatisfy({ FileManager.default.isReadableFile(atPath: resultURL(for: $0).path) })
        else { return nil }
        return previous
    }

    fileprivate func reusablePlane(for image: CGImage, settings: ProcessingSettings) -> CIImage? {
        guard original === image, case .image(_, let plane, let previous) = storage,
              previous.matchesInference(settings) else { return nil }
        return plane
    }

    fileprivate func linkModelResults(from previous: RenderedBatch, models: [UpscaleModel]) throws {
        for model in models {
            try Task.checkCancellation()
            let selection = UpscaleResult.model(model)
            let source = previous.resultURL(for: selection)
            let destination = resultURL(for: selection)
            // Results are immutable. Releasing either batch cannot remove the other batch's copy.
            do {
                try FileManager.default.linkItem(at: source, to: destination)
            } catch {
                try FileManager.default.copyItem(at: source, to: destination)
            }
        }
    }

    fileprivate func resultURL(for result: UpscaleResult) -> URL {
        guard case .files(let directory, _) = storage else {
            preconditionFailure("Only multi-model results have private result files")
        }
        return directory.appendingPathComponent(result.filenameSuffix).appendingPathExtension("png")
    }

    func image(for result: UpscaleResult) throws -> CGImage {
        guard results.contains(result) else { throw PipelineError.unreadableImage }
        switch storage {
        case .image(let image, _, _):
            return image
        case .files(_, let adjustments):
            let image = try ImagePipeline.load(resultURL(for: result))
            if case .model = result { return try finishModelResult(image, settings: adjustments) }
            return image
        case .tiled:
            return try previewImage(for: result)
        }
    }

    func previewImage(for result: UpscaleResult) throws -> CGImage {
        guard case .tiled(let planes, let settings) = storage, let source = original else { return try image(for: result) }
        guard let plane = planes.images[result] else { throw PipelineError.unreadableImage }
        return try ImagePipeline.tiledPreview(plane, original: source, settings: settings)
    }

    fileprivate func finishModelResult(_ image: CGImage, settings: ProcessingSettings) throws -> CGImage {
        if settings.usesCompactModelResults, let original {
            let target = ImagePipeline.targetSize(for: original, settings: settings)
            if image.width != target.width || image.height != target.height {
                return try ImagePipeline.finish(
                    ImagePipeline.resize(CIImage(cgImage: image), width: target.width, height: target.height),
                    settings: settings,
                    original: original
                )
            }
        }
        return try ImagePipeline.finish(image, settings: settings, original: original)
    }

    enum ExportContent {
        case image(CGImage)
        case ensemblePNG(RenderedBatch)
        case tiled(DiskRaster, original: CGImage, settings: ProcessingSettings, retaining: RenderedBatch)

        func save(to url: URL, format: OutputFormat, quality: Double,
                  onProgress: @escaping @Sendable (Double) -> Void = { _ in }) throws {
            switch self {
            case .image(let image):
                try ImagePipeline.save(image, to: url, format: format, quality: quality)
            case .ensemblePNG(let batch):
                try withExtendedLifetime(batch) {
                    try ImagePipeline.copyPNG(from: batch.resultURL(for: .ensemble), to: url)
                }
            case .tiled(let plane, let original, let settings, let batch):
                try withExtendedLifetime(batch) {
                    try ImagePipeline.saveTiled(plane, original: original, settings: settings, to: url,
                                                format: format, progress: onProgress)
                }
            }
        }
    }

    func exportContent(
        for result: UpscaleResult,
        format: OutputFormat,
        displayedImage: CGImage? = nil
    ) throws -> ExportContent {
        guard results.contains(result) else { throw PipelineError.unreadableImage }
        if case .tiled(let planes, let settings) = storage {
            guard let plane = planes.images[result], let source = original else { throw PipelineError.unreadableImage }
            return .tiled(plane, original: source, settings: settings, retaining: self)
        }
        if format == .png, result == .ensemble {
            let source = resultURL(for: result)
            guard FileManager.default.isReadableFile(atPath: source.path) else {
                throw PipelineError.unreadableImage
            }
            return .ensemblePNG(self)
        }
        return .image(try displayedImage ?? image(for: result))
    }

    deinit {
        if case .files(let directory, _) = storage {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

enum ImagePipeline {
    // Keep the existing in-memory path for sizes it can render efficiently.
    private static let residentPixels = 80_000_000
    private static let residentDimension = 16_384
    private static let tiledContext = CIContext(options: [.cacheIntermediates: false])

    private struct EncodedModelInput: Sendable {
        let url: URL
        let width: Int
        let height: Int
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let ensembleContext = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: colorSpace])
    private static let textureKernel = CIColorKernel(source: """
        kernel vec4 preserveTexture(__sample result, __sample source) {
            if (source.a <= 0.00001 || result.a <= 0.00001) return result;
            vec3 difference = source.rgb / source.a - result.rgb / result.a;
            vec3 magnitude = abs(difference);
            float disagreement = max(max(magnitude.r, magnitude.g), magnitude.b);
            float strength = (0.12 + 0.25 * clamp(4.0 * disagreement, 0.0, 1.0))
                * smoothstep(0.05, 0.35, source.a);
            return vec4(result.rgb + result.a * strength * difference, result.a);
        }
        """)

    static func load(_ url: URL) throws -> CGImage {
        let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, readOptions) else {
            throw PipelineError.unreadableImage
        }
        return try decode(source, readOptions: readOptions)
    }

    private static func loadModelResult(_ url: URL) throws -> CGImage {
        let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        // Large ImageIO images can decode lazily. A URL source tries to reopen
        // the PNG after the model's workspace has already been removed.
        guard let encoded = try? NSData(contentsOf: url, options: .mappedIfSafe),
              let source = CGImageSourceCreateWithData(encoded as CFData, readOptions) else {
            throw PipelineError.modelFailed
        }
        return try decode(source, readOptions: readOptions, error: .modelFailed)
    }

    static func loadClipboardImage(_ data: Data) throws -> CGImage {
        let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, readOptions),
              let identifier = CGImageSourceGetType(source),
              UTType(identifier as String)?.conforms(to: .image) == true,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw PipelineError.unreadableClipboardImage
        }
        try validateDimensions(width: width, height: height)
        return try decode(source, readOptions: readOptions, error: .unreadableClipboardImage)
    }

    private static func decode(
        _ source: CGImageSource,
        readOptions: CFDictionary,
        error: PipelineError = .unreadableImage
    ) throws -> CGImage {
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, readOptions) else { throw error }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        guard (2...8).contains(orientation) else { return image }

        let oriented = CIImage(cgImage: image).oriented(forExifOrientation: orientation)
        return try render(oriented)
    }

    static func targetSize(
        for image: CGImage,
        settings: ProcessingSettings
    ) -> (width: Int, height: Int) {
        let multiplier = settings.outputScale
        return (image.width * multiplier, image.height * multiplier)
    }

    static func validate(_ image: CGImage, settings: ProcessingSettings) throws {
        guard settings.hasValidScale else { throw PipelineError.invalidScale }

        let target = targetSize(for: image, settings: settings)
        try validateDimensions(width: target.width, height: target.height)
    }

    static func requiresTiledExport(_ image: CGImage, settings: ProcessingSettings) -> Bool {
        let target = targetSize(for: image, settings: settings)
        if !fitsResidentRaster(width: target.width, height: target.height) { return true }
        guard settings.orderedModels.contains(where: { $0 != .lanczos }) else { return false }
        if !fitsResidentRaster(width: image.width * 4, height: image.height * 4) { return true }
        return settings.doublePass && !fitsResidentRaster(width: (target.width + 3) / 4 * 4,
                                                           height: (target.height + 3) / 4 * 4)
    }

    static func exportFormats(for image: CGImage, settings: ProcessingSettings) -> [OutputFormat] {
        requiresTiledExport(image, settings: settings) ? [.png] : OutputFormat.allCases
    }

    static func upscale(
        _ image: CGImage,
        model: UpscaleModel,
        settings: ProcessingSettings,
        progress: @Sendable (Double) -> Void = { _ in }
    ) throws -> CGImage {
        let plane = try makeUpscalePlane(image, model: model, settings: settings, progress: progress)
        let output = try finishSingle(plane, image: image, model: model, settings: settings)
        try Task.checkCancellation()
        progress(1)
        return output
    }

    private static func denoisedInput(_ image: CGImage, noise: Double) -> CIImage {
        let input = CIImage(cgImage: image)
        let noise = Float(normalized(noise))
        guard noise > 0 else { return input }
        let denoise = CIFilter.noiseReduction()
        denoise.inputImage = input.clampedToExtent()
        denoise.noiseLevel = 0.005 + noise * 0.095
        denoise.sharpness = 0.4
        return denoise.outputImage?.cropped(to: input.extent) ?? input
    }

    private static func makeUpscalePlane(
        _ image: CGImage,
        model: UpscaleModel,
        settings: ProcessingSettings,
        sharedInput: EncodedModelInput? = nil,
        tile: Int? = nil,
        progress: @Sendable (Double) -> Void
    ) throws -> CIImage {
        try validate(image, settings: settings)
        try Task.checkCancellation()
        progress(0)

        let target = targetSize(for: image, settings: settings)
        let intermediate: CIImage
        if let modelName = model.modelName {
            let resources = try modelResources(for: modelName)
            let workspace = try makeModelWorkspace()
            defer { try? FileManager.default.removeItem(at: workspace) }

            progress(0.07)
            let modelSource = try sharedInput ?? encodeModelInput(
                modelInput(denoisedInput(image, noise: settings.noise), width: image.width, height: image.height),
                in: workspace
            )
            let first = try runModel(
                modelSource,
                modelName: modelName,
                resources: resources,
                workspace: workspace,
                tile: tile,
                extraDetail: settings.extraDetail,
                progress: { fraction in
                    progress(0.08 + fraction * (settings.doublePass ? 0.42 : 0.81))
                }
            )

            // Each inference result owns its encoded bytes independently of the temporary file.
            if settings.doublePass {
                try Task.checkCancellation()
                // At 16× and 32× feed the genuine first pass into the second.
                // A 32× export scales the 16× result once after inference.
                let secondInput = try modelInput(
                    CIImage(cgImage: first),
                    width: settings.usesCompactModelResults ? first.width : (target.width + 3) / 4,
                    height: settings.usesCompactModelResults ? first.height : (target.height + 3) / 4
                )
                progress(0.51)
                let second = try runModel(
                    encodeModelInput(secondInput, in: workspace),
                    modelName: modelName,
                    resources: resources,
                    workspace: workspace,
                    tile: tile,
                    extraDetail: false,
                    progress: { fraction in progress(0.52 + fraction * 0.37) }
                )
                intermediate = CIImage(cgImage: second)
            } else {
                intermediate = CIImage(cgImage: first)
            }
        } else if settings.doublePass {
            let first = try render(resize(
                denoisedInput(image, noise: settings.noise),
                width: target.width / 2,
                height: target.height / 2
            ))
            progress(0.48)
            intermediate = CIImage(cgImage: first)
        } else {
            intermediate = denoisedInput(image, noise: settings.noise)
        }

        try Task.checkCancellation()
        progress(0.91)
        return intermediate
    }

    private static func finishSingle(_ plane: CIImage, image: CGImage, model: UpscaleModel, settings: ProcessingSettings) throws -> CGImage {
        let target = targetSize(for: image, settings: settings)
        return try finish(resize(plane, width: target.width, height: target.height),
                          settings: settings, original: model == .lanczos ? nil : image)
    }

    fileprivate static func finish(_ image: CGImage, settings: ProcessingSettings, original: CGImage?) throws -> CGImage {
        guard normalized(settings.sharpness) > 0 || signedNormalized(settings.saturation) != 0 ||
              (settings.preserveTexture && original != nil) else { return image }
        return try finish(CIImage(cgImage: image), settings: settings, original: original)
    }

    fileprivate static func finish(_ image: CIImage, settings: ProcessingSettings, original: CGImage?) throws -> CGImage {
        try render(finishingFilters(for: image, settings: settings, original: original))
    }

    private static func finishingFilters(for image: CIImage, settings: ProcessingSettings, original: CGImage?) throws -> CIImage {
        var result = image
        if settings.preserveTexture, let original {
            let reference = resize(CIImage(cgImage: original), width: Int(image.extent.width), height: Int(image.extent.height))
            guard let textured = textureKernel?.apply(extent: image.extent, arguments: [image, reference]) else {
                throw PipelineError.renderingFailed
            }
            result = textured
        }
        let sharpness = Float(normalized(settings.sharpness))
        if sharpness > 0 {
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = result.clampedToExtent()
            sharpen.sharpness = sharpness * 1.5
            sharpen.radius = 1.4
            result = sharpen.outputImage?.cropped(to: result.extent) ?? result
        }

        let saturation = signedNormalized(settings.saturation)
        if saturation != 0 {
            let color = CIFilter.colorControls()
            color.inputImage = result
            color.saturation = Float(1 + saturation)
            result = color.outputImage ?? result
        }

        return result
    }

    private static func parallelModelLimit(modelCount: Int, source: EncodedModelInput, target: (width: Int, height: Int)) -> Int {
        let host = ProcessInfo.processInfo
        let memoryGiB = host.physicalMemory / 1_073_741_824
        guard modelCount > 1, host.activeProcessorCount >= 6,
              memoryGiB >= 12,
              source.width <= 512, source.height <= 512,
              target.width * target.height <= 4_000_000 else { return 1 }
        let hardwareLimit = memoryGiB >= 24 ? 4 : memoryGiB >= 16 ? 3 : 2

        // The two larger models used less than 1 GiB each with 128 px tiles on
        // a 24 GiB Mac. Reserve 1.25 GB per process and additional AppKit/CI headroom.
        // Count at most half of inactive pages, since some are not reclaimable quickly.
        // The kernel's pressure level is returned as a DISPATCH_MEMORYPRESSURE_* mask.
        var pressure: UInt32 = 0
        var pressureSize = MemoryLayout.size(ofValue: pressure)
        let knowsPressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &pressureSize, nil, 0) == 0
        if knowsPressure && pressure == UInt32(DispatchSource.MemoryPressureEvent.critical.rawValue) { return 1 }
        let normalPressure = knowsPressure && pressure == UInt32(DispatchSource.MemoryPressureEvent.normal.rawValue)
        var statistics = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: statistics) / MemoryLayout<integer_t>.size)
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 1 }
        let pageSize = UInt64(vm_kernel_page_size)
        let reclaimable = min(
            UInt64(statistics.inactive_count) * pageSize / (normalPressure ? 2 : 4),
            UInt64(normalPressure ? 3 : 1) * 1_073_741_824
        )
        let available = UInt64(statistics.free_count) * pageSize + reclaimable
        guard available > 384_000_000 else { return 1 }
        let memoryLimit = Int((available - 384_000_000) / 1_250_000_000)
        return max(1, min(modelCount, hardwareLimit, memoryLimit))
    }

    static func renderBatch(
        _ image: CGImage,
        settings: ProcessingSettings,
        reusing previousBatch: RenderedBatch? = nil,
        progress: @escaping @Sendable (BatchPhase, Double) -> Void = { _, _ in }
    ) async throws -> RenderedBatch {
        let models = settings.orderedModels
        guard !models.isEmpty, !settings.models.contains(.lanczos) || models.count == 1 else {
            throw PipelineError.invalidModels
        }
        if requiresTiledExport(image, settings: settings) {
            try validate(image, settings: settings)
            try Task.checkCancellation()
            if let reused = previousBatch?.reusingTiled(for: image, settings: settings) {
                progress(.combining, 1)
                return reused
            }
            let cachedPlane = previousBatch?.reusablePlane(for: image, settings: settings)
            return try renderTiledBatch(image, models: models, settings: settings, cachedPlane: cachedPlane, progress: progress)
        }
        if models.count == 1, let model = models.first {
            try validate(image, settings: settings)
            try Task.checkCancellation()
            let cached = previousBatch?.reusablePlane(for: image, settings: settings)
            let plane = try cached ?? makeUpscalePlane(image, model: model, settings: settings) { progress(.model(model), $0) }
            if cached != nil { progress(.combining, 0.92) }
            let output = try finishSingle(plane, image: image, model: model, settings: settings)
            try Task.checkCancellation()
            progress(cached != nil ? .combining : .model(model), 1)
            return RenderedBatch(model: model, image: output, plane: model == .lanczos ? nil : plane,
                                 original: image, settings: settings)
        }
        try validate(image, settings: settings)
        try Task.checkCancellation()
        let batch: RenderedBatch
        if let previousBatch, let previousSettings = previousBatch.reusableSettings(for: image, settings: settings) {
            if previousSettings == settings {
                progress(.combining, 1)
                return previousBatch
            }
            batch = try RenderedBatch(models: models, settings: settings, original: image)
            try batch.linkModelResults(from: previousBatch, models: models)
        } else {
            batch = try RenderedBatch(models: models, settings: settings, original: image)
            try await renderModels(image, models: models, into: batch, settings: settings, progress: progress)
        }
        try Task.checkCancellation()
        progress(.combining, 0.92)
        try combineModels(from: batch, settings: settings)
        progress(.combining, 1)
        return batch
    }

    private static func renderModels(
        _ image: CGImage,
        models: [UpscaleModel],
        into batch: RenderedBatch,
        settings: ProcessingSettings,
        progress: @escaping @Sendable (BatchPhase, Double) -> Void
    ) async throws {
        let inputWorkspace = try makeModelWorkspace()
        defer { try? FileManager.default.removeItem(at: inputWorkspace) }
        let sharedInput = try autoreleasepool {
            let normalized = try modelInput(denoisedInput(image, noise: settings.noise), width: image.width, height: image.height)
            // Each model reads these same bytes. Per-model second passes keep private files.
            return try encodeModelInput(normalized, in: inputWorkspace)
        }
        let inferenceFraction = 0.92
        let target = targetSize(for: image, settings: settings)
        let renderSingle: @Sendable (UpscaleModel, Int?, @Sendable (Double) -> Void) throws -> Void = { model, tile, update in
            try autoreleasepool {
                let plane = try makeUpscalePlane(
                    image, model: model, settings: settings, sharedInput: sharedInput, tile: tile,
                    progress: { update($0 * 0.96) }
                )
                let result = settings.usesCompactModelResults ? plane : resize(plane, width: target.width, height: target.height)
                let processed = try render(result)
                try Task.checkCancellation()
                try save(processed, to: batch.resultURL(for: .model(model)), format: .png)
            }
            update(1)
        }
        var parallelCompleted = false
        let tracker = ParallelProgress(total: models.count)
        // Both large exports reuse the same model planes. Use their shared working
        // dimensions to choose the inference strategy, before the final resize.
        let modelScale = settings.doublePass ? 16 : 4
        let inferenceSize = settings.usesCompactModelResults
            ? (width: sharedInput.width * modelScale, height: sharedInput.height * modelScale)
            : target
        let workers = settings.extraDetail ? 1 : parallelModelLimit(modelCount: models.count, source: sharedInput, target: inferenceSize)
        if workers > 1 {
            let phase = BatchPhase.parallel(workers)
            progress(phase, 0)
            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for (index, model) in models.enumerated() {
                        if index >= workers { _ = try await group.next() }
                        try Task.checkCancellation()
                        group.addTask {
                            try renderSingle(model, 128) { fraction in
                                progress(phase, tracker.record(fraction, for: model) * inferenceFraction)
                            }
                        }
                    }
                    try await group.waitForAll()
                }
                parallelCompleted = true
            } catch PipelineError.modelFailed {
                // The group has exited and its helper processes are reaped before retrying.
                try Task.checkCancellation()
                progress(.retrying, tracker.record(0, for: models[0]) * inferenceFraction)
            }
        }
        if !parallelCompleted {
            for model in models {
                try Task.checkCancellation()
                if FileManager.default.fileExists(atPath: batch.resultURL(for: .model(model)).path) { continue }
                try renderSingle(model, nil) { fraction in
                    progress(.model(model), tracker.record(fraction, for: model) * inferenceFraction)
                }
            }
        }
    }

    private static func combineModels(from batch: RenderedBatch, settings: ProcessingSettings) throws {
        try autoreleasepool {
            // Pixel-wise interpolation uses premultiplied sRGB, so fully transparent pixels add no color.
            // Sharpening and saturation are applied after the models have been combined.
            let images = try settings.orderedModels.map { model -> CIImage in
                guard let image = CIImage(contentsOf: batch.resultURL(for: .model(model))) else {
                    throw PipelineError.renderingFailed
                }
                return image
            }
            let blended = try images.dropFirst().enumerated().reduce(images[0]) { running, element in
                try dissolve(from: running, to: element.element, amount: 1 / Float(element.offset + 2))
            }
            let combined = try render(blended, with: ensembleContext)
            let finished = try batch.finishModelResult(combined, settings: settings)
            try save(finished, to: batch.resultURL(for: .ensemble), format: .png)
        }
    }

    private struct TiledInput {
        let image: CIImage
        var backing: DiskRaster?

        func resized(width: Int, height: Int) -> TiledInput {
            TiledInput(image: ImagePipeline.resize(image, width: width, height: height), backing: backing)
        }
    }

    private static func renderTiledBatch(
        _ original: CGImage,
        models: [UpscaleModel],
        settings: ProcessingSettings,
        cachedPlane: CIImage?,
        progress: @escaping @Sendable (BatchPhase, Double) -> Void
    ) throws -> RenderedBatch {
        try Task.checkCancellation()
        let workspace = try makeModelWorkspace()
        let target = targetSize(for: original, settings: settings)
        var planes: [UpscaleResult: DiskRaster] = [:]
        do {
            let input = TiledInput(image: denoisedInput(original, noise: settings.noise))
            for (index, model) in models.enumerated() {
                let update: @Sendable (Double) -> Void = { fraction in
                    progress(.model(model), 0.90 * (Double(index) + fraction) / Double(models.count))
                }
                let plane = try autoreleasepool {
                    if let cachedPlane {
                        return try tiledPlane(cachedPlane, workspace: workspace, context: tiledContext) {
                            progress(.combining, 0.90 * $0)
                        }
                    }
                    return try renderTiledModel(input, model: model, target: target, settings: settings,
                                                workspace: workspace, progress: update)
                }
                planes[.model(model)] = plane
            }
            if models.count > 1 {
                progress(.combining, 0.90)
                let sources = models.compactMap { planes[.model($0)] }
                let images = sources.map(\.image)
                let blend = try images.dropFirst().enumerated().reduce(images[0]) { image, entry in
                    try dissolve(from: image, to: entry.element, amount: 1 / Float(entry.offset + 2))
                }
                planes[.ensemble] = try tiledPlane(blend, workspace: workspace, context: ensembleContext) {
                    progress(.combining, 0.90 + 0.10 * $0)
                }
                for source in sources { try source.checkReadError() }
            }
            try Task.checkCancellation()
            progress(.combining, 1)
            return RenderedBatch(directory: workspace, original: original, planes: planes, settings: settings)
        } catch {
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }
    }

    private static func renderTiledModel(
        _ input: TiledInput,
        model: UpscaleModel,
        target: (width: Int, height: Int),
        settings: ProcessingSettings,
        workspace: URL,
        progress: @Sendable (Double) -> Void
    ) throws -> DiskRaster {
        let result: TiledInput
        if let modelName = model.modelName {
            let resources = try modelResources(for: modelName)
            let first = try inferTiles(input, modelName: modelName, resources: resources, workspace: workspace,
                                       extraDetail: settings.extraDetail) { fraction in
                progress(fraction * (settings.doublePass ? 0.44 : 0.84))
            }
            if settings.doublePass {
                let second = settings.usesCompactModelResults ? first : first.resized(
                    width: (target.width + 3) / 4, height: (target.height + 3) / 4
                )
                result = try inferTiles(second, modelName: modelName, resources: resources, workspace: workspace,
                                        extraDetail: false) { progress(0.44 + 0.40 * $0) }
            } else {
                result = first
            }
        } else if settings.doublePass {
            let first = try tiledPlane(input.resized(width: target.width / 2, height: target.height / 2).image,
                                       workspace: workspace, context: tiledContext) { progress(0.84 * $0) }
            result = TiledInput(image: first.image, backing: first)
        } else {
            result = input
        }

        let compact = settings.usesCompactModelResults || model == .lanczos
        let plane: DiskRaster
        if let backing = result.backing, compact || (backing.width == target.width && backing.height == target.height) {
            plane = backing
        } else {
            let image = compact ? result.image : result.resized(width: target.width, height: target.height).image
            plane = try tiledPlane(image, workspace: workspace, context: tiledContext) { progress(0.84 + 0.16 * $0) }
            try result.backing?.checkReadError()
        }
        progress(1)
        return plane
    }

    private static func inferTiles(
        _ input: TiledInput,
        modelName: String,
        resources: URL,
        workspace: URL,
        extraDetail: Bool,
        progress: @Sendable (Double) -> Void
    ) throws -> TiledInput {
        let width = Int(input.image.extent.width)
        let height = Int(input.image.extent.height)
        let runWorkspace = try makeModelWorkspace()
        defer { try? FileManager.default.removeItem(at: runWorkspace) }
        if fitsResidentRaster(width: width * 4, height: height * 4) {
            let encoded = try encodeModelInput(render(input.image), in: runWorkspace)
            try input.backing?.checkReadError()
            let result = try runModel(encoded, modelName: modelName, resources: resources, workspace: runWorkspace,
                                      tile: nil, extraDetail: extraDetail, progress: progress)
            return TiledInput(image: CIImage(cgImage: result))
        }

        let raster = try createDiskRaster(width: width * 4, height: height * 4, workspace: workspace)
        // Preserve the helper's native tile grid and its context on every edge.
        // Fully aligned halo tiles are computed only for groups that have neighbours.
        #if arch(arm64)
        let nativeTile = extraDetail ? 128 : 200
        #else
        let nativeTile = extraDetail ? 128 : 100
        #endif
        let group = nativeTile * 6
        let columns = (width + group - 1) / group
        let rows = (height + group - 1) / group
        let count = Double(columns * rows)
        let groupCount = columns * rows
        for batchStart in stride(from: 0, to: groupCount, by: 2) {
            try Task.checkCancellation()
            let batchWorkspace = runWorkspace.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: batchWorkspace, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: batchWorkspace) }
            var inputs: [EncodedModelInput] = []
            var placements: [(roi: CGRect, region: CGRect)] = []
            for index in batchStart..<min(batchStart + 2, groupCount) {
                let row = index / columns
                let column = index % columns
                let encoded: EncodedModelInput = try autoreleasepool {
                    let x = column * group
                    let top = row * group
                    let endX = min(x + group, width)
                    let bottom = min(top + group, height)
                    let leftPadded = max(0, x - nativeTile)
                    let topPadded = max(0, top - nativeTile)
                    let rightPadded = min(endX + nativeTile, width)
                    let bottomPadded = min(bottom + nativeTile, height)
                    let roi = CGRect(x: leftPadded, y: height - bottomPadded,
                                     width: rightPadded - leftPadded, height: bottomPadded - topPadded)
                    let region = CGRect(x: x * 4, y: (height - bottom) * 4,
                                        width: (endX - x) * 4, height: (bottom - top) * 4)
                    let cropped = try render(input.image.cropped(to: roi), with: tiledContext)
                    try input.backing?.checkReadError()
                    let inputDirectory = batchWorkspace.appendingPathComponent("group-\(index)", isDirectory: true)
                    try FileManager.default.createDirectory(at: inputDirectory, withIntermediateDirectories: false)
                    placements.append((roi, region))
                    return try encodeModelInput(cropped, in: inputDirectory)
                }
                inputs.append(encoded)
            }
            let batchCount = inputs.count
            let outputs = try runModelBatch(inputs, modelName: modelName, resources: resources,
                                            workspace: batchWorkspace, tile: nativeTile, extraDetail: extraDetail) {
                progress((Double(batchStart) + Double(batchCount) * 0.95 * $0) / count)
            }
            for (index, output) in outputs.enumerated() {
                try Task.checkCancellation()
                try autoreleasepool {
                    let result = try load(output)
                    let (roi, region) = placements[index]
                    let positioned = CIImage(cgImage: result).transformed(by: .init(translationX: roi.minX * 4, y: roi.minY * 4))
                    try raster.write(positioned, in: region, context: tiledContext, colorSpace: colorSpace)
                }
                progress(Double(batchStart + index + 1) / count)
            }
        }
        return TiledInput(image: raster.image, backing: raster)
    }

    private static func createDiskRaster(width: Int, height: Int, workspace: URL) throws -> DiskRaster {
        try validateDimensions(width: width, height: height)
        let needed = Int64(width) * Int64(height) * 4
        let values = try workspace.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let capacity = values.volumeAvailableCapacityForImportantUsage, capacity < needed {
            throw PipelineError.insufficientDiskSpace
        }
        return try DiskRaster(width: width, height: height, url: workspace.appendingPathComponent(UUID().uuidString))
    }

    private static func tiledPlane(
        _ image: CIImage, workspace: URL, context: CIContext, progress: (Double) -> Void
    ) throws -> DiskRaster {
        let raster = try createDiskRaster(width: Int(image.extent.width), height: Int(image.extent.height), workspace: workspace)
        let tile = 1024
        let columns = (raster.width + tile - 1) / tile
        let rows = (raster.height + tile - 1) / tile
        for y in stride(from: 0, to: raster.height, by: tile) {
            for x in stride(from: 0, to: raster.width, by: tile) {
                try Task.checkCancellation()
                let region = CGRect(x: x, y: y, width: min(tile, raster.width - x), height: min(tile, raster.height - y))
                try autoreleasepool { try raster.write(image, in: region, context: context, colorSpace: colorSpace) }
            }
            progress(Double(min(y / tile + 1, rows) * columns) / Double(rows * columns))
        }
        return raster
    }

    private static func tiledGraph(_ raster: DiskRaster, original: CGImage, settings: ProcessingSettings) throws -> CIImage {
        let target = targetSize(for: original, settings: settings)
        let base = resize(raster.image, width: target.width, height: target.height)
        return try finishingFilters(for: base, settings: settings, original: settings.models.contains(.lanczos) ? nil : original)
    }

    fileprivate static func tiledPreview(_ raster: DiskRaster, original: CGImage, settings: ProcessingSettings) throws -> CGImage {
        let graph = try tiledGraph(raster, original: original, settings: settings)
        let factor = min(1, 1800 / max(graph.extent.width, graph.extent.height))
        let preview = try render(resize(graph, width: max(1, Int(graph.extent.width * factor)),
                                        height: max(1, Int(graph.extent.height * factor))), with: tiledContext)
        try raster.checkReadError()
        return preview
    }

    fileprivate static func saveTiled(
        _ raster: DiskRaster, original: CGImage, settings: ProcessingSettings, to url: URL, format: OutputFormat,
        progress: @escaping @Sendable (Double) -> Void
    ) throws {
        guard exportFormats(for: original, settings: settings).contains(format) else { throw PipelineError.tiledFormat }
        let graph = try tiledGraph(raster, original: original, settings: settings)
        try DiskRaster.save(graph, to: url, format: format, context: tiledContext, colorSpace: colorSpace, progress: progress) {
            try raster.checkReadError()
        }
    }

    private static func dissolve(from image: CIImage, to target: CIImage, amount: Float) throws -> CIImage {
        let filter = CIFilter.dissolveTransition()
        filter.inputImage = image
        filter.targetImage = target
        filter.time = amount
        guard let result = filter.outputImage else { throw PipelineError.renderingFailed }
        return result
    }

    static func save(
        _ image: CGImage,
        to url: URL,
        format: OutputFormat,
        quality: Double = 0.9
    ) throws {
        try writeAtomically(to: url) { staged in
            try encode(image, to: staged, format: format, quality: quality)
        }
    }

    fileprivate static func copyPNG(from source: URL, to url: URL) throws {
        try writeAtomically(to: url) { staged in
            try FileManager.default.copyItem(at: source, to: staged)
        }
    }

    private static func writeAtomically(to url: URL, write: (URL) throws -> Void) throws {
        try Task.checkCancellation()
        let stagingFile = url.deletingLastPathComponent()
            .appendingPathComponent(".shurup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: stagingFile) }

        try write(stagingFile)
        try Task.checkCancellation()
        guard rename(stagingFile.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func validateDimensions(width: Int, height: Int) throws {
        guard width > 0, height > 0, width <= Int(Int32.max), height <= Int(Int32.max),
              width <= Int.max / 4 / height else {
            throw PipelineError.imageTooLarge
        }
    }

    private static func fitsResidentRaster(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= residentDimension && height <= residentDimension && width * height <= residentPixels
    }

    private static func normalized(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 100) / 100 : 0
    }

    private static func signedNormalized(_ value: Double) -> Double {
        value.isFinite ? min(max(value, -100), 100) / 100 : 0
    }

    private static func modelInput(_ image: CIImage, width: Int, height: Int) throws -> CGImage {
        // The networks operate at 4×. Limit their working images while allowing
        // an exact export size after the final Lanczos adjustment.
        let maximumInputEdge = Double(residentDimension) / 4
        let maximumInputArea = Double(residentPixels) / 16
        let fitted = min(
            1,
            maximumInputEdge / Double(max(width, height)),
            sqrt(maximumInputArea / (Double(width) * Double(height)))
        )
        let fittedWidth = max(1, Int(Double(width) * fitted))
        let fittedHeight = max(1, Int(Double(height) * fitted))
        return try render(resize(image, width: fittedWidth, height: fittedHeight))
    }

    fileprivate static func resize(_ image: CIImage, width: Int, height: Int) -> CIImage {
        let extent = image.extent
        guard extent.width != CGFloat(width) || extent.height != CGFloat(height) else {
            return image
        }
        let horizontal = CGFloat(width) / extent.width
        let vertical = CGFloat(height) / extent.height

        let filter = CIFilter.lanczosScaleTransform()
        filter.inputImage = image
        filter.scale = Float(vertical)
        filter.aspectRatio = Float(horizontal / vertical)
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        return (filter.outputImage ?? image.transformed(by: .init(scaleX: horizontal, y: vertical)))
            .cropped(to: target)
    }

    private static func render(_ image: CIImage, with renderer: CIContext = context) throws -> CGImage {
        guard let result = renderer.createCGImage(
            image,
            from: image.extent.integral,
            format: .RGBA8,
            colorSpace: colorSpace
        ) else { throw PipelineError.renderingFailed }
        return result
    }

    private static func encode(
        _ image: CGImage,
        to url: URL,
        format: OutputFormat,
        quality: Double = 1
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, format.contentType.identifier as CFString, 1, nil
        ) else { throw PipelineError.exportFailed }

        var options: [CFString: Any] = [:]
        var output = image
        switch format {
        case .jpeg:
            let input = CIImage(cgImage: image)
            let white = CIImage(color: .white).cropped(to: input.extent)
            output = try render(input.composited(over: white))
            options[kCGImageDestinationLossyCompressionQuality] = quality.isFinite
                ? min(max(quality, 0), 1) : 0.9
        case .tiff:
            options[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5]
        case .png:
            break
        }

        CGImageDestinationAddImage(destination, output, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PipelineError.exportFailed }
    }

    private static var modelExecutable: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/realesrgan-ncnn-vulkan")
    }

    private static func modelResources(for modelName: String) throws -> URL {
        let resources = ModelStore.engineResources
        let files = FileManager.default
        let model = resources.appendingPathComponent("models/\(modelName)")
        guard files.isExecutableFile(
            atPath: modelExecutable.path
        ), files.isReadableFile(atPath: model.appendingPathExtension("bin").path),
           files.isReadableFile(atPath: model.appendingPathExtension("param").path) else {
            throw PipelineError.missingModel
        }
        return resources
    }

    private static func makeModelWorkspace() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Shurup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    private static func encodeModelInput(_ image: CGImage, in workspace: URL) throws -> EncodedModelInput {
        try Task.checkCancellation()
        let file = workspace.appendingPathComponent("input.png")
        try encode(image, to: file, format: .png)
        return EncodedModelInput(url: file, width: image.width, height: image.height)
    }

    private enum ModelProcessFailure: Error {
        case resources
        case invalid
    }

    private static func modelArguments(
        input: URL, output: URL, modelName: String, tile: Int?, extraDetail: Bool
    ) -> [String] {
        var arguments = [
            "-i", input.path, "-o", output.path, "-n", modelName,
            "-m", "models", "-s", "4", "-j", "1:1:1", "-f", "png",
        ]
        if extraDetail {
            arguments += ["-t", "128", "-x"]
        } else if let tile {
            arguments += ["-t", String(tile)]
        }
        return arguments
    }

    private static func checkModelOutput(_ output: URL, for input: EncodedModelInput) throws {
        guard let source = CGImageSourceCreateWithURL(output as CFURL, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width == input.width * 4, height == input.height * 4 else {
            throw PipelineError.modelFailed
        }
    }

    private static func runModelBatch(
        _ inputs: [EncodedModelInput],
        modelName: String,
        resources: URL,
        workspace: URL,
        tile: Int,
        extraDetail: Bool,
        progress: @Sendable (Double) -> Void
    ) throws -> [URL] {
        precondition(!inputs.isEmpty && inputs.count <= 2)
        let files = FileManager.default
        let sourceDirectory = workspace.appendingPathComponent("input", isDirectory: true)
        let destinationDirectory = workspace.appendingPathComponent("output", isDirectory: true)
        try files.createDirectory(at: sourceDirectory, withIntermediateDirectories: false)
        try files.createDirectory(at: destinationDirectory, withIntermediateDirectories: false)
        var staged: [URL] = []
        var outputs: [URL] = []
        for (index, input) in inputs.enumerated() {
            try Task.checkCancellation()
            let name = String(format: "%06d.png", index)
            let source = sourceDirectory.appendingPathComponent(name)
            do {
                try files.linkItem(at: input.url, to: source)
            } catch {
                try files.copyItem(at: input.url, to: source)
            }
            staged.append(source)
            outputs.append(destinationDirectory.appendingPathComponent(name))
        }
        let expected = Dictionary(uniqueKeysWithValues: zip(staged, outputs).enumerated().map {
            (index, pair) in ("\(pair.0.path) -> \(pair.1.path) done", index)
        })
        var completed = Set<Int>()
        let count = Double(inputs.count)
        do {
            let arguments = modelArguments(input: sourceDirectory, output: destinationDirectory,
                                           modelName: modelName, tile: tile, extraDetail: extraDetail) + ["-v"]
            try runModelProcess(arguments, resources: resources) { line in
                if let index = expected[line] {
                    completed.insert(index)
                    progress(Double(completed.count) / count)
                } else if line.hasSuffix("%"), let percentage = Double(line.dropLast()), percentage.isFinite {
                    progress(min(1, (Double(completed.count) + max(0, percentage) / 100) / count))
                }
            }
        } catch ModelProcessFailure.resources {
            // Folder mode can keep two output buffers alive. Retry with one model worker and the same tile grid.
            for (index, input) in inputs.enumerated() {
                try Task.checkCancellation()
                let retry = workspace.appendingPathComponent("retry-\(index)", isDirectory: true)
                try files.createDirectory(at: retry, withIntermediateDirectories: false)
                _ = try runModel(input, modelName: modelName, resources: resources, workspace: retry,
                                 tile: tile, extraDetail: extraDetail) {
                    progress((Double(index) + $0) / count)
                }
                outputs[index] = retry.appendingPathComponent("output.png")
            }
        } catch ModelProcessFailure.invalid {
            throw PipelineError.modelFailed
        }
        for (input, output) in zip(inputs, outputs) {
            try Task.checkCancellation()
            try checkModelOutput(output, for: input)
        }
        progress(1)
        return outputs
    }

    private static func runModel(
        _ input: EncodedModelInput,
        modelName: String,
        resources: URL,
        workspace: URL,
        tile: Int?,
        extraDetail: Bool,
        progress: @Sendable (Double) -> Void
    ) throws -> CGImage {
        let output = workspace.appendingPathComponent("output.png")
        try? FileManager.default.removeItem(at: output)
        try Task.checkCancellation()

        let arguments = modelArguments(input: input.url, output: output, modelName: modelName,
                                       tile: tile, extraDetail: extraDetail)
        do {
            try runModelProcess(arguments, resources: resources) { line in
                if line.hasSuffix("%"), let percentage = Double(line.dropLast()), percentage.isFinite {
                    progress(min(max(percentage / 100, 0), 1))
                }
            }
        } catch is ModelProcessFailure {
            throw PipelineError.modelFailed
        }
        try checkModelOutput(output, for: input)
        let result = try loadModelResult(output)
        progress(1)
        return result
    }

    private static func runModelProcess(
        _ arguments: [String], resources: URL, reportLine: (String) -> Void
    ) throws {
        let process = Process()
        process.executableURL = modelExecutable
        process.currentDirectoryURL = resources
        process.arguments = arguments
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw PipelineError.modelFailed
        }
        try? pipe.fileHandleForWriting.close()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            try? reader.close()
        }

        var message = Data()
        var modelReportedError = false
        var resourceFailure = false
        func processLine() {
            let line = String(decoding: message, as: UTF8.self)
            let lower = line.lowercased()
            resourceFailure = resourceFailure || lower.contains("out of memory")
                || lower.contains("out_of_device_memory") || lower.contains("out_of_host_memory")
                || lower.contains("vkallocatememory") || lower.contains("allocation failed")
                || lower.contains("failed to allocate") || lower.contains("std::bad_alloc")
            modelReportedError = modelReportedError || lower.contains("invalid gpu device")
                || lower.contains(" failed") || resourceFailure
            reportLine(line)
            message.removeAll(keepingCapacity: true)
        }
        let fileDescriptor = reader.fileDescriptor
        var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
        var bytes = [UInt8](repeating: 0, count: 4096)

        while true {
            try Task.checkCancellation()
            let result = poll(&descriptor, 1, 75)
            if result < 0 {
                if errno == EINTR { continue }
                throw PipelineError.modelFailed
            }
            guard result > 0 else {
                if !process.isRunning { break }
                continue
            }

            let count = read(fileDescriptor, &bytes, bytes.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw PipelineError.modelFailed
            }
            if count == 0 { break }

            for byte in bytes.prefix(count) {
                if byte == 10 {
                    processLine()
                } else if message.count < 16_384 {
                    message.append(byte)
                }
            }
        }

        process.waitUntilExit()
        try Task.checkCancellation()
        if !message.isEmpty { processLine() }
        guard process.terminationStatus == 0, !modelReportedError else {
            if resourceFailure || process.terminationReason == .uncaughtSignal {
                throw ModelProcessFailure.resources
            }
            throw ModelProcessFailure.invalid
        }
    }
}

private enum PipelineError: LocalizedError {
    case unreadableImage
    case unreadableClipboardImage
    case invalidScale
    case invalidModels
    case imageTooLarge
    case insufficientDiskSpace
    case tiledFormat
    case renderingFailed
    case exportFailed
    case missingModel
    case modelFailed

    var errorDescription: String? {
        switch self {
        case .unreadableImage:
            "Не удалось открыть изображение. Выберите файл с фотографией или иллюстрацией."
        case .unreadableClipboardImage:
            "Изображение в буфере не удалось прочитать. Скопируйте фото ещё раз или откройте его как файл."
        case .invalidScale:
            "Выберите доступный итоговый масштаб."
        case .invalidModels:
            "Выберите хотя бы одну модель ИИ или запустите Lanczos отдельно."
        case .imageTooLarge:
            "Пиксельные размеры результата выходят за пределы формата PNG."
        case .insufficientDiskSpace:
            "Не хватает места для временных плиток. Освободите место на диске."
        case .tiledFormat:
            "Для этого размера выберите экспорт PNG."
        case .renderingFailed:
            "Не удалось обработать изображение. Попробуйте меньший масштаб."
        case .exportFailed:
            "Не удалось записать изображение. Выберите другую папку или формат."
        case .missingModel:
            "Файлы Real‑ESRGAN не найдены. Переустановите приложение целиком."
        case .modelFailed:
            "Real‑ESRGAN не завершил обработку. Попробуйте меньший масштаб или модель Lanczos."
        }
    }
}
