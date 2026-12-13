"""PriceHistory Feed without its interface: folders, finding WoW: Forever, settings, the feed
worker and the Windows integration (single instance, autostart, the uninstaller entry).

The fetching and rendering is feed/pricefeed.py, imported unchanged in behaviour."""
import datetime
import json
import logging
import logging.handlers
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
import traceback

if not getattr(sys, "frozen", False):
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "feed"))
import pricefeed  # noqa: E402

APP = "PriceHistory Feed"
APP_VERSION = "1.2.0"
APP_ID = "PriceHistoryFeed"            # data folder, Run value, mutex and event names
INNO_APP_ID = "{6F0B7C52-2D4E-4F7B-9B8E-3C1A5E7D9F21}"   # installer.iss AppId (uninstall entry)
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
GITHUB_REPO = "karred12-web/PriceHistory"
# DataExtra.lua sections, in the order the settings page lists them (see feed/README.md)
EXTRA_SECTIONS = {
    "hd": "Daily history of the other two auction houses",
    "snap": "Latest scan of every house (cross-house prices)",
    "sfx": "Random-suffix names (\"of the Eagle\")",
    "info": "Item quality, level and class",
    "names": "Item names",
    "tsm": "TSM region sale rates",
    "hourly": "Hourly prices of the last 48 hours",
    "vd": "Daily prices of random-suffix variants",
    "recipes": "Recipes and professions (crafting view)",
}
DEFAULTS = {
    "addon_dir": "",                  # found on first run (see find_addon_dirs)
    "region": "",                     # chosen on first run
    "set": "",
    "faction": "",
    "keep_days": 120,
    "extra_skip": "",
    "notify_errors": True,
    "notify_updates": False,          # new prices written
    "notify_addon": True,             # an addon or app update is out
    "backed_up": False,
    "setup_done": False,              # the setup wizard has run (or 1.1 settings were there)
    "theme": "system",                # system | light | dark
    "update_repo": GITHUB_REPO,
    "update_channel": "release",      # release | main
    "gh_token": "",                   # DPAPI-protected, base64 (addon.protect)
    "auto_check": True,               # look for addon and app updates every few hours
    "auto_install": False,            # install addon updates without asking
    "latest": {},                     # the last update check (addon.check_updates)
    "notified": "",                   # update versions already announced
    "addon_source": "",               # where the installed addon came from
    "tray_hint": False,               # told once that closing the window keeps the app in the tray
}
DATA_FILES = ("settings.json", "prices.db", "status.json")
NO_WINDOW = 0x08000000  # CREATE_NO_WINDOW, so schtasks doesn't flash a console
DRY_RUN = bool(os.environ.get("PHFEED_DRY_RUN"))   # tests: log Windows changes instead of making them

log = logging.getLogger("feed")


# --- folders -----------------------------------------------------------------------
def frozen():
    return bool(getattr(sys, "frozen", False))


def exe_dir():
    if frozen():
        return os.path.dirname(sys.executable)
    return os.path.dirname(os.path.abspath(__file__))


def portable():
    return frozen() and any(os.path.isfile(os.path.join(exe_dir(), f)) for f in ("portable.txt", "settings.json"))


def default_data_dir():
    """Per-user AppData, so the program folder can be read-only (Program Files) and every
    Windows user has their own settings. A folder with portable.txt or settings.json next
    to the exe keeps its data there (portable use, and how 1.0 stored it)."""
    if not frozen():
        return os.path.join(exe_dir(), "data")
    if portable():
        return exe_dir()
    base = os.environ.get("LOCALAPPDATA") or os.path.join(os.path.expanduser("~"), "AppData", "Local")
    return os.path.join(base, APP_ID)


def bundled_addon_dir():
    """Where the addon files that ship with this build are."""
    if frozen():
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


def close_logging():
    for h in list(log.handlers):
        h.close()
        log.removeHandler(h)


def local_time(ts, fmt="%H:%M"):
    return datetime.datetime.fromtimestamp(ts).strftime(fmt) if ts else "?"


