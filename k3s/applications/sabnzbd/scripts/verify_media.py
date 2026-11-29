#!/usr/bin/env python3
"""SABnzbd post-processing script: fail jobs that contain unreadable video.

A non-zero exit marks the job failed (needs "Post-processing script can flag
job as failed"), so Sonarr/Radarr blocklist the release and search again.

Fails only on positive evidence of a bad file. If the check itself cannot run
(no ffprobe, I/O error, timeout), the job passes, so a broken tool never
blocklists good releases.
"""

import json
import os
import subprocess
import sys

FFPROBE = os.environ.get("FFPROBE", "/opt/ffmpeg/ffprobe")
VIDEO_EXT = (".mkv", ".mp4", ".m4v", ".mov", ".avi", ".ts", ".m2ts", ".wmv", ".mpg", ".mpeg", ".webm")
SAMPLE_POINTS = (0.10, 0.50, 0.90)
WINDOW = 5  # seconds read at each sample point
TOLERANCE = 60  # seconds a seek may land away from the requested time
TIMEOUT = 300
ENV_ERRORS = ("input/output error", "permission denied", "no such file", "resource temporarily unavailable")


class Inconclusive(Exception):
    """The check could not be carried out."""


class Bad(Exception):
    """The file is demonstrably broken."""


def probe(*args):
    try:
        result = subprocess.run(
            [FFPROBE, "-v", "error", "-of", "json", *args],
            capture_output=True, text=True, errors="replace", timeout=TIMEOUT,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Inconclusive(str(exc)) from exc
    if result.returncode != 0:
        lines = result.stderr.strip().splitlines()
        reason = lines[-1] if lines else "no error output"
        # Negative return code: killed by a signal, e.g. out of memory.
        if result.returncode < 0 or any(e in result.stderr.lower() for e in ENV_ERRORS):
            raise Inconclusive(f"ffprobe exit {result.returncode}: {reason}")
        raise Bad(f"ffprobe cannot read it: {reason}")
    return json.loads(result.stdout)


def check(path):
    info = probe("-show_entries", "format=duration:stream=codec_type", path)
    if not any(s.get("codec_type") == "video" for s in info.get("streams", [])):
        raise Bad("no video stream")
    try:
        duration = float(info["format"]["duration"])
    except (KeyError, ValueError):
        raise Bad("no duration") from None
    if duration <= 0:
        raise Bad("zero duration")
    # Short clips cannot be sampled meaningfully.
    if duration < 2 * TOLERANCE:
        return
    start = float(probe("-show_entries", "format=start_time", path)["format"].get("start_time", 0))
    for point in SAMPLE_POINTS:
        target = start + duration * point
        data = probe(
            "-select_streams", "v:0", "-read_intervals", f"{target:.0f}%+{WINDOW}",
            "-show_entries", "packet=pts_time", path,
        )
        times = [float(p["pts_time"]) for p in data.get("packets", []) if "pts_time" in p]
        if not any(abs(t - target) <= TOLERANCE for t in times):
            raise Bad(f"no video data near {point:.0%}")


def videos(root):
    for folder, _, names in os.walk(root):
        for name in names:
            stem, ext = os.path.splitext(name.lower())
            if ext in VIDEO_EXT and "sample" not in stem:
                yield os.path.join(folder, name)


def main(argv):
    if len(argv) < 2:
        print("No job directory given; skipping check")
        return 0
    # Argument 7 is SABnzbd's post-processing status; non-zero already failed.
    if len(argv) > 7 and argv[7] != "0":
        print("Job already failed; skipping check")
        return 0
    try:
        subprocess.run([FFPROBE, "-version"], capture_output=True, check=True, timeout=30)
    except (OSError, subprocess.SubprocessError) as exc:
        print(f"WARNING: ffprobe unavailable, not checked: {exc}")
        return 0
    bad = checked = 0
    for path in videos(argv[1]):
        name = os.path.basename(path)
        try:
            check(path)
            checked += 1
            print(f"OK: {name}")
        except Bad as exc:
            bad += 1
            print(f"BAD: {name}: {exc}")
        except (Inconclusive, ValueError, KeyError) as exc:
            print(f"WARNING: could not check {name}: {exc}")
    # SABnzbd shows the last line in History.
    print(f"Media check: {checked} ok, {bad} bad")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
