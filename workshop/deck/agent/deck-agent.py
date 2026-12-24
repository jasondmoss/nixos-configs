#!/usr/bin/env python3
"""
deck-agent — the local data hub behind the Deck Plasma cards.

One user service gathers everything the cards show and serves it as JSON over
HTTP on 127.0.0.1 (default port 47657); the plasmoids poll it with
XMLHttpRequest. Cards post the active PhpStorm project (read from the window
caption through Plasma's TasksModel), and the agent follows it:

  /git        branch, ahead/behind, changed files and last commit of the
              active project (git status --porcelain=v2, polled; fetch on a
              slower timer), plus its Lando app's state (/lando; `lando
              start` / `lando stop` in the background)
  /gulp       the agent's own `gulp <task>` watcher for the active project —
              started with the project's node_modules/gulp like PhpStorm's
              run configuration — with its output (ANSI → HTML) and a small
              state machine (watching / compiling / error / exited)

Configuration: defaults below ← $DECK_CONFIG (JSON, written by the NixOS
module) ← ~/.config/deck/config.json. Standard library only.

SPDX-License-Identifier: GPL-2.0-or-later
"""

import argparse
import collections
import faulthandler
import glob
import html
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import threading
import time
import urllib.parse
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

VERSION = "0.1.0"
STARTED = time.time()

DEFAULTS = {
    "port": 47657,
    "phpstorm": {
        "bin": "phpstorm",
        "recent_projects": "~/.config/JetBrains/PhpStorm*/options/recentProjects.xml",
    },
    "git": {
        "interval": 5,          # seconds between status refreshes
        "fetch": True,          # git fetch the active project …
        "fetch_interval": 600,  # … this often
        "max_files": 80,        # files listed per bucket
    },
    "gulp": {
        "node": "",             # empty: `node` from PATH (PhpStorm uses the system node)
        "task": "default",      # gulp task when the theme has a gulpfile
        "npm_scripts": ["watch", "dev", "develop", "start"],  # else: first of these package.json scripts
        # auto: run npm scripts inside the project's Lando node service when its
        # node major differs from the host's (webpack 4 themes on node:14);
        # always / never force it. Gulp always runs on the host.
        "lando": "auto",
        "commands": {},         # per-project override: {"<substring of project path>": {"cwd": "web/themes/custom/x", "command": ["npm", "run", "watch"]}}
        "auto_start": True,     # start the watcher when a project becomes active
        "stop_others": False,   # stop watchers of other projects when switching
        "buffer": 400,          # lines kept per watcher
    },
}

CONFIG_DIR = Path(os.environ.get("DECK_CONFIG_DIR", "~/.config/deck")).expanduser()


def log(*parts):
    print(time.strftime("%H:%M:%S"), *parts, file=sys.stderr, flush=True)


def deep_merge(base, extra):
    out = dict(base)
    for key, value in (extra or {}).items():
        if isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = deep_merge(out[key], value)
        else:
            out[key] = value
    return out


def load_config():
    cfg = DEFAULTS
    for candidate in (os.environ.get("DECK_CONFIG"), CONFIG_DIR / "config.json"):
        if not candidate:
            continue
        path = Path(candidate).expanduser()
        if path.is_file():
            try:
                cfg = deep_merge(cfg, json.loads(path.read_text()))
            except (OSError, ValueError) as exc:
                log(f"config {path}: {exc}")
    return cfg


def run(cmd, cwd=None, timeout=30, env=None, text=True):
    """Run a command; returns (returncode, stdout, stderr), never raises."""
    merged = dict(os.environ)
    merged.setdefault("GIT_TERMINAL_PROMPT", "0")
    if env:
        merged.update(env)
    try:
        proc = subprocess.run(
            cmd, cwd=cwd, timeout=timeout, env=merged, text=text,
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        return proc.returncode, proc.stdout, proc.stderr
    except subprocess.TimeoutExpired:
        return 124, "", f"timed out after {timeout}s: {shlex.join(cmd)}"
    except OSError as exc:
        return 127, "", str(exc)


def now_iso(ts=None):
    return time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(ts))


# Where a program lives when PATH is a systemd unit's minimal one.
FALLBACK_BIN_DIRS = ("/run/wrappers/bin", "/run/current-system/sw/bin",
                     os.path.expanduser("~/.nix-profile/bin"), os.path.expanduser("~/.config/node/bin"),
                     os.path.expanduser("~/.local/bin"), os.path.expanduser("~/.lando/bin"), "/usr/local/bin", "/usr/bin")


def find_bin(name):
    """`name` as given if it is a path to an executable, else PATH, else the usual NixOS places."""
    if not name:
        return None
    if os.path.sep in name:
        return name if os.access(name, os.X_OK) else None
    found = shutil.which(name)
    if found:
        return found
    for directory in FALLBACK_BIN_DIRS:
        candidate = os.path.join(directory, name)
        if os.access(candidate, os.X_OK):
            return candidate
    return None


# --------------------------------------------------------------------------
# Active project
# --------------------------------------------------------------------------

CAPTION_PATH = re.compile(r"\[(~?/[^\]]+)\]")


def parse_caption(caption):
    """'CHI: Castle Hill Inn [~/Repository/x] – file.php' → (path, title)."""
    match = CAPTION_PATH.search(caption or "")
    if not match:
        return None, None
    path = os.path.expanduser(match.group(1))
    title = caption[: match.start()].strip().rstrip("-–—").strip()
    return path, title or os.path.basename(path)


class ProjectTracker:
    def __init__(self, cfg):
        self.cfg = cfg
        self._lock = threading.Lock()
        self.path = None
        self.title = None
        self.source = None
        self.changed_at = None
        self.listeners = []

    def snapshot(self):
        with self._lock:
            return {
                "path": self.path,
                "short": self.path.replace(str(Path.home()), "~", 1) if self.path else None,
                "name": os.path.basename(self.path) if self.path else None,
                "title": self.title,
                "source": self.source,
                "changed_at": self.changed_at,
            }

    def report(self, path, title=None, active=True, source="phpstorm"):
        if not path:
            return self.snapshot()
        path = os.path.expanduser(path).rstrip("/")
        if not os.path.isdir(path):
            return self.snapshot()
        changed = False
        with self._lock:
            # A background PhpStorm window never displaces the active project.
            # (No self.snapshot() in here: the lock is not reentrant.)
            if active or not self.path or self.path == path:
                changed = path != self.path
                self.path, self.title, self.source = path, title or os.path.basename(path), source
                if changed:
                    self.changed_at = now_iso()
        if changed:
            log(f"project → {path} ({source})")
            for listener in self.listeners:
                try:
                    listener(path)
                except Exception as exc:  # noqa: BLE001 — listeners must not kill the tracker
                    log(f"listener error: {exc}")
        return self.snapshot()

    def seed_from_recent_projects(self):
        """Startup fallback: the PhpStorm project activated most recently."""
        files = sorted(glob.glob(os.path.expanduser(self.cfg["phpstorm"]["recent_projects"])),
                       key=lambda f: os.path.getmtime(f), reverse=True)
        if not files:
            return
        try:
            root = ET.parse(files[0]).getroot()
        except (ET.ParseError, OSError) as exc:
            log(f"recentProjects.xml: {exc}")
            return
        best = (0, None, None)
        for entry in root.iter("entry"):
            key = entry.get("key", "")
            info = entry.find("./value/RecentProjectMetaInfo")
            if info is None or info.get("hidden") == "true":
                continue
            stamp = info.find("./option[@name='activationTimestamp']")
            try:
                when = int(stamp.get("value")) if stamp is not None else 0
            except ValueError:
                when = 0
            path = key.replace("$USER_HOME$", str(Path.home()))
            if when > best[0] and os.path.isdir(path):
                title = (info.get("frameTitle") or "").split(" [")[0].strip()
                best = (when, path, title)
        if best[1]:
            self.report(best[1], best[2], source="recent")


