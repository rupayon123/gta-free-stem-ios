"""Export original xcresult PNGs to the job log or recover a downloaded job log."""

import argparse
import base64
import hashlib
import json
import os
import re
import struct
import tempfile
import zlib
from pathlib import Path


MARKER = "GTA_QA_PNG_"
RECORD = re.compile(r"(?<!\S)" + MARKER + r"(SET|FILE|DATA|END|DONE|DIAGNOSTIC) (.*)$")
PNG = b"\x89PNG\r\n\x1a\n"
UUID_SUFFIX = re.compile(r"_\d+_[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$", re.I)


def label(value):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,99}", value):
        raise ValueError(f"Invalid run label {value!r}")
    return value


def capture_name(original):
    if not isinstance(original, str) or Path(original).name != original or Path(original).suffix.lower() != ".png":
        raise ValueError("Invalid original PNG name")
    return UUID_SUFFIX.sub("", Path(original).stem)


def check_png(data):
    if not data.startswith(PNG):
        raise ValueError("Invalid PNG signature")
    pos = len(PNG)
    image_data = False
    while pos + 12 <= len(data):
        size, kind = struct.unpack_from(">I4s", data, pos)
        end = pos + 8 + size
        if end + 4 > len(data) or zlib.crc32(memoryview(data)[pos + 4:end]) != int.from_bytes(data[end:end + 4], "big"):
            raise ValueError("Truncated or corrupt PNG chunk")
        if pos == len(PNG) and (kind != b"IHDR" or size != 13 or min(struct.unpack_from(">II", data, pos + 8)) == 0):
            raise ValueError("Invalid PNG dimensions")
        if kind == b"IDAT" and size:
            image_data = True
        pos = end + 4
        if kind == b"IEND":
            if size == 0 and pos == len(data) and image_data:
                return
            break
    raise ValueError("Missing or invalid PNG end")


def missing_names(header, names):
    required = header["required"]
    if not isinstance(required, list) or not all(isinstance(s, str) and s for s in required):
        raise ValueError("Invalid required screenshot list")
    if header["status"] not in ("complete", "diagnostic"):
        raise ValueError("Invalid screenshot set status")
    if type(header["count"]) is not int or header["count"] <= 0:
        raise ValueError("Empty or invalid screenshot set")
    missing = sorted(set(required) - names)
    if missing and header["status"] == "complete":
        raise ValueError("Missing required PNGs: " + ", ".join(missing))
    return missing


def export(args):
    groups = json.loads((args.directory / "manifest.json").read_text())
    images = [(group["testIdentifier"], item) for group in groups for item in group["attachments"]
              if item["exportedFileName"].lower().endswith(".png")]
    header = {"label": label(args.label), "count": len(images), "workflowSha": os.getenv("GITHUB_SHA"),
              "status": "diagnostic" if args.diagnostic else "complete", "required": sorted(set(args.require))}
    missing_names(header, {capture_name(item["suggestedHumanReadableName"]) for _, item in images})
    print(MARKER + "SET " + json.dumps(header))
    for index, (test, item) in enumerate(images, 1):
        filename = item["exportedFileName"]
        if Path(filename).name != filename:
            raise ValueError("Invalid exported attachment filename")
        data = (args.directory / filename).read_bytes()
        check_png(data)
        original = item["suggestedHumanReadableName"]
        name = capture_name(original)
        info = {"index": index, "test": test, "original": original, "name": name,
                "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
        print(MARKER + "FILE " + json.dumps(info))
        # Each line is independently decodable and fits comfortably in runner logs.
        for start in range(0, len(data), 3072):
            print(MARKER + "DATA " + base64.b64encode(data[start:start + 3072]).decode("ascii"))
        print(MARKER + "END " + str(index))
    end_marker = "DIAGNOSTIC " if args.diagnostic else "DONE "
    print(MARKER + end_marker + args.label, flush=True)


def recover(args):
    args.directory.mkdir(parents=True, exist_ok=True)
    header = info = None
    completed = 0
    # Expose a capture set only after its original sizes, hashes and count match.
    with tempfile.TemporaryDirectory(dir=args.directory) as temp, args.log.open(encoding="utf-8-sig") as lines:
        staging = Path(temp) / "set"
        for line in lines:
            match = RECORD.search(line.rstrip("\r\n"))
            if not match:
                continue
            kind, value = match.groups()
            if kind == "SET" and header is None:
                header = json.loads(value)
                target_root = args.directory
                if header["status"] == "diagnostic":
                    if not args.diagnostic:
                        raise ValueError("Diagnostic captures require recover --diagnostic")
                    target_root = args.directory / "diagnostics"
                    target_root.mkdir(exist_ok=True)
                target = target_root / label(header["label"])
                if target.exists():
                    raise ValueError(f"Destination already exists: {target}")
                staging.mkdir()
                records = []
            elif kind == "FILE" and header is not None and info is None:
                info = json.loads(value)
                if info["name"] != capture_name(info["original"]):
                    raise ValueError("Recorded screenshot name differs from its XCTest attachment name")
                if info["index"] != len(records) + 1:
                    raise ValueError("Out-of-sequence PNG")
                data = bytearray()
            elif kind == "DATA" and info is not None:
                data.extend(base64.b64decode(value, validate=True))
                if len(data) > info["bytes"]:
                    raise ValueError("PNG exceeds its recorded size")
            elif kind == "END" and info is not None and int(value) == info["index"]:
                if len(data) != info["bytes"] or hashlib.sha256(data).hexdigest() != info["sha256"]:
                    raise ValueError(f"PNG size or hash mismatch: {info['original']}")
                check_png(data)
                name = re.sub(r"[^A-Za-z0-9._-]", "_", info["name"])[:120]
                info["file"] = f"{info['index']:03}-{name}.png"
                (staging / info["file"]).write_bytes(data)
                records.append(info)
                info = None
            elif kind in ("DONE", "DIAGNOSTIC") and header is not None and info is None and value == header["label"]:
                expected = "DIAGNOSTIC" if header["status"] == "diagnostic" else "DONE"
                if kind != expected or len(records) != header["count"]:
                    raise ValueError("Incomplete PNG set")
                missing = missing_names(header, {capture_name(item["original"]) for item in records})
                manifest = {**header, "missing": missing, "files": records}
                (staging / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
                staging.rename(target)
                print(f"Recovered {header['status']} set of {len(records)} PNGs in {target}")
                completed += 1
                header = None
            else:
                raise ValueError(f"Unexpected PNG record: {kind}")
        if not completed or header is not None:
            raise ValueError("Missing or truncated PNG log")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True)
    emit = commands.add_parser("export", help="Read an xcresulttool export attachments directory")
    emit.add_argument("directory", type=Path)
    emit.add_argument("label", help="Unique text size and appearance label for this job")
    emit.add_argument("--require", action="append", default=[], metavar="NAME", help="Required XCTest attachment stem")
    emit.add_argument("--diagnostic", action="store_true", help="Mark images from a failed or partial test run")
    emit.set_defaults(action=export)
    read = commands.add_parser("recover", help="Reassemble screenshot sets from a plain-text job log")
    read.add_argument("log", type=Path)
    read.add_argument("directory", type=Path)
    read.add_argument("--diagnostic", action="store_true", help="Also extract diagnostic sets under diagnostics/")
    read.set_defaults(action=recover)
    options = parser.parse_args()
    options.action(options)
