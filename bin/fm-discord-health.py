#!/usr/bin/env python3
"""Private watcher helper. Run with --help for the owner binding and tick protocol."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import selectors
import signal
import stat
import subprocess
import tempfile
import time
import uuid


INTERVAL = 60
TIMEOUT = 5
LIMIT = 16384
DOMAIN = re.compile(r"[a-z0-9][a-z0-9_-]{0,47}")
REASONS = {
    "refused": "health check refused",
    "timeout": "read timed out",
    "unavailable": "route or executable unavailable",
    "invalid": "invalid health answer",
}
STOP = False
CANCELLED = object()

HELP = """\
Owner binding in the resolved config/discord-health.json (one regular file
owned by the watcher user, not writable by group or others):
  {"enabled":true,"home":"/canonical/firstmate/home","domain":"legacy",
   "parent_health":"/absolute/personal-discord-health",
   "parent_manifest":"/absolute/parent-manifest",
   "transport_adapter":"/absolute/approved-health-only-adapter"}
The domain label is lowercase ASCII, 1-48 letters/digits/underscores/dashes,
starting with a letter or digit. Use legacy only for the selected legacy bot.
The parent receives MANIFEST --role parent; the transport adapter receives no
arguments and must fix the transport role and manifest in the approved route.
Use installed executables (absolute interpreter paths in wrappers), without
interactive prompts or detached descendants. The adapter must forward the one
JSON answer and exit status. Transport exit 255 means the route failed, even
if stdout contains an answer. Missing config or {"enabled":false} disables
monitoring. Do not share a binding between homes.

