"""PriceHistory Feed: a Windows tray app that keeps the addon's price data current.

It does on this PC what the homeserver's pricefeed container did: checks Umbral Market
every 5 minutes, every minute while a scan is due, and when a new hourly scan is out, fetches it into a local SQLite
database and writes Data.lua and DataExtra.lua straight into the addon folder. The
fetching and rendering is feed/pricefeed.py, imported unchanged in behaviour.

Usage:
    PriceHistoryFeed.exe                  tray app (the normal way to run it)
    PriceHistoryFeed.exe --once           one check, no tray; exit code 0 = ok
    PriceHistoryFeed.exe --once --full    fetch everything and render, no tray
Options: --data-dir DIR (settings, database, log; default: the exe's folder),
         --addon-dir DIR (overrides the setting for this run only).
"""
import argparse
import datetime
import json
import logging
import logging.handlers
import os
import queue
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
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
RUN_VALUE = "PriceHistoryFeed"
OLD_TASK = "PriceHistory feed sync"   # the homeserver sync this app replaces
RETRY_SECS = 300                      # after a failed check
UMBRAL_HOME = "https://umbralmarket.com/forever"
RULESETS = {"A": "PvP", "B": "PvE", "D": "RP", "E": "RP-PvP"}
FACTIONS = {"alliance": "Alliance", "horde": "Horde", "neutral": "Blackwater"}
DEFAULTS = {
    "addon_dir": r"C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\PriceHistory",
    "region": "eu",
    "set": "A",
    "faction": "horde",
    "keep_days": 120,
    "extra_skip": "hd:110",
    "notify_errors": True,
    "notify_updates": False,
    "backed_up": False,
}
NO_WINDOW = 0x08000000  # CREATE_NO_WINDOW, so schtasks doesn't flash a console

log = logging.getLogger("feed")


def default_data_dir():
    if getattr(sys, "frozen", False):
        return os.path.dirname(sys.executable)
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")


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

    def problem(self):
        """Why the feed can't run with these settings, or None."""
        if not os.path.isfile(os.path.join(self["addon_dir"], "PriceHistory.toc")):
            return f"PriceHistory.toc not found in {self['addon_dir']}"
        return None


# --- the feed worker -------------------------------------------------------------
class Feed:
    """Runs pricefeed in a background thread: a check when pricefeed.next_check() is due
    (every 5 min, every minute while a scan is due), or on request."""

    def __init__(self, data_dir, settings, notify=None):
        self.data_dir = data_dir
        self.settings = settings
        self.notify = notify or (lambda title, msg: None)
        self.state = "starting"      # starting | working | ok | error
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
            EXTRA_SKIP={p.strip() for p in str(s["extra_skip"]).split(",") if p.strip()})

    def _changed(self):
        for fn in self.listeners:
            try:
                fn()
            except Exception:
                log.exception("listener failed")

    def _backup_once(self):
        """Before the first write, keep the files that were in the addon folder (the
        homeserver's last render) next to the database."""
        if self.settings["backed_up"]:
            return
        src = self.settings["addon_dir"]
        dst = os.path.join(self.data_dir, "backup-" + time.strftime("%Y%m%d-%H%M%S"))
        for name in ("Data.lua", "DataExtra.lua"):
            p = os.path.join(src, name)
            if os.path.isfile(p):
                os.makedirs(dst, exist_ok=True)
                with open(p, "rb") as a, open(os.path.join(dst, name), "wb") as b:
                    b.write(a.read())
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
                    raise pricefeed.FeedError(problem)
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
                msg = str(e) or type(e).__name__
                if not isinstance(e, pricefeed.FeedError):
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
        elif self.state == "error":
            lines.append("Error: " + (self.error or "")[:80])
        elif st.get("next") and st["next"] > time.time():
            lines.append(f"Next scan expected ~{local_time(st['next'])}")
        elif self.last_check:
            lines.append(f"Next check {local_time(self.next_at)}")
        return lines


# --- Windows integration -----------------------------------------------------------
def single_instance():
    import ctypes
    k = ctypes.windll.kernel32
    k.CreateMutexW(None, False, "Local\\PriceHistoryFeed")
    return k.GetLastError() != 183  # ERROR_ALREADY_EXISTS


