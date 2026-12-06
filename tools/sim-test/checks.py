"""Do/undo and compute-two-ways checks on a fresh copy of the save (`sim.py checks`).

Do/undo: a step and its undo leave the Template Library as it was: the open template's own objects, its references,
whether it has unstitched edits, and the World.
Two ways: what one part of Fabric computes equals what another part computes for the same thing: the preview of a
reference against where it lands; what the cursor pastes against what is stored; a template against what its
instances build in the World; Stitch without an edit against no change at all.
"""
import json
import re
import time

import sim as S

GHOSTS = r"""
local R=__SIM_R
function __SIM.ghosts(name)
  local p=game.players[%d];local s=storage.players[p.index];local t=s.parent_template;local area=t and t.area
  local out={}
  if area then
    local sf=R.store().collection_surface
    for _,e in pairs(sf.find_entities_filtered{area=area.edit_bounds,force='Fabric Preview'}) do
      local n=e.type=='entity-ghost' and e.ghost_name or e.name
      out[#out+1]=n..' '..(e.position.x-area.center.x)..','..(e.position.y-area.center.y)..' '..e.direction
    end
    for _,g in pairs(area.groups or {}) do for _,e in ipairs(g.entities or {}) do if e.valid then
      out[#out+1]=e.name..' '..(e.position.x-area.center.x)..','..(e.position.y-area.center.y)..' '..e.direction
    end end end
    for _,e in ipairs(area.blocked or {}) do out[#out+1]=e.name..' '..e.position.x..','..e.position.y..' '..(e.direction or 0) end
  end
  table.sort(out);__SIM[name]=out
end
function __SIM.minus(a,b,out)
  local n={};for _,k in ipairs(__SIM[b]) do n[k]=(n[k] or 0)+1 end
  local r={};for _,k in ipairs(__SIM[a]) do if (n[k] or 0)>0 then n[k]=n[k]-1 else r[#r+1]=k end end
  __SIM[out]=r
end
function __SIM.same(a,b)
  __SIM.minus(a,b,'_ab');__SIM.minus(b,a,'_ba')
  rcon.print(helpers.table_to_json{only_first={table.unpack(__SIM._ab,1,8)},only_second={table.unpack(__SIM._ba,1,8)},
    first=#__SIM[a],second=#__SIM[b],n_first=#__SIM._ab,n_second=#__SIM._ba})
end
"""

