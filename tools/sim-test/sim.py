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
PACKS = Path.home() / "code/fabric-testpacks"
FRESH_PACKAGE = PACKS / "fabric-0.3.11-max-test.zip"  # the start save every package began from
FABRIC = "fabric-ui-playground"
GAME_PORT, RCON_PORT, PASSWORD = 34430, 27430, "sim"
SPEED = 10  # game speed of the headless server; waiting is counted in game ticks
PLAYER = 1


class Crashed(Exception):
    """The headless game stopped answering."""


def newest_save(folder=None):
    """The save the player wrote last: the newest save (an autosave too) in any test package, or in one folder."""
    roots = [Path(folder)] if folder else [p for p in PACKS.iterdir() if p.is_dir()]
    saves = [s for root in roots for s in (root / "saves").glob("*.zip") if not s.name.endswith("-original.zip")]
    if not saves:
        raise SystemExit(f"no save found in {folder or PACKS}")
    return max(saves, key=lambda s: s.stat().st_mtime)


def resolve_package(package):
    """What a run is copied from: (package zip, None) or (mods folder, save file).

    "newest" (the default) is the save the player wrote last, with the mods of its package; "fresh" is the start
    package. A package folder means its newest save; a save inside a package's saves/ is taken as it is."""
    if package == "fresh":
        return FRESH_PACKAGE, None
    if package == "newest":
        save = newest_save()
    else:
        path = Path(package).expanduser()
        if path.is_dir():
            save = newest_save(path)
        elif path.parent.name == "saves":
            save = path
        else:
            return path, None
    return save.parent.parent / "mods", save


class Sim:
    def __init__(self, run, package="newest", mod_source=None):
        self.mod_source = mod_source
        self.dir = HOME / run
        self.package, self.save = resolve_package(package)
        self.nonce = int(time.time() * 1000) % 10**9
        self.log_at = 0

    def source(self):
        if self.save:
            stamp = time.strftime("%b %d %H:%M", time.localtime(self.save.stat().st_mtime))
            return f"{self.save} (written {stamp})"
        return str(self.package)

    # ---- building and running the copy -------------------------------------------------------------------------

    def setup(self):
        assert HOME in self.dir.parents, "run directory must live under ~/fabric-sim"
        if self.dir.exists():
            shutil.rmtree(self.dir)
        self.dir.mkdir(parents=True)
        if self.save:  # a copy of the player's save and its package's mods; neither original is touched
            shutil.copytree(self.package, self.dir / "mods")
            (self.dir / "saves").mkdir()
            shutil.copy2(self.save, self.dir / "saves" / self.save.name)
        else:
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
                # 3. Fabric's runtime module is reachable from a console command, for the checks (ORACLE below).
                assert re.search(r"^local R=require\('runtime'\)", text, re.M), "expected `local R=require('runtime')`"
                text += "\n__SIM_R=R\n"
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

    def fabric_lua(self, code):
        return self.rcon(f"/sc __{FABRIC}__ " + code.replace("\n", " "))

    def snap(self, name):
        """Records what must not change by accident (see ORACLE)."""
        got = self.fabric_lua(ORACLE + f" __SIM.snap('{name}')").strip()
        if got:
            raise SystemExit("the oracle failed: " + got)

    def diff(self, a, b):
        got = self.fabric_lua(f"__SIM.diff('{a}','{b}')").strip()
        try:
            return json.loads(got)
        except json.JSONDecodeError:
            return {"failed": got[:500]}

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


