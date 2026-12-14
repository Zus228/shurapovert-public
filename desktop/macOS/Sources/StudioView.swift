import AppKit
import SwiftUI
import UniformTypeIdentifiers

private let ink = Color(red: 0.048, green: 0.040, blue: 0.073)
private let panel = Color(red: 0.080, green: 0.065, blue: 0.116)
private let field = Color(red: 0.110, green: 0.091, blue: 0.157)
private let line = Color(red: 0.229, green: 0.185, blue: 0.297)
private let quiet = Color(red: 0.64, green: 0.60, blue: 0.70)
private let bright = Color(red: 0.92, green: 0.90, blue: 0.96)
private let acid = Color(red: 0.884, green: 1.0, blue: 0.25)
private let pink = Color(red: 1.0, green: 0.26, blue: 0.67)
private let cyan = Color(red: 0.36, green: 0.92, blue: 1.0)

struct StudioView: View {
    @ObservedObject var studio: Studio
    @StateObject private var photoQueue = PhotoQueue()
    @State private var isDropTarget = false
    @State private var showsOtherModels = false
    private let icon = resourceImage("AppIcon")
    private let wordmark = resourceImage("Wordmark")

    var body: some View {
        VStack(spacing: 0) {
            header
            if studio.modelSetup != .ready { modelSetupBanner }
            HStack(alignment: .top, spacing: 14) {
                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                inspector
                    .frame(width: 320)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .foregroundStyle(bright)
        .background {
            ZStack(alignment: .topLeading) {
                ink
                RadialGradient(colors: [pink.opacity(0.13), .clear], center: .topLeading, startRadius: 10, endRadius: 535)
                RadialGradient(colors: [Color(red: 0.24, green: 0.14, blue: 0.48).opacity(0.27), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 490)
            }
            .ignoresSafeArea()
        }
        .alert("Не удалось завершить действие", isPresented: Binding(
            get: { studio.errorMessage != nil },
            set: { if !$0 { studio.errorMessage = nil } }
        )) {
            Button("Закрыть", role: .cancel) { studio.errorMessage = nil }
        } message: {
            Text(studio.errorMessage ?? "")
        }
        .sheet(isPresented: $studio.showsPhotoQueue) {
            PhotoQueueView(queue: photoQueue, settings: studio.settings, format: studio.format,
                           jpegQuality: studio.jpegQuality / 100)
                .interactiveDismissDisabled(photoQueue.isRunning)
        }
    }

    private var modelSetupBanner: some View {
        HStack(spacing: 12) {
            if studio.modelSetup.isRunning {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "arrow.down.circle").foregroundStyle(pink)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Подготовка нейросетей").font(.callout.bold())
                switch studio.modelSetup {
                case .checking:
                    Text("Проверяем локальные файлы. При первом запуске загрузка займёт около 214 МБ.")
                case .loading(let label, let finished, let total):
                    Text(finished < total
                         ? "\(label) · источник \(finished + 1) из \(total). После установки модели доступны офлайн."
                         : "Сверяем контрольные суммы пяти моделей…")
                case .stopped(let message):
                    Text(message + " Пока можно работать с Lanczos.")
                case .ready:
                    EmptyView()
                }
            }
            .foregroundStyle(bright)
            .font(.caption)
            Spacer()
            if studio.modelSetup.isRunning {
                Button("Остановить", action: studio.stopModelSetup)
                    .buttonStyle(NeonButton(accent: pink, prominent: false, height: 30))
            } else {
                Button("Выбрать папку", action: studio.chooseModelFiles)
                    .buttonStyle(NeonButton(accent: cyan, prominent: false, height: 30))
                Button("Повторить") { studio.startModelSetup() }
                    .buttonStyle(NeonButton(accent: acid, prominent: true, height: 30))
            }
        }
        .padding(12)
        .background(field)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var header: some View {
        HStack(spacing: 9) {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
                    .frame(width: 45, height: 45)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let wordmark {
                    Image(nsImage: wordmark).resizable().scaledToFit()
                        .frame(width: 230, height: 30, alignment: .leading)
                        .accessibilityLabel("Шураповерт")
                } else {
                    Text("ШУРАПОВЕРТ")
                        .font(.system(size: 30, weight: .black, design: .monospaced))
                        .italic()
                        .tracking(-2)
                        .foregroundStyle(acid)
                        .accessibilityLabel("Шураповерт")
                }
                Text("Увеличение изображений")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(1.35)
                    .foregroundStyle(quiet)
            }
            Spacer(minLength: 16)
            Button { studio.showsPhotoQueue = true } label: {
                Label("Пакетная обработка", systemImage: "photo.on.rectangle.angled")
                    .padding(.horizontal, 13)
            }
            .buttonStyle(NeonButton(accent: pink, prominent: false, height: 37))
            .disabled(studio.isBusy || !studio.canUseSelectedModels)
            Button { studio.pasteImage() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clipboard")
                    Text("Вставить фото")
                    Text("⌘V").font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(cyan.opacity(0.75))
                }
                .padding(.horizontal, 13)
            }
            .buttonStyle(NeonButton(accent: cyan, prominent: false, height: 37))
            .disabled(studio.isSaving)
            Button(action: studio.chooseImage) {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                    Text("Открыть фото")
                    Text("⌘O").font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(acid.opacity(0.65))
                }
                .padding(.horizontal, 13)
            }
            .buttonStyle(NeonButton(accent: acid, prominent: false, height: 37))
            .disabled(studio.isSaving)
        }
        .frame(height: 63)
        .padding(.leading, 79)
        .padding(.trailing, 16)
        .background(ink.opacity(0.35))
        .overlay(alignment: .bottom) {
            Rectangle().fill(
                LinearGradient(colors: [pink.opacity(0.82), pink.opacity(0.35), line, cyan.opacity(0.55)],
                               startPoint: .leading, endPoint: .trailing)
            )
            .frame(height: 1)
        }
    }