# Every instance against what its templates hold. An object missing on the map is fine when a change or "No room"
# lists it, or when it yields to another template's object of the instance: where the two share ground, or where
# two rail signals guard the same rail end and the game lets only one stand (The Grid's beside Provider block's in
# Instance 4 of Max's save). The World composes an instance's templates in order and a later one takes the ground,
# as the player builds over the base grid in the Template Library. (The code is sent as one line: no Lua comments.)
WORLD = r"""
local R=__SIM_R;local db=R.store();local sf=db.world_surface;local out={}
for ci,cell in ipairs(db.cells or {}) do
  local explained={}
  for _,ref in ipairs(cell.items or {}) do for _,c in ipairs(ref.patches or {}) do local e=c.before
    if e and e.position then explained[e.name..' '..e.position.x..','..e.position.y]=true end end end
  local missing,wanted,outside={},0,0;local b=cell.bounds
  local function reach(n) local pr=prototypes.entity[n];local c=pr and pr.collision_box
    return c and math.max(-c.left_top.x,-c.left_top.y,c.right_bottom.x,c.right_bottom.y) or 0.5 end
  local own={}
  for _,ref in ipairs(cell.items or {}) do if not ref.neighbor and not ref.neighbor_group and not ref.preview_only then
    for _,e in ipairs(R.reference_snapshot(cell,ref).entities or {}) do own[#own+1]={ref=ref,e=e,r=reach(e.name)} end
  end end
  local signal={['rail-signal']=true,['rail-chain-signal']=true}
  local function yields(ref,e)
    local r=reach(e.name)
    for _,o in ipairs(own) do if o.ref~=ref and math.abs(o.e.position.x-e.position.x)<r+o.r-0.01
      and math.abs(o.e.position.y-e.position.y)<r+o.r-0.01 then return true end end
    local kind=prototypes.entity[e.name] and prototypes.entity[e.name].type
    if not signal[kind] then return false end
    local p={x=cell.center.x+e.position.x,y=cell.center.y+e.position.y}
    if sf.can_place_entity{name=e.name,position=p,direction=e.direction,force='player',
      build_check_type=defines.build_check_type.manual} then return false end
    for _,o in ipairs(own) do
      local ok=prototypes.entity[o.e.name]
      if o.ref~=ref and ok and signal[ok.type] and math.abs(o.e.position.x-e.position.x)<=2.5
        and math.abs(o.e.position.y-e.position.y)<=2.5
        and sf.find_entity(o.e.name,{cell.center.x+o.e.position.x,cell.center.y+o.e.position.y}) then return true end
    end
  end
  for _,ref in ipairs(cell.items or {}) do if not ref.neighbor and not ref.neighbor_group and not ref.preview_only then
    for _,e in ipairs(R.reference_snapshot(cell,ref).entities or {}) do
      local proto=prototypes.entity[e.name]
      if proto and proto.flags and not proto.flags['not-selectable-in-game'] then
        wanted=wanted+1
        local p={x=cell.center.x+e.position.x,y=cell.center.y+e.position.y}
        local k=e.name..' '..e.position.x..','..e.position.y
        local inside=b and p.x>=b.left_top.x and p.x<=b.right_bottom.x and p.y>=b.left_top.y and p.y<=b.right_bottom.y
        if not inside then outside=outside+1
        elseif #sf.find_entities_filtered{name=e.name,area={{p.x-0.05,p.y-0.05},{p.x+0.05,p.y+0.05}}}==0 and not explained[k] and not explained[e.name..' '..p.x..','..p.y] and not yields(ref,e) then
          missing[#missing+1]=k..' ('..R.ref_name(ref)..')'
        end
      end
    end
  end end
  out[#out+1]={instance=ci,wanted=wanted,missing=#missing,first={table.unpack(missing,1,8)}}
end
rcon.print(helpers.table_to_json(out))
"""