# ---- what must not change: the oracle -----------------------------------------------------------------------------
#
# Runs in Fabric's own Lua state. snap(name) records, under that name:
#   own[id]   the own objects of every template rendered in the Template Library (what Stitch would store: R.capture)
#   world     the objects standing in every instance square of the World (ghosts, floor ghosts, plans and trains left out: a
#             train drives by itself, and Max's save has one running)
#   dirty[id] whether the template truly differs from what is stored (computed afresh, nothing written)
# diff(a, b) answers, as JSON, what differs between two records.
ORACLE = r"""
__SIM=__SIM or {}
local R=__SIM_R
local function key(name,p,d) return name..' '..p.x..','..p.y..' '..(d or 0) end
local function list(t) table.sort(t);return t end
function __SIM.snap(name)
  local db=R.store();local rec={own={},world={},dirty={},stored={},refs={}}
  for id,t in pairs(db.templates) do
    if t.area and t.area.built then
      local own={};for _,e in ipairs(R.capture(t).entities or {}) do own[#own+1]=key(e.name,e.position,e.direction) end
      rec.own[id]=list(own)
      local saved=t.draft_dirty;rec.dirty[id]=R.check_dirty(t);t.draft_dirty=saved
      local stored={};for _,e in ipairs(t.snapshot.entities or {}) do stored[#stored+1]=key(e.name,e.position,e.direction) end
      rec.stored[id]=list(stored)
      local refs={};for _,r in ipairs(t.children) do refs[#refs+1]=helpers.table_to_json{r.template_id,r.x,r.y,r.direction or 0,
        r.flip_horizontal or false,r.preview_only or false,r.slot_assignments or {},r.wins or {}} end
      rec.refs[id]=table.concat(refs,'|')
    end
  end
  local sf=db.world_surface;local world={}
  local moving={locomotive=true,['cargo-wagon']=true,['fluid-wagon']=true,['artillery-wagon']=true}
  for _,c in ipairs(db.cells or {}) do
    if c.bounds then
      for _,e in pairs(sf.find_entities_filtered{area=c.bounds}) do
        if e.type~='character' and e.type~='entity-ghost' and e.type~='tile-ghost' and e.type~='item-entity' and e.type~='construction-robot'
          and e.type~='logistic-robot' and not moving[e.type] and e.force.name~='Fabric Preview' and e.prototype.selectable_in_game then
          world[#world+1]=key(e.name,e.position,e.direction)
        end
      end
    end
  end
  rec.world=list(world);__SIM[name]=rec
end
local function delta(a,b)
  local n={};for _,k in ipairs(a) do n[k]=(n[k] or 0)+1 end;for _,k in ipairs(b) do n[k]=(n[k] or 0)-1 end
  local gone,new={},{}
  for k,v in pairs(n) do if v>0 then gone[#gone+1]=k..(v>1 and ' x'..v or '') elseif v<0 then new[#new+1]=k..(v<-1 and ' x'..-v or '') end end
  table.sort(gone);table.sort(new)
  if #gone==0 and #new==0 then return nil end
  return {before=#a,after=#b,gone={table.unpack(gone,1,math.min(#gone,8))},new={table.unpack(new,1,math.min(#new,8))},gone_count=#gone,new_count=#new}
end
function __SIM.diff(a,b)
  local x,y=__SIM[a],__SIM[b];local out={own={},rendered={},world=delta(x.world,y.world)}
  local names={};for id,t in pairs(R.store().templates) do names[id]=t.name end
  for id,own in pairs(y.own) do
    if x.own[id] then out.own[#out.own+1]={id=id,name=names[id],change=delta(x.own[id],own)}
    elseif not y.dirty[id] then out.rendered[#out.rendered+1]={id=id,name=names[id],change=delta(y.stored[id],own)} end
  end
  for _,list in pairs{out.own,out.rendered} do for i=#list,1,-1 do if not list[i].change then table.remove(list,i) end end end
  local dirty={};for id,d in pairs(y.dirty) do dirty[tostring(id)]=d end;out.dirty=dirty
  out.dirty_changed={};out.refs_changed={}
  for id,d in pairs(y.dirty) do if x.dirty[id]~=nil and x.dirty[id]~=d then out.dirty_changed[#out.dirty_changed+1]=names[id] end end
  for id,r in pairs(y.refs) do if x.refs[id]~=nil and x.refs[id]~=r then out.refs_changed[#out.refs_changed+1]=names[id] end end
  rcon.print(helpers.table_to_json(out))
end
"""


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


