"""The Price History addon on disk: what's installed, installing and updating it (from
GitHub or the copy bundled with the app), backups, restoring and uninstalling, plus the
check for app updates. Data.lua and DataExtra.lua belong to the feed: nothing here copies,
replaces or restores them; only uninstalling the addon removes them with its folder."""
import base64
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile

import core
from core import ADDON, FEED_FILES, log

GITHUB_API = "https://api.github.com"
MAX_DOWNLOAD = 60_000_000
KEEP_BACKUPS = 8
CHECK_EVERY = 6 * 3600
ADDON_ZIP = re.compile(r"PriceHistory-(\d+(?:\.\d+)*)\.zip")
SETUP_EXE = re.compile(r"PriceHistoryFeed-Setup-(\d+(?:\.\d+)*)\.exe")


class UpdateError(Exception):
    """A problem to show the user as it is."""


def vkey(v):
    return tuple(int(x) for x in re.findall(r"\d+", v or ""))


def newer(a, b):
    """True when version a is newer than b (None counts as oldest)."""
    return bool(a) and vkey(a) > vkey(b)


# --- the .toc -------------------------------------------------------------------
def toc_version_text(text):
    m = re.search(r"^##\s*Version:\s*(\S+)", text or "", re.M)
    return m.group(1) if m else None


def toc_entries(text):
    """Files the .toc loads, as relative paths (UI\\Core.lua), minus the feed's files."""
    out = []
    for line in (text or "").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            rel = os.path.normpath(line.replace("\\", "/"))
            if rel not in FEED_FILES and rel not in out and not rel.startswith(("..", os.sep)) \
                    and not os.path.isabs(rel):
                out.append(rel)
    return out


def _read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def toc_version(folder):
    return toc_version_text(_read(os.path.join(folder, f"{ADDON}.toc"))) if folder else None


def installed(addon_dir):
    return bool(addon_dir) and os.path.isfile(os.path.join(addon_dir, f"{ADDON}.toc"))


def addon_files(src):
    """The addon's files in src, relative to it: the .toc, Bindings.xml and every file the
    .toc lists (UI\\*.lua included), minus Data.lua and DataExtra.lua."""
    text = _read(os.path.join(src, f"{ADDON}.toc"))
    if text is None:
        return []
    files = [f"{ADDON}.toc", "Bindings.xml"] + [f for f in toc_entries(text) if f != "Bindings.xml"]
    return [f for f in files if os.path.isfile(os.path.join(src, f))]


# --- what's installed and what's available --------------------------------------
def status(settings):
    """Everything the interface shows about the addon:
    state: 'nofolder' | 'missing' | 'older' | 'current' | 'newer'
    installed, bundled, github: versions (None when unknown)
    best, best_source: the newest available version and where it comes from ('github' | 'bundled')
    """
    d = settings["addon_dir"]
    latest = settings["latest"].get("addon") or {}
    gh = latest.get("version") if latest.get("channel") == settings["update_channel"] else None
    out = {"folder": d, "installed": toc_version(d) if installed(d) else None,
           "bundled": toc_version(core.bundled_addon_dir()), "github": gh,
           "github_info": latest if gh else None, "source": settings["addon_source"]}
    best, src = None, None
    for v, s in ((gh, "github"), (out["bundled"], "bundled")):
        if v and (best is None or newer(v, best)):
            best, src = v, s
    out["best"], out["best_source"] = best, src
    if not d or core.check_addon_dir(d):
        out["state"] = "nofolder"
    elif not out["installed"]:
        out["state"] = "missing"
    elif best and newer(best, out["installed"]):
        out["state"] = "older"
    elif best and newer(out["installed"], best):
        out["state"] = "newer"
    else:
        out["state"] = "current"
    return out