# --------------------------------------------------------------------------
# Git
# --------------------------------------------------------------------------

STATUS_WORDS = {
    "M": "modified", "A": "added", "D": "deleted", "R": "renamed",
    "C": "copied", "T": "typechange", "U": "unmerged",
}


def remote_web_url(remote):
    if not remote:
        return None
    match = re.match(r"^(?:git@|ssh://git@)?github\.com[^:/]*[:/]([^/]+)/([^/]+?)(?:\.git)?/?$", remote)
    if match:
        return f"https://github.com/{match.group(1)}/{match.group(2)}"
    match = re.match(r"^https?://github\.com/([^/]+)/([^/]+?)(?:\.git)?/?$", remote)
    if match:
        return f"https://github.com/{match.group(1)}/{match.group(2)}"
    match = re.match(r"^(?:git@|ssh://git@)?(gitlab\.com|bitbucket\.org)[:/]([^/]+)/([^/]+?)(?:\.git)?/?$", remote)
    if match:
        return f"https://{match.group(1)}/{match.group(2)}/{match.group(3)}"
    return None


class GitPoller(threading.Thread):
    def __init__(self, cfg, tracker, ide):
        super().__init__(name="git", daemon=True)
        self.cfg = cfg["git"]
        self.tracker = tracker
        self.ide = ide
        self.wake = threading.Event()
        self.fetch_now = threading.Event()
        self._lock = threading.Lock()
        self.state = {"available": False, "project": None}
        self._fetched = {}
        tracker.listeners.append(lambda _path: self.wake.set())

    def snapshot(self):
        with self._lock:
            return dict(self.state)

    def run(self):
        while True:
            asleep = self.ide.project_open() is False
            try:
                self.collect(fetch=not asleep)
            except Exception as exc:  # noqa: BLE001
                log(f"git: {exc}")
            self.wake.wait(60 if asleep else self.cfg["interval"])
            self.wake.clear()

    def collect(self, fetch=True):
        project = self.tracker.snapshot()
        path = project["path"]
        base = {"project": project, "updated_at": now_iso()}
        if not path:
            with self._lock:
                self.state = {**base, "available": False, "error": "No PhpStorm project yet"}
            return
        code, top, _ = run(["git", "-C", path, "rev-parse", "--show-toplevel"], timeout=10)
        if code != 0:
            with self._lock:
                self.state = {**base, "available": False, "error": "Not a git repository"}
            return
        top = top.strip()

        if fetch and self.cfg["fetch"] and (self.fetch_now.is_set()
                                  or time.time() - self._fetched.get(top, 0) > self.cfg["fetch_interval"]):
            self.fetch_now.clear()
            self._fetched[top] = time.time()
            fcode, _, ferr = run(["git", "-C", top, "fetch", "--quiet"], timeout=90,
                                 env={"GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=15"})
            if fcode != 0:
                log(f"git fetch {top}: {ferr.strip().splitlines()[-1] if ferr.strip() else fcode}")

        code, out, err = run(["git", "-C", top, "status", "--porcelain=v2", "--branch"], timeout=30)
        if code != 0:
            with self._lock:
                self.state = {**base, "available": False, "error": err.strip() or "git status failed"}
            return

        info = {
            "branch": None, "upstream": None, "ahead": 0, "behind": 0, "detached": False, "oid": None,
            "staged": [], "unstaged": [], "untracked": [], "conflicts": [],
        }
        counts = {"staged": 0, "unstaged": 0, "untracked": 0, "conflicts": 0}
        limit = self.cfg["max_files"]

        def add(bucket, item):
            counts[bucket] += 1
            if len(info[bucket]) < limit:
                info[bucket].append(item)

        for line in out.splitlines():
            if line.startswith("# branch.oid "):
                info["oid"] = line[13:]
            elif line.startswith("# branch.head "):
                head = line[14:]
                info["detached"] = head == "(detached)"
                info["branch"] = None if info["detached"] else head
            elif line.startswith("# branch.upstream "):
                info["upstream"] = line[18:]
            elif line.startswith("# branch.ab "):
                match = re.match(r"# branch\.ab \+(\d+) -(\d+)", line)
                if match:
                    info["ahead"], info["behind"] = int(match.group(1)), int(match.group(2))
            elif line[:2] in ("1 ", "2 "):
                parts = line.split(" ", 8 if line[0] == "1" else 9)
                xy = parts[1]
                rest = parts[-1]
                if line[0] == "2":
                    rest = rest.split("\t")[0]
                if xy[0] != ".":
                    add("staged", {"path": rest, "status": xy[0], "label": STATUS_WORDS.get(xy[0], xy[0])})
                if xy[1] != ".":
                    add("unstaged", {"path": rest, "status": xy[1], "label": STATUS_WORDS.get(xy[1], xy[1])})
            elif line.startswith("u "):
                parts = line.split(" ", 10)
                add("conflicts", {"path": parts[-1], "status": "U", "label": "conflict"})
            elif line.startswith("? "):
                add("untracked", {"path": line[2:], "status": "?", "label": "untracked"})

        code, out, _ = run(["git", "-C", top, "log", "-1", "--format=%h%x01%s%x01%cr%x01%an%x01%ct"], timeout=10)
        last = None
        if code == 0 and out.strip():
            fields = out.strip().split("\x01")
            if len(fields) == 5:
                last = {"hash": fields[0], "subject": fields[1], "when": fields[2],
                        "author": fields[3], "time": int(fields[4])}

        code, out, _ = run(["git", "-C", top, "rev-list", "--walk-reflogs", "--count", "refs/stash"], timeout=10)
        stashes = int(out.strip()) if code == 0 and out.strip().isdigit() else 0

        _, remote, _ = run(["git", "-C", top, "remote", "get-url", "origin"], timeout=10)
        remote = remote.strip() or None

        with self._lock:
            self.state = {
                **base,
                "available": True,
                "root": top,
                **info,
                "counts": counts,
                "dirty": any(counts.values()),
                "last_commit": last,
                "stashes": stashes,
                "remote": remote,
                "web_url": remote_web_url(remote),
                "fetched_at": now_iso(self._fetched[top]) if top in self._fetched else None,
                "fetch_enabled": self.cfg["fetch"],
            }


# --------------------------------------------------------------------------
# Gulp
# --------------------------------------------------------------------------

ANSI_RE = re.compile(r"\x1b\[([0-9;]*)m|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-9;?]*[A-Za-z]|\x1b[()][AB012]")

