# Шураповёрт для macOS и Windows

Увеличивайте фотографии и иллюстрации на своём компьютере. Сравнивайте результат с оригиналом и сохраняйте его в PNG, JPEG или TIFF.

## [Скачать для Mac](https://github.com/Zus228/shurapovert-public/releases/download/shurapovert-macos-1.6.2-preview.1/Shurapovert-macOS-1.6.2.zip) · [Скачать для Windows](https://github.com/Zus228/shurapovert-public/releases/download/shurapovert-windows-1.0.1-preview.1/Shurapovert-Windows-1.0.1.zip)

**Предварительные выпуски**

- **Mac 1.6.2 · ZIP, 13,4 МБ.** macOS 14 и новее, Apple Silicon и Intel. Пять моделей можно сочетать. Есть второй проход, увеличение до 32× и очередь до 50 изображений. Распакуйте архив и перенесите приложение в «Программы».
- **Windows 1.0.1 · ZIP, 163 МБ.** Windows 10 и 11, x64. Две модели для фото и иллюстраций, два прохода и Lanczos. Распакуйте архив целиком и запустите `Шураповерт.exe` из его папки.

При первом использовании ИИ приложение скачает модели и проверит SHA‑256. Для Mac это около 214 МБ, для Windows — 45,5 МБ. Можно выбрать уже скачанные файлы. После установки моделей обработка работает офлайн.

При проверке Gatekeeper заблокировал сборку для Mac без подписи Developer ID и нотариального заверения Apple. Версию для Windows проверяли только в Wine.

**Исходный код и сборка** · [Mac](desktop/macOS/) · [Windows](desktop/Windows/)

**Описание выпусков и контрольные суммы** · [Mac 1.6.2](https://github.com/Zus228/shurapovert-public/releases/tag/shurapovert-macos-1.6.2-preview.1) · [Windows 1.0.1](https://github.com/Zus228/shurapovert-public/releases/tag/shurapovert-windows-1.0.1-preview.1)

## Шураповёрт для браузера

[Открыть в браузере](https://zus228.github.io/shurapovert-public/) · [Скачать веб-версию](https://github.com/Zus228/shurapovert-public/releases/download/shurapovert-web/Shurapovert-Web.zip)

Веб-версия открывает PNG, JPEG и WebP, увеличивает фото в 2× или 4× и сохраняет результат в PNG, JPEG или WebP, если этот формат поддерживает браузер. Обработка выполняется на устройстве.

При первом запуске скачайте два файла по ссылкам в приложении и выберите их. Браузер проверит SHA‑256 обоих файлов, соберёт модель Real‑ESRGAN general‑x4v3 DNI 0.5 и сохранит её в локальном хранилище. Публичный архив содержит шаблон графа без обученных весов.

[Инструкция к веб-версии](docs/README.txt) · [Модель, лицензии и источники](docs/THIRD-PARTY-NOTICES.txt)
