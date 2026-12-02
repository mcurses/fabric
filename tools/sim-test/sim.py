#!/usr/bin/env python3
"""Headless user simulation for a Fabric test package. No game window is ever opened.

A run is a throwaway copy of the package under ~/fabric-sim/<run>, served by a local headless Factorio. The player
stored in the save stays offline; this tool shows what that player would see of Fabric's GUI and makes the gestures a
player could make (click, tick a box, pick from a list, type, hover, drag a window, remove something on the map).

  sim.py reset                 fresh copy of the package, server started
  sim.py view                  what the player sees; every control has a number
  sim.py click N | check N | select N I | text N STRING | hover N | drag N X Y
  sim.py things [X Y]          entities and ghosts near a point of the world (default: first instance)
  sim.py mine NAME X Y         remove one by hand
  sim.py wait TICKS | state | log | stop
  sim.py fuzz --seed S --episodes E --steps K     random gestures, with the checks in README.md

Options before the command: --run NAME (default main), --package ZIP, --slot N (port offset for parallel runs),
--mod-source DIR (test a changed copy of Fabric's source in place of the packaged mod).
"""
import argparse
import json
import os
import random
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import time
import zipfile
from pathlib import Path

HOME = Path.home() / "fabric-sim"
HERE = Path(__file__).resolve().parent
BIN = "/Applications/factorio.app/Contents/MacOS/factorio"
EXAMPLE_SETTINGS = "/Applications/factorio.app/Contents/data/server-settings.example.json"
DEFAULT_PACKAGE = Path.home() / "code/fabric-testpacks/fabric-0.3.11-max-test.zip"
FABRIC = "fabric-ui-playground"
GAME_PORT, RCON_PORT, PASSWORD = 34430, 27430, "sim"
SPEED = 10  # game speed of the headless server; waiting is counted in game ticks
PLAYER = 1


class Crashed(Exception):
    """The headless game stopped answering."""