# --- installing -------------------------------------------------------------------
def _backup(addon_dir, data_dir, files, tag):
    files = [f for f in files if os.path.isfile(os.path.join(addon_dir, f))]
    if not files:
        return None
    v = toc_version(addon_dir) or "unknown"
    bak = os.path.join(data_dir, f"addon-backup-{time.strftime('%Y%m%d-%H%M%S')}-{v}-{tag}")
    for f in files:
        os.makedirs(os.path.dirname(os.path.join(bak, f)), exist_ok=True)
        shutil.copy2(os.path.join(addon_dir, f), os.path.join(bak, f))
    log.info(f"saved addon {v} to {bak}")
    prune_backups(data_dir)
    return bak


def install_from(src, addon_dir, data_dir, source=""):
    """Copy the addon in src into addon_dir. The files it replaces or makes unused go to a
    backup folder in data_dir first. Data.lua and DataExtra.lua are never touched.
    Returns the version installed."""
    if core.check_addon_dir(addon_dir):
        raise UpdateError(f"{os.path.dirname(addon_dir)} doesn't exist. Is WoW: Forever installed there?")
    files = addon_files(src)
    if f"{ADDON}.toc" not in files:
        raise UpdateError(f"There's no {ADDON}.toc in {src}.")
    missing = [f for f in toc_entries(_read(os.path.join(src, f"{ADDON}.toc"))) if f not in files]
    if missing:
        raise UpdateError(f"That copy of the addon is incomplete: {', '.join(missing[:5])} missing.")
    old = addon_files(addon_dir) if installed(addon_dir) else []
    stale = [f for f in old if f not in files]
    _backup(addon_dir, data_dir, sorted(set(old) | set(files)), "replaced")
    os.makedirs(addon_dir, exist_ok=True)
    for f in files:
        dst = os.path.join(addon_dir, f)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        tmp = os.path.join(os.path.dirname(dst), f".{os.path.basename(f)}.tmp")
        shutil.copyfile(os.path.join(src, f), tmp)
        os.replace(tmp, dst)
    for f in stale:
        try:
            os.remove(os.path.join(addon_dir, f))
        except OSError:
            pass
    v = toc_version(src)
    log.info(f"installed Price History {v}{' from ' + source if source else ''} in {addon_dir}"
             + (f"; removed {len(stale)} unused file(s)" if stale else ""))
    return v


def install_bundled(addon_dir, data_dir):
    return install_from(core.bundled_addon_dir(), addon_dir, data_dir, "the copy bundled with the app")


def backups(data_dir):
    """[(folder, version, time)] of the addon backups, newest first."""
    out = []
    try:
        names = os.listdir(data_dir)
    except OSError:
        return out
    for n in names:
        p = os.path.join(data_dir, n)
        if n.startswith("addon-backup-") and os.path.isdir(p) and installed(p):
            out.append((p, toc_version(p) or "?", os.path.getmtime(os.path.join(p, f"{ADDON}.toc"))))
    m = re.compile(r"addon-backup-(\d{8}-\d{6})")
    out.sort(key=lambda b: (m.match(os.path.basename(b[0])) or [None, ""])[1] or str(b[2]), reverse=True)
    return out


def prune_backups(data_dir, keep=KEEP_BACKUPS):
    for p, _v, _t in backups(data_dir)[keep:]:
        shutil.rmtree(p, ignore_errors=True)


def restore(backup_dir, addon_dir, data_dir):
    return install_from(backup_dir, addon_dir, data_dir, f"backup {os.path.basename(backup_dir)}")


# --- uninstalling -----------------------------------------------------------------
def saved_variables(addon_dir):
    """The addon's saved settings: WTF\\Account\\<account>\\SavedVariables\\PriceHistory.lua(.bak)."""
    wtf = os.path.join(core.game_dir(addon_dir), "WTF", "Account")
    out = []
    try:
        accounts = os.listdir(wtf)
    except OSError:
        return out
    for a in accounts:
        for name in (f"{ADDON}.lua", f"{ADDON}.lua.bak"):
            p = os.path.join(wtf, a, "SavedVariables", name)
            if os.path.isfile(p):
                out.append(p)
    return out


