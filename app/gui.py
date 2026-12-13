"""PriceHistory Feed's interface: the tray icon, the main window (Home, Addon, Settings,
Activity, About), the setup wizard and the uninstall prompt. Tkinter with the Sun Valley
theme (Windows 11 look, light or dark), which falls back to the plain Windows theme."""
import os
import queue
import threading
import time
import tkinter as tk
import tkinter.font as tkfont
import webbrowser
from tkinter import filedialog, messagebox, ttk

import addon
import core
import pricefeed
from core import APP, APP_VERSION, FACTIONS, REGIONS, RULESETS, log

FACTION_NOTES = {"alliance": "Alliance auction house", "horde": "Horde auction house",
                 "neutral": "Blackwater (neutral) auction house"}
ICONS = {"home": "", "addon": "", "settings": "", "activity": "", "about": ""}


# --- theme ---------------------------------------------------------------------------
class Theme:
    def __init__(self, root, settings):
        self.root = root
        self.settings = settings
        self.scale = root.winfo_fpixels("1i") / 96
        fams = set(tkfont.families(root))
        self.icon_font = next((f for f in ("Segoe Fluent Icons", "Segoe MDL2 Assets") if f in fams), None)
        ui = "Segoe UI Variable Text" if "Segoe UI Variable Text" in fams else "Segoe UI"
        semi = "Segoe UI Variable Display Semib" if "Segoe UI Variable Display Semib" in fams else "Segoe UI Semibold"
        self.f = {"body": (ui, 10), "small": (ui, 9), "h1": (semi, 20), "h2": (semi, 13), "h3": (semi, 10),
                  "big": (semi, 15), "value": (semi, 14), "icon": (self.icon_font or ui, 13), "mono": ("Consolas", 9)}
        self.apply()

    def px(self, n):
        return int(n * self.scale)

    def mode(self):
        t = self.settings["theme"]
        return t if t in ("light", "dark") else ("dark" if core.windows_dark() else "light")

    def apply(self):
        self.dark = self.mode() == "dark"
        s = ttk.Style(self.root)
        try:
            import sv_ttk
            sv_ttk.set_theme("dark" if self.dark else "light", self.root)
            self.sv = True
        except Exception as e:   # no sv_ttk: the plain Windows look still works
            log.warning(f"Sun Valley theme unavailable ({e}), using the Windows theme")
            s.theme_use("vista" if "vista" in s.theme_names() else s.theme_use())
            self.sv, self.dark = False, False
        bg = s.lookup("TFrame", "background") or ("#1c1c1c" if self.dark else "#fafafa")
        if self.dark:
            p = dict(bg=bg, card="#2b2b2b", border="#3a3a3a", fg="#f3f3f3", muted="#a6a6a6", accent="#60cdff",
                     nav="#202020", hover="#2d2d2d", sel="#333333", ok="#3fb950", warn="#d29922", err="#ff7b72",
                     info="#58a6ff", idle="#8b8b8b", warnbg="#3d3214", errbg="#43201f", okbg="#1d3424", infobg="#1c2c3f")
        else:
            p = dict(bg=bg, card="#ffffff", border="#e3e3e3", fg="#1a1a1a", muted="#5e5e5e", accent="#005fb8",
                     nav="#f0f0f0", hover="#e6e6e6", sel="#ffffff", ok="#1a7f37", warn="#9a6700", err="#c42b1c",
                     info="#0969da", idle="#7a7a7a", warnbg="#fff4ce", errbg="#fde7e9", okbg="#dff6dd", infobg="#e5f1fb")
        self.p = p
        for base in ("TFrame", "TLabel", "TCheckbutton", "TRadiobutton", "Switch.TCheckbutton"):
            s.configure(base, background=p["bg"])
            s.configure("Card." + base, background=p["card"])
        s.configure("Nav.TFrame", background=p["nav"])
        self.root.configure(bg=p["bg"])
        self.state_color = {"ok": p["ok"], "working": p["info"], "error": p["err"], "setup": p["warn"],
                            "starting": p["idle"]}

    def window(self, w):
        """Dark title bar on Windows 10/11 to match a dark theme."""
        w.configure(bg=self.p["bg"])
        try:
            import ctypes
            w.update_idletasks()
            hwnd = ctypes.windll.user32.GetParent(w.winfo_id())
            v = ctypes.c_int(1 if self.dark else 0)
            for attr in (20, 19):   # DWMWA_USE_IMMERSIVE_DARK_MODE (new, old builds)
                if ctypes.windll.dwmapi.DwmSetWindowAttribute(hwnd, attr, ctypes.byref(v), ctypes.sizeof(v)) == 0:
                    break
        except Exception:
            pass


# --- small building blocks ----------------------------------------------------------------
class UI:
    """Widget helpers bound to a theme."""

    def __init__(self, theme):
        self.t = theme

    def label(self, parent, text="", font="body", color="fg", bg="bg", wrap=0, **kw):
        p = self.t.p
        return tk.Label(parent, text=text, font=self.t.f[font], fg=p.get(color, color), bg=p.get(bg, bg),
                        wraplength=self.t.px(wrap) if wrap else 0, justify="left", anchor="w", **kw)

    def card(self, parent, title=None, pad=16):
        p = self.t.p
        outer = tk.Frame(parent, bg=p["card"], highlightthickness=1, highlightbackground=p["border"],
                         highlightcolor=p["border"])
        inner = tk.Frame(outer, bg=p["card"])
        inner.pack(fill="both", expand=True, padx=self.t.px(pad), pady=self.t.px(pad - 2))
        if title:
            self.label(inner, title, "h3", bg="card").pack(anchor="w", pady=(0, self.t.px(6)))
        inner.outer = outer
        return inner

    def link(self, parent, text, cmd, bg="bg", font="body"):
        lab = self.label(parent, text, font, "accent", bg, cursor="hand2")
        lab.bind("<Button-1>", lambda e: cmd())
        lab.ufont = tkfont.Font(font=self.t.f[font])
        lab.ufont.configure(underline=1)
        lab.bind("<Enter>", lambda e: lab.config(font=lab.ufont))
        lab.bind("<Leave>", lambda e: lab.config(font=self.t.f[font]))
        return lab

    def dot(self, parent, bg="card", size=14):
        c = tk.Canvas(parent, width=self.t.px(size), height=self.t.px(size), bg=self.t.p[bg], highlightthickness=0)
        c.create_oval(1, 1, self.t.px(size) - 1, self.t.px(size) - 1, fill=self.t.p["idle"], outline="", tags="d")
        c.set = lambda color: c.itemconfig("d", fill=self.t.p.get(color, color))
        return c

    def row(self, parent, bg="card", pady=0):
        f = tk.Frame(parent, bg=self.t.p[bg])
        f.pack(fill="x", pady=pady)
        return f

    def banner(self, parent, kind, text, action=None, cmd=None):
        """A coloured strip with a message and an optional button."""
        p = self.t.p
        bg = p[{"warn": "warnbg", "error": "errbg", "ok": "okbg", "info": "infobg"}[kind]]
        f = tk.Frame(parent, bg=bg, highlightthickness=1, highlightbackground=p["border"])
        f.pack(fill="x", pady=(0, self.t.px(10)))
        tk.Label(f, text={"warn": "⚠", "error": "✖", "ok": "✔", "info": "ℹ"}[kind],
                 bg=bg, fg=p[{"warn": "warn", "error": "err", "ok": "ok", "info": "info"}[kind]],
                 font=self.t.f["h2"]).pack(side="left", padx=(self.t.px(12), self.t.px(8)), pady=self.t.px(8))
        if action:
            ttk.Button(f, text=action, command=cmd).pack(side="right", padx=self.t.px(10), pady=self.t.px(8))
        tk.Label(f, text=text, bg=bg, fg=p["fg"], font=self.t.f["body"], justify="left", anchor="w",
                 wraplength=self.t.px(500)).pack(side="left", fill="x", expand=True, pady=self.t.px(8))
        return f


class Scroll(tk.Frame):
    """A vertically scrolling frame; put content in .body."""

    def __init__(self, parent, bg):
        super().__init__(parent, bg=bg)
        self.canvas = tk.Canvas(self, bg=bg, highlightthickness=0, bd=0)
        self.bar = ttk.Scrollbar(self, orient="vertical", command=self.canvas.yview)
        self.body = tk.Frame(self.canvas, bg=bg)
        self.win = self.canvas.create_window(0, 0, window=self.body, anchor="nw")
        self.canvas.configure(yscrollcommand=self.bar.set)
        self.canvas.pack(side="left", fill="both", expand=True)
        self.bar.pack(side="right", fill="y")
        self.body.bind("<Configure>", lambda e: self.canvas.configure(scrollregion=self.canvas.bbox("all")))
        self.canvas.bind("<Configure>", lambda e: self.canvas.itemconfig(self.win, width=e.width))
        self.bind_all_wheel()

    def bind_all_wheel(self):
        def wheel(e):
            if self.winfo_exists() and self.winfo_ismapped():
                x, y = self.winfo_pointerxy()
                w = self.winfo_containing(x, y)
                while w is not None and w is not self:
                    w = w.master
                if w is self and self.body.winfo_height() > self.canvas.winfo_height():
                    self.canvas.yview_scroll(int(-e.delta / 120), "units")
        self.bind_all("<MouseWheel>", wheel, add="+")


