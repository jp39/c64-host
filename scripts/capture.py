#!/usr/bin/env python3
"""Standard-library media client for the host control socket."""

import argparse
import json
from pathlib import Path
import socket
import struct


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
    if len(encoded) > 1024:
        raise ValueError("Request exceeds 1024 bytes including newline")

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
        for name in ("image", "audio"):
            info = metadata.get(name)
            length = info["byte_length"] if info is not None else 0
            if type(length) is not int or not 0 <= length <= 32 * 1024**2:
                raise CaptureError("Invalid payload length")
            lengths.append(length)
        if sum(lengths) > 32 * 1024**2:
            raise CaptureError("Response exceeds the client size limit")
        image = read_exact(connection, lengths[0])
        sound = read_exact(connection, lengths[1])
        if connection.recv(1):
            raise CaptureError("Unexpected trailing response bytes")
        return metadata, image, sound


def capture(socket_path, *, audio_ms=None, listen=False, request_id=1):
    """Return (metadata, PNG bytes, WAV bytes); absent payloads are b''."""
    parameters = {}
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
    parser.add_argument("--socket", default="state/host.sock")
    parser.add_argument("--output", type=Path, default=Path("captures/live"))
    parser.add_argument("--audio-ms", type=int)
    parser.add_argument("--listen", action="store_true", help="Audio only")
    args = parser.parse_args()

    metadata, image, sound = capture(
        args.socket, audio_ms=args.audio_ms, listen=args.listen
    )
    args.output.mkdir(parents=True, exist_ok=True)
    if image:
        (args.output / "screen.png").write_bytes(image)
    if sound:
        (args.output / "audio.wav").write_bytes(sound)
    (args.output / "metadata.json").write_text(
        json.dumps(metadata, indent=2) + "\n", encoding="utf-8"
    )
    print(json.dumps(metadata, indent=2))


if __name__ == "__main__":
    main()
