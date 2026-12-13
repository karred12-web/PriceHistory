"""PriceHistory Feed: a Windows tray app that keeps the Price History addon's prices current.

It checks Umbral Market every 5 minutes, every minute while a scan is due, and when a new
hourly scan is out, fetches it into a local SQLite database and writes Data.lua and
DataExtra.lua straight into the addon folder. The fetching and rendering is
feed/pricefeed.py, imported unchanged in behaviour. The app also carries the addon itself
and installs or updates it in WoW: Forever's AddOns folder, which it finds on its own.

Usage:
    PriceHistoryFeed.exe                  tray app (the normal way to run it)
    PriceHistoryFeed.exe --once           one check, no tray; exit code 0 = ok
    PriceHistoryFeed.exe --once --full    fetch everything and render, no tray
    PriceHistoryFeed.exe --quit           ask the running tray app to quit, and wait
    PriceHistoryFeed.exe --autostart on|off
                                          start with Windows (at sign-in) or not
    PriceHistoryFeed.exe --import-from DIR
                                          copy settings and database from an older copy
Options: --data-dir DIR (settings, database, log; default %LOCALAPPDATA%\\PriceHistoryFeed,
         or the exe's folder when it holds portable.txt or settings.json),
         --addon-dir DIR (overrides the setting for this run only).
"""
import argparse
import datetime
import json
import logging
import logging.handlers
import os
import queue
import re
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
import traceback
import webbrowser

if not getattr(sys, "frozen", False):
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "feed"))
import pricefeed  # noqa: E402

APP = "PriceHistory Feed"
APP_VERSION = "1.1.0"
APP_ID = "PriceHistoryFeed"            # data folder, Run value, mutex and event names
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
RUN_VALUE = APP_ID
MUTEX = "Local\\PriceHistoryFeed"      # held while the tray app runs (1.0 used the same name)
QUIT_EVENT = "Local\\PriceHistoryFeed-quit"
SHOW_EVENT = "Local\\PriceHistoryFeed-show"
OLD_TASK = "PriceHistory feed sync"   # the homeserver sync this app replaces
RETRY_SECS = 300                      # after a failed check
UMBRAL_HOME = "https://umbralmarket.com/forever"
RULESETS = {"A": "PvP", "B": "PvE", "D": "RP", "E": "RP-PvP"}
FACTIONS = {"alliance": "Alliance", "horde": "Horde", "neutral": "Blackwater"}
REGIONS = {"eu": "Europe", "us": "Americas"}
ADDON = "PriceHistory"
FEED_FILES = ("Data.lua", "DataExtra.lua")  # the feed writes these; the addon install never touches them
FOREVER = "_forever_"                 # WoW: Forever's folder inside the World of Warcraft folder
DEFAULTS = {
    "addon_dir": "",                  # found on first run (see find_addon_dirs)
    "region": "",                     # chosen on first run
    "set": "",
    "faction": "",
    "keep_days": 120,
    "extra_skip": "",
    "notify_errors": True,
    "notify_updates": False,
    "backed_up": False,
    "addon_offered": "",              # bundled addon version we last offered to install
}
DATA_FILES = ("settings.json", "prices.db", "status.json")
NO_WINDOW = 0x08000000  # CREATE_NO_WINDOW, so schtasks doesn't flash a console

log = logging.getLogger("feed")


# --- folders -----------------------------------------------------------------------
def exe_dir():
    if getattr(sys, "frozen", False):
        return os.path.dirname(sys.executable)
    return os.path.dirname(os.path.abspath(__file__))


def default_data_dir():
    """Per-user AppData, so the program folder can be read-only (Program Files) and every
    Windows user has their own settings. A folder with portable.txt or settings.json next
    to the exe keeps its data there (portable use, and how 1.0 stored it)."""
    if not getattr(sys, "frozen", False):
        return os.path.join(exe_dir(), "data")
    here = exe_dir()
    if any(os.path.isfile(os.path.join(here, f)) for f in ("portable.txt", "settings.json")):
        return here
    base = os.environ.get("LOCALAPPDATA") or os.path.join(os.path.expanduser("~"), "AppData", "Local")
    return os.path.join(base, APP_ID)


def bundled_addon_dir():
    """Where the addon files that ship with this build are."""
    if getattr(sys, "frozen", False):
        return os.path.join(getattr(sys, "_MEIPASS", exe_dir()), "addon")
    return os.path.normpath(os.path.join(exe_dir(), ".."))


def setup_logging(data_dir, console):
    os.makedirs(data_dir, exist_ok=True)
    h = logging.handlers.RotatingFileHandler(os.path.join(data_dir, "feed.log"), maxBytes=1_000_000,
                                             backupCount=2, encoding="utf-8")
    h.setFormatter(logging.Formatter("%(asctime)s %(message)s", "%Y-%m-%d %H:%M:%S"))
    log.addHandler(h)
    if console and sys.stdout:
        c = logging.StreamHandler(sys.stdout)
        c.setFormatter(h.formatter)
        log.addHandler(c)
    log.setLevel(logging.INFO)
    pricefeed.log = log.info   # pricefeed looks its log() up at call time


def local_time(ts, fmt="%H:%M"):
    return datetime.datetime.fromtimestamp(ts).strftime(fmt) if ts else "?"


# --- finding WoW: Forever -------------------------------------------------------------
def _reg_values(hive, path, names):
    import winreg
    out = []
    for view in (winreg.KEY_WOW64_64KEY, winreg.KEY_WOW64_32KEY):
        try:
            with winreg.OpenKey(hive, path, 0, winreg.KEY_READ | view) as k:
                for n in names:
                    try:
                        out.append(str(winreg.QueryValueEx(k, n)[0]))
                    except OSError:
                        pass
        except OSError:
            pass
    return out


