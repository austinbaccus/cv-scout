"""The app's window on macOS. It shows the website that the core serves."""

import html
import subprocess
import webbrowser

import webview
from webview.menu import Menu, MenuAction
from webview.platforms.cocoa import BrowserView

from . import settings
from .services import Problem, Services

PAGE = """<!doctype html><meta charset="utf-8"><style>
:root {{ color-scheme: light dark }}
body {{ margin: 0; height: 100vh; display: grid; place-content: center; font: 15px/1.6 ui-monospace, Menlo, monospace;
  background: light-dark(#fff, #101010); color: light-dark(#101010, #fff) }}
p {{ max-width: 34em; padding: 0 2em }}
</style><p>{}</p>"""


def page(text: str) -> str:
    return PAGE.format(html.escape(text))


class App:
    def __init__(self) -> None:
        self.services = Services()
        self.quitting = False
        webview.settings["ALLOW_DOWNLOADS"] = True
        self.window = webview.create_window(
            "Career Blops", html=page("Starting…"), width=1440, height=900, min_size=(800, 500), text_select=True, zoomable=True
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

    def _closing(self) -> bool:
        """Closing the window keeps the app in the Dock, so the finder and scheduled agents go on working."""
        if not self.quitting:
            self.window.hide()
        return self.quitting


def show_problem(text: str) -> None:
    webview.create_window("Career Blops", html=page(text), width=600, height=300)
    webview.start()