class Sim:
    def __init__(self, run, package, mod_source=None):
        self.mod_source = mod_source
        self.dir = HOME / run
        self.package = Path(package)
        self.nonce = int(time.time() * 1000) % 10**9
        self.log_at = 0

    # ---- building and running the copy -------------------------------------------------------------------------

    def setup(self):
        assert HOME in self.dir.parents, "run directory must live under ~/fabric-sim"
        if self.dir.exists():
            shutil.rmtree(self.dir)
        self.dir.mkdir(parents=True)
        unpacked = self.dir / "_unpacked"
        with zipfile.ZipFile(self.package) as archive:
            archive.extractall(unpacked)
        (top,) = [p for p in unpacked.iterdir()]
        for name in ("mods", "saves"):
            shutil.move(str(top / name), str(self.dir / name))
        shutil.rmtree(unpacked)
        self.patch_fabric()
        shutil.copytree(HERE / "driver", self.dir / "mods" / "fabric-ui-test-driver_0.0.1")
        mod_list = self.dir / "mods" / "mod-list.json"
        mods = json.loads(mod_list.read_text())
        mods["mods"].append({"name": "fabric-ui-test-driver", "enabled": True})
        mod_list.write_text(json.dumps(mods, indent=1))
        (self.dir / "config.ini").write_text(
            f"[path]\nread-data=__PATH__system-read-data__\nwrite-data={self.dir}\n")
        settings = json.load(open(EXAMPLE_SETTINGS))
        settings.update({"name": "fabric-sim", "description": "Fabric user simulation",
                         "visibility": {"public": False, "lan": False}, "require_user_verification": False,
                         "auto_pause": False, "autosave_interval": 0})
        (self.dir / "server-settings.json").write_text(json.dumps(settings, indent=1))

    def patch_fabric(self):
        """The two changes the copy of Fabric needs to be operable without a connected player. Nothing else differs."""
        (packed,) = (self.dir / "mods").glob(f"{FABRIC}_*.zip")
        work = self.dir / "_fabric"
        if self.mod_source:  # test a changed copy of the mod's source in place of the packaged one
            source_dir = Path(self.mod_source).resolve()
            shutil.copytree(source_dir, work / packed.stem)
        else:
            with zipfile.ZipFile(packed) as archive:
                archive.extractall(work)
        (root,) = [p for p in work.iterdir()]
        said = 0
        for source in root.rglob("*.lua"):
            text = source.read_text()
            # 1. Messages to the player also go to the log, so the simulation can read what the player was told.
            text, count = re.subn(r"\b(p|player)\.print\(", r"__sim_say(\1,", text)
            said += count
            if source.name == "control.lua" and source.parent == root:
                # 2. The per-player work of every tick (refresh, drag end, hover preview, patch scan) runs for
                #    connected players only; on a headless server the save's player counts as connected.
                text, loops = re.subn(r"\bgame\.connected_players\b", "game.players", text)
                assert loops >= 2, f"expected the connected-player loops in control.lua, found {loops}"
                text = ("function __sim_say(to, message, ...) log({'', '[SIMSAY] ', message}) "
                        "return to.print(message, ...) end\n") + text
            source.write_text(text)
        assert said > 0, "no player messages found to mirror into the log"
        packed.unlink()
        shutil.make_archive(str(packed.with_suffix("")), "zip", work, root.name)
        shutil.rmtree(work)

    def start(self):
        self.stop()
        (save,) = (self.dir / "saves").glob("*.zip")
        log = open(self.dir / "server.log", "w")
        process = subprocess.Popen(
            [BIN, "--config", str(self.dir / "config.ini"), "--mod-directory", str(self.dir / "mods"),
             "--start-server", str(save), "--server-settings", str(self.dir / "server-settings.json"),
             "--bind", "127.0.0.1", "--port", str(GAME_PORT),
             "--rcon-bind", f"127.0.0.1:{RCON_PORT}", "--rcon-password", PASSWORD],
            stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True)
        (self.dir / "server.pid").write_text(str(process.pid))
        for _ in range(240):
            if "Starting RCON interface" in self.log_text():
                break
            if process.poll() is not None:
                raise SystemExit("server exited while starting:\n" + self.log_text()[-2000:])
            time.sleep(0.25)
        else:
            raise SystemExit("server did not open RCON:\n" + self.log_text()[-2000:])
        self.rcon("/sc rcon.print(1)")  # the first Lua command of a run only triggers the achievements notice
        self.rcon(f"/sc game.speed={SPEED}")
        # A logged-out player still owns a character, and the engine crashes when a mod moves such a player into the
        # editor ("MapConnectSpecification already exists for Character"). Parting the two first avoids that.
        self.rcon(f"/sc local p=game.players[{PLAYER}] if p.controller_type~=defines.controllers.editor then p.set_controller{{type=defines.controllers.god}} end")
        self.log_at = len(self.log_text())

    def pid(self):
        try:
            return int((self.dir / "server.pid").read_text())
        except (FileNotFoundError, ValueError):
            return None

    def alive(self):
        pid = self.pid()
        if not pid:
            return False
        try:
            os.kill(pid, 0)
            return True
        except ProcessLookupError:
            return False

    def stop(self):
        pid = self.pid()
        if pid and self.alive():
            os.kill(pid, signal.SIGTERM)
            for _ in range(80):
                if not self.alive():
                    break
                time.sleep(0.25)
            else:
                os.kill(pid, signal.SIGKILL)
        if pid:
            (self.dir / "server.pid").unlink(missing_ok=True)

    # ---- talking to the server ---------------------------------------------------------------------------------

    def rcon(self, command):
        def packet(sock, req_id, kind, body):
            data = struct.pack("<ii", req_id, kind) + body.encode() + b"\x00\x00"
            sock.sendall(struct.pack("<i", len(data)) + data)

        def read(sock):
            def exact(n):
                buf = b""
                while len(buf) < n:
                    part = sock.recv(n - len(buf))
                    if not part:
                        raise EOFError
                    buf += part
                return buf
            (length,) = struct.unpack("<i", exact(4))
            data = exact(length)
            return struct.unpack("<i", data[:4])[0], data[8:-2].decode(errors="replace")

        try:
            with socket.create_connection(("127.0.0.1", RCON_PORT), timeout=120) as sock:
                packet(sock, 1, 3, PASSWORD)
                if read(sock)[0] == -1:
                    raise SystemExit("rcon auth failed")
                packet(sock, 2, 2, command)
                return read(sock)[1]
        except (EOFError, OSError) as error:
            raise Crashed(command) from error

    def crash_reason(self):
        lines = [l for l in self.log_text().splitlines() if re.search(r" Error (?!CrashHandler|Util|InterruptibleStdio)", l)]
        return re.sub(r"^\s*[\d.]+ Error ", "", lines[0]) if lines else "no error line in the log"

    def call(self, function, *arguments):
        self.nonce += 1
        packed = "".join("," + lua(a) for a in arguments)
        got = self.rcon(f"/sc rcon.print(remote.call('fabric-sim','{function}',{PLAYER},{self.nonce}{packed}))").strip()
        if got != str(self.nonce):
            return {"ok": False, "raised": got}
        out = self.dir / "script-output" / "sim" / "out.json"
        for _ in range(200):
            try:
                answer = json.loads(out.read_text())
                if answer.get("nonce") == self.nonce:
                    return answer.get("data")
            except (FileNotFoundError, json.JSONDecodeError):
                pass
            time.sleep(0.01)
        raise SystemExit("the driver did not write its answer")

    def tick(self):
        return int(self.rcon("/sc rcon.print(game.tick)").strip())

    def wait(self, ticks):
        target = self.tick() + ticks
        while self.tick() < target:
            time.sleep(0.02)

    def log_text(self):
        try:
            return (self.dir / "server.log").read_text(errors="replace")
        except FileNotFoundError:
            return ""

    def news(self):
        """What the player was told and what Fabric logged since the last call."""
        text = self.log_text()
        fresh, self.log_at = text[self.log_at:], len(text)
        said, errors = [], []
        for line in fresh.splitlines():
            if "[SIMSAY] " in line:
                said.append(line.split("[SIMSAY] ", 1)[1])
            elif "[Fabric click] " in line:
                continue  # Fabric's own record of the click, not an answer to it
            elif f"__{FABRIC}__" in line and "Script @" in line:
                errors.append(re.sub(r"^\s*[\d.]+ Script @", "", line))
            elif re.search(r"\bError\b", line) and "stdin" not in line:
                errors.append(line.strip())
        return said, errors

    def settle(self, limit=2400):
        """Waits until Fabric's work queue is empty, failed, or parked waiting for robots."""
        self.wait(14)
        waited = 14
        while True:
            state = self.call("state")
            job = state.get("job") if isinstance(state, dict) else None
            if not job or job.get("error") or job.get("phase") or waited >= limit:
                return state, waited >= limit and bool(job)
            self.wait(30)
            waited += 30