def _uninstall_locations():
    """InstallLocation of every World of Warcraft entry in Apps & Features."""
    import winreg
    out = []
    path = r"Software\Microsoft\Windows\CurrentVersion\Uninstall"
    for hive in (winreg.HKEY_LOCAL_MACHINE, winreg.HKEY_CURRENT_USER):
        for view in (winreg.KEY_WOW64_64KEY, winreg.KEY_WOW64_32KEY):
            try:
                with winreg.OpenKey(hive, path, 0, winreg.KEY_READ | view) as k:
                    for i in range(winreg.QueryInfoKey(k)[0]):
                        try:
                            with winreg.OpenKey(k, winreg.EnumKey(k, i)) as sub:
                                if "World of Warcraft" in str(winreg.QueryValueEx(sub, "DisplayName")[0]):
                                    out.append(str(winreg.QueryValueEx(sub, "InstallLocation")[0]))
                        except OSError:
                            pass
            except OSError:
                pass
    return out


def _fixed_drives():
    import ctypes
    k = ctypes.windll.kernel32
    mask = k.GetLogicalDrives()
    return [f"{chr(65 + i)}:\\" for i in range(26)
            if mask >> i & 1 and k.GetDriveTypeW(f"{chr(65 + i)}:\\") == 3]  # DRIVE_FIXED


def wow_roots():
    """Folders that may be the World of Warcraft folder (the one holding _retail_,
    _classic_era_, _forever_ ...): Blizzard's registry entries first, then common places."""
    import winreg
    seen, roots = set(), []

    def add(p):
        p = os.path.normpath(p.strip().strip('"')) if p and p.strip() else ""
        if not p:
            return
        if re.fullmatch(r"_[a-z0-9_]+_", os.path.basename(p).lower()):   # a game flavour folder
            p = os.path.dirname(p)
        if os.path.normcase(p) not in seen:
            seen.add(os.path.normcase(p))
            roots.append(p)
    for hive in (winreg.HKEY_LOCAL_MACHINE, winreg.HKEY_CURRENT_USER):
        for v in _reg_values(hive, r"Software\Blizzard Entertainment\World of Warcraft", ("InstallPath", "GamePath")):
            add(os.path.dirname(v) if v.lower().endswith(".exe") else v)
    for v in _uninstall_locations():
        add(v)
    for d in _fixed_drives():
        for rel in (r"Program Files (x86)\World of Warcraft", r"Program Files\World of Warcraft",
                    r"World of Warcraft", r"Games\World of Warcraft", r"Blizzard\World of Warcraft",
                    r"Battle.net\World of Warcraft", r"Games\Blizzard\World of Warcraft"):
            add(os.path.join(d, rel))
    return roots


def find_addon_dirs():
    """AddOns\\PriceHistory folders of every WoW: Forever install found (the addon itself
    may not be installed there yet)."""
    out = []
    for root in wow_roots():
        forever = os.path.join(root, FOREVER)
        if os.path.isdir(forever):
            out.append(os.path.join(forever, "Interface", "AddOns", ADDON))
    return out


def normalize_addon_dir(p):
    """Accept the PriceHistory folder, the AddOns folder, Interface, _forever_ or the
    World of Warcraft folder, and return the PriceHistory folder it means."""
    p = os.path.normpath(p.strip().strip('"')) if p and p.strip() else ""
    if not p:
        return ""
    base = os.path.basename(p).lower()
    if base == ADDON.lower():
        return p
    if base == "addons":
        return os.path.join(p, ADDON)
    if base == "interface":
        return os.path.join(p, "AddOns", ADDON)
    if os.path.isdir(os.path.join(p, FOREVER)):
        p = os.path.join(p, FOREVER)
    return os.path.join(p, "Interface", "AddOns", ADDON)


# --- the bundled addon ------------------------------------------------------------
def toc_version(folder):
    try:
        with open(os.path.join(folder, f"{ADDON}.toc"), encoding="utf-8", errors="replace") as f:
            for line in f:
                m = re.match(r"##\s*Version:\s*(\S+)", line)
                if m:
                    return m.group(1)
    except OSError:
        pass
    return None


def _vkey(v):
    return tuple(int(x) for x in re.findall(r"\d+", v or ""))


def addon_state(addon_dir):
    """('missing' | 'older' | 'current' | 'newer' | 'none', installed version, bundled version).
    'none': this build carries no addon."""
    bundled = toc_version(bundled_addon_dir())
    installed = toc_version(addon_dir) if addon_dir else None
    if not bundled:
        return "none", installed, None
    if not addon_dir or not os.path.isfile(os.path.join(addon_dir, f"{ADDON}.toc")):
        return "missing", None, bundled
    if _vkey(installed) < _vkey(bundled):
        return "older", installed, bundled
    return ("current" if _vkey(installed) == _vkey(bundled) else "newer"), installed, bundled


