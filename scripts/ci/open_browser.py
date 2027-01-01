#!/usr/bin/env python3
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
"""Opens a page in a browser through its WebDriver, clicks it once, which lets
it play sound, and holds it open until this script is ended.

  open_browser.py <chrome | firefox | safari> <url>

The drivers are the ones of the runners of GitHub: CHROMEWEBDRIVER and
GECKOWEBDRIVER name their folders, and safaridriver is part of macOS.
"""
import json
import os
import signal
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request

BROWSERS = {
    'chrome': ('CHROMEWEBDRIVER', 'chromedriver', {
        'browserName': 'chrome',
        'goog:chromeOptions': {'args': [
            '--headless=new', '--no-sandbox', '--autoplay-policy=no-user-gesture-required']}}),
    'firefox': ('GECKOWEBDRIVER', 'geckodriver', {
        'browserName': 'firefox',
        'moz:firefoxOptions': {
            'args': ['-headless'],
            'prefs': {'media.autoplay.default': 0, 'media.autoplay.blocking_policy': 0}}}),
    'safari': ('', 'safaridriver', {'browserName': 'safari'}),
}


def call(base, method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(
        base + path, data, {'Content-Type': 'application/json'}, method=method)
    try:
        with urllib.request.urlopen(request, timeout=120) as reply:
            return json.load(reply)['value']
    except urllib.error.HTTPError as e:
        sys.exit(f'{method} {path}: {e.read().decode()}')


def main(browser, url):
    folder, name, wanted = BROWSERS[browser]
    folder = os.environ.get(folder, '') if folder else ''
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        port = s.getsockname()[1]
    base = f'http://127.0.0.1:{port}'
    driver = subprocess.Popen(
        [os.path.join(folder, name), *(['-p', str(port)] if browser == 'safari' else [f'--port={port}'])])
    session = None

    def end(*_):
        sys.exit(0)
    signal.signal(signal.SIGTERM, end)
    try:
        for _ in range(100):
            try:
                socket.create_connection(('127.0.0.1', port), 1).close()
                break
            except OSError:
                time.sleep(0.2)
        made = call(base, 'POST', '/session', {'capabilities': {'alwaysMatch': wanted}})
        session = f'/session/{made["sessionId"]}'
        print(made['capabilities'].get('browserName'), made['capabilities'].get('browserVersion'), flush=True)
        call(base, 'POST', f'{session}/url', {'url': url})
        # By its place: a page with nothing in its body has no element to click.
        call(base, 'POST', f'{session}/actions', {'actions': [{
            'type': 'pointer', 'id': 'mouse', 'actions': [
                {'type': 'pointerMove', 'duration': 0, 'x': 50, 'y': 50},
                {'type': 'pointerDown', 'button': 0},
                {'type': 'pointerUp', 'button': 0}]}]})
        while driver.poll() is None:
            time.sleep(5)
            # Safari ends a session nobody asks anything of.
            call(base, 'GET', f'{session}/title')
    finally:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        if session:
            try:
                call(base, 'DELETE', session)
            except (SystemExit, OSError):
                pass
        driver.terminate()


if __name__ == '__main__':
    if len(sys.argv) != 3 or sys.argv[1] not in BROWSERS:
        sys.exit(__doc__)
    main(*sys.argv[1:])