ANSI_16 = {
    30: "#8b8b96", 31: "#ff6b6b", 32: "#5be39a", 33: "#f5c451", 34: "#6ea8fe", 35: "#d58cff",
    36: "#5fd7e5", 37: "#e8e8ee", 90: "#8b8b96", 91: "#ff8585", 92: "#7ff0b1", 93: "#ffd56b",
    94: "#8fbcff", 95: "#e4a7ff", 96: "#86e5ef", 97: "#ffffff",
}


def xterm256(index):
    if index < 16:
        return ANSI_16.get(30 + index if index < 8 else 90 + index - 8, "#e8e8ee")
    if index < 232:
        index -= 16
        r, g, b = index // 36, (index // 6) % 6, index % 6
        return "#%02x%02x%02x" % tuple(0 if v == 0 else 55 + v * 40 for v in (r, g, b))
    grey = 8 + (index - 232) * 10
    return "#%02x%02x%02x" % (grey, grey, grey)


def ansi_to_html(text):
    """Minimal SGR → Qt rich text (font color, b, i, u). Everything else is dropped."""
    out, pos = [], 0
    color, bold, italic, underline = None, False, False, False
    open_tags = []

    def close():
        while open_tags:
            out.append(open_tags.pop())

    def reopen():
        if color:
            out.append(f'<font color="{color}">')
            open_tags.append("</font>")
        if bold:
            out.append("<b>")
            open_tags.append("</b>")
        if italic:
            out.append("<i>")
            open_tags.append("</i>")
        if underline:
            out.append("<u>")
            open_tags.append("</u>")

    for match in ANSI_RE.finditer(text):
        if match.start() > pos:
            out.append(html.escape(text[pos:match.start()]))
        pos = match.end()
        if match.group(1) is None:
            continue
        codes = [int(c) if c else 0 for c in match.group(1).split(";")] or [0]
        i = 0
        while i < len(codes):
            code = codes[i]
            if code == 0:
                color, bold, italic, underline = None, False, False, False
            elif code == 1:
                bold = True
            elif code == 2:
                color = color or "#9a9aa5"
            elif code == 3:
                italic = True
            elif code == 4:
                underline = True
            elif code in (22, 23, 24):
                bold = bold and code != 22
                italic = italic and code != 23
                underline = underline and code != 24
            elif code == 39:
                color = None
            elif code in ANSI_16:
                color = ANSI_16[code]
            elif code == 38 and i + 1 < len(codes):
                if codes[i + 1] == 5 and i + 2 < len(codes):
                    color = xterm256(codes[i + 2])
                    i += 2
                elif codes[i + 1] == 2 and i + 4 < len(codes):
                    color = "#%02x%02x%02x" % tuple(min(255, max(0, v)) for v in codes[i + 2:i + 5])
                    i += 4
            elif code == 48 and i + 1 < len(codes):
                i += 2 if codes[i + 1] == 5 else 4 if codes[i + 1] == 2 else 0
            i += 1
        close()
        reopen()
    if pos < len(text):
        out.append(html.escape(text[pos:]))
    close()
    return "".join(out)


GULP_STARTING = re.compile(r"Starting '([^']+)'")
GULP_FINISHED = re.compile(r"Finished '([^']+)' after (.+?)\s*$")
GULP_ERRORED = re.compile(r"'([^']+)' errored after")
GULP_ERROR_MARK = re.compile(r"(Error in plugin|\bError\b|SassError|TypeError|ReferenceError|SyntaxError|ENOENT|✖\s+\d+\s+problems?"
                             r"|^ERROR in |Module build failed|compiled with \d+ errors?|Failed to compile)")
GULP_WARN_MARK = re.compile(r"(warning|✖|deprecat)", re.IGNORECASE)
# webpack 5 / webpack 4 stats / Babel: a build just finished (no "Starting" line precedes it).
BUILD_DONE = re.compile(r"(?:webpack(?: \S+)? compiled (?:successfully|with \d+ (?:errors?|warnings?)) in (\d+) ?ms"
                        r"|^Time: (\d+)ms"
                        r"|Successfully compiled \d+ files? with Babel \((\d+)ms\))")
BUILD_TOOL = re.compile(r"(webpack|Babel)", re.IGNORECASE)


GULPFILE_NAMES = ("gulpfile.js", "gulpfile.mjs", "gulpfile.cjs", "gulpfile.babel.js", "Gulpfile.js")
THEME_DIRS = ("web/themes/custom/*", "themes/custom/*", "docroot/themes/custom/*", ".")


def _prefer_theme(paths, project):
    """Several candidate themes: the one named like the project, then 'origin', then the first."""
    name = os.path.basename(project.rstrip("/")).lower()
    def rank(path):
        theme = os.path.basename(os.path.dirname(path)).lower()
        return (0 if theme == name else 1 if theme == "origin" else 2, path)
    return sorted(paths, key=rank)[0]


def resolve_runner(project, cfg):
    """What runs the theme's watch: a dict with kind (gulp | npm | custom), cwd,
    the command (a list; "node"/"npm" resolved at start), a label, the theme
    name and the file it was found by — or None."""
    task = cfg["task"]
    # 0. explicit override from the config
    for needle, spec in (cfg.get("commands") or {}).items():
        if needle and needle in project and spec.get("command"):
            cwd = os.path.join(project, spec.get("cwd", "."))
            return {"kind": "custom", "cwd": cwd, "command": list(spec["command"]),
                    "label": " ".join(spec["command"]), "theme": os.path.basename(cwd.rstrip("/")),
                    "watch_file": os.path.join(cwd, "package.json")}
    # 1. PhpStorm run configurations (gulp, then npm)
    workspace = Path(project) / ".idea" / "workspace.xml"
    if workspace.is_file():
        try:
            root = ET.parse(workspace).getroot()
            gulp_confs, npm_confs = [], []
            for conf in root.iterfind("./component[@name='RunManager']/configuration"):
                kind = conf.get("type")
                if kind == "js.build_tools.gulp":
                    gulpfile = (conf.findtext("gulpfile") or "").replace("$PROJECT_DIR$", project)
                    tasks = [t.text for t in conf.iterfind("./tasks/task")]
                    if os.path.isfile(gulpfile):
                        gulp_confs.append((0 if task in tasks else 1, gulpfile, (tasks or [task])[0]))
                elif kind == "js.build_tools.npm":
                    pkg = conf.find("package-json")
                    pkg = (pkg.get("value") if pkg is not None else "").replace("$PROJECT_DIR$", project)
                    scripts = [sc.get("value") for sc in conf.iterfind("./scripts/script")]
                    if os.path.isfile(pkg) and scripts:
                        wanted = [sc for sc in scripts if sc in cfg["npm_scripts"]]
                        npm_confs.append((0 if wanted else 1, pkg, (wanted or scripts)[0]))
            if gulp_confs:
                _, gulpfile, chosen = sorted(gulp_confs)[0]
                return _gulp_runner(gulpfile, task if task in [chosen, task] else chosen)
            if npm_confs:
                _, pkg, script = sorted(npm_confs)[0]
                return lando_wrap(_npm_runner(pkg, script), cfg, project)
        except ET.ParseError as exc:
            log(f"workspace.xml {project}: {exc}")
    # 2. a gulpfile in a theme
    for theme_dir in THEME_DIRS:
        matches = []
        for name in GULPFILE_NAMES:
            matches += glob.glob(os.path.join(project, theme_dir, name))
        if matches:
            return _gulp_runner(_prefer_theme(sorted(set(matches)), project), task)
    # 3. a package.json with a watch-like script
    for theme_dir in THEME_DIRS:
        candidates = []
        for pkg in sorted(glob.glob(os.path.join(project, theme_dir, "package.json"))):
            try:
                scripts = (json.loads(Path(pkg).read_text()).get("scripts") or {})
            except (OSError, ValueError):
                continue
            script = next((sc for sc in cfg["npm_scripts"] if sc in scripts), None)
            if script:
                candidates.append((pkg, script))
        if candidates:
            pkg = _prefer_theme([c[0] for c in candidates], project)
            return lando_wrap(_npm_runner(pkg, dict(candidates)[pkg]), cfg, project)
    return None