def addon_files(src):
    """The addon's files, relative to its folder: the .toc, Bindings.xml and every file the
    .toc lists (UI\\*.lua included), minus the feed's Data.lua and DataExtra.lua."""
    files = [f"{ADDON}.toc", "Bindings.xml"]
    with open(os.path.join(src, f"{ADDON}.toc"), encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#"):
                rel = os.path.normpath(line.replace("\\", "/"))
                if rel not in FEED_FILES and rel not in files:
                    files.append(rel)
    return [f for f in files if os.path.isfile(os.path.join(src, f))]


def install_addon(addon_dir, data_dir):
    """Copy the bundled addon into addon_dir. Files it replaces go to a backup folder in
    data_dir first. Data.lua and DataExtra.lua (the feed's) are never touched."""
    src = bundled_addon_dir()
    if not os.path.isdir(os.path.dirname(addon_dir)):
        raise pricefeed.FeedError(f"{os.path.dirname(addon_dir)} doesn't exist. Is WoW: Forever installed there?")
    files = addon_files(src)
    os.makedirs(addon_dir, exist_ok=True)
    old = [f for f in files if os.path.isfile(os.path.join(addon_dir, f))]
    if old:
        bak = os.path.join(data_dir, "addon-backup-" + time.strftime("%Y%m%d-%H%M%S"))
        for f in old:
            os.makedirs(os.path.dirname(os.path.join(bak, f)), exist_ok=True)
            shutil.copy2(os.path.join(addon_dir, f), os.path.join(bak, f))
        log.info(f"saved the previous addon files to {bak}")
    for f in files:
        dst = os.path.join(addon_dir, f)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        tmp = os.path.join(os.path.dirname(dst), f".{os.path.basename(f)}.tmp")
        shutil.copyfile(os.path.join(src, f), tmp)
        os.replace(tmp, dst)
    log.info(f"installed the Price History addon {toc_version(src)} in {addon_dir}")


# --- settings ----------------------------------------------------------------
class Settings(dict):
    def __init__(self, path):
        super().__init__(DEFAULTS)
        self.path = path
        try:
            with open(path, encoding="utf-8") as f:
                self.update({k: v for k, v in json.load(f).items() if k in DEFAULTS})
        except FileNotFoundError:
            pass
        except (OSError, ValueError) as e:
            log.warning(f"settings.json unreadable ({e}), using defaults")

    def save(self):
        tmp = self.path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({k: self[k] for k in DEFAULTS}, f, indent=1)
        os.replace(tmp, self.path)

    def chosen(self):
        """True once a region, ruleset and auction house are picked."""
        return self["region"] in REGIONS and self["set"] in RULESETS and self["faction"] in FACTIONS

    def problem(self):
        """Why the feed can't run with these settings, or None."""
        if not self.chosen():
            return "Not set up yet: pick your region, ruleset and auction house in Settings."
        if not self["addon_dir"]:
            return "WoW: Forever wasn't found: pick its addon folder in Settings."
        if not os.path.isfile(os.path.join(self["addon_dir"], f"{ADDON}.toc")):
            return f"The Price History addon isn't installed in {self['addon_dir']}."
        return None


def import_data(src, data_dir):
    """Copy settings.json, prices.db and status.json from an older copy of the app."""
    if not os.path.isfile(os.path.join(src, "settings.json")):
        raise pricefeed.FeedError(f"no settings.json in {src}")
    if os.path.normcase(os.path.abspath(src)) == os.path.normcase(os.path.abspath(data_dir)):
        return False
    os.makedirs(data_dir, exist_ok=True)
    for name in DATA_FILES:
        p = os.path.join(src, name)
        if not os.path.isfile(p):
            continue
        if name == "prices.db":   # a consistent copy, even with a WAL file next to it
            dst = os.path.join(data_dir, ".prices.db.import")
            if os.path.exists(dst):
                os.remove(dst)
            a, b = sqlite3.connect(p), sqlite3.connect(dst)
            a.backup(b)
            a.close()
            b.close()
            for ext in ("", "-wal", "-shm"):
                if os.path.exists(os.path.join(data_dir, name + ext)):
                    os.remove(os.path.join(data_dir, name + ext))
            os.replace(dst, os.path.join(data_dir, name))
        else:
            shutil.copy2(p, os.path.join(data_dir, name))
    log.info(f"imported settings and prices from {src}")
    return True


def find_previous_copy(data_dir):
    """The data folder of an older copy that started with Windows, if any (1.0 kept its data
    next to the exe)."""
    v = run_value()
    if not v:
        return None
    m = re.match(r'\s*"([^"]+)"|\s*(\S+)', v)
    exe = m and (m.group(1) or m.group(2))
    d = exe and os.path.dirname(exe)
    if d and os.path.normcase(d) != os.path.normcase(data_dir) and os.path.isfile(os.path.join(d, "settings.json")):
        return d
    return None


# --- the feed worker -------------------------------------------------------------
class Feed:
    """Runs pricefeed in a background thread: a check when pricefeed.next_check() is due
    (every 5 min, every minute while a scan is due), or on request."""

    def __init__(self, data_dir, settings, notify=None):
        self.data_dir = data_dir
        self.settings = settings
        self.notify = notify or (lambda title, msg: None)
        self.state = "starting"      # starting | setup | working | ok | error
        self.error = None
        self.last_check = 0
        self.next_at = 0
        self.status = self._read_status()
        self.full_next = False
        self.lock = threading.Lock()
        self.wake = threading.Event()
        self.stopping = False
        self.listeners = []

    def _read_status(self):
        try:
            with open(os.path.join(self.data_dir, "status.json"), encoding="utf-8") as f:
                return json.load(f)
        except (OSError, ValueError):
            return {}

    def configure(self):
        s = self.settings
        pricefeed.configure(
            REGION=s["region"], SET=s["set"], FACTION=s["faction"],
            DB_PATH=os.path.join(self.data_dir, "prices.db"),
            OUT_DIR=s["addon_dir"], STATUS_DIR=self.data_dir,
            KEEP_DAYS=int(s["keep_days"]), PC_SYNC_SECS=0,
            USER_AGENT=f"PriceHistoryFeed/{APP_VERSION} (Windows tray app for the Price History addon)",
            EXTRA_SKIP={p.strip() for p in str(s["extra_skip"]).split(",") if p.strip()})

    def _changed(self):
        for fn in self.listeners:
            try:
                fn()
            except Exception:
                log.exception("listener failed")

    def _backup_once(self):
        """Before the first write, keep the files that were in the addon folder (an older
        feed's last render) next to the database."""
        if self.settings["backed_up"]:
            return
        src = self.settings["addon_dir"]
        dst = os.path.join(self.data_dir, "backup-" + time.strftime("%Y%m%d-%H%M%S"))
        for name in ("Data.lua", "DataExtra.lua"):
            p = os.path.join(src, name)
            if os.path.isfile(p):
                os.makedirs(dst, exist_ok=True)
                shutil.copy2(p, os.path.join(dst, name))
        if os.path.isdir(dst):
            log.info(f"saved the previous Data.lua and DataExtra.lua to {dst}")
        self.settings["backed_up"] = True
        self.settings.save()

    def check(self, full=False):
        """One poll (or a full fetch). Returns True on success."""
        with self.lock:
            failed_before = self.state == "error"
            self.state, self.error = "working", None
            self._changed()
            try:
                problem = self.settings.problem()
                if problem:
                    self.state, self.error = "setup", problem
                    return False
                self.configure()
                con = pricefeed.db()
                rendered = int(pricefeed.meta_get(con, "rendered_scan", 0))
                con.close()
                if rendered and not os.path.isfile(os.path.join(self.settings["addon_dir"], "Data.lua")):
                    log.info("Data.lua is missing from the addon folder, fetching everything")
                    full = True
                self._backup_once()
                status = pricefeed.run() if full else pricefeed.poll(now_ok=True)
                if status:
                    self.status = status
                    if self.settings["notify_updates"]:
                        self.notify("New prices", f"Scan of {local_time(status['scanned'])} written. /reload in game.")
                self.state = "ok"
                return True
            except Exception as e:
                if isinstance(e, PermissionError):
                    msg = (f"Windows won't let the app write to {e.filename or self.settings['addon_dir']}. "
                           "Check that folder's permissions, or that no other program has the file open.")
                else:
                    msg = str(e) or type(e).__name__
                if not isinstance(e, (pricefeed.FeedError, PermissionError)):
                    log.error("check failed:\n" + traceback.format_exc().rstrip())
                else:
                    log.error(f"check failed: {msg}")
                if self.settings["notify_errors"] and not failed_before:   # once per outage
                    self.notify("Price feed problem", msg[:200])
                self.state, self.error = "error", msg
                return False
            finally:
                self.last_check = time.time()
                try:
                    self.next_at = pricefeed.next_check() if self.state == "ok" else 0
                except Exception:
                    self.next_at = 0
                self.next_at = self.next_at or self.last_check + RETRY_SECS
                if self.state == "setup":
                    self.next_at = self.last_check + 3600   # until settings change (request() wakes it)
                self._changed()

    def request(self, full=False):
        self.full_next = self.full_next or full
        self.wake.set()

    def loop(self):
        while not self.stopping:
            full, self.full_next = self.full_next, False
            self.check(full)
            self.wake.wait(max(5, self.next_at - time.time()))
            self.wake.clear()

    def summary(self):
        """Short lines for the tray menu and tooltip."""
        st = self.status
        lines = []
        if st.get("scanned"):
            lines.append(f"Prices: scan of {local_time(st['scanned'])}, {st.get('items', 0):,} items")
        else:
            lines.append("Prices: none written yet")
        if self.state == "working":
            lines.append("Checking Umbral Market...")
        elif self.state in ("error", "setup"):
            lines.append(("Error: " if self.state == "error" else "") + (self.error or "")[:80])
        elif st.get("next") and st["next"] > time.time():
            lines.append(f"Next scan expected ~{local_time(st['next'])}")
        elif self.last_check:
            lines.append(f"Next check {local_time(self.next_at)}")
        return lines


# --- Windows integration -----------------------------------------------------------
def _k32():
    import ctypes
    from ctypes import wintypes
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateMutexW.restype = k.CreateEventW.restype = k.OpenEventW.restype = k.OpenMutexW.restype = wintypes.HANDLE
    k.CreateMutexW.argtypes = [wintypes.LPVOID, wintypes.BOOL, wintypes.LPCWSTR]
    k.CreateEventW.argtypes = [wintypes.LPVOID, wintypes.BOOL, wintypes.BOOL, wintypes.LPCWSTR]
    k.OpenEventW.argtypes = k.OpenMutexW.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.LPCWSTR]
    k.SetEvent.argtypes = k.CloseHandle.argtypes = [wintypes.HANDLE]
    k.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    return k