    private var preview: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "viewfinder").foregroundStyle(pink)
                    Text("Предпросмотр").lineLimit(1)
                }
                .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    ForEach(PreviewMode.allCases, id: \.self) { mode in
                        let selected = studio.original != nil && studio.availableMode == mode
                        Button { studio.mode = mode } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 11, weight: selected ? .bold : .medium))
                                .foregroundStyle(selected ? acid : quiet)
                                .padding(.horizontal, 9)
                                .frame(height: 26)
                                .background(selected ? acid.opacity(0.105) : .clear, in: CutCorner(size: 4))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(studio.original == nil || (mode != .original && studio.result == nil))
                        .opacity(studio.result == nil && mode != .original ? 0.5 : 1)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(ink.opacity(0.70), in: CutCorner(size: 5))
                .overlay { CutCorner(size: 5).strokeBorder(line.opacity(0.8), lineWidth: 1) }
                HStack(spacing: 3) {
                    zoomControl("minus", label: "Отдалить", disabled: studio.zoom <= 1) { studio.changeZoom(by: 0.8) }
                    Button {
                        studio.zoom = 1
                    } label: {
                        Text(studio.zoom == 1 ? "Вписать" : "\(Int((studio.zoom * 100).rounded()))%")
                            .monospacedDigit()
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .frame(width: 52, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(cyan)
                    .help("Вписать в холст (⌘0)")
                    zoomControl("plus", label: "Приблизить", disabled: studio.zoom >= 4) { studio.changeZoom(by: 1.25) }
                }
                .disabled(studio.original == nil)
            }
            .padding(.horizontal, 12)
            .frame(height: 49)

            if studio.resultOptions.count > 1, let selectedResult = studio.activeResult {
                Divider()
                Picker("Показать результат", selection: Binding(
                    get: { studio.activeResult ?? selectedResult },
                    set: { studio.selectResult($0) }
                )) {
                    ForEach(studio.resultOptions) { selection in
                        Text(selection.title).tag(selection)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(studio.isBusy)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Rectangle().fill(line).frame(height: 1)
            Group {
                if let original = studio.original {
                    ComparisonCanvas(original: original, result: studio.result, mode: studio.availableMode,
                                     zoom: studio.zoom, split: $studio.split, imageName: studio.imageName)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 37, weight: .light))
                            .foregroundStyle(pink)
                        Text("Перетащите фото сюда")
                            .font(.system(size: 21, weight: .bold))
                        Button(action: studio.chooseImage) {
                            Text("Выбрать файл").padding(.horizontal, 18)
                        }
                        .buttonStyle(NeonButton(accent: acid, prominent: false, height: 34))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { GridBackdrop() }
                }
            }
            .overlay {
                if isDropTarget {
                    ZStack {
                        ink.opacity(0.85)
                        CutCorner(size: 10).strokeBorder(acid, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                            .padding(14)
                        Label("Отпустите, чтобы открыть фото", systemImage: "arrow.down.to.line")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(acid)
                    }
                    .allowsHitTesting(false)
                }
            }
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTarget) { providers in
                guard !studio.isSaving, let item = providers.first else { return false }
                _ = item.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in studio.open(url) }
                }
                return true
            }

            Rectangle().fill(line).frame(height: 1)
            previewStatus
        }
        .background(panel, in: CutCorner(size: 11))
        .clipShape(CutCorner(size: 11))
        .overlay { CutCorner(size: 11).strokeBorder(line, lineWidth: 1).allowsHitTesting(false) }
    }

    private var previewStatus: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo")
                .foregroundStyle(cyan)
                .accessibilityHidden(true)
            Text(studio.original == nil ? "Откройте или перетащите фото" : studio.imageName)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.middle)
            if let image = studio.original {
                Text("\(image.width) × \(image.height)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(quiet)
                    .fixedSize()
            }
            if studio.isDemo {
                Text("Пример")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(pink)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(pink.opacity(0.12), in: CutCorner(size: 3))
            }
            Spacer(minLength: 6)
            if studio.isOpening {
                ProgressView().controlSize(.small)
                Text("Открываю…").foregroundStyle(cyan)
            } else if studio.result != nil && !studio.resultIsCurrent {
                Text("Результат нужно обновить")
                    .foregroundStyle(pink)
                    .fixedSize()
            } else if let saved = studio.savedURL {
                Button(action: studio.revealSavedFile) {
                    Label("Показать в Finder", systemImage: "checkmark.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(acid)
                .fixedSize()
                .help(saved.path)
            } else if let size = studio.renderedSize {
                Text("\(size.width) × \(size.height) на выходе")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(acid)
                    .fixedSize()
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 13)
        .frame(height: 38)
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3").foregroundStyle(pink)
                Text("Настройки").font(.system(size: 14, weight: .bold))
                Spacer()
                Button {
                    studio.settings = ProcessingSettings()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 29, height: 29)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(quiet)
                .help("Сбросить параметры обработки")
                .accessibilityLabel("Сбросить параметры обработки")
                .disabled(studio.isBusy)
            }
            .padding(.horizontal, 14)
            .frame(height: 49)
            Rectangle().fill(line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    modelAndScale
                    Rectangle().fill(line).frame(height: 1)
                    detailControls
                    Rectangle().fill(line).frame(height: 1)
                    exportControls
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
            }
            .scrollIndicators(.hidden)
            .disabled(studio.isBusy)
            Rectangle().fill(line).frame(height: 1)
            actions
        }
        .background(panel, in: CutCorner(size: 11))
        .clipShape(CutCorner(size: 11))
        .overlay { CutCorner(size: 11).strokeBorder(line, lineWidth: 1).allowsHitTesting(false) }
    }

    private var modelAndScale: some View {
        let usesNeuralModel = !studio.settings.models.isDisjoint(with: UpscaleModel.neuralModels)
        let otherNeuralModels = UpscaleModel.neuralModels.filter { !UpscaleModel.photoModels.contains($0) }
        let selectedOtherModels = (otherNeuralModels + [.lanczos]).filter(studio.settings.models.contains).count

        return VStack(alignment: .leading, spacing: 8) {
            InspectorHeading(title: "Увеличение", icon: "arrow.up.left.and.arrow.down.right")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(UpscaleModel.photoModels) { model in
                    modelCheckbox(model)
                }
                Divider()
                DisclosureGroup(isExpanded: $showsOtherModels) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(otherNeuralModels) { model in
                            modelCheckbox(model)
                        }
                        modelCheckbox(.lanczos)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                } label: {
                    HStack(spacing: 5) {
                        Text("Подключить другие нейронки")
                            .font(.system(size: 11, weight: .semibold))
                        if selectedOtherModels > 0 {
                            Text("Выбрано \(selectedOtherModels)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(acid)
                        }
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(field, in: CutCorner(size: 5))
            .overlay { CutCorner(size: 5).strokeBorder(line, lineWidth: 1).allowsHitTesting(false) }
            Text(studio.settings.models.contains(.lanczos)
                 ? "Масштабирование без нейросетей."
                 : "При выборе нескольких моделей приложение собирает общий результат.")
                .font(.system(size: 10))
                .foregroundStyle(quiet)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Итоговый масштаб")
                    .font(.system(size: 11, weight: .medium))
                    .accessibilityHidden(true)
                Picker("Итоговый масштаб", selection: Binding(
                    get: { studio.settings.outputScale },
                    set: { studio.settings.selectOutputScale($0) }
                )) {
                    ForEach(ProcessingSettings.outputScales, id: \.self) { multiplier in
                        Text("\(multiplier)×").tag(multiplier)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 2)
            if studio.settings.supportsSecondPass {
                Toggle(isOn: $studio.settings.doublePass) {
                    Text("Второй проход").font(.system(size: 12, weight: .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(acid)
                .help(usesNeuralModel
                      ? "Запускает ещё один проход каждой выбранной модели. Итоговый размер файла задаётся масштабом."
                      : "Выполняет масштабирование Lanczos в два этапа. Итоговый размер файла задаётся масштабом.")
                if !studio.settings.doublePass, studio.settings.outputScale > 4, usesNeuralModel {
                    Text("Один проход ИИ, затем масштабирование Lanczos до \(studio.settings.outputScale)×")
                        .font(.system(size: 10))
                        .foregroundStyle(quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let original = studio.original {
                let target = ImagePipeline.targetSize(for: original, settings: studio.settings)
                HStack(spacing: 6) {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                    Text("На выходе").foregroundStyle(quiet)
                    Spacer()
                    Text("\(target.width) × \(target.height) px")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(acid)
                .padding(.horizontal, 9)
                .frame(height: 27)
                .background(acid.opacity(0.075), in: CutCorner(size: 4))
                if let error = studio.sizeError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(pink)
                        .fixedSize(horizontal: false, vertical: true)
                } else if studio.requiresTiledExport {
                    Text("Предпросмотр уменьшен. Файл сохранится в полном размере.")
                        .font(.system(size: 10))
                        .foregroundStyle(quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func modelCheckbox(_ model: UpscaleModel) -> some View {
        Toggle(isOn: Binding(
            get: { studio.settings.models.contains(model) },
            set: { studio.setModel(model, selected: $0) }
        )) {
            Text(model == .lanczos ? "Lanczos · без ИИ" : model.title)
                .font(.system(size: 12, weight: .semibold))
        }
        .toggleStyle(.checkbox)
        .tint(acid)
        .help(model.detail)
    }

    private var detailControls: some View {
        let usesNeuralModel = !studio.settings.models.isDisjoint(with: UpscaleModel.neuralModels)

        return VStack(alignment: .leading, spacing: 8) {
            InspectorHeading(title: "Детализация", icon: "circle.lefthalf.filled")
            Toggle(isOn: $studio.settings.extraDetail) {
                Text("Усиленная детализация ИИ").font(.system(size: 12, weight: .medium))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(cyan)
            .disabled(!usesNeuralModel)
            .help("Первый проход каждой модели проверяет повороты и отражения. Обработка занимает больше времени.")
            Toggle(isOn: $studio.settings.preserveTexture) {
                Text("Сохранить фактуру").font(.system(size: 12, weight: .medium))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(cyan)
            .disabled(!usesNeuralModel)
            .help("Возвращает оттенки исходного фото там, где ИИ сильнее их изменил, и смягчает искусственные контуры. На полупрозрачных участках коррекция слабее.")
            ValueSlider(title: "Шумоподавление", value: $studio.settings.noise, range: 0...100, accent: cyan,
                        valueLabel: "\(Int(studio.settings.noise))")
            ValueSlider(title: "Резкость", value: $studio.settings.sharpness, range: 0...100, accent: cyan,
                        valueLabel: "\(Int(studio.settings.sharpness))")
            ValueSlider(title: "Насыщенность", value: $studio.settings.saturation, range: -100...100, accent: pink,
                        valueLabel: studio.settings.saturation > 0 ? "+\(Int(studio.settings.saturation))" : "\(Int(studio.settings.saturation))")
        }
    }

    private var exportControls: some View {
        let formats = studio.availableExportFormats
        return VStack(alignment: .leading, spacing: 8) {
            InspectorHeading(title: "Экспорт", icon: "square.and.arrow.up")
            HStack(spacing: 4) {
                ForEach(OutputFormat.allCases) { format in
                    let selected = studio.format == format
                    let available = formats.contains(format)
                    Button { studio.format = format } label: {
                        Text(format.label)
                            .font(.system(size: 11, weight: selected ? .bold : .medium, design: .monospaced))
                            .frame(maxWidth: .infinity)
                            .frame(height: 23)
                            .background(selected ? cyan.opacity(0.13) : .clear, in: CutCorner(size: 3))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selected ? cyan : quiet)
                    .disabled(!available)
                    .opacity(available ? 1 : 0.4)
                    .help(available ? format.label : "Формат недоступен для этого размера")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3)
            .background(ink.opacity(0.50), in: CutCorner(size: 5))
            .overlay { CutCorner(size: 5).strokeBorder(line, lineWidth: 1) }
            if studio.format == .jpeg {
                ValueSlider(title: "Качество JPEG", value: $studio.jpegQuality, range: 10...100, accent: cyan,
                            valueLabel: "\(Int(studio.jpegQuality))%")
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 7) {
            if studio.isWorking {
                HStack {
                    Text(studio.isWritingTiledExport ? "Сохраняю полный размер…"
                         : studio.workingPhase?.title ?? "Подготовка изображения…")
                    Spacer()
                    Text("\(Int((studio.progress * 100).rounded()))%")
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(acid)
                ProgressView(value: studio.progress).tint(acid)
                Button(action: studio.cancel) {
                    Label("Отменить", systemImage: "xmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(NeonButton(accent: pink, prominent: false, height: 39))
            } else {
                Button(action: studio.render) {
                    HStack {
                        Image(systemName: "sparkle")
                        Text(studio.result != nil && !studio.resultIsCurrent ? "Обновить результат" : "Увеличить фото")
                        Spacer()
                        Text("⌘↵")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .opacity(0.65)
                    }
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(NeonButton(accent: acid, prominent: true, height: 40))
                .disabled(!studio.canRender)
            }
            Button(action: studio.export) {
                HStack {
                    Image(systemName: "square.and.arrow.down")
                    Text(studio.isSaving || studio.isWritingTiledExport
                         ? "Сохранение…" : "Сохранить \(studio.format.label)")
                    Spacer()
                    Text("⌘S")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .opacity(0.7)
                }
                .padding(.horizontal, 13)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(NeonButton(accent: cyan, prominent: false, height: 34))
            .disabled(!studio.canExport)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(ink.opacity(0.25))
    }

    private func zoomControl(_ icon: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 23, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? quiet.opacity(0.55) : bright)
        .help(label)
        .accessibilityLabel(label)
        .disabled(disabled)
    }
}

private struct ComparisonCanvas: View {
    let original: CGImage
    let result: CGImage?
    let mode: PreviewMode
    let zoom: Double
    @Binding var split: Double
    let imageName: String
    @State private var dragStart: Double?
    @State private var pan = CGSize.zero
    @GestureState private var translation = CGSize.zero

    var body: some View {
        GeometryReader { canvas in
            let aspect = CGFloat(original.width) / CGFloat(original.height)
            let geometry = PreviewGeometry(viewport: canvas.size, aspect: aspect, zoom: zoom)
            let image = geometry.imageFrame(pan: pan, translation: translation)
            let intersection = image.intersection(CGRect(origin: .zero, size: canvas.size))
            let visible = intersection.isNull ? .zero : intersection
            let dividerX = visible.minX + visible.width * split
            let visibleOriginalWidth = min(image.width, max(0, dividerX - image.minX))

            GridBackdrop()
                .frame(width: canvas.size.width, height: canvas.size.height)
                .overlay {
                    layers(size: image.size, originalWidth: visibleOriginalWidth)
                        .position(x: image.midX, y: image.midY)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($translation) { event, state, _ in state = event.translation }
                    .onEnded { event in
                        pan = geometry.updatedPan(pan, translation: event.translation)
                    })
                .overlay {
                    if mode == .compare, result != nil, visible.width > 0 {
                        divider(at: dividerX, in: visible)
                    }
                }
                .overlay(alignment: .top) {
                    if result != nil {
                        HStack {
                            if mode != .result {
                                CanvasTag(title: mode == .compare ? "ДО" : "ОРИГИНАЛ", accent: pink)
                            }
                            Spacer()
                            if mode != .original {
                                CanvasTag(title: mode == .compare ? "ПОСЛЕ" : "РЕЗУЛЬТАТ", accent: acid)
                            }
                        }
                        .padding(13)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .clipped()
        }
        .onChange(of: zoom) { _, value in if value == 1 { pan = .zero } }
        .onChange(of: imageName) { _, _ in pan = .zero }
    }

    private func layers(size: CGSize, originalWidth: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            if mode == .original || result == nil {
                photo(original, size: size)
            } else if let result {
                photo(result, size: size)
                if mode == .compare {
                    photo(original, size: size)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: originalWidth)
                        }
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay { Rectangle().strokeBorder(pink.opacity(0.31), lineWidth: 1) }
        .shadow(color: .black.opacity(0.5), radius: 10)
    }

    private func divider(at x: CGFloat, in visible: CGRect) -> some View {
        let inset = min(20, visible.width / 2)
        let handleX = min(visible.maxX - inset, max(visible.minX + inset, x))

        return ZStack {
            Rectangle()
                .fill(acid)
                .frame(width: 2, height: visible.height)
                .shadow(color: acid.opacity(0.8), radius: 5)
                .position(x: x, y: visible.midY)
                .allowsHitTesting(false)
            ZStack {
                CutCorner(size: 7).fill(acid)
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(ink)
            }
            .frame(width: 38, height: 32)
            .frame(width: 40, height: max(32, visible.height))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { event in
                    if dragStart == nil { dragStart = split }
                    split = min(1, max(0, (dragStart ?? split) + event.translation.width / visible.width))
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityLabel("Разделитель до и после")
            .accessibilityValue("\(Int(split * 100)) процентов")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: split = min(1, split + 0.05)
                case .decrement: split = max(0, split - 0.05)
                @unknown default: break
                }
            }
            .position(x: handleX, y: visible.midY)
        }
    }

    private func photo(_ image: CGImage, size: CGSize) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: size.width, height: size.height)
            .background(ink)
    }
}

private struct PreviewGeometry {
    let viewport: CGSize
    let image: CGSize

    init(viewport: CGSize, aspect: CGFloat, zoom: Double) {
        self.viewport = viewport
        let width = min(max(1, viewport.width - 30), max(1, viewport.height - 30) * aspect) * zoom
        image = CGSize(width: width, height: width / aspect)
    }

    func imageFrame(pan: CGSize, translation: CGSize) -> CGRect {
        let center = offset(pan, translation: translation)
        return CGRect(x: (viewport.width - image.width) / 2 + center.width,
                      y: (viewport.height - image.height) / 2 + center.height,
                      width: image.width, height: image.height)
    }

    func updatedPan(_ pan: CGSize, translation: CGSize) -> CGSize {
        let center = offset(pan, translation: translation)
        return CGSize(width: center.width / image.width, height: center.height / image.height)
    }

    private func offset(_ pan: CGSize, translation: CGSize) -> CGSize {
        func adjusted(_ value: CGFloat, movement: CGFloat, image: CGFloat, viewport: CGFloat) -> CGFloat {
            let limit = max(0, (image - viewport) / 2)
            let start = min(limit, max(-limit, value * image))
            return min(limit, max(-limit, start + movement))
        }
        return CGSize(
            width: adjusted(pan.width, movement: translation.width, image: image.width, viewport: viewport.width),
            height: adjusted(pan.height, movement: translation.height, image: image.height, viewport: viewport.height)
        )
    }
}

private struct GridBackdrop: View {
    var body: some View {
        ZStack {
            ink
            Canvas { context, size in
                var grid = Path()
                for x in stride(from: 0.0, through: size.width, by: 24) {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in stride(from: 0.0, through: size.height, by: 24) {
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(line.opacity(0.42)), lineWidth: 1)
            }
            RadialGradient(colors: [Color.clear, ink.opacity(0.62)], center: .center, startRadius: 50, endRadius: 510)
        }
        .accessibilityHidden(true)
    }
}

private struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let accent: Color
    let valueLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(title).font(.system(size: 11, weight: .medium))
                Spacer()
                Text(valueLabel)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(accent)
                    .monospacedDigit()
            }
            Group {
                if range.upperBound - range.lowerBound <= 4 {
                    Slider(value: $value, in: range, step: 1) { Text(title) }
                } else {
                    Slider(value: Binding(get: { value }, set: { value = $0.rounded() }), in: range) { Text(title) }
                }
            }
            .labelsHidden()
            .tint(accent)
            .controlSize(.small)
            .accessibilityValue(valueLabel)
        }
    }
}

private struct InspectorHeading: View {
    let title: String
    let icon: String

    var body: some View {
        Label(title, systemImage: icon)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(pink)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct CanvasTag: View {
    let title: String
    let accent: Color

    var body: some View {
        Text(title)
            .font(.system(size: 10, weight: .black, design: .monospaced))
            .tracking(1.25)
            .foregroundStyle(accent)
            .padding(.horizontal, 9)
            .frame(height: 23)
            .background(ink.opacity(0.92), in: CutCorner(size: 5))
            .overlay { CutCorner(size: 5).strokeBorder(accent.opacity(0.55), lineWidth: 1) }
    }
}

struct NeonButton: ButtonStyle {
    let accent: Color
    let prominent: Bool
    let height: CGFloat
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: prominent ? .bold : .semibold))
            .foregroundStyle(prominent ? ink : accent)
            .frame(height: height)
            .background(
                accent.opacity(prominent ? (configuration.isPressed ? 0.8 : 1) : (configuration.isPressed ? 0.2 : 0.07)),
                in: CutCorner(size: 8)
            )
            .overlay { CutCorner(size: 8).strokeBorder(accent.opacity(prominent ? 0.7 : 0.5), lineWidth: 1) }
            .contentShape(CutCorner(size: 8))
            .opacity(enabled ? 1 : 0.38)
    }
}

private struct CutCorner: InsettableShape {
    let size: CGFloat
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let area = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let cut = max(0, min(size, area.width / 2, area.height / 2))
        var path = Path()
        path.move(to: CGPoint(x: area.minX + cut, y: area.minY))
        path.addLine(to: CGPoint(x: area.maxX, y: area.minY))
        path.addLine(to: CGPoint(x: area.maxX, y: area.maxY - cut))
        path.addLine(to: CGPoint(x: area.maxX - cut, y: area.maxY))
        path.addLine(to: CGPoint(x: area.minX, y: area.maxY))
        path.addLine(to: CGPoint(x: area.minX, y: area.minY + cut))
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> CutCorner {
        CutCorner(size: size, insetAmount: insetAmount + amount)
    }
}

private func resourceImage(_ name: String) -> NSImage? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
    return NSImage(contentsOf: url)
}
