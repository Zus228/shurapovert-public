import AppKit
import CoreGraphics
import Darwin
import Foundation

@MainActor
final class PhotoQueue: ObservableObject {
    static let limit = 50

    enum Status: Equatable, Sendable {
        case waiting
        case processing(Double)
        case completed(URL, alternativeFormat: OutputFormat?)
        case failed(String)
        case cancelled

        fileprivate var isPending: Bool {
            switch self {
            case .waiting, .cancelled: true
            case .processing, .completed, .failed: false
            }
        }
    }

    struct Entry: Identifiable, Sendable {
        let id = UUID()
        let url: URL
        var filename: String { url.lastPathComponent }
        fileprivate(set) var status: Status = .waiting
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var isRunning = false
    @Published private(set) var isCancelling = false
    @Published private(set) var outputFolder: URL?
    @Published private(set) var error: String?

    private struct Options: Sendable {
        let settings: ProcessingSettings
        let format: OutputFormat
        let quality: Double
    }

    private struct Run: Sendable {
        let destination: URL
        let folder: URL
        let options: Options
    }

    private struct ExportFailure: LocalizedError {
        let underlying: Error
        var errorDescription: String? { "Не удалось сохранить файл в папке результатов. \(underlying.localizedDescription)" }
    }

    private var operation: Task<Void, Never>?
    private var runID: UUID?
    private var lastRun: Run?

    var canRun: Bool { !isRunning && !entries.isEmpty }
    var canResume: Bool { !isRunning && lastRun != nil && entries.contains { $0.status.isPending } }

    func add(_ urls: [URL]) {
        guard !isRunning else { return }
        error = nil
        var paths = Set(entries.map { $0.url.standardizedFileURL.path })
        var additions: [Entry] = []
        for url in urls where url.isFileURL {
            guard paths.insert(url.standardizedFileURL.path).inserted else { continue }
            guard entries.count + additions.count < Self.limit else {
                error = "В очередь помещается до \(Self.limit) фотографий. Лишние файлы не добавлены."
                break
            }
            additions.append(Entry(url: url))
        }
        entries.append(contentsOf: additions)
    }

    func remove(_ id: UUID) {
        guard !isRunning else { return }
        entries.removeAll { $0.id == id }
        error = nil
    }

    func clear() {
        guard !isRunning else { return }
        entries = []
        outputFolder = nil
        lastRun = nil
        error = nil
    }

    func clearError() {
        error = nil
    }

    func start(in destination: URL, settings: ProcessingSettings, format: OutputFormat, quality: Double) {
        guard canRun else { return }
        guard !settings.models.isEmpty, !settings.models.contains(.lanczos) || settings.models.count == 1 else {
            error = "Выберите модели ИИ или Lanczos в настройках."
            return
        }
        guard settings.hasValidScale else {
            error = "Выберите доступный итоговый масштаб."
            return
        }
        guard destination.isFileURL else {
            error = "Выберите папку для результатов на Mac."
            return
        }
        let quality = quality.isFinite ? min(max(quality, 0), 1) : 0.9
        begin(
            in: destination,
            folder: nil,
            indices: Array(entries.indices),
            options: Options(settings: settings, format: format, quality: quality)
        )
    }

    func resume() {
        guard canResume, let lastRun else { return }
        begin(
            in: lastRun.destination,
            folder: lastRun.folder,
            indices: entries.indices.filter { entries[$0].status.isPending },
            options: lastRun.options
        )
    }

    private func begin(in destination: URL, folder existingFolder: URL?, indices: [Int], options: Options) {
        let jobs = indices.map { index in (index: index, url: entries[index].url) }
        let id = UUID()
        runID = id
        error = nil
        isRunning = true

        operation = Task.detached(priority: .userInitiated) { [weak self] in
            let hasAccess = destination.startAccessingSecurityScopedResource()
            defer { if hasAccess { destination.stopAccessingSecurityScopedResource() } }
            var didPrepareRun = false
            do {
                try Task.checkCancellation()
                let folder = try existingFolder ?? Self.createOutputFolder(in: destination)
                let run = Run(destination: destination, folder: folder, options: options)
                await self?.prepareRun(run, indices: indices, id: id)
                didPrepareRun = true
                for (index, url) in jobs {
                    try Task.checkCancellation()
                    await self?.setStatus(.processing(0), at: index, run: id)
                    do {
                        let progressBuffer = DisplayProgressBuffer()
                        let result = try await Self.process(url, into: folder, options: options) { [weak self] value in
                            guard value.isFinite, progressBuffer.offer(min(value, 0.99)) else { return }
                            Task { @MainActor in
                                self?.updateProgress(progressBuffer.takeLatest().fraction, at: index, run: id)
                            }
                        }
                        await self?.setStatus(.completed(result.url, alternativeFormat: result.alternativeFormat),
                                              at: index, run: id)
                    } catch let error as ExportFailure {
                        throw error
                    } catch {
                        try Task.checkCancellation()
                        await self?.setStatus(.failed(error.localizedDescription), at: index, run: id)
                    }
                }
                await self?.finish(run: id)
            } catch {
                let cancelled = Task.isCancelled
                let message: String?
                if cancelled {
                    message = nil
                } else if didPrepareRun {
                    message = error.localizedDescription
                } else {
                    message = "Не удалось создать папку результатов. \(error.localizedDescription)"
                }
                await self?.finish(
                    run: id, pending: didPrepareRun ? indices : [], cancelled: cancelled, message: message
                )
            }
        }
    }