class Checks:
    def __init__(self, sim, template="Bay spine", reference="Refuel"):
        self.sim = sim
        self.template, self.reference = template, reference
        self.results = []  # (verdict, title, detail)

    # ---- reading and acting -------------------------------------------------------------------------------------

    def lua(self, code):
        return self.sim.fabric_lua(code).strip()

    def elements(self, pattern=".", action=None):
        out = []
        for e in self.sim.call("view")["elements"]:
            if not e.get("gesture") or e.get("enabled") is False:
                continue
            text = re.sub(r"\[/?[a-z-]+(=[^\]]*)?\]\s*", "", e.get("caption") or "") + " | " + (e.get("tooltip") or "")
            if (action is None or e.get("action") == action) and re.search(pattern, text):
                out.append(e)
        return out

    def click(self, pattern=".", action=None, index=0):
        found = self.elements(pattern, action)
        if len(found) <= index:
            return None
        outcome = S.gesture(self.sim, found[index]["gesture"], found[index]["i"])
        for kind, _, text in outcome.get("broken", []):
            self.results.append(("FAIL", f"after {action or pattern}: {kind}", text))
        return outcome

    def snap(self, name):
        self.sim.snap(name)

    def same(self, a, b):
        """What differs between two records: own objects, references, unstitched edits, World."""
        d = self.sim.diff(a, b)
        if "failed" in d:
            return d["failed"]
        parts = []
        for entry in d.get("own") or []:
            c = entry["change"]
            parts.append(f'{entry["name"]}: own objects {c["before"]} -> {c["after"]}, gone {c["gone"]}, new {c["new"]}')
        if d.get("refs_changed"):
            parts.append("references differ: " + ", ".join(d["refs_changed"]))
        if d.get("dirty_changed"):
            parts.append("unstitched-edit state differs: " + ", ".join(d["dirty_changed"]))
        if d.get("world"):
            c = d["world"]
            parts.append(f'World {c["before"]} -> {c["after"]}, gone {c["gone"]}, new {c["new"]}')
        return "; ".join(parts)

    def verdict(self, title, problem, passed_detail=""):
        self.results.append(("FAIL" if problem else "ok", title, problem or passed_detail))
        print(("FAIL " if problem else "ok   ") + title + (": " + problem if problem else ""), flush=True)

    def open_template(self):
        """Clears stopped work and makes sure a template is open in the Library."""
        for _ in range(4):
            if self.sim.call("state").get("job") and not self.click(action="job_retry"):
                self.click(action="job_leave")
        def editor_open():
            return any("pending change" in (e.get("caption") or "") for e in self.sim.call("view")["elements"])
        if not editor_open():
            self.click(action="edit_current")
        if not editor_open():
            self.click(action="collection")
            self.click(r"^Edit ", "library_select")
        tabs = self.elements(rf"^{re.escape(self.template)} \|", "library_select")
        if tabs:
            self.click(rf"^{re.escape(self.template)} \|", "library_select")
        tid = self.sim.call("state").get("selected_template")
        name = self.lua(f"rcon.print(__SIM_R.template({tid}).name)") if tid else None
        return tid, name

    def dirty(self, tid):
        return self.lua(f"local t=__SIM_R.template({tid});local d=t.draft_dirty;local r=__SIM_R.check_dirty(t);"
                        f"t.draft_dirty=d;rcon.print(tostring(r or __SIM_R.dirty(t)))") == "true"

    def ghosts(self, name):
        self.lua(f"__SIM.ghosts('{name}')")

    def compare_ghosts(self, a, b):
        d = json.loads(self.lua(f"__SIM.same('{a}','{b}')"))
        if not d["n_first"] and not d["n_second"]:
            return ""
        return (f'{d["n_first"]} only before {d["only_first"]}, {d["n_second"]} only after {d["only_second"]}')

    # ---- the checks ---------------------------------------------------------------------------------------------

    def toggles_twice(self):
        for action in ("toggle_underlay", "grid_built", "ref_toggle", "ref_built", "ref_member"):
            for index in range(len(self.elements(action=action))):
                self.snap("start")
                tip = self.elements(action=action)[index].get("tooltip", "")[:60]
                self.click(action=action, index=index)
                self.click(action=action, index=index)
                self.snap("end")
                self.verdict(f'{action} twice ("{tip}…") leaves everything as it was', self.same("start", "end"))

    def add_then_remove(self, how):
        """Adds a reference (fixed position or placed freely), checks where it lands, removes it again."""
        self.snap("start")
        self.ghosts("g0")
        if not self.click(action="add"):
            return self.verdict(f"add a reference ({how})", "no enabled '+ Reference a Template'")
        self.click(action="placement_picker")
        picks = self.elements(action="placement_pick")
        if not picks:
            self.click(action="placement_close")
            return self.verdict(f"add a reference ({how})", "the template picker lists nothing")
        names = [re.sub(r"\[/?[a-z-]+(=[^\]]*)?\]\s*|\s*\|.*", "", p.get("caption") or "").strip() for p in picks]
        index = names.index(self.reference) if self.reference in names else len(picks) - 1
        name = names[index]
        self.click(action="placement_pick", index=index)
        if how == "fixed position":
            self.ghosts("g1")  # the preview of where it lands
            self.lua("__SIM.minus('g1','g0','preview')")
            self.click(action="placement_confirm")
        else:
            self.click(action="placement_positions")
            self.click(r"^Custom", "placement_position_pick")
            self.click(action="placement_confirm")
            tid = self.sim.call("state").get("selected_template")
            pasted = self.lua(PASTE % (S.PLAYER, tid))
            if not pasted.startswith("ok"):
                self.click(action="placement_close")
                return self.verdict(f"add {name} placed freely", "the cursor could not paste: " + pasted)
            self.sim.settle()
        self.snap("added")
        lost = self.same("start", "added")
        lost = "; ".join(p for p in lost.split("; ") if p.split(":")[0] and "own objects" in p)
        self.verdict(f"adding {name} ({how}) leaves the template's own objects as they were", lost)
        self.ghosts("g2")
        self.lua("__SIM.minus('g2','g0','landed')")
        if how == "fixed position":
            self.verdict(f"{name} lands exactly where its preview stood", self.compare_ghosts("preview", "landed"))
        else:
            # A piece pasted onto a preview ghost that already stood there (the same piece of another reference) shares
            # that ghost: one preview ghost per spot. It is not new after the paste, so it is not counted as pasted.
            self.lua("__SIM.minus('pasted','g0','pasted')")
            self.verdict(f"{name} lands exactly where the cursor pasted it", self.compare_ghosts("pasted", "landed"))
        self.snap("before_remove")
        removes = self.elements(r"Remove ", "remove")
        if not removes:
            return self.verdict(f"remove {name} again", "no Remove control on its row")
        self.click(r"Remove ", "remove", index=len(removes) - 1)
        asked = [e.get("tooltip") for e in self.elements(action="remove_confirm")]
        popup = self.lua("rcon.print(game.players[1].gui.screen.fabric_remove_confirm and 'popup' or '')")
        wrong = [t for t in asked if "instance" in (t or "")]
        self.verdict(f"removing {name} asks in its row, in the template's words, no pop-up",
                     "" if asked and not wrong and "popup" not in popup else f"question {asked!r}, {popup or 'no pop-up'}")
        self.click(action="remove_cancel")
        self.snap("cancelled")
        self.verdict(f"asking to remove {name} and cancelling changes nothing", self.same("before_remove", "cancelled"))
        self.click(r"Remove ", "remove", index=len(removes) - 1)
        self.click(action="remove_confirm")
        self.snap("end")
        self.verdict(f"adding {name} ({how}) and removing it leaves everything as it was", self.same("start", "end"))

    def overlap_choice(self):
        if not self.elements(action="overlap_win"):
            return self.verdict("choosing an overlapping piece and choosing back", "", "skipped: no overlap here")
        self.snap("start")
        self.click(action="overlap_win")
        self.click(action="overlap_win")
        self.snap("end")
        self.verdict("choosing an overlapping piece and choosing back leaves everything as it was", self.same("start", "end"))

    def overlap_choice_in_world(self, tid, name):
        # The editor and the World build the same piece where two references overlap (Exit lane in Max's save).
        if not self.elements(action="overlap_win"):
            return self.verdict("a chosen overlapping piece is built in the World", "", "skipped: no overlap here")
        self.click(action="overlap_win")
        self.click(action="template_changes")
        if not self.click(action="edit_commit"):
            return self.verdict(f"Stitch of a piece chosen in {name}", "no enabled Stitch after choosing")
        self.world_holds_templates(f" after a piece of {name} was chosen and stitched")

    def discard(self, tid, name):
        if self.dirty(tid):
            return self.verdict(f"Discard after an edit of {name}", "", "skipped: the save holds unstitched edits there")
        self.snap("start")
        self.lua(f"local t=__SIM_R.template({tid});local a=t.area;local sf=__SIM_R.store().collection_surface;"
                 f"local p=sf.find_non_colliding_position('wooden-chest',a.center,40,1);"
                 f"sf.create_entity{{name='wooden-chest',position=p,force=game.players[{S.PLAYER}].force}};"
                 f"storage.players[{S.PLAYER}].template_dirty=true")
        self.sim.settle()
        self.click(action="template_changes")  # Discard sits in the list of changes
        if not self.click(action="edit_discard"):
            return self.verdict(f"an edit of {name} and Discard", "no enabled Discard Changes after the edit")
        self.snap("end")
        self.verdict(f"an edit of {name} and Discard leave everything as it was", self.same("start", "end"))

    def stitch_without_edit(self, tid, name):
        if self.dirty(tid):
            return self.verdict(f"Stitch without an edit of {name}", "", "skipped: the save holds unstitched edits there")
        self.snap("start")
        self.click(action="template_changes")
        if not self.click(action="edit_commit"):
            return self.verdict(f"Stitch without an edit of {name}", "", "skipped: Stitch is greyed out (nothing to stitch)")
        self.snap("end")
        self.verdict(f"Stitch without an edit of {name} changes nothing", self.same("start", "end"))

    def world_holds_templates(self, when=""):
        for cell in json.loads(self.lua(WORLD)):
            problem = (f'{cell["missing"]} of {cell["wanted"]} objects its templates hold are missing and not listed '
                       f'as a change or "No room": {cell["first"]}') if cell["missing"] else ""
            self.verdict(f'Instance {cell["instance"]} stands as its templates say{when}', problem)

    def run(self):
        S.Sim.snap(self.sim, "boot")  # defines the oracle
        self.lua(GHOSTS % S.PLAYER)
        # In the save as it comes, before its stopped work is released and Fabric's one-time repairs run.
        self.world_holds_templates(" (save as it comes)")
        tid, name = self.open_template()
        if not tid:
            return self.verdict("open a template in the Library", "no template could be opened")
        print(f"working in {name}", flush=True)
        self.toggles_twice()
        self.add_then_remove("fixed position")
        self.add_then_remove("placed freely")
        self.overlap_choice()
        self.discard(tid, name)
        self.stitch_without_edit(tid, name)
        self.world_holds_templates()
        self.overlap_choice_in_world(tid, name)