# --- the app ---------------------------------------------------------------------------
class App:
    def __init__(self, data_dir, settings, background=False):
        import pystray
        self.pystray = pystray
        self.data_dir = data_dir
        self.settings = settings
        self.background = background
        self.ui_queue = queue.Queue()
        try:
            import ctypes
            ctypes.windll.shcore.SetProcessDpiAwareness(1)   # sharp text on scaled displays
        except (OSError, AttributeError):
            pass
        self.root = tk.Tk()
        self.root.withdraw()
        self.root.title(APP)
        from PIL import ImageTk
        self.window_icon = ImageTk.PhotoImage(core.make_icon(None, 32))
        self.big_icon = ImageTk.PhotoImage(core.make_icon(None, 56))
        self.root.iconphoto(True, self.window_icon)
        self.theme = Theme(self.root, settings)
        self.w = UI(self.theme)
        self.main = None
        self.wizard = None
        self.busy = None              # the running task's description
        self.progress = None          # its progress text
        self.old_sync = False
        self.stopping = False
        self.upd_wake = threading.Event()
        self.feed = core.Feed(data_dir, settings, notify=self.notify)
        self.feed.listeners.append(lambda: self.ui_queue.put(self.refresh))
        self.icon = pystray.Icon(core.RUN_VALUE, core.make_icon("starting"), APP, self.tray_menu())

    # -- shared state
    def addon_status(self):
        return addon.status(self.settings)

    def notify(self, title, msg):
        try:
            self.icon.notify(msg, title)
        except Exception:
            pass

    def refresh(self):
        k, head, detail = self.feed.headline()
        try:
            self.icon.icon = core.make_icon(k)
            self.icon.title = f"{APP}\n{head}\n{detail.split('. ')[0]}"[:127]
            self.icon.update_menu()
        except Exception:   # the tray icon isn't up yet
            pass
        if self.main is not None:
            self.main.refresh()
        if self.wizard is not None:
            self.wizard.on_feed()

    def run_task(self, name, fn, done=None, lock_feed=False):
        """Run fn in a worker thread, one task at a time; done(result, error) on the Tk thread."""
        if self.busy:
            messagebox.showinfo(APP, f"Please wait: {self.busy.lower()}.", parent=self.top())
            return False
        self.busy, self.progress = name, None
        self.refresh()

        def work():
            r, err = None, None
            try:
                if lock_feed:
                    if not self.feed.lock.acquire(blocking=False):
                        self.set_progress("Waiting for the price download to finish...")
                        self.feed.lock.acquire()
                    try:
                        r = fn()
                    finally:
                        self.feed.lock.release()
                else:
                    r = fn()
            except (addon.UpdateError, pricefeed.FeedError, OSError) as e:
                err = str(e) or type(e).__name__
                log.error(f"{name}: {err}")
            except Exception as e:
                log.exception(f"{name} failed")
                err = f"{type(e).__name__}: {e}"

            def finish():
                self.busy, self.progress = None, None
                if done:
                    done(r, err)
                self.refresh()
            self.ui_queue.put(finish)
        threading.Thread(target=work, daemon=True).start()
        return True

    def set_progress(self, text):
        def put():
            self.progress = text
            if self.main is not None:
                self.main.refresh_busy()
        self.ui_queue.put(put)

    def download_progress(self, got, total):
        self.set_progress(f"{got / 1e6:.1f} of {total / 1e6:.1f} MB" if total else f"{got / 1e6:.1f} MB")

    def top(self):
        for w in (self.wizard, self.main):
            if w is not None and w.win.winfo_exists():
                return w.win
        return self.root

    # -- actions shared by the window, the wizard and the tray
    def install_addon(self, how="best", backup_dir=None):
        """how: best | github | bundled | restore."""
        s = self.settings
        if core.check_addon_dir(s["addon_dir"]):
            messagebox.showerror(APP, "Pick WoW: Forever's folder in Settings first.", parent=self.top())
            return
        was = addon.status(s)

        def fn():
            if how == "github":
                return addon.install_latest(s, self.data_dir, self.download_progress)
            if how == "bundled":
                v = addon.install_bundled(s["addon_dir"], self.data_dir)
                s["addon_source"] = "the copy bundled with the app"
            elif how == "restore":
                v = addon.restore(backup_dir, s["addon_dir"], self.data_dir)
                s["addon_source"] = f"a backup ({os.path.basename(backup_dir)})"
            else:
                return addon.install_best(s, self.data_dir, self.download_progress)
            s.save()
            return v

        def done(v, err):
            if err:
                messagebox.showerror(APP, f"The addon couldn't be installed.\n\n{err}", parent=self.top())
                return
            self.feed.request()
            first = was["state"] == "missing"
            game = core.wow_running(s["addon_dir"])
            msg = f"Price History {v} is installed."
            if game:
                msg += (" WoW: Forever is running: restart it fully so it loads the addon." if first else
                        " Type /reload in game to load it (restart the game if anything looks off).")
            elif first:
                msg += " Start WoW: Forever and it's in your addon list. Prices follow within a minute."
            messagebox.showinfo(APP, msg, parent=self.top())
        self.run_task("Installing the addon", fn, done, lock_feed=True)

    def check_updates(self, quiet=False, done=None):
        def fn():
            return addon.check_updates(self.settings)

        def finish(r, err):
            if err and not quiet:
                messagebox.showerror(APP, f"Couldn't check GitHub for updates.\n\n{err}", parent=self.top())
            if done:
                done(r, err)
        self.run_task("Checking GitHub for updates", fn, finish)

    def after_update_check(self):
        """Announce (once per version) or auto-install what the last check found. Worker thread."""
        s = self.settings
        st = addon.status(s)
        if st["state"] == "older" and st["best_source"] == "github":
            if s["auto_install"]:
                try:
                    with self.feed.lock:
                        v = addon.install_latest(s, self.data_dir)
                    self.feed.request()
                    self.notify("Price History updated", f"Version {v} is installed. Type /reload in game.")
                except addon.UpdateError as e:
                    log.error(f"automatic addon update failed: {e}")
            elif s["notify_addon"] and f"addon {st['best']}" not in s["notified"]:
                self.notify("Addon update", f"Price History {st['best']} is out. Open {APP} to update.")
                s["notified"] = (s["notified"] + f" addon {st['best']}").strip()[-200:]
                s.save()
        app = addon.app_update(s)
        if app and s["notify_addon"] and f"app {app['version']}" not in s["notified"]:
            self.notify("App update", f"{APP} {app['version']} is out. Open {APP} > About to install it.")
            s["notified"] = (s["notified"] + f" app {app['version']}").strip()[-200:]
            s.save()
        self.ui_queue.put(self.refresh)

    def updates_loop(self):
        self.upd_wake.wait(20)
        while not self.stopping:
            if addon.check_due(self.settings) and not self.busy and self.settings["setup_done"]:
                try:
                    addon.check_updates(self.settings)
                    self.after_update_check()
                except addon.UpdateError:
                    pass
            self.upd_wake.wait(600)
            self.upd_wake.clear()

    def install_app_update(self):
        app = addon.app_update(self.settings)
        if not app:
            return
        if not messagebox.askyesno(APP, f"Download {APP} {app['version']} ({(app.get('size') or 0) / 1e6:.0f} MB) "
                                   "from GitHub and install it?\n\nThe app closes, updates and starts again.",
                                   parent=self.top()):
            return

        def done(v, err):
            if err:
                messagebox.showerror(APP, f"The update couldn't be installed.\n\n{err}", parent=self.top())
        self.run_task("Downloading the app update",
                      lambda: addon.install_app_update(self.settings, self.data_dir, self.download_progress), done)

    def update_now(self, do_addon=True, do_app=True):
        """One click: ask GitHub now and install whatever is newer (the addon, the app or both)."""
        s = self.settings
        if do_addon and not do_app and core.check_addon_dir(s["addon_dir"]):
            messagebox.showerror(APP, "Pick WoW: Forever's folder in Settings first.", parent=self.top())
            return
        what = "the addon and the app" if do_addon and do_app else "the addon" if do_addon else "the app"

        def done(r, err):
            if err:
                messagebox.showerror(APP, f"Couldn't update {what}.\n\n{err}", parent=self.top())
                return
            msg = []
            if r["addon"]:
                self.feed.request()
                msg.append(f"Price History {r['addon']} is installed."
                           + (" Type /reload in game to load it." if core.wow_running(s["addon_dir"]) else ""))
            elif do_addon:
                st = r["addon_state"]
                msg.append(f"Price History {st['installed']} is up to date." if st["installed"] else
                           "The addon isn't installed: pick WoW: Forever's folder in Settings.")
            if r["app"]:
                msg.append(f"{APP} {r['app']} is installing: the app closes and starts again in a moment.")
            elif r["app_error"]:
                msg.append(f"{APP} wasn't updated: {r['app_error']}")
            elif do_app:
                msg.append(f"{APP} {APP_VERSION} is up to date.")
            if r["app"]:   # Setup closes this app: a notification outlives it, a dialog wouldn't
                self.notify("Updating", " ".join(msg))
            else:
                messagebox.showinfo(APP, "\n\n".join(msg), parent=self.top())
        self.run_task(f"Updating {what}", lambda: addon.update_now(s, self.data_dir, do_addon, do_app,
                                                                    self.download_progress), done, lock_feed=True)

    def uninstall_addon(self):
        s = self.settings
        if not addon.installed(s["addon_dir"]):
            return
        UninstallAddonDialog(self)

    def uninstall_app(self):
        exe = core.uninstaller()
        if not exe:
            messagebox.showinfo(APP, "This copy wasn't installed with Setup (it runs from source or as a portable "
                                "folder), so there's nothing to uninstall: quit it and delete its folder.",
                                parent=self.top())
            return
        if not messagebox.askyesno(APP, f"Uninstall {APP}?\n\nWindows' uninstaller opens next, and asks whether to "
                                   "remove the addon and your data too.", parent=self.top()):
            return
        import subprocess
        subprocess.Popen([exe], close_fds=True)   # it asks this app to quit

    def turn_off_old_sync(self):
        if messagebox.askyesno(APP, f"The scheduled task \"{core.OLD_TASK}\" still copies the homeserver's "
                               "Data.lua into the addon folder every 2 minutes, over the files this app "
                               "writes.\n\nTurn that task off? (It is only disabled, not deleted.)",
                               parent=self.top()):
            ok = core.disable_old_sync()
            self.old_sync = core.old_sync_enabled()
            if not ok:
                messagebox.showerror(APP, "Couldn't disable the task; see Activity.", parent=self.top())
            self.refresh()

    # -- windows
    def show(self, page="home"):
        if not self.settings["setup_done"]:
            return self.show_wizard()
        if self.main is None or not self.main.win.winfo_exists():
            self.main = MainWindow(self)
        self.main.open(page)

    def show_wizard(self):
        if self.wizard is None or not self.wizard.win.winfo_exists():
            self.wizard = Wizard(self)
        self.wizard.win.deiconify()
        self.wizard.win.lift()
        self.wizard.win.focus_force()

    def retheme(self):
        page = self.main.page if self.main is not None else None
        if self.main is not None:
            self.main.win.destroy()
            self.main = None
        self.theme.apply()
        if page:
            self.show(page)

    # -- tray
    def tray_menu(self):
        M, Menu = self.pystray.MenuItem, self.pystray.Menu
        on_ui = lambda fn: (lambda icon, item: self.ui_queue.put(fn))  # noqa: E731

        def addon_item(_):
            st = self.addon_status()
            return f"Update the addon to {st['best']}" if st["state"] == "older" else "Install the Price History addon"
        return Menu(
            M(f"Open {APP}", on_ui(self.show), default=True),
            M(lambda _: self.feed.summary()[0], None, enabled=False),
            M(lambda _: self.feed.summary()[1], None, enabled=False, visible=lambda _: bool(self.feed.summary()[1])),
            Menu.SEPARATOR,
            M("Check for new prices now", lambda icon, item: self.feed.request()),
            M("Update the addon and app now", on_ui(self.update_now), visible=lambda _: self.settings["setup_done"]),
            M(addon_item, on_ui(self.install_addon),
              visible=lambda _: self.settings["setup_done"] and self.addon_status()["state"] in ("missing", "older")),
            M(lambda _: f"Install {APP} {(addon.app_update(self.settings) or {}).get('version')}",
              on_ui(self.install_app_update), visible=lambda _: bool(addon.app_update(self.settings))),
            M("Homeserver sync is still on: turn it off", on_ui(self.turn_off_old_sync),
              visible=lambda _: self.old_sync),
            Menu.SEPARATOR,
            M("Settings", on_ui(lambda: self.show("settings"))),
            M("Data by Umbral Market", lambda icon, item: webbrowser.open(core.UMBRAL_HOME)),
            M("Quit", on_ui(self.quit)),
        )

    # -- main loop
    def pump(self):
        try:
            while True:
                self.ui_queue.get_nowait()()
        except queue.Empty:
            pass
        except Exception:
            log.exception("interface error")
        self.root.after(100, self.pump)

    def quit(self):
        self.stopping = True
        self.feed.stopping = True
        self.feed.wake.set()
        self.upd_wake.set()
        try:
            self.icon.stop()
        except Exception:
            pass
        self.root.quit()

    def listen(self, name, fn, manual):
        """Run fn on the Tk thread whenever another process sets the named event."""
        k = core._k32()
        h = k.CreateEventW(None, manual, False, name)
        if not h:
            log.warning(f"couldn't create event {name}")
            return

        def wait():
            while k.WaitForSingleObject(h, 0xFFFFFFFF) == 0:
                self.ui_queue.put(fn)
                if manual:
                    return
        threading.Thread(target=wait, daemon=True).start()

    def start(self):
        if not self.settings["setup_done"]:
            self.show_wizard()
        elif not self.background:
            self.show()

    def run(self):
        log.info(f"{APP} {APP_VERSION} started, data folder {self.data_dir}")
        self.listen(core.QUIT_EVENT, self.quit, manual=True)
        self.listen(core.SHOW_EVENT, self.show, manual=False)

        def background():
            self.old_sync = core.old_sync_enabled()
            if self.old_sync:
                log.warning(f"the homeserver sync task '{core.OLD_TASK}' is still enabled and will overwrite Data.lua")
            self.feed.loop()
        threading.Thread(target=self.icon.run, daemon=True).start()
        threading.Thread(target=background, daemon=True).start()
        threading.Thread(target=self.updates_loop, daemon=True).start()
        self.root.after(100, self.pump)
        self.root.after(400, self.refresh)
        self.root.after(500, self.start)
        self.root.mainloop()
        log.info(f"{APP} stopped")


