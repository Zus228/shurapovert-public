# Сторонние компоненты

Лицензии приложены в `Resources/RealESRGAN/Licenses` и `Third-Party-Licenses`. Таблица связывает их с компонентами универсального помощника `Runtime/realesrgan-ncnn-vulkan`.

| Компонент | Источник | Уведомление |
| --- | --- | --- |
| Обёртка Real-ESRGAN ncnn Vulkan 0.2.0 | [37026f49824c5cf84062e7c6a5dd71445dcf610f](https://github.com/xinntao/Real-ESRGAN-ncnn-vulkan/tree/37026f49824c5cf84062e7c6a5dd71445dcf610f) | `LICENSE-ncnn-vulkan-wrapper.txt` |
| Real-ESRGAN | [v0.2.5.0](https://github.com/xinntao/Real-ESRGAN/releases/tag/v0.2.5.0) | `LICENSE-Real-ESRGAN.txt` |
| ncnn | [6125c9f47cd14b589de0521350668cf9d3d37e3c](https://github.com/Tencent/ncnn/tree/6125c9f47cd14b589de0521350668cf9d3d37e3c) | `LICENSE-ncnn.txt` |
| libwebp | [8ea81561d2fdd382da60f57958741a7c23a18eb6](https://github.com/webmproject/libwebp/tree/8ea81561d2fdd382da60f57958741a7c23a18eb6) | `LICENSE-libwebp.txt`, `PATENTS-libwebp.txt` |
| MoltenVK 1.1.1 в Vulkan SDK 1.2.162.0 | [LunarG](https://www.lunarg.com/new-vulkan-sdks-now-support-ray-tracing/), [v1.1.1](https://github.com/KhronosGroup/MoltenVK/tree/v1.1.1) | `LICENSE-MoltenVK.txt` |
| LLVM OpenMP 11.0.0 | [llvmorg-11.0.0](https://github.com/llvm/llvm-project/tree/llvmorg-11.0.0/openmp) | `LICENSE-OpenMP.txt` |
| glslang | [ревизия MoltenVK](https://github.com/KhronosGroup/glslang/tree/c594de23cdd790d64ad5f9c8b059baae0ee2941d), [ревизия ncnn](https://github.com/nihui/glslang/tree/4afd69177258d0636f78d2c4efb823ab6382a187) | `Third-Party-Licenses/LICENSE-glslang.txt` |
| cereal | [51cbda5f30e56c801c07fe3d3aba5d7fb9e6cca4](https://github.com/USCiLab/cereal/tree/51cbda5f30e56c801c07fe3d3aba5d7fb9e6cca4) | `Third-Party-Licenses/LICENSE-cereal.txt` |
| SPIRV-Tools | [ревизия MoltenVK](https://github.com/KhronosGroup/SPIRV-Tools/tree/b27b1afd12d05bf238ac7368bb49de73cd620a8e), [ревизия ncnn](https://github.com/KhronosGroup/SPIRV-Tools/tree/b812fd634ea5ff307c374fb2b6340169f7db8b16) | `Third-Party-Licenses/LICENSE-SPIRV-Tools.txt` |
| SPIRV-Cross | [762c3082ae65e43f1c4f11546a21d3f9c1317160](https://github.com/KhronosGroup/SPIRV-Cross/tree/762c3082ae65e43f1c4f11546a21d3f9c1317160) | `Third-Party-Licenses/LICENSE-SPIRV-Cross.txt` |
| SPIRV-Headers | [ревизия MoltenVK](https://github.com/KhronosGroup/SPIRV-Headers/tree/f027d53ded7e230e008d37c8b47ede7cd308e19d), [ревизия ncnn](https://github.com/KhronosGroup/SPIRV-Headers/tree/faa570afbc91ac73d594d787486bcf8f2df1ace0) | `Third-Party-Licenses/LICENSE-SPIRV-Headers.txt` |
| Vulkan-Headers | [87aaa16d4c8e1ac70f8f04acdcd46eed4bd77209](https://github.com/KhronosGroup/Vulkan-Headers/tree/87aaa16d4c8e1ac70f8f04acdcd46eed4bd77209) | `Third-Party-Licenses/LICENSE-Vulkan-Headers.txt` |
| stb_image, stb_image_write | [исходники в обёртке](https://github.com/xinntao/Real-ESRGAN-ncnn-vulkan/tree/37026f49824c5cf84062e7c6a5dd71445dcf610f/src) | `Third-Party-Licenses/LICENSE-stb.txt` |

Обёртка в этом снимке совпадает по содержимому секций обоих Mach-O срезов с помощником из официального Mac ZIP Real-ESRGAN от 24 апреля 2022 года. Подпись в приложении обновлена. [Официальный пакет](https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesrgan-ncnn-vulkan-20220424-macos.zip)

Описание моделей и ссылки на источники находятся в `model-sources.md`. Для Nomos8kSC и Nomos2 приложены атрибуции. Файлы весов поступают от авторов при первом запуске. Swift и системные фреймворки загружаются из macOS. [Лицензия Swift](https://www.swift.org/legal/license.html)
