#!/usr/bin/env python3
"""Heimserver-Härtungsübersicht: kleiner Webserver ohne Abhängigkeiten.

Läuft unprivilegiert im Container. Er liest nur die Statusdatei, die ein
root-Dienst auf dem Host erzeugt, und legt für fest vorgegebene Aktionen
eine Anforderungsdatei ab. Er führt selbst keine Befehle aus.
"""
import hashlib
import hmac
import json
import os
import re
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BASE = os.environ.get("HUI_BASE", "/data")
STATIC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "static")
PORT = int(os.environ.get("HUI_PORT", "8850"))

SESSION_MAX = 8 * 3600      # längste Sitzungsdauer
SESSION_IDLE = 30 * 60      # Abmeldung nach Leerlauf
LOCK_TRIES = 5              # Fehlversuche ...
LOCK_WINDOW = 10 * 60       # ... in diesem Zeitraum sperren die Anmeldung
COOKIE = "hui_session"

# Nur diese Aktionen lassen sich anfordern; der Host prüft dieselbe Liste erneut.
ACTIONS = {
    "refresh": "Status neu einlesen",
    "oscap-scan": "OpenSCAP-Messung starten",
    "aide-check": "AIDE-Integritätsprüfung starten",
    "backup": "Backup jetzt starten",
}

STATIC_FILES = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/index.html": ("index.html", "text/html; charset=utf-8"),
    "/app.css": ("app.css", "text/css; charset=utf-8"),
    "/app.js": ("app.js", "application/javascript; charset=utf-8"),
    "/favicon.svg": ("favicon.svg", "image/svg+xml"),
}

_lock = threading.Lock()
_sessions = {}
_failures = []


def _load_json(path, default=None):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return default


def check_password(password):
    auth = _load_json(os.path.join(BASE, "auth.json"))
    if not auth or auth.get("algo") != "pbkdf2_sha256":
        return False
    try:
        salt = bytes.fromhex(auth["salt"])
        want = bytes.fromhex(auth["hash"])
        rounds = int(auth["iterations"])
    except (KeyError, ValueError):
        return False
    got = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, rounds)
    return hmac.compare_digest(got, want)


def locked_seconds():
    now = time.time()
    with _lock:
        _failures[:] = [t for t in _failures if now - t < LOCK_WINDOW]
        if len(_failures) >= LOCK_TRIES:
            return int(LOCK_WINDOW - (now - _failures[0])) + 1
    return 0


def new_session():
    token = secrets.token_urlsafe(32)
    now = time.time()
    with _lock:
        for key in [k for k, s in _sessions.items() if now - s["last"] > SESSION_IDLE]:
            del _sessions[key]
        _sessions[token] = {"created": now, "last": now}
    return token


def valid_session(token):
    if not token:
        return False
    now = time.time()
    with _lock:
        sess = _sessions.get(token)
        if not sess:
            return False
        if now - sess["created"] > SESSION_MAX or now - sess["last"] > SESSION_IDLE:
            del _sessions[token]
            return False
        sess["last"] = now
    return True