# --- the main window ----------------------------------------------------------------------
class MainWindow:
    PAGES = (("home", "Home"), ("addon", "Addon"), ("settings", "Settings"), ("activity", "Activity"),
             ("about", "About"))

    def __init__(self, app):
        self.app, self.t, self.w = app, app.theme, app.w
        p = self.t.p
        self.win = tk.Toplevel(app.root)
        self.win.title(APP)
        self.win.geometry(f"{self.t.px(900)}x{self.t.px(640)}")
        self.win.minsize(self.t.px(760), self.t.px(520))
        self.win.protocol("WM_DELETE_WINDOW", self.close)
        self.t.window(self.win)
        nav = tk.Frame(self.win, bg=p["nav"], width=self.t.px(200))
        nav.pack(side="left", fill="y")
        nav.pack_propagate(False)
        head = tk.Frame(nav, bg=p["nav"])
        head.pack(fill="x", padx=self.t.px(14), pady=(self.t.px(16), self.t.px(18)))
        tk.Label(head, image=app.window_icon, bg=p["nav"]).pack(side="left")
        tk.Label(head, text="PriceHistory\nFeed", bg=p["nav"], fg=p["fg"], font=self.t.f["h3"],
                 justify="left").pack(side="left", padx=(self.t.px(8), 0))
        self.nav_items = {}
        for key, label in self.PAGES:
            self.nav_items[key] = self._nav_item(nav, key, label)
        foot = tk.Frame(nav, bg=p["nav"])
        foot.pack(side="bottom", fill="x", padx=self.t.px(16), pady=self.t.px(14))
        self.w.link(foot, "Data by Umbral Market", lambda: webbrowser.open(core.UMBRAL_HOME), bg="nav",
                    font="small").pack(anchor="w")
        self.w.label(foot, f"Version {APP_VERSION}", "small", "muted", "nav").pack(anchor="w")
        tk.Frame(self.win, bg=p["border"], width=1).pack(side="left", fill="y")
        self.content = tk.Frame(self.win, bg=p["bg"])
        self.content.pack(side="left", fill="both", expand=True)
        self.pages = {}
        self.page = None
        self._tick()

    def _nav_item(self, nav, key, label):
        p = self.t.p
        f = tk.Frame(nav, bg=p["nav"], cursor="hand2")
        f.pack(fill="x", padx=self.t.px(8), pady=1)
        bar = tk.Frame(f, bg=p["nav"], width=self.t.px(3), height=self.t.px(18))
        bar.pack(side="left", padx=(0, self.t.px(8)))
        parts = [f, bar]
        if self.t.icon_font:
            ic = tk.Label(f, text=ICONS[key], font=self.t.f["icon"], bg=p["nav"], fg=p["fg"])
            ic.pack(side="left", padx=(0, self.t.px(10)), pady=self.t.px(8))
            parts.append(ic)
        lab = tk.Label(f, text=label, font=self.t.f["body"], bg=p["nav"], fg=p["fg"], anchor="w")
        lab.pack(side="left", fill="x", expand=True, pady=self.t.px(8))
        badge = tk.Label(f, text="", font=self.t.f["small"], bg=p["nav"], fg=p["accent"])
        badge.pack(side="right", padx=self.t.px(8))
        parts += [lab, badge]
        item = {"frame": f, "bar": bar, "parts": parts, "badge": badge}

        def paint(hover=False):
            sel = self.page == key
            bg = p["sel"] if sel else (p["hover"] if hover else p["nav"])
            for w in parts:
                if w is not bar:
                    w.config(bg=bg)
            bar.config(bg=p["accent"] if sel else bg)
        item["paint"] = paint
        for w in parts:
            w.bind("<Button-1>", lambda e: self.open(key))
            w.bind("<Enter>", lambda e: paint(True))
            w.bind("<Leave>", lambda e: paint(False))
        return item

    def open(self, page="home"):
        self.win.deiconify()
        self.win.lift()
        self.win.focus_force()
        if page != self.page:
            if self.page in self.pages:
                self.pages[self.page].frame.pack_forget()
                self.pages[self.page].hidden()
            self.page = page
            if page not in self.pages:
                cls = {"home": HomePage, "addon": AddonPage, "settings": SettingsPage, "activity": ActivityPage,
                       "about": AboutPage}[page]
                self.pages[page] = cls(self, self.content)
            self.pages[page].frame.pack(fill="both", expand=True)
            self.pages[page].shown()
        for it in self.nav_items.values():
            it["paint"]()
        self.refresh()

    def refresh(self):
        st = self.app.addon_status()
        self.nav_items["addon"]["badge"].config(text="●" if st["state"] in ("missing", "older") else "")
        self.nav_items["about"]["badge"].config(text="●" if addon.app_update(self.app.settings) else "")
        if self.page in self.pages:
            self.pages[self.page].refresh()

    def refresh_busy(self):
        if self.page in self.pages:
            self.pages[self.page].refresh_busy()

    def _tick(self):
        if self.win.winfo_exists():
            if self.win.state() != "withdrawn":
                self.refresh()
            self.win.after(15000, self._tick)

    def close(self):
        page = self.pages.get("settings")
        if page and page.dirty() and not messagebox.askyesno(
                APP, "Your settings changes aren't saved. Close anyway?", parent=self.win):
            return
        self.win.destroy()
        self.app.main = None
        if not self.app.settings.get("tray_hint"):
            self.app.notify(APP, "Still running in the tray, keeping your prices current. Right-click the icon to quit.")
            self.app.settings["tray_hint"] = True


class Page:
    title = ""

    def __init__(self, mw, parent, scroll=False):
        self.mw, self.app, self.t, self.w = mw, mw.app, mw.t, mw.w
        self.s = self.app.settings
        p = self.t.p
        self.frame = tk.Frame(parent, bg=p["bg"])
        pad = self.t.px(28)
        top = tk.Frame(self.frame, bg=p["bg"])
        top.pack(fill="x", padx=pad, pady=(self.t.px(22), self.t.px(12)))
        self.w.label(top, self.title, "h1").pack(side="left")
        self.busy_box = tk.Frame(top, bg=p["bg"])
        self.busy_box.pack(side="right")
        self.busy_label = self.w.label(self.busy_box, "", "small", "muted")
        self.busy_label.pack(side="right", padx=(self.t.px(8), 0))
        self.busy_bar = ttk.Progressbar(self.busy_box, mode="indeterminate", length=self.t.px(110))
        if scroll:
            sc = Scroll(self.frame, p["bg"])
            sc.pack(fill="both", expand=True, padx=(pad, self.t.px(6)))
            self.body = tk.Frame(sc.body, bg=p["bg"])
            self.body.pack(fill="both", expand=True, padx=(0, self.t.px(16)))
        else:
            self.body = tk.Frame(self.frame, bg=p["bg"])
            self.body.pack(fill="both", expand=True, padx=pad)
        self.gap = self.t.px(12)
        self.build()

    def build(self):
        pass

    def refresh(self):
        self.refresh_busy()

    def refresh_busy(self):
        busy = self.app.busy
        if busy:
            self.busy_label.config(text=busy + ("  " + self.app.progress if self.app.progress else ""))
            if not self.busy_bar.winfo_ismapped():
                self.busy_bar.pack(side="right")
                self.busy_bar.start(12)
        else:
            self.busy_label.config(text="")
            if self.busy_bar.winfo_ismapped():
                self.busy_bar.stop()
                self.busy_bar.pack_forget()

    def shown(self):
        pass

    def hidden(self):
        pass

    def enable(self, button, on):
        button.state(["!disabled"] if on else ["disabled"])


class HomePage(Page):
    title = "Home"

    def build(self):
        p, w, px = self.t.p, self.w, self.t.px
        self.banners = tk.Frame(self.body, bg=p["bg"])
        self.banners.pack(fill="x")
        self.banner_key = None
        hero = w.card(self.body, pad=20)
        hero.outer.pack(fill="x", pady=(0, self.gap))
        self.dot = w.dot(hero, size=16)
        self.dot.pack(side="left", anchor="n", pady=px(6), padx=(0, px(14)))
        txt = tk.Frame(hero, bg=p["card"])
        txt.pack(side="left", fill="both", expand=True)
        self.head = w.label(txt, "", "big", bg="card")
        self.head.pack(anchor="w")
        self.detail = w.label(txt, "", "body", "muted", "card", wrap=430)
        self.detail.pack(anchor="w", pady=(px(2), 0))
        btns = tk.Frame(hero, bg=p["card"])
        btns.pack(side="right", anchor="n")
        self.check_btn = ttk.Button(btns, text="Check now", style="Accent.TButton", command=self.app.feed.request)
        self.check_btn.pack(fill="x")
        self.update_btn = ttk.Button(btns, text="Update now", command=self.app.update_now)
        self.update_btn.pack(fill="x", pady=(px(6), 0))
        w.label(btns, "addon and app", "small", "muted", "card").pack()
        tiles = tk.Frame(self.body, bg=p["bg"])
        tiles.pack(fill="x", pady=(0, self.gap))
        self.tiles = {}
        for i, (k, label) in enumerate((("scan", "Newest scan"), ("next", "Next scan"), ("items", "Items"),
                                         ("files", "Data files"))):
            tiles.columnconfigure(i, weight=1, uniform="t")
            c = w.card(tiles, pad=14)
            c.outer.grid(row=0, column=i, sticky="nsew", padx=(0 if i == 0 else px(6), 0))
            w.label(c, label, "small", "muted", "card").pack(anchor="w")
            v = w.label(c, "-", "value", bg="card")
            v.pack(anchor="w")
            sub = w.label(c, "", "small", "muted", "card")
            sub.pack(anchor="w")
            self.tiles[k] = (v, sub)
        row = tk.Frame(self.body, bg=p["bg"])
        row.pack(fill="x", pady=(0, self.gap))
        row.columnconfigure(0, weight=1, uniform="r")
        row.columnconfigure(1, weight=1, uniform="r")
        a = w.card(row, "Addon")
        a.outer.grid(row=0, column=0, sticky="nsew", padx=(0, px(6)))
        self.addon_line = w.label(a, "", "body", bg="card", wrap=260)
        self.addon_line.pack(anchor="w")
        self.addon_sub = w.label(a, "", "small", "muted", "card", wrap=260)
        self.addon_sub.pack(anchor="w", pady=(px(2), px(10)))
        self.addon_btn = ttk.Button(a, text="Open", command=lambda: self.mw.open("addon"))
        self.addon_btn.pack(anchor="w")
        h = w.card(row, "Auction house")
        h.outer.grid(row=0, column=1, sticky="nsew", padx=(px(6), 0))
        self.house_line = w.label(h, "", "body", bg="card", wrap=260)
        self.house_line.pack(anchor="w")
        self.house_sub = w.label(h, "", "small", "muted", "card", wrap=260)
        self.house_sub.pack(anchor="w", pady=(px(2), px(10)))
        ttk.Button(h, text="Change", command=lambda: self.mw.open("settings")).pack(anchor="w")
        w.label(self.body, "New prices load in game when you type /reload.", "small", "muted").pack(anchor="w")

    def refresh(self):
        super().refresh()
        f, st, s = self.app.feed, self.app.feed.status, self.s
        k, head, detail = f.headline()
        self.dot.set(self.t.state_color[k])
        self.head.config(text=head)
        self.detail.config(text=detail)
        self.enable(self.check_btn, f.state != "working")
        self.enable(self.update_btn, not self.app.busy)
        now = time.time()
        if st.get("scanned"):
            self.tiles["scan"][0].config(text=core.local_time(st["scanned"]))
            self.tiles["scan"][1].config(text=core.ago(st["scanned"]))
            nxt = st.get("next") or 0
            self.tiles["next"][0].config(text=("~" + core.local_time(nxt)) if nxt > now else "due now")
            self.tiles["next"][1].config(text=f"checked {core.ago(f.last_check)}" if f.last_check else "")
            self.tiles["items"][0].config(text=f"{st.get('items', 0):,}")
            self.tiles["items"][1].config(text=f"{st.get('days', 0)} days of history")
            mb = sum((st.get("files") or {}).values()) / 1e6
            self.tiles["files"][0].config(text=f"{mb:.1f} MB")
            self.tiles["files"][1].config(text=f"written {core.when(st.get('rendered'))}")
        a = self.app.addon_status()
        if a["state"] == "nofolder":
            self.addon_line.config(text="WoW: Forever not found")
            self.addon_sub.config(text="Pick its folder in Settings.")
        elif a["state"] == "missing":
            self.addon_line.config(text="Not installed")
            self.addon_sub.config(text=f"Version {a['best']} is ready to install." if a["best"] else "")
        elif a["state"] == "older":
            self.addon_line.config(text=f"Price History {a['installed']}")
            self.addon_sub.config(text=f"Update to {a['best']} available.")
        else:
            self.addon_line.config(text=f"Price History {a['installed']}")
            self.addon_sub.config(text="Up to date." if a["state"] == "current" else "Newer than the latest release.")
        if a["state"] in ("missing", "older"):
            self.addon_btn.config(text="Install" if a["state"] == "missing" else f"Update to {a['best']}",
                                  style="Accent.TButton", command=self.app.install_addon)
        else:
            self.addon_btn.config(text="Manage", style="TButton", command=lambda: self.mw.open("addon"))
        self.enable(self.addon_btn, not self.app.busy)
        self.house_line.config(text=s.house_label())
        self.house_sub.config(text="Prices come from this house; the other two are shown for comparison.")
        self.refresh_banners(a)

    def refresh_banners(self, a):
        items = []
        if self.app.old_sync:
            items.append(("warn", f"The homeserver sync task \"{core.OLD_TASK}\" is still on and overwrites "
                          "the prices this app writes.", "Turn it off", self.app.turn_off_old_sync))
        app = addon.app_update(self.s)
        if app:
            items.append(("info", f"{APP} {app['version']} is available.", "Install", self.app.install_app_update))
        err = (self.s["latest"] or {}).get("error")
        if err and a["state"] in ("missing", "older", "current"):
            items.append(("warn", f"Update check failed: {err}", "Details", lambda: self.mw.open("addon")))
        key = repr([(k, t) for k, t, _a, _c in items])
        if key == self.banner_key:
            return
        self.banner_key = key
        for c in self.banners.winfo_children():
            c.destroy()
        for kind, text, action, cmd in items:
            self.w.banner(self.banners, kind, text, action, cmd)