_mutex = None


def single_instance():
    """Take the app's mutex; False when another copy holds it."""
    import ctypes
    global _mutex
    _mutex = _k32().CreateMutexW(None, False, MUTEX)
    return ctypes.get_last_error() != 183  # ERROR_ALREADY_EXISTS


def running():
    k = _k32()
    h = k.OpenMutexW(0x00100000, False, MUTEX)  # SYNCHRONIZE
    if h:
        k.CloseHandle(h)
    return bool(h)


def signal(name):
    """Set a named event of the running copy. False when no copy listens."""
    k = _k32()
    h = k.OpenEventW(0x0002, False, name)  # EVENT_MODIFY_STATE
    if not h:
        return False
    k.SetEvent(h)
    k.CloseHandle(h)
    return True


def quit_running(timeout=15):
    """Ask the running tray app to quit and wait until it has. True when none runs now."""
    if not running():
        return True
    if not signal(QUIT_EVENT):
        return False   # a copy without the quit event (1.0); the installer closes those
    end = time.time() + timeout
    while time.time() < end:
        if not running():
            return True
        time.sleep(0.2)
    return False


def run_command():
    if getattr(sys, "frozen", False):
        return f'"{sys.executable}"'
    pyw = os.path.join(os.path.dirname(sys.executable), "pythonw.exe")
    return f'"{pyw if os.path.isfile(pyw) else sys.executable}" "{os.path.abspath(__file__)}"'