def lua(value):
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, dict):
        return "{" + ",".join(f"{k}={lua(v)}" for k, v in value.items()) + "}"
    return '"' + str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


# ---- showing ---------------------------------------------------------------------------------------------------

def label(e):
    words = e.get("caption") or e.get("tooltip") or e.get("sprite") or e.get("name") or ""
    words = re.sub(r"\[/?[a-z-]+(=[^\]]*)?\]\s*", "", words).strip()
    out = f'{e.get("row") or e["type"]} "{words}"'
    if e.get("action"):
        out += f' [{e["action"]}]'
    return out


def render(view):
    lines = []
    for e in view["elements"]:
        shown = e.get("caption") or e.get("gesture") or e["depth"] == 0 or e.get("text") or e["type"] == "progressbar"
        if not shown:
            continue
        number = f'[{e["i"]}]' if e.get("gesture") else ""
        line = f'{number:>7} {"  " * e["depth"]}{label(e)}'
        if e["type"] in ("checkbox", "radiobutton"):
            line += " = on" if e.get("state") else " = off"
        if "items" in e:
            chosen = e["items"][e["selected"] - 1] if e.get("selected") else "nothing"
            line += f' = {chosen!r} of {len(e["items"])}'
        if "text" in e:
            line += f' = {e["text"]!r}'
        if "value" in e:
            line += f' {round(e["value"] * 100)}%'
        if e.get("gesture") and not e.get("enabled", True):
            line += "  (greyed out" + (f': {e["tooltip"]}' if e.get("tooltip") else "") + ")"
        elif e.get("tooltip") and e.get("caption"):
            line += f'  (hint: {e["tooltip"]})'
        if e.get("at"):
            line += f'  at {e["at"]["x"]},{e["at"]["y"]}'
        lines.append(line)
    return "\n".join(lines)