def ago(ts, now=None):
    """'just now', '5 min ago', '3 h ago', 'yesterday', '4 days ago'."""
    if not ts:
        return "never"
    s = (now or time.time()) - ts
    if s < 60:
        return "just now"
    if s < 3600:
        return f"{int(s // 60)} min ago"
    if s < 86400:
        return f"{int(s // 3600)} h ago"
    d = int(s // 86400)
    return "yesterday" if d == 1 else f"{d} days ago"


def when(ts):
    """Today's times as 14:05, other days as 'Sat 12 Dec 14:05'."""
    if not ts:
        return "?"
    d = datetime.datetime.fromtimestamp(ts)
    return d.strftime("%H:%M") if d.date() == datetime.date.today() else d.strftime("%a %d %b %H:%M")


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


def _uninstall_entries(match):
    """(key name, values) of every Apps & Features entry whose key name or DisplayName
    match(name, display) accepts."""
    import winreg
    out = []
    path = r"Software\Microsoft\Windows\CurrentVersion\Uninstall"
    for hive in (winreg.HKEY_LOCAL_MACHINE, winreg.HKEY_CURRENT_USER):
        for view in (winreg.KEY_WOW64_64KEY, winreg.KEY_WOW64_32KEY):
            try:
                with winreg.OpenKey(hive, path, 0, winreg.KEY_READ | view) as k:
                    for i in range(winreg.QueryInfoKey(k)[0]):
                        try:
                            name = winreg.EnumKey(k, i)
                            with winreg.OpenKey(k, name) as sub:
                                vals = {}
                                for v in ("DisplayName", "InstallLocation", "UninstallString", "DisplayVersion"):
                                    try:
                                        vals[v] = str(winreg.QueryValueEx(sub, v)[0])
                                    except OSError:
                                        pass
                                if match(name, vals.get("DisplayName", "")):
                                    out.append((name, vals))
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
    for _name, vals in _uninstall_entries(lambda n, d: "World of Warcraft" in d):
        add(vals.get("InstallLocation", ""))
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


def game_dir(addon_dir):
    """The _forever_ folder of an AddOns\\PriceHistory folder."""
    return os.path.dirname(os.path.dirname(os.path.dirname(addon_dir))) if addon_dir else ""


def check_addon_dir(addon_dir):
    """None when addon_dir is a usable AddOns\\PriceHistory folder, else why not."""
    if not addon_dir:
        return "Pick WoW: Forever's folder."
    if not os.path.isdir(os.path.dirname(addon_dir)):
        return ("That isn't a WoW addon folder. Pick the World of Warcraft folder, its _forever_ folder, "
                "or _forever_\\Interface\\AddOns.")
    return None


# --- settings ----------------------------------------------------------------
class Settings(dict):
    def __init__(self, path):
        super().__init__(DEFAULTS)
        self.path = path
        self.lock = threading.Lock()
        try:
            with open(path, encoding="utf-8") as f:
                raw = json.load(f)
            self.update({k: v for k, v in raw.items() if k in DEFAULTS})
            if "setup_done" not in raw and self.chosen() and self["addon_dir"]:
                self["setup_done"] = True     # set up with 1.1, before the wizard existed
        except FileNotFoundError:
            pass
        except (OSError, ValueError) as e:
            log.warning(f"settings.json unreadable ({e}), using defaults")
        self["latest"] = self["latest"] if isinstance(self["latest"], dict) else {}

    def save(self):
        with self.lock:
            tmp = self.path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump({k: self[k] for k in DEFAULTS}, f, indent=1)
            os.replace(tmp, self.path)

    def chosen(self):
        """True once a region, ruleset and auction house are picked."""
        return self["region"] in REGIONS and self["set"] in RULESETS and self["faction"] in FACTIONS

    def house_label(self):
        if not self.chosen():
            return "Not chosen"
        return f"{REGIONS[self['region']]} · {RULESETS[self['set']]} · {FACTIONS[self['faction']]}"

    def skip_set(self):
        return {p.strip() for p in str(self["extra_skip"]).split(",") if p.strip()}

    def problem(self):
        """Why the feed can't run with these settings, or None."""
        if not self.chosen():
            return "Not set up yet: pick your region, ruleset and auction house."
        if not self["addon_dir"]:
            return "WoW: Forever wasn't found: pick its folder in Settings."
        if not os.path.isfile(os.path.join(self["addon_dir"], f"{ADDON}.toc")):
            return "The Price History addon isn't installed. Install it on the Addon page."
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


def delete_data(data_dir):
    """Remove the app's own files from data_dir (settings, database, log, backups), then the
    folder if that leaves it empty. Only known names, so a portable folder keeps the program."""
    close_logging()
    gone = 0
    for name in os.listdir(data_dir) if os.path.isdir(data_dir) else ():
        p = os.path.join(data_dir, name)
        known = (name in DATA_FILES or name.startswith(("prices.db", "feed.log", "settings.json", "status.json",
                                                        ".prices.db", ".status.json"))
                 or (os.path.isdir(p) and name.startswith(("backup-", "addon-backup-", "updates"))))
        if not known:
            continue
        try:
            shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)
            gone += 1
        except OSError:
            pass
    try:
        os.rmdir(data_dir)
    except OSError:
        pass
    return gone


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
        self.full_running = False
        self.status = self._read_status()
        self.full_next = False
        self.lock = threading.RLock()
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
            EXTRA_SKIP=s.skip_set())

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
        for name in FEED_FILES:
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
                self.full_running = full
                self._changed()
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
                elif isinstance(e, OSError) and getattr(e, "reason", None) is not None:
                    msg = f"Couldn't reach Umbral Market ({e.reason}). Is the PC online?"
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
                self.full_running = False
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

    def headline(self):
        """(state colour key, headline, detail) for the window and the tray tooltip."""
        st = self.status
        if self.state == "working":
            return "working", ("Downloading all prices..." if self.full_running else "Checking for new prices..."), \
                "This takes a minute the first time." if self.full_running else "Asking Umbral Market for the newest scan."
        if self.state == "setup":
            return "setup", "Not set up yet", self.error or ""
        if self.state == "error":
            return "error", "Prices couldn't be updated", self.error or ""
        if not st.get("scanned"):
            return "starting", "Starting...", "No prices written yet."
        old = time.time() - st["scanned"] > 3 * 3600
        detail = f"Scan of {when(st['scanned'])}, {st.get('items', 0):,} items."
        if st.get("next") and st["next"] > time.time():
            detail += f" Next scan expected about {local_time(st['next'])}."
        if old:
            return "error", "Prices are getting old", detail + " Umbral Market hasn't published a newer scan."
        return "ok", "Prices are up to date", detail

    def summary(self):
        """Short lines for the tray menu and tooltip."""
        _k, head, detail = self.headline()
        return [head, detail.split(". ")[0][:90]]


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
    k.OpenProcess.restype = wintypes.HANDLE
    k.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    k.QueryFullProcessImageNameW.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR,
                                             ctypes.POINTER(wintypes.DWORD)]
    k.K32EnumProcesses.argtypes = [ctypes.POINTER(wintypes.DWORD), wintypes.DWORD, ctypes.POINTER(wintypes.DWORD)]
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


