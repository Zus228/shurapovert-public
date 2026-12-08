import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum PreviewMode: String, CaseIterable {
    case compare = "Сравнение"
    case original = "Оригинал"
    case result = "Результат"
}

extension UpscaleModel {
    var title: String {
        switch self {
        case .photo: return "Фотографии · AI"
        case .photoDetail: return "Детали фото · AI"
        case .photoRestore: return "Реставрация фото · AI"
        case .illustration: return "Иллюстрации · AI"
        case .restore: return "Мягкое восстановление · AI"
        case .lanczos: return "Lanczos"
        }
    }

    var detail: String {
        switch self {
        case .photo: return "Для фотографий, пейзажей и текстур."
        case .photoDetail: return "Фотомодель для деталей и фактуры на слегка размытых или сжатых снимках."
        case .photoRestore: return "Для фотографий с небольшим размытием, шумом и следами сжатия."
        case .illustration: return "Для рисунков, аниме и чётких контуров."
        case .restore: return "Аккуратная обработка без усиленной прорисовки текстур."
        case .lanczos: return "Быстрое масштабирование с сохранением исходных деталей."
        }
    }
}

extension UpscaleResult {
    var title: String {
        switch self {
        case .ensemble: "Общий результат"
        case .model(let model): model.title.replacingOccurrences(of: " · AI", with: "")
        }
    }
}

extension BatchPhase {
    var title: String {
        switch self {
        case .model(let model): model.title
        case .parallel(let count): "Параллельная обработка · \(count) одновременно…"
        case .retrying: "Продолжаем по очереди…"
        case .combining: "Объединяем результаты…"
        }
    }
}

extension OutputFormat {
    var label: String { self == .jpeg ? "JPEG" : rawValue.uppercased() }
}

enum ModelSetupStatus: Equatable {
    case checking
    case loading(String, Int, Int)
    case ready
    case stopped(String)

    var isRunning: Bool {
        switch self {
        case .checking, .loading: true
        case .ready, .stopped: false
        }
    }
}

@MainActor
final class Studio: ObservableObject {
    @Published var settings = ProcessingSettings() {
        didSet {
            if settings != oldValue { savedURL = nil }
            if settings.outputScale != oldValue.outputScale || settings.models != oldValue.models ||
                settings.doublePass != oldValue.doublePass {
                selectAvailableFormat()
            }
        }
    }
    @Published var format: OutputFormat = .png {
        didSet { if format != oldValue { savedURL = nil } }
    }
    @Published var jpegQuality = 92.0 {
        didSet { if format == .jpeg, jpegQuality != oldValue { savedURL = nil } }
    }
    @Published var mode: PreviewMode = .compare
    @Published var split = 0.5
    @Published var zoom = 1.0
    @Published private(set) var original: CGImage?
    @Published private(set) var result: CGImage?
    @Published private(set) var resultOptions: [UpscaleResult] = []
    @Published private(set) var activeResult: UpscaleResult?
    @Published private(set) var imageName = ""
    @Published private(set) var isDemo = false
    @Published private(set) var isWorking = false
    @Published private(set) var isOpening = false
    @Published private(set) var isSaving = false
    @Published private(set) var isWritingTiledExport = false
    @Published private(set) var progress = 0.0
    @Published private(set) var workingPhase: BatchPhase?
    @Published private(set) var savedURL: URL?
    @Published var errorMessage: String?
    @Published var showsPhotoQueue = false
    @Published private(set) var modelSetup: ModelSetupStatus = .checking

    private var modelSetupTask: Task<Void, Never>?

    private var renderedSettings: ProcessingSettings?
    private var renderedBatch: RenderedBatch?
    private var operation: Task<Void, Never>?
    private var operationID = UUID()
    private var fileURL: URL?

    private struct ExportRequest: Sendable {
        let image: CGImage
        let batch: RenderedBatch?
        let selection: UpscaleResult
        let settings: ProcessingSettings
        let format: OutputFormat
        let quality: Double
        let tiled: Bool
        let source: URL?
        let name: String
    }

