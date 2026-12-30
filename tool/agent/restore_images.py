"""Restore a private, downloaded R2 mirror to a NEW isolated directory.
No cloud writes. Only aggregate counts are safe to print.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys


def require(ok):
    if not ok:
        raise ValueError("Image recovery verification failed")


def verified(root, key, folder):
    require(re.fullmatch(folder + r"/[a-f0-9]{64}", key))
    path = root / key
    require(not path.is_symlink() and path.resolve().is_relative_to(root))
    require(path.stat().st_size <= 8 * 1024 * 1024)
    body = path.read_bytes()
    require(hashlib.sha256(body).hexdigest() == path.name)
    return body


def restore_images(source, target, owner):
    """Never follow paths outside the private mirror or replace existing files."""
    source = source.resolve(strict=True)
    require(re.fullmatch(r"[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}", owner))
    state_path = source / "state.json"
    require(not state_path.is_symlink())
    state = json.loads(state_path.read_bytes())
    require(state["owner"] == owner)
    complete = state["complete"]
    pointer = complete["manifest"]
    seen = set()
    count = 0
    target = target.absolute()
    require(not target.resolve().is_relative_to(source))
    target.mkdir(mode=0o700, exist_ok=False)
    try:
        while pointer is not None:
            require(pointer not in seen)
            seen.add(pointer)
            page = json.loads(verified(source, pointer, "pages"))
            for item in page["entries"]:
                key = item["key"]
                require(key.startswith(owner + "/") and "\\" not in key and ":" not in key)
                require(not any(part in ("", ".", "..") for part in key.split("/")))
                body = verified(source, item["path"], "objects")
                require(len(body) == item["size"] and len(body) > 0)
                output = target / key
                output.parent.mkdir(parents=True, exist_ok=True)
                with output.open("xb") as out:
                    out.write(body)
                require(output.read_bytes() == body)
                count += 1
            pointer = page["previous"]
        require(0 < count == complete["count"])
    except BaseException:
        # Only our newly created, incomplete staging tree is removed.
        shutil.rmtree(target)
        raise
    return count


if __name__ == "__main__":
    try:
        os.umask(0o077)
        restored = restore_images(Path(sys.argv[1]), Path(sys.argv[2]), os.environ["OWNER_ID"])
    except Exception as error:
        sys.exit("Image recovery failed: " + type(error).__name__)
    print("Verified staged images:", restored)
