#!/usr/bin/env python3
"""Cherche les caméras (RTSP / ONVIF) sur TON réseau local et les ajoute à la surveillance.

Ce que fait le script
  1. scanne les réseaux privés joignables depuis ce PC : celui où il est connecté (détecté à chaque lancement : ça marche
     partout, même après un déménagement), ceux que vous indiquez (--reseau, ou enregistrés avec --ajouter-reseau) et ceux
     qu'il atteint par routeur ou VPN. Vous choisissez ensuite à la main lesquelles ajouter (tableau de bord, ou questions ici).
     Adresses privées seulement (192.168.x.x, 10.x.x.x, 172.16-31.x.x) : Internet n'est jamais scanné. Un réseau doit être
     joignable depuis ce PC (même routeur, VPN, liaison entre sites) ; le script ne se connecte à aucun Wi-Fi à votre place ;
  2. cherche les caméras : ONVIF (WS-Discovery) + ports RTSP 554 / 8554 / 10554 / 555 de chaque adresse ;
  3. pour chaque caméra, essaie les adresses de flux courantes SANS mot de passe : si ça répond, elle est ajoutée ;
  4. si la caméra demande un mot de passe : il vous demande l'utilisateur et le mot de passe (saisie masquée) ;
     il n'essaie JAMAIS de deviner un mot de passe, et s'arrête au premier refus pour ne pas verrouiller la caméra ;
  5. ajoute chaque caméra via scripts\\Ajouter-Camera.ps1 (test du flux, mot de passe chiffré DPAPI, jamais en clair).

Utilisation :   python scripts\\chercher_cameras.py            (ou double-clic sur scripts\\Chercher-Cameras.cmd)
Options :       --simuler           affiche ce qui serait ajouté, sans rien ajouter
                --sans-questions    n'ajoute que les caméras sans mot de passe (aucune saisie)
                --reseau 192.168.2.0/24   réseau supplémentaire à scanner (privé ; répétable)
                --ajouter-reseau 192.168.2.0/24   l'enregistre dans reseaux.json : il sera scanné à chaque recherche
                --retirer-reseau 192.168.2.0/24   le retire de reseaux.json
                --sans-local        ne scanne pas le réseau de ce PC
                --lister-wifi       liste les réseaux Wi-Fi visibles (information ; aucune connexion)
                --delai 1.5         délai de connexion en secondes (réseaux lointains / VPN lents)
Bibliothèque standard de Python seulement.
"""
import argparse, base64, getpass, hashlib, ipaddress, json, re, socket, subprocess, sys, time, uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CAMERAS_JSON = ROOT / "cameras.json"
AJOUTER = ROOT / "scripts" / "Ajouter-Camera.ps1"
PORTS = (554, 8554, 10554, 555)
# Adresses de flux courantes (Hikvision, Dahua/Amcrest, Reolink, Tapo/TP-Link, Axis, Foscam, génériques)
CHEMINS = ["Streaming/Channels/101", "cam/realmonitor?channel=1&subtype=0", "h264Preview_01_main", "stream1",
           "axis-media/media.amp", "videoMain", "live", "live/ch0", "live/main", "ch0_0.h264", "11", "h264", "video1", "stream", ""]
RESEAUX_JSON = ROOT / "reseaux.json"
PRIVE_MAX_HOTES = 1024
VIRTUEL = re.compile(r"vEthernet|VMware|VirtualBox|Hyper-V|WSL|Docker|Loopback|Bluetooth|TAP|Tailscale|ZeroTier|VPN", re.I)


# ----------------------------------------------------------------------------- réseaux locaux
def reseaux_locaux():
    """Réseaux IPv4 privés des cartes actives de ce PC : [(adresse_pc, réseau)]."""
    cmd = ("Get-NetIPConfiguration | Where-Object { $_.NetAdapter.Status -eq 'Up' -and $_.IPv4Address } | "
           "ForEach-Object { $a = $_.InterfaceAlias; $_.IPv4Address | ForEach-Object { [pscustomobject]@{ nom = $a; ip = $_.IPAddress; prefixe = $_.PrefixLength } } } | ConvertTo-Json -Compress")
    out = subprocess.run(["powershell", "-NoProfile", "-Command", cmd], capture_output=True, creationflags=0x08000000)
    txt = out.stdout.decode("utf-8", "replace").strip()
    res = []
    if txt:
        data = json.loads(txt)
        for d in (data if isinstance(data, list) else [data]):
            if VIRTUEL.search(d["nom"]):
                continue
            ip = ipaddress.ip_address(d["ip"])
            if not ip.is_private or ip.is_link_local or ip.is_loopback:
                continue
            prefixe = max(int(d["prefixe"]), 22)          # jamais plus de 1024 adresses
            res.append((str(ip), ipaddress.ip_network(f"{ip}/{prefixe}", strict=False), d["nom"]))
    return res