class AddonPage(Page):
    title = "Addon"

    def __init__(self, mw, parent):
        super().__init__(mw, parent, scroll=True)

    def build(self):
        p, w, px = self.t.p, self.w, self.t.px
        c = w.card(self.body, pad=20)
        c.outer.pack(fill="x", pady=(0, self.gap))
        top = tk.Frame(c, bg=p["card"])
        top.pack(fill="x")
        self.dot = w.dot(top, size=14)
        self.dot.pack(side="left", padx=(0, px(10)))
        self.name = w.label(top, "", "big", bg="card")
        self.name.pack(side="left")
        self.main_btn = ttk.Button(top, text="", style="Accent.TButton")
        self.main_btn.pack(side="right")
        self.state_line = w.label(c, "", "body", "muted", "card", wrap=560)
        self.state_line.pack(anchor="w", pady=(px(6), px(10)))
        grid = tk.Frame(c, bg=p["card"])
        grid.pack(fill="x")
        grid.columnconfigure(1, weight=1)
        self.info = {}
        for i, (k, label) in enumerate((("folder", "Folder"), ("source", "Installed from"), ("game", "Game"))):
            w.label(grid, label, "small", "muted", "card").grid(row=i, column=0, sticky="nw", pady=px(2),
                                                                  padx=(0, px(16)))
            v = w.label(grid, "", "small", bg="card", wrap=420)
            v.grid(row=i, column=1, sticky="w", pady=px(2))
            self.info[k] = v
        self.open_btn = ttk.Button(grid, text="Open folder", command=lambda: core.open_path(
            self.s["addon_dir"] if os.path.isdir(self.s["addon_dir"]) else os.path.dirname(self.s["addon_dir"])))
        self.open_btn.grid(row=0, column=2, rowspan=2, sticky="ne")

        u = w.card(self.body, "Updates from GitHub")
        u.outer.pack(fill="x", pady=(0, self.gap))
        r = w.row(u)
        self.gh_line = w.label(r, "", "body", bg="card", wrap=420)
        self.gh_line.pack(side="left", anchor="w")
        self.gh_btn = ttk.Button(r, text="Check now", command=self.app.check_updates)
        self.gh_btn.pack(side="right")
        self.upd_btn = ttk.Button(r, text="Update now", style="Accent.TButton",
                                  command=lambda: self.app.update_now(do_app=False))
        self.upd_btn.pack(side="right", padx=(0, px(8)))
        self.gh_sub = w.label(u, "", "small", "muted", "card", wrap=560)
        self.gh_sub.pack(anchor="w", pady=(px(2), 0))
        self.gh_err = w.label(u, "", "small", "err", "card", wrap=560)
        links = w.row(u, pady=(px(6), 0))
        self.notes_link = w.link(links, "What's new", self.open_notes, bg="card", font="small")
        self.notes_link.pack(side="left", padx=(0, px(16)))
        w.link(links, "Update settings", lambda: self.mw.open("settings"), bg="card", font="small").pack(side="left")
        ttk.Separator(u).pack(fill="x", pady=px(10))
        self.v_auto = tk.BooleanVar(value=self.s["auto_check"])
        self.v_inst = tk.BooleanVar(value=self.s["auto_install"])
        ttk.Checkbutton(u, text="Check for updates every few hours", style="Card.Switch.TCheckbutton",
                        variable=self.v_auto, command=self.save_switches).pack(anchor="w", pady=px(2))
        ttk.Checkbutton(u, text="Install addon updates automatically", style="Card.Switch.TCheckbutton",
                        variable=self.v_inst, command=self.save_switches).pack(anchor="w", pady=px(2))

        m = w.card(self.body, "Other versions")
        m.outer.pack(fill="x", pady=(0, self.gap))
        w.label(m, "Put back the copy that came with this app, or a version the app saved before replacing it.",
                "small", "muted", "card", wrap=560).pack(anchor="w", pady=(0, px(8)))
        r = w.row(m)
        self.bundled_btn = ttk.Button(r, text="Install the bundled copy",
                                      command=lambda: self.confirm_install("bundled"))
        self.bundled_btn.pack(side="left", padx=(0, px(8)))
        self.restore_btn = ttk.Button(r, text="Restore a backup...", command=lambda: RestoreDialog(self.app))
        self.restore_btn.pack(side="left")

        d = w.card(self.body, "Remove")
        d.outer.pack(fill="x", pady=(0, self.gap))
        w.label(d, "Removes the PriceHistory folder from AddOns, prices included. The addon files are kept as "
                "a backup you can restore. The app stops writing prices until the addon is back.",
                "small", "muted", "card", wrap=560).pack(anchor="w", pady=(0, px(8)))
        self.remove_btn = ttk.Button(d, text="Uninstall the addon...", command=self.app.uninstall_addon)
        self.remove_btn.pack(anchor="w")

    def save_switches(self):
        self.s["auto_check"], self.s["auto_install"] = self.v_auto.get(), self.v_inst.get()
        self.s.save()
        if self.s["auto_check"]:
            self.app.upd_wake.set()

    def confirm_install(self, how):
        a = self.app.addon_status()
        v = a["bundled"] if how == "bundled" else a["best"]
        if a["installed"] and addon.newer(a["installed"], v) and not messagebox.askyesno(
                APP, f"The installed addon ({a['installed']}) is newer than {v}. Install {v} anyway?",
                parent=self.mw.win):
            return
        self.app.install_addon(how)

    def open_notes(self):
        info = (self.s["latest"] or {}).get("addon") or {}
        webbrowser.open(info.get("page") or f"https://github.com/{self.s['update_repo']}/releases")

    def refresh(self):
        super().refresh()
        a, s, px = self.app.addon_status(), self.s, self.t.px
        busy = bool(self.app.busy)
        st = a["state"]
        self.dot.set({"current": "ok", "newer": "ok", "older": "info", "missing": "warn", "nofolder": "err"}[st])
        self.name.config(text=f"Price History {a['installed']}" if a["installed"] else "Price History")
        src = "GitHub" if a["best_source"] == "github" else "the copy bundled with the app"
        if st == "nofolder":
            self.state_line.config(text="WoW: Forever's folder isn't set. Pick it in Settings.")
            self.main_btn.config(text="Settings", command=lambda: self.mw.open("settings"))
        elif st == "missing":
            self.state_line.config(text=f"Not installed. Version {a['best']} from {src} is ready." if a["best"]
                                   else "Not installed.")
            self.main_btn.config(text=f"Install {a['best'] or ''}".strip(), command=self.app.install_addon)
        elif st == "older":
            self.state_line.config(text=f"Version {a['best']} is available from {src}.")
            self.main_btn.config(text=f"Update to {a['best']}", command=self.app.install_addon)
        elif st == "newer":
            self.state_line.config(text=f"Newer than anything available ({a['best'] or 'nothing'}): a development copy?")
            self.main_btn.config(text="Up to date", command=lambda: None)
        else:
            self.state_line.config(text="Up to date.")
            self.main_btn.config(text="Reinstall", command=lambda: self.confirm_install("best"))
        self.main_btn.config(style="Accent.TButton" if st in ("missing", "older") else "TButton")
        self.enable(self.main_btn, not busy and (st != "newer"))
        self.info["folder"].config(text=s["addon_dir"] or "-")
        self.info["source"].config(text=(s["addon_source"] or "unknown") if a["installed"] else "-")
        self.info["game"].config(text="WoW: Forever is running. After an update, type /reload (or restart the game)."
                                 if core.wow_running(s["addon_dir"]) else "Not running")
        latest = s["latest"] or {}
        info = a["github_info"]
        if info:
            kind = (f"release {info['ref']}" if info["channel"] == "release" else f"commit {info['ref']} on main")
            self.gh_line.config(text=f"Latest: Price History {info['version']} ({kind})")
            self.gh_sub.config(text=f"{info.get('title') or ''}{' · ' if info.get('title') else ''}"
                               f"published {(info.get('date') or '')[:10]} · checked {core.ago(latest.get('checked'))}")
        else:
            self.gh_line.config(text="Not checked yet." if not latest.get("checked") else "Nothing found on GitHub.")
            self.gh_sub.config(text=f"Repository {s['update_repo']}, "
                               f"{'releases' if s['update_channel'] == 'release' else 'newest commit on main'}.")
        if latest.get("error"):
            self.gh_err.config(text=latest["error"])
            self.gh_err.pack(anchor="w", pady=(px(4), 0), after=self.gh_sub)
        else:
            self.gh_err.pack_forget()
        self.enable(self.gh_btn, not busy)
        self.enable(self.upd_btn, not busy and st != "nofolder")
        self.bundled_btn.config(text=f"Install the bundled copy ({a['bundled']})" if a["bundled"] else
                                "No bundled copy")
        self.enable(self.bundled_btn, not busy and bool(a["bundled"]) and st != "nofolder")
        self.enable(self.restore_btn, not busy and bool(addon.backups(self.app.data_dir)) and st != "nofolder")
        self.enable(self.remove_btn, not busy and bool(a["installed"]))