def _gulp_runner(gulpfile, task):
    cwd = os.path.dirname(gulpfile)
    return {"kind": "gulp", "cwd": cwd, "command": ["gulp", "--color", "--gulpfile", gulpfile, task],
            "label": f"gulp {task}", "theme": os.path.basename(cwd), "watch_file": gulpfile}


def _npm_runner(package_json, script):
    cwd = os.path.dirname(package_json)
    return {"kind": "npm", "cwd": cwd, "command": ["npm", "run", script],
            "label": f"npm run {script}", "theme": os.path.basename(cwd), "watch_file": package_json}


_HOST_NODE_MAJOR = None


def host_node_major(cfg):
    global _HOST_NODE_MAJOR
    if _HOST_NODE_MAJOR is None:
        node = find_bin(cfg["node"] or "node")
        code, out, _ = run([node, "--version"], timeout=10) if node else (1, "", "")
        match = re.match(r"v?(\d+)", out.strip()) if code == 0 else None
        _HOST_NODE_MAJOR = int(match.group(1)) if match else 0
    return _HOST_NODE_MAJOR


def find_landofile(project):
    """The nearest .lando.yml at or up to three levels above the project, or None."""
    root = project
    for _ in range(4):
        lando = os.path.join(root, ".lando.yml")
        if os.path.isfile(lando):
            return lando
        parent = os.path.dirname(root)
        if parent == root:
            return None
        root = parent
    return None


def lando_node_service(project):
    """(app name, service name, node major, app root) from the nearest .lando.yml, or None."""
    lando = find_landofile(project)
    if not lando:
        return None
    root = os.path.dirname(lando)
    try:
        text = Path(lando).read_text()
    except OSError:
        return None
    name = re.search(r"^name:\s*['\"]?([^\s'\"]+)", text, re.M)
    service = re.search(r"^  ([A-Za-z0-9_-]+):\s*\n(?:    .*\n)*?    type:\s*node:?(\d+)?", text, re.M)
    if not name or not service:
        return None
    return {"app": name.group(1), "service": service.group(1),
            "node_major": int(service.group(2)) if service.group(2) else 0, "root": root}


def lando_wrap(runner, cfg, project):
    """Turn an npm runner into one that runs inside the project's Lando node
    service: `docker exec -t` in the service container, as the host user, in
    the theme's path under /app."""
    mode = cfg.get("lando", "auto")
    if runner["kind"] != "npm" or mode == "never":
        return runner
    svc = lando_node_service(project)
    if not svc:
        return runner
    if mode == "auto" and (not svc["node_major"] or svc["node_major"] == host_node_major(cfg)):
        return runner
    rel = os.path.relpath(runner["cwd"], svc["root"])
    container = f"{svc['app']}_{svc['service']}_1"
    container_dir = "/app" if rel == "." else f"/app/{rel}"
    script = runner["command"][-1]
    return {
        **runner, "kind": "lando",
        "command": ["docker", "exec", "-t", "-w", container_dir, "-u", f"{os.getuid()}:{os.getgid()}",
                    "-e", "FORCE_COLOR=1", container, "npm", "run", script],
        "label": f"lando npm run {script}",
        "container": container, "container_dir": container_dir, "script": script,
        "app": svc["app"], "node_major": svc["node_major"], "root": svc["root"],
    }


def container_running(container):
    code, out, _ = run(["docker", "inspect", "-f", "{{.State.Running}}", container], timeout=15)
    return code == 0 and out.strip() == "true"


def container_processes(container):
    """[(host pid, ppid, user, args)] from `docker top`, entrypoint chain excluded."""
    code, out, _ = run(["docker", "top", container, "-o", "pid,ppid,user,args"], timeout=15)
    if code != 0:
        return []
    rows = []
    for line in out.splitlines()[1:]:
        parts = line.split(None, 3)
        if len(parts) < 4 or not parts[0].isdigit():
            continue
        pid, ppid, user, args = int(parts[0]), int(parts[1]), parts[2], parts[3]
        if "lando-entrypoint" in args or args.startswith("su root") or args.startswith("tail -f"):
            continue
        rows.append((pid, ppid, user, args))
    return rows


def npm_sessions(container, script):
    """Host pids of every process in `npm run <script>` trees inside the container."""
    rows = container_processes(container)
    pids = {r[0] for r in rows}
    children = {}
    for pid, ppid, _, _ in rows:
        children.setdefault(ppid, []).append(pid)
    roots = [pid for pid, ppid, _, args in rows
             if ppid not in pids and (args == "npm" or args.startswith("npm ") or f"npm run {script}" in args)]
    found = []
    stack = list(roots)
    while stack:
        pid = stack.pop()
        found.append(pid)
        stack.extend(children.get(pid, []))
    return found