def adresses_de_ce_pc():
    """Toutes les adresses IPv4 de ce PC (toutes cartes, même secondaires ou virtuelles) : jamais prises pour des caméras."""
    out = subprocess.run(["powershell", "-NoProfile", "-Command", "(Get-NetIPAddress -AddressFamily IPv4).IPAddress"], capture_output=True, creationflags=0x08000000)
    return {l.strip() for l in out.stdout.decode("utf-8", "replace").splitlines() if l.strip()}


def reseau_manuel(txt):
    try:
        net = ipaddress.ip_network(txt, strict=False)
    except ValueError:
        sys.exit(f"Réseau invalide : {txt} (exemple : 192.168.2.0/24)")
    if not net.is_private or net.is_loopback or net.is_link_local:
        sys.exit(f"Refusé : {net} n'est pas une adresse privée. Ce script ne scanne jamais Internet (seulement 192.168.x.x, 10.x.x.x, 172.16-31.x.x).")
    if net.num_addresses > PRIVE_MAX_HOTES:
        sys.exit(f"Refusé : {net} est trop grand (maximum {PRIVE_MAX_HOTES} adresses ; indiquez le sous-réseau exact, ex. /24).")
    return net


def mes_reseaux():
    """Réseaux enregistrés dans reseaux.json (liste de CIDR)."""
    try:
        return [str(x) for x in json.loads(RESEAUX_JSON.read_text(encoding="utf-8-sig")).get("mes_reseaux", [])]
    except Exception:
        return []


def ecrire_reseaux(liste):
    RESEAUX_JSON.write_text(json.dumps({"mes_reseaux": sorted(set(liste))}, indent=2), encoding="utf-8")


def routes_privees(deja):
    """Réseaux privés joignables par routeur / VPN (table de routage), autres que ceux déjà connus. [(cidr, passerelle)]"""
    cmd = ("Get-NetRoute -AddressFamily IPv4 | Where-Object { $_.NextHop -ne '0.0.0.0' -and $_.DestinationPrefix -notlike '0.0.0.0/*' } | "
           "ForEach-Object { [pscustomobject]@{ r = $_.DestinationPrefix; p = $_.NextHop } } | ConvertTo-Json -Compress")
    out = subprocess.run(["powershell", "-NoProfile", "-Command", cmd], capture_output=True, creationflags=0x08000000)
    txt = out.stdout.decode("utf-8", "replace").strip()
    res = []
    if txt:
        data = json.loads(txt)
        for d in (data if isinstance(data, list) else [data]):
            try:
                net = ipaddress.ip_network(d["r"], strict=False)
            except ValueError:
                continue
            if net.prefixlen < 16 or net.prefixlen > 30 or not net.is_private or net.is_loopback or net.is_link_local or net.is_multicast:
                continue
            if any(net.subnet_of(x) for x in deja if x.version == 4):
                continue
            res.append((str(net), d["p"]))
    return sorted(set(res))


def wifi_visibles():
    out = subprocess.run(["netsh", "wlan", "show", "networks"], capture_output=True, creationflags=0x08000000)
    return out.stdout.decode("oem", "replace")


# ----------------------------------------------------------------------------- découverte
def onvif(ip_locale, duree=3.0):
    """ONVIF WS-Discovery : {ip: description}."""
    sonde = ('<?xml version="1.0" encoding="UTF-8"?><e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope" '
             'xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing" xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery" '
             'xmlns:dn="http://www.onvif.org/ver10/network/wsdl"><e:Header><w:MessageID>uuid:%s</w:MessageID>'
             '<w:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To><w:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action>'
             '</e:Header><e:Body><d:Probe><d:Types>dn:NetworkVideoTransmitter</d:Types></d:Probe></e:Body></e:Envelope>') % uuid.uuid4()
    trouve = {}
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.bind((ip_locale, 0)); s.settimeout(0.5)
        s.sendto(sonde.encode(), ("239.255.255.250", 3702))
        fin = time.time() + duree
        while time.time() < fin:
            try:
                data, addr = s.recvfrom(65535)
            except socket.timeout:
                continue
            txt = data.decode("utf-8", "replace")
            m = re.search(r"onvif://www\.onvif\.org/(?:name|hardware)/([^\s<]+)", txt)
            trouve[addr[0]] = (m.group(1).replace("%20", " ") if m else "")
    except OSError:
        pass
    finally:
        s.close()
    return trouve