    func cancel() {
        guard isRunning, !isCancelling else { return }
        isCancelling = true
        operation?.cancel()
    }

    private func setStatus(_ status: Status, at index: Int, run id: UUID) {
        guard runID == id else { return }
        entries[index].status = status
    }

    private func updateProgress(_ value: Double, at index: Int, run id: UUID) {
        guard runID == id, !isCancelling, value.isFinite,
              case .processing(let previous) = entries[index].status else { return }
        let fraction = min(value, 0.99)
        guard fraction > previous else { return }
        entries[index].status = .processing(fraction)
    }

    private func prepareRun(_ run: Run, indices: [Int], id: UUID) {
        guard runID == id else { return }
        lastRun = run
        outputFolder = run.folder
        for index in indices {
            entries[index].status = .waiting
        }
    }

    private func finish(run id: UUID, pending: [Int] = [], cancelled: Bool = false, message: String? = nil) {
        guard runID == id else { return }
        for index in pending {
            switch entries[index].status {
            case .waiting where cancelled, .processing:
                entries[index].status = cancelled ? .cancelled : .waiting
            case .waiting, .cancelled, .completed, .failed:
                break
            }
        }
        error = message
        runID = nil
        operation = nil
        isCancelling = false
        isRunning = false
    }

    private nonisolated static func createOutputFolder(in destination: URL) throws -> URL {
        let name = "Шураповерт — обработанные фото"
        var number = 1
        while true {
            try Task.checkCancellation()
            let suffix = number == 1 ? "" : " (\(number))"
            let folder = destination.appendingPathComponent(name + suffix, isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
                )
                return folder
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            }
        }
    }

    private nonisolated static func process(
        _ input: URL,
        into folder: URL,
        options: Options,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (url: URL, alternativeFormat: OutputFormat?) {
        let hasAccess = input.startAccessingSecurityScopedResource()
        defer { if hasAccess { input.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        let staged = folder.appendingPathComponent(".shurup-queue-\(UUID().uuidString)")
        let handle = open(staged.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard handle != -1 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            throw ExportFailure(underlying: POSIXError(code))
        }
        close(handle)
        defer { try? FileManager.default.removeItem(at: staged) }
        let image = try autoreleasepool { try ImagePipeline.load(input) }
        let formats = ImagePipeline.exportFormats(for: image, settings: options.settings)
        let format = formats.contains(options.format) ? options.format : .png
        let renderPortion = ImagePipeline.requiresTiledExport(image, settings: options.settings) ? 0.88 : 1.0
        let results = try await ImagePipeline.renderBatch(image, settings: options.settings) { _, fraction in
            progress(renderPortion * fraction)
        }
        try Task.checkCancellation()
        return try autoreleasepool {
            let content = try results.exportContent(for: results.results[0], format: format)
            do {
                try content.save(to: staged, format: format, quality: options.quality) { fraction in
                    progress(renderPortion + (1 - renderPortion) * fraction)
                }
                let url = try publish(staged, for: input, into: folder, scale: options.settings.outputScale, format: format)
                return (url, format == options.format ? nil : format)
            } catch {
                throw ExportFailure(underlying: error)
            }
        }
    }

    private nonisolated static func publish(
        _ staged: URL,
        for input: URL,
        into folder: URL,
        scale: Int,
        format: OutputFormat
    ) throws -> URL {
        let name = input.deletingPathExtension().lastPathComponent
        // Leave room for the multiplier, format and duplicate suffix in a filesystem component.
        var availableBytes = 180
        let stem = name.prefix { character in
            let count = String(character).utf8.count
            guard count <= availableBytes else { return false }
            availableBytes -= count
            return true
        }
        let scaledName = (stem.isEmpty ? "Фото" : stem) + "-\(scale)x"
        var number = 1
        while true {
            try Task.checkCancellation()
            let suffix = number == 1 ? "" : " (\(number))"
            let result = folder.appendingPathComponent(scaledName + suffix).appendingPathExtension(format.fileExtension)
            if renamex_np(staged.path, result.path, UInt32(RENAME_EXCL)) == 0 { return result }
            let code = errno
            if code == ENOTSUP || code == EINVAL {
                do {
                    try FileManager.default.moveItem(at: staged, to: result)
                    return result
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    // The externally mounted volume may use different filename equivalences.
                }
            } else if code != EEXIST {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            number += 1
        }
    }
}
