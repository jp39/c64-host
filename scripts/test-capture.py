#!/usr/bin/env python3
"""Exercise the capture socket against a built VICE core (about 32 seconds)."""

import argparse
import io
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import time
import wave
import zlib

from paths import test_arguments
from capture import capture, read_exact


def response(connection):
    length = struct.unpack(">I", read_exact(connection, 4))[0]
    assert 0 < length <= 16384
    metadata = json.loads(read_exact(connection, length))
    image = read_exact(connection, (metadata.get("image") or {}).get(
        "byte_length", 0
    ))
    sound = read_exact(connection, (metadata.get("audio") or {}).get(
        "byte_length", 0
    ))
    return metadata, image, sound


def connect(path):
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    connection.settimeout(4)
    connection.connect(str(path))
    return connection


def png_rows(data, info):
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    offset = 8
    compressed = bytearray()
    while offset < len(data):
        length = struct.unpack_from(">I", data, offset)[0]
        kind = data[offset + 4:offset + 8]
        body = data[offset + 8:offset + 8 + length]
        checksum = struct.unpack_from(">I", data, offset + 8 + length)[0]
        assert zlib.crc32(kind + body) == checksum
        if kind == b"IHDR":
            width, height, *rest = struct.unpack(">IIBBBBB", body)
            assert (width, height) == (info["width"], info["height"])
            assert rest == [8, 2, 0, 0, 0]
        if kind == b"IDAT":
            compressed.extend(body)
        offset += 12 + length
    assert offset == len(data)
    rows = zlib.decompress(compressed)
    stride = 1 + info["width"] * 3
    assert len(rows) == stride * info["height"]
    assert all(rows[y * stride] == 0 for y in range(info["height"]))
    return rows


def check_audio(data, info):
    with wave.open(io.BytesIO(data)) as wav:
        assert wav.getnchannels() == info["channels"] == 2
        assert wav.getsampwidth() == 2
        assert wav.getframerate() == info["sample_rate"] == 48000
        assert wav.getnframes() == info["frames"]
        samples = wav.readframes(wav.getnframes())
    assert len(data) == info["byte_length"] == 44 + len(samples)
    assert info["end_ns"] - info["start_ns"] == info["duration_ns"]
    return max(abs(value[0]) for value in struct.iter_unpack("<h", samples))