def run_value():
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY) as k:
            return winreg.QueryValueEx(k, RUN_VALUE)[0]
    except OSError:
        return None


def autostart_enabled():
    v = run_value()
    return bool(v) and os.path.normcase(v.strip()) == os.path.normcase(run_command())


def set_autostart(on):
    """Start with Windows: a per-user Run entry, so it starts when you sign in (a tray app
    needs a signed-in desktop to show its icon)."""
    import winreg
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as k:
        if on:
            winreg.SetValueEx(k, RUN_VALUE, 0, winreg.REG_SZ, run_command())
        else:
            try:
                winreg.DeleteValue(k, RUN_VALUE)
            except FileNotFoundError:
                pass
    log.info(f"start with Windows {'on' if on else 'off'}")


def old_sync_enabled():
    """True when the homeserver sync task is still scheduled; it would overwrite our files."""
    try:
        out = subprocess.run(["schtasks", "/Query", "/TN", OLD_TASK, "/FO", "CSV", "/NH"],
                             capture_output=True, text=True, timeout=10, creationflags=NO_WINDOW)
    except (OSError, subprocess.SubprocessError):
        return False
    return out.returncode == 0 and "Disabled" not in out.stdout


def disable_old_sync():
    out = subprocess.run(["schtasks", "/Change", "/TN", OLD_TASK, "/DISABLE"],
                         capture_output=True, text=True, timeout=10, creationflags=NO_WINDOW)
    log.info(f"disable '{OLD_TASK}': {(out.stdout or out.stderr).strip()}")
    return out.returncode == 0


def open_path(p):
    if os.path.exists(p):
        os.startfile(p)


# --- icons -------------------------------------------------------------------------
STATE_COLORS = {"ok": (46, 160, 67), "working": (56, 132, 220), "error": (210, 60, 50),
                "starting": (130, 130, 130), "setup": (214, 172, 60)}


def make_icon(state="ok", size=64):
    from PIL import Image, ImageDraw
    s = size / 64
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([1 * s, 1 * s, 63 * s, 63 * s], radius=12 * s, fill=(28, 30, 36))
    # price line over three bars
    for i, h in enumerate((22, 34, 28)):
        x = (12 + i * 15) * s
        d.rectangle([x, (54 - h) * s, x + 10 * s, 54 * s], fill=(214, 172, 60))
    d.line([(10 * s, 36 * s), (24 * s, 24 * s), (36 * s, 30 * s), (54 * s, 12 * s)],
           fill=(240, 240, 240), width=max(2, round(4 * s)))
    # state dot
    c = STATE_COLORS.get(state, STATE_COLORS["starting"])
    d.ellipse([42 * s, 42 * s, 62 * s, 62 * s], fill=c, outline=(28, 30, 36), width=max(1, round(3 * s)))
    return img


def write_ico(path):
    img = make_icon("ok", 256)
    img.save(path, sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])


