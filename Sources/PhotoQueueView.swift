import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct PhotoQueueView: View {
    @ObservedObject var queue: PhotoQueue
    let settings: ProcessingSettings
    let format: OutputFormat
    let jpegQuality: Double

    @Environment(\.dismiss) private var dismiss
    @State private var isPicking = false

    private let lime = Color(red: 0.884, green: 1, blue: 0.25)
    private let cyan = Color(red: 0.36, green: 0.92, blue: 1)
    private let rose = Color(red: 1, green: 0.37, blue: 0.69)
    private let ink = Color(red: 0.048, green: 0.040, blue: 0.073)
    private let surface = Color(red: 0.080, green: 0.065, blue: 0.116)
    private let border = Color(red: 0.229, green: 0.185, blue: 0.297)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading
            sharedSettings
            toolbar
            entries
            if let error = queue.error {
                HStack(alignment: .top, spacing: 10) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(rose)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Скрыть уведомление", systemImage: "xmark") { queue.clearError() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            footer
        }
        .padding(22)
        .frame(width: 625, height: 545)
        .background(ink)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(queue.isRunning || isPicking)
    }

    private var heading: some View {
        HStack(spacing: 12) {
            Image(systemName: "photo.stack")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(lime)
                .frame(width: 43, height: 43)
                .background(lime.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Пакетная обработка").font(.title2.bold())
                Text("Обработайте до \(PhotoQueue.limit) фото и сохраните их в одну папку.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var sharedSettings: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Общие настройки из главного окна")
                .font(.caption.weight(.semibold))
                .foregroundStyle(cyan)
            Text(settingsDescription)
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text("Шумоподавление \(Int(settings.noise.rounded()))  ·  Резкость \(Int(settings.sharpness.rounded()))  ·  Насыщенность \(Int(settings.saturation.rounded()))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if format != .png {
                Text("Для очень больших фото очередь использует PNG.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(border, lineWidth: 1) }
    }

    private var settingsDescription: String {
        let models = settings.orderedModels.map { UpscaleResult.model($0).title }.joined(separator: ", ")
        let outputFormat = format == .jpeg ? "JPEG \(Int((jpegQuality * 100).rounded()))%" : format.label
        let scale = settings.doublePass ? "\(settings.outputScale)× (два прохода)" : "\(settings.outputScale)×"
        var summary = [models.isEmpty ? "Выберите модель в главном окне" : models, scale, outputFormat]
        if settings.extraDetail { summary.append("Усиленная детализация ИИ") }
        if settings.preserveTexture, !settings.models.isDisjoint(with: UpscaleModel.neuralModels) {
            summary.append("Сохранение фактуры")
        }
        return summary.joined(separator: "  ·  ")
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button(action: choosePhotos) {
                Label("Добавить фото…", systemImage: "plus").padding(.horizontal, 10)
            }
            .buttonStyle(NeonButton(accent: cyan, prominent: false, height: 32))
            .disabled(queue.isRunning || isPicking || queue.entries.count >= PhotoQueue.limit)
            Text("\(queue.entries.count) / \(PhotoQueue.limit)")
                .font(.system(.callout, design: .monospaced).weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Добавлено \(queue.entries.count) фото из \(PhotoQueue.limit)")
            Spacer()
            if !queue.entries.isEmpty {
                Button("Очистить очередь") { queue.clear() }
                    .buttonStyle(.borderless)
                    .disabled(queue.isRunning || isPicking)
            }
        }
    }

    private var entries: some View {
        Group {
            if queue.entries.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(cyan.opacity(0.8))
                    Text("Очередь пуста").font(.headline)
                    Text("В окне выбора можно отметить сразу несколько файлов.")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(queue.entries) { entry in
                            entryRow(entry)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 155, maxHeight: .infinity)
        .background(surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(border, lineWidth: 1).allowsHitTesting(false) }
    }

    private func entryRow(_ entry: PhotoQueue.Entry) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "photo")
                .foregroundStyle(cyan)
                .accessibilityHidden(true)
            Text(entry.filename)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(entry.filename)
                .frame(maxWidth: .infinity, alignment: .leading)
            entryStatus(entry.status)
                .font(.caption)
            if !queue.isRunning {
                Button {
                    queue.remove(entry.id)
                } label: {
                    Image(systemName: "xmark.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(isPicking)
                .help("Убрать из очереди")
                .accessibilityLabel("Убрать из очереди \(entry.filename)")
            }
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(border).frame(height: 1) }
    }

    @ViewBuilder
    private func entryStatus(_ status: PhotoQueue.Status) -> some View {
        switch status {
        case .waiting:
            Text("В очереди").foregroundStyle(.secondary)
        case .processing(let fraction):
            HStack(spacing: 7) {
                ProgressView(value: fraction)
                    .tint(cyan)
                    .frame(width: 72)
                    .accessibilityLabel("Ход обработки фото")
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
            }
        case .completed(_, let alternativeFormat):
            let title = alternativeFormat.map { "Сохранено в \($0.label)" } ?? "Готово"
            Label(title, systemImage: "checkmark.circle.fill").foregroundStyle(lime)
        case .failed(let error):
            Label("Ошибка", systemImage: "exclamationmark.circle")
                .foregroundStyle(rose)
                .help(error)
                .accessibilityLabel("Ошибка. \(error)")
        case .cancelled:
            Text("Отменено").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var footer: some View {
        if queue.isRunning {
            let processed = queue.entries.reduce(0.0) { completed, entry in
                switch entry.status {
                case .completed, .failed: completed + 1
                case .processing(let fraction): completed + fraction
                case .waiting, .cancelled: completed
                }
            }
            ProgressView(value: processed, total: Double(max(queue.entries.count, 1))) {
                Text(queue.isCancelling ? "Останавливаем обработку…" : "Обработка пакета")
                    .font(.callout.weight(.semibold))
            }
            .tint(cyan)
        } else if queue.outputFolder != nil {
            let counts = queue.entries.reduce(into: (completed: 0, converted: 0, failed: 0, cancelled: 0)) { counts, entry in
                switch entry.status {
                case .completed(_, let alternativeFormat):
                    counts.completed += 1
                    if alternativeFormat != nil { counts.converted += 1 }
                case .failed: counts.failed += 1
                case .cancelled: counts.cancelled += 1
                case .waiting, .processing: break
                }
            }
            HStack(spacing: 12) {
                Text("Сохранено \(counts.completed) из \(queue.entries.count)").foregroundStyle(lime)
                if counts.converted > 0 { Text("В PNG: \(counts.converted)").foregroundStyle(.secondary) }
                if counts.failed > 0 { Text("Ошибок: \(counts.failed)").foregroundStyle(rose) }
                if counts.cancelled > 0 { Text("Отменено: \(counts.cancelled)").foregroundStyle(.secondary) }
            }
            .font(.callout.weight(.semibold))
        }
        HStack(spacing: 9) {
            if !queue.isRunning, let folder = queue.outputFolder {
                Button {
                    NSWorkspace.shared.open(folder)
                } label: {
                    Label("Открыть папку", systemImage: "folder").padding(.horizontal, 10)
                }
                .buttonStyle(NeonButton(accent: cyan, prominent: false, height: 34))
                .help(folder.path)
                .disabled(isPicking)
            }
            Spacer(minLength: 0)
            if queue.isRunning {
                Button(action: queue.cancel) {
                    Label("Остановить", systemImage: "stop.fill").padding(.horizontal, 10)
                }
                .buttonStyle(NeonButton(accent: rose, prominent: false, height: 34))
                .disabled(queue.isCancelling)
                .help("Уже сохранённые фотографии останутся в папке.")
            } else {
                Button {
                    dismiss()
                } label: {
                    Text("Закрыть").padding(.horizontal, 10)
                }
                .buttonStyle(NeonButton(accent: .secondary, prominent: false, height: 34))
                .keyboardShortcut(.cancelAction)
                .disabled(isPicking)
                if queue.canResume {
                    Button(action: chooseOutputFolder) {
                        Text("Начать заново…").padding(.horizontal, 11)
                    }
                    .buttonStyle(NeonButton(accent: cyan, prominent: false, height: 34))
                    .disabled(isPicking || settings.models.isEmpty)
                    .help("Начинает обработку всех выбранных фото в новой папке.")
                    Button(action: queue.resume) {
                        Label("Продолжить", systemImage: "play.fill").padding(.horizontal, 11)
                    }
                    .buttonStyle(NeonButton(accent: lime, prominent: true, height: 34))
                    .disabled(isPicking)
                    .help("Продолжает тот же пакет с прежними настройками и в той же папке.")
                } else {
                    Button(action: chooseOutputFolder) {
                        Label("Запустить обработку", systemImage: "play.fill").padding(.horizontal, 11)
                    }
                    .buttonStyle(NeonButton(accent: lime, prominent: true, height: 34))
                    .disabled(!queue.canRun || isPicking || settings.models.isEmpty)
                }
            }
        }
    }

    private func choosePhotos() {
        let picker = NSOpenPanel()
        picker.title = "Добавить фото в очередь"
        picker.prompt = "Добавить"
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.directoryURL = queue.entries.last?.url.deletingLastPathComponent()
        present(picker) { queue.add($0) }
    }

    private func chooseOutputFolder() {
        let picker = NSOpenPanel()
        picker.title = "Куда сохранить обработанный пакет"
        picker.message = "Приложение создаст новую папку внутри выбранной."
        picker.prompt = "Выбрать папку"
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.directoryURL = queue.outputFolder?.deletingLastPathComponent()
        present(picker) { urls in
            guard let folder = urls.first else { return }
            queue.start(in: folder, settings: settings, format: format, quality: jpegQuality)
        }
    }

    private func present(_ picker: NSOpenPanel, didChoose: @escaping ([URL]) -> Void) {
        guard !isPicking else { return }
        isPicking = true
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            Task { @MainActor in
                isPicking = false
                if response == .OK { didChoose(picker.urls) }
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, !window.isSheet, window.attachedSheet == nil {
            picker.beginSheetModal(for: window, completionHandler: completion)
        } else {
            picker.begin(completionHandler: completion)
        }
    }
}