    var isBusy: Bool { isWorking || isOpening || isSaving }
    var resultIsCurrent: Bool { result != nil && renderedSettings == settings }
    var canExport: Bool { resultIsCurrent && !isBusy && availableExportFormats.contains(format) }
    var canUseSelectedModels: Bool { modelSetup == .ready || settings.models == [.lanczos] }
    var canRender: Bool {
        original != nil && !isBusy && !settings.models.isEmpty && sizeError == nil && canUseSelectedModels
    }
    var availableMode: PreviewMode { result == nil ? .original : mode }
    var requiresTiledExport: Bool {
        guard let original else { return false }
        return ImagePipeline.requiresTiledExport(original, settings: settings)
    }
    var availableExportFormats: [OutputFormat] {
        guard let original else { return OutputFormat.allCases }
        return ImagePipeline.exportFormats(for: original, settings: settings)
    }
    var renderedSize: (width: Int, height: Int)? {
        guard let result else { return nil }
        if let original, let renderedSettings,
           ImagePipeline.requiresTiledExport(original, settings: renderedSettings) {
            return ImagePipeline.targetSize(for: original, settings: renderedSettings)
        }
        return (result.width, result.height)
    }
    var sizeError: String? {
        guard let original else { return nil }
        do {
            try ImagePipeline.validate(original, settings: settings)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    init() {
        guard let url = Bundle.main.url(forResource: "Demo", withExtension: "jpg"),
              let photo = try? ImagePipeline.load(url) else { return }
        setOriginal(photo, name: "Демонстрация.jpg", url: nil)
        isDemo = true
        if let resultURL = Bundle.main.url(forResource: "Demo-result", withExtension: "jpg"),
           let demoResult = try? ImagePipeline.load(resultURL) {
            renderedSettings = settings
            result = demoResult
            resultOptions = [.model(.photo)]
            activeResult = .model(.photo)
        }
    }

    func startModelSetup(importing directory: URL? = nil) {
        guard modelSetupTask == nil, modelSetup != .ready else { return }
        modelSetup = .checking
        modelSetupTask = Task.detached(priority: .userInitiated) { [weak self] in
            let update: @Sendable (String, Int, Int) -> Void = { [weak self] label, count, total in
                Task { @MainActor [weak self] in
                    guard let self, modelSetupTask != nil, modelSetup.isRunning else { return }
                    modelSetup = .loading(label, count, total)
                }
            }
            let result: ModelSetupStatus
            do {
                try await ModelStore.prepare(importing: directory, status: update)
                result = .ready
            } catch {
                result = Task.isCancelled
                    ? .stopped("Загрузка остановлена. Проверенные файлы уже сохранены.")
                    : .stopped(error.localizedDescription)
            }
            await MainActor.run { [weak self] in
                self?.modelSetup = result
                self?.modelSetupTask = nil
            }
        }
    }

    func stopModelSetup() {
        modelSetupTask?.cancel()
    }

    func chooseModelFiles() {
        guard !modelSetup.isRunning else { return }
        let panel = NSOpenPanel()
        panel.title = "Папка с файлами моделей"
        panel.prompt = "Проверить файлы"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Выберите папку с архивами из первоисточников или точными файлами .bin и .param."
        present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self.startModelSetup(importing: url) }
        }
    }