# Gestures that are meant to change a template's own objects. Every other gesture must leave them as they were
# (CLAUDE.md: "Only the player's own gesture changes a template's own objects").
EDITS_OWN = {"edit_discard", "edit_checkout", "edit_bind_blueprint", "edit_refresh_blueprint", "change_reset",
             "patch_accept", "patch_commit", "patch_discard", "cleanup_templates", "hand_stitch"}
# Gestures that only show, open, close or choose: the World must stay exactly as it was.
DISPLAY_ONLY = {"toggle_underlay", "grid_built", "restore_grid", "ref_toggle", "ref_built", "library_select", "library_close", "tab_close",
                "show_usages", "usages_close", "usage_focus", "metadata_open", "metadata_close", "template_changes",
                "tune", "tuning", "tuning_target", "fabric_controls_close", "placement_picker", "placement_search",
                "placement_position", "placement_positions", "placement_position_pick", "placement_toggle_preview",
                "placement_close", "placement_pick", "placement_template", "placement_offset", "placement_preview_only",
                "placement_transform_preview", "slot_open", "slot_preview_open", "overlap_goto", "neighbor_goto",
                "change_goto", "toggle_neighbors", "highlight_style", "remove_cancel", "slot_delete_ask",
                "slot_delete_cancel", "slot_rename_open", "category_new", "category_close", "edit_current", "close",
                "hover", "leave", "press"}
PENDING = re.compile(r"(\d+) pending change")


def broken(sim, action, before_state, state, view):
    """The checks that need Fabric's own data: what changed that no gesture of this kind may change."""
    found = []
    d = sim.diff("before", "after")
    if "failed" in d:
        return [("oracle failed", "oracle", d["failed"])]
    for entry in d.get("own") or []:
        if action not in EDITS_OWN:
            c = entry["change"]
            found.append(("own objects changed", (action, entry["name"]),
                f'{entry["name"]}: {c["before"]} own objects became {c["after"]} although the gesture edits nothing; '
                f'gone {c["gone_count"]}: {", ".join(c["gone"])}; new {c["new_count"]}: {", ".join(c["new"])}'))
    for entry in d.get("rendered") or []:
        c = entry["change"]
        found.append(("opened template differs from what is stored", entry["name"],
            f'{entry["name"]} shows {c["after"]} own objects, its stored version {c["before"]}, and it says it has no '
            f'unstitched edit; missing {c["gone_count"]}: {", ".join(c["gone"])}; extra {c["new_count"]}: {", ".join(c["new"])}'))
    quiet = not before_state.get("job") and not state.get("job") and state.get("build_mode") == "instant"
    if d.get("world") and action in DISPLAY_ONLY and quiet:
        c = d["world"]
        found.append(("World changed by a display-only gesture", action,
            f'{c["before"]} objects in the instance squares became {c["after"]}; gone: {", ".join(c["gone"])}; '
            f'new: {", ".join(c["new"])}'))
    selected = state.get("selected_template")
    shown = [int(m.group(1)) for e in view["elements"] if e.get("caption") for m in [PENDING.search(e["caption"])] if m]
    truth = (d.get("dirty") or {}).get(str(selected)) if selected else None
    if shown and truth is not None and (shown[0] > 0) != truth:
        found.append(("pending count disagrees", action,
            f'the editor says "{shown[0]} pending changes" while the template '
            + ("has unstitched edits" if truth else "equals what is stored")))
    return found


