#!/usr/bin/env python3
"""Serveur local du tableau de bord (127.0.0.1 uniquement, bibliothèque standard Python) — multi-caméras.

Les caméras sont décrites dans cameras.json (voir README). Chaque caméra a ses dossiers :
  <dossier_enregistrements>\\<id>\\cam_AAAAMMJJ_HHMMSS.mkv   (+ .mouvement\\)
  <dossier_exports>\\<id>\\clip_*.mp4      <dossier_cache>\\<id>\\*.mp4

- /                       page du tableau de bord
- /api/cameras            liste des caméras (état, URL du direct)
- /api/segments?cam=      fichiers enregistrés (début/fin)
- /video/<cam>/<fichier>  lecture d'un segment (remux MP4 en cache, requêtes Range)
- /api/motion?cam=&th=    repères de mouvement (analyse FFmpeg en arrière-plan)
- /api/detect?reseau=0|1  détection des caméras USB de ce PC (et du réseau local si reseau=1)
- /api/scan-start (POST), /api/scan-status : recherche des caméras du réseau (scripts/chercher_cameras.py), résultat à cocher
- /api/scan-add (POST) : ajoute les caméras cochées (mots de passe transmis au script par l'entrée standard, chiffrés DPAPI)
- /api/add-usb (POST) ajoute une caméra USB détectée (via scripts/Ajouter-Camera.ps1)
- /api/aide          aide-mémoire par type de caméra (dashboard/aide-memoire.json)
- /api/stockage           disque + débit mesuré et espace par caméra
- /api/settings  (POST)   durée de conservation par caméra et réserve de disque
- /api/export    (POST)   découpe d'un clip -> <dossier_exports>\\<id>
- /export/<cam>/<fichier> téléchargement d'un clip
Aucun accès réseau externe. Les requêtes dont l'en-tête Host n'est pas local sont refusées.
"""
import json, os, re, shutil, subprocess, sys, threading, time, tempfile
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, unquote, parse_qs

PORT = 8765
HERE = Path(__file__).resolve().parent
CONFIG_FILE = HERE.parent / "cameras.json"
HLS_PORT = 18888
CACHE_MAX = 24            # segments remuxés conservés par caméra
MAX_CLIP_S = 2 * 3600
MAX_RETENTION_H = 24 * 30
NAME_RE = re.compile(r"^cam_(\d{8})_(\d{6})\.mkv$")
ID_RE = re.compile(r"^[a-z0-9_-]{1,32}$")
ALLOWED_HOSTS = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"}
STEP = 0.5                # secondes entre deux mesures de mouvement (fps=2)
MERGE_GAP = 4.0
lock = threading.Lock()
motion_lock = threading.Lock()
motion_cache = {}         # (cam, nom) -> (mtime, scores)


def find_ffmpeg():
    p = shutil.which("ffmpeg")
    if p:
        return p
    base = Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft" / "WinGet" / "Packages"
    for f in base.rglob("ffmpeg.exe"):
        return str(f)
    return "ffmpeg"


FFMPEG = find_ffmpeg()


# ---------------------------------------------------------------- configuration
_cfg_cache = {"mt": None, "cfg": None}


def read_config():
    mt = None
    try:
        mt = CONFIG_FILE.stat().st_mtime
        if _cfg_cache["mt"] == mt:
            return _cfg_cache["cfg"]
        d = json.loads(CONFIG_FILE.read_text(encoding="utf-8-sig"))
    except Exception:
        d = {}
    cfg = {
        "dossier_enregistrements": d.get("dossier_enregistrements", str(Path.home() / "Videos" / "CameraSurveillance" / "Enregistrements")),
        "dossier_exports": d.get("dossier_exports", str(Path.home() / "Videos" / "CameraSurveillance" / "Exports")),
        "dossier_cache": d.get("dossier_cache", str(Path.home() / "Videos" / "CameraSurveillance" / "Cache")),
        "min_free_gb": int(d.get("min_free_gb", 100)),
        "cameras": [],
    }
    for c in d.get("cameras", []):
        if ID_RE.match(str(c.get("id", ""))):
            c = dict(c)
            c.setdefault("nom", c["id"]); c.setdefault("type", "android"); c.setdefault("actif", True)
            c["retention_hours"] = int(c.get("retention_hours", 48))
            cfg["cameras"].append(c)
    _cfg_cache["mt"], _cfg_cache["cfg"] = mt, cfg
    return cfg