    func chooseImage() {
        guard !isSaving else { return }
        let panel = NSOpenPanel()
        panel.title = "Открыть фотографию"
        panel.prompt = "Открыть"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self.open(url) }
        }
    }

    func open(_ url: URL) {
        guard url.isFileURL, !isSaving else { return }
        openImage(named: url.lastPathComponent, url: url) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            return try ImagePipeline.load(url)
        }
    }

    func pasteImage(from pasteboard: NSPasteboard = .general) {
        guard !isSaving else { return }
        guard let items = pasteboard.pasteboardItems, items.count == 1, let item = items.first else {
            errorMessage = "Скопируйте одно фото или один файл изображения и попробуйте снова."
            return
        }

        let preferred: [NSPasteboard.PasteboardType] = [.png, .tiff]
        let otherImages = item.types.filter {
            !preferred.contains($0) && UTType($0.rawValue)?.conforms(to: .image) == true
        }
        for type in preferred + otherImages where item.types.contains(type) {
            if let data = item.data(forType: type), !data.isEmpty {
                openImage(named: "Из буфера", url: nil) { try ImagePipeline.loadClipboardImage(data) }
                return
            }
        }

        if let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL {
            open(url)
            return
        }
        errorMessage = "В буфере нет изображения. Скопируйте само фото или файл изображения."
    }

    private func openImage(named name: String, url: URL?, load: @escaping @Sendable () throws -> CGImage) {
        cancel()
        let id = operationID
        isOpening = true
        errorMessage = nil
        clearResult()
        let loader = Task.detached(priority: .userInitiated, operation: load)
        operation = Task { [weak self] in
            defer { self?.finish(id) }
            do {
                let photo = try await withTaskCancellationHandler(operation: { try await loader.value }, onCancel: { loader.cancel() })
                guard let self, self.operationID == id, !Task.isCancelled else { return }
                self.setOriginal(photo, name: name, url: url)
            } catch {
                guard !Task.isCancelled, self?.operationID == id else { return }
                self?.errorMessage = "Не удалось открыть «\(name)». \(error.localizedDescription)"
            }
        }
    }

    func render() {
        guard let original, canRender else { return }
        savedURL = nil
        errorMessage = nil
        // Keep the previous batch as a cache and preview until the new render succeeds.
        renderedSettings = nil
        progress = 0
        workingPhase = nil
        isWorking = true
        operationID = UUID()
        let id = operationID
        let capturedSettings = settings
        let previousBatch = renderedBatch
        let progressBuffer = DisplayProgressBuffer()
        let worker = Task.detached(priority: .userInitiated) { [weak self] in
            let batch = try await ImagePipeline.renderBatch(original, settings: capturedSettings, reusing: previousBatch) { [weak self] phase, value in
                guard progressBuffer.offer(value, phase: phase) else { return }
                Task { @MainActor in
                    guard let self, self.operationID == id, self.isWorking else { return }
                    let update = progressBuffer.takeLatest()
                    if self.workingPhase != update.phase { self.workingPhase = update.phase }
                    if self.progress != update.fraction { self.progress = update.fraction }
                }
            }
            try Task.checkCancellation()
            let primary = batch.results[0]
            return (batch, primary, try batch.previewImage(for: primary))
        }
        operation = Task { [weak self] in
            defer { self?.finish(id) }
            do {
                let (batch, primary, processed) = try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { worker.cancel() }
                )
                guard let self, self.operationID == id, !Task.isCancelled else { return }
                self.renderedSettings = capturedSettings
                self.renderedBatch = batch
                self.resultOptions = batch.results
                self.activeResult = primary
                self.result = processed
                self.progress = 1
                if self.mode == .original { self.mode = .compare }
            } catch {
                guard !Task.isCancelled, self?.operationID == id else { return }
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func setModel(_ model: UpscaleModel, selected: Bool) {
        guard !isBusy else { return }
        if selected {
            if model == .lanczos {
                settings.models = [.lanczos]
                settings.extraDetail = false
                settings.preserveTexture = false
            } else {
                settings.models.remove(.lanczos)
                settings.models.insert(model)
            }
        } else {
            settings.models.remove(model)
        }
    }

    func selectResult(_ selection: UpscaleResult) {
        guard !isBusy, selection != activeResult,
              let batch = renderedBatch, batch.results.contains(selection) else { return }
        operationID = UUID()
        let id = operationID
        isOpening = true
        let worker = Task.detached(priority: .userInitiated) { try batch.previewImage(for: selection) }
        operation = Task { [weak self] in
            defer { self?.finish(id) }
            do {
                let image = try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { worker.cancel() }
                )
                guard let self, self.operationID == id, !Task.isCancelled else { return }
                self.result = image
                self.activeResult = selection
                self.savedURL = nil
            } catch {
                guard !Task.isCancelled, self?.operationID == id else { return }
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func cancel() {
        guard !isSaving || isWritingTiledExport else { return }
        operationID = UUID()
        operation?.cancel()
        operation = nil
        isOpening = false
        isWorking = false
        isSaving = false
        isWritingTiledExport = false
        progress = 0
        workingPhase = nil
    }

    func export() {
        guard let request = exportRequest() else { return }
        let panel = NSSavePanel()
        panel.title = "Сохранить результат"
        panel.prompt = "Сохранить"
        panel.allowedContentTypes = [request.format.contentType]
        panel.nameFieldStringValue = request.name
        panel.directoryURL = request.source?.deletingLastPathComponent()
        isSaving = true
        present(panel) { [weak self] response in
            Task { @MainActor in
                guard let self else { return }
                guard response == .OK, let url = panel.url else {
                    self.isSaving = false
                    return
                }
                self.writeExport(request, to: url)
            }
        }
    }

    func export(to url: URL) {
        guard let request = exportRequest() else { return }
        writeExport(request, to: url)
    }

    func revealSavedFile() {
        guard let savedURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([savedURL])
    }

    private func exportRequest() -> ExportRequest? {
        guard canExport, let result, let activeResult else { return nil }
        let tiled = requiresTiledExport
        guard !tiled || renderedBatch != nil else {
            errorMessage = "Подготовьте результат заново, чтобы сохранить файл в полном размере."
            return nil
        }
        let base = (imageName as NSString).deletingPathExtension
        let name = "\(base)-\(settings.outputScale)x-\(activeResult.filenameSuffix).\(format.fileExtension)"
        return ExportRequest(image: result, batch: renderedBatch, selection: activeResult,
                             settings: settings, format: format, quality: jpegQuality / 100,
                             tiled: tiled, source: fileURL, name: name)
    }

    private func writeExport(_ request: ExportRequest, to url: URL) {
        guard url.isFileURL, !isOriginalFile(request.source, destination: url) else {
            isSaving = false
            errorMessage = "Выберите другое имя файла, чтобы сохранить исходное фото."
            return
        }
        savedURL = nil
        errorMessage = nil
        operationID = UUID()
        let id = operationID
        isSaving = true
        if request.tiled {
            isWorking = true
            isWritingTiledExport = true
            progress = 0
        }
        let progressBuffer = DisplayProgressBuffer()
        let worker = Task.detached(priority: .userInitiated) { [weak self] in
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let content = try request.batch?.exportContent(
                for: request.selection, format: request.format, displayedImage: request.tiled ? nil : request.image
            ) ?? .image(request.image)
            try content.save(to: url, format: request.format, quality: request.quality) { [weak self] fraction in
                guard request.tiled && progressBuffer.offer(fraction) else { return }
                Task { @MainActor in
                    guard let self, self.operationID == id, self.isWritingTiledExport else { return }
                    self.progress = progressBuffer.takeLatest().fraction
                }
            }
        }
        operation = Task { [weak self] in
            defer { self?.finish(id) }
            do {
                try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { worker.cancel() }
                )
                guard let self, self.operationID == id, !Task.isCancelled else { return }
                if self.settings == request.settings, self.format == request.format,
                   request.format != .jpeg || self.jpegQuality / 100 == request.quality {
                    self.savedURL = url
                }
            } catch {
                guard !Task.isCancelled, self?.operationID == id else { return }
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    private func isOriginalFile(_ source: URL?, destination: URL) -> Bool {
        guard let source else { return false }
        let original = source.standardizedFileURL.resolvingSymlinksInPath()
        let target = destination.standardizedFileURL.resolvingSymlinksInPath()
        if original == target { return true }
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let originalID = try? original.resourceValues(forKeys: keys).fileResourceIdentifier as? AnyHashable,
              let targetID = try? target.resourceValues(forKeys: keys).fileResourceIdentifier as? AnyHashable else { return false }
        return originalID == targetID
    }

    private func present(_ panel: NSSavePanel, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    func changeZoom(by factor: Double) {
        zoom = min(4, max(1, zoom * factor))
    }

    private func setOriginal(_ image: CGImage, name: String, url: URL?) {
        original = image
        clearResult()
        fileURL = url
        imageName = name
        isDemo = false
        split = 0.5
        zoom = 1
        mode = .compare
        selectAvailableFormat()
    }

    private func clearResult() {
        savedURL = nil
        result = nil
        resultOptions = []
        activeResult = nil
        renderedBatch = nil
        renderedSettings = nil
    }

    private func selectAvailableFormat() {
        let formats = availableExportFormats
        guard !formats.contains(format), let replacement = formats.first else { return }
        format = formats.contains(.png) ? .png : replacement
    }

    private func finish(_ id: UUID) {
        guard operationID == id else { return }
        operation = nil
        isWorking = false
        isOpening = false
        isSaving = false
        isWritingTiledExport = false
        workingPhase = nil
    }
}

@MainActor
final class ShurupAppDelegate: NSObject, NSApplicationDelegate {
    weak var studio: Studio?

    // Standard Edit > Paste reaches this fallback when no text editor handles it.
    @objc func paste(_ sender: Any?) {
        guard NSApp.keyWindow != nil, let studio, !studio.showsPhotoQueue else { return }
        studio.pasteImage()
    }
}

struct ShurupApp: App {
    @NSApplicationDelegateAdaptor(ShurupAppDelegate.self) private var appDelegate
    @StateObject private var studio = Studio()

    var body: some Scene {
        Window("Шураповерт", id: "studio") {
            StudioView(studio: studio)
                .frame(minWidth: 930, minHeight: 680)
                .preferredColorScheme(.dark)
                .onOpenURL { studio.open($0) }
                .onAppear {
                    appDelegate.studio = studio
                    if studio.modelSetup == .checking { studio.startModelSetup() }
                }
        }
        .defaultSize(width: 1200, height: 790)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Открыть фото…", action: studio.chooseImage)
                    .keyboardShortcut("o")
                    .disabled(studio.showsPhotoQueue)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Сохранить результат…", action: studio.export)
                    .keyboardShortcut("s")
                    .disabled(!studio.canExport || studio.showsPhotoQueue)
            }
            CommandMenu("Обработка") {
                Button("Увеличить фото", action: studio.render)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!studio.canRender || studio.showsPhotoQueue)
                Button("Отменить обработку", action: studio.cancel)
                    .disabled(!studio.isWorking || studio.showsPhotoQueue)
                Button("Пакетная обработка…") { studio.showsPhotoQueue = true }
                    .disabled(studio.isBusy || studio.showsPhotoQueue || !studio.canUseSelectedModels)
                Divider()
                Button("Вписать в холст") { studio.zoom = 1 }
                    .keyboardShortcut("0")
                Button("Приблизить") { studio.changeZoom(by: 1.25) }
                    .keyboardShortcut("+")
                Button("Отдалить") { studio.changeZoom(by: 0.8) }
                    .keyboardShortcut("-")
            }
        }
    }
}

// The same executable can render a fixture in CI without opening a window.
@main
enum Launch {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.count > 1 && ["--prepare-models", "--check-models"].contains(args[1]) {
            Task.detached {
                do {
                    if args[1] == "--prepare-models" {
                        let directory = args.count > 2 ? URL(fileURLWithPath: args[2], isDirectory: true) : nil
                        try await ModelStore.prepare(importing: directory) { label, index, total in
                            print("\(index)/\(total) \(label)")
                        }
                    }
                    guard try ModelStore.verifyInstallation() else { exit(1) }
                    print("Пять моделей проверены.")
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                    exit(1)
                }
            }
            dispatchMain()
        }
        if args.count > 1 && ["--render", "--render-batch"].contains(args[1]) {
            Task.detached {
                await renderFile(Array(args.dropFirst(2)), batch: args[1] == "--render-batch")
                exit(0)
            }
            dispatchMain()
        }
        ShurupApp.main()
    }

    private static func renderFile(_ args: [String], batch: Bool) async {
        let names = args.count > 2 ? args[2].split(separator: ",", omittingEmptySubsequences: false) : []
        let models = names.compactMap { UpscaleModel(rawValue: String($0)) }
        let useDoublePass = args.count > 4 && args[4] == "double"
        guard args.count >= 4, !models.isEmpty, models.count == names.count,
              models.count == Set(models).count, batch || models.count == 1,
              let scale = Int(args[3]), ProcessingSettings.outputScales.contains(scale) else {
            let usage = """
                Usage: --render INPUT OUTPUT photo|photo-detail|illustration|restore|lanczos SCALE [double|single] [noise] [sharpness] [saturation] [detail] [texture]
                       --render-batch INPUT OUTPUT_DIRECTORY photo,photo-detail,illustration,restore SCALE [double|single] [noise] [sharpness] [saturation] [detail] [texture]

                """
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }
        let output = URL(fileURLWithPath: args[1])
        var settings = ProcessingSettings()
        settings.models = Set(models)
        // Keep support for the previous CLI's base scale plus a double multiplier.
        settings.selectOutputScale(useDoublePass && scale <= 4 ? 2 * scale : scale)
        settings.doublePass = useDoublePass
        if args.count > 5 { settings.noise = Double(args[5]) ?? 0 }
        if args.count > 6 { settings.sharpness = Double(args[6]) ?? 0 }
        if args.count > 7 { settings.saturation = Double(args[7]) ?? 0 }
        let enhancements = args.dropFirst(8)
        if !settings.models.contains(.lanczos) {
            settings.extraDetail = enhancements.contains("detail")
            settings.preserveTexture = enhancements.contains("texture")
        }
        let format: OutputFormat = switch output.pathExtension.lowercased() {
        case "jpg", "jpeg": .jpeg
        case "tif", "tiff": .tiff
        default: .png
        }
        do {
            let input = try ImagePipeline.load(URL(fileURLWithPath: args[0]))
            if !batch && !ImagePipeline.requiresTiledExport(input, settings: settings) {
                let image = try ImagePipeline.upscale(input, model: models[0], settings: settings)
                try ImagePipeline.save(image, to: output, format: format, quality: 0.94)
                print("\(input.width)×\(input.height) → \(image.width)×\(image.height)")
                return
            }
            try ImagePipeline.validate(input, settings: settings)
            let exportFormat: OutputFormat = batch ? .png : format
            guard ImagePipeline.exportFormats(for: input, settings: settings).contains(exportFormat) else {
                FileHandle.standardError.write(Data("Формат \(exportFormat.label) недоступен для этого размера.\n".utf8))
                exit(1)
            }
            let results = try await ImagePipeline.renderBatch(input, settings: settings)
            let size = ImagePipeline.targetSize(for: input, settings: settings)
            if batch {
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            }
            for selection in results.results {
                try autoreleasepool {
                    let path = batch
                        ? output.appendingPathComponent(selection.filenameSuffix).appendingPathExtension("png")
                        : output
                    let content = try results.exportContent(for: selection, format: exportFormat)
                    try content.save(to: path, format: exportFormat, quality: 0.94)
                    let prefix = batch ? selection.filenameSuffix : "\(input.width)×\(input.height) →"
                    print("\(prefix) \(size.width)×\(size.height)")
                }
            }
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
