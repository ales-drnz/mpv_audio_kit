#!/usr/bin/env python3
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
"""Runs the app of the suite (scripts/ci/suite_app.py) and takes what it says.

  suite_run.py [--port N] [--stop CMD] [--stall CMD] <report.jsonl> -- <start command>

The app connects to port N of this host (41999), the one of its define
MAK_SUITE=<host>:<port>, gets the number of the last test that started, and
sends the events of test/suite/runner.dart from there on, one a line. They go
to the report as they come, with the ms of this host and the start they are of:
skips_report.py reads it as a report of flutter test.

The app is started again while files are left: one of them may want a process of
its own, and a test may have ended the process or said nothing for --silence
seconds. That test has no end in the report, and is red. CMD runs in a shell:
--stop ends an app that is no child of the start command, --stall takes what a
test that hangs leaves to read, before that.
"""
import argparse
import json
import os
import select
import signal
import socket
import subprocess
import sys
import time


def parse():
    p = argparse.ArgumentParser(usage=__doc__)
    p.add_argument('--port', type=int, default=41999)
    p.add_argument('--stop')
    p.add_argument('--stall')
    # The longest Timeout of a test is 8 minutes.
    p.add_argument('--silence', type=float, default=510)
    p.add_argument('--attach', type=float, default=120, help='seconds an app has to connect')
    p.add_argument('--patience', type=float, default=120, help='the seconds --stop and --stall may take')
    p.add_argument('report')
    p.add_argument('start', nargs='+')
    return p.parse_args()


def end(process):
    """Ends the start command and what it started."""
    if process.poll() is not None:
        return
    if os.name == 'nt':
        subprocess.run(['taskkill', '/T', '/F', '/PID', str(process.pid)], capture_output=True)
    else:
        os.killpg(process.pid, signal.SIGKILL)
    process.wait()


class Run:
    def __init__(self, args, out):
        self.args, self.out, self.began = args, out, time.monotonic()
        self.after = self.starts = 0
        self.open = None  # the test that runs
        self.files, self.names, self.tests = {}, {}, {}
        self.red, self.skips, self.why = [], [], {}

    def take(self, event):
        event |= {'time': round((time.monotonic() - self.began) * 1000), 'start': self.starts}
        self.out.write(json.dumps(event) + '\n')
        self.out.flush()
        kind, test = event['type'], event.get('testID')
        if kind == 'suite':
            self.files[event['suite']['id']] = event['suite']['path'].removeprefix('test/')
        elif kind == 'testStart':
            test = self.after = self.open = event['test']['id']
            self.names[test] = f"{self.files[event['test']['suiteID']]} | {event['test']['name']}"
        elif kind in ('error', 'print'):
            self.why.setdefault(test, []).append(event.get('error') or event.get('message'))
        elif kind == 'testDone':
            self.open = None if self.open == test else self.open
            if event['skipped']:
                self.skips.append(test)
            elif event['result'] != 'success':
                self.red.append(test)
            if not event['hidden']:
                self.tests[test] = event
        return kind == 'done'

    def listen(self, app):
        """Takes the events of one process: whether they say it is over."""
        app.settimeout(self.args.silence)
        app.sendall(f'{self.after}\n'.encode())
        with app.makefile('r', encoding='utf-8', errors='replace', newline='\n') as lines:
            try:
                return any(self.take(json.loads(line)) for line in lines)
            except TimeoutError:
                print(f'silent for {self.args.silence:.0f} s', flush=True)
                self.tell(self.args.stall)
            except (ConnectionError, ValueError) as e:
                print(f'the app broke off: {e}', flush=True)
        return False

    def start(self, server):
        """Starts the app once: whether it connected, and whether all is over."""
        self.starts += 1
        # An app that connected twice left the second one here, dead by now.
        while select.select([server], [], [], 0)[0]:
            server.accept()[0].close()
        process = subprocess.Popen(self.args.start, start_new_session=os.name != 'nt')
        try:
            app, _ = server.accept()
        except TimeoutError:
            print(f'start {self.starts}: no app in {self.args.attach:.0f} s, exit {process.poll()}', flush=True)
            self.stop(process)
            return False, False
        with app:
            over = self.listen(app)
        if self.open:
            self.red.append(self.open)
            self.why.setdefault(self.open, []).append('started, and never ended: the process went, or it hung')
            print(f'start {self.starts} ended in {self.names[self.open]}', flush=True)
            self.open = None
        try:
            process.wait(10)
        except subprocess.TimeoutExpired:
            pass
        self.stop(process)
        return True, over

    def stop(self, process):
        self.tell(self.args.stop)
        end(process)

    def tell(self, command):
        """Runs a command of the caller. One that hangs, as those of a busy
        simulator do, does not end the run."""
        try:
            if command:
                subprocess.run(command, shell=True, timeout=self.args.patience)
        except subprocess.TimeoutExpired:
            print(f'no end in {self.args.patience:.0f} s: {command}', flush=True)

    def all(self, server):
        absent = 0
        # A process of its own for a few files, and one more for each test that
        # ends it: past this nothing is to be learnt.
        while absent < 3 and self.starts < 30:
            before = self.after
            connected, over = self.start(server)
            if over:
                return True
            absent = 0 if connected and self.after > before else absent + 1
        return False

    def say(self, over):
        passed = len(self.tests) - len([t for t in self.red if t in self.tests]) - len(self.skips)
        lines = [f'{len(self.files)} files, {len(self.tests)} tests: {passed} passed, {len(self.skips)} skipped, '
                 f'{len(self.red)} red, {self.starts} starts, {time.monotonic() - self.began:.0f} s']
        if not over:
            lines.append('THE RUN STOPPED SHORT')
        lines += [f'skip  {self.names[t]} | {" ".join(self.why.get(t, []))}' for t in self.skips]
        for t in self.red:
            lines += [f'RED   {self.names[t]}', *('      ' + l for l in '\n'.join(self.why.get(t, [])).splitlines()[:12])]
        text = '\n'.join(lines)
        print(text)
        if summary := os.environ.get('GITHUB_STEP_SUMMARY'):
            with open(summary, 'a', encoding='utf-8') as f:
                f.write(f'```\n{text[:200_000]}\n```\n')
        return 0 if over and not self.red else 1


def main():
    args = parse()
    with open(args.report, 'w', encoding='utf-8') as out, socket.create_server(('127.0.0.1', args.port)) as server:
        server.settimeout(args.attach)
        run = Run(args, out)
        over = run.all(server)
    return run.say(over)


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8')
    sys.exit(main())