def gesture(sim, kind, number, argument=None, check=True):
    """One gesture, then wait for Fabric to finish. Returns what a player could notice, and with check=True what the
    oracle found broken."""
    before_view, before_state = sim.call("view"), sim.call("state")
    action = kind if kind in ("hover", "leave", "press") else next(
        (e.get("action") for e in before_view["elements"] if e["i"] == number), None)
    if check:
        sim.snap("before")
    sim.news()
    arguments = [kind, number] + ([argument] if argument is not None else [])
    result = sim.call("act", *arguments)
    if not result.get("ok"):
        return {"done": False, "why": result.get("reason") or result.get("raised"), "hint": result.get("tooltip")}
    state, stuck = sim.settle()
    view = sim.call("view")
    said, errors = sim.news()
    found = []
    if check:
        sim.snap("after")
        found = broken(sim, action, before_state, state, view)
    return {"done": True, "said": said, "errors": errors, "state": state, "view": view, "stuck": stuck,
            "action": action, "broken": found,
            "changed": comparable(before_view, before_state) != comparable(view, state)}


def report(outcome):
    if not outcome["done"]:
        print("not possible: " + outcome["why"] + (f' ({outcome["hint"]})' if outcome.get("hint") else ""))
        return
    for line in outcome["said"]:
        print("game says: " + line)
    for line in outcome["errors"]:
        print("log: " + line)
    for kind, _, text in outcome.get("broken", []):
        print(f"BROKEN ({kind}): {text}")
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
        if patches and not sim.save:  # a player's own save may hold changes of the World on purpose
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
                    before_state = sim.call("state")
                    sim.snap("before")
                    sim.call("mine", thing["name"], thing["x"], thing["y"])
                    state, stuck = sim.settle()
                    said, errors = sim.news()
                    sim.snap("after")
                    outcome = {"done": True, "said": said, "errors": errors, "state": state, "stuck": stuck, "changed": True,
                               "broken": broken(sim, "mine", before_state, state, sim.call("view"))}
                    kind = "mine"
                elif roll < 0.15 and hovers:
                    e = rng.choice(hovers)
                    what, kind = "hover " + label(e), "hover"
                    outcome = gesture(sim, "hover", e["i"])
                elif roll < 0.20 and (state.get("player") or {}).get("opened") == 16:  # a Fabric window is open
                    what, kind = "press E", "press"
                    outcome = gesture(sim, "press", 0, rng.random() < 0.5)
                elif options:
                    weights = [1 / (1 + tried.get(label(e), 0)) ** 2 for e in options]
                    e = rng.choices(options, weights)[0]
                    tried[label(e)] = tried.get(label(e), 0) + 1
                    kind, argument = e["gesture"], None
                    if kind == "select":
                        if not e.get("items"):
                            continue
                        # Picking the item already shown raises no event in the game: offer only the others.
                        others = [i for i in range(1, len(e["items"]) + 1) if i != e.get("selected")]
                        if not others:
                            continue
                        argument = rng.choice(others)
                        what = f'pick {e["items"][argument - 1]!r} in {label(e)}'
                    elif kind == "text":
                        argument = rng.choice(["Sim template", "x", "", "Trash sender", "ä/#[item=iron-plate]"])
                        what = f"type {argument!r} into {label(e)}"
                    elif kind == "drag":
                        argument = {"x": 400, "y": rng.randint(0, 2000)}
                        what = f'drag {label(e)} to y {argument["y"]}'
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
                for check, key, text in outcome.get("broken", []):
                    found(check, key, f'after "{what}": {text}', path, episode)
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
                if kind == "press" and not outcome["changed"] and not outcome["said"] and not outcome["errors"]:
                    found("E closes nothing", "press", f'"{what}" with a Fabric window open changed nothing a player could see', path, episode)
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
             f"{episodes} episodes of up to {steps} gestures each, every episode on a fresh copy of {sim.source()}.", ""]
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
    parser.add_argument("--package", default="newest",
                        help='"newest" (default): the save the player wrote last, in any test package; "fresh": the '
                             'start package; or a package folder, a save in one, or a package zip')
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
        print(f"running in {sim.dir}, from {sim.source()}")
    elif command == "stop":
        sim.stop()
    elif command == "checks":
        import checks
        checks.run(sim, options.keep, *arguments[:2])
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
        elif command == "press":  # E: closes the newest Fabric window (argument "key-first": key event before the close)
            report(gesture(sim, "press", 0, bool(arguments and arguments[0] == "key-first")))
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