# --- tray app ------------------------------------------------------------------------
class TrayApp:
    def __init__(self, data_dir, settings):
        import tkinter as tk
        import pystray
        self.tk, self.pystray = tk, pystray
        self.data_dir = data_dir
        self.settings = settings
        self.ui = queue.Queue()          # callables to run on the Tk thread
        try:
            import ctypes
            ctypes.windll.shcore.SetProcessDpiAwareness(1)   # sharp text on scaled displays
        except (OSError, AttributeError):
            pass
        self.root = tk.Tk()
        self.root.withdraw()
        self.root.title(APP)
        from PIL import ImageTk
        self.window_icon = ImageTk.PhotoImage(make_icon("ok", 32))
        self.root.iconphoto(True, self.window_icon)
        self.status_win = None
        self.settings_win = None
        self.old_sync = False
        self.addon = addon_state(settings["addon_dir"])
        self.feed = Feed(data_dir, settings, notify=self.notify)
        self.feed.listeners.append(lambda: self.ui.put(self.refresh))
        self.icon = pystray.Icon(RUN_VALUE, make_icon("starting"), APP, self.build_menu())

    # menu
    def addon_label(self, _=None):
        state, _inst, bundled = self.addon
        return f"Update the addon to {bundled}" if state == "older" else "Install the Price History addon"

    def build_menu(self):
        M, Menu = self.pystray.MenuItem, self.pystray.Menu
        on_ui = lambda fn: (lambda icon, item: self.ui.put(fn))  # noqa: E731
        return Menu(
            M("Status...", on_ui(self.show_status), default=True),
            M(lambda _: self.feed.summary()[0], None, enabled=False),
            M(lambda _: self.feed.summary()[1] if len(self.feed.summary()) > 1 else "", None, enabled=False,
              visible=lambda _: len(self.feed.summary()) > 1),
            Menu.SEPARATOR,
            M(self.addon_label, on_ui(lambda: self.offer_addon(ask=False)),
              visible=lambda _: self.addon[0] in ("missing", "older") and bool(self.settings["addon_dir"])),
            M("Check for new prices now", lambda icon, item: self.feed.request()),
            M("Download everything again", lambda icon, item: self.feed.request(full=True)),
            Menu.SEPARATOR,
            M("Settings...", on_ui(self.show_settings)),
            M("Open log", lambda icon, item: open_path(os.path.join(self.data_dir, "feed.log"))),
            M("Open addon folder", lambda icon, item: open_path(self.settings["addon_dir"])),
            M("Open data folder", lambda icon, item: open_path(self.data_dir)),
            M("Start with Windows", self.toggle_autostart, checked=lambda _: autostart_enabled()),
            M("Homeserver sync is still on: turn it off", on_ui(self.offer_disable_old_sync),
              visible=lambda _: self.old_sync),
            Menu.SEPARATOR,
            M("Data by Umbral Market", lambda icon, item: webbrowser.open(UMBRAL_HOME)),
            M("Quit", lambda icon, item: self.ui.put(self.quit)),
        )

    def toggle_autostart(self, icon, item):
        try:
            set_autostart(not autostart_enabled())
        except OSError as e:
            log.error(f"start with Windows: {e}")
        icon.update_menu()

    def notify(self, title, msg):
        try:
            self.icon.notify(msg, title)
        except Exception:
            pass

    def refresh(self):
        self.icon.icon = make_icon(self.feed.state)
        self.icon.title = (APP + "\n" + "\n".join(self.feed.summary()))[:127]
        self.icon.update_menu()
        if self.status_win is not None:
            self.fill_status()

    # the addon
    def offer_addon(self, ask=True):
        """Install or update the bundled addon. ask: only when it's missing or older, and
        only once per bundled version (the menu item stays for later)."""
        from tkinter import messagebox
        d = self.settings["addon_dir"]
        self.addon = state, installed, bundled = addon_state(d)
        if not d or state not in ("missing", "older"):
            return
        if ask and self.settings["addon_offered"] == bundled:
            return
        if ask:
            self.settings["addon_offered"] = bundled
            self.settings.save()
        what = (f"The Price History addon isn't installed in\n{d}\n\nInstall version {bundled} now?"
                if state == "missing" else
                f"This app carries Price History {bundled}; the installed addon is {installed}.\n\nUpdate it now?")
        if not messagebox.askyesno(APP, what):
            return
        try:
            install_addon(d, self.data_dir)
        except (OSError, pricefeed.FeedError) as e:
            log.error(f"addon install failed: {e}")
            messagebox.showerror(APP, f"Couldn't install the addon:\n{e}")
            return
        self.addon = addon_state(d)
        messagebox.showinfo(APP, f"Price History {bundled} is installed. Restart WoW: Forever fully if it's "
                            "running, so it loads the new addon. Prices follow within a minute.")
        self.feed.request()
        self.refresh()

    # windows
    def show_status(self):
        tk = self.tk
        if self.status_win is not None:
            self.status_win.deiconify()
            self.status_win.lift()
            return
        w = self.status_win = tk.Toplevel(self.root)
        w.title(f"{APP}: status")
        w.resizable(False, False)
        w.protocol("WM_DELETE_WINDOW", self.close_status)
        self.status_text = tk.Label(w, justify="left", anchor="w", font=("Segoe UI", 10), padx=14, pady=10)
        self.status_text.pack(fill="x")
        link = tk.Label(w, text="Data by Umbral Market", fg="#2a6ebb", cursor="hand2",
                        font=("Segoe UI", 9, "underline"), padx=14)
        link.pack(anchor="w")
        link.bind("<Button-1>", lambda e: webbrowser.open(UMBRAL_HOME))
        row = tk.Frame(w, padx=10, pady=10)
        row.pack(fill="x")
        tk.Button(row, text="Check now", width=12, command=self.feed.request).pack(side="left", padx=4)
        tk.Button(row, text="Settings", width=12, command=self.show_settings).pack(side="left", padx=4)
        tk.Button(row, text="Open log", width=12,
                  command=lambda: open_path(os.path.join(self.data_dir, "feed.log"))).pack(side="left", padx=4)
        tk.Button(row, text="Close", width=10, command=self.close_status).pack(side="right", padx=4)
        self.fill_status()
        self._tick_status()
        w.lift()
        w.focus_force()

    def _tick_status(self):
        if self.status_win is not None:
            self.fill_status()
            self.root.after(15000, self._tick_status)

    def close_status(self):
        if self.status_win is not None:
            self.status_win.destroy()
            self.status_win = None

    def fill_status(self):
        f, st = self.feed, self.feed.status
        state = {"ok": "OK", "working": "checking Umbral Market...", "error": "error",
                 "starting": "starting", "setup": "not set up"}[f.state]
        lines = [f"House:  {st.get('label') or '-'}", f"State:  {state}"]
        if f.error:
            lines.append(("Error:  " if f.state == "error" else "") + f.error)
        if st.get("scanned"):
            files = st.get("files") or {}
            mb = sum(files.values()) / 1e6
            lines += [
                f"Newest scan:  {local_time(st['scanned'], '%a %d %b %H:%M')}",
                f"Files written:  {local_time(st.get('rendered'), '%a %d %b %H:%M')}  ({mb:.1f} MB)",
                f"Next scan expected:  ~{local_time(st.get('next'))}",
                f"Items:  {st.get('items', 0):,} over {st.get('days', 0)} days ({st.get('from')} to {st.get('to')})",
                f"Variants: {st.get('variants', 0):,}   Hourly items: {st.get('hourly_items', 0):,}   "
                f"Recipes: {st.get('recipes', 0):,}",
            ]
        else:
            lines.append("No prices written yet.")
        if f.last_check:
            lines.append(f"Last check:  {local_time(f.last_check, '%H:%M:%S')}, next "
                         f"{local_time(f.next_at)}")
        state, installed, bundled = self.addon
        lines.append(f"Addon folder:  {self.settings['addon_dir'] or '-'}")
        lines.append(f"Addon:  {installed or 'not installed'}" + (f"  (this app carries {bundled})" if bundled else ""))
        lines.append("New prices load in game on /reload.")
        lines.append(f"{APP} {APP_VERSION}, data in {self.data_dir}")
        self.status_text.config(text="\n".join(lines))

    def show_settings(self, first_run=False):
        tk = self.tk
        from tkinter import ttk, filedialog, messagebox
        if self.settings_win is not None:
            self.settings_win.deiconify()
            self.settings_win.lift()
            return
        s = self.settings
        w = self.settings_win = tk.Toplevel(self.root)
        w.title(f"{APP}: settings")
        w.resizable(False, False)

        def close():
            w.destroy()
            self.settings_win = None
        w.protocol("WM_DELETE_WINDOW", close)
        frm = ttk.Frame(w, padding=14)
        frm.pack(fill="both")
        found = find_addon_dirs()
        v_dir = tk.StringVar(value=s["addon_dir"] or (found[0] if found else ""))
        v_region = tk.StringVar(value=REGIONS.get(s["region"], ""))
        v_set = tk.StringVar(value=f"{s['set']}  {RULESETS[s['set']]}" if s["set"] in RULESETS else "")
        v_fac = tk.StringVar(value=FACTIONS.get(s["faction"], ""))
        v_days = tk.StringVar(value=str(s["keep_days"]))
        v_skip = tk.StringVar(value=s["extra_skip"])
        v_nerr = tk.BooleanVar(value=s["notify_errors"])
        v_nupd = tk.BooleanVar(value=s["notify_updates"])

        r = 0
        if first_run:
            ttk.Label(frm, text="Welcome. Pick the realm type and auction house you trade on; the app then "
                      "keeps Price History's prices current.", wraplength=520).grid(
                row=r, column=0, columnspan=2, sticky="w", pady=(0, 10))
            r += 1

        def row(label, widget):
            nonlocal r
            ttk.Label(frm, text=label).grid(row=r, column=0, sticky="w", pady=4, padx=(0, 10))
            widget.grid(row=r, column=1, sticky="we", pady=4)
            r += 1
        row("Region", ttk.Combobox(frm, textvariable=v_region, values=list(REGIONS.values()),
                                   state="readonly", width=14))
        row("Ruleset", ttk.Combobox(frm, textvariable=v_set, state="readonly", width=14,
                                    values=[f"{k}  {v}" for k, v in RULESETS.items()]))
        row("Main auction house", ttk.Combobox(frm, textvariable=v_fac, state="readonly", width=14,
                                               values=list(FACTIONS.values())))
        dir_row = ttk.Frame(frm)
        dir_box = ttk.Combobox(dir_row, textvariable=v_dir, width=62, values=found)
        dir_box.pack(side="left", fill="x", expand=True)
        ttk.Button(dir_row, text="Browse...", command=lambda: v_dir.set(normalize_addon_dir(
            filedialog.askdirectory(parent=w, initialdir=os.path.dirname(v_dir.get()) or None,
                                    title="WoW: Forever's AddOns folder (or the World of Warcraft folder)"))
            or v_dir.get())).pack(side="left", padx=(6, 0))
        row("Addon folder", dir_row)
        ttk.Label(frm, text=("Found automatically." if found else "WoW: Forever wasn't found. Pick its "
                             "Interface\\AddOns folder, or the World of Warcraft folder."),
                  foreground="#666").grid(row=r, column=1, sticky="w")
        r += 1
        row("Days of history", ttk.Spinbox(frm, from_=14, to=365, textvariable=v_days, width=8))
        row("Leave out of DataExtra.lua", ttk.Entry(frm, textvariable=v_skip, width=30))
        ttk.Label(frm, text="Optional, comma separated: hd, snap, sfx, info, names, tsm, hourly, vd, recipes, "
                  "or one house as hd:110 / snap:110", foreground="#666").grid(row=r, column=1, sticky="w")
        r += 1
        ttk.Checkbutton(frm, text="Notify me when the feed fails", variable=v_nerr).grid(
            row=r, column=1, sticky="w", pady=(10, 0))
        ttk.Checkbutton(frm, text="Notify me when new prices are written", variable=v_nupd).grid(
            row=r + 1, column=1, sticky="w")
        r += 2

        def save():
            region = next((k for k, v in REGIONS.items() if v == v_region.get()), "")
            faction = next((k for k, v in FACTIONS.items() if v == v_fac.get()), "")
            rset = (v_set.get().split() or [""])[0]
            if not (region and faction and rset):
                messagebox.showerror(APP, "Pick a region, a ruleset and an auction house.", parent=w)
                return
            new = {
                "addon_dir": normalize_addon_dir(v_dir.get()), "region": region, "set": rset,
                "faction": faction, "extra_skip": v_skip.get().strip(),
                "notify_errors": v_nerr.get(), "notify_updates": v_nupd.get(),
            }
            try:
                new["keep_days"] = max(14, min(365, int(v_days.get())))
            except ValueError:
                messagebox.showerror(APP, "Days of history must be a number.", parent=w)
                return
            if not new["addon_dir"] or not os.path.isdir(os.path.dirname(new["addon_dir"])):
                messagebox.showerror(APP, "That isn't a WoW addon folder. Pick WoW: Forever's Interface\\AddOns "
                                     "folder (inside _forever_), or the World of Warcraft folder.", parent=w)
                return
            refetch = s.chosen() and any(new[k] != s[k] for k in
                                         ("addon_dir", "region", "set", "faction", "keep_days", "extra_skip"))
            if new["addon_dir"] != s["addon_dir"]:
                new["backed_up"] = False
            s.update(new)
            s.save()
            log.info("settings saved: " + ", ".join(f"{k}={s[k]}" for k in
                                                    ("region", "set", "faction", "keep_days", "extra_skip", "addon_dir")))
            close()
            self.offer_addon()
            self.feed.request(full=refetch)
            self.refresh()
        btns = ttk.Frame(frm)
        btns.grid(row=r, column=0, columnspan=2, sticky="e", pady=(14, 0))
        ttk.Button(btns, text="Save", command=save).pack(side="left", padx=4)
        ttk.Button(btns, text="Cancel", command=close).pack(side="left")
        ttk.Label(frm, text="Changing the house, ruleset, days or sections downloads everything again "
                  "(about 5 MB).", foreground="#666").grid(row=r + 1, column=0, columnspan=2, sticky="w", pady=(8, 0))
        w.lift()
        w.focus_force()

    def offer_disable_old_sync(self):
        from tkinter import messagebox
        if messagebox.askyesno(APP, f"The scheduled task \"{OLD_TASK}\" still copies the homeserver's "
                               "Data.lua into the addon folder every 2 minutes, over the files this app "
                               "writes.\n\nTurn that task off? (It is only disabled, not deleted.)"):
            ok = disable_old_sync()
            self.old_sync = old_sync_enabled()
            if not ok:
                messagebox.showerror(APP, "Couldn't disable the task; see the log.")
            self.refresh()

    # main loop
    def pump(self):
        try:
            while True:
                self.ui.get_nowait()()
        except queue.Empty:
            pass
        self.root.after(200, self.pump)

    def quit(self):
        self.feed.stopping = True
        self.feed.wake.set()
        self.icon.stop()
        self.root.quit()

    def listen(self, name, fn, manual):
        """Run fn on the Tk thread whenever another process sets the named event."""
        k = _k32()
        h = k.CreateEventW(None, manual, False, name)
        if not h:
            log.warning(f"couldn't create event {name}")
            return

        def wait():
            while k.WaitForSingleObject(h, 0xFFFFFFFF) == 0:
                self.ui.put(fn)
                if manual:
                    return
        threading.Thread(target=wait, daemon=True).start()

    def first_steps(self):
        if not self.settings.chosen() or not self.settings["addon_dir"]:
            self.show_settings(first_run=True)
        else:
            self.offer_addon()

    def run(self):
        log.info(f"{APP} {APP_VERSION} started, data folder {self.data_dir}")
        self.listen(QUIT_EVENT, self.quit, manual=True)
        self.listen(SHOW_EVENT, self.show_status, manual=False)

        def background():
            self.old_sync = old_sync_enabled()
            if self.old_sync:
                log.warning(f"the homeserver sync task '{OLD_TASK}' is still enabled and will overwrite Data.lua")
            self.feed.loop()
        threading.Thread(target=self.icon.run, daemon=True).start()
        threading.Thread(target=background, daemon=True).start()
        self.root.after(200, self.pump)
        self.root.after(500, self.refresh)
        self.root.after(800, self.first_steps)
        self.root.mainloop()
        log.info(f"{APP} stopped")


