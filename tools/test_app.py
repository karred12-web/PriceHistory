"""Test the tray app's update and uninstall logic (app/addon.py) without a network or a game.

A fake GitHub serves a release with an addon zip and a Setup; a scratch folder stands in for
WoW: Forever. Checks "Update now" (addon, app, both, nothing to do), the checksum the Setup
must carry, the "no releases yet" message, and that saved settings are backed up, not deleted.
Nothing is started: the Setup launch is recorded instead.

Usage: python tools/test_app.py
"""
import hashlib
import io
import json
import os
import re
import sys
import tempfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "app"))
import addon  # noqa: E402
import core  # noqa: E402

FAILS = 0


def check(ok, what):
    global FAILS
    print(f"  {'pass' if ok else 'FAIL'}: {what}")
    FAILS += 0 if ok else 1


def addon_zip(version):
    """The repository's addon as a release zip, with its toc at this version."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for f in addon.addon_files(ROOT):
            data = open(os.path.join(ROOT, f), "rb").read()
            if f.endswith(".toc"):
                data = re.sub(rb"## Version: \S+", f"## Version: {version}".encode(), data)
            z.writestr("PriceHistory/" + f.replace(os.sep, "/"), data)
    return buf.getvalue()


class FakeGitHub:
    """Answers GitHub.get for one repository: a latest release with these assets."""

    def __init__(self, addon_version=None, app_version=None, app_digest=True, releases=True, repo=True):
        self.files, assets = {}, []
        if addon_version:
            data = addon_zip(addon_version)
            self.files["https://api.github.com/assets/1"] = data
            assets.append({"name": f"PriceHistory-{addon_version}.zip", "url": "https://api.github.com/assets/1",
                           "digest": "sha256:" + hashlib.sha256(data).hexdigest(), "size": len(data)})
        if app_version:
            data = b"pretend Setup"
            self.files["https://api.github.com/assets/2"] = data
            assets.append({"name": f"PriceHistoryFeed-Setup-{app_version}.exe", "url": "https://api.github.com/assets/2",
                           "digest": ("sha256:" + hashlib.sha256(data).hexdigest()) if app_digest else None,
                           "size": len(data)})
        self.release = {"tag_name": "v-test", "name": "Test release", "html_url": "https://example.invalid",
                        "published_at": "2026-12-13", "body": "", "assets": assets} if releases else None
        self.repo = repo

    def get(self, gh, url, accept="", limit=0, progress=None):
        if url in self.files:
            return self.files[url]
        if url.endswith("/releases/latest") and self.release:
            return json.dumps(self.release).encode()
        if url == f"/repos/{gh.repo}" and self.repo:
            return b'{"full_name": "x"}'
        raise addon.UpdateError(f"GitHub doesn't show {gh.repo} to this app. (fake 404 for {url})")


def setup(tmp, installed="5.0.0"):
    """A WoW: Forever folder with the addon at an old version, and the app's settings."""
    addon_dir = os.path.join(tmp, "World of Warcraft", "_forever_", "Interface", "AddOns", "PriceHistory")
    os.makedirs(os.path.dirname(addon_dir))
    if installed:
        addon.extract_addon(addon_zip(installed), addon_dir)
    data_dir = os.path.join(tmp, "data")
    os.makedirs(data_dir)
    s = core.Settings(os.path.join(data_dir, "settings.json"))
    s["addon_dir"] = addon_dir
    return s, data_dir


STARTED = []
addon.subprocess.Popen = lambda args, **kw: STARTED.append(args)   # never run a Setup
core.frozen = lambda: True                                           # act like the installed exe
core.bundled_addon_dir = lambda: None                                # no bundled copy to fall back to


def use(fake):
    addon.GitHub.get = lambda gh, url, accept="", limit=0, progress=None: fake.get(gh, url, accept, limit, progress)


