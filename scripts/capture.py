#!/usr/bin/env python3
"""Standard-library media client for the host control socket."""

import argparse
import json
from pathlib import Path
import socket
import struct

if __package__:
    from .paths import host_paths
else:
    from paths import host_paths


class CaptureError(RuntimeError):
    pass


class RemoteError(CaptureError):
    """An explicit rejection returned by the host."""


def read_exact(connection, length):
    """Reject truncated responses rather than returning a partial image."""
    result = bytearray()
    while len(result) < length:
        part = connection.recv(min(length - len(result), 65536))
        if not part:
            raise CaptureError("Host closed an incomplete response")
        result.extend(part)
    return bytes(result)


def request(socket_path, op, *, request_id=1, **parameters):
    """One bounded request/response; never automatically retry mutations."""
    if type(request_id) is not int or not 0 <= request_id < 2**64:
        raise ValueError("request_id must be an unsigned 64-bit integer")
    message = dict(parameters, version=1, id=request_id, op=op)
    encoded = json.dumps(message).encode("utf-8") + b"\n"
    limit = 65536 if op == "commentary" else 1024
    if len(encoded) > limit:
        raise ValueError(f"Request exceeds {limit} bytes including newline")

    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(4)
        connection.connect(str(socket_path))
        connection.sendall(encoded)

        header_length = struct.unpack(">I", read_exact(connection, 4))[0]
        if not 0 < header_length <= 262144:
            raise CaptureError("Invalid response header length")
        metadata = json.loads(read_exact(connection, header_length))
        if metadata.get("version") != 1:
            raise CaptureError("Unsupported response version")
        if not metadata.get("ok"):
            raise RemoteError(metadata.get("error", "Request failed"))
        if metadata.get("id") != request_id:
            raise CaptureError("Response request ID does not match")

        # Bound allocations even if connected to a broken or foreign server.
        lengths = []
        series = metadata.get("images")
        if series is not None and (not isinstance(series, list) or
                                   not 1 <= len(series) <= 16 or
                                   metadata.get("image") is not None):
            raise CaptureError("Invalid image series")
        media = series if series is not None else [metadata.get("image")]
        for info in [*media, metadata.get("audio")]:
            length = info["byte_length"] if info is not None else 0
            if type(length) is not int or not 0 <= length <= 32 * 1024**2:
                raise CaptureError("Invalid payload length")
            lengths.append(length)
        if sum(lengths) > 32 * 1024**2:
            raise CaptureError("Response exceeds the client size limit")
        images = [read_exact(connection, n) for n in lengths[:-1]]
        image = images if series is not None else images[0]
        sound = read_exact(connection, lengths[-1])
        if connection.recv(1):
            raise CaptureError("Unexpected trailing response bytes")
        return metadata, image, sound


def capture(socket_path, *, audio_ms=None, listen=False, request_id=1,
            history_ms=None, frames=None, audio=False):
    """Return metadata, PNG bytes (or a history list), and WAV bytes."""
    parameters = {}
    if history_ms is not None or frames is not None or audio:
        if (listen or audio_ms is not None or
                type(history_ms) is not int or not 1 <= history_ms <= 30000 or
                type(frames) is not int or not 1 <= frames <= 16):
            raise ValueError("History needs 1..30000 ms and 1..16 frames")
        parameters.update(history_ms=history_ms, frames=frames, audio=audio)
    if audio_ms is not None:
        if type(audio_ms) is not int or not 0 <= audio_ms <= 5000:
            raise ValueError("audio_ms must be an integer from 0 to 5000")
        if listen and audio_ms == 0:
            raise ValueError("listen requires a positive audio window")
        parameters["audio_ms"] = audio_ms
    return request(socket_path, "listen" if listen else "observe",
                   request_id=request_id, **parameters)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    paths = host_paths()
    parser.add_argument("--socket", default=str(paths["socket"]))
    parser.add_argument("--output", type=Path,
                        default=paths["state"] / "captures/live")
    parser.add_argument("--audio-ms", type=int)
    parser.add_argument("--listen", action="store_true", help="Audio only")
    parser.add_argument("--history-ms", type=int)
    parser.add_argument("--frames", type=int)
    parser.add_argument("--audio", action="store_true",
                        help="Include sound for the same history window")
    args = parser.parse_args()

    metadata, image, sound = capture(
        args.socket, audio_ms=args.audio_ms, listen=args.listen,
        history_ms=args.history_ms, frames=args.frames, audio=args.audio
    )
    args.output.mkdir(parents=True, exist_ok=True)
    if isinstance(image, list):
        for i, png in enumerate(image):
            (args.output / f"frame-{i + 1:02d}.png").write_bytes(png)
    elif image:
        (args.output / "screen.png").write_bytes(image)
    if sound:
        (args.output / "audio.wav").write_bytes(sound)
    (args.output / "metadata.json").write_text(
        json.dumps(metadata, indent=2) + "\n", encoding="utf-8"
    )
    print(json.dumps(metadata, indent=2))


if __name__ == "__main__":
    main()
