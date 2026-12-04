#!/usr/bin/env python3
"""Test-only FFmpeg launcher. Limit the first raw FIFO to half rate until recovery."""
import os
import sys
import time
from pathlib import Path

args = sys.argv[1:]
video_arg = args.index("-i") + 1
width, height = map(int, args[args.index("-video_size") + 1].split("x"))
fps = int(args[args.index("-framerate") + 1])
frame_bytes = width * height * 3 // 2  # The live FIFO contains packed NV12.
folder = Path(__file__).parent
read_fd, write_fd = os.pipe()
if os.fork() == 0:
    os.close(read_fd)
    try:
        with open(args[video_arg], "rb") as video, os.fdopen(write_fd, "wb", buffering=0) as sink:
            next_read = time.monotonic()
            while True:
                if not (folder / "full-speed").exists():
                    time.sleep(max(0, next_read - time.monotonic()))
                    next_read = time.monotonic() + 2 / fps
                frame = video.read(frame_bytes)
                if len(frame) < frame_bytes:
                    break
                view = memoryview(frame)
                while view:
                    view = view[sink.write(view):]
    except BrokenPipeError:
        pass
    os._exit(0)

os.close(write_fd)
os.dup2(read_fd, 0)
os.close(read_fd)
args[video_arg] = "pipe:0"
os.execv(folder / "engine", ["ffmpeg", *args])