def port_ouvert(ip, port, delai=0.7):
    try:
        with socket.create_connection((ip, port), timeout=delai):
            return True
    except OSError:
        return False


def scanner_ports(reseau, exclure, delai=0.7):
    hotes = [str(h) for h in reseau.hosts() if str(h) not in exclure]
    taches = [(h, p) for h in hotes for p in PORTS]
    ouverts = {}
    with ThreadPoolExecutor(max_workers=200) as ex:
        for (h, p), ok in zip(taches, ex.map(lambda t: port_ouvert(t[0], t[1], delai), taches)):
            if ok:
                ouverts.setdefault(h, []).append(p)
    return ouverts


# ----------------------------------------------------------------------------- RTSP (DESCRIBE)
def md5(s):
    return hashlib.md5(s.encode("utf-8")).hexdigest()


def rtsp(ip, port, chemin, auth=None, methode="DESCRIBE", cseq=1):
    """Envoie une requête RTSP. Retourne (code, [en-têtes WWW-Authenticate])."""
    uri = f"rtsp://{ip}:{port}/{chemin}"
    req = f"{methode} {uri} RTSP/1.0\r\nCSeq: {cseq}\r\nUser-Agent: CameraSurveillance\r\nAccept: application/sdp\r\n"
    if auth:
        req += "Authorization: " + auth(methode, uri) + "\r\n"
    req += "\r\n"
    try:
        with socket.create_connection((ip, port), timeout=3) as s:
            s.settimeout(3); s.sendall(req.encode())
            data = b""
            while b"\r\n\r\n" not in data and len(data) < 16384:
                bloc = s.recv(4096)
                if not bloc:
                    break
                data += bloc
    except OSError:
        return None, []
    tete = data.decode("utf-8", "replace").split("\r\n\r\n")[0].split("\r\n")
    m = re.match(r"RTSP/1\.\d (\d{3})", tete[0]) if tete else None
    if not m:
        return None, []
    return int(m.group(1)), [l.split(":", 1)[1].strip() for l in tete[1:] if l.lower().startswith("www-authenticate:")]


def fabrique_auth(defis, utilisateur, mdp):
    """Construit l'en-tête Authorization (Digest de préférence, sinon Basic) à partir du défi reçu."""
    digest = next((d for d in defis if d.lower().startswith("digest")), None)
    if digest:
        p = dict(re.findall(r'(\w+)="?([^",]+)"?', digest[6:]))
        realm, nonce, qop, opaque = p.get("realm", ""), p.get("nonce", ""), p.get("qop", ""), p.get("opaque", "")

        def f(methode, uri):
            ha1 = md5(f"{utilisateur}:{realm}:{mdp}")
            ha2 = md5(f"{methode}:{uri}")
            h = f'Digest username="{utilisateur}", realm="{realm}", nonce="{nonce}", uri="{uri}"'
            if "auth" in qop:
                nc, cn = "00000001", uuid.uuid4().hex[:16]
                h += f', response="{md5(f"{ha1}:{nonce}:{nc}:{cn}:auth:{ha2}")}", qop=auth, nc={nc}, cnonce="{cn}"'
            else:
                h += f', response="{md5(f"{ha1}:{nonce}:{ha2}")}"'
            if opaque:
                h += f', opaque="{opaque}"'
            return h
        return f
    if any(d.lower().startswith("basic") for d in defis):
        b = base64.b64encode(f"{utilisateur}:{mdp}".encode()).decode()
        return lambda methode, uri: "Basic " + b
    return None


