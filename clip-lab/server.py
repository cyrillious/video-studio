#!/usr/bin/env python3
"""Clip Lab: local LUT preview + export tool for Sony S-Log3 footage.

Run:  python3 clip-lab/server.py   ->  http://localhost:5177
Needs ffmpeg/ffprobe on PATH and numpy (only for export with intensity < 100 %).
"""
import hashlib
import json
import mimetypes
import os
import re
import subprocess
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlparse

PORT = int(os.environ.get("PORT", 5177))
APP = Path(__file__).resolve().parent
ROOT = APP.parent
LUT_DIR = ROOT / "luts"
CACHE = APP / "cache"
EXPORTS = APP / "exports"
CONFIG = APP / "config.json"
for d in (CACHE, EXPORTS):
    d.mkdir(exist_ok=True)

VIDEO_EXT = {".mp4", ".mov", ".mxf", ".m4v"}
# 1 stop in S-Log3 = 261.5*log10(2) code values; ffmpeg RGB spans 876 codes (64..940)
STOP = 261.5 * 0.30103 / 876.0
WB_STEP = 0.03

state_lock = threading.Lock()
clips = {}  # id -> info dict
jobs = {}  # job id -> dict
proxy_sem = threading.Semaphore(1)
export_sem = threading.Semaphore(1)
thumb_sem = threading.Semaphore(2)


def load_config():
    if CONFIG.exists():
        return json.loads(CONFIG.read_text())
    return {"dirs": ["/Volumes/Untitled/PRIVATE/M4ROOT/CLIP"]}


def save_config(cfg):
    CONFIG.write_text(json.dumps(cfg, indent=2))


def clip_id(path):
    return hashlib.sha1(str(path).encode()).hexdigest()[:12]


def probe(path):
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-print_format", "json", "-show_format", "-show_streams", str(path)],
        capture_output=True, text=True,
    )
    data = json.loads(out.stdout or "{}")
    v = next((s for s in data.get("streams", []) if s.get("codec_type") == "video"), {})
    has_audio = any(s.get("codec_type") == "audio" for s in data.get("streams", []))
    rot = 0
    for sd in v.get("side_data_list", []) or []:
        if "rotation" in sd:
            rot = int(sd["rotation"])
    w, h = v.get("width", 0), v.get("height", 0)
    if abs(rot) % 180 == 90:
        w, h = h, w
    num, den = (v.get("r_frame_rate") or "25/1").split("/")
    gamma = None
    xml = path.with_name(path.stem + "M01.XML")
    if xml.exists():
        m = re.search(r'CaptureGammaEquation" value="([^"]+)"', xml.read_text(errors="ignore"))
        if m:
            gamma = m.group(1)
    return {
        "duration": float(data.get("format", {}).get("duration", 0) or 0),
        "width": w, "height": h, "fps": float(num) / float(den or 1),
        "codec": v.get("codec_name"), "pix_fmt": v.get("pix_fmt"),
        "gamma": gamma, "has_audio": has_audio,
    }


PROBE_CACHE = CACHE / "probe.json"
_probe_disk = json.loads(PROBE_CACHE.read_text()) if PROBE_CACHE.exists() else {}


def scan():
    from concurrent.futures import ThreadPoolExecutor
    cfg = load_config()
    files = []
    for d in cfg["dirs"]:
        p = Path(d)
        if p.is_dir():
            files += [(d, f) for f in sorted(p.iterdir())
                      if f.suffix.lower() in VIDEO_EXT and not f.name.startswith(".")]

    def info_for(item):
        d, f = item
        st = f.stat()
        key = f"{f}|{st.st_mtime}|{st.st_size}"
        meta = _probe_disk.get(key)
        if meta is None:
            meta = probe(f)
            _probe_disk[key] = meta
        cid = clip_id(f)
        return {"id": cid, "name": f.name, "path": str(f), "dir": d, "size": st.st_size,
                "mtime": st.st_mtime, **meta, "proxy": (CACHE / f"{cid}.mp4").exists()}

    with ThreadPoolExecutor(8) as ex:
        items = list(ex.map(info_for, files))
    items.sort(key=lambda c: c["mtime"], reverse=True)
    PROBE_CACHE.write_text(json.dumps(_probe_disk))
    with state_lock:
        clips.clear()
        clips.update({c["id"]: c for c in items})
    return cfg, items