def run_command():
    if getattr(sys, "frozen", False):
        return f'"{sys.executable}"'
    pyw = os.path.join(os.path.dirname(sys.executable), "pythonw.exe")
    return f'"{pyw if os.path.isfile(pyw) else sys.executable}" "{os.path.abspath(__file__)}"'


def autostart_enabled():
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY) as k:
            return winreg.QueryValueEx(k, RUN_VALUE)[0] == run_command()
    except OSError:
        return False


def set_autostart(on):
    import winreg
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as k:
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
    os.startfile(p)


# --- icons -------------------------------------------------------------------------
STATE_COLORS = {"ok": (46, 160, 67), "working": (56, 132, 220), "error": (210, 60, 50), "starting": (130, 130, 130)}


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
        self.feed = Feed(data_dir, settings, notify=self.notify)
        self.feed.listeners.append(lambda: self.ui.put(self.refresh))
        self.icon = pystray.Icon(RUN_VALUE, make_icon("starting"), APP, self.build_menu())

    # menu
    def build_menu(self):
        M, Menu = self.pystray.MenuItem, self.pystray.Menu
        on_ui = lambda fn: (lambda icon, item: self.ui.put(fn))  # noqa: E731
        return Menu(
            M("Status...", on_ui(self.show_status), default=True),
            M(lambda _: self.feed.summary()[0], None, enabled=False),
            M(lambda _: self.feed.summary()[1] if len(self.feed.summary()) > 1 else "", None, enabled=False,
              visible=lambda _: len(self.feed.summary()) > 1),
            Menu.SEPARATOR,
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
        tk.Button(row, text="Open log", width=12,
                  command=lambda: open_path(os.path.join(self.data_dir, "feed.log"))).pack(side="left", padx=4)
        tk.Button(row, text="Close", width=10, command=self.close_status).pack(side="right", padx=4)
        self.fill_status()
        self._tick_status()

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
                 "starting": "starting"}[f.state]
        lines = [f"House:  {st.get('label') or '-'}", f"State:  {state}"]
        if f.error:
            lines.append(f"Error:  {f.error}")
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
        lines.append(f"Addon folder:  {self.settings['addon_dir']}")
        lines.append("New prices load in game on /reload.")
        self.status_text.config(text="\n".join(lines))

    def show_settings(self):
        tk = self.tk
        from tkinter import ttk, filedialog, messagebox
        if self.settings_win is not None:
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
        v_dir = tk.StringVar(value=s["addon_dir"])
        v_region = tk.StringVar(value=s["region"])
        v_set = tk.StringVar(value=f"{s['set']}  {RULESETS.get(s['set'], '')}")
        v_fac = tk.StringVar(value=FACTIONS.get(s["faction"], s["faction"]))
        v_days = tk.StringVar(value=str(s["keep_days"]))
        v_skip = tk.StringVar(value=s["extra_skip"])
        v_nerr = tk.BooleanVar(value=s["notify_errors"])
        v_nupd = tk.BooleanVar(value=s["notify_updates"])

        def row(r, label, widget):
            ttk.Label(frm, text=label).grid(row=r, column=0, sticky="w", pady=4, padx=(0, 10))
            widget.grid(row=r, column=1, sticky="we", pady=4)
        dir_row = ttk.Frame(frm)
        ttk.Entry(dir_row, textvariable=v_dir, width=60).pack(side="left", fill="x", expand=True)
        ttk.Button(dir_row, text="Browse...", command=lambda: v_dir.set(
            filedialog.askdirectory(parent=w, initialdir=v_dir.get()) or v_dir.get())).pack(side="left", padx=(6, 0))
        row(0, "Addon folder", dir_row)
        row(1, "Region", ttk.Combobox(frm, textvariable=v_region, values=["eu", "us"], state="readonly", width=10))
        row(2, "Ruleset", ttk.Combobox(frm, textvariable=v_set, state="readonly", width=14,
                                       values=[f"{k}  {v}" for k, v in RULESETS.items()]))
        row(3, "Main auction house", ttk.Combobox(frm, textvariable=v_fac, state="readonly", width=14,
                                                  values=list(FACTIONS.values())))
        row(4, "Days of history", ttk.Spinbox(frm, from_=14, to=365, textvariable=v_days, width=8))
        row(5, "Leave out of DataExtra.lua", ttk.Entry(frm, textvariable=v_skip, width=30))
        ttk.Label(frm, text="Comma separated: hd, snap, sfx, info, names, tsm, hourly, vd, recipes, "
                  "or one house as hd:110 / snap:110", foreground="#666").grid(row=6, column=1, sticky="w")
        ttk.Checkbutton(frm, text="Notify me when the feed fails", variable=v_nerr).grid(
            row=7, column=1, sticky="w", pady=(10, 0))
        ttk.Checkbutton(frm, text="Notify me when new prices are written", variable=v_nupd).grid(
            row=8, column=1, sticky="w")

        def save():
            new = {
                "addon_dir": v_dir.get().strip(), "region": v_region.get(), "set": v_set.get().split()[0],
                "faction": next(k for k, v in FACTIONS.items() if v == v_fac.get()),
                "extra_skip": v_skip.get().strip(),
                "notify_errors": v_nerr.get(), "notify_updates": v_nupd.get(),
            }
            try:
                new["keep_days"] = max(14, min(365, int(v_days.get())))
            except ValueError:
                messagebox.showerror(APP, "Days of history must be a number.", parent=w)
                return
            if not os.path.isfile(os.path.join(new["addon_dir"], "PriceHistory.toc")):
                messagebox.showerror(APP, "That folder has no PriceHistory.toc. Pick the addon's own folder "
                                     "(Interface\\AddOns\\PriceHistory).", parent=w)
                return
            refetch = any(new[k] != s[k] for k in ("addon_dir", "region", "set", "faction", "keep_days", "extra_skip"))
            if new["addon_dir"] != s["addon_dir"]:
                new["backed_up"] = False
            s.update(new)
            s.save()
            log.info("settings saved: " + ", ".join(f"{k}={s[k]}" for k in
                                                    ("region", "set", "faction", "keep_days", "extra_skip", "addon_dir")))
            close()
            if refetch:
                self.feed.request(full=True)
            self.refresh()
        btns = ttk.Frame(frm)
        btns.grid(row=9, column=0, columnspan=2, sticky="e", pady=(14, 0))
        ttk.Button(btns, text="Save", command=save).pack(side="left", padx=4)
        ttk.Button(btns, text="Cancel", command=close).pack(side="left")
        ttk.Label(frm, text="Changing the house, ruleset, days or sections downloads everything again "
                  "(about 5 MB).", foreground="#666").grid(row=10, column=0, columnspan=2, sticky="w", pady=(8, 0))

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

    def run(self):
        log.info(f"{APP} started, data folder {self.data_dir}")

        def background():
            self.old_sync = old_sync_enabled()
            if self.old_sync:
                log.warning(f"the homeserver sync task '{OLD_TASK}' is still enabled and will overwrite Data.lua")
            self.feed.loop()
        threading.Thread(target=self.icon.run, daemon=True).start()
        threading.Thread(target=background, daemon=True).start()
        self.root.after(200, self.pump)
        self.root.after(500, self.refresh)
        self.root.mainloop()
        log.info(f"{APP} stopped")


def main():
    ap = argparse.ArgumentParser(description=APP)
    ap.add_argument("--once", action="store_true", help="one check without the tray, then exit")
    ap.add_argument("--full", action="store_true", help="with --once: fetch everything, not just a poll")
    ap.add_argument("--data-dir", default=None)
    ap.add_argument("--addon-dir", default=None, help="override the addon folder for this run")
    ap.add_argument("--write-ico", metavar="PATH", help="write the app icon (build step) and exit")
    a = ap.parse_args()
    if a.write_ico:
        write_ico(a.write_ico)
        return 0
    data_dir = os.path.abspath(a.data_dir or default_data_dir())
    setup_logging(data_dir, console=a.once)
    settings = Settings(os.path.join(data_dir, "settings.json"))
    if a.addon_dir:
        settings["addon_dir"] = a.addon_dir
        settings.save = lambda: None   # one-off override: don't persist it
    if a.once:
        return 0 if Feed(data_dir, settings).check(full=a.full) else 1
    if not single_instance():
        import ctypes
        ctypes.windll.user32.MessageBoxW(None, f"{APP} is already running (see the tray).", APP, 0x40)
        return 0
    if not os.path.isfile(settings.path):
        settings.save()
    TrayApp(data_dir, settings).run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