Internal protocol (owned by the singleton watch): tick HOME CONFIG STATE NOW
reserves a due sample and prints only a deadline and pending key/reason rows.
Before appending, attempting STATE KEY marks one pending notice as attempted.
After durable queue append, published STATE KEY... removes those pending edges.
STATE is the resolved state directory, not the JSON record itself.
"""


def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate JSON key")
    return result


def invalid_constant(_token):
    raise ValueError("non-JSON constant")


def decode(raw):
    return json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object,
                      parse_constant=invalid_constant)


def binding(path, home):
    try:
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
            info = os.fstat(f.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022:
                return "invalid", None
            raw = f.read(LIMIT + 1)
        if len(raw) > LIMIT:
            return "invalid", None
        cfg = decode(raw)
    except FileNotFoundError:
        return "off", None
    except (OSError, ValueError, RecursionError):
        return "invalid", None
    if not isinstance(cfg, dict):
        return "invalid", None
    if cfg.get("enabled") is False:
        return "off", None
    paths = ("parent_health", "parent_manifest", "transport_adapter")
    if (cfg.get("enabled") is not True or set(cfg) != {"enabled", "home", "domain", *paths}
            or cfg["home"] != os.path.realpath(home) or not isinstance(cfg["domain"], str)
            or not DOMAIN.fullmatch(cfg["domain"])):
        return "invalid", None
    for field in paths:
        value = cfg[field]
        if (not isinstance(value, str) or not os.path.isabs(value)
                or not value.isprintable() or len(value) > 4096):
            return "invalid", None
    identity = hashlib.sha256(json.dumps(cfg, sort_keys=True).encode()).hexdigest()
    return identity, cfg


def stopped(_signum, _frame):
    global STOP
    STOP = True


def read_answer(argv, role):
    """Capture only bounded stdout; never retain stderr or forward ambient secrets."""
    deadline = time.monotonic() + TIMEOUT
    raw = bytearray()
    if STOP:
        return CANCELLED
    try:
        proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, start_new_session=True,
                                env={"PATH": os.defpath, "HOME": os.path.expanduser("~")})
    except (OSError, ValueError):
        return "unavailable"
    with proc.stdout, selectors.DefaultSelector() as selector:
        try:
            selector.register(proc.stdout, selectors.EVENT_READ)
            while not STOP:
                left = deadline - time.monotonic()
                if left <= 0:
                    return "timeout"
                ready = selector.select(min(left, 0.05))
                if STOP:
                    return CANCELLED
                if not ready:
                    continue
                remaining = LIMIT + 1 - len(raw)
                chunk = os.read(proc.stdout.fileno(), min(4096, remaining) if remaining else 4096)
                if not chunk:
                    break
                if remaining:
                    raw.extend(chunk)
                    if len(raw) > LIMIT and role != "transport":
                        return "invalid"
            while not STOP:
                left = deadline - time.monotonic()
                if left <= 0:
                    return "timeout"
                try:
                    rc = proc.wait(timeout=min(left, 0.05))
                    break
                except subprocess.TimeoutExpired:
                    continue
            else:
                return CANCELLED
        except OSError:
            return "unavailable"
        finally:
            # Also reap a lingering process holding a pipe after its leader exits.
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.wait()
    if role == "transport" and rc == 255:
        return "unavailable"
    if len(raw) > LIMIT:
        return "invalid"
    if not raw:
        return "unavailable" if rc else "invalid"
    try:
        answer = decode(raw)
    except (ValueError, RecursionError):
        return "invalid"
    if isinstance(answer, dict) and answer.get("role") == role and "check" in answer:
        if rc == 0 and answer.get("ok") is True and answer["check"] is None:
            return None
        if rc > 0 and answer.get("ok") is False and isinstance(answer["check"], str) and answer["check"]:
            return "refused"
    return "invalid"


def load(path):
    try:
        with path.open("rb") as f:
            return decode(f.read(LIMIT))
    except (OSError, ValueError, RecursionError):
        return {}


def store(path, state):
    fd, name = tempfile.mkstemp(prefix=".discord-health-", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(state, f, separators=(",", ":"))
            f.flush()
            os.fsync(f.fileno())
        os.replace(name, path)
    finally:
        Path(name).unlink(missing_ok=True)


def observe(side, failure):
    if bool(side.get("episode")) != (failure is None):
        side.pop("streak", None)
        return
    if not side.pop("streak", None):
        side["streak"] = True
        return
    pending = side.get("pending")
    attempted = side.pop("attempted", False)
    if pending and not attempted:
        del side["pending"]
        if failure is None:
            del side["episode"]
        else:
            side["episode"] = pending[0]
    elif failure is None:
        side["pending"] = [side.pop("episode"), "recovery", None]
    else:
        side["episode"] = uuid.uuid4().hex
        side["pending"] = [side["episode"], "outage", failure]


def key_for(role, pending):
    episode, edge, _ = pending
    return f"discord-health:{role}:{episode}:{edge}"


def tick(home, config, path, now):
    identity, cfg = binding(config / "discord-health.json", home)
    if identity == "off":
        path.unlink(missing_ok=True)
        return
    state = load(path)
    if state.get("binding") != identity:
        state = {"binding": identity, "due": now, "sides": {}}
        if cfg is None:
            state["sides"]["config"] = {"pending": [uuid.uuid4().hex, "invalid", None]}
            store(path, state)
    if cfg is not None and not STOP and state["due"] - now > INTERVAL:
        state["due"] = now + INTERVAL
        store(path, state)
    elif cfg is not None and not STOP and now >= state["due"]:
        state["due"] = now + INTERVAL
        store(path, state)
        for role, argv in (
            ("parent", [cfg["parent_health"], cfg["parent_manifest"], "--role", "parent"]),
            ("transport", [cfg["transport_adapter"]]),
        ):
            failure = read_answer(argv, role)
            if failure is CANCELLED:
                return
            observe(state["sides"].setdefault(role, {}), failure)
            store(path, state)
            if STOP:
                return
    if STOP:
        return
    if cfg is not None:
        print(f"due\t{state['due']}")
    for role, side in state["sides"].items():
        if "pending" not in side:
            continue
        pending = side["pending"]
        _, edge, failure = pending
        if role == "config":
            reason = "Discord health watch configuration is invalid or belongs to another home"
        elif edge == "recovery":
            reason = f"Discord {cfg['domain']}: {role} health recovered"
        elif failure == "refused":
            reason = f"Discord {cfg['domain']}: {role} {REASONS[failure]}"
        else:
            reason = f"Discord {cfg['domain']}: could not read {role} health ({REASONS[failure]})"
        print(f"{key_for(role, pending)}\tcheck: {reason}")


def main():
    parser = argparse.ArgumentParser(description=HELP, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    sample = commands.add_parser("tick")
    sample.add_argument("home")
    sample.add_argument("config", type=Path)
    sample.add_argument("state", type=Path)
    sample.add_argument("now", type=int)
    attempting = commands.add_parser("attempting")
    attempting.add_argument("state", type=Path)
    attempting.add_argument("key")
    published = commands.add_parser("published")
    published.add_argument("state", type=Path)
    published.add_argument("keys", nargs="+")
    args = parser.parse_args()
    path = args.state / ".discord-health.json"
    try:
        if args.command == "tick":
            for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
                signal.signal(sig, stopped)
            tick(args.home, args.config, path, args.now)
        else:
            state = load(path)
            remaining = {args.key} if args.command == "attempting" else set(args.keys)
            changed = False
            for role, side in state.get("sides", {}).items():
                if "pending" not in side:
                    continue
                key = key_for(role, side["pending"])
                if key not in remaining:
                    continue
                remaining.remove(key)
                if args.command == "published":
                    del side["pending"]
                    side.pop("attempted", None)
                    changed = True
                elif not side.get("attempted"):
                    side["attempted"] = True
                    changed = True
            if args.command == "attempting" and remaining:
                return 1
            if changed:
                store(path, state)
    except (OSError, TypeError, ValueError, AttributeError, KeyError):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