def sonde_sans_mdp(ip, port):
    """Retourne ('ouvert', chemin) | ('protege', defis) | ('rtsp-inconnu', None) | ('non-rtsp', None)."""
    code, _ = rtsp(ip, port, "", methode="OPTIONS")
    if code is None:
        return "non-rtsp", None
    defis = []
    for i, chemin in enumerate(CHEMINS):
        code, d = rtsp(ip, port, chemin, cseq=i + 2)
        if code == 200:
            return "ouvert", chemin
        if code == 401:
            defis = d or defis
            return "protege", defis        # une caméra protégée répond 401 quelle que soit l'adresse
    return "rtsp-inconnu", None


def chemin_avec_mdp(ip, port, defis, utilisateur, mdp, chemins=None):
    """Retourne ('ok', chemin) | ('refuse', None) | ('inconnu', None). S'arrête au PREMIER refus (anti-verrouillage)."""
    auth = fabrique_auth(defis, utilisateur, mdp)
    if not auth:
        return "refuse", None
    for i, chemin in enumerate(chemins if chemins is not None else CHEMINS):
        code, _ = rtsp(ip, port, chemin, auth=auth, cseq=i + 20)
        if code == 200:
            return "ok", chemin
        if code in (401, 403):
            return "refuse", None
    return "inconnu", None


# ----------------------------------------------------------------------------- ajout
def deja_connues():
    try:
        cfg = json.loads(CAMERAS_JSON.read_text(encoding="utf-8-sig"))
    except Exception:
        return set()
    hotes = set()
    for c in cfg.get("cameras", []):
        m = re.match(r"^[a-z]+://([^/:@]+)", c.get("url", "") or "")
        if m:
            hotes.add(m.group(1))
    return hotes


def ajouter(nom, url, utilisateur=None, mdp=None, mac=None):
    args = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(AJOUTER), "-Type", "rtsp", "-Nom", nom, "-Url", url]
    if mac:
        args += ["-Mac", mac]
    if utilisateur:
        args += ["-Utilisateur", utilisateur, "-MotDePasseStdin"]
    entree = (mdp + "\r\n").encode("utf-8") if utilisateur else None
    r = subprocess.run(args, input=entree, capture_output=True, timeout=180, creationflags=0x08000000)
    sortie = r.stdout.decode("oem", "replace")
    if r.returncode != 0:
        m = re.search(r"ERREUR: (.+)", sortie)
        return False, (m.group(1).strip() if m else "échec")
    return True, "ajoutée"


def demander_identifiants(ip, etiquette, deja):
    """Demande utilisateur / mot de passe (masqué). Retourne (utilisateur, mdp) ou None pour passer."""
    print(f"\n  {ip}  {etiquette} — cette caméra demande un mot de passe.")
    if deja:
        rep = input(f"  Essayer les mêmes identifiants que précédemment (utilisateur « {deja[0]} ») ? [O/n] ").strip().lower()
        if rep in ("", "o", "y", "oui"):
            return deja
    u = input("  Utilisateur (Entrée = passer cette caméra) : ").strip()
    if not u:
        return None
    return u, getpass.getpass("  Mot de passe (saisie masquée) : ")


def table_arp():
    """{ip: mac} d'après la table ARP de Windows (remplie par le scan)."""
    out = subprocess.run(["arp", "-a"], capture_output=True, creationflags=0x08000000).stdout.decode("oem", "replace")
    return {m.group(1): m.group(2).lower() for m in re.finditer(r"(\d+\.\d+\.\d+\.\d+)\s+([0-9a-fA-F]{2}(?:-[0-9a-fA-F]{2}){5})\s+\w+", out)}


def assembler_reseaux(a, progress=print):
    """Réseaux à scanner : [(adresse de ce PC ou '', réseau, nom, délai)] et adresses de ce PC."""
    reseaux, ips_pc = [], set()
    for ip, net, nom in ([] if a.sans_local else reseaux_locaux()):
        reseaux.append((ip, net, nom, a.delai)); ips_pc.add(ip)
    connus = [net for _, net, _, _ in reseaux]
    for cidr in list(dict.fromkeys(mes_reseaux() + (a.reseau or []))):
        net = reseau_manuel(cidr)
        if not any(net == x for x in connus):
            reseaux.append(("", net, "indiqué", max(a.delai, 1.5))); connus.append(net)
    if not a.sans_routes:                              # autres réseaux privés joignables par routeur / VPN
        for cidr, passerelle in routes_privees(connus)[:8]:
            net = ipaddress.ip_network(cidr)
            if net.num_addresses > PRIVE_MAX_HOTES:
                progress(f"  (Réseau joignable {net} via {passerelle} ignoré : trop grand ; indiquez le sous-réseau exact avec --reseau.)")
                continue
            reseaux.append(("", net, f"joignable via {passerelle}", max(a.delai, 1.5))); connus.append(net)
    return reseaux, ips_pc


