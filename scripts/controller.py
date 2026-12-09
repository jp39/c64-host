"""Controller SDK without model providers, shell tools, or auto retries."""

import json
import time
import uuid

if __package__:
    from .capture import CaptureError, RemoteError, capture, request
    from .paths import host_paths
else:
    from capture import CaptureError, RemoteError, capture, request
    from paths import host_paths


def _text_cell(code):
    if 0x20 <= code <= 0x7e:
        return True
    return (code in (0x00a3, 0x03c0, 0x2190, 0x2191, 0x2713) or
            0x2500 <= code <= 0x259f or 0x25cb <= code <= 0x25ff or
            0x2660 <= code <= 0x2666 or 0x1fb00 <= code <= 0x1fbff)


class CommandUncertain(RuntimeError):
    """The command may have executed; query its ID before making decisions."""

    def __init__(self, command_id):
        self.command_id = command_id
        super().__init__(f"Outcome uncertain for command {command_id}")


class Controller:
    def __init__(self, socket_path=None):
        self.socket_path = socket_path if socket_path is not None else str(
            host_paths()["socket"])
        self.request_id = 0

    def _request(self, op, **parameters):
        self.request_id += 1
        return request(self.socket_path, op, request_id=self.request_id,
                       **parameters)[0]

    def observe(self, audio_ms=0):
        self.request_id += 1
        return capture(self.socket_path, audio_ms=audio_ms,
                       request_id=self.request_id)

    def screen_text(self):
        """Read Unicode text and symbols, exactly 40 cells per row."""
        reply = self._request("screen_text")
        text = reply.get("screen_text")
        if not isinstance(text, dict):
            raise CaptureError("Missing host text grid")
        if text.get("encoding") != "unicode":
            raise CaptureError("Host lacks Unicode text; save work and "
                               "restart with a new build")
        rows = text.get("rows")
        if (not isinstance(rows, list) or len(rows) != 25 or
                not all(isinstance(row, str) and len(row) == 40 and
                        all(_text_cell(ord(ch)) for ch in row)
                        for row in rows)):
            raise CaptureError("Invalid host text grid")
        return reply

    def listen(self, audio_ms=3000):
        self.request_id += 1
        return capture(self.socket_path, audio_ms=audio_ms, listen=True,
                       request_id=self.request_id)

    def disks(self):
        return self._request("list_disks")["disks"]

    def status(self):
        return self._request("status")["state"]

    def command_status(self, command_id):
        return self._request("command_status", command_id=command_id)

    def command(self, op, *, wait=True, command_id=None, **parameters):
        token = command_id or uuid.uuid4().hex
        try:
            receipt = self._request(op, command_id=token, **parameters)
        except RemoteError:
            raise  # Explicit rejection, not an ambiguous transport failure.
        except (OSError, CaptureError, json.JSONDecodeError) as error:
            raise CommandUncertain(token) from error
        if not wait:
            return receipt
        try:
            return self.wait_applied(token)
        except RemoteError:
            raise
        except (OSError, CaptureError, json.JSONDecodeError) as error:
            raise CommandUncertain(token) from error

    def wait_applied(self, command_id, timeout=5):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            receipt = self.command_status(command_id)
            outcome = receipt["command"]
            if outcome["status"] == "failed":
                if outcome["error"] == "LabelPersistenceUncertain":
                    raise CommandUncertain(command_id)
                raise RemoteError(outcome["error"])
            if outcome["status"] == "applied":
                return receipt
            time.sleep(0.02)
        raise CommandUncertain(command_id)

    def wait_typing(self, timeout=90):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if not self.status()["typing"]:
                return
            time.sleep(0.04)
        raise TimeoutError("Typing did not finish; inspect or cancel it")

    def type(self, text, *, wait=True):
        receipt = self.command("type", text=text, wait=wait)
        if wait:
            self.wait_typing()
        return receipt

    def keys(self, *, down=(), up=(), duration_ms=1000, release_all=False):
        parameters = dict(down=list(down), up=list(up),
                          release_all=release_all)
        if down:
            parameters["duration_ms"] = duration_ms
        return self.command("keys", **parameters)

    def joystick(self, port, buttons=(), *, duration_ms=1000):
        parameters = dict(port=port, buttons=list(buttons))
        if buttons:
            parameters["duration_ms"] = duration_ms
        return self.command("joystick", **parameters)

    def insert_disk(self, disk_id, *, readonly=False):
        return self.command("insert_disk", disk_id=disk_id, readonly=readonly)

    def label_disk(self, disk_id, label):
        return self.command("label_disk", disk_id=disk_id, label=label)

    def eject_disk(self):
        return self.command("eject_disk")

    def select_drive(self, drive):
        return self.command("select_drive", drive=drive)

    def set_sid_mode(self, mode):
        return self.command("set_sid_mode", mode=mode)

    def reset(self):
        return self.command("reset")