def process_paths():
    """Full image paths of the processes this user may query."""
    import ctypes
    from ctypes import wintypes
    k = _k32()
    arr = (wintypes.DWORD * 4096)()
    got = wintypes.DWORD()
    if not k.K32EnumProcesses(arr, ctypes.sizeof(arr), ctypes.byref(got)):
        return []
    out = []
    buf = ctypes.create_unicode_buffer(1024)
    for pid in arr[:got.value // ctypes.sizeof(wintypes.DWORD)]:
        h = k.OpenProcess(0x1000, False, pid)   # PROCESS_QUERY_LIMITED_INFORMATION
        if not h:
            continue
        n = wintypes.DWORD(len(buf))
        if k.QueryFullProcessImageNameW(h, 0, buf, ctypes.byref(n)):
            out.append(buf.value)
        k.CloseHandle(h)
    return out


def wow_running(addon_dir):
    """True when a program inside this WoW: Forever folder runs (the game client)."""
    g = game_dir(addon_dir)
    if not g:
        return False
    g = os.path.normcase(os.path.normpath(g)) + os.sep
    try:
        return any(os.path.normcase(p).startswith(g) and p.lower().endswith(".exe") for p in process_paths())
    except OSError:
        return False


def run_command(background=True):
    if frozen():
        cmd = f'"{sys.executable}"'
    else:
        pyw = os.path.join(os.path.dirname(sys.executable), "pythonw.exe")
        cmd = f'"{pyw if os.path.isfile(pyw) else sys.executable}" "{os.path.join(exe_dir(), "feedapp.py")}"'
    return cmd + (" --background" if background else "")


def run_value():
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY) as k:
            return winreg.QueryValueEx(k, RUN_VALUE)[0]
    except OSError:
        return None


