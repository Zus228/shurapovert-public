import argparse
import copy
import hashlib
import shutil
import zipfile
from pathlib import Path, PurePosixPath


def checksum(stream):
    state = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b''):
        state.update(chunk)
    return state.digest()


def main():
    parser = argparse.ArgumentParser(description="Prepare the Windows package with an OS shader compiler and Chromium FFmpeg")
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--ffmpeg-archive", type=Path)
    arguments = parser.parse_args()
    replacement = None
    if arguments.ffmpeg_archive:
        with arguments.ffmpeg_archive.open("rb") as archive:
            if checksum(archive).hex() != "9d1cf2881a823921da686b1796d3be7689c4d11b534a715dac954fb61fac2c52":
                raise ValueError("Expected the official ffmpeg-v45.3.3-win32-x64.zip")
            with zipfile.ZipFile(archive) as release:
                replacement = release.read("ffmpeg.dll")
                if hashlib.sha256(replacement).hexdigest() != "8496b7330a9d4a14b33c791d5b1d583514f98a3cd5443385254039f5523d22dc":
                    raise ValueError("Unexpected official Chromium FFmpeg DLL hash")
    with zipfile.ZipFile(arguments.source) as source:
        removed = [item for item in source.infolist() if PurePosixPath(item.filename).name.lower() == "d3dcompiler_47.dll"]
        if len(removed) != 1 or len(PurePosixPath(removed[0].filename).parts) != 2:
            raise ValueError("Expected exactly one app-local d3dcompiler_47.dll")
        ffmpeg_path = str(PurePosixPath(removed[0].filename).with_name("ffmpeg.dll"))
        source.getinfo(ffmpeg_path)
        with zipfile.ZipFile(arguments.output, "x", compression=zipfile.ZIP_DEFLATED) as output:
            for item in source.infolist():
                if item.filename == removed[0].filename:
                    continue
                output_item = copy.copy(item)
                if replacement is not None and item.filename == ffmpeg_path:
                    output.writestr(output_item, replacement)
                    continue
                if item.is_dir():
                    output.writestr(output_item, b"")
                    continue
                with source.open(item) as input_file, output.open(output_item, "w") as output_file:
                    shutil.copyfileobj(input_file, output_file, length=1024 * 1024)
    with zipfile.ZipFile(arguments.output) as output, zipfile.ZipFile(arguments.source) as source:
        assert set(source.namelist()) - set(output.namelist()) == {removed[0].filename}
        assert set(output.namelist()) <= set(source.namelist())
        for name in output.namelist():
            if name.endswith('/'):
                continue
            if replacement is not None and name == ffmpeg_path:
                assert output.read(name) == replacement
                continue
            with source.open(name) as old, output.open(name) as new:
                assert checksum(old) == checksum(new), name


if __name__ == "__main__":
    main()