class GulpWatcher:
    def __init__(self, cfg, project):
        self.cfg = cfg
        self.project = project
        self.task = cfg["task"]
        self.runner = resolve_runner(project, cfg)
        self.gulpfile = self.runner["watch_file"] if self.runner else None   # the file the runner was found by
        self.cwd = self.runner["cwd"] if self.runner else None
        self.theme = self.runner["theme"] if self.runner else None
        self.label = self.runner["label"] if self.runner else None
        self.proc = None
        self.pgid = None
        self.started_at = None
        self.ended_at = None
        self.exit_code = None
        self.stopped_by_user = False
        self.lando_paused = False  # stopped for `lando stop`; resumes after the next `lando start`
        self.phase = "idle"      # idle | compiling
        self.cycle_error = False
        self.error = None        # {"at", "task", "lines"}
        self.error_capture = 0
        self.warnings = 0
        self.last_event = None   # {"kind", "task", "duration", "at"}
        self.message = None
        self.seq = 0
        self.lines = collections.deque(maxlen=cfg["buffer"])
        self.lock = threading.Lock()
        self.command = None

    # -- process ------------------------------------------------------------

    def _resolve_command(self):
        """The runner's command with real binaries: gulp through the theme's own
        node_modules (what PhpStorm's run configuration does), npm from PATH or
        the usual user locations."""
        node = find_bin(self.cfg["node"] or "node")
        if not node:
            return None, "node not found — set gulp.node in ~/.config/deck/config.json"
        if not os.path.isdir(os.path.join(self.cwd, "node_modules")):
            where = f"`lando npm install` in {self.theme}" if self.runner["kind"] == "lando" else f"npm/yarn install in {self.theme}"
            return None, f"node_modules missing — run {where}"
        head, rest = self.runner["command"][0], self.runner["command"][1:]
        if head == "gulp":
            gulp_js = os.path.join(self.cwd, "node_modules", "gulp", "bin", "gulp.js")
            gulp_bin = os.path.join(self.cwd, "node_modules", ".bin", "gulp")
            if os.path.exists(gulp_js):
                return [node, gulp_js, *rest], None
            if os.path.exists(gulp_bin):
                return [gulp_bin, *rest], None
            if find_bin("gulp"):
                return [find_bin("gulp"), *rest], None
            return None, f"gulp is not installed in {self.theme} — run npm/yarn install there"
        if head == "docker":   # lando runner
            docker = find_bin("docker")
            if not docker:
                return None, "docker not found"
            if not container_running(self.runner["container"]):
                return None, f"Lando app {self.runner['app']} is not running — `lando start` it first"
            return [docker, *rest], None
        if head in ("npm", "yarn", "pnpm", "npx"):
            tool = find_bin(head)
            if not tool:
                return None, f"{head} not found — set gulp.commands or put it on the agent's PATH"
            return [tool, *rest], None
        tool = find_bin(head)
        return ([tool, *rest], None) if tool else (None, f"{head} not found")

    def start(self):
        with self.lock:
            if self.running:
                return True
            if not self.runner:
                self.message = "No watcher in this project (no theme gulpfile or package.json watch/dev script)"
                return False
            cmd, error = self._resolve_command()
            if error:
                self.message = error
                return False
            env = dict(os.environ, FORCE_COLOR="1", DECK_AGENT_GULP="1", TERM="xterm-256color")
            env.pop("NODE_OPTIONS", None)
            env["PATH"] = os.pathsep.join([os.path.join(self.cwd, "node_modules", ".bin"),
                                          os.path.dirname(cmd[0]), env.get("PATH", "")])
            try:
                self.proc = subprocess.Popen(
                    cmd, cwd=self.cwd, env=env, start_new_session=True,
                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                )
            except OSError as exc:
                self.message = f"Could not start gulp: {exc}"
                return False
            self.pgid = os.getpgid(self.proc.pid)
            self.command = shlex.join(cmd)
            self.started_at = time.time()
            self.ended_at = self.exit_code = None
            self.stopped_by_user = False
            self.phase, self.cycle_error, self.error, self.warnings = "idle", False, None, 0
            self.message = None
            short_dir = self.cwd.replace(str(Path.home()), "~", 1)
            self._append(f"$ {self.label}  ({short_dir})", meta=True)
            threading.Thread(target=self._reader, name=f"gulp:{self.theme}", daemon=True).start()
            log(f"gulp start [{self.project}] {self.command}")
            return True

    def stop(self, by_user=True):
        with self.lock:
            if not self.running:
                return
            self.stopped_by_user = by_user
            pgid, proc = self.pgid, self.proc
        try:
            os.killpg(pgid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        if self.runner and self.runner["kind"] == "lando":
            self._stop_in_container()

    def _stop_in_container(self):
        """`docker exec` leaves its processes running when the client dies; they
        run as the host user and are visible here, so signal them directly."""
        pids = []
        for sig, wait in ((signal.SIGTERM, 3), (signal.SIGKILL, 0)):
            pids = npm_sessions(self.runner["container"], self.runner["script"])
            if not pids:
                return
            for pid in pids:
                try:
                    os.kill(pid, sig)
                except (ProcessLookupError, PermissionError):
                    pass
            time.sleep(wait)
        log(f"gulp [{self.project}]: stopped {len(pids)} container processes")

    @property
    def running(self):
        return self.proc is not None and self.proc.poll() is None

    def _reader(self):
        proc = self.proc
        buffer = b""
        while True:
            chunk = proc.stdout.read1(65536) if hasattr(proc.stdout, "read1") else proc.stdout.read(1)
            if not chunk:
                break
            buffer += chunk
            while True:
                cut = -1
                for sep in (b"\n", b"\r"):
                    idx = buffer.find(sep)
                    if idx != -1 and (cut == -1 or idx < cut):
                        cut = idx
                if cut == -1:
                    break
                raw, buffer = buffer[:cut], buffer[cut + 1:]
                self._ingest(raw.decode("utf-8", "replace"))
        if buffer.strip():
            self._ingest(buffer.decode("utf-8", "replace"))
        code = proc.wait()
        with self.lock:
            self.exit_code = code
            self.ended_at = time.time()
            self.phase = "idle"
            self._append(f"[gulp exited with code {code}]", meta=True)
        log(f"gulp exit [{self.project}] code {code}")

    # -- output -------------------------------------------------------------

    def _append(self, text, meta=False, html_text=None):
        self.seq += 1
        self.lines.append({
            "seq": self.seq, "t": time.time(), "text": text,
            "html": html_text if html_text is not None else (f'<i><font color="#8b8b96">{html.escape(text)}</font></i>' if meta else html.escape(text)),
        })

    def _ingest(self, line):
        line = line.rstrip()
        if not line:
            return
        plain = ANSI_RE.sub("", line)
        with self.lock:
            self._append(plain, html_text=ansi_to_html(line))
            stamp = time.time()
            match = GULP_STARTING.search(plain)
            if match:
                task = match.group(1)
                if task not in (self.task, "watch"):
                    self.phase = "compiling"
                    self.cycle_error = False
                    self.warnings = 0
                self.last_event = {"kind": "starting", "task": task, "duration": None, "at": stamp}
                self.error_capture = 0
                return
            match = GULP_FINISHED.search(plain)
            if match:
                task = match.group(1)
                if task not in (self.task, "watch"):
                    self.phase = "idle"
                    if not self.cycle_error:
                        self.error = None
                self.last_event = {"kind": "finished", "task": task, "duration": match.group(2), "at": stamp}
                self.error_capture = 0
                return
            match = BUILD_DONE.search(plain)
            if match:
                tool = BUILD_TOOL.search(plain)
                took = next((g for g in match.groups() if g), None)
                self.phase = "idle"
                if not self.cycle_error:
                    self.error = None
                self.cycle_error = False      # no "Starting" line for these tools: each build is a cycle
                self.last_event = {"kind": "finished", "task": tool.group(1).lower() if tool else "build",
                                   "duration": f"{took} ms" if took else None, "at": stamp}
                self.error_capture = 0
                return
            match = GULP_ERRORED.search(plain)
            if match or GULP_ERROR_MARK.search(plain):
                if not self.cycle_error:
                    self.error = {"at": stamp, "task": (self.last_event or {}).get("task"), "lines": []}
                self.cycle_error = True
                self.error_capture = 8
            if self.error_capture > 0 and self.error is not None:
                if len(self.error["lines"]) < 12 and not re.match(r"^\s*at\s", plain):   # no stack frames
                    self.error["lines"].append(plain.strip())
                self.error_capture -= 1
            elif GULP_WARN_MARK.search(plain):
                self.warnings += 1

    def external_pid(self):
        """A watcher for this theme that is not ours (PhpStorm's Run window, a
        terminal): gulp by its gulpfile argument, anything else by a node
        process whose working directory is the theme."""
        if not self.runner:
            return None
        if self.runner["kind"] == "lando":
            if not container_running(self.runner["container"]):
                return None
            sessions = npm_sessions(self.runner["container"], self.runner["script"])
            return sessions[0] if sessions else None
        needle = self.gulpfile.encode() if self.runner["kind"] == "gulp" else None
        for entry in os.scandir("/proc"):
            if not entry.name.isdigit():
                continue
            try:
                with open(f"/proc/{entry.name}/cmdline", "rb") as fh:
                    cmdline = fh.read()
                if needle is not None:
                    if b"gulp" not in cmdline or needle not in cmdline:
                        continue
                else:
                    argv0 = cmdline.split(b"\0", 1)[0]
                    if not argv0.endswith((b"/node", b"node")) and b"npm" not in argv0:
                        continue
                    if os.readlink(f"/proc/{entry.name}/cwd") != self.cwd:
                        continue
                with open(f"/proc/{entry.name}/environ", "rb") as fh:
                    if b"DECK_AGENT_GULP=1" in fh.read():
                        continue
                return int(entry.name)
            except OSError:
                continue
        return None

    def snapshot(self, since=0, external_pid=None):
        with self.lock:
            running = self.running
            if running:
                if self.error:
                    state = "error"
                elif self.phase == "compiling":
                    state = "compiling"
                else:
                    state = "watching"
            elif external_pid:
                state = "external"
            elif self.exit_code is not None and not self.stopped_by_user:
                state = "exited"
            elif not self.gulpfile:
                state = "missing"
            else:
                state = "stopped"
            if since <= 0:
                lines = list(self.lines)
            else:
                lines = [l for l in self.lines if l["seq"] > since]
            return {
                "project": {"path": self.project, "name": os.path.basename(self.project),
                            "short": self.project.replace(str(Path.home()), "~", 1)},
                "available": self.runner is not None,
                "runner": self.runner["kind"] if self.runner else None,
                "label": self.label,
                "container": self.runner.get("container") if self.runner else None,
                "node_major": self.runner.get("node_major") if self.runner else None,
                "gulpfile": self.gulpfile,
                "cwd": self.cwd,
                "theme": self.theme,
                "task": self.task,
                "command": self.command,
                "state": state,
                "pid": self.proc.pid if running else None,
                "external_pid": external_pid,
                "started_at": now_iso(self.started_at) if self.started_at else None,
                "ended_at": now_iso(self.ended_at) if self.ended_at else None,
                "exit_code": self.exit_code,
                "last_event": self.last_event,
                "error": self.error,
                "warnings": self.warnings,
                "message": self.message,
                "seq": self.seq,
                "first_seq": self.lines[0]["seq"] if self.lines else 0,
                "lines": lines,
            }

    def clear(self):
        with self.lock:
            self.lines.clear()


class GulpManager:
    def __init__(self, cfg, tracker):
        self.cfg = cfg["gulp"]
        self.tracker = tracker
        self.watchers = {}
        self.lock = threading.Lock()
        self._external_cache = {}
        tracker.listeners.append(self.on_project)

    def watcher(self, project, create=True):
        with self.lock:
            watcher = self.watchers.get(project)
            if watcher is None and create and project:
                watcher = GulpWatcher(self.cfg, project)
                self.watchers[project] = watcher
            return watcher

    def on_project(self, project):
        watcher = self.watcher(project)
        if self.cfg["stop_others"]:
            for other, w in list(self.watchers.items()):
                if other != project and w.running:
                    w.stop()
        if self.cfg["auto_start"] and watcher and watcher.runner and not watcher.running \
                and not watcher.stopped_by_user:
            def maybe_start():
                if watcher.runner["kind"] == "lando" and not container_running(watcher.runner["container"]):
                    watcher.message = f"Lando app {watcher.runner['app']} is not running — `lando start` it, then press Start"
                    return
                if not watcher.external_pid():
                    watcher.start()
            threading.Thread(target=maybe_start, daemon=True).start()

    def _external(self, watcher):
        cached = self._external_cache.get(watcher.project)
        if cached and time.time() - cached[0] < 5:
            return cached[1]
        pid = None if watcher.running else watcher.external_pid()
        self._external_cache[watcher.project] = (time.time(), pid)
        return pid

    def snapshot(self, project=None, since=0):
        project = project or self.tracker.snapshot()["path"]
        if not project:
            return {"available": False, "state": "missing", "message": "No PhpStorm project yet", "lines": [], "seq": 0}
        watcher = self.watcher(project)
        data = watcher.snapshot(since, external_pid=self._external(watcher))
        data["others"] = [
            {"path": p, "name": os.path.basename(p), "theme": w.theme, "running": w.running}
            for p, w in self.watchers.items() if p != project and w.running
        ]
        data["settings"] = {"auto_start": self.cfg["auto_start"], "stop_others": self.cfg["stop_others"]}
        return data

    def action(self, verb, project=None):
        project = project or self.tracker.snapshot()["path"]
        if not project:
            return {"ok": False, "error": "No active project"}
        watcher = self.watcher(project)
        if verb == "start":
            watcher.stopped_by_user = False
            ok = watcher.start()
        elif verb == "stop":
            watcher.stop()
            ok = True
        elif verb == "restart":
            watcher.stop()
            watcher.stopped_by_user = False
            ok = watcher.start()
        elif verb == "clear":
            watcher.clear()
            ok = True
        else:
            return {"ok": False, "error": f"unknown action {verb}"}
        return {"ok": ok, "message": watcher.message, "state": watcher.snapshot(since=watcher.seq)["state"]}

    def stop_all(self):
        for watcher in list(self.watchers.values()):
            watcher.stop(by_user=False)

    def _lando_watchers(self, root):
        return [w for w in list(self.watchers.values())
                if w.runner and w.runner["kind"] == "lando" and w.runner.get("root") == root]

    def lando_stopping(self, root):
        """Before `lando stop`: end the watchers running in its node container,
        as a pause rather than a user stop, so the next start resumes them."""
        for watcher in self._lando_watchers(root):
            if watcher.running:
                watcher.stop()
                watcher.lando_paused = True
                watcher.message = f"Lando app {watcher.runner['app']} stopped — the watcher resumes when the Git card starts it again"

    def lando_started(self, root):
        """After `lando start`: start the watchers that were waiting for the container."""
        for watcher in self._lando_watchers(root):
            resume = watcher.lando_paused or (self.cfg["auto_start"] and not watcher.stopped_by_user)
            watcher.lando_paused = False
            if resume and not watcher.running and not watcher.external_pid():
                watcher.stopped_by_user = False
                watcher.start()


# --------------------------------------------------------------------------
# Lando
# --------------------------------------------------------------------------

def lando_urls(container_ids):
    """Proxy URLs of the app, from the traefik router rules on its containers;
    https where the router terminates TLS, the web services' URLs first."""
    code, out, _ = run(["docker", "inspect", "--format", "{{json .Config.Labels}}", *container_ids], timeout=15)
    if code != 0:
        return []
    found = {}
    for line in out.splitlines():
        try:
            labels = json.loads(line) or {}
        except ValueError:
            continue
        service = labels.get("com.docker.compose.service", "")
        rank = 0 if service == "appserver_nginx" else 1 if service == "appserver" else 2
        for key, rule in labels.items():
            match = re.fullmatch(r"traefik\.http\.routers\.([^.]+)\.rule", key)
            if not match:
                continue
            tls = labels.get(f"traefik.http.routers.{match.group(1)}.tls") == "true"
            for host in re.findall(r"`([^`]+)`", rule):
                if host.startswith("/") or "." not in host or any(c in host for c in "{}*"):
                    continue
                url = ("https://" if tls else "http://") + host
                if host not in found or (tls and found[host][1].startswith("http:")):
                    found[host] = (rank, url)
    return [url for _, url in sorted(found.values())]


class LandoManager:
    """Whether the active project's Lando app is up, and `lando start` /
    `lando stop` for it in the background. Status comes from `docker ps` on
    the io.lando.root label every Lando container carries — milliseconds,
    where `lando list` takes seconds."""

    STATUS_TTL = 3

    def __init__(self, gulp):
        self.gulp = gulp
        self.lock = threading.Lock()
        self.jobs = {}          # app root → the last start/stop
        self._status = {}       # app root → (time, status)
        self._urls = {}         # app root → (container ids, urls)
        self.listeners = []     # called with the app root when a job ends

    @staticmethod
    def app_for(project):
        lando = find_landofile(project) if project else None
        if not lando:
            return None
        try:
            name = re.search(r"^name:\s*['\"]?([^\s'\"]+)", Path(lando).read_text(), re.M)
        except OSError:
            name = None
        # Lando labels containers with the real path of the directory it ran in.
        root = os.path.realpath(os.path.dirname(lando))
        return {"root": root, "app": name.group(1) if name else os.path.basename(root)}

    def status(self, root):
        cached = self._status.get(root)
        if cached and time.time() - cached[0] < self.STATUS_TTL:
            return cached[1]
        code, out, err = run(["docker", "ps", "-a", "--filter", f"label=io.lando.root={root}",
                              "--format", "{{.ID}}\t{{.State}}"], timeout=15)
        if code != 0:
            status = {"state": "unknown", "running": 0, "total": 0, "url": None,
                      "error": (err.strip().splitlines() or ["docker ps failed"])[-1]}
        else:
            rows = [line.split("\t") for line in out.splitlines() if "\t" in line]
            up = sorted(cid for cid, state in rows if state == "running")
            if not rows:
                state = "missing"
            elif len(up) == len(rows):
                state = "running"
            elif not up:
                state = "stopped"
            else:
                state = "partial"
            urls = []
            if up:
                known = self._urls.get(root)
                if known and known[0] == up:
                    urls = known[1]
                else:
                    urls = lando_urls(up)
                    self._urls[root] = (up, urls)
            status = {"state": state, "running": len(up), "total": len(rows),
                      "url": urls[0] if urls else None, "urls": urls, "error": None}
        self._status[root] = (time.time(), status)
        return status

    def snapshot(self, project):
        app = self.app_for(project)
        if not app:
            return None
        status = self.status(app["root"])
        with self.lock:
            job = self.jobs.get(app["root"])
            job = dict(job, lines=list(job["lines"])) if job else None
        busy = job is not None and job["exit_code"] is None
        state = ("starting" if job["verb"] == "start" else "stopping") if busy else status["state"]
        # A failed job counts until the app reaches the state it was after anyway.
        failed = bool(job) and not busy and job["exit_code"] != 0 \
            and status["state"] != ("running" if job["verb"] == "start" else "stopped")
        return {
            **app, **status, "state": state, "busy": busy, "failed": failed,
            "job": {
                "verb": job["verb"], "exit_code": job["exit_code"],
                "started_at": now_iso(job["started_at"]),
                "ended_at": now_iso(job["ended_at"]) if job["ended_at"] else None,
                "last": job["lines"][-1] if job["lines"] else "",
                "tail": job["lines"][-8:],
            } if job else None,
        }

    def action(self, verb, project):
        if verb not in ("start", "stop"):
            return {"ok": False, "error": f"unknown action {verb}"}
        app = self.app_for(project)
        if not app:
            return {"ok": False, "error": "No .lando.yml in this project"}
        lando = find_bin("lando")
        if not lando:
            return {"ok": False, "error": "lando not found"}
        root = app["root"]
        with self.lock:
            job = self.jobs.get(root)
            if job and job["exit_code"] is None:
                return {"ok": False, "error": f"lando {job['verb']} is still running"}
            job = {"verb": verb, "started_at": time.time(), "ended_at": None, "exit_code": None,
                   "lines": collections.deque(maxlen=60), "proc": None}
            self.jobs[root] = job
        threading.Thread(target=self._run, args=(job, lando, root, app["app"]),
                         name=f"lando:{app['app']}", daemon=True).start()
        return {"ok": True, "state": "starting" if verb == "start" else "stopping"}

    def _run(self, job, lando, root, name):
        verb = job["verb"]
        if verb == "stop":
            self.gulp.lando_stopping(root)
        # lando is a node script (#!/usr/bin/env node) and finds its own docker-compose.
        env = dict(os.environ, NO_COLOR="1", FORCE_COLOR="0")
        env["PATH"] = os.pathsep.join([os.path.dirname(lando), os.path.expanduser("~/.lando/bin"),
                                      env.get("PATH", ""), "/run/current-system/sw/bin"])
        log(f"lando {verb} [{name}] {root}")
        try:
            proc = subprocess.Popen([lando, verb], cwd=root, env=env, start_new_session=True,
                                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        except OSError as exc:
            job["lines"].append(str(exc))
            code = 127
        else:
            job["proc"] = proc
            for raw in proc.stdout:
                # Spinners redraw with \r; keep each frame's text as its own line.
                for part in re.split(r"[\r\n]+", ANSI_RE.sub("", raw.decode("utf-8", "replace"))):
                    part = part.strip()
                    if part and not re.fullmatch(r"[\W_]+", part):
                        with self.lock:
                            job["lines"].append(part)
            code = proc.wait()
        with self.lock:
            job["exit_code"], job["ended_at"] = code, time.time()
            self._status.pop(root, None)
        log(f"lando {verb} [{name}] exited {code}" + (f": {job['lines'][-1]}" if code and job["lines"] else ""))
        if verb == "start" and code == 0:
            self.gulp.lando_started(root)
        for listener in self.listeners:
            listener(root)


# --------------------------------------------------------------------------
# PhpStorm windows
# --------------------------------------------------------------------------

class IdeWindows:
    """The projects open in PhpStorm (every window, reported by the cards). With
    none open the Git and Gulp cards sleep and the git poller slows down."""

    def __init__(self):
        self._lock = threading.Lock()
        self.paths = []
        self.reported = False   # a card has listed PhpStorm's windows
        self.listeners = []

    def update(self, items):
        """Project paths ("/…" or "~/…") or whole captions ("Title [~/…] – file")."""
        paths = set()
        for item in items or []:
            item = str(item or "")
            path = item if item.startswith(("/", "~")) else parse_caption(item)[0]
            if path:
                paths.add(os.path.expanduser(path).rstrip("/"))
        with self._lock:
            changed = sorted(paths) != self.paths or not self.reported
            self.paths, self.reported = sorted(paths), True
        if changed:
            for listener in self.listeners:
                listener()

    def project_open(self):
        """None until a card has reported PhpStorm's windows; else whether any project is open."""
        with self._lock:
            return bool(self.paths) if self.reported else None

    def snapshot(self):
        with self._lock:
            return {"reported": self.reported, "windows": len(self.paths)}


# --------------------------------------------------------------------------
# HTTP
# --------------------------------------------------------------------------

class Agent:
    def __init__(self, cfg):
        self.cfg = cfg
        self.tracker = ProjectTracker(cfg)
        self.ide = IdeWindows()
        self.git = GitPoller(cfg, self.tracker, self.ide)
        self.gulp = GulpManager(cfg, self.tracker)
        self.lando = LandoManager(self.gulp)
        self.ide.listeners.append(lambda: self.git.wake.set())
        self.lando.listeners.append(lambda _root: self.git.wake.set())

    def start(self):
        self.tracker.seed_from_recent_projects()
        self.git.start()

    def health(self):
        return {
            "ok": True, "version": VERSION, "uptime": int(time.time() - STARTED), "port": self.cfg["port"],
            "project": self.tracker.snapshot(), "ide": self.ide.snapshot(),
            "node": find_bin(self.cfg["gulp"]["node"] or "node"),
            "phpstorm": find_bin(self.cfg["phpstorm"]["bin"]),
            "path": os.environ.get("PATH"),
            "watchers": [{"path": p, "running": w.running} for p, w in self.gulp.watchers.items()],
        }

    def open_in_ide(self, path, line=None):
        if not path or not os.path.exists(path):
            return {"ok": False, "error": "no such file"}
        ide = find_bin(self.cfg["phpstorm"]["bin"])
        if not ide:
            return {"ok": False, "error": f"{self.cfg['phpstorm']['bin']} not found"}
        cmd = [ide]
        if line:
            cmd += ["--line", str(int(line))]
        cmd.append(path)
        try:
            subprocess.Popen(cmd, start_new_session=True, stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError as exc:
            return {"ok": False, "error": str(exc)}
        return {"ok": True}


class Handler(BaseHTTPRequestHandler):
    agent: Agent = None
    server_version = f"deck-agent/{VERSION}"

    def log_message(self, fmt, *args):  # quiet; the journal gets our own log()
        pass

    def _send(self, payload, status=200, content_type="application/json"):
        body = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        agent = self.agent
        url = urllib.parse.urlsplit(self.path)
        query = urllib.parse.parse_qs(url.query)
        route = url.path.rstrip("/") or "/"
        if route == "/":
            text = "deck-agent %s\nGET  /health /project /git /lando /gulp?since=N /state\nPOST /project /git/fetch /lando/{start,stop} /gulp/{start,stop,restart,clear} /open\n" % VERSION
            return self._send(text.encode(), content_type="text/plain")
        if route == "/health":
            return self._send(agent.health())
        if route == "/project":
            return self._send(agent.tracker.snapshot())
        if route == "/git":
            git = agent.git.snapshot()
            project = (git.get("project") or {}).get("path")
            return self._send({**git, "lando": agent.lando.snapshot(project), "ide": agent.ide.snapshot()})
        if route == "/lando":
            return self._send(agent.lando.snapshot(query.get("path", [None])[0] or agent.tracker.snapshot()["path"]))
        if route == "/gulp":
            since = int(query.get("since", ["0"])[0] or 0)
            return self._send({**agent.gulp.snapshot(query.get("path", [None])[0], since), "ide": agent.ide.snapshot()})
        if route == "/state":
            return self._send({
                "health": agent.health(), "git": agent.git.snapshot(), "gulp": agent.gulp.snapshot(),
                "lando": agent.lando.snapshot(agent.tracker.snapshot()["path"]),
            })
        self._send({"error": "not found"}, 404)

    def do_POST(self):
        agent = self.agent
        if self.headers.get("X-Deck") is None:
            return self._send({"error": "missing X-Deck header"}, 403)
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"{}") if length else {}
        except ValueError:
            return self._send({"error": "bad JSON"}, 400)
        route = urllib.parse.urlsplit(self.path).path.rstrip("/")
        if route == "/project":
            if isinstance(body.get("windows"), list):
                agent.ide.update(body["windows"])
            path, title = body.get("path"), body.get("title")
            if not path and body.get("caption"):
                path, title = parse_caption(body["caption"])
            result = agent.tracker.report(path, title, active=bool(body.get("active", True))) if path else agent.tracker.snapshot()
            return self._send({**result, "ide": agent.ide.snapshot()})
        if route == "/git/fetch":
            agent.git.fetch_now.set()
            agent.git.wake.set()
            return self._send({"ok": True})
        if route.startswith("/gulp/"):
            return self._send(agent.gulp.action(route[6:], body.get("path")))
        if route.startswith("/lando/"):
            return self._send(agent.lando.action(route[7:], body.get("path") or agent.tracker.snapshot()["path"]))
        if route == "/open":
            return self._send(agent.open_in_ide(body.get("path"), body.get("line")))
        self._send({"error": "not found"}, 404)


def adopt_session_environment():
    """Pick up SSH_AUTH_SOCK (git fetch over SSH) from the systemd user manager when
    the unit did not inherit it."""
    wanted = [name for name in ("SSH_AUTH_SOCK", "DBUS_SESSION_BUS_ADDRESS") if not os.environ.get(name)]
    if not wanted:
        return
    code, out, _ = run(["systemctl", "--user", "show-environment"], timeout=10)
    if code != 0:
        return
    for line in out.splitlines():
        key, sep, value = line.partition("=")
        if sep and key in wanted and value:
            os.environ[key] = value
            log(f"adopted {key} from the user manager")


def main():
    parser = argparse.ArgumentParser(description="Deck agent — data hub for the Deck Plasma cards")
    parser.add_argument("--port", type=int, help="override the configured port")
    parser.add_argument("--print-config", action="store_true", help="print the merged configuration and exit")
    args = parser.parse_args()

    cfg = load_config()
    if args.port:
        cfg["port"] = args.port
    if args.print_config:
        print(json.dumps(cfg, indent=2))
        return 0

    adopt_session_environment()
    agent = Agent(cfg)
    Handler.agent = agent
    server = ThreadingHTTPServer(("127.0.0.1", cfg["port"]), Handler)
    server.daemon_threads = True

    def shutdown(signum, _frame):
        log(f"signal {signum}: stopping gulp watchers")
        agent.gulp.stop_all()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, shutdown)
    signal.signal(signal.SIGINT, shutdown)
    # `kill -USR1 <pid>` dumps every thread's stack to the journal.
    faulthandler.register(signal.SIGUSR1, all_threads=True)

    agent.start()
    log(f"deck-agent {VERSION} listening on http://127.0.0.1:{cfg['port']}")
    server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
