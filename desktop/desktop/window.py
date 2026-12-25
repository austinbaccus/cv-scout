"""The app's window on macOS. It shows the website that the core serves."""

import html
import logging
import subprocess
import webbrowser

import webview
from PyObjCTools import AppHelper
from webview.menu import Menu, MenuAction
from webview.platforms.cocoa import BrowserView

from . import settings, update
from .services import Problem, Services

log = logging.getLogger(__name__)

PAGE = """<!doctype html><meta charset="utf-8"><style>
:root {{ color-scheme: light dark }}
body {{ margin: 0; height: 100vh; display: grid; place-content: center; font: 15px/1.6 ui-monospace, Menlo, monospace;
  background: light-dark(#fff, #101010); color: light-dark(#101010, #fff) }}
p {{ max-width: 34em; padding: 0 2em }}
</style><p>{}</p>"""


def page(text: str) -> str:
    return PAGE.format(html.escape(text))


class Website:
    """What the website in the window can ask of the app. In a browser it can't."""

    def __init__(self, app: "App") -> None:
        self._app = app

    def update(self) -> dict | None:
        """The release that's newer than this app, if there is one."""
        try:
            release = update.find()
        except Exception as error:
            # No internet, or GitHub is down. The website asks again later.
            log.warning("Couldn't look for an update: %s", error)
            return None
        return release and {"version": release.version, "page": release.page, "failed": update.failed(release)}

    def install_update(self) -> str | None:
        """Returns what went wrong. If nothing did, the app quits and the new one opens."""
        return self._app.install_update()


class App:
    def __init__(self) -> None:
        self.services = Services()
        self.quitting = False
        webview.settings["ALLOW_DOWNLOADS"] = True
        self.window = webview.create_window(
            "Career Blops", html=page("Starting…"), width=1440, height=900, min_size=(800, 500), text_select=True, zoomable=True,
            js_api=Website(self),
        )
        self.window.events.closing += self._closing

    def run(self) -> None:
        app = self

        class Delegate(BrowserView.AppDelegate):
            def applicationShouldTerminate_(self, sender):
                app.quitting = True
                return True

            def applicationWillTerminate_(self, notification):
                app.services.stop()

            def applicationShouldHandleReopen_hasVisibleWindows_(self, sender, visible):
                app.window.show()
                return True

        BrowserView.AppDelegate = Delegate
        menu = [
            Menu("__app__", [MenuAction("Check for Updates…", self._check_for_updates)]),
            Menu(
                "Go",
                [
                    MenuAction("Open in Browser", lambda: webbrowser.open(self.services.url)),
                    MenuAction("Show Data Folder", lambda: subprocess.run(["open", settings.DATA_DIR])),
                ],
            )
        ]
        # Not private, so the website remembers its settings.
        webview.start(self._start, menu=menu, private_mode=False)

    def _start(self) -> None:
        try:
            self.services.start()
        except Problem as problem:
            self.window.load_html(page(str(problem)))
        except Exception as error:
            self.window.load_html(page(f"Career Blops couldn't start: {error}. The logs are in {settings.DATA_DIR / 'logs'}."))
        else:
            self.window.load_url(self.services.url)

    def install_update(self) -> str | None:
        try:
            release = update.find()
            if release:
                update.install(release)
        except Problem as problem:
            log.warning("Not updated: %s", problem)
            return str(problem)
        except Exception as error:
            log.exception("Not updated")
            return f"The update couldn't be installed: {error}"
        if release:
            log.info("Restarting as version %s", release.version)
            AppHelper.callAfter(BrowserView.app.terminate_, None)
        return None

    def _check_for_updates(self) -> None:
        try:
            release = update.find()
        except Exception as error:
            log.warning("Couldn't look for an update: %s", error)
            self._say(f"Couldn't look for an update: {error}")
            return
        if not release:
            self._say(f"You have the newest version, {update.current()}.")
        elif self._say(f"Version {release.version} is available. Press OK to download it. Career Blops then restarts by itself."):
            if problem := self.install_update():
                self._say(problem)

    def _say(self, text: str) -> bool:
        return self.window.create_confirmation_dialog("Career Blops", text)

    def _closing(self) -> bool:
        """Closing the window keeps the app in the Dock, so the finder and scheduled agents go on working."""
        if not self.quitting:
            self.window.hide()
        return self.quitting


def show_problem(text: str) -> None:
    webview.create_window("Career Blops", html=page(text), width=600, height=300)
    webview.start()