class SettingsPage(Page):
    title = "Settings"
    REFETCH = ("addon_dir", "region", "set", "faction", "keep_days", "extra_skip")

    def __init__(self, mw, parent):
        super().__init__(mw, parent, scroll=True)

    def build(self):
        p, w, px, s = self.t.p, self.w, self.t.px, self.s
        self.vars = {}

        def var(key, value, kind=tk.StringVar):
            v = self.vars[key] = kind(value=value)
            v.trace_add("write", lambda *_: self.update_bar())
            return v

        # auction house
        c = w.card(self.body, "Auction house")
        c.outer.pack(fill="x", pady=(0, self.gap))
        for key, label, choices in (("region", "Region", REGIONS), ("set", "Ruleset", RULESETS),
                                    ("faction", "Main auction house", FACTIONS)):
            r = w.row(c, pady=px(3))
            w.label(r, label, "body", bg="card", width=18).pack(side="left")
            v = var(key, s[key])
            for k, name in choices.items():
                ttk.Radiobutton(r, text=name, value=k, variable=v, style="Card.TRadiobutton").pack(
                    side="left", padx=(0, px(14)))
        w.label(c, "Prices come from the main house; the other two are shown for comparison and cross-house flips.",
                "small", "muted", "card", wrap=580).pack(anchor="w", pady=(px(6), 0))

        # game folder
        c = w.card(self.body, "WoW: Forever")
        c.outer.pack(fill="x", pady=(0, self.gap))
        r = w.row(c)
        self.found = core.find_addon_dirs()
        v = var("addon_dir", s["addon_dir"])
        ttk.Combobox(r, textvariable=v, values=self.found).pack(side="left", fill="x", expand=True)
        ttk.Button(r, text="Browse...", command=self.browse).pack(side="left", padx=(px(8), 0))
        self.dir_note = w.label(c, "", "small", "muted", "card", wrap=580)
        self.dir_note.pack(anchor="w", pady=(px(6), 0))

        # startup
        c = w.card(self.body, "Startup and notifications")
        c.outer.pack(fill="x", pady=(0, self.gap))
        var("autostart", core.autostart_enabled(), tk.BooleanVar)
        for key, text in (("autostart", "Start with Windows (in the tray, when you sign in)"),
                          ("notify_errors", "Notify me when prices can't be updated"),
                          ("notify_updates", "Notify me every time new prices are written"),
                          ("notify_addon", "Notify me when an addon or app update is out")):
            v = self.vars.get(key) or var(key, s[key], tk.BooleanVar)
            ttk.Checkbutton(c, text=text, variable=v, style="Card.Switch.TCheckbutton").pack(anchor="w", pady=px(2))
        r = w.row(c, pady=(px(8), 0))
        w.label(r, "Appearance", "body", bg="card", width=18).pack(side="left")
        v = var("theme", s["theme"])
        for k, name in (("system", "Same as Windows"), ("light", "Light"), ("dark", "Dark")):
            ttk.Radiobutton(r, text=name, value=k, variable=v, style="Card.TRadiobutton").pack(
                side="left", padx=(0, px(14)))

        # updates
        c = w.card(self.body, "Updates")
        c.outer.pack(fill="x", pady=(0, self.gap))
        var("auto_check", s["auto_check"], tk.BooleanVar)
        var("auto_install", s["auto_install"], tk.BooleanVar)
        ttk.Checkbutton(c, text="Check GitHub for addon and app updates every few hours", variable=self.vars["auto_check"],
                        style="Card.Switch.TCheckbutton").pack(anchor="w", pady=px(2))
        ttk.Checkbutton(c, text="Install addon updates automatically", variable=self.vars["auto_install"],
                        style="Card.Switch.TCheckbutton").pack(anchor="w", pady=px(2))
        r = w.row(c, pady=(px(8), px(2)))
        w.label(r, "Addon updates from", "body", bg="card", width=18).pack(side="left")
        v = var("update_channel", s["update_channel"])
        ttk.Radiobutton(r, text="Releases (recommended)", value="release", variable=v,
                        style="Card.TRadiobutton").pack(side="left", padx=(0, px(14)))
        ttk.Radiobutton(r, text="Newest commit on main (testing)", value="main", variable=v,
                        style="Card.TRadiobutton").pack(side="left")
        r = w.row(c, pady=px(4))
        w.label(r, "GitHub repository", "body", bg="card", width=18).pack(side="left")
        ttk.Entry(r, textvariable=var("update_repo", s["update_repo"]), width=34).pack(side="left")
        r = w.row(c, pady=px(4))
        w.label(r, "Access token", "body", bg="card", width=18).pack(side="left")
        self.token_line = w.label(r, "", "body", bg="card")
        self.token_line.pack(side="left", padx=(0, px(12)))
        ttk.Button(r, text="Set...", command=lambda: TokenDialog(self.app, self.refresh)).pack(side="left")
        self.token_rm = ttk.Button(r, text="Remove", command=self.remove_token)
        self.token_rm.pack(side="left", padx=(px(6), 0))
        w.label(c, "Needed only while the repository is private: a fine-grained GitHub token with read-only "
                "access to its Contents. It's stored encrypted for your Windows account.",
                "small", "muted", "card", wrap=580).pack(anchor="w", pady=(px(4), 0))

        # data
        c = w.card(self.body, "Price data")
        c.outer.pack(fill="x", pady=(0, self.gap))
        r = w.row(c)
        w.label(r, "Days of history", "body", bg="card", width=18).pack(side="left")
        ttk.Spinbox(r, from_=14, to=365, increment=1, textvariable=var("keep_days", str(s["keep_days"])),
                    width=6).pack(side="left")
        w.label(r, "  more days make Data.lua bigger and the game's loading slower", "small", "muted",
                "card").pack(side="left")
        w.label(c, "Include in DataExtra.lua", "body", bg="card").pack(anchor="w", pady=(px(10), px(2)))
        grid = tk.Frame(c, bg=p["card"])
        grid.pack(fill="x")
        skip = s.skip_set()
        for i, (k, text) in enumerate(core.EXTRA_SECTIONS.items()):
            ttk.Checkbutton(grid, text=text, variable=var("x_" + k, k not in skip, tk.BooleanVar),
                            style="Card.TCheckbutton").grid(row=i // 2, column=i % 2, sticky="w", pady=1,
                                                            padx=(0, px(16)))
        r = w.row(c, pady=(px(8), 0))
        w.label(r, "Also leave out", "body", bg="card", width=18).pack(side="left")
        other = ", ".join(sorted(t for t in skip if t not in core.EXTRA_SECTIONS))
        ttk.Entry(r, textvariable=var("x_other", other), width=24).pack(side="left")
        w.label(c, "One house of a section, such as hd:110 or snap:116 (comma separated).", "small", "muted",
                "card", wrap=580).pack(anchor="w", pady=(px(4), 0))

        # save bar, outside the scrolling area
        bar = tk.Frame(self.frame, bg=p["nav"], highlightthickness=1, highlightbackground=p["border"])
        bar.pack(side="bottom", fill="x", before=self.frame.winfo_children()[1])
        inner = tk.Frame(bar, bg=p["nav"])
        inner.pack(fill="x", padx=px(28), pady=px(10))
        self.save_btn = ttk.Button(inner, text="Save", style="Accent.TButton", command=self.save)
        self.save_btn.pack(side="right")
        self.revert_btn = ttk.Button(inner, text="Undo changes", command=self.revert)
        self.revert_btn.pack(side="right", padx=(0, px(8)))
        self.bar_note = w.label(inner, "", "small", "muted", "nav", wrap=420)
        self.bar_note.pack(side="left")
        self.update_bar()

    def form(self):
        """The settings the form describes (keys as in Settings), or raises ValueError."""
        v = {k: x.get() for k, x in self.vars.items()}
        try:
            days = max(14, min(365, int(str(v["keep_days"]).strip())))
        except ValueError:
            raise ValueError("Days of history must be a number from 14 to 365.") from None
        skip = [k for k in core.EXTRA_SECTIONS if not v["x_" + k]]
        skip += [t.strip() for t in v["x_other"].replace(";", ",").split(",") if t.strip() and t.strip() not in skip]
        return {"region": v["region"], "set": v["set"], "faction": v["faction"],
                "addon_dir": core.normalize_addon_dir(v["addon_dir"]), "keep_days": days,
                "extra_skip": ",".join(skip), "notify_errors": v["notify_errors"],
                "notify_updates": v["notify_updates"], "notify_addon": v["notify_addon"], "theme": v["theme"],
                "auto_check": v["auto_check"], "auto_install": v["auto_install"],
                "update_channel": v["update_channel"], "update_repo": v["update_repo"].strip() or core.GITHUB_REPO,
                "autostart": v["autostart"]}

    def current(self):
        cur = {k: self.s[k] for k in self.s if k in DEFAULTS_FORM}
        cur["autostart"] = core.autostart_enabled()
        return cur

    def changes(self):
        try:
            new = self.form()
        except ValueError:
            return {"keep_days": None}
        cur = self.current()
        same = lambda k, x: (set(filter(None, cur[k].split(","))) == set(filter(None, x.split(",")))  # noqa: E731
                             if k == "extra_skip" else cur.get(k) == x)
        return {k: x for k, x in new.items() if not same(k, x)}

    def dirty(self):
        return bool(self.changes())

    def update_bar(self):
        if not hasattr(self, "save_btn"):
            return
        ch = self.changes()
        self.enable(self.save_btn, bool(ch))
        self.enable(self.revert_btn, bool(ch))
        if not ch:
            self.bar_note.config(text="All changes saved.")
        elif any(k in ch for k in self.REFETCH) and self.s.chosen():
            self.bar_note.config(text="Saving downloads all prices again (about 5 MB).")
        else:
            self.bar_note.config(text="Unsaved changes.")
        d = core.normalize_addon_dir(self.vars["addon_dir"].get())
        problem = core.check_addon_dir(d)
        if problem:
            self.dir_note.config(text=problem, fg=self.t.p["err"])
        else:
            v = addon.toc_version(d) if addon.installed(d) else None
            self.dir_note.config(text=f"Addon folder: {d}\n" + (f"Price History {v} is installed there." if v else
                                                               "The addon isn't installed there yet."),
                                 fg=self.t.p["muted"])

    def browse(self):
        cur = core.normalize_addon_dir(self.vars["addon_dir"].get())
        d = filedialog.askdirectory(parent=self.mw.win, initialdir=core.game_dir(cur) or None,
                                    title="The World of Warcraft folder, or its _forever_ folder")
        if d:
            self.vars["addon_dir"].set(core.normalize_addon_dir(d))

    def revert(self):
        for k, x in self.current().items():
            if k in self.vars:
                self.vars[k].set(str(x) if k == "keep_days" else x)
        skip = self.s.skip_set()
        for k in core.EXTRA_SECTIONS:
            self.vars["x_" + k].set(k not in skip)
        self.vars["x_other"].set(", ".join(sorted(t for t in skip if t not in core.EXTRA_SECTIONS)))

    def save(self):
        s = self.s
        try:
            new = self.form()
        except ValueError as e:
            messagebox.showerror(APP, str(e), parent=self.mw.win)
            return
        if not (new["region"] and new["set"] and new["faction"]):
            messagebox.showerror(APP, "Pick a region, a ruleset and a main auction house.", parent=self.mw.win)
            return
        problem = core.check_addon_dir(new["addon_dir"])
        if problem:
            messagebox.showerror(APP, problem, parent=self.mw.win)
            return
        ch = self.changes()
        refetch = s.chosen() and any(k in ch for k in self.REFETCH)
        if "autostart" in ch:
            try:
                core.set_autostart(new["autostart"])
            except OSError as e:
                messagebox.showerror(APP, f"Couldn't change Start with Windows: {e}", parent=self.mw.win)
        new.pop("autostart")
        if new["addon_dir"] != s["addon_dir"]:
            new["backed_up"] = False
            new["addon_source"] = ""
        s.update(new)
        s.save()
        log.info("settings saved: " + ", ".join(f"{k}={s[k]}" for k in
                                                ("region", "set", "faction", "keep_days", "extra_skip", "addon_dir",
                                                 "update_channel", "update_repo")))
        self.app.feed.request(full=refetch)
        if "update_channel" in ch or "update_repo" in ch:
            self.app.check_updates(quiet=True)
        if "theme" in ch:
            self.app.ui_queue.put(self.app.retheme)
            return
        self.update_bar()
        self.app.refresh()

    def remove_token(self):
        if messagebox.askyesno(APP, "Remove the saved GitHub access token?", parent=self.mw.win):
            self.s["gh_token"] = ""
            self.s.save()
            self.refresh()

    def refresh(self):
        super().refresh()
        has = bool(self.s["gh_token"])
        self.token_line.config(text="Saved" if has else "None")
        self.enable(self.token_rm, has)

    def shown(self):
        self.update_bar()


DEFAULTS_FORM = ("region", "set", "faction", "addon_dir", "keep_days", "extra_skip", "notify_errors",
                 "notify_updates", "notify_addon", "theme", "auto_check", "auto_install", "update_channel",
                 "update_repo")


class ActivityPage(Page):
    title = "Activity"

    def build(self):
        p, px = self.t.p, self.t.px
        r = tk.Frame(self.body, bg=p["bg"])
        r.pack(fill="x", pady=(0, px(8)))
        self.w.label(r, "What the app has been doing, newest at the bottom.", "body", "muted").pack(side="left")
        ttk.Button(r, text="Open data folder", command=lambda: core.open_path(self.app.data_dir)).pack(side="right")
        ttk.Button(r, text="Open log file", command=lambda: core.open_path(self.log_path())).pack(
            side="right", padx=(0, px(8)))
        ttk.Button(r, text="Copy", command=self.copy).pack(side="right", padx=(0, px(8)))
        box = tk.Frame(self.body, bg=p["card"], highlightthickness=1, highlightbackground=p["border"])
        box.pack(fill="both", expand=True, pady=(0, px(20)))
        self.text = tk.Text(box, wrap="word", font=self.t.f["mono"], bg=p["card"], fg=p["fg"], relief="flat",
                            padx=px(12), pady=px(10), insertbackground=p["fg"], highlightthickness=0)
        sb = ttk.Scrollbar(box, orient="vertical", command=self.text.yview)
        self.text.configure(yscrollcommand=sb.set)
        sb.pack(side="right", fill="y")
        self.text.pack(side="left", fill="both", expand=True)
        self.text.tag_configure("err", foreground=p["err"])
        self.text.tag_configure("time", foreground=p["muted"])
        self.size = -1
        self.timer = None

    def log_path(self):
        return os.path.join(self.app.data_dir, "feed.log")

    def load(self):
        try:
            size = os.path.getsize(self.log_path())
        except OSError:
            size = 0
        if size == self.size:
            return
        self.size = size
        try:
            with open(self.log_path(), encoding="utf-8", errors="replace") as f:
                f.seek(max(0, size - 200_000))
                lines = f.read().splitlines()[-600:]
        except OSError:
            lines = ["(no log yet)"]
        at_end = self.text.yview()[1] > 0.98
        self.text.configure(state="normal")
        self.text.delete("1.0", "end")
        for line in lines:
            ts, rest = (line[:19], line[19:]) if line[:4].isdigit() else ("", line)
            tag = "err" if any(x in rest.lower() for x in ("failed", "error", "traceback", "warning")) else ""
            self.text.insert("end", ts, "time")
            self.text.insert("end", rest + "\n", tag)
        self.text.configure(state="disabled")
        if at_end or self.size >= 0:
            self.text.see("end")

    def copy(self):
        self.mw.win.clipboard_clear()
        self.mw.win.clipboard_append(self.text.get("1.0", "end"))

    def shown(self):
        self.size = -1
        self._poll()

    def _poll(self):
        if self.mw.page == "activity" and self.frame.winfo_exists():
            self.load()
            self.timer = self.frame.after(2000, self._poll)

    def hidden(self):
        if self.timer:
            self.frame.after_cancel(self.timer)
            self.timer = None