def main():
    newer_app = ".".join(str(int(x) + (1 if i == 0 else 0)) for i, x in enumerate(core.APP_VERSION.split(".")))

    print("== Update now: addon and app")
    with tempfile.TemporaryDirectory(prefix="phapp-") as tmp:
        s, data_dir = setup(tmp)
        use(FakeGitHub("9.1.0", newer_app))
        r = addon.update_now(s, data_dir)
        print(f"    {r['addon']=} {r['app']=} {r['app_error']=}")
        check(r["addon"] == "9.1.0" and addon.toc_version(s["addon_dir"]) == "9.1.0", "the newer addon is installed")
        check(r["app"] == newer_app and len(STARTED) == 1 and STARTED[0][0].endswith(f"Setup-{newer_app}.exe"),
              "the newer app's Setup is downloaded and started")
        check(open(STARTED[0][0], "rb").read() == b"pretend Setup" and "/SILENT" in STARTED[0],
              "the Setup started is the one GitHub's checksum covers, silently")

        print("== Update now: nothing newer")
        use(FakeGitHub("9.1.0", core.APP_VERSION))
        r = addon.update_now(s, data_dir)
        check(r["addon"] is None and r["app"] is None and r["addon_state"]["state"] == "current" and len(STARTED) == 1,
              "nothing is installed or started when both are up to date")

        print("== Update now: only the addon, or only the app")
        use(FakeGitHub("9.2.0", newer_app))
        r = addon.update_now(s, data_dir, do_app=False)
        check(r["addon"] == "9.2.0" and r["app"] is None and len(STARTED) == 1, "the addon button leaves the app alone")
        use(FakeGitHub("9.3.0", newer_app))
        r = addon.update_now(s, data_dir, do_addon=False)
        check(r["addon"] is None and addon.toc_version(s["addon_dir"]) == "9.2.0" and r["app"] == newer_app,
              "the app button leaves the addon alone")

        print("== A Setup without a checksum")
        STARTED.clear()
        use(FakeGitHub("9.3.0", newer_app, app_digest=False))
        r = addon.update_now(s, data_dir)
        print(f"    app_error: {r['app_error']}")
        check(r["addon"] == "9.3.0" and r["app"] is None and "checksum" in (r["app_error"] or "") and not STARTED,
              "isn't started; the addon still updates and the reason is given")
        try:
            addon.update_now(s, data_dir, do_addon=False)
            check(False, "the app button reports it")
        except addon.UpdateError as e:
            check("checksum" in str(e), "the app button reports it")

    print("== Update check messages")
    with tempfile.TemporaryDirectory(prefix="phapp-") as tmp:
        s, data_dir = setup(tmp)
        use(FakeGitHub(releases=False))
        try:
            addon.check_updates(s)
            check(False, "a repository without releases is reported")
        except addon.UpdateError as e:
            check("has no releases" in str(e), f"a repository without releases says so ({e})")
        use(FakeGitHub(releases=False, repo=False))
        try:
            addon.check_updates(s)
            check(False, "a repository GitHub doesn't show is reported")
        except addon.UpdateError as e:
            check("doesn't show" in str(e), "a repository GitHub doesn't show still says so")

    print("== Saved settings are backed up, not deleted")
    with tempfile.TemporaryDirectory(prefix="phapp-") as tmp:
        s, data_dir = setup(tmp, installed="5.0.0")
        sv = os.path.join(core.game_dir(s["addon_dir"]), "WTF", "Account", "ACCT1", "SavedVariables", "PriceHistory.lua")
        os.makedirs(os.path.dirname(sv))
        with open(sv, "w") as f:
            f.write("PriceHistoryDB = {}\n")
        n = addon.move_saved_variables(s["addon_dir"], data_dir)
        moved = [os.path.join(d, f) for d, _, fs in os.walk(data_dir) for f in fs if f == "PriceHistory.lua"]
        check(n == 1 and not os.path.exists(sv) and len(moved) == 1 and "saved-settings" in moved[0]
              and os.path.join("SavedVariables", "ACCT1") in moved[0], "moved into a backup folder in the app's data")
        check(os.path.basename(os.path.dirname(os.path.dirname(os.path.dirname(moved[0])))).startswith("addon-backup-"),
              "named so deleting the app's data takes it too")

    if FAILS:
        print(f"{FAILS} check(s) failed")
        sys.exit(1)
    print("OK")


if __name__ == "__main__":
    main()