# Pastes the template in the cursor at the template's center, turned (direction 8) and as a shift-build
# (superforced): the way that replaced the template's own objects in Max's Bay spine. Records what the game built.
PASTE = r"""
local p=game.players[%d];local t=__SIM_R.template(%d);local a=t.area;local sf=p.surface
local before={};for _,e in pairs(sf.find_entities_filtered{area=a.edit_bounds}) do if e.unit_number then before[e.unit_number]=true end end
local ok,err=pcall(function() p.build_from_cursor{position=a.center,direction=8,build_mode=defines.build_mode.superforced} end)
local out={}
for _,e in pairs(sf.find_entities_filtered{area=a.edit_bounds}) do
  if e.unit_number and not before[e.unit_number] and e.force.name~='Fabric Preview' then
    local n=e.type=='entity-ghost' and e.ghost_name or e.name
    out[#out+1]=n..' '..(e.position.x-a.center.x)..','..(e.position.y-a.center.y)..' '..e.direction
  end
end
table.sort(out);__SIM.pasted=out
rcon.print(ok and ('ok '..#out) or tostring(err))
"""


def run(sim, keep=False, template="Bay spine", reference="Refuel"):
    sim.stop()
    sim.setup()
    sim.start()
    print(f"checks on a fresh copy of {sim.source()}", flush=True)
    checks = Checks(sim, template, reference)
    started = time.time()
    try:
        checks.run()
    finally:
        if not keep:
            sim.stop()
    failed = [r for r in checks.results if r[0] == "FAIL"]
    out = sim.dir.parent / f"{sim.dir.name}-checks"
    out.mkdir(exist_ok=True)
    lines = [f"# Do/undo and two-way checks", "", f"On a fresh copy of {sim.source()}, "
             f"{int(time.time() - started)} s.", ""]
    lines += [f"- **{v}** {t}" + (f": {d}" if d else "") for v, t, d in checks.results]
    (out / "checks.md").write_text("\n".join(lines) + "\n")
    print(f"{len(failed)} failed of {len(checks.results)}: {out / 'checks.md'}")