class AboutPage(Page):
    title = "About"

    def __init__(self, mw, parent):
        super().__init__(mw, parent, scroll=True)

    def build(self):
        p, w, px = self.t.p, self.w, self.t.px
        c = w.card(self.body, pad=20)
        c.outer.pack(fill="x", pady=(0, self.gap))
        tk.Label(c, image=self.app.big_icon, bg=p["card"]).pack(side="left", anchor="n", padx=(0, px(16)))
        txt = tk.Frame(c, bg=p["card"])
        txt.pack(side="left", fill="x", expand=True)
        w.label(txt, f"{APP} {APP_VERSION}", "big", bg="card").pack(anchor="w")
        w.label(txt, "Keeps the Price History addon's WoW: Forever prices current, and installs and updates the "
                "addon.", "body", "muted", "card", wrap=440).pack(anchor="w", pady=(px(2), px(8)))
        self.app_line = w.label(txt, "", "body", bg="card", wrap=440)
        self.app_line.pack(anchor="w")
        r = w.row(txt, pady=(px(8), 0))
        self.app_btn = ttk.Button(r, text="Install update", style="Accent.TButton", command=self.app.install_app_update)
        self.now_btn = ttk.Button(r, text="Update now", command=lambda: self.app.update_now(do_addon=False))
        self.now_btn.pack(side="left", padx=(0, px(8)))
        self.check_btn = ttk.Button(r, text="Check for updates", command=self.app.check_updates)
        self.check_btn.pack(side="left")
        lk = w.row(txt, pady=(px(10), 0))
        w.link(lk, "Data by Umbral Market", lambda: webbrowser.open(core.UMBRAL_HOME), bg="card",
               font="small").pack(side="left", padx=(0, px(16)))
        w.link(lk, "Price History on GitHub", lambda: webbrowser.open(f"https://github.com/{self.s['update_repo']}"),
               bg="card", font="small").pack(side="left")

        t = w.card(self.body, "Tools")
        t.outer.pack(fill="x", pady=(0, self.gap))
        for text, note, cmd in (
                ("Run setup again", "The first-start wizard: game folder, auction house, addon and options.",
                 self.rerun_setup),
                ("Download all prices again", "Fetches everything from Umbral Market again (about 5 MB) and "
                 "rewrites both data files.", lambda: self.app.feed.request(full=True)),
                ("Import from an older copy...", "Takes the settings and price database of an older copy "
                 "(PriceHistory Feed 1.0, or the homeserver's prices.db next to a settings.json).", self.import_old)):
            r = w.row(t, pady=px(4))
            ttk.Button(r, text=text, command=cmd, width=26).pack(side="left", anchor="n")
            w.label(r, note, "small", "muted", "card", wrap=360).pack(side="left", padx=(px(12), 0))
        self.sync_row = w.row(t, pady=px(4))
        ttk.Button(self.sync_row, text="Turn off homeserver sync", command=self.app.turn_off_old_sync,
                   width=26).pack(side="left", anchor="n")
        w.label(self.sync_row, f"The scheduled task \"{core.OLD_TASK}\" still copies the homeserver's files over "
                "this app's.", "small", "muted", "card", wrap=360).pack(side="left", padx=(px(12), 0))

        f = w.card(self.body, "Folders")
        f.outer.pack(fill="x", pady=(0, self.gap))
        for label, path in (("Settings and prices", lambda: self.app.data_dir),
                            ("Addon", lambda: self.s["addon_dir"]), ("Program", core.exe_dir)):
            r = w.row(f, pady=px(3))
            w.label(r, label, "small", "muted", "card", width=20).pack(side="left")
            w.label(r, path(), "small", bg="card", wrap=330).pack(side="left", fill="x", expand=True)
            ttk.Button(r, text="Open", command=lambda pth=path: core.open_path(pth())).pack(side="right")

        u = w.card(self.body, "Uninstall")
        u.outer.pack(fill="x", pady=(0, self.gap))
        w.label(u, "Removes the app from Windows. You choose whether the addon and your settings and price "
                "database go too.", "small", "muted", "card", wrap=560).pack(anchor="w", pady=(0, px(8)))
        ttk.Button(u, text=f"Uninstall {APP}...", command=self.app.uninstall_app).pack(anchor="w")

    def rerun_setup(self):
        self.app.show_wizard()

    def import_old(self):
        d = filedialog.askdirectory(parent=self.mw.win, title="The older copy's folder (with settings.json)")
        if not d:
            return
        if not os.path.isfile(os.path.join(d, "settings.json")):
            messagebox.showerror(APP, "There's no settings.json in that folder.", parent=self.mw.win)
            return
        if not messagebox.askyesno(APP, "Replace this copy's settings and price database with the ones in\n"
                                   f"{d}?\n\nThe app restarts its checks afterwards.", parent=self.mw.win):
            return

        def fn():
            core.import_data(d, self.app.data_dir)
            fresh = core.Settings(self.s.path)
            self.s.clear()
            self.s.update(fresh)
            self.s["setup_done"] = True
            self.s.save()
            self.app.feed.status = self.app.feed._read_status()

        def done(_r, err):
            if err:
                messagebox.showerror(APP, f"Import failed: {err}", parent=self.mw.win)
            else:
                self.app.feed.request()
                messagebox.showinfo(APP, "Imported.", parent=self.mw.win)
        self.app.run_task("Importing", fn, done, lock_feed=True)

    def refresh(self):
        super().refresh()
        app = addon.app_update(self.s)
        latest = self.s["latest"] or {}
        if app:
            self.app_line.config(text=f"Version {app['version']} is available on GitHub.", fg=self.t.p["accent"])
            if not self.app_btn.winfo_ismapped():
                self.app_btn.pack(side="left", padx=(0, self.t.px(8)), before=self.now_btn)
        else:
            self.app_line.config(text=("Up to date" if latest.get("app") else "Not checked yet" if not latest.get(
                "checked") else "No app release found") + f" · checked {core.ago(latest.get('checked'))}",
                fg=self.t.p["fg"])
            self.app_btn.pack_forget()
        busy = bool(self.app.busy)
        self.enable(self.app_btn, not busy)
        self.enable(self.now_btn, not busy and core.frozen())
        self.enable(self.check_btn, not busy)
        if self.app.old_sync:
            if not self.sync_row.winfo_ismapped():
                self.sync_row.pack(fill="x", pady=self.t.px(4))
        else:
            self.sync_row.pack_forget()


# --- dialogs -----------------------------------------------------------------------------
class Dialog:
    def __init__(self, app, title, width=520):
        self.app, self.t, self.w = app, app.theme, app.w
        self.win = tk.Toplevel(app.top())
        self.win.title(title)
        self.win.resizable(False, False)
        self.win.transient(app.top())
        self.t.window(self.win)
        self.body = tk.Frame(self.win, bg=self.t.p["bg"])
        self.body.pack(fill="both", expand=True, padx=self.t.px(22), pady=(self.t.px(18), self.t.px(6)))
        self.width = width
        self.buttons = tk.Frame(self.win, bg=self.t.p["nav"])
        self.buttons.pack(fill="x", side="bottom")
        self.win.bind("<Escape>", lambda e: self.close())
        self.win.protocol("WM_DELETE_WINDOW", self.close)

    def button(self, text, cmd, accent=False):
        b = ttk.Button(self.buttons, text=text, command=cmd, style="Accent.TButton" if accent else "TButton")
        b.pack(side="right", padx=(0, self.t.px(10)), pady=self.t.px(12))
        return b

    def ready(self):
        self.win.update_idletasks()
        par = self.app.top()
        x = par.winfo_rootx() + (par.winfo_width() - self.win.winfo_width()) // 2 if par.winfo_ismapped() else 200
        y = par.winfo_rooty() + (par.winfo_height() - self.win.winfo_height()) // 3 if par.winfo_ismapped() else 200
        self.win.geometry(f"+{max(0, x)}+{max(0, y)}")
        self.win.grab_set()
        self.win.focus_force()

    def close(self):
        self.win.grab_release()
        self.win.destroy()


class UninstallAddonDialog(Dialog):
    def __init__(self, app):
        super().__init__(app, "Uninstall the addon")
        s, w, px = app.settings, self.w, self.t.px
        w.label(self.body, "Uninstall Price History?", "h2").pack(anchor="w")
        w.label(self.body, f"This removes\n{s['addon_dir']}\nprices included. The addon files are saved as a backup "
                "you can restore on the Addon page.", "body", "muted", wrap=440).pack(anchor="w", pady=(px(6), px(10)))
        sv = addon.saved_variables(s["addon_dir"])
        self.v_saved = tk.BooleanVar(value=False)
        cb = ttk.Checkbutton(self.body, text=f"Also remove its saved settings ({len(sv)} file(s): watchlist, "
                             "window position and options)", variable=self.v_saved)
        cb.pack(anchor="w")
        if not sv:
            cb.state(["disabled"])
        if core.wow_running(s["addon_dir"]):
            w.label(self.body, "WoW: Forever is running. Quit it first, or the game writes the saved settings "
                    "back when it closes.", "small", "warn", wrap=440).pack(anchor="w", pady=(px(8), 0))
        self.button("Cancel", self.close)
        self.button("Uninstall", self.go, accent=True)
        self.ready()

    def go(self):
        saved = self.v_saved.get()
        self.close()
        app = self.app

        def fn():
            bak = addon.uninstall(app.settings["addon_dir"], app.data_dir, saved=saved)
            app.settings["addon_source"] = ""
            app.settings.save()
            return bak

        def done(_bak, err):
            if err:
                messagebox.showerror(APP, f"The addon couldn't be removed.\n\n{err}", parent=app.top())
            else:
                app.feed.request()
                messagebox.showinfo(APP, "Price History is uninstalled. Install it again from the Addon page "
                                    "whenever you like.", parent=app.top())
        app.run_task("Uninstalling the addon", fn, done, lock_feed=True)


class RestoreDialog(Dialog):
    def __init__(self, app):
        super().__init__(app, "Restore a backup")
        w, px = self.w, self.t.px
        w.label(self.body, "Restore an earlier version", "h2").pack(anchor="w")
        w.label(self.body, "The app saves the addon before every install, update and uninstall. Restoring keeps "
                "your prices and saved settings.", "body", "muted", wrap=440).pack(anchor="w", pady=(px(6), px(10)))
        self.items = addon.backups(app.data_dir)
        self.list = tk.Listbox(self.body, height=min(8, max(3, len(self.items))), font=self.t.f["body"],
                               bg=self.t.p["card"], fg=self.t.p["fg"], relief="flat", highlightthickness=1,
                               highlightbackground=self.t.p["border"], selectbackground=self.t.p["accent"],
                               activestyle="none", width=56)
        for path, v, ts in self.items:
            why = "uninstalled" if path.endswith("uninstalled") else "replaced"
            self.list.insert("end", f"  Price History {v}   ·   {core.when(ts)}   ·   {why}")
        self.list.pack(fill="x")
        if self.items:
            self.list.selection_set(0)
        self.button("Close", self.close)
        self.button("Restore", self.go, accent=True)
        self.button("Open folder", lambda: core.open_path(self.sel()[0]) if self.sel() else None)
        self.ready()

    def sel(self):
        i = self.list.curselection()
        return self.items[i[0]] if i else None

    def go(self):
        b = self.sel()
        if not b:
            return
        self.close()
        self.app.install_addon("restore", backup_dir=b[0])