def move_saved_variables(addon_dir, data_dir, bak=None):
    """Move the addon's saved settings (every account's) into bak, or a new backup folder in
    data_dir, under SavedVariables\\<account>. Returns the number of files moved."""
    moved = 0
    for p in saved_variables(addon_dir):
        acct = os.path.basename(os.path.dirname(os.path.dirname(p)))
        dst_dir = bak or os.path.join(data_dir, f"addon-backup-{time.strftime('%Y%m%d-%H%M%S')}-saved-settings")
        os.makedirs(os.path.join(dst_dir, "SavedVariables", acct), exist_ok=True)
        shutil.move(p, os.path.join(dst_dir, "SavedVariables", acct, os.path.basename(p)))
        moved += 1
    if moved:
        log.info(f"moved {moved} saved-settings file(s) to {bak or data_dir}")
    return moved


def uninstall(addon_dir, data_dir, saved=False):
    """Remove the addon's folder (prices included). The addon files and, with saved, the
    saved settings are moved to a backup folder first, so it can be restored."""
    if not addon_dir or os.path.basename(os.path.normpath(addon_dir)).lower() != ADDON.lower() \
            or not os.path.isdir(addon_dir):
        raise UpdateError(f"{addon_dir} isn't the Price History addon folder.")
    if not installed(addon_dir) and os.listdir(addon_dir):
        raise UpdateError(f"{addon_dir} doesn't look like the Price History addon (no {ADDON}.toc); left alone.")
    bak = _backup(addon_dir, data_dir, addon_files(addon_dir), "uninstalled")
    moved = move_saved_variables(addon_dir, data_dir, bak) if saved else 0
    shutil.rmtree(addon_dir)
    log.info(f"uninstalled the addon from {addon_dir}" + (f", moved {moved} saved-settings file(s)" if moved else ""))
    return bak


