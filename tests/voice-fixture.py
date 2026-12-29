#!/usr/bin/python3 -IB
"""In-memory audio and recognizer stand-ins for the private IBus test session."""

import json
import os
from pathlib import Path
import sys
import time

root = Path(os.environ["NOVA_VOICE_FIXTURE"])


def reply(**fields):
    print(json.dumps(fields, ensure_ascii=False), flush=True)


if Path(sys.argv[0]).name != "nova-voice-engine":
    clip = root / "test.pcm"
    if clip.is_file():
        os.write(1, clip.read_bytes())
    else:
        os.write(1, bytes(3200 * 4))
    (root / "listening").touch()
    while True:
        os.write(1, bytes(640 * 4))
        time.sleep(0.04)
else:
    reply(ready=True)
    while line := sys.stdin.buffer.readline():
        request = json.loads(line)
        if "samples" in request:
            assert len(sys.stdin.buffer.read(request["samples"] * 4)) == request["samples"] * 4
            assert request["custom"] == "星语 词块"
            (root / "inference").touch()
            time.sleep(0.25)
            reply(raw="星雨输入法")
        elif "semantic" in request:
            assert request["semantic"]["custom"] == "星语 词块"
            reply(useAlt=True, text="星语输入法")
        elif "polish" in request:
            assert request["polish"]["final"]
            reply(text="".join(request["polish"]["parts"]) + "。")
        else:
            raise ValueError(request)
