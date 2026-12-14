import CryptoKit
import Darwin
import Foundation

enum ModelStore {
    private struct ModelFile: Sendable {
        let name: String
        let size: Int
        let sha256: String

        init(_ name: String, _ size: Int, _ sha256: String) {
            self.name = name
            self.size = size
            self.sha256 = sha256
        }
    }

    private struct Source: Sendable {
        let label: String
        let url: URL
        let archive: ModelFile?
        let outputs: [(path: String, file: ModelFile)]
    }

    private enum SetupError: LocalizedError {
        case checksum(String)
        case download(String, Int)
        case missingLocalFiles
        case extract(String)
        case storage(Int32)

        var errorDescription: String? {
            switch self {
            case .checksum(let name): "Контрольная сумма файла \(name) не совпала."
            case .download(let label, let status): "Источник «\(label)» вернул ошибку HTTP \(status)."
            case .missingLocalFiles: "В выбранной папке не хватает исходных файлов для установки моделей."
            case .extract(let name): "Не удалось прочитать \(name) из проверенного архива."
            case .storage(let code): "Не удалось сохранить модели. Ошибка файловой системы \(code)."
            }
        }
    }

    private static let photo = ModelFile("realesrgan-x4plus.bin", 33_424_520, "713ee713b0353afaa27976f0563a64a5043bd70b9bd8936c2e26e25ebcdbcddf")
    private static let photoGraph = ModelFile("realesrgan-x4plus.param", 116_029, "35330ececcea33b6c397a72548e788d5d53becee4734c50b7fada36e89f10a86")
    private static let anime = ModelFile("realesrgan-x4plus-anime.bin", 8_943_500, "fe01c269cfd10cdef8e018ab66ebe750cf79c7af4d1f9c16c737e1295229bacc")
    private static let animeGraph = ModelFile("realesrgan-x4plus-anime.param", 30_290, "2b8fb6e0ae4d2d85704ca08c119a2f5ea40add4f2ecd512eb7f4cd44b6127ed4")
    private static let soft = ModelFile("realesrnet-x4plus.bin", 33_424_520, "26bccfcc82d9e8260c0c6b0dffb34ab297982740882d1f33c6d423f70b562c40")
    private static let softGraph = ModelFile("realesrnet-x4plus.param", 116_029, photoGraph.sha256)
    private static let detail = ModelFile("realesrgan-x4plus-photo-detail.bin", 33_424_520, "da16e3880d87b177b7c6b659bbd880f8a101b868eb9ebc08d69eaa6d3edc4517")
    private static let detailGraph = ModelFile("realesrgan-x4plus-photo-detail.param", 108_039, "4576ed5c2fc5fa250d3c3d585ef02248f26abdfc1867088078f501fe71e5d61e")
    private static let restoration = ModelFile("realesrgan-x4plus-photo-restore.bin", 33_424_520, "04c482c8b0baf87918994972824a14d1a68fbb4ebc834adada7888e1fd1ffeb1")
    private static let restorationGraph = ModelFile("realesrgan-x4plus-photo-restore.param", 116_029, photoGraph.sha256)

    private static let upstream = "https://github.com/xinntao/Real-ESRGAN/releases/download"
    private static let nomos = "https://raw.githubusercontent.com/upscayl/custom-models/e8b59db9b4ccfc38ab9e335c2929d0ac110017c5/models"
    private static let photoArchive = ModelFile("realesrgan-ncnn-vulkan-20220424-macos.zip", 51_817_124, "e0ad05580abfeb25f8d8fb55aaf7bedf552c375b5b4d9bd3c8d59764d2cc333a")
    private static let softArchive = ModelFile("RealESRGAN-ncnn-vulkan-20210725-windows.zip", 95_377_523, "f82983f42bf6a4b15b9effdb26794499ada120daed5b8654d6d1fa5295dde9af")
    private static let sources = [
        Source(label: "Real-ESRGAN", url: URL(string: "\(upstream)/v0.2.5.0/\(photoArchive.name)")!, archive: photoArchive,
               outputs: [photo, photoGraph, anime, animeGraph, restorationGraph].map {
                   ("models/\($0.name == restorationGraph.name ? photoGraph.name : $0.name)", $0)
               }),
        Source(label: "RealESRNet", url: URL(string: "\(upstream)/v0.1.1/\(softArchive.name)")!, archive: softArchive,
               outputs: [soft, softGraph].map { ("models/\($0.name)", $0) }),
        Source(label: "Nomos8kSC", url: URL(string: "\(nomos)/4xNomos8kSC.bin")!, archive: nil,
               outputs: [("4xNomos8kSC.bin", detail)]),
        Source(label: "граф Nomos8kSC", url: URL(string: "\(nomos)/4xNomos8kSC.param")!, archive: nil,
               outputs: [("4xNomos8kSC.param", detailGraph)]),
        Source(label: "Nomos2", url: URL(string: "https://github.com/Phhofm/models/releases/download/4xNomos2_otf_esrgan/4xNomos2_otf_esrgan_fp16.bin")!,
               archive: nil, outputs: [("4xNomos2_otf_esrgan_fp16.bin", restoration)]),
    ]