def autostart_enabled():
    """True when the Run entry starts this copy (with or without --background, 1.1 had none)."""
    v = run_value()
    return bool(v) and os.path.normcase(v.strip()).startswith(os.path.normcase(run_command(False)))


def set_autostart(on):
    """Start with Windows: a per-user Run entry, so it starts when you sign in (a tray app
    needs a signed-in desktop to show its icon). It starts in the tray, without a window."""
    import winreg
    if DRY_RUN:
        log.info(f"(dry run) start with Windows {'on' if on else 'off'}")
        return
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as k:
        if on:
            winreg.SetValueEx(k, RUN_VALUE, 0, winreg.REG_SZ, run_command())
        else:
            try:
                winreg.DeleteValue(k, RUN_VALUE)
            except FileNotFoundError:
                pass
    log.info(f"start with Windows {'on' if on else 'off'}")


def uninstaller():
    """The installer's uninstall program for this copy, or None (run from source, portable,
    or the entry is gone)."""
    if not frozen() or portable():
        return None
    for _name, vals in _uninstall_entries(lambda n, d: n.lower() == f"{INNO_APP_ID}_is1".lower()):
        cmd = vals.get("UninstallString", "").strip()
        m = re.match(r'\s*"([^"]+)"|\s*(\S+)', cmd)
        exe = m and (m.group(1) or m.group(2))
        if exe and os.path.isfile(exe) and \
                os.path.normcase(os.path.dirname(exe)) == os.path.normcase(exe_dir()):
            return exe
    return None


def installed_for_all_users():
    pf = [os.environ.get(v, "") for v in ("ProgramFiles", "ProgramFiles(x86)", "ProgramW6432")]
    return any(p and os.path.normcase(exe_dir()).startswith(os.path.normcase(p)) for p in pf)


def old_sync_enabled():
    """True when the homeserver sync task is still scheduled; it would overwrite our files."""
    try:
        out = subprocess.run(["schtasks", "/Query", "/TN", OLD_TASK, "/FO", "CSV", "/NH"],
                             capture_output=True, text=True, timeout=10, creationflags=NO_WINDOW)
    except (OSError, subprocess.SubprocessError):
        return False
    return out.returncode == 0 and "Disabled" not in out.stdout


def disable_old_sync():
    if DRY_RUN:
        log.info(f"(dry run) disable '{OLD_TASK}'")
        return True
    out = subprocess.run(["schtasks", "/Change", "/TN", OLD_TASK, "/DISABLE"],
                         capture_output=True, text=True, timeout=10, creationflags=NO_WINDOW)
    log.info(f"disable '{OLD_TASK}': {(out.stdout or out.stderr).strip()}")
    return out.returncode == 0


def windows_dark():
    """True when Windows apps use the dark theme."""
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER,
                            r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize") as k:
            return winreg.QueryValueEx(k, "AppsUseLightTheme")[0] == 0
    except OSError:
        return False


def open_path(p):
    if p and os.path.exists(p):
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
    if state:   # state dot
        c = STATE_COLORS.get(state, STATE_COLORS["starting"])
        d.ellipse([42 * s, 42 * s, 62 * s, 62 * s], fill=c, outline=(28, 30, 36), width=max(1, round(3 * s)))
    return img


def write_ico(path):
    img = make_icon("ok", 256)
    img.save(path, sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
