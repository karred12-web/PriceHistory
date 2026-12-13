"""PriceHistory Feed: a Windows tray app that keeps the Price History addon's prices current.

It checks Umbral Market every 5 minutes, every minute while a scan is due, and when a new
hourly scan is out, fetches it into a local SQLite database and writes Data.lua and
DataExtra.lua straight into the addon folder (feed/pricefeed.py does the fetching and
rendering). It also installs, updates (from GitHub) and uninstalls the addon itself.

Modules: core.py (settings, the feed worker, Windows integration), addon.py (the addon on
disk and GitHub), gui.py (tray, main window, setup wizard). This file is the entry point.

Usage:
    PriceHistoryFeed.exe                  open the app (the setup wizard on first start)
    PriceHistoryFeed.exe --background     start in the tray without a window (Start with Windows)
    PriceHistoryFeed.exe --once           one check, no tray; exit code 0 = ok
    PriceHistoryFeed.exe --once --full    fetch everything and render, no tray
    PriceHistoryFeed.exe --quit           ask the running app to quit, and wait
    PriceHistoryFeed.exe --autostart on|off
                                          start with Windows (at sign-in) or not
    PriceHistoryFeed.exe --import-from DIR
                                          copy settings and database from an older copy
    PriceHistoryFeed.exe --check-updates  ask GitHub for a newer addon and app; print them
    PriceHistoryFeed.exe --update-addon   install the newest addon (GitHub, else bundled)
    PriceHistoryFeed.exe --uninstall-prompt
                                          the uninstaller's "what else should go?" dialog
Options: --data-dir DIR (settings, database, log; default %LOCALAPPDATA%\\PriceHistoryFeed,
         or the exe's folder when it holds portable.txt or settings.json),
         --addon-dir DIR (overrides the setting for this run only).
"""
import argparse
import os
import sqlite3
import sys

import addon
import core
import pricefeed
from core import APP, APP_VERSION, log


def main():
    ap = argparse.ArgumentParser(description=APP)
    ap.add_argument("--background", action="store_true", help="start in the tray, without a window")
    ap.add_argument("--once", action="store_true", help="one check without the tray, then exit")
    ap.add_argument("--full", action="store_true", help="with --once: fetch everything, not just a poll")
    ap.add_argument("--quit", action="store_true", help="ask the running tray app to quit, and wait")
    ap.add_argument("--autostart", choices=("on", "off"), help="start with Windows, or not")
    ap.add_argument("--import-from", metavar="DIR", help="copy settings and database from an older copy")
    ap.add_argument("--check-updates", action="store_true", help="ask GitHub for updates, print them, exit")
    ap.add_argument("--update-addon", action="store_true", help="install the newest addon, then exit")
    ap.add_argument("--uninstall-prompt", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--version", action="version", version=f"{APP} {APP_VERSION}")
    ap.add_argument("--data-dir", default=None)
    ap.add_argument("--addon-dir", default=None, help="override the addon folder for this run")
    ap.add_argument("--write-ico", metavar="PATH", help="write the app icon (build step) and exit")
    a = ap.parse_args()
    if a.write_ico:
        core.write_ico(a.write_ico)
        return 0
    if a.quit:
        return 0 if core.quit_running() else 1
    data_dir = os.path.abspath(a.data_dir or core.default_data_dir())
    console = a.once or a.check_updates or a.update_addon
    core.setup_logging(data_dir, console=console)
    if a.import_from:
        if core.running():
            log.error("quit the tray app before importing")
            return 1
        core.import_data(os.path.abspath(a.import_from), data_dir)
        return 0
    # An older copy that started with Windows: carry its data over before the Run entry
    # is pointed at this copy (the installer runs --autostart on before the first start).
    if not os.path.isfile(os.path.join(data_dir, "settings.json")) and not core.running():
        prev = core.find_previous_copy(data_dir)
        if prev:
            try:
                core.import_data(prev, data_dir)
            except (OSError, sqlite3.Error, pricefeed.FeedError) as e:
                log.error(f"couldn't import from {prev}: {e}")
    if a.autostart:
        core.set_autostart(a.autostart == "on")
        return 0
    settings = core.Settings(os.path.join(data_dir, "settings.json"))
    if a.uninstall_prompt:
        import gui
        return gui.uninstall_prompt(data_dir, settings)
    if not settings["addon_dir"]:
        found = core.find_addon_dirs()
        if found:
            settings["addon_dir"] = found[0]
    if a.addon_dir:
        settings["addon_dir"] = core.normalize_addon_dir(a.addon_dir)
        settings.save = lambda: None   # one-off override: don't persist it
    if a.check_updates:
        try:
            addon.check_updates(settings)
        except addon.UpdateError as e:
            print(f"error: {e}")
            return 1
        st, app = addon.status(settings), addon.app_update(settings)
        print(f"addon: installed {st['installed']}, GitHub {st['github']}, bundled {st['bundled']} -> {st['state']}")
        print(f"app: {APP_VERSION}" + (f", {app['version']} available" if app else ", up to date"))
        return 0
    if a.update_addon:
        try:
            st = addon.status(settings)
            if st["state"] == "nofolder":
                raise addon.UpdateError("WoW: Forever's folder isn't set.")
            v = addon.install_best(settings, data_dir)
            print(f"installed Price History {v}")
            return 0
        except (addon.UpdateError, OSError) as e:
            print(f"error: {e}")
            return 1
    if a.once:
        feed = core.Feed(data_dir, settings)
        ok = feed.check(full=a.full)
        if feed.state == "setup":
            log.error(feed.error)
        return 0 if ok else 1
    if not core.single_instance():
        if not core.signal(core.SHOW_EVENT):   # an older copy without the show event
            import ctypes
            ctypes.windll.user32.MessageBoxW(None, f"{APP} is already running (see the tray).", APP, 0x40)
        return 0
    settings.save()
    import gui
    gui.App(data_dir, settings, background=a.background).run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