def save_config_values(min_free_gb=None, retention=None):
    """Modifie seulement min_free_gb et retention_hours, en conservant tout le reste du fichier."""
    d = json.loads(CONFIG_FILE.read_text(encoding="utf-8-sig"))
    if min_free_gb is not None:
        if not (20 <= min_free_gb <= 500):
            raise ValueError("La réserve de disque doit être entre 20 et 500 Go.")
        d["min_free_gb"] = int(min_free_gb)
    if retention:
        ids = {c["id"]: c for c in d.get("cameras", [])}
        for cid, h in retention.items():
            if cid not in ids:
                raise ValueError("Caméra inconnue : " + str(cid))
            h = int(h)
            if not (1 <= h <= MAX_RETENTION_H):
                raise ValueError(f"La durée doit être entre 1 h et {MAX_RETENTION_H} h (30 jours).")
            ids[cid]["retention_hours"] = h
    tmp = CONFIG_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(d, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(CONFIG_FILE)
    _cfg_cache["mt"] = None


def get_cam(cid):
    cfg = read_config()
    if not cid:
        return cfg["cameras"][0] if cfg["cameras"] else None
    if not ID_RE.match(cid):
        return None
    return next((c for c in cfg["cameras"] if c["id"] == cid), None)


def rec_dir(cid): return Path(read_config()["dossier_enregistrements"]) / cid
def export_dir(cid): return Path(read_config()["dossier_exports"]) / cid
def cache_dir(cid): return Path(read_config()["dossier_cache"]) / cid
def motion_dir(cid): return rec_dir(cid) / ".mouvement"


# ---------------------------------------------------------------- segments
def seg_start(name):
    m = NAME_RE.match(name)
    if not m:
        return None
    return datetime.strptime(m.group(1) + m.group(2), "%Y%m%d%H%M%S").timestamp()


def list_segments(cid):
    out = []
    d = rec_dir(cid)
    files = sorted(f for f in d.glob("cam_*.mkv") if NAME_RE.match(f.name)) if d.exists() else []
    now = time.time()
    for i, f in enumerate(files):
        try:
            st = f.stat()
        except OSError:
            continue
        start = seg_start(f.name)
        if st.st_size < 1000:
            continue
        end = st.st_mtime
        if end <= start:
            continue
        out.append({"name": f.name, "start": int(start * 1000), "end": int(end * 1000),
                    "size": st.st_size, "live": (i == len(files) - 1 and now - st.st_mtime < 30)})
    return out


def remux(cid, name):
    """MP4 (copie sans réencodage) du segment demandé, mis en cache."""
    src = rec_dir(cid) / name
    st = src.stat()
    in_progress = (time.time() - st.st_mtime) < 30
    key = f"{name}.{int(st.st_mtime) // 20 if in_progress else 'f'}.mp4"
    cd = cache_dir(cid)
    dst = cd / key
    with lock:
        if dst.exists():
            return dst
        cd.mkdir(parents=True, exist_ok=True)
        for old in cd.glob(name + ".*.mp4"):
            try: old.unlink()
            except OSError: pass
        caches = sorted(cd.glob("cam_*.mp4"), key=lambda p: p.stat().st_mtime)
        for old in caches[:max(0, len(caches) - CACHE_MAX + 1)]:
            try: old.unlink()
            except OSError: pass
        tmp = cd / (key + ".part")
        r = subprocess.run([FFMPEG, "-hide_banner", "-loglevel", "error", "-i", str(src), "-c", "copy",
                            "-movflags", "+faststart", "-f", "mp4", "-y", str(tmp)],
                           capture_output=True, creationflags=0x08000000)
        if not tmp.exists() or tmp.stat().st_size < 1000:
            raise RuntimeError(r.stderr.decode("utf-8", "replace")[-300:] or "remux impossible")
        tmp.replace(dst)
        return dst


def export_clip(cid, start_ms, end_ms):
    start, end = start_ms / 1000.0, end_ms / 1000.0
    if end <= start or end - start > MAX_CLIP_S:
        raise ValueError("Durée du clip invalide (maximum 2 h).")
    segs = [s for s in list_segments(cid) if s["end"] / 1000.0 > start and s["start"] / 1000.0 < end]
    if not segs:
        raise ValueError("Aucun enregistrement dans cette plage.")
    ed = export_dir(cid); ed.mkdir(parents=True, exist_ok=True)
    first = segs[0]["start"] / 1000.0
    offset = max(0.0, start - first)
    dur = end - max(start, first)
    label = datetime.fromtimestamp(start).strftime("%Y%m%d_%H%M%S") + "-" + datetime.fromtimestamp(end).strftime("%H%M%S")
    out = ed / f"clip_{label}.mp4"
    lst = Path(tempfile.gettempdir()) / f"camsurv-concat-{cid}.txt"
    lst.write_text("".join("file '" + str(rec_dir(cid) / s["name"]).replace("\\", "/") + "'\n" for s in segs), encoding="utf-8")
    base = [FFMPEG, "-hide_banner", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", str(lst),
            "-ss", f"{offset:.2f}", "-t", f"{dur:.2f}", "-an", "-pix_fmt", "yuv420p"]
    tail = ["-movflags", "+faststart", "-y", str(out)]
    r = subprocess.run(base + ["-c:v", "h264_nvenc", "-preset", "p5", "-cq", "21"] + tail,
                       capture_output=True, creationflags=0x08000000)
    if not out.exists() or out.stat().st_size < 1000:
        r = subprocess.run(base + ["-c:v", "libx264", "-preset", "veryfast", "-crf", "20"] + tail,
                           capture_output=True, creationflags=0x08000000)
    if not out.exists() or out.stat().st_size < 1000:
        raise RuntimeError(r.stderr.decode("utf-8", "replace")[-300:] or "export impossible")
    return out


# ---------------------------------------------------------------- mouvement
def analyse_segment(cid, name):
    """Pourcentage (x2,55) de l'image dont les pixels changent nettement, 2 fois par seconde ;
    ignore le bandeau du haut (horloge, icônes). Les images sont mises à l'échelle 1280x720 d'abord."""
    cmd = [FFMPEG, "-hide_banner", "-nostats", "-i", str(rec_dir(cid) / name), "-an", "-vf",
           "fps=2,scale=1280:720,crop=1280:600:0:100,scale=320:150:flags=area,format=gray,tblend=all_mode=difference,"
           "lut=y='if(gt(val,10),255,0)',signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-",
           "-f", "null", "-"]
    r = subprocess.run(cmd, capture_output=True, creationflags=0x08000000 | 0x00004000)  # sans fenêtre, priorité basse
    scores, pts = {}, None
    for line in r.stdout.decode("utf-8", "replace").splitlines():
        m = re.search(r"pts_time:([\d.]+)", line)
        if m:
            pts = float(m.group(1)); continue
        m = re.search(r"YAVG=([\d.eE+-]+)", line)
        if m and pts is not None:
            scores[round(pts / STEP)] = round(float(m.group(1)), 4)
    if not scores:
        return None
    return [scores.get(i, 0.0) for i in range(max(scores) + 1)]


def motion_worker():
    while True:
        try:
            for cam in read_config()["cameras"]:
                cid = cam["id"]; d = rec_dir(cid)
                if not d.exists():
                    continue
                md = motion_dir(cid); md.mkdir(parents=True, exist_ok=True)
                files = sorted(f for f in d.glob("cam_*.mkv") if NAME_RE.match(f.name))
                names = {f.name for f in files}
                for j in md.glob("cam_*.json"):
                    if j.stem + ".mkv" not in names:
                        try: j.unlink()
                        except OSError: pass
                        motion_cache.pop((cid, j.stem + ".mkv"), None)
                now = time.time()
                for f in files:
                    try: st = f.stat()
                    except OSError: continue
                    if st.st_size < 100000:
                        continue
                    final = now - st.st_mtime > 60
                    jf = md / (f.stem + ".json")
                    need = not jf.exists()
                    if not need:
                        try: old = json.loads(jf.read_text(encoding="utf-8"))
                        except Exception: old = {}
                        need = old.get("v") != 2 or (old.get("partial") and (final or now - old.get("at", 0) > 120))
                    if not need:
                        continue
                    scores = analyse_segment(cid, f.name)
                    if scores is None:
                        continue
                    tmp = jf.with_suffix(".tmp")
                    tmp.write_text(json.dumps({"v": 2, "scores": scores, "partial": not final, "at": time.time()}), encoding="utf-8")
                    tmp.replace(jf)
                    motion_cache.pop((cid, f.name), None)
        except Exception:
            pass
        time.sleep(30)


def load_scores(cid, name):
    jf = motion_dir(cid) / (name[:-4] + ".json")
    try:
        mt = jf.stat().st_mtime
    except OSError:
        return None
    with motion_lock:
        c = motion_cache.get((cid, name))
        if c and c[0] == mt:
            return c[1]
        try:
            sc = json.loads(jf.read_text(encoding="utf-8"))["scores"]
        except Exception:
            return None
        motion_cache[(cid, name)] = (mt, sc)
        return sc


def motion_events(cid, th):
    events, analysed = [], 0
    segs = list_segments(cid)
    for s in segs:
        sc = load_scores(cid, s["name"])
        if sc is None:
            continue
        analysed += 1
        cur = None
        for i, v in enumerate(sc):
            if i == 0:                 # 1re image du fichier : comparée à du noir, ignorée
                continue
            if v >= th:
                t = s["start"] + i * STEP * 1000
                if cur and t - cur[1] <= MERGE_GAP * 1000:
                    cur[1] = t; cur[2] = max(cur[2], v)
                else:
                    if cur: events.append(cur)
                    cur = [t, t, v]
        if cur: events.append(cur)
    return {"events": [[int(a), int(b + STEP * 1000), round(p, 4)] for a, b, p in events],
            "analysed": analysed, "total": len(segs), "threshold": th}


# ---------------------------------------------------------------- stockage
def cam_storage(cam):
    segs = list_segments(cam["id"])
    used = sum(x["size"] for x in segs)
    rec_s = sum((x["end"] - x["start"]) / 1000.0 for x in segs)
    rate = used / (rec_s / 3600.0) if rec_s >= 600 else 1.0e9
    oldest = segs[0]["start"] if segs else None
    return {"id": cam["id"], "nom": cam["nom"], "type": cam["type"], "actif": cam["actif"],
            "retention_hours": cam["retention_hours"], "files": len(segs), "used_bytes": used,
            "covers_hours": ((time.time() * 1000 - oldest) / 3.6e6) if oldest else 0,
            "rate_bytes_per_hour": rate, "rate_measured": rec_s >= 600,
            "target_bytes": rate * cam["retention_hours"],
            "old": [{"end": x["end"], "size": x["size"]} for x in segs]}


def storage_info():
    cfg = read_config()
    root = Path(cfg["dossier_enregistrements"])
    root.mkdir(parents=True, exist_ok=True)
    cams = [cam_storage(c) for c in cfg["cameras"]]
    used = sum(c["used_bytes"] for c in cams)
    du = shutil.disk_usage(root)
    reserve = cfg["min_free_gb"] * 1e9
    return {"min_free_gb": cfg["min_free_gb"], "max_retention_hours": MAX_RETENTION_H, "cameras": cams,
            "used_bytes": used, "disk_total": du.total, "disk_free": du.free, "disk_path": str(root.drive or root),
            "budget_bytes": max(0.0, used + du.free - reserve), "target_bytes": sum(c["target_bytes"] for c in cams)}


def cameras_info():
    cfg = read_config()
    out = []
    for c in cfg["cameras"]:
        segs = list_segments(c["id"])
        recording = bool(segs) and (time.time() * 1000 - segs[-1]["end"]) < 90000
        out.append({"id": c["id"], "nom": c["nom"], "type": c["type"], "actif": c["actif"],
                    "recording": recording, "live": f"http://127.0.0.1:{HLS_PORT}/{c['id']}/index.m3u8"})
    return {"cameras": out}


# ---------------------------------------------------------------- HTTP
# ---------------------------------------------------------------- détection / ajout de caméras USB
POWERSHELL = shutil.which("powershell") or "powershell"
SCRIPTS = HERE.parent / "scripts"
add_lock = threading.Lock()
SAFE_NAME = re.compile(r'^[^"\x00-\x1f]{1,120}$')


def run_ps(script, args, timeout):
    r = subprocess.run([POWERSHELL, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(SCRIPTS / script), *args],
                       capture_output=True, timeout=timeout, creationflags=0x08000000)
    enc = "utf-8" if script.startswith("Detecter") else "oem"
    return r.returncode, r.stdout.decode(enc, "replace"), r.stderr.decode("oem", "replace")


def detect(reseau):
    code, out, err = run_ps("Detecter-Cameras.ps1", ["-Json"] + (["-Reseau"] if reseau else []), 90)
    for line in reversed(out.strip().splitlines()):
        if line.startswith("{"):
            return json.loads(line)
    raise RuntimeError("Détection impossible : " + (err or out)[-200:])


def add_usb(nom, device, audio):
    nom = (nom or "").strip()
    if not (1 <= len(nom) <= 60) or re.search(r"[\x00-\x1f]", nom) or nom.startswith("-"):
        raise ValueError("Nom invalide (1 à 60 caractères).")
    if not SAFE_NAME.match(device or ""):
        raise ValueError("Nom de caméra invalide.")
    if audio and not SAFE_NAME.match(audio):
        raise ValueError("Nom de micro invalide.")
    known = detect(False)
    if device not in [u["nom"] for u in known["usb"]]:
        raise ValueError("Cette caméra n'est plus détectée (débranchée ?).")
    args = ["-Type", "usb", "-Nom", nom, "-Device", device] + (["-Audio", audio] if audio else [])
    with add_lock:
        code, out, err = run_ps("Ajouter-Camera.ps1", args, 120)
    _cfg_cache["mt"] = None
    if code != 0:
        m = re.search(r"ERREUR: (.+)", out)
        raise ValueError(m.group(1).strip() if m else "Ajout impossible.")
    return {"ok": True, "message": "Caméra ajoutée. L'enregistrement démarre ; elle apparaît dans quelques secondes."}


scan = {"etat": "repos", "progress": [], "resultat": None, "erreur": "", "debut": 0}
scan_lock = threading.Lock()
SCAN_PY = SCRIPTS / "chercher_cameras.py"


def _scan_job():
    try:
        p = subprocess.Popen([sys.executable, "-I", str(SCAN_PY), "--json"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             creationflags=0x08000000)
        for raw in p.stdout:
            try:
                o = json.loads(raw.decode("utf-8", "replace"))
            except ValueError:
                continue
            if "progress" in o:
                scan["progress"].append(o["progress"])
            elif "resultat" in o:
                scan["resultat"] = o
            elif "erreur" in o:
                scan["erreur"] = o["erreur"]
        p.wait(timeout=30)
        if not scan["resultat"] and not scan["erreur"]:
            scan["erreur"] = "La recherche s'est terminée sans résultat."
    except Exception as e:  # noqa: BLE001
        scan["erreur"] = f"Recherche impossible : {e}"
    scan["etat"] = "fini"


def etat_demarrage():
    """Phase du démarrage écrite par scripts/Lancer-Camera.ps1 (ignorée si elle date de plus de 4 minutes)."""
    try:
        d = json.loads((HERE.parent / "etat-demarrage.json").read_text(encoding="utf-8-sig"))
        if d.get("phase") != "pret" and time.time() - float(d.get("maj", 0)) < 240:
            return {"phase": str(d.get("phase")), "texte": str(d.get("texte", ""))[:120]}
    except Exception:  # noqa: BLE001
        pass
    return {"phase": "pret", "texte": ""}


def scan_start():
    with scan_lock:
        if scan["etat"] == "en cours" and time.time() - scan["debut"] < 600:
            return scan_status()
        scan.update(etat="en cours", progress=[], resultat=None, erreur="", debut=time.time())
        threading.Thread(target=_scan_job, daemon=True).start()
    return scan_status()


def scan_status():
    return {"etat": scan["etat"], "progress": scan["progress"][-8:], "resultat": scan["resultat"], "erreur": scan["erreur"]}


def scan_add(items):
    if not isinstance(items, list) or not items or len(items) > 20:
        raise ValueError("Aucune caméra sélectionnée.")
    clean = []
    for it in items:
        clean.append({k: it.get(k, "") for k in ("ip", "port", "chemin", "nom", "utilisateur", "mot_de_passe", "mac")})
    with add_lock:
        r = subprocess.run([sys.executable, "-I", str(SCAN_PY), "--ajouter-json"], input=json.dumps({"items": clean}).encode("utf-8"),
                           capture_output=True, timeout=60 + 90 * len(clean), creationflags=0x08000000)
    _cfg_cache["mt"] = None
    for line in reversed(r.stdout.decode("utf-8", "replace").strip().splitlines()):
        if line.startswith("{"):
            return json.loads(line)
    raise RuntimeError("Ajout impossible.")


class Handler(BaseHTTPRequestHandler):
    server_version = "CameraSurveillance/2.0"

    def log_message(self, *a):
        pass

    def host_ok(self):
        if self.headers.get("Host", "") not in ALLOWED_HOSTS:
            self.send_error(403, "Hôte refusé")
            return False
        return True

    def send_json(self, obj, code=200):
        b = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(b)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b)

    def send_file(self, path, ctype, download_name=None):
        size = path.stat().st_size
        start, end = 0, size - 1
        rng = self.headers.get("Range")
        code = 200
        if rng:
            m = re.match(r"bytes=(\d*)-(\d*)$", rng.strip())
            if m:
                if m.group(1):
                    start = int(m.group(1))
                    if m.group(2): end = min(int(m.group(2)), size - 1)
                elif m.group(2):
                    start = max(0, size - int(m.group(2)))
                if start > end or start >= size:
                    self.send_response(416); self.send_header("Content-Range", f"bytes */{size}"); self.end_headers(); return
                code = 206
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if code == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        if download_name:
            self.send_header("Content-Disposition", f'attachment; filename="{download_name}"')
        self.end_headers()
        try:
            with open(path, "rb") as f:
                f.seek(start)
                left = end - start + 1
                while left > 0:
                    chunk = f.read(min(1 << 20, left))
                    if not chunk: break
                    self.wfile.write(chunk); left -= len(chunk)
        except (ConnectionError, OSError):
            pass

    def cam_from_query(self, q):
        cam = get_cam((q.get("cam") or [""])[0])
        if not cam:
            raise ValueError("Caméra inconnue.")
        return cam["id"]

    def do_GET(self):
        if not self.host_ok(): return
        u = urlparse(self.path)
        p, q = u.path, parse_qs(u.query)
        try:
            if p in ("/", "/index.html"):
                return self.send_file(HERE / "index.html", "text/html; charset=utf-8")
            if p == "/vendor/hls.min.js":
                return self.send_file(HERE / "vendor" / "hls.min.js", "application/javascript")
            if p == "/api/cameras":
                return self.send_json(cameras_info())
            if p == "/api/segments":
                cid = self.cam_from_query(q)
                return self.send_json({"now": int(time.time() * 1000), "cam": cid, "segments": list_segments(cid)})
            if p == "/api/motion":
                cid = self.cam_from_query(q)
                th = min(100.0, max(0.05, float((q.get("th") or ["1"])[0])))
                return self.send_json(motion_events(cid, th))
            if p == "/api/stockage":
                return self.send_json(storage_info())
            if p == "/api/exports":
                cid = self.cam_from_query(q)
                items = []
                ed = export_dir(cid)
                if ed.exists():
                    for f in sorted(ed.glob("clip_*.mp4"), reverse=True)[:50]:
                        items.append({"name": f.name, "size": f.stat().st_size})
                return self.send_json({"dir": str(ed), "items": items})
            if p == "/api/detect":
                return self.send_json(detect((q.get("reseau") or ["0"])[0] == "1"))
            if p == "/api/etat":
                return self.send_json(etat_demarrage())
            if p == "/api/scan-status":
                return self.send_json(scan_status())
            if p == "/api/aide":
                txt = (HERE / "aide-memoire.json").read_text(encoding="utf-8").replace("{racine}", str(HERE.parent).replace("\\", "\\\\"))
                b = txt.encode("utf-8")
                self.send_response(200); self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(b))); self.send_header("Cache-Control", "no-store"); self.end_headers(); self.wfile.write(b)
                return
            m = re.match(r"^/video/([a-z0-9_-]+)/(cam_\d{8}_\d{6}\.mkv)$", p)
            if m:
                cid, name = m.group(1), m.group(2)
                if not get_cam(cid) or not (rec_dir(cid) / name).exists():
                    return self.send_error(404)
                return self.send_file(remux(cid, name), "video/mp4")
            m = re.match(r"^/export/([a-z0-9_-]+)/(clip_[0-9_\-]+\.mp4)$", p)
            if m:
                cid, name = m.group(1), m.group(2)
                if not get_cam(cid) or not (export_dir(cid) / name).exists():
                    return self.send_error(404)
                return self.send_file(export_dir(cid) / name, "video/mp4", download_name=name)
            return self.send_error(404)
        except ValueError as e:
            self.send_json({"erreur": str(e)}, 400)
        except Exception as e:
            try: self.send_json({"erreur": str(e)}, 500)
            except Exception: pass

    def do_POST(self):
        if not self.host_ok(): return
        if self.headers.get("X-Camera") != "1":
            return self.send_error(403, "En-tête requis")
        p = urlparse(self.path).path
        try:
            n = int(self.headers.get("Content-Length", "0"))
            data = json.loads(self.rfile.read(n) or b"{}")
            if p == "/api/export":
                cam = get_cam(data.get("cam"))
                if not cam: raise ValueError("Caméra inconnue.")
                out = export_clip(cam["id"], int(data["start"]), int(data["end"]))
                return self.send_json({"name": out.name, "size": out.stat().st_size, "url": f"/export/{cam['id']}/{out.name}"})
            if p == "/api/settings":
                save_config_values(
                    min_free_gb=int(data["min_free_gb"]) if "min_free_gb" in data else None,
                    retention={k: int(v) for k, v in (data.get("retention") or {}).items()})
                return self.send_json(storage_info())
            if p == "/api/scan-start":
                return self.send_json(scan_start())
            if p == "/api/scan-add":
                return self.send_json(scan_add(data.get("items")))
            if p == "/api/add-usb":
                return self.send_json(add_usb(data.get("nom"), data.get("device"), data.get("audio")))
            if p == "/api/open-exports":
                cam = get_cam(data.get("cam"))
                d = export_dir(cam["id"]) if cam else Path(read_config()["dossier_exports"])
                d.mkdir(parents=True, exist_ok=True)
                os.startfile(str(d))
                return self.send_json({"ok": True})
            return self.send_error(404)
        except ValueError as e:
            self.send_json({"erreur": str(e)}, 400)
        except Exception as e:
            self.send_json({"erreur": str(e)}, 500)


if __name__ == "__main__":
    threading.Thread(target=motion_worker, daemon=True).start()
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    srv.daemon_threads = True
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