def decouvrir(reseaux, exclure, progress=print):
    """Appareils qui ont un port RTSP ouvert ou répondent à ONVIF : {ip: {"ports": [...], "info": ""}}."""
    candidates = {}
    for ip, net, _, delai in reseaux:
        progress(f"  Recherche {'ONVIF + ' if ip else ''}ports RTSP {PORTS} sur {net}…")
        for h, ports in scanner_ports(net, exclure, delai).items():
            candidates.setdefault(h, {"ports": [], "info": ""})["ports"] += ports
        if ip:
            for h, info in onvif(ip).items():
                if h not in exclure:
                    c = candidates.setdefault(h, {"ports": [], "info": ""})
                    c["info"] = info or c["info"]
    return candidates


def analyser(h, cand, connues, arp):
    base = {"ip": h, "info": cand["info"], "mac": arp.get(h, ""), "deja": h in connues}
    for p in sorted(set(cand["ports"])) or list(PORTS):
        etat, val = sonde_sans_mdp(h, p)
        if etat != "non-rtsp":
            return {**base, "port": p, "etat": etat, "chemin": val if etat == "ouvert" else ""}
    return {**base, "port": None, "etat": "onvif-seulement", "chemin": ""}


def mode_json(a):
    def prog(t):
        print(json.dumps({"progress": t}, ensure_ascii=False), flush=True)
    reseaux, ips_pc = assembler_reseaux(a, prog)
    if not reseaux:
        print(json.dumps({"erreur": "Aucun réseau privé à scanner (êtes-vous connecté au Wi-Fi ou au câble ?)."}, ensure_ascii=False)); return
    for ip, net, nom, _ in reseaux:
        prog(f"Réseau : {net} ({nom})")
    exclure = set() if a.inclure_moi else (ips_pc | adresses_de_ce_pc())
    cand = decouvrir(reseaux, exclure, prog)
    prog(f"{len(cand)} appareil(s) à examiner…")
    arp, connues = table_arp(), deja_connues()
    with ThreadPoolExecutor(max_workers=16) as ex:
        res = list(ex.map(lambda h: analyser(h, cand[h], connues, arp), sorted(cand, key=lambda x: ipaddress.ip_address(x))))
    print(json.dumps({"resultat": res, "reseaux": [str(n) for _, n, _, _ in reseaux]}, ensure_ascii=False), flush=True)


CHEMIN_OK = re.compile(r"^[A-Za-z0-9_./?=&%:+-]{0,120}$")


def mode_ajouter_json():
    """Ajoute la sélection reçue (JSON sur stdin). Les mots de passe ne sont ni affichés ni enregistrés ailleurs que chiffrés (DPAPI)."""
    donnees = json.loads(sys.stdin.buffer.read().decode("utf-8"))
    sortie = []
    for it in donnees.get("items", [])[:20]:
        ip = str(it.get("ip", ""))
        r = {"ip": ip, "ok": False, "message": ""}
        try:
            adr = ipaddress.ip_address(ip)
            if adr.version != 4 or not adr.is_private:
                raise ValueError("adresse non privée")
            port = int(it.get("port") or 0)
            if not 1 <= port <= 65535:
                raise ValueError("port invalide")
            nom = re.sub(r"[\x00-\x1f]", "", str(it.get("nom") or f"Caméra {ip}")).strip().lstrip("-")[:60] or f"Caméra {ip}"
            chemin = str(it.get("chemin") or "").strip().lstrip("/")
            if not CHEMIN_OK.match(chemin):
                raise ValueError("adresse du flux invalide")
            u = str(it.get("utilisateur") or "").strip()
            mdp = str(it.get("mot_de_passe") or "")
            mac = str(it.get("mac") or "").lower()
            if mac and not re.match(r"^[0-9a-f]{2}(-[0-9a-f]{2}){5}$", mac):
                mac = ""
            etat, val = sonde_sans_mdp(ip, port)
            if etat == "non-rtsp":
                raise ValueError("plus de réponse RTSP sur ce port")
            if etat == "ouvert":
                url_chemin, u, mdp = (chemin or val), "", ""
            elif u and mdp:
                verdict, trouve = chemin_avec_mdp(ip, port, val, u, mdp, [chemin] if chemin else None)
                if verdict == "refuse":
                    raise ValueError("identifiants refusés (une seule tentative faite, pour ne pas verrouiller la caméra)")
                if verdict == "inconnu":
                    raise ValueError("identifiants acceptés, mais l'adresse du flux est inconnue : indiquez-la")
                url_chemin = trouve if trouve is not None else chemin
            elif etat == "protege":
                raise ValueError("cette caméra demande un mot de passe")
            else:
                if not chemin:
                    raise ValueError("adresse du flux inconnue : indiquez-la")
                url_chemin = chemin
            ok, msg = ajouter(nom, f"rtsp://{ip}:{port}/{url_chemin}", u or None, mdp or None, mac or None)
            r.update(ok=ok, message=msg)
        except Exception as e:                           # noqa: BLE001
            r["message"] = str(e)
        it["mot_de_passe"] = ""
        sortie.append(r)
    print(json.dumps({"resultats": sortie}, ensure_ascii=False), flush=True)


