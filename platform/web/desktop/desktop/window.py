"""The app's window on macOS. It shows the website that the core serves."""

import html
import logging
import subprocess
import webbrowser

import AppKit
import WebKit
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
</style><script>
addEventListener("mousedown", (event) => event.clientY < 40 && window.pywebview?.api?.drag_window?.())
</script><p>{}</p>"""


def page(text: str) -> str:
    return PAGE.format(html.escape(text))


class TitleBar:
    """Lets the website fill the whole window, with the close, minimize and zoom buttons on top of it."""

    def __init__(self, view: BrowserView) -> None:
        self.window, self.webview = view.window, view.webview
        # pywebview gives the bar a color, which would hide the website.
        self.window.contentView().superview().subviews().lastObject().setBackgroundColor_(AppKit.NSColor.clearColor())
        self.window.setStyleMask_(self.window.styleMask() | AppKit.NSWindowStyleMaskFullSizeContentView)
        self.window.setTitlebarAppearsTransparent_(True)
        self.window.setTitleVisibility_(AppKit.NSWindowTitleHidden)
        self.show()
        script = WebKit.WKUserScript.alloc().initWithSource_injectionTime_forMainFrameOnly_(
            self._sizes(), WebKit.WKUserScriptInjectionTimeAtDocumentStart, True
        )
        self.webview.configuration().userContentController().addUserScript_(script)

    def show(self) -> None:
        # An empty toolbar makes the bar taller, and macOS then moves the buttons in from the corner.
        toolbar = AppKit.NSToolbar.alloc().initWithIdentifier_("empty")
        toolbar.setShowsBaselineSeparator_(False)
        self.window.setToolbar_(toolbar)
        self.window.setToolbarStyle_(AppKit.NSWindowToolbarStyleUnifiedCompact)
        self.window.layoutIfNeeded()
        self._run(self._sizes())

    def hide(self) -> None:
        """For full screen, where macOS hides the buttons, and would show the toolbar as a gray bar."""
        self.window.setToolbar_(None)
        self._run("for (const name of ['--title-bar', '--window-buttons']) document.documentElement.style.removeProperty(name)")

    def _sizes(self) -> str:
        """Tells the website how much room to leave. They differ between versions of macOS."""
        height = self.window.frame().size.height - self.window.contentLayoutRect().size.height
        button = self.window.standardWindowButton_(AppKit.NSWindowZoomButton)
        frame = button.convertRect_toView_(button.bounds(), None)
        return (
            f"document.documentElement.style.setProperty('--title-bar', '{height:.0f}px');"
            f"document.documentElement.style.setProperty('--window-buttons', '{frame.origin.x + frame.size.width:.0f}px')"
        )

    def _run(self, script: str) -> None:
        self.webview.evaluateJavaScript_completionHandler_(script, None)

    def drag(self) -> None:
        # The mouse can already be up again after a quick click.
        if AppKit.NSEvent.pressedMouseButtons() & 1:
            press = AppKit.NSEvent.mouseEventWithType_location_modifierFlags_timestamp_windowNumber_context_eventNumber_clickCount_pressure_(
                AppKit.NSEventTypeLeftMouseDown, self.window.mouseLocationOutsideOfEventStream(), 0,
                AppKit.NSProcessInfo.processInfo().systemUptime(), self.window.windowNumber(), None, 0, 1, 1.0,
            )  # fmt: skip
            self.window.performWindowDragWithEvent_(press)

    def double_click(self) -> None:
        """What a double click on a title bar does is a setting of macOS."""
        action = AppKit.NSUserDefaults.standardUserDefaults().stringForKey_("AppleActionOnDoubleClick")
        if action == "Minimize":
            self.window.performMiniaturize_(None)
        elif action != "None":
            self.window.performZoom_(None)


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

    def drag_window(self) -> None:
        AppHelper.callAfter(self._app.title_bar.drag)

    def double_click_title_bar(self) -> None:
        AppHelper.callAfter(self._app.title_bar.double_click)


class App:
    def __init__(self) -> None:
        self.services = Services()
        self.quitting = False
        webview.settings["ALLOW_DOWNLOADS"] = True
        self.window = webview.create_window(
            "CV Scout Portable", html=page("Starting…"), width=1440, height=900, min_size=(800, 500), text_select=True, zoomable=True,
            js_api=Website(self),
        )
        self.window.events.closing += self._closing
        self.window.events.before_show += self._extend_into_title_bar
        self.title_bar: TitleBar | None = None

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

        # Not called WindowDelegate, because Objective-C has one list of names for the whole app.
        class TitleBarDelegate(BrowserView.WindowDelegate):
            def windowWillEnterFullScreen_(self, notification):
                app.title_bar.hide()

            def windowDidExitFullScreen_(self, notification):
                app.title_bar.show()

        BrowserView.AppDelegate = Delegate
        BrowserView.WindowDelegate = TitleBarDelegate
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

    def _extend_into_title_bar(self) -> None:
        self.title_bar = TitleBar(BrowserView.instances[self.window.uid])

    def _start(self) -> None:
        try:
            self.services.start()
        except Problem as problem:
            self.window.load_html(page(str(problem)))
        except Exception as error:
            self.window.load_html(page(f"CV Scout Portable couldn't start: {error}. The logs are in {settings.DATA_DIR / 'logs'}."))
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
        elif self._say(f"Version {release.version} is available. Press OK to download it. The app then restarts by itself."):
            if problem := self.install_update():
                self._say(problem)

    def _say(self, text: str) -> bool:
        return self.window.create_confirmation_dialog("CV Scout Portable", text)

    def _closing(self) -> bool:
        """Closing the window keeps the app in the Dock, so the finder and scheduled agents go on working."""
        if not self.quitting:
            self.window.hide()
        return self.quitting


def show_problem(text: str) -> None:
    webview.create_window("CV Scout Portable", html=page(text), width=600, height=300)
    webview.start()