class Handler(BaseHTTPRequestHandler):
    server_version = "hui"
    sys_version = ""
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # nur Wichtiges ins Journal
        return

    # ---- Hilfen ----------------------------------------------------------
    def _headers(self, status, ctype, length, extra=None):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(length))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'",
        )
        for key, value in (extra or {}).items():
            self.send_header(key, value)
        self.end_headers()

    def _json(self, status, obj, extra=None):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self._headers(status, "application/json; charset=utf-8", len(body), extra)
        self.wfile.write(body)

    def _token(self):
        for part in (self.headers.get("Cookie") or "").split(";"):
            name, _, value = part.strip().partition("=")
            if name == COOKIE:
                return value
        return ""

    def _authed(self):
        return valid_session(self._token())

    def _cookie(self, token, max_age):
        secure = "; Secure" if (self.headers.get("X-Forwarded-Proto") or "").lower() == "https" else ""
        return f"{COOKIE}={token}; Path=/; HttpOnly; SameSite=Strict; Max-Age={max_age}{secure}"

    def _body(self):
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            return None
        if length < 0 or length > 4096:
            return None
        try:
            data = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return None
        return data if isinstance(data, dict) else None

    # ---- GET -------------------------------------------------------------
    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path in STATIC_FILES:
            name, ctype = STATIC_FILES[path]
            try:
                with open(os.path.join(STATIC, name), "rb") as fh:
                    body = fh.read()
            except OSError:
                return self._json(404, {"error": "nicht gefunden"})
            self._headers(200, ctype, len(body))
            self.wfile.write(body)
            return
        if path == "/api/session":
            return self._json(200, {"authenticated": self._authed(), "configured": os.path.exists(os.path.join(BASE, "auth.json"))})
        if not path.startswith("/api/"):
            return self._json(404, {"error": "nicht gefunden"})
        if not self._authed():
            return self._json(401, {"error": "nicht angemeldet"})
        if path == "/api/status":
            status = _load_json(os.path.join(BASE, "status.json"))
            if status is None:
                return self._json(503, {"error": "Noch kein Status vorhanden. Der Sammeldienst läuft alle 10 Minuten."})
            return self._json(200, status)
        if path == "/api/actions":
            out = []
            for name, label in ACTIONS.items():
                result = _load_json(os.path.join(BASE, "results", name + ".json"), {})
                pending = os.path.lexists(os.path.join(BASE, "requests", name + ".req"))
                out.append({"name": name, "label": label, "pending": pending, "result": result})
            return self._json(200, {"actions": out})
        return self._json(404, {"error": "nicht gefunden"})

    # ---- POST ------------------------------------------------------------
    def do_POST(self):
        path = self.path.split("?", 1)[0]
        # Schutz vor fremden Seiten: eigener Header, den Formulare nicht setzen können
        data = self._body()  # immer zuerst lesen, sonst bleibt der Rest in der Verbindung liegen
        if data is None or self.headers.get("X-Requested-With") != "hui":
            self.close_connection = True
            return self._json(400, {"error": "ungültige Anfrage"})

        if path == "/api/login":
            wait = locked_seconds()
            if wait:
                return self._json(429, {"error": f"Zu viele Fehlversuche. Erneut möglich in {wait // 60 + 1} Minuten."})
            password = data.get("password")
            if isinstance(password, str) and 0 < len(password) <= 256 and check_password(password):
                token = new_session()
                print("Anmeldung erfolgreich", flush=True)
                return self._json(200, {"ok": True}, {"Set-Cookie": self._cookie(token, SESSION_MAX)})
            with _lock:
                _failures.append(time.time())
            print("Anmeldung fehlgeschlagen", flush=True)
            time.sleep(1)
            return self._json(401, {"error": "Kennwort falsch."})

        if path == "/api/logout":
            with _lock:
                _sessions.pop(self._token(), None)
            return self._json(200, {"ok": True}, {"Set-Cookie": self._cookie("", 0)})

        if not self._authed():
            return self._json(401, {"error": "nicht angemeldet"})

        if path == "/api/action":
            name = data.get("name")
            if not isinstance(name, str) or name not in ACTIONS or not re.fullmatch(r"[a-z-]+", name):
                return self._json(400, {"error": "unbekannte Aktion"})
            req = os.path.join(BASE, "requests", name + ".req")
            try:
                fd = os.open(req, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
                os.close(fd)
            except FileExistsError:
                return self._json(200, {"ok": True, "note": "läuft bereits oder ist angefordert"})
            except OSError as exc:
                return self._json(500, {"error": f"Anforderung nicht möglich: {exc.strerror}"})
            print(f"Aktion angefordert: {name}", flush=True)
            return self._json(200, {"ok": True})

        return self._json(404, {"error": "nicht gefunden"})


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):  # abgebrochene Verbindungen nicht als Absturz protokollieren
        print("Verbindung abgebrochen", flush=True)


def main():
    server = Server(("0.0.0.0", PORT), Handler)
    print(f"Härtungsübersicht lauscht auf Port {PORT}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