def get_clip(cid):
    with state_lock:
        c = clips.get(cid)
    if not c:
        raise KeyError(cid)
    return c


# ---------- jobs ----------
def new_job(kind, cid, **extra):
    jid = uuid.uuid4().hex[:10]
    job = {"id": jid, "kind": kind, "clip": cid, "status": "queued", "progress": 0.0,
           "error": None, "started": time.time(), **extra}
    with state_lock:
        jobs[jid] = job
    return job


def run_ffmpeg(job, args, duration):
    cmd = ["ffmpeg", "-hide_banner", "-v", "error", "-y", *args, "-progress", "pipe:1", "-nostats"]
    job["status"] = "running"
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    job["_proc"] = proc
    for line in proc.stdout:
        if line.startswith("out_time_us=") and duration > 0:
            try:
                job["progress"] = min(0.999, int(line.split("=")[1]) / 1e6 / duration)
            except ValueError:
                pass
    err = proc.stderr.read()
    proc.wait()
    job.pop("_proc", None)
    if job.get("cancel"):
        job["status"] = "cancelled"
    elif proc.returncode != 0:
        job["status"] = "error"
        job["error"] = err.strip()[-800:]
    else:
        job["status"] = "done"
        job["progress"] = 1.0
    return proc.returncode == 0


FIT_1080 = "scale='if(gt(iw,ih),-2,1080)':'if(gt(iw,ih),1080,-2)'"
TAGS = "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv"


def make_proxy(job, clip):
    out = CACHE / f"{clip['id']}.mp4"
    tmp = CACHE / f"{clip['id']}.tmp.mp4"
    with proxy_sem:
        args = ["-skip_loop_filter", "all", "-i", clip["path"], "-map", "0:v:0", "-map", "0:a:0?",
                "-vf", f"{FIT_1080}:in_color_matrix=bt709:out_color_matrix=bt709:in_range=tv:out_range=tv,format=yuv420p,{TAGS}",
                "-c:v", "h264_videotoolbox", "-b:v", "24M", "-g", "12",
                "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", str(tmp)]
        if run_ffmpeg(job, args, clip["duration"]):
            tmp.replace(out)
            job["url"] = f"/media/proxy/{clip['id']}.mp4"
        else:
            tmp.unlink(missing_ok=True)


def ensure_thumbs(clip):
    """Poster thumbnail, filmstrip and waveform (cached)."""
    cid, src, dur = clip["id"], clip["path"], max(clip["duration"], 0.1)
    thumb = CACHE / f"{cid}_thumb.jpg"
    with thumb_sem:
        if not thumb.exists():
            subprocess.run(["nice", "-n", "15", "ffmpeg", "-v", "error", "-y", "-ss", f"{dur * 0.4:.2f}", "-i", src, "-frames:v", "1",
                        "-vf", "scale='if(gt(iw,ih),320,-2)':'if(gt(iw,ih),-2,320)':in_color_matrix=bt709",
                        "-q:v", "4", str(thumb)])
    return thumb


def media_src(clip):
    p = CACHE / f"{clip['id']}.mp4"
    return str(p) if p.exists() else clip["path"]