# --- GitHub -------------------------------------------------------------------------
class _DropAuthOnRedirect(urllib.request.HTTPRedirectHandler):
    """GitHub sends downloads on to a signed URL on another host, which refuses a second
    credential: send the token to api.github.com only."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is not None and urllib.parse.urlsplit(newurl).netloc != urllib.parse.urlsplit(req.full_url).netloc:
            new.remove_header("Authorization")
        return new


class GitHub:
    def __init__(self, repo, token=""):
        self.repo = (repo or core.GITHUB_REPO).strip().strip("/")
        if not re.fullmatch(r"[\w.-]+/[\w.-]+", self.repo):
            raise UpdateError(f"\"{repo}\" isn't a GitHub repository. Write it as owner/name.")
        self.token = token
        self.opener = urllib.request.build_opener(_DropAuthOnRedirect)

    def get(self, url, accept="application/vnd.github+json", limit=2_000_000, progress=None):
        if url.startswith("/"):
            url = GITHUB_API + url
        h = {"User-Agent": f"PriceHistoryFeed/{core.APP_VERSION}", "Accept": accept,
             "X-GitHub-Api-Version": "2022-11-28"}
        if self.token and urllib.parse.urlsplit(url).netloc == "api.github.com":
            h["Authorization"] = f"Bearer {self.token}"
        try:
            with self.opener.open(urllib.request.Request(url, headers=h), timeout=60) as r:
                total = int(r.headers.get("Content-Length") or 0)
                buf = io.BytesIO()
                while True:
                    chunk = r.read(65536)
                    if not chunk:
                        break
                    buf.write(chunk)
                    if buf.tell() > limit:
                        raise UpdateError("The download is far bigger than expected; stopped.")
                    if progress:
                        progress(buf.tell(), total)
                return buf.getvalue()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                raise UpdateError(
                    f"GitHub doesn't show {self.repo} to this app. "
                    + ("Check that the access token can read that repository." if self.token else
                       "If the repository is private, add an access token in Settings > Updates, "
                       "or make the repository public.")) from None
            if e.code == 401:
                raise UpdateError("GitHub refused the access token (expired or mistyped). "
                                  "Set a new one in Settings > Updates.") from None
            if e.code in (403, 429):
                reset = e.headers.get("X-RateLimit-Reset")
                when = f" Try again after {core.local_time(int(reset))}." if reset and reset.isdigit() else ""
                raise UpdateError("GitHub is limiting requests from this PC." + when
                                  + ("" if self.token else " An access token raises the limit.")) from None
            raise UpdateError(f"GitHub answered {e.code} {e.reason}.") from None
        except urllib.error.URLError as e:
            raise UpdateError(f"Couldn't reach GitHub ({e.reason}). Is the PC online?") from None
        except TimeoutError:
            raise UpdateError("GitHub didn't answer in time. Try again later.") from None

    def json(self, path):
        return json.loads(self.get(path))

    def file(self, path, ref):
        return self.get(f"/repos/{self.repo}/contents/{path}?ref={urllib.parse.quote(ref)}",
                        accept="application/vnd.github.raw+json").decode("utf-8", "replace")

    def latest_release(self):
        """The newest release's addon and app: ({addon info}, {app info} or None)."""
        try:
            r = self.json(f"/repos/{self.repo}/releases/latest")
        except UpdateError as e:
            # /releases/latest answers 404 both for a repository without releases and for one
            # GitHub doesn't show us: ask for the repository to tell them apart.
            if not e.args[0].startswith("GitHub doesn't show"):
                raise
            self.json(f"/repos/{self.repo}")   # raises the not-found message if that's it
            raise UpdateError(f"{self.repo} has no releases on GitHub yet.") from None
        tag = r.get("tag_name") or "?"
        assets = r.get("assets") or []
        base = {"channel": "release", "ref": tag, "title": r.get("name") or tag, "page": r.get("html_url"),
                "date": r.get("published_at") or "", "notes": (r.get("body") or "")[:6000]}
        za = next((a for a in assets if ADDON_ZIP.fullmatch(a.get("name", ""))), None)
        if za:
            addon = dict(base, version=ADDON_ZIP.fullmatch(za["name"]).group(1), url=za["url"], asset=True,
                         digest=za.get("digest") or "", size=za.get("size") or 0)
        else:   # no addon zip attached: the source of the release's tag
            addon = dict(base, version=toc_version_text(self.file(f"{ADDON}.toc", tag)),
                         url=r.get("zipball_url") or f"{GITHUB_API}/repos/{self.repo}/zipball/{tag}", asset=False)
        sa = next((a for a in assets if SETUP_EXE.fullmatch(a.get("name", ""))), None)
        app = dict(base, version=SETUP_EXE.fullmatch(sa["name"]).group(1), url=sa["url"], name=sa["name"],
                   digest=sa.get("digest") or "", size=sa.get("size") or 0) if sa else None
        return addon, app

    def latest_commit(self, branch="main"):
        """The addon at the newest commit of a branch (for testing before a release)."""
        c = self.json(f"/repos/{self.repo}/commits/{urllib.parse.quote(branch)}")
        sha = c["sha"]
        return {"channel": "main", "ref": sha[:7], "title": c["commit"]["message"].splitlines()[0][:120],
                "page": c.get("html_url"), "date": c["commit"]["committer"]["date"], "notes": c["commit"]["message"],
                "version": toc_version_text(self.file(f"{ADDON}.toc", sha)),
                "url": f"{GITHUB_API}/repos/{self.repo}/zipball/{sha}", "asset": False}

    def download(self, info, progress=None):
        data = self.get(info["url"], accept="application/octet-stream" if info.get("asset") else
                        "application/vnd.github+json", limit=MAX_DOWNLOAD, progress=progress)
        d = info.get("digest") or ""
        if d.startswith("sha256:") and hashlib.sha256(data).hexdigest() != d[7:].lower():
            raise UpdateError("The download doesn't match GitHub's checksum; nothing was installed.")
        return data


