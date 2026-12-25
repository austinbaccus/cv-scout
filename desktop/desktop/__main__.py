"""One program for the whole app. Without arguments it opens the window. With the name of a part, it runs that part."""

import importlib
import io
import logging
import os
import signal
import sys
import threading

import certifi

from . import services, settings, update


def run_part(name: str) -> None:
    """Every part is still a separate process that shares nothing with the others. Only the app's file is the same."""
    threading.Thread(target=_end_with_app, daemon=True).start()
    if name == "core":
        import uvicorn

        uvicorn.run("cv_scout.app:app", host=os.environ["HOST"], port=int(os.environ["PORT"]), timeout_graceful_shutdown=3)
    else:
        importlib.import_module(f"{name.replace('-', '_')}.__main__").main()


def _end_with_app() -> None:
    # Not sys.stdin.read(), which holds a lock that Python needs to end.
    while os.read(0, 1024):
        pass
    os.kill(os.getpid(), signal.SIGTERM)


def open_app() -> None:
    if update.take_new_name():
        return
    from . import window

    try:
        held = services.lock()
    except services.Problem as problem:
        window.show_problem(str(problem))
        return
    # The app itself has no terminal to write to.
    log = io.TextIOWrapper(services.open_log("app"), write_through=True)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s", stream=log, force=True)
    try:
        window.App().run()
    except Exception:
        logging.exception("The app stopped")
        raise
    held.close()


def main() -> None:
    logging.basicConfig(level=logging.INFO)
    if settings.FROZEN:
        # The Python inside the app looks for the web's certificates where the build server has them.
        os.environ.setdefault("SSL_CERT_FILE", certifi.where())
    match sys.argv[1:]:
        case [name] if name in services.PROGRAMS:
            run_part(name)
        case []:
            open_app()
        case _:
            sys.exit("Open the app without arguments")


if __name__ == "__main__":
    main()
