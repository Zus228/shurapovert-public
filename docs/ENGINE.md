# Browser inference engine

This edition runs Real-ESRGAN general-x4v3, an SRVGG network with 1,213,296 parameters, through ONNX Runtime Web 1.31.1. The locally reconstructed ONNX model interpolates the official general and weak-denoise checkpoints with coefficients 0.5/0.5, matching the upstream DNI default. It is a float32 opset17 conversion, not a retrained or quantized model. Native inference is 4×; the 2× option downsamples each processed tile's valid core. The downloadable applications have their own engines and model choices.

All image inference runs in a dedicated browser Web Worker using single-threaded WebAssembly SIMD. There is no photo upload, server inference, external API or CDN. The server serves the application, weight-free graph template and runtime assets, including approximately 3.8 MB of compressed WASM. The first run imports two verified upstream checkpoints, approximately 9.8 MB in total, or the original verified ONNX. The largest asset is served as a static gzip file and unpacked by the browser to the original runtime bytes. First loading depends on the connection; processing time depends on the user's device and image size. Large images can take several minutes, particularly on phones. No SharedArrayBuffer, COOP or COEP is required.

## First run

`model-from-checkpoints.js` reads fixed byte offsets from two SHA-256-pinned upstream checkpoints. It reads float32 values directly without evaluating their pickle metadata. `model-setup/graph-map.json` maps those bytes into the original graph. `model-setup/graph.onnx.gz` contains no trained parameter values. The reconstructed model is accepted only if its SHA-256 equals the website model. It is cached in IndexedDB when available. Use the first-run links to download the checkpoints from the official release. GitHub's release download origin does not grant browser CORS access for this application.

## Host contract

Fetch `engine-worker.js` from the application's capability base. Create a classic Blob worker with `self.ASSET_BASE = <JSON-encoded absolute package URL ending in />;` prepended. Each runtime asset is fetched with CORS and omitted credentials. Downloads show byte-based progress and retry one transient failure per file. Each attempt times out after 30 seconds with no incoming bytes. Import the JS bundle from a local Blob URL; set `ort.env.wasm.wasmPaths = {mjs: <module Blob URL>}` and supply the fetched WASM as `ort.env.wasm.wasmBinary`. Use `ort.env.wasm.numThreads = 1`, `ort.env.wasm.proxy = false`, and the `wasm` execution provider. Revoke Blob URLs during cleanup.

This transport works in the portal's opaque sandboxed iframe, whose capability responses allow origin `null`. The CSP permits Blob scripts/workers and `wasm-unsafe-eval` for compilation. JavaScript `unsafe-eval` is not required, and the official runtime files are unmodified. Do not grant the application same-origin access to the portal. WebGPU is not required or bundled.

Keep the original canvas on the host and transfer a copy of its RGBA buffer. Send `{type:'run',id,pixels,width,height,scale,denoise,sharpness,saturation,model}`, with `model` a verified local Blob. `pixels` is a transferable `ArrayBuffer` of width × height × 4 straight RGBA bytes; `scale` is 2 or 4. Optional filters: denoise 0–100 (default 0), sharpness 0–100 (default 0), saturation 0–200 (default 100). The model's fixed DNI setting is separate from the optional denoise slider. Non-number or nonfinite settings are rejected; finite values are clamped.

The engine accepts up to 4,000,000 input pixels and 32,000,000 output pixels, with output edges no larger than 8192 pixels. The host uses the same dimensions for phones and computers. Large outputs are encoded losslessly in the worker as PNG, with a reduced preview sent separately. On mobile or narrow windows large outputs use PNG to avoid a second full-size canvas; on desktop other formats can be attempted on demand. The host also checks the 30 MiB compressed input file limit. The same size rules apply to pasted images; inputs are not silently reduced to fit.

Messages:

- `{type:'progress',id,value,stage}` with monotonic `value` from 0 to 1.
- `{type:'done',id,pixels,width,height,backend}` with a transferred result buffer.
- `{type:'error',id,message}` displayed to the user with retry available.

There is no interpolation-only fallback on model/runtime failure. Terminate the worker to cancel immediately, including while WASM inference is executing. A posted cancel message alone cannot interrupt synchronous WASM. Reuse the initialized worker after a successful run. Terminate it on cancellation, worker failure or pagehide to release runtime memory. Concurrent requests in a worker are rejected.

## Pixels and bounded memory

The model input is float32 RGB NCHW `[1,3,H,W]` normalized to 0..1. Output is `[1,3,4H,4W]`; values can fall outside 0..1, so conversion clamps and rounds to bytes. The network has 34 successive 3×3 convolution layers before pixel shuffle. Inference uses 128-pixel core tiles with 34 input pixels of context, clipped at actual image borders. Copy only the valid core from the model result. No blending across tiles is needed.

At 2×, downsample the valid 4× core for each tile before stitching. Never allocate a full-image 4× intermediate for a 2× request. Only one padded tile's tensors and the requested output RGBA buffer are retained. Dispose input and output tensors after each tile. Transfer the final output buffer to the host rather than cloning it.

RGB is straight/unassociated as returned by canvas ImageData. Alpha is resized and preserved; fully transparent result pixels are zeroed. This model is not an alpha-matting network, and partial transparency can show normal model edge/color changes. Optional denoise runs before the model; sharpness and saturation run after it. Filters retain alpha and use neighboring rows consistently across tile boundaries.

## Provenance and licensing

- `onnxruntime-web` 1.31.1: MIT. Exactly matching, unmodified official files `ort.wasm.min.js`, `ort-wasm-simd-threaded.mjs` and `ort-wasm-simd-threaded.wasm` are bundled, with the WASM losslessly transported in `.wasm.gz`. The npm tarball's registry SHA512 integrity was verified before extraction.
- Real-ESRGAN official release v0.2.5.0 checkpoints: BSD-3-Clause, Xintao Wang. The model is converted to ONNX using the architecture at commit `a4abfb2979a7bbff3f69f58f58ae324608821e27`. Checkpoint hashes, interpolation coefficients, conversion versions, tensor contracts and output hash are in `model-provenance.json`.
- Complete upstream license texts and ONNX Runtime third-party notices are in `licenses/`. The ONNX Runtime notices cover several upstream build configurations and are retained unchanged. BasicSR's license is included as upstream model/tooling attribution; the browser package does not ship or run BasicSR, PyTorch or a Python interpreter.

`vendor-manifest.json` records SHA256 and size for the bundled runtime, weight-free graph, license and provenance files. There are no vendor patches.

## Validation scope

The conversion was compared with PyTorch on dynamic input shapes. The maximum absolute output error for the tested photograph was below 0.000006. Native ONNX tiled inference with the full receptive-field context matched whole-image inference exactly.

A separate real-browser fixture reproduced the production opaque iframe, CSP and CORS contract without JavaScript `unsafe-eval`. On the same 300×168 photo, ONNX Runtime Web produced 1200×672 output. A complete pass took about 8.6 seconds; six 128-pixel core tiles with context took about 13.9 seconds on the tested desktop. Every tiled float matched full inference exactly. These measurements describe one desktop and do not guarantee phone performance. Application UI, cancellation, clipboard, mobile layout and deployment checks are separate from this engine fixture.

Primary references:

- https://onnxruntime.ai/docs/tutorials/web/deploy.html
- https://onnxruntime.ai/docs/tutorials/web/env-flags-and-session-options.html
- https://github.com/microsoft/onnxruntime/tree/v1.31.1
- https://github.com/xinntao/Real-ESRGAN