def extract_addon(data, dest):
    """Unpack the addon from a zip (a release's addon zip or a source zip of the repository)
    into dest: only the .toc, Bindings.xml and the files the .toc lists. Returns dest."""
    try:
        z = zipfile.ZipFile(io.BytesIO(data))
    except zipfile.BadZipFile:
        raise UpdateError("GitHub sent something that isn't a zip file.") from None
    names = set(n for n in z.namelist() if not n.endswith("/"))
    tocs = [n for n in names if n.rsplit("/", 1)[-1] == f"{ADDON}.toc"]
    if not tocs:
        raise UpdateError(f"There's no {ADDON}.toc in that download.")
    toc = min(tocs, key=lambda n: n.count("/"))
    prefix = toc[:-len(f"{ADDON}.toc")]
    text = z.read(toc).decode("utf-8", "replace")
    wanted = [f"{ADDON}.toc", "Bindings.xml"] + [f for f in toc_entries(text) if f != "Bindings.xml"]
    root = os.path.abspath(dest)
    for rel in wanted:
        member = prefix + rel.replace(os.sep, "/")
        if member not in names:
            if rel == "Bindings.xml":
                continue
            raise UpdateError(f"That download is incomplete: {rel} is missing.")
        target = os.path.abspath(os.path.join(root, rel))
        if not target.startswith(root + os.sep):
            raise UpdateError(f"Refused a file outside the addon folder: {rel}")
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "wb") as f:
            f.write(z.read(member))
    return dest


# --- the token ------------------------------------------------------------------------
def _dpapi(data, protect):
    """Windows' per-user encryption (DPAPI), so the token in settings.json is useless
    to anyone who copies the file to another account or PC."""
    import ctypes
    from ctypes import wintypes

    class BLOB(ctypes.Structure):
        _fields_ = [("cbData", wintypes.DWORD), ("pbData", ctypes.POINTER(ctypes.c_char))]
    crypt = ctypes.WinDLL("crypt32", use_last_error=True)
    fn = crypt.CryptProtectData if protect else crypt.CryptUnprotectData
    fn.argtypes = [ctypes.POINTER(BLOB), ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p,
                   wintypes.DWORD, ctypes.POINTER(BLOB)]
    fn.restype = wintypes.BOOL
    k32 = ctypes.WinDLL("kernel32")
    k32.LocalFree.argtypes = [ctypes.c_void_p]
    buf = ctypes.create_string_buffer(data, len(data))
    src = BLOB(len(data), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char)))
    out = BLOB()
    if not fn(ctypes.byref(src), None, None, None, None, 0x1, ctypes.byref(out)):   # UI_FORBIDDEN
        raise OSError(ctypes.get_last_error(), "DPAPI failed")
    try:
        return ctypes.string_at(out.pbData, out.cbData)
    finally:
        k32.LocalFree(ctypes.cast(out.pbData, ctypes.c_void_p))


def protect(token):
    return base64.b64encode(_dpapi(token.encode("utf-8"), True)).decode("ascii") if token else ""


def unprotect(blob):
    if not blob:
        return ""
    try:
        return _dpapi(base64.b64decode(blob), False).decode("utf-8")
    except (OSError, ValueError):
        log.warning("the saved GitHub token can't be read on this account; set it again")
        return ""


def github(settings):
    return GitHub(settings["update_repo"], unprotect(settings["gh_token"]))


# --- update checks and installs -------------------------------------------------------
def check_updates(settings):
    """Ask GitHub for the newest addon (on the chosen channel) and app. Stores the answer
    in settings['latest'] and returns it. Raises UpdateError (also stored)."""
    latest = {"checked": time.time(), "error": None, "addon": None, "app": None}
    try:
        gh = github(settings)
        addon, app = None, None
        try:
            addon, app = gh.latest_release()
        except UpdateError:
            if settings["update_channel"] == "release":
                raise
        if settings["update_channel"] == "main":
            addon = gh.latest_commit("main")
        latest.update(addon=addon, app=app)
        log.info(f"update check: addon {addon and addon.get('version')} ({settings['update_channel']}), "
                 f"app {app and app.get('version')}")
        return latest
    except UpdateError as e:
        latest["error"] = str(e)
        old = settings["latest"] or {}
        latest["addon"], latest["app"] = old.get("addon"), old.get("app")   # keep what we knew
        log.error(f"update check failed: {e}")
        raise
    finally:
        settings["latest"] = latest
        settings.save()


def check_due(settings):
    return settings["auto_check"] and time.time() - (settings["latest"].get("checked") or 0) > CHECK_EVERY