def main():
    for flux in (sys.stdout, sys.stderr):                     # jamais de plantage sur un caractère que la console ne sait pas afficher
        try:
            flux.reconfigure(errors="replace")
        except Exception:
            pass
    ap = argparse.ArgumentParser(description="Cherche les caméras du réseau local et les ajoute.")
    ap.add_argument("--simuler", action="store_true", help="n'ajoute rien")
    ap.add_argument("--sans-questions", action="store_true", help="n'ajoute que les caméras sans mot de passe")
    ap.add_argument("--reseau", action="append", help="réseau privé supplémentaire à scanner, ex. 192.168.2.0/24")
    ap.add_argument("--ajouter-reseau", action="append", help="enregistre un de VOS réseaux (reseaux.json)")
    ap.add_argument("--retirer-reseau", action="append", help="retire un réseau enregistré")
    ap.add_argument("--sans-local", action="store_true", help="ne scanne pas le réseau de ce PC")
    ap.add_argument("--sans-routes", action="store_true", help="ne scanne pas les autres réseaux joignables par routeur / VPN")
    ap.add_argument("--json", action="store_true", help="(tableau de bord) scanne et affiche le résultat en JSON, sans rien ajouter")
    ap.add_argument("--ajouter-json", action="store_true", help="(tableau de bord) ajoute la sélection reçue en JSON sur l'entrée standard")
    ap.add_argument("--lister-wifi", action="store_true", help="liste les réseaux Wi-Fi visibles (aucune connexion)")
    ap.add_argument("--delai", type=float, default=0.7, help="délai de connexion (s), à augmenter pour un réseau lointain")
    ap.add_argument("--inclure-moi", action="store_true", help=argparse.SUPPRESS)   # pour les tests
    a = ap.parse_args()
    interactif = sys.stdin.isatty() and not a.sans_questions
    if a.json:
        return mode_json(a)
    if a.ajouter_json:
        return mode_ajouter_json()

    if a.lister_wifi:
        print("Réseaux Wi-Fi visibles depuis ce PC (information seulement ; le script ne se connecte à aucun réseau) :")
        print(wifi_visibles())
        print("Pour scanner l'un de VOS autres réseaux : connectez ce PC à ce Wi-Fi vous-même (ou utilisez votre VPN), puis relancez ce script.")
        return
    if a.retirer_reseau or a.ajouter_reseau:
        liste = mes_reseaux()
        for r in a.retirer_reseau or []:
            liste = [x for x in liste if x != str(reseau_manuel(r))]
        for r in a.ajouter_reseau or []:
            net = reseau_manuel(r)
            liste.append(str(net)); print(f"Réseau {net} enregistré dans reseaux.json.")
        ecrire_reseaux(liste)
        print("Réseaux enregistrés : " + (", ".join(sorted(set(liste))) or "aucun"))
        return

    print("=== Recherche des caméras sur vos réseaux ===")
    reseaux, ips_pc = assembler_reseaux(a)
    if not reseaux:
        sys.exit("Aucun réseau à scanner (êtes-vous connecté au Wi-Fi ou au câble ? sinon indiquez --reseau 192.168.x.0/24).")
    for ip, net, nom, _ in reseaux:
        print(f"  Réseau : {net}  ({nom}{', ce PC = ' + ip if ip else ''})")
    exclure = set() if a.inclure_moi else (ips_pc | adresses_de_ce_pc())
    candidates = decouvrir(reseaux, exclure)
    connues = deja_connues()
    if not candidates:
        print("\nAucune caméra trouvée. Elle doit être allumée, joignable depuis ce PC, avec RTSP/ONVIF activé dans ses réglages. (ONVIF ne traverse pas les routeurs : sur un autre réseau, seule la recherche des ports RTSP 554/8554/10554/555 fonctionne.)")
        return

    ajoutees, protegees_passees, inconnues, echecs, existantes = [], [], [], [], []
    ident = None
    for h in sorted(candidates, key=lambda x: ipaddress.ip_address(x)):
        info = candidates[h]["info"]
        etiq = f"[{info}]" if info else ""
        if h in connues:
            existantes.append(h); print(f"\n  {h}  {etiq} déjà dans la surveillance : ignorée.")
            continue
        ports = sorted(set(candidates[h]["ports"])) or list(PORTS)
        resultat = None
        for p in ports:
            etat, val = sonde_sans_mdp(h, p)
            if etat != "non-rtsp":
                resultat = (p, etat, val); break
        if not resultat:
            print(f"\n  {h}  {etiq} répond (ONVIF) mais aucun flux RTSP sur {ports} : à ajouter à la main.")
            inconnues.append(h); continue
        p, etat, val = resultat
        nom = (f"Caméra {h}" + (f" ({info})" if info else ""))[:60]
        if etat == "ouvert":
            url = f"rtsp://{h}:{p}/{val}"
            print(f"\n  {h}:{p}  {etiq} flux libre trouvé : {url}")
            if a.simuler:
                ajoutees.append((h, "(simulation)")); continue
            ok, msg = ajouter(nom, url)
            (ajoutees if ok else echecs).append((h, msg)); print(f"     -> {msg}")
        elif etat == "protege":
            if not interactif:
                print(f"\n  {h}:{p}  {etiq} protégée par mot de passe : à ajouter avec une saisie (relancez sans --sans-questions).")
                protegees_passees.append(h); continue
            mdp = None
            for essai in (1, 2):
                saisie = demander_identifiants(h, etiq, ident)
                if not saisie:
                    protegees_passees.append(h); break
                u, mdp = saisie
                verdict, chemin = chemin_avec_mdp(h, p, val, u, mdp)
                if verdict == "ok":
                    ident = (u, mdp)
                    url = f"rtsp://{h}:{p}/{chemin}"
                    print(f"     Identifiants acceptés, flux : {url}")
                    if a.simuler:
                        ajoutees.append((h, "(simulation)")); break
                    ok, msg = ajouter(nom, url, u, mdp)
                    (ajoutees if ok else echecs).append((h, msg)); print(f"     -> {msg}")
                    break
                if verdict == "inconnu":
                    print("     Identifiants acceptés, mais l'adresse du flux n'est pas parmi les adresses courantes : à ajouter à la main (voir l'aide-mémoire).")
                    inconnues.append(h); break
                print("     Identifiants refusés (une seule tentative a été faite pour ne pas verrouiller la caméra).")
                ident = None
                if essai == 2:
                    protegees_passees.append(h)
            mdp = None
        else:
            print(f"\n  {h}:{p}  {etiq} serveur RTSP trouvé, mais l'adresse du flux n'est pas parmi les adresses courantes : à ajouter à la main.")
            inconnues.append(h)

    print("\n=== Résumé ===")
    print(f"  Ajoutées : {len(ajoutees)}" + ("".join(f"\n    - {h} {m}" for h, m in ajoutees)))
    if echecs:
        print(f"  Échecs   : {len(echecs)}" + "".join(f"\n    - {h} : {m}" for h, m in echecs))
    if protegees_passees:
        print("  Protégées, non ajoutées : " + ", ".join(protegees_passees))
    if inconnues:
        print("  À ajouter à la main : " + ", ".join(inconnues) + "  (tableau de bord > ➕ Caméra > Caméra IP)")
    if existantes:
        print("  Déjà présentes : " + ", ".join(existantes))
    if ajoutees and not a.simuler:
        print("  Elles apparaissent dans le tableau de bord dans quelques secondes (onglet + mosaïque).")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\nInterrompu.")