class TokenDialog(Dialog):
    def __init__(self, app, after):
        super().__init__(app, "GitHub access token")
        w, px = self.w, self.t.px
        self.after = after
        w.label(self.body, "GitHub access token", "h2").pack(anchor="w")
        w.label(self.body, f"Only needed while {app.settings['update_repo']} is private. Create a fine-grained "
                "token for that repository with read-only access to Contents, and paste it here.",
                "body", "muted", wrap=440).pack(anchor="w", pady=(px(6), px(4)))
        w.link(self.body, "Create a token on GitHub",
               lambda: webbrowser.open("https://github.com/settings/personal-access-tokens/new"),
               font="small").pack(anchor="w", pady=(0, px(10)))
        self.v = tk.StringVar()
        e = ttk.Entry(self.body, textvariable=self.v, show="•", width=52)
        e.pack(fill="x")
        e.focus_set()
        self.note = w.label(self.body, "", "small", "muted", wrap=440)
        self.note.pack(anchor="w", pady=(px(6), 0))
        self.button("Cancel", self.close)
        self.ok = self.button("Save and test", self.go, accent=True)
        self.win.bind("<Return>", lambda e: self.go())
        self.ready()

    def go(self):
        tok = self.v.get().strip()
        if not tok:
            return
        s = self.app.settings
        old = s["gh_token"]
        s["gh_token"] = addon.protect(tok)
        self.ok.state(["disabled"])
        self.note.config(text="Asking GitHub...")

        def done(_r, err):
            if not self.win.winfo_exists():
                return
            if err:
                s["gh_token"] = old
                s.save()
                self.ok.state(["!disabled"])
                self.note.config(text=err, fg=self.t.p["err"])
            else:
                self.close()
                self.after()
        if not self.app.run_task("Checking GitHub for updates", lambda: addon.check_updates(s), done):
            s["gh_token"] = old
            self.ok.state(["!disabled"])


# --- the setup wizard ---------------------------------------------------------------------
class Wizard:
    STEPS = ("Welcome", "Game", "Auction house", "Addon", "Options", "Finish")

    def __init__(self, app):
        self.app, self.t, self.w = app, app.theme, app.w
        self.s = app.settings
        p, px = self.t.p, self.t.px
        self.win = tk.Toplevel(app.root)
        self.win.title(f"{APP} setup")
        self.win.geometry(f"{px(720)}x{px(560)}")
        self.win.resizable(False, False)
        self.win.protocol("WM_DELETE_WINDOW", self.cancel)
        self.t.window(self.win)
        side = tk.Frame(self.win, bg=p["nav"], width=px(190))
        side.pack(side="left", fill="y")
        side.pack_propagate(False)
        tk.Label(side, image=app.big_icon, bg=p["nav"]).pack(anchor="w", padx=px(20), pady=(px(22), px(6)))
        self.w.label(side, "Set up\nPriceHistory Feed", "h3", bg="nav").pack(anchor="w", padx=px(20),
                                                                            pady=(0, px(18)))
        self.step_labels = []
        for i, name in enumerate(self.STEPS):
            lab = self.w.label(side, f"  {name}", "body", "muted", "nav")
            lab.pack(anchor="w", padx=px(14), pady=px(4))
            self.step_labels.append(lab)
        tk.Frame(self.win, bg=p["border"], width=1).pack(side="left", fill="y")
        right = tk.Frame(self.win, bg=p["bg"])
        right.pack(side="left", fill="both", expand=True)
        foot = tk.Frame(right, bg=p["nav"], highlightthickness=1, highlightbackground=p["border"])
        foot.pack(side="bottom", fill="x")
        self.next_btn = ttk.Button(foot, text="Next", style="Accent.TButton", command=self.next, width=12)
        self.next_btn.pack(side="right", padx=(px(6), px(16)), pady=px(12))
        self.back_btn = ttk.Button(foot, text="Back", command=self.back, width=10)
        self.back_btn.pack(side="right", pady=px(12))
        self.cancel_btn = ttk.Button(foot, text="Cancel", command=self.cancel, width=10)
        self.cancel_btn.pack(side="left", padx=px(16), pady=px(12))
        self.page = tk.Frame(right, bg=p["bg"])
        self.page.pack(fill="both", expand=True, padx=px(30), pady=(px(26), px(10)))
        # answers
        self.found = core.find_addon_dirs()
        cur = self.s["addon_dir"] or (self.found[0] if self.found else "")
        self.v_dir = tk.StringVar(value=cur)
        self.v_region = tk.StringVar(value=self.s["region"])
        self.v_set = tk.StringVar(value=self.s["set"])
        self.v_fac = tk.StringVar(value=self.s["faction"])
        self.v_addon = tk.StringVar(value="")
        self.v_auto = tk.BooleanVar(value=core.autostart_enabled() or not self.s["setup_done"])
        self.v_check = tk.BooleanVar(value=self.s["auto_check"])
        self.v_inst = tk.BooleanVar(value=self.s["auto_install"])
        self.v_nerr = tk.BooleanVar(value=self.s["notify_errors"])
        self.v_sync = tk.BooleanVar(value=True)
        self.gh = None            # None: not asked yet, "busy", or the result dict / error string
        self.finished = False
        self.running = False
        self.i = 0
        self.show(0)
        self.win.lift()
        self.win.focus_force()

    # navigation
    def show(self, i):
        self.i = i
        for c in self.page.winfo_children():
            c.destroy()
        p = self.t.p
        for j, lab in enumerate(self.step_labels):
            mark = "✔ " if j < i else ("▸ " if j == i else "   ")
            lab.config(text=f"{mark}{self.STEPS[j]}", fg=p["fg"] if j <= i else p["muted"],
                       font=self.t.f["h3"] if j == i else self.t.f["body"])
        getattr(self, ["p_welcome", "p_game", "p_house", "p_addon", "p_options", "p_finish"][i])()
        self.back_btn.state(["disabled"] if i == 0 or (i == 5) else ["!disabled"])
        self.next_btn.config(text="Set up" if i == 4 else "Finish" if i == 5 else "Next")

    def next(self):
        check = getattr(self, f"v{self.i}", None)
        if check:
            problem = check()
            if problem:
                messagebox.showerror(APP, problem, parent=self.win)
                return
        if self.i == 5:
            return self.done()
        self.show(self.i + 1)

    def back(self):
        if self.i > 0 and not self.running:
            self.show(self.i - 1)

    def cancel(self):
        if self.running:
            return
        if not self.s["setup_done"] and not self.finished:
            if not messagebox.askyesno(APP, "Stop setting up?\n\nThe app keeps running in the tray, but it can't "
                                       "update prices until it's set up. Open it from the tray to continue.",
                                       parent=self.win):
                return
        self.win.destroy()
        self.app.wizard = None

    def done(self):
        self.win.destroy()
        self.app.wizard = None
        self.app.show("home")

    # helpers
    def heading(self, title, text):
        self.w.label(self.page, title, "h1").pack(anchor="w")
        self.w.label(self.page, text, "body", "muted", wrap=440).pack(anchor="w", pady=(self.t.px(4), self.t.px(16)))

    def choice(self, parent, text, value, var, note=None, bg="bg"):
        f = tk.Frame(parent, bg=self.t.p[bg])
        f.pack(fill="x", pady=self.t.px(3))
        ttk.Radiobutton(f, text=text, value=value, variable=var,
                        style="TRadiobutton" if bg == "bg" else "Card.TRadiobutton").pack(anchor="w")
        if note:
            self.w.label(f, note, "small", "muted", bg, wrap=420).pack(anchor="w", padx=(self.t.px(28), 0))
        return f

    # pages
    def p_welcome(self):
        self.heading("Welcome", "PriceHistory Feed keeps the Price History addon's auction prices current, "
                     "straight from Umbral Market, while your PC is on.")
        for t in ("Finds WoW: Forever on this PC",
                  "Installs the Price History addon, and keeps it updated from GitHub",
                  "Checks for a new price scan every few minutes and writes it into the addon",
                  "Sits quietly in the tray; type /reload in game to load new prices"):
            r = tk.Frame(self.page, bg=self.t.p["bg"])
            r.pack(fill="x", pady=self.t.px(3))
            self.w.label(r, "✔", "body", "ok").pack(side="left", padx=(0, self.t.px(10)))
            self.w.label(r, t, "body", wrap=420).pack(side="left")
        self.w.label(self.page, "Setup takes about a minute and downloads about 5 MB.", "body", "muted").pack(
            anchor="w", pady=(self.t.px(18), 0))
        self.w.link(self.page, "Data by Umbral Market", lambda: webbrowser.open(core.UMBRAL_HOME),
                    font="small").pack(anchor="w", side="bottom")

    def p_game(self):
        self.heading("Where is WoW: Forever?",
                     "The app puts the addon and its prices in the game's Interface\\AddOns folder.")
        opts = list(self.found)
        cur = core.normalize_addon_dir(self.v_dir.get())
        if cur and all(os.path.normcase(cur) != os.path.normcase(o) for o in opts):
            opts.append(cur)
        if not opts:
            self.w.label(self.page, "WoW: Forever wasn't found automatically. Pick the World of Warcraft folder "
                         "(the one with _forever_ inside).", "body", "warn", wrap=440).pack(anchor="w")
        for d in opts:
            v = addon.toc_version(d) if addon.installed(d) else None
            self.choice(self.page, core.game_dir(d), d, self.v_dir,
                        f"Price History {v} is installed here" if v else "The addon isn't installed here yet")
        ttk.Button(self.page, text="Browse...", command=self.browse).pack(anchor="w", pady=(self.t.px(12), 0))

    def browse(self):
        d = filedialog.askdirectory(parent=self.win, title="The World of Warcraft folder, or its _forever_ folder")
        if d:
            self.v_dir.set(core.normalize_addon_dir(d))
            self.show(1)

    def v1(self):
        return core.check_addon_dir(core.normalize_addon_dir(self.v_dir.get()))

    def p_house(self):
        self.heading("Which auction house?", "Pick where you trade. Prices come from your main house; the other "
                     "two are shown alongside for comparison.")
        grid = tk.Frame(self.page, bg=self.t.p["bg"])
        grid.pack(fill="x")
        for col, (title, var, choices) in enumerate((("Region", self.v_region, REGIONS),
                                                     ("Ruleset", self.v_set, RULESETS),
                                                     ("Main house", self.v_fac, {k: FACTIONS[k] for k in FACTIONS}))):
            f = tk.Frame(grid, bg=self.t.p["bg"])
            f.grid(row=0, column=col, sticky="nw", padx=(0, self.t.px(34)))
            self.w.label(f, title, "h3").pack(anchor="w", pady=(0, self.t.px(6)))
            for k, name in choices.items():
                ttk.Radiobutton(f, text=name, value=k, variable=var).pack(anchor="w", pady=self.t.px(3))
        self.w.label(self.page, "You can change this any time in Settings; the app then downloads the new "
                     "house's prices.", "small", "muted", wrap=440).pack(anchor="w", pady=(self.t.px(20), 0))

    def v2(self):
        if not (self.v_region.get() and self.v_set.get() and self.v_fac.get()):
            return "Pick a region, a ruleset and a main auction house."

    def p_addon(self):
        d = core.normalize_addon_dir(self.v_dir.get())
        inst = addon.toc_version(d) if addon.installed(d) else None
        bundled = addon.toc_version(core.bundled_addon_dir())
        self.heading("The Price History addon",
                     f"Installed: version {inst}." if inst else "It isn't installed in that folder yet.")
        self.addon_box = tk.Frame(self.page, bg=self.t.p["bg"])
        self.addon_box.pack(fill="x")
        if self.gh is None:
            self.gh = "busy"

            def ask():
                try:
                    r = addon.check_updates(self.s)["addon"]
                except addon.UpdateError as e:
                    r = str(e)
                self.app.ui_queue.put(lambda: self._gh_answer(r))
            threading.Thread(target=ask, daemon=True).start()
        self._fill_addon(inst, bundled)

    def _gh_answer(self, r):
        self.gh = r
        if self.win.winfo_exists() and self.i == 3:
            self.show(3)

    def _fill_addon(self, inst, bundled):
        box, px = self.addon_box, self.t.px
        gh = self.gh if isinstance(self.gh, dict) and self.gh.get("version") else None
        opts = []
        if gh:
            kind = (f"The latest release ({gh['ref']})." if gh["channel"] == "release" else
                    f"The newest commit on main ({gh['ref']}), for testing.")
            opts.append(("github", f"Install Price History {gh['version']} from GitHub", kind))
        if bundled:
            opts.append(("bundled", f"Install Price History {bundled} that came with the app",
                         "Works offline." + (" Older than GitHub's." if gh and addon.newer(gh["version"], bundled)
                                             else "")))
        if inst:
            opts.append(("keep", f"Keep the installed version ({inst})", None))
        if not inst:
            opts.append(("skip", "Don't install it now", "The app can't write prices until the addon is installed."))
        best = None
        for k, v in (("github", gh and gh["version"]), ("bundled", bundled)):
            if v and (best is None or addon.newer(v, best[1])):
                best = (k, v)
        if inst and (not best or not addon.newer(best[1], inst)):
            default = "keep"
        else:
            default = best[0] if best else "skip"
        if self.v_addon.get() not in [o[0] for o in opts]:
            self.v_addon.set(default)
        for k, text, note in opts:
            self.choice(box, text + ("   (recommended)" if k == default else ""), k, self.v_addon, note)
        if self.gh == "busy":
            self.w.label(box, "Checking GitHub for the newest version...", "small", "muted").pack(
                anchor="w", pady=(px(10), 0))
        elif isinstance(self.gh, str):
            self.w.label(box, f"GitHub: {self.gh}", "small", "warn", wrap=440).pack(anchor="w", pady=(px(10), 0))
        self.w.label(box, "Your prices and the addon's saved settings stay as they are; replaced files are kept "
                     "as a backup.", "small", "muted", wrap=440).pack(anchor="w", pady=(px(14), 0))

    def p_options(self):
        self.heading("A few options", "All of these can be changed later in Settings.")
        self.old_sync = core.old_sync_enabled()
        for var, text, note in (
                (self.v_auto, "Start with Windows", "Starts in the tray when you sign in, so prices stay current."),
                (self.v_check, "Check GitHub for updates", "Every few hours; you're told when there's a new version."),
                (self.v_inst, "Install addon updates automatically", "Otherwise you choose when to update."),
                (self.v_nerr, "Notify me when prices can't be updated", None)):
            f = tk.Frame(self.page, bg=self.t.p["bg"])
            f.pack(fill="x", pady=self.t.px(4))
            ttk.Checkbutton(f, text=text, variable=var, style="Switch.TCheckbutton").pack(anchor="w")
            if note:
                self.w.label(f, note, "small", "muted", wrap=420).pack(anchor="w", padx=(self.t.px(46), 0))
        if self.old_sync:
            f = tk.Frame(self.page, bg=self.t.p["bg"])
            f.pack(fill="x", pady=self.t.px(4))
            ttk.Checkbutton(f, text="Turn off the homeserver sync task", variable=self.v_sync,
                            style="Switch.TCheckbutton").pack(anchor="w")
            self.w.label(f, f"\"{core.OLD_TASK}\" would overwrite this app's prices every 2 minutes.", "small",
                         "warn", wrap=420).pack(anchor="w", padx=(self.t.px(46), 0))

    def p_finish(self):
        self.heading("Setting up", "This takes a minute.")
        self.task_rows = {}
        tasks = [("save", "Save your settings")]
        if self.v_addon.get() in ("github", "bundled"):
            tasks.append(("addon", "Install the Price History addon"))
        tasks.append(("startup", "Set up Start with Windows"))
        if self.old_sync and self.v_sync.get():
            tasks.append(("sync", "Turn off the homeserver sync task"))
        if self.v_addon.get() != "skip":
            tasks.append(("prices", "Download prices (about 5 MB)"))
        for k, text in tasks:
            r = tk.Frame(self.page, bg=self.t.p["bg"])
            r.pack(fill="x", pady=self.t.px(4))
            icon = self.w.label(r, "○", "body", "muted", width=2)
            icon.pack(side="left")
            lab = self.w.label(r, text, "body")
            lab.pack(side="left")
            note = self.w.label(r, "", "small", "muted")
            note.pack(side="left", padx=(self.t.px(10), 0))
            self.task_rows[k] = (icon, note)
        self.bar = ttk.Progressbar(self.page, mode="indeterminate")
        self.result = self.w.label(self.page, "", "body", wrap=440)
        self.result.pack(anchor="w", side="bottom", pady=(0, self.t.px(6)))
        self.result_head = self.w.label(self.page, "", "h2")
        self.result_head.pack(anchor="w", side="bottom")
        self.next_btn.state(["disabled"])
        self.cancel_btn.state(["disabled"])
        self.running = True
        threading.Thread(target=self.work, daemon=True).start()

    def mark(self, k, state, note=""):
        def put():
            if k in self.task_rows and self.win.winfo_exists():
                icon, lab = self.task_rows[k]
                sym, color = {"run": ("◔", "info"), "ok": ("✔", "ok"), "fail": ("✖", "err"),
                              "skip": ("–", "muted")}[state]
                icon.config(text=sym, fg=self.t.p[color])
                lab.config(text=note)
                if k == "prices":
                    if state == "run":
                        self.bar.pack(fill="x", pady=(self.t.px(14), 0))
                        self.bar.start(12)
                    else:
                        self.bar.stop()
                        self.bar.pack_forget()
        self.app.ui_queue.put(put)

    def work(self):
        """The finishing steps, in a worker thread."""
        s, app = self.s, self.app
        problems = []
        self.mark("save", "run")
        was = s["addon_dir"]
        s.update(addon_dir=core.normalize_addon_dir(self.v_dir.get()), region=self.v_region.get(),
                 set=self.v_set.get(), faction=self.v_fac.get(), auto_check=self.v_check.get(),
                 auto_install=self.v_inst.get(), notify_errors=self.v_nerr.get())
        if s["addon_dir"] != was:
            s["backed_up"] = False
            s["addon_source"] = ""
        s.save()
        self.mark("save", "ok")
        choice = self.v_addon.get()
        new_install = choice in ("github", "bundled") and not addon.installed(s["addon_dir"])
        if choice in ("github", "bundled"):
            self.mark("addon", "run")
            try:
                with app.feed.lock:
                    if choice == "github":
                        v = addon.install_latest(s, app.data_dir)
                    else:
                        v = addon.install_bundled(s["addon_dir"], app.data_dir)
                        s["addon_source"] = "the copy bundled with the app"
                self.mark("addon", "ok", f"version {v}")
            except (addon.UpdateError, OSError) as e:
                log.error(f"setup: addon install failed: {e}")
                fallback = None
                if choice == "github" and addon.toc_version(core.bundled_addon_dir()):
                    try:
                        with app.feed.lock:
                            fallback = addon.install_bundled(s["addon_dir"], app.data_dir)
                        s["addon_source"] = "the copy bundled with the app"
                    except (addon.UpdateError, OSError):
                        pass
                if fallback:
                    self.mark("addon", "ok", f"version {fallback} (bundled; GitHub failed)")
                else:
                    self.mark("addon", "fail", str(e)[:60])
                    problems.append(f"The addon couldn't be installed: {e}")
        self.mark("startup", "run")
        try:
            core.set_autostart(self.v_auto.get())
            self.mark("startup", "ok", "on" if self.v_auto.get() else "off")
        except OSError as e:
            self.mark("startup", "fail", str(e)[:60])
        if "sync" in self.task_rows:
            self.mark("sync", "run")
            ok = core.disable_old_sync()
            app.old_sync = core.old_sync_enabled()
            self.mark("sync", "ok" if ok else "fail")
        s["setup_done"] = True
        s.save()
        if "prices" in self.task_rows:
            if s.problem():
                self.mark("prices", "skip", s.problem()[:60])
            else:
                self.mark("prices", "run", "fetching from Umbral Market...")
                ok = app.feed.check(full=True)
                if ok:
                    st = app.feed.status
                    self.mark("prices", "ok", f"{st.get('items', 0):,} items, scan of {core.local_time(st.get('scanned'))}")
                else:
                    self.mark("prices", "fail", "will retry")
                    problems.append(f"Prices couldn't be downloaded yet ({app.feed.error}). The app retries "
                                    "on its own.")
                app.feed.wake.set()
        game = core.wow_running(s["addon_dir"])
        app.ui_queue.put(lambda: self.finish(problems, new_install, game))

    def finish(self, problems, new_install, game):
        self.running = False
        self.finished = True
        if not self.win.winfo_exists():
            return
        if problems:
            self.result_head.config(text="Almost done", fg=self.t.p["warn"])
            self.result.config(text="\n".join(problems))
        else:
            self.result_head.config(text="You're all set", fg=self.t.p["ok"])
            if game and new_install:
                tip = "WoW: Forever is running: restart it fully so it loads the new addon."
            elif game:
                tip = "Type /reload in game to load the prices."
            else:
                tip = "Start WoW: Forever; Price History is in your addon list. New prices load on /reload."
            self.result.config(text=tip + " The app keeps working from the tray.")
        self.next_btn.state(["!disabled"])
        self.next_btn.config(text="Finish")
        self.cancel_btn.state(["disabled"])
        self.app.refresh()

    def on_feed(self):
        pass


