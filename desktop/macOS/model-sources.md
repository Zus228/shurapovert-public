# Источники моделей «Шураповёрта» для Mac 1.6.2

При первом запуске приложение скачивает исходные файлы по URL из этой таблицы. Для локальной установки сложите их в одну папку под указанными именами либо выберите папку с полным набором `.bin` и `.param` из оригинальной версии 1.6.2. Приложение проверит SHA‑256 архивов и десяти файлов моделей. Из ZIP читаются только ожидаемые данные моделей. Фотографии обрабатываются локально.

| Имя исходного файла | SHA‑256 | Загрузка |
| --- | --- | --- |
| `realesrgan-ncnn-vulkan-20220424-macos.zip` | `e0ad05580abfeb25f8d8fb55aaf7bedf552c375b5b4d9bd3c8d59764d2cc333a` | [Real-ESRGAN v0.2.5.0](https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesrgan-ncnn-vulkan-20220424-macos.zip) |
| `RealESRGAN-ncnn-vulkan-20210725-windows.zip` | `f82983f42bf6a4b15b9effdb26794499ada120daed5b8654d6d1fa5295dde9af` | [Real-ESRGAN v0.1.1](https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.1/RealESRGAN-ncnn-vulkan-20210725-windows.zip) |
| `4xNomos8kSC.bin` | `da16e3880d87b177b7c6b659bbd880f8a101b868eb9ebc08d69eaa6d3edc4517` | [NCNN-веса из коммита автора](https://raw.githubusercontent.com/upscayl/custom-models/e8b59db9b4ccfc38ab9e335c2929d0ac110017c5/models/4xNomos8kSC.bin) |
| `4xNomos8kSC.param` | `4576ed5c2fc5fa250d3c3d585ef02248f26abdfc1867088078f501fe71e5d61e` | [NCNN-граф из коммита автора](https://raw.githubusercontent.com/upscayl/custom-models/e8b59db9b4ccfc38ab9e335c2929d0ac110017c5/models/4xNomos8kSC.param) |
| `4xNomos2_otf_esrgan_fp16.bin` | `04c482c8b0baf87918994972824a14d1a68fbb4ebc834adada7888e1fd1ffeb1` | [NCNN-веса из выпуска автора](https://github.com/Phhofm/models/releases/download/4xNomos2_otf_esrgan/4xNomos2_otf_esrgan_fp16.bin) |

Точный граф Nomos2 берётся из первого ZIP как `realesrgan-x4plus.param`. Из второго ZIP извлекается пара `realesrnet-x4plus`. Эти данные подходят движку Mac. Лицензии и атрибуция доступны в `Шураповерт.app/Contents/Resources/RealESRGAN/Licenses`. Тексты лицензий исходных проектов и происхождение весов указаны раздельно.

Локальное приложение использует ту же универсальную версию движка NCNN Vulkan, что и оригинальная сборка 1.6.2. Движок происходит из [официального релиза](https://github.com/xinntao/Real-ESRGAN/releases/tag/v0.2.5.0), основной [проект движка](https://github.com/xinntao/Real-ESRGAN-ncnn-vulkan) использует MIT. С бинарником распространяются лицензии ncnn, MoltenVK, OpenMP LLVM и libwebp с патентным уведомлением. Цветовое оформление ссылается на Upscayl. Демонстрационное изображение создано для проекта в OpenAI ImageGen.
