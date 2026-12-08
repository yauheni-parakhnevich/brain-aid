#!/usr/bin/env python3
"""Serve a finished hearingaid recording over an audio.sock-compatible socket,
at real-time pace, so teleprompter can be developed without a live call.

Usage: scripts/fake-recorder.py <recording-folder> [--dir DIR] [--seconds N]
  DIR defaults to /tmp/fake-hearingaid; point teleprompter's
  "recorderSupportDir" at it.
"""
import argparse, datetime, json, os, socket, struct, subprocess, threading, time

p = argparse.ArgumentParser()
p.add_argument("folder")
p.add_argument("--dir", default="/tmp/fake-hearingaid")
p.add_argument("--seconds", type=float, default=300)
a = p.parse_args()

def pcm(name):
    path = os.path.join(a.folder, name)
    for ext in (".m4a", ".raw.wav", ".wav"):
        if os.path.exists(path + ext):
            return subprocess.run(["ffmpeg", "-v", "error", "-t", str(a.seconds), "-i", path + ext,
                                   "-ac", "1", "-ar", "16000", "-f", "s16le", "-"],
                                  capture_output=True, check=True).stdout
    return None

tracks = [(t, d) for t, d in ((0, pcm("you")), (1, pcm("others")), (2, pcm("room"))) if d]
frame = lambda t, b: struct.pack(">BI", t, len(b)) + b
event = lambda e: frame(255, json.dumps(e).encode())

os.makedirs(a.dir, exist_ok=True)
path = os.path.join(a.dir, "audio.sock")
if os.path.exists(path): os.unlink(path)
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); srv.bind(path); srv.listen(4)
print(f"serving {a.folder} on {path} — tracks {[t for t, _ in tracks]}", flush=True)

def serve(c):
    try:
        c.sendall(event({"event": "state", "recording": False}))
        time.sleep(1)
        now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        c.sendall(event({"event": "started", "folder": a.folder, "micOnly": tracks[0][0] == 2, "startedAt": now}))
        CH, n = 3200, max(len(d) for _, d in tracks)      # 0.1 s chunks
        t0 = time.time()
        for i in range(0, n, CH):
            for t, d in tracks:
                if i < len(d): c.sendall(frame(t, d[i:i + CH]))
            time.sleep(max(0, t0 + (i + CH) / 32000 - time.time()))
        c.sendall(event({"event": "stopped", "folder": a.folder}))
        time.sleep(30)
    except (BrokenPipeError, ConnectionResetError):
        pass
    finally:
        c.close()

while True:
    c, _ = srv.accept()
    threading.Thread(target=serve, args=(c,), daemon=True).start()