# --- the uninstall prompt (run by the uninstaller) -----------------------------------------
def uninstall_prompt(data_dir, settings):
    """Asked by the uninstaller before it removes the program: also remove the addon, its
    saved settings, and this app's data? Does what's ticked. Always returns 0 (continue)."""
    try:
        import ctypes
        ctypes.windll.shcore.SetProcessDpiAwareness(1)
    except (OSError, AttributeError):
        pass
    root = tk.Tk()
    root.title(f"Uninstall {APP}")
    root.resizable(False, False)
    from PIL import ImageTk
    icon = ImageTk.PhotoImage(core.make_icon(None, 32))
    root.iconphoto(True, icon)
    theme = Theme(root, settings)
    w = UI(theme)
    theme.window(root)
    px, p = theme.px, theme.p
    body = tk.Frame(root, bg=p["bg"])
    body.pack(fill="both", expand=True, padx=px(24), pady=(px(20), px(8)))
    w.label(body, f"Removing {APP}", "h2").pack(anchor="w")
    w.label(body, "What else should go?", "body", "muted").pack(anchor="w", pady=(px(4), px(12)))
    d = settings["addon_dir"]
    has_addon = addon.installed(d)
    sv = addon.saved_variables(d) if d else []
    v_addon, v_saved, v_data = tk.BooleanVar(), tk.BooleanVar(), tk.BooleanVar()
    cb1 = ttk.Checkbutton(body, text="The Price History addon, prices included", variable=v_addon)
    cb1.pack(anchor="w")
    w.label(body, d if has_addon else "Not installed", "small", "muted", wrap=440).pack(anchor="w", padx=(px(28), 0))
    cb2 = ttk.Checkbutton(body, text="The addon's saved settings in the game (watchlist, options)", variable=v_saved)
    cb2.pack(anchor="w", pady=(px(8), 0))
    w.label(body, f"{len(sv)} file(s) in WTF\\Account\\...\\SavedVariables" if sv else "None found", "small",
            "muted").pack(anchor="w", padx=(px(28), 0))
    cb3 = ttk.Checkbutton(body, text="My settings, the price database and backups", variable=v_data)
    cb3.pack(anchor="w", pady=(px(8), 0))
    w.label(body, data_dir, "small", "muted", wrap=440).pack(anchor="w", padx=(px(28), 0))
    if not has_addon:
        cb1.state(["disabled"])
    if not sv:
        cb2.state(["disabled"])
    if not os.path.isdir(data_dir):
        cb3.state(["disabled"])
    w.label(body, "Anything left unticked stays, and a later install picks it up again.", "small", "muted",
            wrap=440).pack(anchor="w", pady=(px(14), 0))
    bar = tk.Frame(root, bg=p["nav"])
    bar.pack(fill="x", side="bottom")
    ttk.Button(bar, text="Continue", style="Accent.TButton", command=root.quit).pack(
        side="right", padx=px(14), pady=px(12))
    root.protocol("WM_DELETE_WINDOW", root.quit)
    root.update_idletasks()
    root.geometry(f"+{(root.winfo_screenwidth() - root.winfo_width()) // 2}+"
                  f"{(root.winfo_screenheight() - root.winfo_height()) // 3}")
    root.lift()
    root.attributes("-topmost", True)
    root.focus_force()
    root.mainloop()
    want_addon, want_saved, want_data = v_addon.get(), v_saved.get(), v_data.get()
    root.destroy()
    try:
        if want_saved and not want_addon and sv:   # moved to a backup, like when the addon goes too
            addon.move_saved_variables(d, data_dir)
        if want_addon and has_addon:
            addon.uninstall(d, data_dir, saved=want_saved)
    except (OSError, addon.UpdateError) as e:
        log.error(f"uninstall: {e}")
        ctypes.windll.user32.MessageBoxW(None, f"The addon couldn't be removed:\n{e}", APP, 0x30)
    if want_data:
        core.delete_data(data_dir)
    return 0