def summary(state):
    lines = [f'build mode: {state.get("build_mode")}; work queue: {json.dumps(state.get("job")) if state.get("job") else "empty"}']
    names = {t["id"]: t["name"] for t in state.get("templates", [])}
    for cell in state.get("instances", []):
        lines.append(f'{cell.get("name")}: {cell.get("patches")} patches')
        for ref in cell["refs"]:
            slots = ", ".join(f'slot {s["slot"]}: {names.get(s["template"], s["template"])}' for s in sorted(ref["slots"], key=lambda s: s["slot"]))
            lines.append(f'  {names.get(ref.get("template"), ref.get("template", "no template"))}: {ref["patches"]} patches' + (f' ({slots})' if slots else ""))
    for surface in state.get("surfaces", []):
        lines.append(f'surface {surface["name"]}: {surface["entities"]} entities, {surface["ghosts"]} ghosts, {surface["marked"]} marked for removal')
    dirty = [t["name"] for t in state.get("templates", []) if t.get("dirty")]
    if dirty:
        lines.append("templates with unpublished edits: " + ", ".join(dirty))
    return "\n".join(lines)


def comparable(view, state):
    seen = [tuple((k, json.dumps(v, sort_keys=True)) for k, v in sorted(e.items()) if k != "i") for e in view["elements"]]
    rest = {k: v for k, v in state.items() if k != "tick"}
    return json.dumps([seen, rest], sort_keys=True)


def gesture(sim, kind, number, argument=None):
    """One gesture, then wait for Fabric to finish. Returns what a player could notice."""
    before_view, before_state = sim.call("view"), sim.call("state")
    sim.news()
    arguments = [kind, number] + ([argument] if argument is not None else [])
    result = sim.call("act", *arguments)
    if not result.get("ok"):
        return {"done": False, "why": result.get("reason") or result.get("raised"), "hint": result.get("tooltip")}
    state, stuck = sim.settle()
    view = sim.call("view")
    said, errors = sim.news()
    return {"done": True, "said": said, "errors": errors, "state": state, "view": view, "stuck": stuck,
            "changed": comparable(before_view, before_state) != comparable(view, state)}


def report(outcome):
    if not outcome["done"]:
        print("not possible: " + outcome["why"] + (f' ({outcome["hint"]})' if outcome.get("hint") else ""))
        return
    for line in outcome["said"]:
        print("game says: " + line)
    for line in outcome["errors"]:
        print("log: " + line)
    if outcome["stuck"]:
        print("the work queue is still busy after 2400 ticks")
    if not outcome["changed"] and not outcome["said"]:
        print("nothing visible changed")
    print(summary(outcome["state"]))


# ---- random gestures with checks ---------------------------------------------------------------------------------

SKIP_ACTIONS = {"reload"}