def run(muted):
    root = Path(__file__).resolve().parents[1]
    output = Path(tempfile.mkdtemp(prefix="c64-capture-"))
    path = output / "host.sock"
    command = [
        str(root / "zig-out/bin/c64-host"), *test_arguments(),
        "--socket", str(path),
        "--disks", str(output / "software"),
        "--storage-disks", str(output / "storage"),
        "--script", "examples/demo.json",
        "--seconds", "45",
        "--output", str(output / "host"),
        "--save-dir", str(output / "saves"),
        "--system-dir", str(output / "system"),
    ]
    if muted:
        command.append("--mute")
    environment = dict(os.environ, SDL_VIDEODRIVER="dummy",
                       SDL_AUDIODRIVER="dummy")
    started = time.monotonic()
    with (output / "host.log").open("w") as log:
        process = subprocess.Popen(command, cwd=root, env=environment,
                                   stdout=log, stderr=log)
        try:
            while not path.exists():
                assert process.poll() is None, "Host exited during startup"
                assert time.monotonic() - started < 10, "No socket appeared"
                time.sleep(0.01)

            # A pre-existing socket must never be removed to start a host.
            collision = subprocess.run(command, cwd=root, env=environment,
                                       stdout=log, stderr=log, timeout=5)
            assert collision.returncode != 0
            assert path.exists()

            early, image, sound = capture(path, audio_ms=5000, request_id=1)
            png_rows(image, early["image"])
            check_audio(sound, early["audio"])
            assert early["audio"]["frames"] < 5 * 48000
            (output / "early.png").write_bytes(image)

            # Strict parsing, limits, and fragmented stream reads.
            invalid = [
                (b"{broken}\n", "InvalidRequest"),
                (b'{"id":2,"op":"peek"}\n', "InvalidRequest"),
                (b'{"op":"observe"}\n', "InvalidRequest"),
                (b'{"id":2,"op":"listen","audio_ms":-1}\n',
                 "InvalidRequest"),
                (b'{"id":2,"op":"listen","audio_ms":1.5}\n',
                 "InvalidRequest"),
                (b'{"id":2,"op":"listen","audio_ms":5001}\n',
                 "InvalidAudioWindow"),
                (b'{"id":2,"op":"listen","audio_ms":0}\n',
                 "InvalidAudioWindow"),
                (b'{"id":2,"op":"observe","version":2}\n',
                 "UnsupportedVersion"),
                (b'{"id":2,"op":"observe","path":"/tmp/x"}\n',
                 "InvalidRequest"),
                (b'{"id":2,"op":"observe","history_ms":0,"frames":2}\n',
                 "InvalidHistoryWindow"),
                (b'{"id":2,"op":"observe","history_ms":1000}\n',
                 "InvalidHistoryWindow"),
                (b'{"id":2,"op":"observe","history_ms":1000,"frames":17}\n',
                 "InvalidHistoryWindow"),
                (b'{"id":2,"op":"observe","history_ms":1000,"frames":2,'
                 b'"audio_ms":1000}\n', "InvalidHistoryWindow"),
                (b'{"id":2,"op":"type","text":"' + b"x" * 1024 +
                 b'"}\n', "RequestTooLarge"),
                (b"x" * 65536, "RequestTooLarge"),
            ]
            for payload, expected in invalid:
                with connect(path) as connection:
                    connection.sendall(payload)
                    metadata, png, wav = response(connection)
                    assert not metadata["ok"]
                    assert metadata["error"] == expected, metadata
                    assert not png and not wav

            with connect(path) as connection:
                connection.sendall(b'{"id":3,')
                time.sleep(0.01)
                connection.sendall(b'"op":"observe"}\n')
                metadata, image, sound = response(connection)
                assert metadata["id"] == 3 and metadata["ok"]
                assert not sound
                png_rows(image, metadata["image"])

            # Idle clients and clients refusing the large response expire.
            # Sequence growth proves core frames advance during both stalls.
            previous = metadata["image"]["sequence"]
            for slow_reader in (False, True):
                with connect(path) as stalled:
                    if slow_reader:
                        stalled.setsockopt(socket.SOL_SOCKET,
                                           socket.SO_RCVBUF, 4096)
                        stalled.sendall(
                            b'{"id":4,"op":"observe","audio_ms":5000}\n'
                        )
                    current, _, _ = capture(path)
                    assert current["image"]["sequence"] - previous >= 70
                    previous = current["image"]["sequence"]

            with connect(path) as disconnected:
                disconnected.sendall(
                    b'{"id":5,"op":"observe","audio_ms":5000}\n'
                )
            capture(path)  # No SIGPIPE or broken-client shutdown.

            # Wait for the scenario to finish typing RUN and emit SID audio.
            time.sleep(max(0, 31 - (time.monotonic() - started)))
            combined, image, sound = capture(path, audio_ms=3000)
            late_rows = png_rows(image, combined["image"])
            assert late_rows != png_rows(
                (output / "early.png").read_bytes(), early["image"]
            )
            assert check_audio(sound, combined["audio"]) > 0
            assert combined["audio"]["frames"] == 3 * 48000
            assert combined["image"]["captured_ns"] <= combined["snapshot_ns"]
            assert combined["audio"]["end_ns"] <= combined["snapshot_ns"]
            (output / "screen.png").write_bytes(image)
            (output / "audio.wav").write_bytes(sound)
            (output / "metadata.json").write_text(
                json.dumps(combined, indent=2) + "\n", encoding="utf-8"
            )

            # Exercise the multi-PNG wire path, not just ring selection.
            history, images, sound = capture(
                path, history_ms=10000, frames=16, audio=True
            )
            window = history["history"]
            assert len(images) == window["returned_frames"] == 16
            assert not window["partial"]
            assert history["image"] is None
            assert window["requested_ms"] == 10000
            infos = history["images"]
            for image, info in zip(images, infos):
                png_rows(image, info)
            for before, after in zip(infos, infos[1:]):
                assert before["captured_ns"] < after["captured_ns"]
                assert before["sequence"] < after["sequence"]
            assert infos[-1]["captured_ns"] <= history["snapshot_ns"]
            assert infos[-1]["captured_ns"] - infos[0]["captured_ns"] > 9e9
            assert check_audio(sound, history["audio"]) > 0
            assert history["audio"]["start_ns"] >= window["start_ns"]
            assert history["audio"]["end_ns"] <= window["end_ns"]

            audio_only, image, sound = capture(path, listen=True,
                                               audio_ms=5000)
            assert audio_only["image"] is None and not image
            assert audio_only["audio"]["frames"] == 5 * 48000
            assert check_audio(sound, audio_only["audio"]) > 0

            # Shutdown must interrupt an idle socket poll, not wait 2 seconds.
            with connect(path):
                time.sleep(0.05)
                stopped = time.monotonic()
                process.terminate()
                assert process.wait(timeout=3) == 0
                assert time.monotonic() - stopped < 1.5
            assert not path.exists()
            metrics = json.loads((output / "host/metrics.json").read_text())
            assert metrics["audio_muted"] == muted
            assert metrics["effective_fps"] > 48
            print(f"PASS: muted={muted}; {output}")
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mute", action="store_true")
    run(parser.parse_args().mute)