def make_strip(clip):
    out = CACHE / f"{clip['id']}_strip.jpg"
    if not out.exists():
        n = 12
        dur = max(clip["duration"], 0.1)
        tmpdir = CACHE / f"{clip['id']}_strip"
        tmpdir.mkdir(exist_ok=True)
        for i in range(n):
            t = dur * (i + 0.5) / n
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-ss", f"{t:.2f}", "-i", media_src(clip), "-frames:v", "1",
                            "-vf", "scale=-2:72:in_color_matrix=bt709", str(tmpdir / f"{i:02d}.jpg")])
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(tmpdir / "%02d.jpg"),
                        "-vf", f"tile={n}x1", "-frames:v", "1", "-q:v", "4", str(out)])
        for f in tmpdir.iterdir():
            f.unlink()
        tmpdir.rmdir()
    return out


def make_wave(clip):
    out = CACHE / f"{clip['id']}_wave.png"
    if not out.exists() and clip.get("has_audio"):
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", media_src(clip), "-filter_complex",
                        "[0:a:0]aformat=channel_layouts=mono,showwavespic=s=1600x80:colors=#3fbf6a:scale=sqrt",
                        "-frames:v", "1", str(out)])
    return out


# ---------- export ----------
def read_cube(path):
    import numpy as np
    size, rows = None, []
    with open(path) as f:
        for line in f:
            if line.startswith("LUT_3D_SIZE"):
                size = int(line.split()[1])
            elif line[:1].isdigit() or line[:1] in "-.":
                rows.append(line)
    data = np.loadtxt(rows, dtype=np.float32)
    return size, data


def bake_intensity(lut_path, intensity, out_path):
    import numpy as np
    size, data = read_cube(lut_path)
    g = np.linspace(0, 1, size, dtype=np.float32)
    b, gg, r = np.meshgrid(g, g, g, indexing="ij")
    ident = np.stack([r, gg, b], -1).reshape(-1, 3)
    mixed = ident * (1 - intensity) + data * intensity
    with open(out_path, "w") as f:
        f.write(f"LUT_3D_SIZE {size}\n")
        np.savetxt(f, mixed, fmt="%.6f")


def export(job, clip, p):
    lut = LUT_DIR / f"{p['lut']}.cube"
    intensity = float(p.get("intensity", 1.0))
    expo, temp, tint = float(p.get("exposure", 0)), float(p.get("temp", 0)), float(p.get("tint", 0))
    sat = float(p.get("saturation", 1.0))
    t_in, t_out = float(p.get("in", 0) or 0), p.get("out")
    t_out = float(t_out) if t_out not in (None, "") else clip["duration"]
    stem = Path(clip["name"]).stem
    out = EXPORTS / f"{stem}_{p['lut'].replace('FX30_SLog3_', '')}_{time.strftime('%H%M%S')}.mp4"
    job["file"] = out.name
    with export_sem:
        lut_file = lut
        if intensity < 0.999:
            lut_file = CACHE / f"bake_{job['id']}.cube"
            bake_intensity(lut, intensity, lut_file)
        o_r = expo * STOP + temp * WB_STEP
        o_g = expo * STOP - tint * WB_STEP
        o_b = expo * STOP - temp * WB_STEP
        chain = [
            "scale=in_color_matrix=bt709:in_range=tv:out_range=pc",
            "format=rgb48le",
            f"lutrgb=r='clip(val+maxval*{o_r:.5f},0,maxval)':g='clip(val+maxval*{o_g:.5f},0,maxval)':b='clip(val+maxval*{o_b:.5f},0,maxval)'",
            f"lut3d=file='{lut_file}':interp=tetrahedral",
            "scale=out_color_matrix=bt709:in_range=pc:out_range=tv",
            "format=p010le",
        ]
        if abs(sat - 1) > 1e-3:
            chain.append(f"eq=saturation={sat:.3f}")
        chain.append(TAGS)
        res = p.get("resolution", "source")
        if res == "1080":
            chain.insert(-1, f"{FIT_1080}:flags=lanczos")
        dur = max(0.04, t_out - t_in)
        args = ["-ss", f"{t_in:.3f}", "-t", f"{dur:.3f}", "-i", clip["path"],
                "-map", "0:v:0", "-map", "0:a:0?", "-vf", ",".join(chain),
                "-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-b:v", "80M" if res == "source" else "30M",
                "-tag:v", "hvc1", "-c:a", "aac", "-b:a", "256k", "-movflags", "+faststart", str(out)]
        ok = run_ffmpeg(job, args, dur)
        if lut_file != lut:
            Path(lut_file).unlink(missing_ok=True)
        if ok:
            job["url"] = f"/media/export/{out.name}"
        else:
            out.unlink(missing_ok=True)