    private static var root: URL {
        if let path = ProcessInfo.processInfo.environment["SHURUP_MODEL_DATA_DIRECTORY"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return URL.applicationSupportDirectory.appendingPathComponent("Shurapovert Public", isDirectory: true)
    }
    static var engineResources: URL { root.appendingPathComponent("RealESRGAN-1.6.2", isDirectory: true) }
    private static var models: [ModelFile] { sources.flatMap { $0.outputs.map(\.file) } }

    static func verifyInstallation() throws -> Bool {
        try models.allSatisfy { try matches($0, engineResources.appendingPathComponent("models/\($0.name)")) }
    }

    static func prepare(importing directory: URL? = nil, status: @Sendable (String, Int, Int) -> Void) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(root.appendingPathComponent("install.lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw SetupError.storage(errno) }
        defer { close(lock) }
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw SetupError.storage(errno) }
            try await Task.sleep(for: .milliseconds(250))
        }
        if try verifyInstallation() { return }

        let pending = root.appendingPathComponent("pending-1.6.2", isDirectory: true)
        let staging = pending.appendingPathComponent("package", isDirectory: true)
        let stageModels = staging.appendingPathComponent("models", isDirectory: true)
        try manager.createDirectory(at: stageModels, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for folder in [pending, stageModels] {
            for item in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                where item.lastPathComponent.hasPrefix(".partial-") {
                try manager.removeItem(at: item)
            }
        }
        for model in models {
            let destination = stageModels.appendingPathComponent(model.name)
            let installed = engineResources.appendingPathComponent("models/\(model.name)")
            if try !matches(model, destination), try matches(model, installed) {
                try store(model, at: destination) { try manager.copyItem(at: installed, to: $0) }
            }
        }
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 45
        sessionConfig.timeoutIntervalForResource = 900
        sessionConfig.urlCache = nil
        let session = URLSession(configuration: sessionConfig)
        defer { session.invalidateAndCancel() }

        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            status(source.label, index, sources.count)
            if let directory {
                for output in source.outputs {
                    let destination = stageModels.appendingPathComponent(output.file.name)
                    guard try !matches(output.file, destination) else { continue }
                    let names = [output.file.name, "models/\(output.file.name)", output.path]
                    for name in names {
                        let local = directory.appendingPathComponent(name)
                        guard try matches(output.file, local) else { continue }
                        try store(output.file, at: destination) { try manager.copyItem(at: local, to: $0) }
                        break
                    }
                }
            }
            let missing = try source.outputs.filter { try !matches($0.file, stageModels.appendingPathComponent($0.file.name)) }
            if missing.isEmpty { continue }

            if let archive = source.archive {
                let cached = pending.appendingPathComponent(archive.name)
                if try !matches(archive, cached) {
                    if let directory {
                        let local = directory.appendingPathComponent(archive.name)
                        guard manager.fileExists(atPath: local.path) else { throw SetupError.missingLocalFiles }
                        try store(archive, at: cached) { try manager.copyItem(at: local, to: $0) }
                    } else {
                        try await download(source, session: session, file: archive, into: cached)
                    }
                }
                for output in missing {
                    try Task.checkCancellation()
                    try store(output.file, at: stageModels.appendingPathComponent(output.file.name)) {
                        try unpack(output.path, from: cached, into: $0)
                    }
                }
                try? manager.removeItem(at: cached)
            } else {
                guard directory == nil else { throw SetupError.missingLocalFiles }
                let output = missing[0].file
                try await download(source, session: session, file: output, into: stageModels.appendingPathComponent(output.name))
            }
        }

        status("Проверка файлов", sources.count, sources.count)
        guard try models.allSatisfy({ try matches($0, stageModels.appendingPathComponent($0.name)) }) else {
            throw SetupError.checksum("модели")
        }
        try Task.checkCancellation()
        let installed = engineResources
        if manager.fileExists(atPath: installed.path) {
            guard renameatx_np(AT_FDCWD, staging.path, AT_FDCWD, installed.path, UInt32(RENAME_SWAP)) == 0 else {
                throw SetupError.storage(errno)
            }
        } else {
            try manager.moveItem(at: staging, to: installed)
        }
        try? manager.removeItem(at: pending)
    }

    private static func matches(_ file: ModelFile, _ url: URL) throws -> Bool {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return false }
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true, properties.fileSize == file.size else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
    }

    private static func store(_ file: ModelFile, at destination: URL, populate: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".partial-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: temporary) }
        try populate(temporary)
        guard try matches(file, temporary) else { throw SetupError.checksum(file.name) }
        try Task.checkCancellation()
        guard rename(temporary.path, destination.path) == 0 else { throw SetupError.storage(errno) }
    }

    private static func download(_ source: Source, session: URLSession, file: ModelFile, into destination: URL) async throws {
        let (downloaded, response) = try await session.download(from: source.url)
        defer { try? FileManager.default.removeItem(at: downloaded) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https" else {
            throw SetupError.download(source.label, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        try store(file, at: destination) { try FileManager.default.copyItem(at: downloaded, to: $0) }
    }

    private static func unpack(_ name: String, from archive: URL, into destination: URL) throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw SetupError.extract(name)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archive.path, name]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SetupError.extract(name) }
    }
}