def fuzz(sim, seed, episodes, steps, keep=False):
    out = sim.dir.parent / f"{sim.dir.name}-fuzz-{seed}"
    out.mkdir(parents=True, exist_ok=True)
    trace = open(out / "trace.jsonl", "w")
    findings = {}
    tried = {}
    banned = set()  # controls that already ended an episode; later episodes go around them to get further
    rng = random.Random(seed)

    def found(kind, key, text, path, episode):
        if (kind, key) not in findings:
            findings[(kind, key)] = {"kind": kind, "text": text, "episode": episode, "path": list(path)}
            print(f"  ! {kind}: {text}", flush=True)

    for episode in range(1, episodes + 1):
        sim.setup()
        sim.start()
        sim.wait(30)
        path = []
        state = sim.call("state")
        patches = sum(c["patches"] for c in state["instances"])
        if patches:
            found("untouched save lists patches", "start",
                  f"before any gesture the instances list {patches} patches", path, episode)
        ended = None
        what = None
        try:
            for step in range(1, steps + 1):
                what = None
                view = sim.call("view")
                options = [e for e in view["elements"] if e.get("gesture") and e.get("enabled", True)
                           and e.get("action") not in SKIP_ACTIONS and label(e) not in banned]
                hovers = [e for e in view["elements"] if e.get("hover")]
                roll = rng.random()
                if roll < 0.07 and state["instances"]:
                    center = state["instances"][0]["center"]
                    things = sim.call("entities", center["x"], center["y"], 60, 400)["entities"]
                    if not things:
                        continue
                    thing = rng.choice(things)
                    what = f'remove {"ghost of " if thing["ghost"] else ""}{thing["name"]} by hand'
                    sim.news()
                    sim.call("mine", thing["name"], thing["x"], thing["y"])
                    state, stuck = sim.settle()
                    said, errors = sim.news()
                    outcome = {"done": True, "said": said, "errors": errors, "state": state, "stuck": stuck, "changed": True}
                    kind = "mine"
                elif roll < 0.15 and hovers:
                    e = rng.choice(hovers)
                    what, kind = "hover " + label(e), "hover"
                    outcome = gesture(sim, "hover", e["i"])
                elif options:
                    weights = [1 / (1 + tried.get(label(e), 0)) ** 2 for e in options]
                    e = rng.choices(options, weights)[0]
                    tried[label(e)] = tried.get(label(e), 0) + 1
                    kind, argument = e["gesture"], None
                    if kind == "select":
                        if not e.get("items"):
                            continue
                        argument = rng.randint(1, len(e["items"]))
                        what = f'pick {e["items"][argument - 1]!r} in {label(e)}'
                    elif kind == "text":
                        argument = rng.choice(["Sim template", "x", "", "Trash sender", "ä/#[item=iron-plate]"])
                        what = f"type {argument!r} into {label(e)}"
                    else:
                        what = ("tick " if kind == "check" else "click ") + label(e)
                    outcome = gesture(sim, kind, e["i"], argument)
                else:
                    ended = "no Fabric control left on screen"
                    break
                path.append(what)
                trace.write(json.dumps({"episode": episode, "step": step, "do": what,
                                        **{k: outcome.get(k) for k in ("done", "why", "said", "errors", "changed", "stuck")},
                                        "job": (outcome.get("state") or {}).get("job")}) + "\n")
                trace.flush()
                if not outcome["done"]:
                    continue
                state = outcome["state"]
                job = state.get("job")
                error = lambda line: re.sub(r"^.*?\.lua:\d+: (?:__[^ ]+\.lua:\d+: )*", "", line)
                if job and job.get("error"):
                    # A player's ways out: the buttons on the panel of stopped work, tried in the order a player
                    # would: Dismiss or Retry first, then "Leave it there" when the reason does not go away.
                    freed = None
                    for action in ("job_dismiss", "job_retry", "job_leave"):
                        button = next((x for x in sim.call("view")["elements"] if x.get("action") == action), None)
                        if not button:
                            continue
                        released = gesture(sim, "click", button["i"])
                        path.append(f'click button "{button.get("caption")}"')
                        if released["done"] and not (released["state"].get("job") or {}).get("error"):
                            freed = button
                            break
                    if freed:
                        found("step failed, released with its button", error(job["error"]),
                              f'"{what}" was offered and then failed: {error(job["error"])} '
                              f'The {freed.get("caption")} button released the queue.', path, episode)
                        if kind != "mine":
                            banned.add(label(e))
                        state = released["state"]
                        continue
                    found("work queue jammed", error(job["error"]),
                          f'after "{what}" Fabric\'s work queue holds a failed step and takes no further work: '
                          + error(job["error"]), path, episode)
                    ended = "jam"
                    if kind != "mine":
                        banned.add(label(e))
                    break
                for line in outcome["errors"]:
                    found("control answers with an error", (label(e) if kind != "mine" else kind, error(line)),
                          f'"{what}" was offered and then refused or failed: {error(line)}', path, episode)
                if outcome["stuck"]:
                    found("work never finishes", what, f'after "{what}" the work queue was still busy 2400 ticks later', path, episode)
                    ended = "stuck"
                    if kind != "mine":
                        banned.add(label(e))
                    break
                if kind in ("click", "check", "select") and not outcome["changed"] and not outcome["said"] and not outcome["errors"]:
                    found("control does nothing", label(e), f'"{what}" changed nothing a player could see and said nothing', path, episode)
        except Crashed:
            if what:
                path.append(what)
            reason = sim.crash_reason()
            if what and what.startswith(("click ", "tick ")):
                banned.add(what.split(" ", 1)[1])
            found("game crashed", reason, f'the game itself stopped after "{what or "reading the screen"}": {reason}', path, episode)
            trace.write(json.dumps({"episode": episode, "do": what, "crashed": reason}) + "\n")
            ended = "crash"
        if ended in (None, "no Fabric control left on screen"):
            box = [e for e in sim.call("view")["elements"] if e.get("action") == "instant_build"]
            if box and state.get("build_mode") == "robots":
                outcome = gesture(sim, "check", box[0]["i"])
                if outcome["done"] and outcome["state"].get("build_mode") == "robots":
                    sim.wait(120)  # open robot plans are finished first; the mode follows a moment later
                if outcome["done"] and sim.call("state").get("build_mode") == "robots":
                    said = "; ".join(outcome["said"]) or "no message"
                    found("Instant build cannot be switched on", said,
                          f"at the end of the episode ticking Instant build was refused: {said}", path, episode)
        print(f"episode {episode}: {len(path)} gestures, ended: {ended or 'step limit'}", flush=True)
        if not (keep and episode == episodes):
            sim.stop()
    trace.close()
    lines = [f"# Random-gesture run, seed {seed}", "",
             f"{episodes} episodes of up to {steps} gestures each, every episode on a fresh copy of the package.", ""]
    for finding in findings.values():
        lines += [f'## {finding["kind"]}', "", finding["text"], "",
                  f'First seen in episode {finding["episode"]} after these gestures:', ""]
        lines += [f"{n}. {step}" for n, step in enumerate(finding["path"], 1)] or ["(none: fresh save)"]
        lines.append("")
    if not findings:
        lines.append("No check failed.")
    (out / "findings.md").write_text("\n".join(lines))
    print(f"{len(findings)} findings: {out / 'findings.md'}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--run", default="main")
    parser.add_argument("--package", default=str(DEFAULT_PACKAGE))
    parser.add_argument("--mod-source", help="folder with a changed copy of Fabric's source to test")
    parser.add_argument("--slot", type=int, default=0, help="port offset, so several runs can be up at once")
    parser.add_argument("--player", type=int, default=1, help="index of the player to operate (a joined game window is 2)")
    parser.add_argument("command")
    parser.add_argument("arguments", nargs="*")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--episodes", type=int, default=3)
    parser.add_argument("--steps", type=int, default=40)
    parser.add_argument("--keep", action="store_true", help="fuzz: leave the last episode's server running, to look at where it ended")
    options = parser.parse_args()
    global GAME_PORT, RCON_PORT, PLAYER
    GAME_PORT, RCON_PORT = GAME_PORT + options.slot, RCON_PORT + options.slot
    PLAYER = options.player
    sim, command, arguments = Sim(options.run, options.package, options.mod_source), options.command, options.arguments
    if command == "reset":
        sim.stop()  # setup wipes the run directory, and with it the record of a server still running
        sim.setup()
        sim.start()
        print(f"running in {sim.dir}")
    elif command == "stop":
        sim.stop()
    elif command == "fuzz":
        fuzz(sim, options.seed, options.episodes, options.steps, options.keep)
    else:
        if not sim.alive():
            raise SystemExit("no server is running for this run; start one with: sim.py reset")
        sim.log_at = len(sim.log_text())
        if command == "view":
            print(render(sim.call("view")))
        elif command == "state":
            print(summary(sim.call("state")))
        elif command == "wait":
            sim.wait(int(arguments[0]))
            said, errors = sim.news()
            print("\n".join(["game says: " + s for s in said] + ["log: " + e for e in errors]))
        elif command == "log":
            print(sim.log_text()[-3000:])
        elif command == "lua":  # for debugging: runs in Fabric's own Lua state; rcon.print(...) is the answer
            print(sim.rcon("/c __fabric-ui-playground__ " + arguments[0]))
        elif command == "things":
            state = sim.call("state")
            center = state["instances"][0]["center"]
            x, y = (float(arguments[0]), float(arguments[1])) if arguments else (center["x"], center["y"])
            for thing in sim.call("entities", x, y, 12, 200)["entities"]:
                print(f'{"ghost " if thing["ghost"] else ""}{thing["name"]} {thing["x"]} {thing["y"]}')
        elif command == "mine":
            sim.news()
            print(sim.call("mine", arguments[0], float(arguments[1]), float(arguments[2])))
            state, _ = sim.settle()
            said, errors = sim.news()
            print("\n".join(["game says: " + s for s in said] + ["log: " + e for e in errors]))
            print(summary(state))
        elif command in ("click", "check", "hover", "leave"):
            report(gesture(sim, command, int(arguments[0])))
        elif command == "select":
            report(gesture(sim, "select", int(arguments[0]), int(arguments[1])))
        elif command == "text":
            report(gesture(sim, "text", int(arguments[0]), arguments[1]))
        elif command == "drag":
            report(gesture(sim, "drag", int(arguments[0]), {"x": int(arguments[1]), "y": int(arguments[2])}))
        else:
            raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