# ---------- HTTP ----------
class Handler(BaseHTTPRequestHandler):
    server_version = "ClipLab/1.0"

    def log_message(self, fmt, *args):
        pass

    def send_json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def body_json(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}")

    def send_file(self, path, ctype=None, cache=False):
        path = Path(path)
        if not path.is_file():
            return self.send_error(404)
        size = path.stat().st_size
        ctype = ctype or mimetypes.guess_type(path.name)[0] or "application/octet-stream"
        rng = self.headers.get("Range")
        start, end = 0, size - 1
        if rng:
            m = re.match(r"bytes=(\d*)-(\d*)", rng)
            if m:
                if m.group(1):
                    start = int(m.group(1))
                    if m.group(2):
                        end = min(int(m.group(2)), size - 1)
                elif m.group(2):
                    start = size - int(m.group(2))
            if start >= size:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.end_headers()
                return
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        else:
            self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Cache-Control", "max-age=3600" if cache else "no-cache")
        self.end_headers()
        if self.command == "HEAD":
            return
        with open(path, "rb") as f:
            f.seek(start)
            left = end - start + 1
            try:
                while left > 0:
                    chunk = f.read(min(1 << 20, left))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    left -= len(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        u = urlparse(self.path)
        path = unquote(u.path)
        try:
            if path in ("/", "/index.html"):
                return self.send_file(APP / "index.html", "text/html; charset=utf-8")
            if path == "/api/clips":
                cfg, items = scan()
                return self.send_json({"dirs": cfg["dirs"], "clips": items})
            if path == "/api/luts":
                names = sorted(p.stem for p in LUT_DIR.glob("*.cube"))
                return self.send_json({"luts": names})
            if path.startswith("/luts/"):
                f = LUT_DIR / Path(path).name
                return self.send_file(f, "text/plain", cache=False)
            m = re.match(r"^/api/(thumb|strip|wave)/(\w+)$", path)
            if m:
                clip = get_clip(m.group(2))
                fn = {"thumb": ensure_thumbs, "strip": make_strip, "wave": make_wave}[m.group(1)]
                return self.send_file(fn(clip), cache=True)
            m = re.match(r"^/api/frame/(\w+)$", path)
            if m:
                clip = get_clip(m.group(1))
                t = float(parse_qs(u.query).get("t", ["0"])[0])
                t = max(0.0, min(t, max(0.0, clip["duration"] - 0.04)))
                out = subprocess.run(["ffmpeg", "-v", "error", "-ss", f"{t:.3f}", "-i", clip["path"], "-frames:v", "1",
                                      "-vf", f"{FIT_1080}:in_color_matrix=bt709:in_range=tv:out_range=pc:flags=bicubic",
                                      "-q:v", "2", "-f", "image2pipe", "-c:v", "mjpeg", "-"], capture_output=True)
                if out.returncode != 0 or not out.stdout:
                    return self.send_json({"error": out.stderr.decode()[-300:]}, 500)
                self.send_response(200)
                self.send_header("Content-Type", "image/jpeg")
                self.send_header("Content-Length", str(len(out.stdout)))
                self.send_header("Cache-Control", "max-age=600")
                self.end_headers()
                self.wfile.write(out.stdout)
                return
            m = re.match(r"^/api/job/(\w+)$", path)
            if m:
                with state_lock:
                    j = jobs.get(m.group(1))
                if not j:
                    return self.send_json({"error": "unknown job"}, 404)
                return self.send_json({k: v for k, v in j.items() if not k.startswith("_")})
            if path == "/api/jobs":
                with state_lock:
                    items = [{k: v for k, v in j.items() if not k.startswith("_")} for j in jobs.values()]
                return self.send_json({"jobs": items})
            if path == "/api/exports":
                files = sorted(EXPORTS.glob("*.mp4"), key=lambda p: p.stat().st_mtime, reverse=True)
                return self.send_json({"exports": [
                    {"name": f.name, "size": f.stat().st_size, "url": f"/media/export/{f.name}", "path": str(f)}
                    for f in files if not f.name.endswith(".tmp.mp4")]})
            m = re.match(r"^/media/proxy/(\w+)\.mp4$", path)
            if m:
                return self.send_file(CACHE / f"{m.group(1)}.mp4", "video/mp4")
            m = re.match(r"^/media/export/([^/]+\.mp4)$", path)
            if m:
                return self.send_file(EXPORTS / Path(m.group(1)).name, "video/mp4")
            self.send_error(404)
        except KeyError:
            self.send_json({"error": "unknown clip"}, 404)

    def do_POST(self):
        path = urlparse(self.path).path
        try:
            data = self.body_json()
            if path == "/api/dirs":
                cfg = load_config()
                d = os.path.expanduser(data.get("path", "")).rstrip("/")
                if data.get("remove"):
                    cfg["dirs"] = [x for x in cfg["dirs"] if x != d]
                else:
                    if not Path(d).is_dir():
                        return self.send_json({"error": f"Ordner nicht gefunden: {d}"}, 400)
                    if d not in cfg["dirs"]:
                        cfg["dirs"].append(d)
                save_config(cfg)
                return self.send_json({"ok": True, "dirs": cfg["dirs"]})
            m = re.match(r"^/api/proxy/(\w+)$", path)
            if m:
                clip = get_clip(m.group(1))
                if (CACHE / f"{clip['id']}.mp4").exists():
                    return self.send_json({"status": "done", "progress": 1, "url": f"/media/proxy/{clip['id']}.mp4"})
                with state_lock:
                    running = next((j for j in jobs.values() if j["kind"] == "proxy" and j["clip"] == clip["id"]
                                    and j["status"] in ("queued", "running")), None)
                if running:
                    return self.send_json({k: v for k, v in running.items() if not k.startswith("_")})
                job = new_job("proxy", clip["id"], name=clip["name"])
                threading.Thread(target=make_proxy, args=(job, clip), daemon=True).start()
                return self.send_json(job)
            if path == "/api/export":
                clip = get_clip(data["clip"])
                if not (LUT_DIR / f"{data['lut']}.cube").exists():
                    return self.send_json({"error": "LUT fehlt"}, 400)
                job = new_job("export", clip["id"], name=clip["name"], lut=data["lut"])
                threading.Thread(target=export, args=(job, clip, data), daemon=True).start()
                return self.send_json(job)
            m = re.match(r"^/api/cancel/(\w+)$", path)
            if m:
                with state_lock:
                    j = jobs.get(m.group(1))
                if j and j.get("_proc"):
                    j["cancel"] = True
                    j["_proc"].terminate()
                return self.send_json({"ok": True})
            if path == "/api/reveal":
                p = Path(data.get("path", ""))
                if p.exists() and (EXPORTS in p.parents or str(p) in {c["path"] for c in clips.values()}):
                    subprocess.run(["open", "-R", str(p)])
                    return self.send_json({"ok": True})
                return self.send_json({"error": "not allowed"}, 400)
            self.send_error(404)
        except KeyError:
            self.send_json({"error": "unknown clip"}, 404)


if __name__ == "__main__":
    print(f"Clip Lab läuft: http://localhost:{PORT}")
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