def main():
    ap = argparse.ArgumentParser(description=APP)
    ap.add_argument("--once", action="store_true", help="one check without the tray, then exit")
    ap.add_argument("--full", action="store_true", help="with --once: fetch everything, not just a poll")
    ap.add_argument("--quit", action="store_true", help="ask the running tray app to quit, and wait")
    ap.add_argument("--autostart", choices=("on", "off"), help="start with Windows, or not")
    ap.add_argument("--import-from", metavar="DIR", help="copy settings and database from an older copy")
    ap.add_argument("--version", action="version", version=f"{APP} {APP_VERSION}")
    ap.add_argument("--data-dir", default=None)
    ap.add_argument("--addon-dir", default=None, help="override the addon folder for this run")
    ap.add_argument("--write-ico", metavar="PATH", help="write the app icon (build step) and exit")
    a = ap.parse_args()
    if a.write_ico:
        write_ico(a.write_ico)
        return 0
    if a.quit:
        return 0 if quit_running() else 1
    data_dir = os.path.abspath(a.data_dir or default_data_dir())
    setup_logging(data_dir, console=a.once)
    if a.import_from:
        if running():
            log.error("quit the tray app before importing")
            return 1
        import_data(os.path.abspath(a.import_from), data_dir)
        return 0
    # An older copy that started with Windows: carry its data over before the Run entry
    # is pointed at this copy (the installer runs --autostart on before the first start).
    if not os.path.isfile(os.path.join(data_dir, "settings.json")) and not running():
        prev = find_previous_copy(data_dir)
        if prev:
            try:
                import_data(prev, data_dir)
            except (OSError, sqlite3.Error, pricefeed.FeedError) as e:
                log.error(f"couldn't import from {prev}: {e}")
    if a.autostart:
        set_autostart(a.autostart == "on")
        return 0
    settings = Settings(os.path.join(data_dir, "settings.json"))
    if not settings["addon_dir"]:
        found = find_addon_dirs()
        if found:
            settings["addon_dir"] = found[0]
    if a.addon_dir:
        settings["addon_dir"] = normalize_addon_dir(a.addon_dir)
        settings.save = lambda: None   # one-off override: don't persist it
    if a.once:
        feed = Feed(data_dir, settings)
        ok = feed.check(full=a.full)
        if feed.state == "setup":
            log.error(feed.error)
        return 0 if ok else 1
    if not single_instance():
        if not signal(SHOW_EVENT):   # an older copy without the show event
            import ctypes
            ctypes.windll.user32.MessageBoxW(None, f"{APP} is already running (see the tray).", APP, 0x40)
        return 0
    settings.save()
    TrayApp(data_dir, settings).run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