def install_latest(settings, data_dir, progress=None):
    """Download the addon GitHub has on the chosen channel and install it."""
    info = (settings["latest"] or {}).get("addon")
    if not info or info.get("channel") != settings["update_channel"]:
        info = check_updates(settings)["addon"]
    if not info:
        raise UpdateError("GitHub has no addon to install.")
    data = github(settings).download(info, progress)
    with tempfile.TemporaryDirectory(prefix="phaddon-") as tmp:
        extract_addon(data, tmp)
        got = toc_version(tmp)
        what = f"GitHub {'release ' if info['channel'] == 'release' else 'commit '}{info['ref']}"
        v = install_from(tmp, settings["addon_dir"], data_dir, what)
    settings["addon_source"] = f"GitHub, {'release' if info['channel'] == 'release' else 'commit'} {info['ref']}"
    settings.save()
    if got != info.get("version"):
        log.info(f"the download carried version {got}, not {info.get('version')}")
    return v


def install_best(settings, data_dir, progress=None):
    """Install whichever is newer, GitHub's addon or the bundled one (GitHub on a tie).
    Falls back to the bundled copy when GitHub can't be reached."""
    st = status(settings)
    if st["best_source"] == "github":
        try:
            return install_latest(settings, data_dir, progress)
        except UpdateError as e:
            if not st["bundled"]:
                raise
            log.error(f"GitHub install failed ({e}); installing the bundled copy instead")
    v = install_bundled(settings["addon_dir"], data_dir)
    settings["addon_source"] = "the copy bundled with the app"
    settings.save()
    return v


def app_update(settings):
    """The newer app release GitHub has, or None."""
    app = (settings["latest"] or {}).get("app")
    return app if app and newer(app.get("version"), core.APP_VERSION) else None


def install_app_update(settings, data_dir, progress=None):
    """Download the newer Setup and start it. It closes this app, upgrades it in place and
    starts the new version. Returns once Setup has started."""
    app = app_update(settings)
    if not app:
        raise UpdateError("No newer version of the app on GitHub.")
    if not core.frozen():
        raise UpdateError("This copy runs from source; update it with git instead.")
    if not (app.get("digest") or "").startswith("sha256:"):   # Setup runs as you: only a checked one
        raise UpdateError("GitHub gave no checksum for that Setup, so it wasn't installed. "
                          "Download it from the release page instead.")
    data = github(settings).download(dict(app, asset=True), progress)
    folder = os.path.join(data_dir, "updates")
    os.makedirs(folder, exist_ok=True)
    for old in os.listdir(folder):
        try:
            os.remove(os.path.join(folder, old))
        except OSError:
            pass
    path = os.path.join(folder, app["name"])
    with open(path, "wb") as f:
        f.write(data)
    args = [path, "/SILENT", "/SP-", "/NOCANCEL", "/SUPPRESSMSGBOXES",
            "/ALLUSERS" if core.installed_for_all_users() else "/CURRENTUSER"]
    log.info(f"starting the app update {app['version']}: {path}")
    subprocess.Popen(args, close_fds=True)
    return app["version"]


def update_now(settings, data_dir, do_addon=True, do_app=True, progress=None):
    """Ask GitHub now and install what's newer, without the usual second click: the addon
    (GitHub's, else the bundled copy if that's newer), then the app, whose Setup closes this
    app, updates it and starts it again. Returns {"addon": version installed or None, "app":
    version whose Setup started or None, "app_error": why the app wasn't updated after the
    addon was, "addon_state": status()}; a failed check or install raises UpdateError."""
    check_updates(settings)
    out = {"addon": None, "app": None, "app_error": None}
    if do_addon and not core.check_addon_dir(settings["addon_dir"]):
        st = status(settings)
        if st["state"] in ("missing", "older"):
            out["addon"] = install_best(settings, data_dir, progress)
    if do_app and app_update(settings):
        try:
            out["app"] = install_app_update(settings, data_dir, progress)
        except UpdateError as e:
            if not out["addon"]:
                raise
            out["app_error"] = str(e)   # the addon went in; say why the app didn't
    out["addon_state"] = status(settings)
    return out
