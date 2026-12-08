"""Create a weight-free graph and offsets from the pinned website model and upstream checkpoints.

The output contains graph structure and byte offsets only. All learned weights
are reconstructed by the browser after checking the stock checkpoint hashes.
"""
import argparse
from collections import defaultdict
import gzip
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import struct
from zipfile import ZipFile

import torch

CHECKPOINTS = (
    ("realesr-general-x4v3.pth", "8dc7edb9ac80ccdc30c3a5dca6616509367f05fbc184ad95b731f05bece96292"),
    ("realesr-general-wdn-x4v3.pth", "1641f8c4464b9f097c9fdda5589273713f67cf59f3d909e0bd688f0cee269dca"),
)
ONNX_SHA256 = "cd122842f30479a6cb9a98949f7d9b750891ab47d70c04cff0186db94647f265"


def read_pinned(filename, checksum):
    blob = filename.read_bytes()
    if sha256(blob).hexdigest() != checksum:
        raise ValueError(f"Unexpected SHA-256: {filename.name}")
    return blob


def varint(blob, offset):
    result = 0
    for shift in range(0, 64, 7):
        byte = blob[offset]
        offset += 1
        result |= (byte & 127) << shift
        if byte < 128:
            return result, offset
    raise ValueError("Invalid protobuf varint")


def messages(blob, begin, end, number):
    cursor = begin
    while cursor < end:
        tag, cursor = varint(blob, cursor)
        wire = tag & 7
        if wire == 0:
            _, cursor = varint(blob, cursor)
        elif wire == 1:
            cursor += 8
        elif wire == 5:
            cursor += 4
        elif wire == 2:
            size, cursor = varint(blob, cursor)
            if tag >> 3 == number:
                yield cursor, cursor + size
            cursor += size
        else:
            raise ValueError(f"Unexpected protobuf wire type {wire}")
    if cursor != end:
        raise ValueError("Unexpected protobuf field length")


def checkpoint_weights(blob):
    locations = {}
    with ZipFile(BytesIO(blob)) as archive:
        for info in archive.infolist():
            if not info.filename.startswith("archive/data/"):
                continue
            if info.compress_type != 0:
                raise ValueError("Expected uncompressed tensor storage")
            name_size, extra_size = struct.unpack_from("<HH", blob, info.header_offset + 26)
            offset = info.header_offset + 30 + name_size + extra_size
            weight = blob[offset:offset + info.file_size]
            if archive.read(info) != weight:
                raise ValueError("ZIP storage offset is incorrect")
            locations.setdefault(weight, offset)
    state = torch.load(BytesIO(blob), map_location="cpu", weights_only=True)["params"]
    by_name = {name: locations[tensor.contiguous().numpy().tobytes()] for name, tensor in state.items()}
    return state, by_name


def make_template(checkpoint_dir, source_onnx, destination):
    whole_model = read_pinned(source_onnx, ONNX_SHA256)
    upstream = [checkpoint_weights(read_pinned(checkpoint_dir / filename, checksum))
                for filename, checksum in CHECKPOINTS]
    (general, general_offsets), (weak, weak_offsets) = upstream
    if tuple(general) != tuple(weak):
        raise ValueError("Checkpoint parameters differ")
    blended = defaultdict(list)
    for key in general:
        raw = (general[key] * .5 + weak[key] * .5).contiguous().numpy().tobytes()
        blended[raw].append(key)

    graph, = messages(whole_model, 0, len(whole_model), 7)
    template = bytearray(whole_model)
    rows = []
    for initial in messages(whole_model, *graph, 5):
        (out, end), = messages(whole_model, *initial, 9)
        original = whole_model[out:end]
        key = blended[original][0]
        if len(original) % 4:
            raise ValueError("Unaligned float32 data")
        rows.append([out, general_offsets[key], weak_offsets[key], end - out])
        template[out:end] = bytes(end - out)
    if len(rows) != len(general) or sum(row[3] for row in rows) != 4_853_184:
        raise ValueError("Unexpected initializer data size")

    destination.mkdir(parents=True, exist_ok=True)
    manifest = {
        "templateSha256": sha256(template).hexdigest(),
        "modelBytes": len(template),
        "modelSha256": ONNX_SHA256,
        "offsets": rows,
    }
    (destination / "graph-map.json").write_text(json.dumps(manifest, separators=(",", ":")) + "\n")
    (destination / "graph.onnx.gz").write_bytes(gzip.compress(template, compresslevel=9, mtime=0))
    print("Weight-free graph verified:", len(rows), "float tensors.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkpoint_dir", type=Path)
    parser.add_argument("source_onnx", type=Path)
    parser.add_argument("dest", type=Path)
    opts = parser.parse_args()
    make_template(opts.checkpoint_dir, opts.source_onnx, opts.dest)
