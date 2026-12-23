#!/usr/bin/env python3
"""Install or restore the Russian renderer overlay for Steam Bitburner 3.0.2."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import tempfile

FILES = ("Resources/app.asar", "Info.plist")
APP = Path.home() / "Library/Application Support/Steam/steamapps/common/Bitburner/bitburner.app"
STOCK_ASAR = "7e57b0a775a26e978222107a7175560bbbcb7ac181e14182c14fbd44335e0e48"
ASSETS = ("ru-translation.js", "ru-documentation.js")
BASE = Path(__file__).resolve().parent
SOURCES = (BASE / "resources/app/dist", BASE / "ru-files/dist")
SOURCE = next((path for path in SOURCES if all((path / name).is_file() for name in ASSETS)), SOURCES[0])
BLOCK = 4 * 1024 * 1024


def digest(data):
    return hashlib.sha256(data).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def closed():
    result = subprocess.run(["/usr/bin/pgrep", "-ix", "bitburner"], capture_output=True)
    require(result.returncode == 1, "Quit Bitburner first; installer could not verify it is closed.")


def open_archive(data):
    first, header, inner, length = struct.unpack_from("<4I", data)
    require(first == 4 and inner == header - 4 and 0 <= header - 8 - length <= 3,
            "Unexpected ASAR header")
    end = 16 + length
    return json.loads(data[16:end]), data[8 + header:], digest(data[16:end])


def patch(data, plist, assets):
    require(digest(data) == STOCK_ASAR, "Unrecognized Steam ASAR build; no files changed.")
    info = plistlib.loads(plist)
    require(info.get("CFBundleIdentifier") == "com.electron.bitburner"
            and info.get("CFBundleShortVersionString") == "3.0.2", "Expected Bitburner 3.0.2.")
    tree, payload, old_header = open_archive(data)
    entry = info["ElectronAsarIntegrity"][FILES[0]]
    require(entry == {"algorithm": "SHA256", "hash": old_header}, "ASAR integrity mismatch")
    root = tree["files"]
    dist = root["dist"]["files"]
    html = root["index.html"]
    offset = int(html["offset"])
    original = payload[offset:offset + html["size"]]
    require(original.count(b"</head>") == 1, "Unexpected renderer entry point")
    additions = b"".join(f'<script defer src="dist/{name}"></script>'.encode() for name in ASSETS)
    fragments = [original.replace(b"</head>", additions + b"</head>")]
    for name in ASSETS:
        require(name not in dist and assets[name], "Invalid or already installed translation")
        fragments.append(assets[name])
    cursor = len(payload)
    for (folder, name), blob in zip([(root, "index.html")] + [(dist, n) for n in ASSETS], fragments):
        folder[name] = {"size": len(blob), "offset": str(cursor), "integrity": {
            "algorithm": "SHA256", "hash": digest(blob), "blockSize": BLOCK,
            "blocks": [digest(blob[i:i + BLOCK]) for i in range(0, len(blob), BLOCK)]}}
        cursor += len(blob)
    raw = json.dumps(tree, ensure_ascii=True, separators=(",", ":")).encode()
    pad = b"\0" * (-len(raw) % 4)
    header = struct.pack("<4I", 4, len(raw) + len(pad) + 8, len(raw) + len(pad) + 4, len(raw))
    result = b"".join([header, raw, pad, payload, *fragments])
    entry["hash"] = digest(raw)
    require(open_archive(result)[2] == entry["hash"], "Patched ASAR verification failed")
    return result, plistlib.dumps(info, fmt=plistlib.FMT_BINARY if plist.startswith(b"bplist") else plistlib.FMT_XML)


def replace(contents, originals, updates):
    with tempfile.TemporaryDirectory(prefix=".bitburner-ru-", dir=contents) as volume:
        scratch = Path(volume)
        for i, key in enumerate(FILES):
            for prefix, version in (("old", originals), ("new", updates)):
                out = scratch / f"{prefix}{i}"
                shutil.copy2(contents / key, out)
                with out.open("wb") as stream:
                    stream.write(version[i])
                    stream.flush()
                    os.fsync(stream.fileno())
        done = []
        try:
            for i, key in enumerate(FILES):
                require(digest((contents / key).read_bytes()) == digest(originals[i]),
                        "Game files changed during operation")
                os.replace(scratch / f"new{i}", contents / key)
                done.append(i)
            require(all(digest((contents / k).read_bytes()) == digest(v)
                        for k, v in zip(FILES, updates)), "Result did not verify")
        except BaseException:
            for i in reversed(done):
                os.replace(scratch / f"old{i}", contents / FILES[i])
            raise


def run(mode, app):
    app = app.parent.resolve() / app.name
    contents = app / "Contents"
    require(app.suffix.lower() == ".app" and contents.resolve() == contents, "Unexpected app path")
    require(all((contents / k).is_file() and (contents / k).resolve() == contents / k
                for k in FILES), "App resources missing or linked")
    if mode != "check":
        closed()
    current = tuple((contents / k).read_bytes() for k in FILES)
    backup = app.absolute().with_name(app.name + ".bitburner-ru-backup")
    if mode == "restore":
        require(backup.is_dir() and not backup.is_symlink(), "Backup directory missing")
        paths = [backup / Path(key).name for key in FILES] + [backup / "manifest.json"]
        require(all(p.is_file() and not p.is_symlink() for p in paths), "Backup incomplete")
        originals = tuple(p.read_bytes() for p in paths[:2])
        manifest = json.loads(paths[2].read_bytes())
        require(digest(originals[0]) == STOCK_ASAR
                and list(map(digest, originals)) == manifest["original"]
                and list(map(digest, current)) == manifest["installed"],
                "Backup does not match app; Steam may have updated it. Nothing changed.")
        replace(contents, current, originals)
        print(f"Restored original files. Backup retained at {backup}.")
        return
    assets = {name: (SOURCE / name).read_bytes() for name in ASSETS}
    updated = patch(*current, assets)
    if mode == "check":
        print("Compatible Steam Bitburner 3.0.2; no files changed.")
        return
    backup.mkdir(mode=0o700)
    for key, blob in zip(FILES, current):
        (backup / Path(key).name).write_bytes(blob)
    (backup / "manifest.json").write_text(json.dumps({
        "original": list(map(digest, current)), "installed": list(map(digest, updated))}))
    replace(contents, current, updated)
    print(f"Installed Russian renderer files. Backup: {backup}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["check", "install", "restore"])
    parser.add_argument("--app", type=Path, default=APP)
    args = parser.parse_args()
    try:
        run(args.mode, args.app)
    except (OSError, ValueError, KeyError, TypeError, struct.error) as error:
        parser.exit(1, f"Bitburner RU: {error}\n")


if __name__ == "__main__":
    main()
