local S=require('__fabric-ui-playground__/snapshots')
local D=require('__fabric-ui-playground__/diff')
local G=require('__fabric-ui-playground__/ghosts')
local Slots=require('__fabric-ui-playground__/slots')
local seeds=require('__fabric-ui-playground__/fixtures/library')
local Versions=require('__fabric-ui-playground__/templater_versions')
local BlueprintRecords=require('__fabric-ui-playground__/blueprint_records')
local Builder=require('__fabric-ui-playground__/builder')
local InstantRetirement=require('__fabric-ui-playground__/instant_retirement')
local RobotBuilder=require('__fabric-ui-playground__/robot_builder')
local ReferenceClaims=require('__fabric-ui-playground__/reference_claims')
local Links=require('__fabric-ui-playground__/link_ports')
local Floor=require('__fabric-ui-playground__/floor')
local InstanceDelete=require('__fabric-ui-playground__/instance_delete')
local M={}
local function queue(task)
  local job=storage.fabric_job
  job.tasks[#job.tasks+1]=task
end
local function insert_tasks(tasks)
  local job=storage.fabric_job
  for i=#tasks,1,-1 do table.insert(job.tasks,job.index+1,tasks[i]) end
end
local function tile_tasks(tasks,sf,bounds,name)
  for x=math.floor(bounds.left_top.x),math.ceil(bounds.right_bottom.x)-1,32 do
    for y=math.floor(bounds.left_top.y),math.ceil(bounds.right_bottom.y)-1,32 do
      tasks[#tasks+1]={kind='floor',surface=sf,bounds={left_top={x=x,y=y},right_bottom={x=math.min(x+32,bounds.right_bottom.x),y=math.min(y+32,bounds.right_bottom.y)}},name=name}
    end
  end
end
local function box(center,w,h,pad)
  pad=pad or 0
  return {left_top={x=center.x-w/2-pad,y=center.y-h/2-pad},right_bottom={x=center.x+w/2+pad,y=center.y+h/2+pad}}
end
local function floor(surface,bounds,name,filter)
  local tiles={}
  for x=math.floor(bounds.left_top.x),math.ceil(bounds.right_bottom.x)-1 do
    for y=math.floor(bounds.left_top.y),math.ceil(bounds.right_bottom.y)-1 do
      if not filter or filter({x=x,y=y}) then tiles[#tiles+1]={name=name,position={x,y}} end
      if #tiles==8192 then surface.set_tiles(tiles,false,false,true,false);tiles={} end
    end
  end
  if #tiles>0 then surface.set_tiles(tiles,false,false,true,false) end
end
local function generate(surface,bounds)
  local mid={x=(bounds.left_top.x+bounds.right_bottom.x)/2,y=(bounds.left_top.y+bounds.right_bottom.y)/2}
  surface.request_to_generate_chunks(mid,math.ceil(math.max(bounds.right_bottom.x-bounds.left_top.x,bounds.right_bottom.y-bounds.left_top.y)/64)+1)
  surface.force_generate_chunk_requests()
end
local function surface(name)
  return game.surfaces[name] or game.create_surface(name,{width=0,height=0,peaceful_mode=true,
    autoplace_settings={entity={treat_missing_as_default=false,settings={}},decorative={treat_missing_as_default=false,settings={}}}})
end
local function hide_planning_surface(surface)
  for _,force in pairs(game.forces) do
    if not force.get_surface_hidden(surface) then force.set_surface_hidden(surface,true) end
  end
end
local function owned_scratch_surface(key,label)
  local db=M.store()
  local owned=db[key]
  if owned and owned.valid then
    hide_planning_surface(owned)
    return owned
  end
  local name,index=label,1
  while game.surfaces[name] do
    index=index+1
    name=label..' '..index
  end
  db[key]=surface(name)
  hide_planning_surface(db[key])
  return db[key]
end
-- Retire the experimental World layer without changing the visible map.
-- Keep full snapshots (including currently hidden content) for recovery.
function M.retire_world_rows()
  local db=storage.fabric_snapshot;if not db then return false end
  local changed=false
  for _,cell in ipairs(db.cells or {}) do
    local removed={};local keep={}
    for index,ref in ipairs(cell.items) do
      if ref.world_snapshot then
        db.retired_world_rows=db.retired_world_rows or {}
        db.retired_world_rows[#db.retired_world_rows+1]={cell=cell.id,index=index,ref=S.copy(ref)}
        removed[ref.id]=true;changed=true
      else keep[#keep+1]=ref end
    end
    if next(removed) then
      local baseline=cell.baseline
      if baseline then
        local deletions={}
        for _,e in ipairs(baseline.entities or {}) do
          if removed[(cell.owners or {})[e.name..'@'..D.key(e)]] then deletions[#deletions+1]={before=e} end
        end
        for _,t in ipairs(baseline.tiles or {}) do
          if removed[(cell.owners or {})['tile/'..t.name..'@'..D.key(t)]] then deletions[#deletions+1]={before=t,tile=true} end
        end
        cell.baseline=D.apply(baseline,deletions)
      end
      for k,owner in pairs(cell.owners or {}) do if removed[owner] then cell.owners[k]=nil end end
      cell.items=keep
    end
  end
  if changed then M.scan_patches() end
  return changed
end
function M.store() return storage.fabric_snapshot end
function M.template(id) return M.store().templates[id] end
-- The grid template whose floor T's Base grid row shows, and the tile its World instances get (nil: no floor).
function M.floor_grid(t) return t and t.origin_id and M.store().templates[t.origin_id] end
function M.world_floor() local db=M.store();return Floor.tile(db.world_origin and db.templates[db.world_origin]) end
function M.ref_name(ref)
  if ref.neighbor_group then return "Neighbors" end
  if ref.neighbor then local c=M.store().cells[ref.neighbor];return 'Neighbor · '..c.name end
  local t=M.template(ref.template_id);return t and t.name or 'Missing template'
end
local function prepare_ref(ref)
  ref.name=M.ref_name(ref)
  ref.icon=ref.neighbor and 'utility/expand' or M.template(ref.template_id).icon
  ref.overrides={};ref.override_fixture_v2=true
  return ref
end
-- A new reference with the next id (a slot fill, Slots.fill).
function M.make_ref(ref)
  local db=M.store();ref.id=db.next_ref;db.next_ref=db.next_ref+1
  ref.flip_horizontal=ref.flip_horizontal or false;ref.flip_vertical=ref.flip_vertical or false
  return prepare_ref(ref)
end
-- Saves from before slot fills kept a template's slot previews in t.slot_previews, shown only. They become context
-- fills, stored as they are (in the stored and the edited references alike), so nothing becomes a pending change.
function M.migrate_slot_previews()
  local db=M.store();if not db or not db.templates then return end
  for _,t in ipairs(M.catalog()) do if t.slot_previews and next(t.slot_previews) then
    for i,id in pairs(t.slot_previews) do
      local slot=(t.slot_definitions or {})[i];local filler=M.template(id)
      if slot and slot.anchor and filler and filler.slot_anchor and not Slots.fill_ref(t.children,i) then
        local transform=Slots.transform(slot,filler)
        local ref=M.make_ref{template_id=id,x=transform.x,y=transform.y,direction=transform.direction,preview_only=true,slot=i}
        t.children[#t.children+1]=ref
        t.committed_refs=t.committed_refs or {};local copy=S.copy(ref);t.committed_refs[#t.committed_refs+1]=copy
      end
    end
    t.slot_previews=nil
  end end
end
function M.catalog()
  local out={};for _,id in ipairs(M.store().order) do out[#out+1]=M.template(id) end;return out
end
function M.layers(id,seen,assignments)
  seen=seen or {};assert(not seen[id],'Recursive template reference')
  local t=assert(M.template(id),'Missing template');seen[id]=true
  -- Roboports marked as neighbour links are built only as a link (link_ports.lua), never with the rest.
  local out={{snapshot=Links.strip(t)}}
  -- What the user of t fills into a slot passed on from a reference is filled in there (Slots.list).
  local inner,outer=Slots.split(t,assignments)
  for _,ref in ipairs(t.committed_refs) do
    if not ref.preview_only then
    for _,layer in ipairs(M.layers(ref.template_id,seen,inner[ref.id])) do
      local snap=S.transform(layer.snapshot,ref)
      -- What lost where two references overlap, as the player chose in the editor (ref.drop, M.choose_overlap).
      if ref.drop and next(ref.drop) then
        local kept={};for _,e in ipairs(snap.entities or {}) do if not ref.drop[M.overlap_key(e)] then kept[#kept+1]=e end end
        snap.entities=kept
      end
      out[#out+1]={snapshot=snap,reference=ref.id,slot=layer.slot and outer[ref.id][layer.slot]}
    end
    end
  end
  for _,layer in ipairs(Slots.layers(t,assignments,seen)) do out[#out+1]=layer end
  seen[id]=nil;return out
end
-- Whether template `id` is built from `target`. A reference shown only as a preview is a building aid in
-- the editor, not a part: it counts only when `previews` is set (to find the editors that draw `target`).
function M.depends(id,target,seen,previews)
  if id==target then return true end
  seen=seen or {};if seen[id] then return false end;seen[id]=true
  for _,ref in ipairs(M.template(id).children) do if previews or not ref.preview_only then
    if M.depends(ref.template_id,target,seen,previews) then return true end
    for _,filler in pairs(ref.slot_assignments or {}) do if M.depends(filler,target,seen,previews) then return true end end
  end end
  return false
end
function M.flatten(id,assignments)
  local db=M.store();db.preview_cache=db.preview_cache or {}
  if not assignments and db.preview_cache[id] then return S.copy(db.preview_cache[id]) end
  local layers=M.layers(id,nil,assignments)
  if #layers==1 then return S.copy(layers[1].snapshot) end
  -- Resolve overlaps through the same native build rules as the editor before
  -- making a cursor blueprint; concatenation can contain colliding duplicates.
  local sf=surface('Fabric Preview Composition')
  hide_planning_surface(sf)
  local bounds={left_top={x=0,y=0},right_bottom={x=0,y=0}}
  for _,layer in ipairs(layers) do
    local b=S.bounds(layer.snapshot)
    bounds.left_top.x=math.min(bounds.left_top.x,b.left_top.x-4)
    bounds.left_top.y=math.min(bounds.left_top.y,b.left_top.y-4)
    bounds.right_bottom.x=math.max(bounds.right_bottom.x,b.right_bottom.x+4)
    bounds.right_bottom.y=math.max(bounds.right_bottom.y,b.right_bottom.y+4)
  end
  generate(sf,bounds);S.clear(sf,bounds);floor(sf,bounds,'refined-concrete')
  for _,layer in ipairs(layers) do S.place(sf,game.forces.player,layer.snapshot,{x=0,y=0}) end
  S.settle(sf,game.forces.player)
  local result=S.capture(sf,game.forces.player,bounds,{x=0,y=0})
  S.clear(sf,bounds)
  if not assignments then db.preview_cache[id]=S.copy(result) end
  return result
end
local function stable(v)
  if type(v)~='table' then return tostring(v) end
  local keys={};for k in pairs(v) do keys[#keys+1]=k end
  table.sort(keys,function(a,b) return tostring(a)<tostring(b) end)
  local parts={};for _,k in ipairs(keys) do parts[#parts+1]=tostring(k)..'='..stable(v[k]) end
  return '{'..table.concat(parts,',')..'}'
end
function M.signature(snapshot)
  local parts={};local names={}
  for _,entity in ipairs(snapshot.entities or {}) do
    local e=S.copy(entity);e.entity_number=nil
    if e.direction==0 then e.direction=nil end
    -- Circuit-driven outputs are simulation state, not authored configuration.
    if e.control_behavior and e.control_behavior.circuit_set_filters then e.filters=nil end
    if e.name=='ghost-scanner-ia' or e.name=='cybersyn2-combinator' then e.control_behavior=nil end
    if e.tags then
      e.tags['@i']=nil;e.tags['@e']=nil
      e.tags.fabric_playground_cut_v1=nil
      e.tags.fabric_pg_history_v1=nil
      e.tags.fabric_pg_entity_v1=nil
      if not next(e.tags) then e.tags=nil end
    end
    local text=stable(e);names[entity.entity_number]=text;parts[#parts+1]=text
  end
  for _,wire in ipairs(snapshot.wires or {}) do
    local a=(names[wire[1]] or '?')..':'..wire[2];local b=(names[wire[3]] or '?')..':'..wire[4]
    if a>b then a,b=b,a end;parts[#parts+1]='wire:'..a..'>'..b
  end
  for _,tile in ipairs(snapshot.tiles or {}) do parts[#parts+1]='tile:'..stable(tile) end
  table.sort(parts);return table.concat(parts,'\n')
end
-- The objects that are not the template's own (origin grid, built references) are found by key. The player may remove
-- or replace any of them in the editor, so the keys are rebuilt from what still stands before every capture; a stale
-- key would hide an own object later built on that spot.
local function live_excluded(area)
  local keys={}
  for _,e in pairs(area.origin_entities or {}) do if e.valid and e.name~='fabric-editor-power' then keys[S.entity_key(e)]=true end end
  for _,group in pairs(area.groups or {}) do for _,e in pairs(group.entities or {}) do if e.valid then keys[S.entity_key(e)]=true end end end
  area.excluded=keys
end
-- The keys of what stands in the template's area without being its own, read from what stands there now.
function M.not_own(t) live_excluded(t.area);return t.area.excluded end
function M.capture(t)
  t.capture_serial=(t.capture_serial or 0)+1
  if not t.area or not t.area.built then return S.copy(t.snapshot) end
  live_excluded(t.area)
  return S.capture(M.store().collection_surface,game.forces.player,t.area.edit_bounds,t.area.center,t.area.excluded)
end
local function ref_signature(refs)
  local out={}
  for _,ref in ipairs(refs or {}) do
    out[#out+1]={id=ref.id,template_id=ref.template_id,x=ref.x or 0,y=ref.y or 0,direction=ref.direction or 0,
      flip_horizontal=ref.flip_horizontal or false,flip_vertical=ref.flip_vertical or false,
      preview_only=ref.preview_only or false,slot_assignments=ref.slot_assignments or {},wins=ref.wins or {},
      slots_kept=ref.slots_kept or {},slot=ref.slot~=nil and tostring(ref.slot) or false}
  end
  return stable(out)
end
function M.wins_signature(ref) return stable(ref.wins or {}) end
-- Whether the references differ from the stored ones. The count of pending changes asks this too, never a second
-- comparison of its own: that one read a part-of switch clicked twice (preview_only nil, then true, then false) as a
-- change, and the editor said "1 pending changes" while nothing was to store (fuzz, seed 29).
function M.refs_changed(t) return ref_signature(t.children)~=ref_signature(t.committed_refs) end
function M.dirty(t)
  if t.draft_dirty or M.refs_changed(t) or Links.pending(t) or Floor.pending(t,M.floor_grid(t)) then return true end
  return false
end
function M.check_dirty(t)
  if t.area and t.area.built then
    t.draft_dirty=M.signature(M.capture(t))~=t.area.baseline
  end
  return M.dirty(t)
end
local function clear_underlay(area)
  G.clear(area.underlay);area.underlay={};area.wanted=nil
end
-- The origin grid under a template is built for real in the editor, with power, so a template can be judged in
-- place: is every part powered, is it inside roboport range. The grid's objects belong to no capture (excluded
-- like referenced templates). The player can remove them to build in their place; they come back on the next
-- re-render where the spot is free. Where the template itself occupies a spot, it wins.
local function clear_origin(area)
  for _,e in pairs(area.origin_entities or {}) do
    if e.valid then
      if area.excluded then area.excluded[S.entity_key(e)]=nil end
      e.destroy{raise_destroy=true}
    end
  end
  area.origin_entities=nil;area.origin_out=nil
end
local power_grid
local function place_origin(player,t)
  local area=t.area
  if area.origin_entities then return end
  local sf=M.store().collection_surface
  local data=S.copy(M.flatten(t.origin_id));data.tiles={}
  area.excluded=area.excluded or {}
  -- Pasting over an identical object would rewrite its settings; such spots stay the template's.
  local taken={}
  for _,e in ipairs(data.entities or {}) do
    local p={x=e.position.x+area.center.x,y=e.position.y+area.center.y}
    if sf.find_entity(e.name,p) then taken[p.x..','..p.y]=true end
  end
  local placed={}
  -- 'forced' builds every part that fits; a plain paste builds nothing as soon as one part collides.
  for _,e in ipairs(S.place(sf,player.force,data,area.center,function(p) return S.inside(p,area.edit_bounds) and not taken[p.x..','..p.y] end,'forced')) do
    if e.valid then
      if e.type=='entity-ghost' then e.destroy()
      else
        e.destructible=false;e.rotatable=false -- minable: the player removes grid parts that are in the way of what he builds
        area.excluded[S.entity_key(e)]=true;placed[#placed+1]=e
      end
    end
  end
  area.origin_entities=placed
  -- What of the grid did not stand from the start (the template's own rails where the grid has others, an elevated
  -- rail cut off at the edge) is no gap the player made: "Restore grid" brings it only where it fits now.
  area.origin_out=nil;M.grid_missing(t,true)
  power_grid(player,area,placed)
end
-- The grid's poles hang on each other and on the template's own poles, and every electric network of the grid
-- gets one hidden power source, as on the map. `placed` are grid objects just built; they are in area.origin_entities.
function power_grid(player,area,placed)
  local sf=M.store().collection_surface
  -- As on the map, poles within reach of each other are wired, so the template's own poles hang on the grid.
  for i=1,#placed do
    local pole=placed[i]
    if pole.type=='electric-pole' then
      local reach=pole.prototype.get_max_wire_distance(pole.quality)
      local c=pole.get_wire_connector(defines.wire_connector_id.pole_copper,true)
      for _,other in ipairs(sf.find_entities_filtered{type='electric-pole',position=pole.position,radius=reach,force=player.force}) do
        local dx,dy=pole.position.x-other.position.x,pole.position.y-other.position.y
        if other~=pole and S.inside(other.position,area.edit_bounds)
          and dx*dx+dy*dy<=math.min(reach,other.prototype.get_max_wire_distance(other.quality))^2 then
          c.connect_to(other.get_wire_connector(defines.wire_connector_id.pole_copper,true),false)
        end
      end
    end
  end
  -- One hidden power source per electric network of the grid, so the grid supplies power as it would on the map.
  -- Networks are told by their copper wires, not by electric_network_id: the game renews that id only a tick later,
  -- and a pole put back by "Restore grid" would get a second source on a network that has one.
  local source_at={}
  for _,e in pairs(area.origin_entities) do
    if e.valid and e.name=='fabric-editor-power' then source_at[e.position.x..','..e.position.y]=true end
  end
  local seen={}
  for i=1,#placed do
    local start=placed[i]
    if start.valid and start.type=='electric-pole' and not seen[start.unit_number] then
      local queue,fed={start},false;seen[start.unit_number]=true
      while #queue>0 do
        local pole=table.remove(queue)
        if source_at[pole.position.x..','..pole.position.y] then fed=true end
        for _,c in ipairs(pole.get_wire_connector(defines.wire_connector_id.pole_copper,true).connections) do
          local other=c.target.owner
          if other.valid and other.type=='electric-pole' and not seen[other.unit_number] then seen[other.unit_number]=true;queue[#queue+1]=other end
        end
      end
      if not fed then
        local source=sf.create_entity{name='fabric-editor-power',position=start.position,force=player.force,raise_built=false}
        if source then source.destructible=false;area.origin_entities[#area.origin_entities+1]=source;source_at[start.position.x..','..start.position.y]=true end
      end
    end
  end
end
-- Does this object fit beside what stands there now, the way a player's own build would?
local function fits_beside(sf,force,e,p)
  return sf.can_place_entity{name=e.name,position=p,direction=e.direction or 0,force=force,
    build_check_type=defines.build_check_type.manual}
end
-- Objects of a built reference that did not fit get a second look once the base grid stands: a signal of the
-- reference that sits on a rail of the grid is refused while the grid is not there yet. What fits now is built
-- and belongs to the reference's group (so it is never the template's own); the rest stays a ghost.
local function settle_blocked(player,t)
  local area=t.area;local sf=M.store().collection_surface
  local left,left_ref,fit={},{},{}
  for i,e in ipairs(area.blocked) do
    local id=area.blocked_ref and area.blocked_ref[i];local group=id and area.groups and area.groups[id]
    local p={x=e.position.x+area.center.x,y=e.position.y+area.center.y}
    if group and fits_beside(sf,player.force,e,p) then
      fit[id]=fit[id] or {};local c=S.copy(e);c.entity_number=#fit[id]+1;fit[id][#fit[id]+1]=c
    else left[#left+1]=e;left_ref[#left]=id end
  end
  for id,entities in pairs(fit) do
    for _,e in ipairs(S.place(sf,player.force,{entities=entities},area.center)) do
      if e.valid then local group=area.groups[id];group.entities[#group.entities+1]=e;area.excluded[S.entity_key(e)]=true end
    end
  end
  area.blocked,area.blocked_ref=left,left_ref
end
-- The base grid under a template is shown in one of three ways, on its own row in the Edit window: built (as the
-- World has it, with power and roboport range), as ghosts, or hidden. Display only: no edit, never stored.
function M.grid_display(t)
  if not t.origin_id then return nil end
  if t.show_underlay==false then return 'hidden' end
  return t.grid_as=='ghost' and 'ghost' or 'built'
end
-- The flattened grid template under t, read without a copy (M.flatten keeps it per grid).
local function grid_data(t)
  local db=M.store()
  return (db.preview_cache and db.preview_cache[t.origin_id]) or M.flatten(t.origin_id)
end
local function grid_rail(e)
  local proto=prototypes.entity[e.name];local kind=proto and proto.type or ''
  return kind:find('rail',1,true)~=nil and not kind:find('signal',1,true)
end
-- The parts of the built base grid that do not stand in t's area now: the player removed them to build there,
-- or their spot was taken when the grid was built. A spot where the very same object stands (the template's own
-- copy, or a reference's) is not missing. Returns nil where the grid is not built here.
-- A part that did not stand when the grid was built (area.origin_out) counts only where it fits now. `record`
-- (and an area built before this record existed) takes what is missing now as that record.
function M.grid_missing(t,record)
  local area=t.area
  if M.grid_display(t)~='built' or not (area and area.origin_entities) then return nil end
  local sf=M.store().collection_surface
  local standing={}
  for _,e in pairs(area.origin_entities) do if e.valid then standing[e.name..'@'..e.position.x..','..e.position.y]=true end end
  record=record or area.origin_out==nil
  if record then area.origin_out={} end
  local out=area.origin_out
  local missing={}
  for _,e in ipairs(grid_data(t).entities or {}) do
    local p={x=e.position.x+area.center.x,y=e.position.y+area.center.y}
    local key=e.name..'@'..e.position.x..','..e.position.y
    if S.inside(p,area.edit_bounds) and not standing[e.name..'@'..p.x..','..p.y] and not sf.find_entity(e.name,p) then
      if record then out[key]=true
      elseif not out[key] or fits_beside(sf,'player',e,p) then missing[#missing+1]=e end
    end
  end
  return missing
end
-- How many missing grid parts could come back now, for the Restore button: {missing=n, free=n}, nil where the
-- grid is not built here. A signal whose rail is missing too counts once its rail is back.
function M.grid_restorable(t)
  local missing=M.grid_missing(t);if not missing then return nil end
  local sf=M.store().collection_surface;local c=t.area.center;local free=0
  local rail_back=false
  for _,e in ipairs(missing) do
    if fits_beside(sf,'player',e,{x=e.position.x+c.x,y=e.position.y+c.y}) then free=free+1;if grid_rail(e) then rail_back=true end end
  end
  return {missing=#missing,free=free,rail_back=rail_back}
end
-- Why a grid part cannot come back: the template's own object, a built reference's, or nothing on its spot (a
-- signal or a stop whose rail has no room).
local function grid_blocker(t,e)
  local area=t.area;local sf=M.store().collection_surface
  local probe=sf.create_entity{name='entity-ghost',inner_name=e.name,position={x=e.position.x+area.center.x,y=e.position.y+area.center.y},
    direction=e.direction or defines.direction.north,force='player'}
  if not probe then return 'other' end
  local foreign=area.excluded or {};local own,ref=false,false
  for _,o in ipairs(sf.find_entities_filtered{area=probe.bounding_box}) do
    if o.valid and o~=probe and o.type~='entity-ghost' and o.type~='character' and o.name~='fabric-editor-power' and o.prototype.selectable_in_game then
      if foreign[S.entity_key(o)] then ref=true else own=true end
    end
  end
  probe.destroy()
  return own and 'own' or ref and 'ref' or 'other'
end
-- The grid row's two display switches. Showing the grid as ghosts or built also shows it when it was hidden.
function M.toggle_grid(player,t)
  if not t.origin_id then return end
  t.show_underlay=t.show_underlay==false;M.underlay(player,t)
end
function M.toggle_grid_built(player,t)
  if not t.origin_id then return end
  local before=M.grid_display(t)
  t.show_underlay=true
  t.grid_as=(before=='built') and 'ghost' or nil -- hidden: the button is not pressed, a click builds
  M.underlay(player,t)
end
-- "Restore grid": every part of the built base grid that is missing in t's area is built again where its spot is
-- free now, the way the grid is built: rails first, then the rest, each only where it fits beside what stands
-- (never a paste that replaces, fast-replaces or marks anything). The template's own objects and a reference's
-- stay as they are; a part whose spot is taken stays out and is counted. Display only: no edit, nothing stored.
-- Link roboports of the grid are not in it (Links.strip): they are built only as a link. Returns the line to say.
-- *"wenn ich ein Template bearbeite und ich lösche Teile vom Grid, einfach weil es more convenient ist, dann hätte
-- ich gerne irgendwie in dem Edit Template Window so einen Button RestoreGrid"* (Max, 2026-12-06)
function M.restore_grid(player,t)
  local display=M.grid_display(t)
  if not display then return nil end
  local origin=M.template(t.origin_id);local grid=origin and origin.name or 'the base grid'
  if display~='built' then return 'The base grid is '..(display=='hidden' and 'hidden' or 'shown as ghosts')..' here: there is nothing built to restore.' end
  live_excluded(t.area)
  local missing=M.grid_missing(t)
  if not missing then return nil end
  if not missing[1] then return 'Nothing of '..grid..' is missing here.' end
  local area=t.area;local sf=M.store().collection_surface;local force=player.force
  local data=grid_data(t)
  local restored,back={},{}
  for _,rails in ipairs({true,false}) do
    local kept={}
    for _,e in ipairs(missing) do
      if grid_rail(e)==rails and not back[e.entity_number] and fits_beside(sf,force,e,{x=e.position.x+area.center.x,y=e.position.y+area.center.y}) then kept[#kept+1]=e end
    end
    if kept[1] then
      for _,x in ipairs(S.place(sf,force,{entities=kept,wires=data.wires},area.center,nil,'forced')) do
        if x.valid then
          if x.type=='entity-ghost' then x.destroy()
          else
            x.destructible=false;x.rotatable=false
            area.excluded[S.entity_key(x)]=true;area.origin_entities[#area.origin_entities+1]=x;restored[#restored+1]=x
          end
        end
      end
      for _,e in ipairs(kept) do if sf.find_entity(e.name,{x=e.position.x+area.center.x,y=e.position.y+area.center.y}) then
        back[e.entity_number]=true;area.origin_out[e.name..'@'..e.position.x..','..e.position.y]=nil
      end end
    end
  end
  -- Circuit wires between a part that came back and one that stood all along.
  local by_number={}
  for _,e in ipairs(data.entities or {}) do by_number[e.entity_number]=e end
  local function at(n)
    local e=by_number[n];if not e then return nil end
    local x=sf.find_entity(e.name,{x=e.position.x+area.center.x,y=e.position.y+area.center.y})
    return x and area.excluded[S.entity_key(x)] and x or nil
  end
  for _,w in ipairs(data.wires or {}) do
    if (back[w[1]] or back[w[3]]) and not (back[w[1]] and back[w[3]]) then
      local a,b=at(w[1]),at(w[3])
      local from,to=a and a.get_wire_connector(w[2],true),b and b.get_wire_connector(w[4],true)
      if from and to then pcall(function() from.connect_to(to,false) end) end
    end
  end
  power_grid(player,area,restored)
  M.underlay(player,t) -- a reference's piece refused for want of a grid rail gets its second look; conflicts again
  local count=0;for _ in pairs(back) do count=count+1 end
  local out={own=0,ref=0,other=0};local left=0
  for _,e in ipairs(missing) do if not back[e.entity_number] then left=left+1;local why=grid_blocker(t,e);out[why]=out[why]+1 end end
  local line=count>0 and ('Restored '..count..(count==1 and ' part' or ' parts')..' of '..grid) or ('No part of '..grid..' came back')
  if left>0 then
    local why={}
    if out.own>0 then why[#why+1]='your own objects stand there' end
    if out.ref>0 then why[#why+1]='a built reference stands there' end
    if out.other>0 then why[#why+1]='the rail they need has no room' end
    line=line..'; '..left..(left==1 and ' has' or ' have')..' no room: '..table.concat(why,', ')
  end
  return line..'.'
end
-- Where an object of one reference is refused by an object of another, both want the same ground and the player
-- chooses which piece is built (M.choose_overlap). Each such spot is one row on the panel (area.overlaps). What
-- is refused here, chosen or not, is recorded on its reference (ref.drop), so the World leaves out exactly what the
-- editor leaves out (M.layers). A reference that is not built here keeps what it had: display is no edit.
local function collect_overlaps(t)
  local area=t.area;local sf=M.store().collection_surface;local c=area.center
  local refs={};for _,ref in ipairs(t.children) do refs[ref.id]=ref end
  local overlaps,drops={},{}
  -- Whose object stands where, from the groups the render keeps (also for an area rendered by an older version).
  local owner={}
  for id,group in pairs(area.groups or {}) do for _,e in ipairs(group.entities or {}) do
    if e.valid and e.type~='entity-ghost' then owner[S.entity_key(e)]=id end
  end end
  for i,b in ipairs(area.blocked or {}) do
    local rb=refs[area.blocked_ref and area.blocked_ref[i]]
    -- A ghost's box (with its orientation) covers exactly the ground a rail of any shape needs.
    local probe=rb and sf.create_entity{name='entity-ghost',inner_name=b.name,position={x=b.position.x+c.x,y=b.position.y+c.y},
      direction=b.direction or defines.direction.north,force='player'}
    if probe then
      local against,seen={},{}
      for _,o in ipairs(sf.find_entities_filtered{area=probe.bounding_box}) do
        local id=o.valid and o.type~='entity-ghost' and owner[S.entity_key(o)]
        if id and id~=rb.id and refs[id] then
          local k=M.overlap_key{name=o.name,position={x=o.position.x-c.x,y=o.position.y-c.y}}
          if not seen[id..k] then
            seen[id..k]=true;against[#against+1]={ref=id,key=k,name=o.name}
          end
        end
      end
      probe.destroy()
      -- The row names the piece that was chosen over this one, if any: it is why this one is refused.
      local first={};local rest={}
      for _,a in ipairs(against) do if (refs[a.ref].wins or {})[a.key] then first[#first+1]=a else rest[#rest+1]=a end end
      for _,a in ipairs(rest) do first[#first+1]=a end;against=first
      if against[1] then
        overlaps[#overlaps+1]={ref=rb.id,key=M.overlap_key(b),name=b.name,position=S.copy(b.position),against=against}
        -- Every refused piece is left out in the World, chosen or not: the World pastes in another order than the
        -- editor builds, and without this it built the other piece (Exit lane: two of three spots differed).
        -- A reference that is only context is not in the World: what it refuses or is refused by is no drop.
        local member=false;for _,x in ipairs(against) do if not refs[x.ref].preview_only then member=true end end
        if member and not rb.preview_only then drops[rb.id]=drops[rb.id] or {};drops[rb.id][M.overlap_key(b)]=true end
      end
    end
  end
  -- Rows keep their place when a choice flips which side is refused: ordered by spot, not by who was refused.
  -- Rows keep their place when a choice flips which side is refused: a row takes the place of the row before that
  -- held one of its pieces; new spots follow, ordered by their pieces.
  local before={}
  for i,o in ipairs(area.overlaps or {}) do
    before[o.ref..'/'..o.key]=before[o.ref..'/'..o.key] or i
    for _,a in ipairs(o.against) do before[a.ref..'/'..a.key]=before[a.ref..'/'..a.key] or i end
  end
  local function place(o)
    local best=before[o.ref..'/'..o.key]
    for _,a in ipairs(o.against) do local i=before[a.ref..'/'..a.key];if i and (not best or i<best) then best=i end end
    return best or math.huge
  end
  local function spot(o) local k=o.against[1].key;return o.key<k and o.key..'|'..k or k..'|'..o.key end
  for _,o in ipairs(overlaps) do o.place,o.spot=place(o),spot(o) end
  table.sort(overlaps,function(a,b) if a.place~=b.place then return a.place<b.place end return a.spot<b.spot end)
  area.overlaps=overlaps;area.overlap_rev=(area.overlap_rev or 0)+1
  -- Only where every reference that is part of the template is built here is the editor's picture the World's:
  -- one shown as ghosts or hidden refuses nothing, and recorded then, the World built the other piece the moment
  -- the player hid a reference (fuzz). Display is no edit, so what was recorded stays.
  for _,ref in ipairs(t.children) do
    if (not ref.preview_only or (ref.wins and next(ref.wins))) and M.reference_display(t,ref)~='built' then return end
  end
  for _,ref in ipairs(t.children) do if M.reference_display(t,ref)=='built' then ref.drop=drops[ref.id] end end
  -- With no unstitched reference edit, what the editor leaves out is what the World leaves out now, not only after
  -- the next Stitch: a save from an older version kept no record, and its World built the other piece. The World
  -- follows by itself (storage.fabric_drop_changed, control.lua).
  if ref_signature(t.children)==ref_signature(t.committed_refs) then
    local by={};for _,ref in ipairs(t.children) do by[ref.id]=ref end
    for _,ref in ipairs(t.committed_refs or {}) do
      local child=by[ref.id]
      if child and M.reference_display(t,child)=='built' and stable(ref.drop or {})~=stable(child.drop or {}) then
        ref.drop=child.drop and S.copy(child.drop) or nil;storage.fabric_drop_changed=true
      end
    end
  end
end
-- Renders a template in the editor again from what is stored, where nothing unstitched can be lost by it.
function M.rerender_stored(player,t)
  if t.area and t.area.built and not storage.fabric_job and not t.draft_dirty and not M.check_dirty(t) then
    M.render_editor(player,t)
    if t.area.built then collect_overlaps(t) end -- also where the player is not looking
    return true
  end
end
-- An object of a reference, named the same way in the editor, in ref.wins and ref.drop, and in the World.
function M.overlap_key(e) return e.name..'@'..e.position.x..','..e.position.y end
-- The player picks which piece is built where two references overlap: 'blocked' builds the refused piece and
-- refuses what stood there; 'standing' the other way round. It is an edit: Stitch stores it with the references,
-- Discard and choosing the other piece undo it.
-- The overlap row of a refused piece's ghost on the map, so the player can choose it where he sees it.
function M.overlap_at(t,entity)
  local area=t and t.area
  if not (area and area.overlaps and entity and entity.valid and entity.type=='entity-ghost'
    and entity.force.name=='Fabric Preview' and entity.surface==M.store().collection_surface) then return nil end
  local x,y=entity.position.x-area.center.x,entity.position.y-area.center.y
  for i,o in ipairs(area.overlaps) do
    if o.name==entity.ghost_name and o.position.x==x and o.position.y==y then return i end
  end
end
function M.choose_overlap(player,t,index,side)
  local area=t.area;local o=area and (area.overlaps or {})[index]
  local refs={};for _,ref in ipairs(t.children) do refs[ref.id]=ref end
  -- A row drawn before the spot changed (the reference removed, the piece built over) says so and is drawn anew.
  if not o or not refs[o.ref] or not (o.against[1] and refs[o.against[1].ref]) then
    if area then area.overlap_rev=(area.overlap_rev or 0)+1 end
    return 'This spot has changed since the list was drawn; the list now shows what is there.'
  end
  local chosen=side=='blocked' and {ref=o.ref,key=o.key,name=o.name} or o.against[1]
  -- The winner goes into its reference's wins (stored, an edit), the loser into its drop (what the World leaves out).
  local function set(id,key,on)
    local ref=refs[id];if not ref then return end
    ref.wins=ref.wins or {};ref.wins[key]=on or nil
    if not next(ref.wins) then ref.wins=nil end
    ref.drop=ref.drop or {};ref.drop[key]=(not on) or nil
    if not next(ref.drop) then ref.drop=nil end
  end
  -- Choosing back what stood before the choice takes the choice back: nothing is left over, as if never made.
  local undone=false
  if side=='blocked' and ((refs[o.ref] or {}).drop or {})[o.key] then
    for _,a in ipairs(o.against) do if ((refs[a.ref] or {}).wins or {})[a.key] then undone=true end end
  end
  if undone then
    local function clear(id,key) local ref=refs[id];if not ref then return end
      if ref.wins then ref.wins[key]=nil;if not next(ref.wins) then ref.wins=nil end end
      if ref.drop then ref.drop[key]=nil;if not next(ref.drop) then ref.drop=nil end end
    end
    clear(o.ref,o.key);for _,a in ipairs(o.against) do clear(a.ref,a.key) end
  else
    set(o.ref,o.key,side=='blocked')
    for _,a in ipairs(o.against) do set(a.ref,a.key,side~='blocked') end
  end
  t.review_cache=nil
  M.render_editor(player,t,M.capture(t))
  if undone or storage.fabric_job then return end
  -- The chosen piece may still have no room: something that is not the other reference stands there (an own
  -- object, the base grid, a third reference). Then the click says so instead of looking like nothing happened.
  for i,b in ipairs(area.blocked or {}) do
    if (area.blocked_ref or {})[i]==chosen.ref and M.overlap_key(b)==chosen.key then
      -- What stood in its way when it was checked: the template's own objects come first (they are built before
      -- any reference), so they are named first; the other reference's piece may only have filled the spot after.
      local sf=M.store().collection_surface;local c=area.center;local own,other={},{}
      local probe=sf.create_entity{name='entity-ghost',inner_name=b.name,position={x=b.position.x+c.x,y=b.position.y+c.y},
        direction=b.direction or defines.direction.north,force='player'}
      if probe then
        for _,o in ipairs(sf.find_entities_filtered{area=probe.bounding_box}) do
          if o.valid and o.type~='entity-ghost' and o.force.name~='Fabric Preview' and o.prototype.selectable_in_game then
            local list=(area.excluded or {})[S.entity_key(o)] and other or own
            list[#list+1]=o.name
          end
        end
        probe.destroy()
      end
      local what=own[1] and ('your own '..own[1]..(#own>1 and (' and '..(#own-1)..' more of this template stand') or ' of this template stands')..' there (marked red)')
        or other[1] and (other[1]..' of another reference or the base grid stands there')
        or 'something else stands there'
      return 'Chosen, but '..b.name..' of '..((refs[chosen.ref] or {}).name or 'its reference')..' still has no room here: '..what..'. It stays a ghost.'
    end
  end
end
function M.underlay(player,t,previews)
  local area=t.area;if not area then return end
  clear_underlay(area)
  if t.origin_id then
    if M.grid_display(t)=='built' and area.built then place_origin(player,t) else clear_origin(area) end
  end
  if area.built and area.origin_entities and area.blocked and area.blocked[1] then settle_blocked(player,t) end
  if area.built then collect_overlaps(t) end
  -- What is shown is remembered beside the ghosts (area.wanted): the game removes a ghost when the player builds on
  -- its spot, and exactly those spots are the conflicts. M.preview_conflicts puts such ghosts back.
  area.wanted={}
  local function show(snapshot)
    area.wanted[#area.wanted+1]=snapshot
    for _,ghost in ipairs(G.show(M.store().collection_surface,snapshot,area.center)) do area.underlay[#area.underlay+1]=ghost end
  end
  -- The base grid as ghosts, like a reference shown as ghosts: never the template's own, and what of the template
  -- stands on a spot the grid needs is marked as a conflict.
  if M.grid_display(t)=='ghost' and area.built then
    local g={entities={}}
    for _,e in ipairs(grid_data(t).entities or {}) do
      if S.inside({x=e.position.x+area.center.x,y=e.position.y+area.center.y},area.edit_bounds) then g.entities[#g.entities+1]=e end
    end
    show(g)
  end
  -- Each reference row says itself whether its reference is shown; the base grid's row hides only the grid.
  for _,ref in ipairs(t.children) do if M.reference_display(t,ref)=='ghost' then
    show(S.transform(M.flatten(ref.template_id,ref.slot_assignments),ref))
  end end
  for _,layer in ipairs(Slots.author_layers(t,previews)) do show(layer.snapshot) end
  if area.blocked and area.blocked[1] then show({entities=S.copy(area.blocked)}) end -- objects of built references that did not fit: always shown, they are a conflict
  M.preview_conflicts(t)
end
-- A preview shows what will stand next to this template in the world. Where one of the template's own objects
-- sits on a spot a previewed object needs, both cannot be built: mark the object red and count it.
function M.preview_conflicts(t)
  local area=t.area;if not area then return 0 end
  for _,mark in ipairs(area.conflict_marks or {}) do if mark.valid then mark.destroy() end end
  area.conflict_marks={};area.conflict_count=0
  local sf=M.store().collection_surface
  area.conflicts_due=nil
  local gone=false;for _,ghost in ipairs(area.underlay or {}) do if not ghost.valid then gone=true;break end end
  if gone then
    local kept={};for _,ghost in ipairs(area.underlay) do if ghost.valid then kept[#kept+1]=ghost end end
    for _,snapshot in ipairs(area.wanted or {}) do for _,ghost in ipairs(G.restore(sf,snapshot,area.center)) do kept[#kept+1]=ghost end end
    area.underlay=kept
  end
  -- Checked against every preview ghost that stands in the area now, whoever drew it (a reference, slot content,
  -- the row or picker entry under the pointer, a placement being chosen), not against one drawer's own list.
  local force=game.forces['Fabric Preview'];if not force then return 0 end
  local shown=sf.find_entities_filtered{area=area.edit_bounds,type='entity-ghost',force=force}
  if not shown[1] then return 0 end
  local function key(e) return e.name..'@'..e.position.x..','..e.position.y end
  -- Only the template's own objects are marked: what belongs to the base grid or to a built reference is not a
  -- conflict of this template (a built reference's rails overlap its own refused parts all the time).
  live_excluded(area);local foreign=area.excluded
  local seen={}
  for _,ghost in ipairs(shown) do
    -- The very same object standing on the spot is no conflict (the template has its own copy of it); without
    -- this test the hidden helpers other mods keep beside such an object were marked.
    local same=ghost.valid and sf.find_entity(ghost.ghost_name,ghost.position)
    if ghost.valid and not (same and same.direction==ghost.direction) and not sf.can_place_entity{name=ghost.ghost_name,position=ghost.position,direction=ghost.direction,
      force='player',build_check_type=defines.build_check_type.manual} then
      for _,e in pairs(sf.find_entities_filtered{area=ghost.bounding_box}) do
        local id=key(e)
        if e.type~='entity-ghost' and e.type~='character' and e.prototype.selectable_in_game and e.name~='fabric-editor-power' and not foreign[S.entity_key(e)] and not seen[id]
          and not (e.name==ghost.ghost_name and e.position.x==ghost.position.x and e.position.y==ghost.position.y) then
          seen[id]=true;area.conflict_count=area.conflict_count+1
          local box=e.bounding_box
          area.conflict_marks[#area.conflict_marks+1]=rendering.draw_rectangle{color={1,0.2,0.15},width=4,
            left_top=box.left_top,right_bottom=box.right_bottom,surface=sf}
        end
      end
    end
  end
  return area.conflict_count
end
function M.center_for(t)
  if M.store().catalog_compacted then
    local bottom=0
    for _,other in ipairs(M.catalog()) do if other.area then bottom=math.max(bottom,other.area.edit_bounds.right_bottom.y) end end
    return {x=t.width/2+t.padding,y=bottom+32+t.height/2+t.padding}
  end
  local x,y,row_height=0,0,0
  for i,id in ipairs(M.store().order) do
    local item=M.template(id);local w=item.width+2*item.padding;local h=item.height+2*item.padding
    if (i-1)%4==0 and i>1 then x=0;y=y+row_height+32;row_height=0 end
    if item==t then return {x=x+w/2,y=y+h/2} end
    x=x+w+32;row_height=math.max(row_height,h)
  end
end
-- Raised when the way an editor area is rendered changes what belongs to whom. An area built before that is
-- rendered once more from the stored template, but only while it holds no unstitched edit.
-- 1: a reference no longer takes over an own object identical to one of its own (before, such objects counted as
--    the reference's, and the next Stitch deleted them from the template).
local RENDER_REV=1
function M.render_editor(player,t,own)
  if storage.fabric_job and not storage.fabric_job.in_task then queue{kind='editor',id=t.id,own=own};return end
  local area=t.area;if not area then return end
  t.review_cache=nil
  local sf=M.store().collection_surface
  local was_dirty=own and (t.draft_dirty or (area.baseline and M.signature(own)~=area.baseline)) or false
  if not (storage.fabric_job and storage.fabric_job.prepared) then S.clear(sf,area.edit_bounds);floor(sf,area.edit_bounds,'refined-concrete') end
  clear_origin(area) -- rebuilt below by M.underlay, after the template's own parts
  area.groups={};area.excluded={};area.blocked={};area.blocked_ref={}
  -- Own objects a built reference pushed off their spot are kept aside (area.displaced) and put back here on every
  -- re-render; the references placed below take the spots they still need. So removing the reference, or showing it
  -- only as preview, brings the objects back. Stitch and Discard end it.
  local draw=own or t.snapshot
  if not own then area.displaced=nil end
  local aside=own and area.displaced
  if aside and aside.entities[1] then
    draw=S.copy(own);draw.entities=draw.entities or {}
    local top=0;for _,e in ipairs(draw.entities) do top=math.max(top,e.entity_number or 0) end
    for _,e in ipairs(aside.entities) do local c=S.copy(e);c.entity_number=e.entity_number+top;draw.entities[#draw.entities+1]=c end
    if aside.wires[1] then draw.wires=draw.wires or {};for _,w in ipairs(aside.wires) do draw.wires[#draw.wires+1]={w[1]+top,w[2],w[3]+top,w[4]} end end
  end
  S.place(sf,player.force,draw,area.center)
  -- A reference never changes the template it is shown in. Its objects that do not fit beside what already
  -- stands there are not built; they stay ghosts (area.blocked, drawn by M.underlay) and the overlap is marked.
  -- Rails go first, of all its layers: a signal or a train stop only fits once its rail stands, and the rail
  -- may come from another layer. Checking everything before anything was built refused every signal and station.
  -- Where two references want the same ground, the player chooses which piece is built (ref.wins, see
  -- M.choose_overlap): the chosen pieces of every reference are placed before all other reference objects, so
  -- what collides with them is refused instead. (Max, 2026-12-03: "I want to choose the piece that wins.")
  local function is_rail(e)
    local proto=prototypes.entity[e.name];local kind=proto and proto.type or ''
    return kind:find('rail',1,true)~=nil and not kind:find('signal',1,true)
  end
  local entries={}
  for _,ref in ipairs(t.children) do
    prepare_ref(ref);local group={name=ref.name,icon=ref.icon,entities={}}
    local snaps={}
    for i,layer in ipairs(M.reference_display(t,ref)~='built' and {} or M.layers(ref.template_id,nil,ref.slot_assignments)) do
      snaps[i]=S.transform(layer.snapshot,ref)
    end
    entries[#entries+1]={ref=ref,snaps=snaps,group=group}
    area.groups[ref.id]=group
  end
  -- What lost against a chosen piece (ref.drop) comes last: the chosen piece and what it stands on (a signal's own
  -- rail) are built first, the loser is refused and stays a ghost, so the choice can be switched back.
  for _,step in ipairs({{false,true},{false,false},{true,true},{true,false}}) do
    for _,entry in ipairs(entries) do
      local ref,group,drop=entry.ref,entry.group,entry.ref.drop or {}
      for _,snap in ipairs(entry.snaps) do
        local part=S.copy(snap);local kept={}
        for _,e in ipairs(part.entities or {}) do if (drop[M.overlap_key(e)]==true)==step[1] and is_rail(e)==step[2] then
          local p={x=e.position.x+area.center.x,y=e.position.y+area.center.y}
          -- The same object already stands on the spot (the template has its own copy): nothing to build and no
          -- conflict. Pasting over it would hand the template's own object to the reference (the game allows
          -- building an inserter over an identical one), and the next Stitch would delete it from the template.
          local same=sf.find_entity(e.name,p)
          if same and same.direction==(e.direction or 0) then -- stays the template's own
          elseif fits_beside(sf,player.force,e,p) then kept[#kept+1]=e
          else area.blocked[#area.blocked+1]=S.copy(e);area.blocked_ref[#area.blocked]=ref.id end
        end end
        part.entities=kept
        if kept[1] then for _,e in ipairs(S.place(sf,player.force,part,area.center)) do
          group.entities[#group.entities+1]=e;area.excluded[S.entity_key(e)]=true
        end end
      end
    end
  end
  area.built=true;area.render_rev=RENDER_REV
  Links.show(t) -- the base grid's marked link roboports stand as ghosts (link_ports.lua), before the baseline is read
  -- Normalize the original snapshot through the engine once for stable comparison.
  if not own or not area.baseline then
    local normalized, observed=S.capture(sf,player.force,area.edit_bounds,area.center,area.excluded)
    area.baseline=M.signature(normalized)
    area.review_baseline,area.review_observed=normalized,observed
  else
    area.review_observed=nil
  end
  t.draft_dirty=was_dirty
  if own then
    local function key(e) return e.name..'@'..e.position.x..','..e.position.y end
    local standing={}
    for _,e in ipairs(S.capture(sf,player.force,area.edit_bounds,area.center,area.excluded).entities or {}) do standing[key(e)]=true end
    local before={};for _,e in ipairs(aside and aside.entities or {}) do before[key(e)]=true end
    local lost,numbers,fresh={},{},0
    for _,e in ipairs(draw.entities or {}) do
      if not standing[key(e)] then lost[#lost+1]=S.copy(e);numbers[e.entity_number]=true;if not before[key(e)] then fresh=fresh+1 end end
    end
    local wires={}
    for _,w in ipairs(draw.wires or {}) do if numbers[w[1]] and numbers[w[3]] then wires[#wires+1]=S.copy(w) end end
    area.displaced=next(area.excluded) and lost[1] and {entities=lost,wires=wires} or nil
    if area.displaced and fresh>0 then player.print('[Fabric] A built reference still took the place of '..fresh..(fresh==1 and ' object' or ' objects')..' of '..t.name
      ..'. They are set aside and come back when the reference is removed.') end
  end
  if player.surface==sf and S.inside(player.position,area.edit_bounds) then M.underlay(player,t) else clear_underlay(area) end
end
-- Whether every object of the stored template stands in its editor area as the template's own. An area that
-- misses some while it holds no edit shows them as "Deleted" (Science Exporter: 39 in Max's save of 2026-12-03),
-- and a Stitch would delete them from the template.
function M.area_misses_own(t)
  local area=t.area;local sf=M.store().collection_surface
  for _,e in ipairs((t.snapshot or {}).entities or {}) do
    local found=false
    for _,x in ipairs(sf.find_entities_filtered{position={area.center.x+e.position.x,area.center.y+e.position.y},name=e.name}) do
      if x.force.name~='Fabric Preview' and not (area.excluded or {})[S.entity_key(x)] then found=true;break end
    end
    if not found then return true end
  end
  return false
end
function M.ensure_area(player,t)
  if t.area then
    if t.area.render_rev~=RENDER_REV or M.area_misses_own(t) then M.rerender_stored(player,t) end
    return t.area
  end
  local sf=M.store().collection_surface
  local center=M.center_for(t)
  local edit=box(center,t.width,t.height,t.padding)
  local bounds=box(center,t.width,t.height)
  t.area={template=t,center=center,left_top=bounds.left_top,right_bottom=bounds.right_bottom,edit_bounds=edit,groups={}}
  if not storage.fabric_job then generate(sf,edit);floor(sf,edit,'refined-concrete') end
  t.area.border=rendering.draw_rectangle{surface=sf,left_top=bounds.left_top,right_bottom=bounds.right_bottom,color={0.2,0.9,1},width=3}
  t.area.padding_border=rendering.draw_rectangle{surface=sf,left_top=edit.left_top,right_bottom=edit.right_bottom,color={0.35,0.35,0.4},width=1}
  M.render_editor(player,t)
  player.force.chart(sf,edit)
  return t.area
end
local function cell_layers(cell)
  local layers={}
  for _,ref in ipairs(cell.items) do
    if not ref.neighbor then
      for _,l in ipairs(M.layers(ref.template_id,nil,ref.slot_assignments)) do layers[#layers+1]={snapshot=S.transform(l.snapshot,ref),key=ref.id} end
    end
  end
  return layers
end
M.cell_layers=cell_layers
function M.neighbors()
  local db=M.store()
  for _,cell in ipairs(db.cells) do
    local wanted={}
    for _,other in ipairs(db.cells) do
      if other~=cell then
        for _,layer in ipairs(cell_layers(other)) do
          local b=S.shift_bounds(S.bounds(layer.snapshot),other.center)
          if S.intersects(b,cell.bounds) then wanted[other.id]=true;break end
        end
      end
    end
    local keep={};local found={}
    for _,ref in ipairs(cell.items) do
      if not ref.neighbor or wanted[ref.neighbor] then keep[#keep+1]=prepare_ref(ref);if ref.neighbor then found[ref.neighbor]=true end end
    end
    for _,other in ipairs(db.cells) do
      if wanted[other.id] and not found[other.id] then
        keep[#keep+1]=prepare_ref{id=db.next_ref,neighbor=other.id};db.next_ref=db.next_ref+1
      end
    end
    if not cell.neighbor_order_initialized then
      local ordered={}
      for _,ref in ipairs(keep) do if ref.origin then ordered[#ordered+1]=ref end end
      for _,ref in ipairs(keep) do if ref.neighbor then ordered[#ordered+1]=ref end end
      for _,ref in ipairs(keep) do if not ref.neighbor and not ref.origin then ordered[#ordered+1]=ref end end
      keep=ordered;cell.neighbor_order_initialized=true
    end
    cell.items=keep
    if not cell.neighbors_expanded then M.collapse_neighbors(cell) end
  end
end
function M.neighbor_group(cell)
  local group={id=-cell.id,neighbor=true,neighbor_group=true,name='Neighbors',icon='utility/list_view',members={},patches={}}
  for _,ref in ipairs(cell.items) do if ref.neighbor then
    group.members[#group.members+1]=ref
    for _,patch in ipairs(ref.patches or {}) do group.patches[#group.patches+1]=patch end
  end end
  return group
end
function M.collapse_neighbors(cell)
  local ordered={};local inserted=false
  for _,ref in ipairs(cell.items) do
    if ref.neighbor then
      if not inserted then
        for _,neighbor in ipairs(cell.items) do if neighbor.neighbor then ordered[#ordered+1]=neighbor end end
        inserted=true
      end
    else ordered[#ordered+1]=ref end
  end
  cell.items=ordered
end
function M.reference_snapshot(cell,ref)
  if ref.neighbor_group then
    local result=S.empty()
    for _,member in ipairs(ref.members) do for _,e in ipairs(M.reference_snapshot(cell,member).entities) do result.entities[#result.entities+1]=e end end
    return result
  end
  local result=S.empty();result.wires={}
  local layers=ref.neighbor and cell_layers(M.store().cells[ref.neighbor]) or M.layers(ref.template_id,nil,ref.slot_assignments)
  local center=ref.neighbor and M.store().cells[ref.neighbor].center or cell.center
  for _,layer in ipairs(layers) do
    local data=ref.neighbor and S.copy(layer.snapshot) or S.transform(layer.snapshot,ref)
    for _,e in ipairs(data.entities or {}) do
      local copy=S.copy(e);copy.position.x=copy.position.x+center.x-cell.center.x;copy.position.y=copy.position.y+center.y-cell.center.y
      if S.inside({x=copy.position.x+cell.center.x,y=copy.position.y+cell.center.y},cell.bounds) then copy.entity_number=#result.entities+1;result.entities[#result.entities+1]=copy end
    end
  end
  return result
end
function M.slot_reference(ref,index)
  local host=M.template(ref.template_id)
  local id=ref.slot_assignments and ref.slot_assignments[index]
  local slot=Slots.entry(host,index)
  if not id or not slot then return nil end
  local filler=M.template(id);if not slot.anchor or not filler or not filler.slot_anchor then return nil end
  local proxy=S.copy(ref);proxy.template_id=id;proxy.name=slot.name..' · '..filler.name;proxy.icon=filler.icon
  proxy.slot_assignments=nil;proxy.slot_chain=Slots.chain(slot,filler);proxy.patches={}
  for _,c in ipairs(ref.patches or {}) do if c.slot==index then proxy.patches[#proxy.patches+1]=c end end
  return proxy
end
local function classify_slots(cell,ref)
  if not next(ref.slot_assignments or {}) then return end
  local footprints={};local exact={}
  local host=M.template(ref.template_id)
  for _,layer in ipairs(M.layers(host.id,nil,ref.slot_assignments)) do if layer.slot then
    local data=S.transform(layer.snapshot,ref);footprints[layer.slot]=S.bounds(data)
    for _,e in ipairs(data.entities or {}) do exact[e.name..'@'..D.key(e)]=layer.slot end
  end end
  for _,change in ipairs(ref.patches or {}) do
    local e=change.before or change.after;change.slot=exact[e.name..'@'..D.key(e)]
    if not change.slot and change.kind=='Added' then
      for index,bounds in pairs(footprints) do if S.inside(e.position,bounds) then change.slot=index end end
    end
  end
end
local function scope_world_baseline(cell)
  if cell.exact_baseline_bounds then return end
  local baseline=cell.baseline
  local included={}
  local entities={}
  for _,entity in ipairs(baseline.entities or {}) do
    local position={x=cell.center.x+entity.position.x,y=cell.center.y+entity.position.y}
    if S.inside(position,cell.bounds) then
      included[entity.entity_number]=true
      entities[#entities+1]=entity
    elseif cell.observed then
      cell.observed[entity.entity_number]=nil
    end
  end
  local wires={}
  for _,wire in ipairs(baseline.wires or {}) do
    if included[wire[1]] and included[wire[3]] then wires[#wires+1]=wire end
  end
  baseline.entities,baseline.wires=entities,wires
  cell.exact_baseline_bounds=true
end

local function adopt_legacy_world_baseline(cell,current,observed,sources)
  if cell.observed or not observed then return end
  -- Legacy saves kept the exact rendered LuaEntity references in each group.
  -- A geometrically identical replacement cannot appear in this identity set.
  local claimants={}
  for ref_id,group in pairs(cell.groups or {}) do
    for _,entity in ipairs(group.entities or {}) do
      if entity.valid and entity.type~='entity-ghost' and entity.unit_number then
        local unit=entity.unit_number
        local claimant=claimants[unit]
        if claimant==nil then
          claimant={entity=entity,groups={}}
          claimants[unit]=claimant
        end
        if claimant and claimant.entity==entity then claimant.groups[ref_id]=true else claimants[unit]=false end
      end
    end
  end
  local live={}
  for _,record in ipairs(current.entities or {}) do
    local key=Builder.plan_key(record)
    if live[key]~=nil then live[key]=false else live[key]=record end
  end
  local adopted={}
  local owners=cell.owners or {}
  for _,record in ipairs(cell.baseline.entities or {}) do
    local match=live[Builder.plan_key(record)]
    local number=match and match.entity_number
    local source=number and sources[number]
    local claimant=source and source.unit_number and claimants[source.unit_number]
    local claims=claimant and claimant.entity==source and claimant.groups
    local owner_key=record.name..'@'..D.key(record)
    local owner=owners[owner_key]
    if claims and not owner then
      local first=next(claims)
      if first and not next(claims,first) then owner=first end
    end
    if claims and owner and claims[owner] and observed[number]
      and D.signature(record)==D.signature(match) then
      adopted[record.entity_number]=observed[number]
      owners[owner_key]=owner
    end
  end
  cell.observed,cell.owners=adopted,owners
end

-- Objects left out in the strip outside every instance belong to no instance that could list them. They are
-- taken out of what Fabric remembers as built there, so every later Stitch tries them again.
function M.settle_left_out(job)
  local skipped=job.skipped and job.skipped[0]
  local db=M.store()
  if not (skipped and next(skipped) and db.world_outer_generation) then return end
  local parts={}
  for _,part in ipairs(db.world_outer_generation) do
    local snapshot=S.copy(part.snapshot)
    local kept,numbers={},{}
    for _,e in ipairs(snapshot.entities or {}) do
      if not skipped[Builder.spec_key(e,part.center)] then kept[#kept+1]=e;numbers[e.entity_number]=true end
    end
    local wires={}
    for _,w in ipairs(snapshot.wires or {}) do if numbers[w[1]] and numbers[w[3]] then wires[#wires+1]=w end end
    snapshot.entities,snapshot.wires=kept,wires
    local copy={};for k,v in pairs(part) do copy[k]=v end
    copy.snapshot=snapshot
    parts[#parts+1]=copy
  end
  db.world_outer_generation=parts
  db.world_outer_signature=tostring(db.world_outer_signature)..'#left-out'
end

-- Read the older way, a baseline lacks objects Fabric built here (rail signals at the square's edge); the present
-- reading sees them. Compared as they were, they became changes the player never made ("Added": Discard would
-- have removed them), and a re-render could neither remove nor build over them. What Fabric built here by its own
-- record, what the baseline lacks and what was not placed by hand is entered as the instance's own.
local function complete_baseline(cell,current,observed)
  local db=M.store()
  local known,last={},0
  for _,e in ipairs(cell.baseline.entities or {}) do known[Builder.spec_key(e)]=true;last=math.max(last,e.entity_number) end
  local built={}
  for _,part in ipairs((db.world_generations or {})[cell.id] or {}) do
    local dx,dy=part.center.x-cell.center.x,part.center.y-cell.center.y
    for _,e in ipairs(part.snapshot.entities or {}) do
      built[Builder.spec_key(e,{x=dx,y=dy})]=true
    end
  end
  for _,c in ipairs(cell.hand or {}) do if c.after then built[Builder.spec_key(c.after)]=nil end end
  for _,ref in ipairs(cell.items or {}) do
    for _,c in ipairs(ref.patches or {}) do if c.after then built[Builder.spec_key(c.after)]=nil end end
  end
  cell.observed=cell.observed or {}
  for _,e in ipairs(current.entities or {}) do
    local id=Builder.spec_key(e)
    if built[id] and not known[id] and observed and observed[e.entity_number] then
      last=last+1
      local copy=S.copy(e);copy.entity_number=last
      cell.baseline.entities[#cell.baseline.entities+1]=copy
      cell.observed[last]=observed[e.entity_number]
      known[id]=true
    end
  end
end
-- An older version recorded a turned storage tank as facing a direction the game does not build (south for north),
-- so the built tank was never found again and has no owner: removing its template stopped the work for good. What
-- Fabric built here (the baseline) and one part of the instance placed on that spot, the same way, is that part's.
function M.complete_owners(cell)
  if not (cell.baseline and cell.owners) then return 0 end
  local by_spot={}
  for _,part in ipairs((M.store().world_generations or {})[cell.id] or {}) do
    if part.ref then
      local dx,dy=part.center.x-cell.center.x,part.center.y-cell.center.y
      for _,e in ipairs(part.snapshot.entities or {}) do
        local spot=e.name..'@'..(e.position.x+dx)..','..(e.position.y+dy)
        local claim={ref=part.ref,direction=S.built_direction(e.name,e.direction or 0)}
        if by_spot[spot]==nil then by_spot[spot]=claim
        elseif by_spot[spot] and by_spot[spot].ref~=part.ref then by_spot[spot]=false end
      end
    end
  end
  local filled=0
  for _,e in ipairs(cell.baseline.entities or {}) do
    local spot=e.name..'@'..D.key(e)
    local claim=by_spot[spot]
    if cell.owners[spot]==nil and claim and claim.direction==(e.direction or 0) then
      cell.owners[spot]=claim.ref;filled=filled+1
    end
  end
  return filled
end
-- Whether a cell's baseline was taken without tiles (built by robots, on the ground as it was). Its tiles are then
-- no change in Instant build either: switching Instant build on listed every grass tile of a robot-built instance
-- as a patch (sim, 2026-12-06). A save from before is read once: no tiles stored, and most of the square not the
-- concrete floor that Instant build lays.
local function tiles_ignored(db,cell)
  if cell.tiles_ignored==nil then
    local b=cell.bounds
    local area=(b.right_bottom.x-b.left_top.x)*(b.right_bottom.y-b.left_top.y)
    cell.tiles_ignored=#(cell.baseline.tiles or {})==0
      and db.world_surface.count_tiles_filtered{area=b,name='refined-concrete',invert=true}*2>area or false
  end
  return cell.tiles_ignored
end
function M.scan_patches(cells)
  local db=M.store()
  for _,cell in ipairs(cells or db.cells) do
    if cell.baseline then
      scope_world_baseline(cell)
      local force=game.forces[db.force_index or 'player']
      local current,observed,sources=S.capture(db.world_surface,force,cell.bounds,cell.center,nil,db.build_mode=='robots' or tiles_ignored(db,cell))
      ReferenceClaims.exclude_unlinked(current,observed,sources,cell.unlinked_units)
      adopt_legacy_world_baseline(cell,current,observed,sources)
      if M.capture_refill(cell) then complete_baseline(cell,current,observed) end
      local changes=D.compare(cell.baseline,current,cell.observed,observed)
      -- The capture is a blueprint, and a blueprint leaves out some objects that stand on the map (a rail signal
      -- at the cell's edge whose rail lies outside). The very same object still standing there is not deleted.
      local standing={}
      for _,c in ipairs(changes) do
        local gone=c.kind=='Deleted' and c.before_observation and c.before_observation.unit
        local live=gone and db.world_surface.find_entity(c.before.name,{x=c.before.position.x+cell.center.x,y=c.before.position.y+cell.center.y})
        if not (live and live.unit_number==gone and live.direction==(c.before.direction or 0)) then standing[#standing+1]=c end
      end
      changes=standing
      -- What an open robot plan has built or removed so far is the plan's progress, not a patch by the player.
      -- A Discard by robots is such a plan too: what it marks for deconstruction and the ghosts it places.
      local built,removed,planned=RobotBuilder.plan_units(RobotBuilder.work(),cell.id)
      if next(built) or next(removed) or next(planned) then
        local own={}
        for _,c in ipairs(changes) do
          local after=c.after_observation and c.after_observation.unit
          local before=c.before_observation and c.before_observation.unit
          local progress=(c.kind=='Added' and after and built[after])
            or (after and removed[after])
            or (c.kind=='Deleted' and before and removed[before])
            or (c.kind=='Deleted' and c.before and planned[Builder.plan_key(c.before,cell.center)])
          if not progress then own[#own+1]=c end
        end
        changes=own
      end
      -- An object the template wants here that was left out because it did not fit: the change says so, and it
      -- belongs to the reference that wants the object, not to whichever footprint lies nearest.
      local wanted_by={}
      if cell.left_out and next(cell.left_out) then
        local seen={}
        for _,c in ipairs(changes) do
          local id=c.kind=='Deleted' and not c.before_observation and Builder.spec_key(c.before,cell.center)
          if id and cell.left_out[id] then c.left_out=cell.left_out[id];seen[id]=true end
        end
        for id in pairs(cell.left_out) do if not seen[id] then cell.left_out[id]=nil end end
        if next(seen) then
          for _,ref in ipairs(cell.items) do if not ref.neighbor then
            for _,e in ipairs(M.reference_snapshot(cell,ref).entities or {}) do
              local id=Builder.spec_key(e,cell.center)
              if seen[id] then wanted_by[id]=ref.id end
            end
          end end
        end
      end
      local old={};local footprints={}
      for _,ref in ipairs(cell.items) do if not ref.neighbor then footprints[ref.id]=S.bounds(M.reference_snapshot(cell,ref)) end end
      for _,ref in ipairs(cell.items) do
        for _,c in ipairs(ref.patches or {}) do old[D.key(c.after or c.before)]=ref.id end
        ref.patches={}
      end
      -- What the player built here himself and no template has is the instance's own content, not a patch of
      -- whichever template lies nearest. It is kept apart (cell.hand) and belongs to no template and no slot.
      cell.hand={}
      for _,c in ipairs(changes) do
        local e=c.before or c.after
        local owner=(c.left_out and wanted_by[Builder.spec_key(e,cell.center)]) or (cell.owners and cell.owners[e.name..'@'..D.key(e)])
        if not owner and c.kind=='Added' then cell.hand[#cell.hand+1]=c;owner=false
        elseif not owner then owner=old[D.key(e)] end
        if owner==nil then
          local distance=math.huge
          for _,ref in ipairs(cell.items) do if not ref.neighbor then
            local b=footprints[ref.id]
            local dx=math.max(b.left_top.x-e.position.x,0,e.position.x-b.right_bottom.x)
            local dy=math.max(b.left_top.y-e.position.y,0,e.position.y-b.right_bottom.y)
            local candidate=dx*dx+dy*dy+(ref.origin and 1000000 or 0)
            if candidate<=distance then distance=candidate;owner=ref.id end
          end end
        end
        if owner then for _,ref in ipairs(cell.items) do if ref.id==owner then ref.patches[#ref.patches+1]=c;break end end end
      end
      for _,ref in ipairs(cell.items) do if not ref.neighbor then classify_slots(cell,ref) end end
    end
  end
end
local function restore_patch_settings(target,snapshot,center)
  local scratch=owned_scratch_surface('patch_planning_surface','Fabric Patch Planning')
  local position={x=snapshot.position.x+center.x,y=snapshot.position.y+center.y}
  local bounds=box(position,16,16)
  generate(scratch,bounds)
  S.clear(scratch,bounds)
  floor(scratch,bounds,'refined-concrete')
  local source=S.empty()
  source.entities={S.copy(snapshot)}
  source.entities[1].entity_number=1
  S.place(scratch,target.force,source,center)
  local staged=S.find(scratch,snapshot,center)
  assert(staged,'Fabric could not stage the settings to restore.')
  Builder.copy_settings(target,staged)
  S.clear(scratch,bounds)
end

function M.apply_world_changes(cell,changes,reverse)
  local db=M.store()
  assert(db.build_mode~='robots' or #changes==0,
    'Robot mode does not rewrite world patches directly. Publish a template change or use normal Factorio construction.')
  local sf=db.world_surface
  for _,c in ipairs(changes) do
    local before,after=c.before,c.after;if reverse then before,after=after,before end
    if c.tile then
      local e=after or before
      sf.set_tiles{{name=after and after.name or 'refined-concrete',position={cell.center.x+e.position.x,cell.center.y+e.position.y}}}
    else
      local observation=reverse and c.after_observation
      local target=before and S.find(sf,before,cell.center)
      assert(not ReferenceClaims.is_unlinked(cell.unlinked_units,target),'This patch targets an unlinked entity.')
      if observation then
        local current=target and S.observe(target)
        assert(current and current.id==observation.id and current.unit==observation.unit,
          'This patch is out of date. Reopen patch review and retry.')
      end
      local in_place=observation and after and before.name==after.name
        and D.key(before)==D.key(after) and (before.quality or 'normal')==(after.quality or 'normal')
      if in_place then
        local rotated=S.copy(before)
        rotated.direction=after.direction
        if (before.direction or 0)~=(after.direction or 0) then
          target.direction=after.direction or 0
          assert(target.direction==(after.direction or 0),'Factorio could not restore the entity rotation.')
        end
        if D.signature(rotated)~=D.signature(after) then restore_patch_settings(target,after,cell.center) end
      else
        if target then
          if observation then Builder.require_safe_removal(target) end
          target.destroy{raise_destroy=true}
        end
        if after then
          local data=S.empty();data.entities={S.copy(after)};data.entities[1].entity_number=1
          if (reverse and c.before_observation) or (cell.unlinked_units and next(cell.unlinked_units)) then
            Builder.place(sf,game.forces.player,{snapshot=data,center=cell.center},{})
          else
            S.place(sf,game.forces.player,data,cell.center)
          end
        end
      end
      -- Reset explicitly restores an authored piece, so bind its exact runtime unit
      -- to the existing baseline instead of treating it as a foreign replacement.
      if after and reverse and cell.observed and (c.before_observation or c.left_out) then
        local restored=S.find(sf,after,cell.center)
        if restored then cell.observed[after.entity_number]=S.observe(restored) end
      end
    end
  end
end
-- Why Discard or Stitch cannot take these changes back, found before anything is touched.
local function world_change_blocker(cell,changes,commit)
  local sf=M.store().world_surface
  -- Discarding "No room" builds the object the template wants. What stands in its way is never replaced for it,
  -- unless that object is itself a local change discarded in the same step.
  local going={}
  for _,c in ipairs(changes) do
    local target=not c.tile and c.after and c.after_observation and S.find(sf,c.after,cell.center)
    if target then going[target]=true end
  end
  for _,c in ipairs(changes) do
    if c.left_out and not commit then
      local cause=Builder.in_the_way_now(sf,game.forces['player'],c.before,cell.center,going)
      if cause then
        return prototypes.entity[c.before.name].localised_name,' at ('..(c.before.position.x+cell.center.x)..', '..(c.before.position.y+cell.center.y)
          ..') still has no room: '..cause..' is in the way. Remove it there first'
      end
    end
  end
  for _,c in ipairs(changes) do
    local before,after=c.after,c.before
    if not c.tile and before and c.after_observation then
      local target=S.find(sf,before,cell.center)
      local in_place=after and before.name==after.name
        and D.key(before)==D.key(after) and (before.quality or 'normal')==(after.quality or 'normal')
      local reason=target and not in_place and Builder.removal_reason(target)
      if reason then
        return target.localised_name,' at ('..target.position.x..', '..target.position.y..') stays because '..reason
      end
    end
  end
end
-- What stands in the way of a left-out object right now, or nil when its spot is free.
function M.no_room_cause(cell,c)
  if not c.left_out or not c.before then return nil end
  return Builder.in_the_way_now(M.store().world_surface,game.forces['player'],c.before,cell.center,{})
end
-- The parts an instance's robot plan waits on (no ghost could be placed, not even as a shift-paste), with what is
-- in the way now and whose that is, read live. The instance lists them as "Waits" under the changes of the
-- reference that wants them; nothing is removed for them, and their ghost is placed by itself once the spot is
-- free. Max, 2026-12-06, on Instance 6 waiting on one rail signal: "if I click the edit instance window, will I know
-- this right away? And is there an easy way to resolve it?"
M.waits_on=RobotBuilder.waits_on
function M.robot_waits_rev() local _,rev=RobotBuilder.waiting();return rev end
function M.robot_wait_count(cell)
  local waiting=RobotBuilder.waiting()
  local n=0;for _ in pairs(cell and waiting[cell.id] or {}) do n=n+1 end
  return n
end
local DIRECTION_WORDS={[0]='north','north-northeast','northeast','east-northeast','east','east-southeast','southeast',
  'south-southeast','south','south-southwest','southwest','west-southwest','west','west-northwest','northwest','north-northwest'}
-- Which reference of an instance placed each part of its plan, by plan key (the parts the World was composed of).
local function plan_owners(cell_id)
  local owners={}
  for _,part in ipairs((M.store().world_generations or {})[cell_id] or {}) do
    for _,e in ipairs(part.snapshot.entities or {}) do
      local key=Builder.plan_key(e,part.center)
      if owners[key]==nil and part.ref then owners[key]=part.ref end
    end
  end
  return owners
end
local function ref_of(cell_id,ref_id)
  local cell=M.store().cells[cell_id]
  for _,ref in ipairs(cell and cell.items or {}) do if ref.id==ref_id then return ref,cell end end
end
-- Whose an object in the way is, in words: what the player can tell from it before he removes it.
local function whose(actual,requests)
  if actual.type=='entity-ghost' then return 'a ghost' end
  if actual.force.name=='neutral' then return 'nature' end
  if actual.force.name=='enemy' then return 'an enemy' end
  local unit=actual.unit_number
  local function built_for(cell_id,id)
    local ref,cell=ref_of(cell_id,plan_owners(cell_id)[id])
    return 'built by robots for '..(ref and M.ref_name(ref) or 'another part')..(cell and cell_id~=0 and (' of '..cell.name) or '')
  end
  for _,entry in pairs(unit and requests and requests.builds or {}) do
    if entry.body and entry.body.valid and entry.body.unit_number==unit then return built_for(entry.cell,entry.id) end
  end
  -- What an open plan found already standing and counted as built (its receipts).
  local work=RobotBuilder.work()
  for cell_id,receipts in pairs(unit and work and work.build_receipts or {}) do
    for id,body in pairs(receipts) do
      if body.valid and body.unit_number==unit then return built_for(cell_id,id) end
    end
  end
  for _,cell in ipairs(M.store().cells or {}) do
    if cell and cell.observed and S.inside(actual.position,cell.bounds) then
      for _,o in pairs(cell.observed) do if o.unit==unit then return 'part of '..cell.name end end
    end
  end
  return 'placed by hand'
end
-- How many waiting parts each reference of the instance has, without reading the map: {[ref id]=n}.
function M.robot_wait_counts(cell)
  local waiting=RobotBuilder.waiting()
  local ids=cell and waiting[cell.id]
  if not (ids and next(ids)) then return {} end
  local owners=plan_owners(cell.id)
  local fallback
  for _,ref in ipairs(cell.items or {}) do if ref.origin then fallback=ref.id end end
  fallback=fallback or (cell.items[1] and cell.items[1].id)
  local out={}
  for id in pairs(ids) do local ref=owners[id] or fallback;if ref then out[ref]=(out[ref] or 0)+1 end end
  return out
end
function M.robot_waits(cell)
  local waiting,_,requests=RobotBuilder.waiting()
  local ids=cell and waiting[cell.id]
  if not (ids and next(ids) and requests) then return {} end
  local db=M.store();local sf=db.world_surface;local force=game.forces[requests.force or 'player'] or game.forces['player']
  local owners=plan_owners(cell.id)
  local fallback
  for _,ref in ipairs(cell.items or {}) do if ref.origin then fallback=ref.id end end
  fallback=fallback or (cell.items[1] and cell.items[1].id)
  local out={}
  for id in pairs(ids) do
    local entry=requests.builds[id]
    if entry then
      -- Trees, rocks and cliffs under it are marked for deconstruction; they never keep the ghost away.
      local ignore={}
      for _,n in ipairs(sf.find_entities_filtered{position=entry.position,radius=8,force='neutral',type={'tree','simple-entity','cliff','fish'}}) do ignore[n]=true end
      local found={}
      local ok,cause=pcall(Builder.in_the_way_now,sf,force,entry.spec,entry.center,ignore,found)
      local obstacle
      if ok and found[1] and found[1].valid then
        local a=found[1]
        local turn=a.type~='entity-ghost' and a.supports_direction and DIRECTION_WORDS[a.direction]
        obstacle=(a.type=='entity-ghost' and a.ghost_name or a.name)..(turn and (' facing '..turn) or '')..' at ('..a.position.x..', '..a.position.y..'), '..whose(a,requests)
          ..(found[2] and ' (and '..(#found-1)..' more)' or '')
      elseif ok and cause then obstacle=cause end
      local turn=prototypes.entity[entry.spec.name] and prototypes.entity[entry.spec.name].supports_direction and DIRECTION_WORDS[entry.spec.direction or 0]
      out[#out+1]={id=id,name=entry.spec.name,position=S.copy(entry.position),facing=turn,ref=owners[id] or fallback,obstacle=obstacle}
    end
  end
  table.sort(out,function(a,b) return a.id<b.id end)
  return out
end
-- Where a selection of hand-built objects can be stitched: every template of the instance and what fills its slots.
function M.hand_targets(cell)
  local out={}
  for _,ref in ipairs(cell.items or {}) do if not ref.neighbor then
    out[#out+1]={ref=ref,name=M.ref_name(ref)}
    for index in pairs(ref.slot_assignments or {}) do
      local proxy=M.slot_reference(ref,index)
      if proxy then out[#out+1]={ref=proxy,name=proxy.name..' ('..M.ref_name(ref)..')',slot=index,host=ref.id} end
    end
  end end
  -- A slot key is a number (own slot) or 'r<ref>.<key>' (passed on): own slots first, then the passed ones by name.
  local function order(k) k=k or 0;if type(k)=='number' then return 0,k end;return 1,tostring(k) end
  table.sort(out,function(a,b)
    if (a.host or a.ref.id)~=(b.host or b.ref.id) then return (a.host or a.ref.id)<(b.host or b.ref.id) end
    local ka,va=order(a.slot);local kb,vb=order(b.slot)
    if ka~=kb then return ka<kb end;return va<vb
  end)
  return out
end
-- Changes stitched as they stand: the build that follows the Stitch must find them as this instance's own, or it
-- would leave the template's new objects out here as "the same object already stands there", and robots would
-- be asked to build them a second time.
local function keep_standing(cell,changes)
  local job=storage.fabric_job
  if not job then return end
  job.world_dirty=true  -- the lists of the instance are read anew when the work is done
  job.build_receipts=job.build_receipts or {}
  local receipts=job.build_receipts[cell.id] or {};job.build_receipts[cell.id]=receipts
  for _,c in ipairs(changes) do
    local standing=not c.tile and c.after and S.find(M.store().world_surface,c.after,cell.center)
    if standing then receipts[Builder.world_key(standing)]=standing end
  end
end
-- A baseline object that robots built again (Discard by robots) is the instance's own object again: its record
-- is bound to the new body, so it is no "Deleted" and no "Added". Bound only where the old body is gone or stands
-- elsewhere (moved, and left there by "Leave it there": it then belongs to no template, it was placed by hand).
local function rebind_rebuilt(cell,receipts)
  if not (cell and cell.baseline and cell.observed and receipts and next(receipts)) then return end
  local bound={}
  for _,o in pairs(cell.observed) do if o.unit then bound[o.unit]=true end end
  for _,e in ipairs(cell.baseline.entities or {}) do
    local key=Builder.plan_key(e,cell.center)
    local body=receipts[key]
    if body and body.valid and body.unit_number and not bound[body.unit_number] then
      local o=cell.observed[e.entity_number]
      local old=o and o.unit and game.get_entity_by_unit_number(o.unit)
      if not (old and old.valid and Builder.world_key(old)==key) then
        cell.observed[e.entity_number]=S.observe(body)
        bound[body.unit_number]=true
      end
    end
  end
end
M.rebind_rebuilt=rebind_rebuilt
-- Discard with robots: the instance goes back to its template the way robots build. What the player added is
-- marked for deconstruction, what he removed or moved gets its ghost back, a turn or a setting is put back on the
-- object itself (as robot plans copy settings). The same rules as every robot plan: what holds no fluid goes (items
-- travel with the robots), fluid stops with "Leave it there". Everything is checked before anything changes.
-- Max, 2026-12-06, on the Patches window that said Stitch and Discard are off while robots build:
-- "i want that with robots too".
local function robot_discard_now(player,task)
  local db=M.store();local cell=db.cells[task.cell];local sf=db.world_surface;local force=player.force
  assert(cell,'The instance of these changes is gone.')
  local direct,removals,builds={},{},{}
  for _,c in ipairs(task.changes) do
    assert(not c.tile,'Robots cannot lay or take up floor tiles. Switch on Instant build to discard a floor change.')
    local now=c.after and S.find(sf,c.after,cell.center)
    assert(not ReferenceClaims.is_unlinked(cell.unlinked_units,now),'This patch targets an unlinked entity.')
    if c.after_observation then
      local current=now and S.observe(now)
      assert(current and current.id==c.after_observation.id and current.unit==c.after_observation.unit,
        'This patch is out of date. Reopen patch review and retry.')
    end
    local in_place=now and c.before and c.after_observation and c.before.name==c.after.name
      and D.key(c.before)==D.key(c.after) and (c.before.quality or 'normal')==(c.after.quality or 'normal')
    if in_place then direct[#direct+1]={c=c,target=now}
    else
      if now then
        local id=Builder.world_key(now)
        local reason=Builder.native_removal_reason(now)
        if not Builder.left_in_place(id,reason) then
          assert(not reason,'Fabric kept '..id..' because '..tostring(reason)..'.')
          removals[#removals+1]={id=id,entity=now}
        end
      end
      if c.before then builds[#builds+1]=c.before end
    end
  end
  for _,d in ipairs(direct) do
    local c,target=d.c,d.target
    if (c.after.direction or 0)~=(c.before.direction or 0) then
      target.direction=c.before.direction or 0
      assert(target.direction==(c.before.direction or 0),'Factorio could not restore the entity rotation.')
    end
    local rotated=S.copy(c.after);rotated.direction=c.before.direction
    if D.signature(rotated)~=D.signature(c.before) then restore_patch_settings(target,c.before,cell.center) end
  end
  local work=RobotBuilder.work(true)
  work.build_receipts=work.build_receipts or {}
  for _,r in ipairs(removals) do RobotBuilder.request_removal(work,r.id,r.entity,force,cell.id) end
  if builds[1] then
    local snapshot=S.empty();snapshot.entities={}
    for i,e in ipairs(builds) do local copy=S.copy(e);copy.entity_number=i;snapshot.entities[i]=copy end
    work.build_receipts[cell.id]=work.build_receipts[cell.id] or {}
    RobotBuilder.request_build(work,sf,force,{snapshot=snapshot,center=cell.center,cell=cell.id},work.build_receipts[cell.id])
  end
  if removals[1] or builds[1] then
    -- The instance's open plan closes once the robots are done; then the rebuilt objects are its own again.
    work.force_index=force.index
    local scope=work.scopes[cell.id]
    if not scope then
      scope={tasks={},shadow_plans={},configured=work.configured or {},build_receipts=work.build_receipts,build_mode='robots'}
      work.scopes[cell.id]=scope
    end
    scope.tasks[#scope.tasks+1]={kind='robot_rebind',cell=cell.id}
  end
  M.scan_patches({cell})
end
local function robot_discard(player,cell,changes)
  for _,c in ipairs(changes) do
    if c.tile then
      player.print('[Fabric] Discard refused: robots cannot lay or take up floor tiles. Switch on Instant build to discard a floor change. Nothing was changed.')
      return
    end
  end
  local task={kind='robot_discard',cell=cell.id,changes=S.copy(changes)}
  if storage.fabric_job then queue(task);return end
  local ok,err=pcall(robot_discard_now,player,task)
  if not ok then player.print('[Fabric] Discard refused: '..tostring(err)) end
end
-- Stitches hand-built objects into one template: the player chose both the objects and the template.
function M.stitch_hand(player,cell,target,changes)
  local own=S.copy(target.ref);own.slot_assignments=nil
  -- The objects stay standing, with what they hold.
  keep_standing(cell,changes)
  M.patch_action(player,cell,own,changes,true,true)
end
-- adopt: the changes are objects the player built by hand and now makes part of the template. They stay standing
-- as they are (with what they hold); the template's rebuild finds them in place.
function M.patch_action(player,cell,ref,changes,commit,adopt)
  local robots=M.store().build_mode=='robots'
  if robots and not commit then return robot_discard(player,cell,changes) end
  local what,why
  -- Robots take nothing away for a Stitch: the instance already stands as the template will say.
  if not adopt and not robots then what,why=world_change_blocker(cell,changes,commit) end
  if what then
    player.print({'','[Fabric] ',commit and 'Stitch' or 'Discard',' refused: ',what,why,'. Nothing was changed.'})
    return
  end
  -- An object taken away by hand can have lost its owner record (removing another template from the
  -- instance rebuilds the records from what stands). It comes back now, so it is this placement's again.
  cell.owners=cell.owners or {}
  for _,c in ipairs(changes) do
    if not c.tile and c.before then
      local owner_key=c.before.name..'@'..D.key(c.before)
      cell.owners[owner_key]=cell.owners[owner_key] or ref.id
    end
  end
  -- Stitching writes the template from its stored state plus these changes and renders its editor anew: edits
  -- made in the Template Library and not stitched yet would be lost, so they come first.
  local into=commit and ref.template_id and M.template(ref.template_id)
  if into and M.check_dirty(into) then
    player.print('[Fabric] Stitch refused: '..into.name..' has changes in the Template Library that are not stitched yet. Stitch or discard them there first. Nothing was changed.')
    return
  end
  if commit then
    assert(not ref.neighbor,'Open the neighbor to edit its source templates.')
    assert(not next(ref.slot_assignments or {}),'Edit the filled slot templates directly in the collection to stitch their changes.')
    local t=M.template(ref.template_id);local mapped={}
    local inverse={direction=(-(ref.direction or 0))%16}
    for _,c in ipairs(changes) do
      local copy=S.copy(c)
      for _,key in ipairs({'before','after'}) do if c[key] then
        local data=S.empty();data.entities={S.copy(c[key])}
        data.entities[1].position.x=data.entities[1].position.x-(ref.x or 0);data.entities[1].position.y=data.entities[1].position.y-(ref.y or 0)
        data=S.transform(data,inverse);data=S.transform(data,{flip_horizontal=ref.flip_horizontal,flip_vertical=ref.flip_vertical})
        -- Down through the references a passed slot came from, then into its filler (Slots.chain).
        for _,tr in ipairs(ref.slot_chain or {}) do
          data.entities[1].position.x=data.entities[1].position.x-(tr.x or 0);data.entities[1].position.y=data.entities[1].position.y-(tr.y or 0)
          data=S.transform(data,{direction=(-(tr.direction or 0))%16})
          if tr.flip_horizontal or tr.flip_vertical then data=S.transform(data,{flip_horizontal=tr.flip_horizontal,flip_vertical=tr.flip_vertical}) end
        end
        copy[key]=data.entities[1]
      end end
      mapped[#mapped+1]=copy
    end
    local own=D.apply(t.snapshot,mapped)
    M.ensure_area(player,t);M.render_editor(player,t,own)
    -- With robots the changes stay standing as they are: the instance already stands as the template now says.
    -- The robot plan that follows finds them as this instance's own (receipts), builds nothing here and takes
    -- nothing away; the other instances get ghosts and deconstruction marks.
    if robots and not adopt then keep_standing(cell,changes) end
    if not adopt then
      if not robots then M.apply_world_changes(cell,changes,true) end
      ref.patches={}
    end
    M.commit(player,t,own)
  else M.apply_world_changes(cell,changes,true);M.scan_patches() end
end
function M.rebuild_world(player)
  if storage.fabric_job and not storage.fabric_job.in_task then queue{kind='world'};return end
  local db=M.store();if not db.world_origin then return end
  assert(db.build_mode~='robots','Request robot reconciliation through the Fabric command queue.')
  local legacy_fixture=script.active_mods['fabric-ui-test-driver'] and script.test_arg=='unit'
  if (db.world_cell_cache_v2 or db.world_built_bounds) and not legacy_fixture then
    -- Startup migrations have no GUI queue yet, but must use the same safe
    -- world planner as interactive commands.
    if storage.fabric_job then return M.run_task(player,{kind='world'}) end
    local immediate={tasks={},index=0,in_task=true,synchronous=true}
    storage.fabric_job=immediate
    local ok,err=pcall(function()
      if not db.world_cell_cache_v2 then M.run_task(player,{kind='world',prime=true}) end
      M.run_task(player,{kind='world'})
      while immediate.index<#immediate.tasks do
        immediate.index=immediate.index+1
        M.run_task(player,immediate.tasks[immediate.index])
      end
    end)
    storage.fabric_job=nil
    if not ok then error(err) end
    return
  end
  db.world_cell_cache=nil;db.world_cell_cache_v2=nil;db.world_outer_signature=nil
  M.scan_patches()
  M.neighbors()
  local sf=db.world_surface
  local extent={left_top={x=db.cells[1].left_top.x,y=db.cells[1].left_top.y},right_bottom={x=db.cells[1].right_bottom.x,y=db.cells[1].right_bottom.y}}
  for _,cell in ipairs(db.cells) do
    for _,layer in ipairs(cell_layers(cell)) do
      local b=S.shift_bounds(S.bounds(layer.snapshot),cell.center)
      extent.left_top.x=math.min(extent.left_top.x,b.left_top.x);extent.left_top.y=math.min(extent.left_top.y,b.left_top.y)
      extent.right_bottom.x=math.max(extent.right_bottom.x,b.right_bottom.x);extent.right_bottom.y=math.max(extent.right_bottom.y,b.right_bottom.y)
    end
  end
  if db.world_built_bounds then S.clear(sf,db.world_built_bounds) end
  generate(sf,extent);S.clear(sf,extent);floor(sf,extent,'grass-1');db.world_built_bounds=extent
  local function outside(p)
    for _,cell in ipairs(db.cells) do if S.inside(p,cell.bounds) then return false end end
    return true
  end
  -- The outermost cells still have extensions: do not cut off ramp supports or rails.
  db.world_outer_receipts={}
  for _,cell in ipairs(db.cells) do
    floor(sf,cell.bounds,'refined-concrete');cell.groups={}
    for _,layer in ipairs(cell_layers(cell)) do
      Builder.remember_placement(db.world_outer_receipts,S.place(sf,player.force,layer.snapshot,cell.center,outside))
    end
  end
  for _,cell in ipairs(db.cells) do
    for _,ref in ipairs(cell.items) do
      local group={name=M.ref_name(ref),icon=ref.icon,entities={}}
      local layers,center
      if ref.neighbor then layers=cell_layers(db.cells[ref.neighbor]);center=db.cells[ref.neighbor].center
      else layers=M.layers(ref.template_id,nil,ref.slot_assignments);center=cell.center end
      for _,layer in ipairs(layers) do
        local snapshot=ref.neighbor and layer.snapshot or S.transform(layer.snapshot,ref)
        for _,e in ipairs(S.place(sf,player.force,snapshot,center,cell.bounds)) do group.entities[#group.entities+1]=e end
      end
      cell.groups[ref.id]=group
    end
  end
  -- Rails crossing a cell boundary may need a support from a later cell.
  S.settle(sf,player.force)
  for _,cell in ipairs(db.cells) do
    for _,layer in ipairs(cell_layers(cell)) do S.rewire(sf,layer.snapshot,cell.center) end
    for _,ref in ipairs(cell.items) do
      local group=cell.groups[ref.id];group.entities={}
      local layers=ref.neighbor and cell_layers(db.cells[ref.neighbor]) or M.layers(ref.template_id,nil,ref.slot_assignments)
      local center=ref.neighbor and db.cells[ref.neighbor].center or cell.center
      for _,layer in ipairs(layers) do
        local snapshot=ref.neighbor and layer.snapshot or S.transform(layer.snapshot,ref)
        for _,e in ipairs(snapshot.entities or {}) do
          local pos={x=e.position.x+center.x,y=e.position.y+center.y}
          if S.inside(pos,cell.bounds) then
            local real=S.find(sf,e,center);if real then group.entities[#group.entities+1]=real end
          end
        end
      end
    end
  end
  for _,cell in ipairs(db.cells) do
    cell.baseline,cell.observed=S.capture(sf,player.force,cell.bounds,cell.center)
    cell.exact_baseline_bounds=true
    cell.owners={}
    for _,ref in ipairs(cell.items) do
      for _,entity in ipairs((cell.groups[ref.id] or {}).entities or {}) do
        if entity.valid then local key=entity.name..'@'..(entity.position.x-cell.center.x)..','..(entity.position.y-cell.center.y);if not ref.neighbor or not cell.owners[key] then cell.owners[key]=ref.id end end
      end
    end
    for _,ref in ipairs(cell.items) do M.apply_world_changes(cell,ref.patches or {}) end
      -- What was built by hand is put back like every other local change.
      M.apply_world_changes(cell,cell.hand or {})
  end
end
local function read_legacy_generation(encoded)
  if type(encoded)~='string' then return nil end
  local ok,parts=pcall(helpers.json_to_table,encoded)
  if not ok or type(parts)~='table' then return nil end
  for _,part in ipairs(parts) do
    if type(part.snapshot)~='table' or type(part.center)~='table' then return nil end
    local ids,wires={},{}
    for _,entity in ipairs(part.snapshot.entities or {}) do ids[entity.entity_number]=true end
    for _,wire in ipairs(part.snapshot.wires or {}) do
      if ids[wire[1]] and ids[wire[3]] then wires[#wires+1]=wire end
    end
    part.snapshot.wires=wires
  end
  return parts
end

local function same_parts(previous,desired)
  if not previous or #previous~=#desired then return false end
  for i,part in ipairs(desired) do
    local old=previous[i]
    if part.ref~=old.ref or part.center.x~=old.center.x or part.center.y~=old.center.y
      or M.signature(part.snapshot)~=M.signature(old.snapshot) then return false end
  end
  return true
end

local function outer_destination(db,entity)
  for _,cell in ipairs(db.cells) do
    if not cell.baseline and S.inside(entity.position,cell.bounds) then return cell end
  end
end

local function initialize_groups(cell)
  cell.groups={}
  for _,ref in ipairs(cell.items) do
    cell.groups[ref.id]={name=M.ref_name(ref),icon=ref.icon,entities={}}
  end
end

local function world_transaction(job)
  return job and (job.world_transaction or job.slot_transaction)
end

local function plan_world_edit(player,task,job,db)
  local tx=world_transaction(job)
  local previous,next_ref,last_count={},db.next_ref,db.last_rebuilt_cells
  for _,cell in ipairs(db.cells) do
    previous[cell.id]={items=cell.items,neighbors=cell.neighbor_order_initialized}
    cell.items=S.copy(cell.items)
  end
  tx.planning=true
  local ok,err=pcall(function()
    tx.before_composition=assert(M.run_task(player,{kind='world',inspect=true}),'The world has no published origin.')
    for _,cell in ipairs(db.cells) do
      cell.items=S.copy(previous[cell.id].items)
      cell.neighbor_order_initialized=previous[cell.id].neighbors
    end
    db.next_ref=next_ref
    local target=assert(db.cells[tx.cell],'The target instance is no longer available.')
    if tx.insert then
      assert(tx.insert.id==next_ref,'The reference ID has already been used.')
      table.insert(target.items,math.min(tx.index or (#target.items+1),#target.items+1),tx.insert)
      db.next_ref=next_ref+1
    else
      local selected,index
      for i,ref in ipairs(target.items) do if ref.id==tx.ref then selected,index=ref,i;break end end
      assert(selected,'The host reference is no longer available.')
      if tx.remove then
        assert(not selected.origin and not selected.neighbor,'Only a placed template can be removed.')
        table.remove(target.items,index)
      else
        assert(helpers.table_to_json(selected.slot_assignments or {})==helpers.table_to_json(tx.before),
          'Slot assignments changed before Fabric could plan them.')
        selected.slot_assignments=tx.assignments
      end
    end
    M.run_task(player,task)
    tx.planned={}
    for _,cell in ipairs(db.cells) do
      tx.planned[cell.id]={items=cell.items,neighbors=cell.neighbor_order_initialized}
    end
    tx.next_ref,tx.last_count=db.next_ref,db.last_rebuilt_cells
  end)
  tx.planning=nil
  for _,cell in ipairs(db.cells) do
    cell.items=previous[cell.id].items
    cell.neighbor_order_initialized=previous[cell.id].neighbors
  end
  db.next_ref,db.last_rebuilt_cells=next_ref,last_count
  if not ok then error(err,0) end
end

function M.reject_unstarted_world_edit(job)
  local tx=world_transaction(job)
  local standalone=job.action=='placement_finish' and #job.tasks==0 and M.store().build_mode=='robots'
  if (not tx and job.action~='slot_apply' and not standalone) or (tx and (tx.committed or (tx.instant_retirement and tx.instant_retirement.started))) then return false end
  for _,area in ipairs(tx and tx.scratch or {}) do
    if area.surface.valid then S.clear(area.surface,area.bounds) end
  end
  return true
end

local function robot_work(job)
  local work=RobotBuilder.work(true)
  if job.robot_build and not work.robot_build then
    work.robot_build=job.robot_build
    work.build_receipts=job.build_receipts or {}
    work.configured=job.configured or {}
  end
  return work
end

local function fold_robot_cell(cell,player)
  local work=RobotBuilder.work()
  if not (work and work.robot_build and cell.baseline and cell.observed) then return end
  local requests=work.robot_build
  local pulse=work.scopes[cell.id]
  if not pulse then return end
  RobotBuilder.await(work,true)
  local snapshot,observed,sources=S.capture(M.store().world_surface,player.force,cell.bounds,cell.center,nil,true)
  local owners=pulse.owners
  if not owners then
    owners={}
    for _,part in ipairs((M.store().world_generations or {})[cell.id] or {}) do
      for _,entity in ipairs(part.snapshot.entities) do
        local key=Builder.plan_key(entity,part.center)
        if owners[key]==nil then owners[key]=part.ref
        elseif owners[key]~=part.ref then owners[key]=false end
      end
    end
  end
  Builder.fold_robot(cell,snapshot,observed,sources,work.build_receipts[cell.id] or {},
    requests.removals,requests.builds,work.configured and work.configured[cell.id],pulse.plan,owners)
end

local function configure_outer_body(world,force,entity,id,before,desired,part)
  local position=entity.position
  local footprint=S.bounds{entities={{name=desired.name,position={x=0,y=0}}}}
  local bounds=S.shift_bounds(footprint,position)
  bounds.left_top.x=bounds.left_top.x-8;bounds.left_top.y=bounds.left_top.y-8
  bounds.right_bottom.x=bounds.right_bottom.x+8;bounds.right_bottom.y=bounds.right_bottom.y+8
  local function payload()
    local current,_,sources=S.capture(world,force,bounds,part.center,nil,true)
    for _,record in ipairs(current.entities) do
      if sources[record.entity_number]==entity then return record end
    end
  end
  local actual=payload()
  if not actual or entity.to_be_deconstructed() then
    return false,'The exact exterior body for '..id..' cannot be configured.'
  end
  if D.signature(actual)==D.signature(desired) then return true end
  if D.signature(actual)~=D.signature(before) then
    return false,'The exterior body for '..id..' has local settings.',true
  end
  local scratch=owned_scratch_surface('outer_planning_surface','Fabric Exterior Planning')
  local ok,err=pcall(function()
    generate(scratch,bounds);S.clear(scratch,bounds);floor(scratch,bounds,'refined-concrete')
    S.place(scratch,force,part.snapshot,part.center,bounds,true)
    S.settle(scratch,force)
    local source=S.find(scratch,desired,part.center)
    assert(source and Builder.world_key(source)==id,'Fabric could not prepare exterior settings for '..id..'.')
    Builder.copy_settings(entity,source)
    local applied=payload()
    assert(applied and D.signature(applied)==D.signature(desired),'The engine did not confirm the exterior settings for '..id..'.')
  end)
  S.clear(scratch,bounds)
  if not ok then return false,tostring(err) end
  return true
end

local function desired_robot_specs(parts,outer)
  local result={}
  for _,part in ipairs(parts) do
    for _,spec in ipairs(part.snapshot.entities or {}) do
      local id=Builder.plan_key(spec,part.center)
      if not outer or not result[id] then
        result[id]={spec=spec,center=part.center,part=outer and part or nil}
      end
    end
  end
  return result
end

local function keep_boundary_signals(desired,cell,placements)
  local indexed,positions,suggestions={}, {}, {}
  local serial=0
  local function signal(entity)
    local prototype=prototypes.entity[entity.name]
    return prototype and (prototype.type=='rail-signal' or prototype.type=='rail-chain-signal')
  end
  local function signal_position(entity,p)
    return p.x..','..p.y..':'..(entity.rail_layer or 'ground')
  end
  local function offset(entity,center)
    return {x=entity.position.x+center.x,y=entity.position.y+center.y}
  end
  for _,entity in ipairs(desired.entities) do
    indexed[Builder.plan_key(entity,cell.center)]=entity.entity_number
    serial=math.max(serial,entity.entity_number)
    if signal(entity) then positions[signal_position(entity,offset(entity,cell.center))]=true end
  end
  local bounds=cell.bounds
  for _,layer in ipairs(placements) do
    for _,entity in ipairs(layer.snapshot.entities or {}) do
      if signal(entity) then
        local p=offset(entity,layer.center)
        local edge=math.min(p.x-bounds.left_top.x,p.y-bounds.left_top.y,bounds.right_bottom.x-p.x,bounds.right_bottom.y-p.y)
        local slot=signal_position(entity,p)
        if edge<=3 and S.inside(p,bounds) and not positions[slot] then
          suggestions[slot]={entity=entity,position=p,layer=layer}
        end
      end
    end
  end
  local keys,added={},{}
  for key in pairs(suggestions) do keys[#keys+1]=key end
  table.sort(keys)
  for _,key in ipairs(keys) do
    local item=suggestions[key]
    local copy=S.copy(item.entity)
    serial=serial+1
    copy.entity_number=serial
    copy.position={x=item.position.x-cell.center.x,y=item.position.y-cell.center.y}
    desired.entities[#desired.entities+1]=copy
    indexed[Builder.plan_key(copy,cell.center)]=serial
    added[serial]=true
  end
  if not next(added) then return end
  local recorded={}
  local function wire_key(wire)
    local a,b=wire[1]..':'..wire[2],wire[3]..':'..wire[4]
    return a<b and (a..'>'..b) or (b..'>'..a)
  end
  desired.wires=desired.wires or {}
  for _,wire in ipairs(desired.wires) do recorded[wire_key(wire)]=true end
  for _,layer in ipairs(placements) do
    local endpoints={}
    for _,entity in ipairs(layer.snapshot.entities or {}) do
      endpoints[entity.entity_number]=indexed[Builder.plan_key(entity,layer.center)]
    end
    for _,wire in ipairs(layer.snapshot.wires or {}) do
      local a,b=endpoints[wire[1]],endpoints[wire[3]]
      if a and b and (added[a] or added[b]) then
        local link={a,wire[2],b,wire[4]}
        local key=wire_key(link)
        if not recorded[key] then
          desired.wires[#desired.wires+1]=link
          recorded[key]=true
        end
      end
    end
  end
end

-- What a neighbour extends into this instance's square and could not be built there: {name, position (world),
-- direction, cause, neighbor}. Nothing of the instance is removed for it.
local function fill_neighbors(scratch,force,cell,fill)
  local ignore={}
  for _,e in ipairs(scratch.find_entities_filtered{area=cell.bounds,to_be_deconstructed=true}) do ignore[e]=true end
  local left,tried={},{}
  -- What the player built in this instance himself (by hand, or as a local change of a template) is not part of
  -- the composition, but it holds its spot against a neighbour all the same: it stands in here while the
  -- neighbours' parts are tried.
  local stand_ins={}
  local function stand_in(changes)
    for _,c in ipairs(changes or {}) do
      if c.after and not c.tile and c.kind=='Added' and prototypes.entity[c.after.name] then
        local ok,made=pcall(scratch.create_entity,{name=c.after.name,force=force,direction=c.after.direction,
          position={cell.center.x+c.after.position.x,cell.center.y+c.after.position.y}})
        if ok and made then stand_ins[#stand_ins+1]=made end
      end
    end
  end
  for _,ref in ipairs(cell.items or {}) do stand_in(ref.patches) end
  stand_in(cell.hand)
  local function refuse(e,pos,cause,neighbor)
    left[#left+1]={name=e.name,position=pos,direction=e.direction or 0,cause=cause,neighbor=neighbor}
  end
  for _,placement in ipairs(fill) do
    local data=S.copy(placement.snapshot)
    local kept,numbers={},{}
    for _,e in ipairs(data.entities or {}) do
      local pos={x=e.position.x+placement.center.x,y=e.position.y+placement.center.y}
      if S.inside(pos,cell.bounds) and not S.find(scratch,e,placement.center) then
        local cause=Builder.in_the_way(scratch,force,e,placement.center,ignore)
        if cause then refuse(e,pos,cause,placement.neighbor)
        else kept[#kept+1]=e;numbers[e.entity_number]=true;tried[#tried+1]={e=e,pos=pos,placement=placement} end
      end
    end
    -- A signal finds no object in its way beside an instance's slanted rail, and the lenient paste here puts it
    -- there, while in the World the two refuse each other and the instance's rail was left out. A neighbour's
    -- signals are therefore tried after its rails stand, by the strict test a player's build passes.
    local signals,rest={},{}
    for _,e in ipairs(kept) do
      local kind=prototypes.entity[e.name].type
      if kind=='rail-signal' or kind=='rail-chain-signal' then signals[#signals+1]=e else rest[#rest+1]=e end
    end
    local function paste(entities)
      local wires={}
      for _,w in ipairs(data.wires or {}) do if numbers[w[1]] and numbers[w[3]] then wires[#wires+1]=w end end
      local part=S.copy(data);part.entities,part.wires,part.tiles=entities,wires,nil
      if entities[1] then S.place(scratch,force,part,placement.center,cell.bounds,true) end
    end
    paste(rest)
    local fit={}
    for _,e in ipairs(signals) do
      local pos={x=e.position.x+placement.center.x,y=e.position.y+placement.center.y}
      if scratch.can_place_entity{name=e.name,position=pos,direction=e.direction,force=force,
        build_check_type=defines.build_check_type.manual} then fit[#fit+1]=e
      else
        numbers[e.entity_number]=nil
        refuse(e,pos,'a rail of this instance',placement.neighbor)
        for i=#tried,1,-1 do if tried[i].e==e then table.remove(tried,i) end end
      end
    end
    paste(fit)
  end
  for _,made in ipairs(stand_ins) do if made.valid then made.destroy() end end
  S.settle(scratch,force)
  local function near_refused_rail(pos)
    for _,entry in ipairs(left) do
      if prototypes.entity[entry.name].type:find('rail',1,true) and not prototypes.entity[entry.name].type:find('signal',1,true)
        and math.abs(entry.position.x-pos.x)<=4 and math.abs(entry.position.y-pos.y)<=4 then return true end
    end
  end
  -- The game refuses a part without naming a cause (a rail across another rail): it is left out as well.
  for _,t in ipairs(tried) do
    if not S.find(scratch,t.e,t.placement.center) then
      local ghosts=scratch.find_entities_filtered{ghost_name=t.e.name,position=t.pos,radius=0.05,force=force}
      if not ghosts[1] then refuse(t.e,t.pos,nil,t.placement.neighbor) end
    end
  end
  -- A signal or stop whose rail was left out would stand as a ghost for ever.
  for _,t in ipairs(tried) do
    local kind=prototypes.entity[t.e.name].type
    if (kind=='rail-signal' or kind=='rail-chain-signal' or kind=='train-stop') and not S.find(scratch,t.e,t.placement.center)
      and near_refused_rail(t.pos) then
      local gone=false
      for _,g in ipairs(scratch.find_entities_filtered{ghost_name=t.e.name,position=t.pos,radius=0.05,force=force}) do g.destroy();gone=true end
      if gone then refuse(t.e,t.pos,'its rail has no room',t.placement.neighbor) end
    end
  end
  return left
end
-- The neighbours' parts that have no room in this instance; with a neighbour's cell id only that one's.
function M.neighbor_left(cell,neighbor)
  local out={}
  for index,entry in ipairs(cell.neighbor_left or {}) do
    if not neighbor or entry.neighbor==neighbor then out[#out+1]={index=index,entry=entry} end
  end
  return out
end
-- Whether a save still holds what an older version did: a neighbour's part where an instance's own object
-- belongs, or outward parts built around nature.
function M.needs_world_repair()
  local db=M.store()
  if db.outer_wild_rev~=1 and db.world_outer_regions and db.world_outer_regions[1] then return true end
  for _,cell in ipairs(db.cells or {}) do if M.neighbor_refill(cell) then return true end end
  return false
end
-- How an instance's square is read from the map. Raised when the reading changes what it sees: an instance
-- whose baseline was read the older way is rendered once more, so that what was missing unseen gets built and
-- what stands is its own again. 2: rail signals at the square's edge (their rail just outside) are seen.
-- 3: where two references overlap, the World builds the piece the editor builds (every refused piece is dropped).
M.CAPTURE_REV=3
function M.capture_refill(cell)
  return cell.baseline~=nil and cell.capture_rev~=M.CAPTURE_REV
end
function M.neighbor_refill(cell)
  if M.capture_refill(cell) then return true end
  local has=false
  for _,ref in ipairs(cell.items or {}) do if ref.neighbor then has=true end end
  if not has then return false end
  return cell.neighbor_fill_rev~=1
end
function M.run_task(player,task,background)
  local db=M.store();local job=background or storage.fabric_job
  assert(not db.attached or player.force.index==db.force_index,'Fabric player changed force during this job.')
  if task.kind=='generate_region' then generate(task.surface,task.bounds)
  elseif task.kind=='clear_wild_region' then
    -- The land an instance's outward parts reach into is cleared as a whole, not only under each part: rails
    -- through a forest left the next instance's ground half wild (Max, 2026-12-01). Instance squares are skipped.
    Builder.clear_wild_region(db.world_surface,player.force,task.bounds,db.cells)
    if task.once then db.outer_wild_rev=1 end
  elseif task.kind=='generate' then task.surface.request_to_generate_chunks(task.position,0);task.surface.force_generate_chunk_requests()
  elseif task.kind=='floor' then floor(task.surface,task.bounds,task.name)
  elseif task.kind=='clear' then S.clear(task.surface,task.bounds)
  elseif task.kind=='editor' then
    local t=M.template(task.id);local area=t.area;local sf=db.collection_surface
    local tasks={}
    for x=math.floor(area.edit_bounds.left_top.x/32),math.floor((area.edit_bounds.right_bottom.x-1)/32) do
      for y=math.floor(area.edit_bounds.left_top.y/32),math.floor((area.edit_bounds.right_bottom.y-1)/32) do
        if not sf.is_chunk_generated{x,y} then tasks[#tasks+1]={kind='generate',surface=sf,position={x=x*32+16,y=y*32+16}} end
      end
    end
    tasks[#tasks+1]={kind='clear',surface=sf,bounds=area.edit_bounds}
    tile_tasks(tasks,sf,area.edit_bounds,'refined-concrete')
    tasks[#tasks+1]={kind='editor_finish',id=t.id,own=task.own}
    insert_tasks(tasks)
  elseif task.kind=='editor_finish' then
    job.in_task=true;job.prepared=true
    M.render_editor(player,M.template(task.id),task.own)
    job.in_task=nil;job.prepared=nil
  elseif task.kind=='world' then
    local tx=world_transaction(job)
    if tx and not tx.planning and not tx.committed and not task.prime then
      return plan_world_edit(player,task,job,db)
    end
    if not db.world_origin then return end
    local robots=db.build_mode=='robots'
    if not task.prime and not task.inspect then
      local pending=RobotBuilder.work()
      assert(robots or not (pending and (next(pending.scopes) or pending.robot_conflict)),
        'Wait for existing robot work before reconciling this world in Instant build mode.')
      job.build_mode=robots and 'robots' or 'instant'
    end
    M.neighbors()
    local sf=db.world_surface
    local before=tx and tx.planning and not task.inspect and tx.before_composition
    local cache=before and before.cache or db.world_cell_cache_v2 or {}
    local candidates={};local cells={};local plans={};local generations={}
    local legacy_generations={}
    local function clipped(snapshot,center,accept)
      local data=S.copy(snapshot);data.entities={};data.tiles={}
      local included={}
      for _,entity in ipairs(snapshot.entities or {}) do
        if accept({x=center.x+entity.position.x,y=center.y+entity.position.y}) then
          data.entities[#data.entities+1]=entity
          included[entity.entity_number]=true
        end
      end
      data.wires={}
      for _,wire in ipairs(snapshot.wires or {}) do
        if included[wire[1]] and included[wire[3]] then data.wires[#data.wires+1]=wire end
      end
      for _,tile in ipairs(snapshot.tiles or {}) do
        if accept({x=center.x+tile.position.x,y=center.y+tile.position.y}) then data.tiles[#data.tiles+1]=tile end
      end
      if #data.entities==0 and #data.tiles==0 then return nil end
      return data
    end
    local function outside(pos)
      for _,cell in ipairs(db.cells) do if S.inside(pos,cell.bounds) then return false end end
      return true
    end
    local outer={};local regions={};local forced={}
    for _,cell in ipairs(db.cells) do
      local parts={};local plan={};plans[cell.id]=plan
      for _,ref in ipairs(cell.items) do
        local layers=ref.neighbor and cell_layers(db.cells[ref.neighbor]) or M.layers(ref.template_id,nil,ref.slot_assignments)
        local center=ref.neighbor and db.cells[ref.neighbor].center or cell.center
        for _,layer in ipairs(layers) do
          local snapshot=ref.neighbor and layer.snapshot or S.transform(layer.snapshot,ref)
          local data=clipped(snapshot,center,function(pos)return S.inside(pos,cell.bounds) end)
          if data then
            parts[#parts+1]={ref=ref.id,snapshot=data,center=center}
            plan[#plan+1]={kind='place',snapshot=snapshot,center=center,bounds=cell.bounds,neighbor=ref.neighbor}
          end
        end
      end
      generations[cell.id]=parts
      local signature=helpers.table_to_json(parts)
      candidates[cell.id]=signature
      if not before and not db.world_generations and not task.prime and not task.inspect then
        legacy_generations[cell.id]=read_legacy_generation(cache[cell.id])
      end
      -- An instance with a neighbour is rendered anew once: in older saves a neighbour's part replaced the
      -- instance's own objects.
      local refill=not task.inspect and not task.prime and M.neighbor_refill(cell)
      if refill then forced[cell.id]=true end
      if refill or (cache[cell.id]~=signature and not same_parts(legacy_generations[cell.id],parts)) then
        cells[#cells+1]=cell
      end
      for _,layer in ipairs(cell_layers(cell)) do
        local data=clipped(layer.snapshot,cell.center,outside)
        if data then
          outer[#outer+1]={snapshot=data,center=cell.center}
          regions[#regions+1]=S.shift_bounds(S.bounds(data),cell.center)
        end
      end
    end
    local outer_signature=helpers.table_to_json(outer)
    if task.inspect then
      return {cache=candidates,generations=generations,outer_signature=outer_signature,outer=outer}
    end
    if task.prime then
      db.world_cell_cache_v2=candidates;db.world_generations=generations
      db.world_outer_signature=outer_signature;db.world_outer_regions=regions;db.world_outer_generation=outer
      return
    end
    local previous_outer=before and before.outer_signature or db.world_outer_signature
    local previous_outer_parts=before and before.outer or db.world_outer_generation or read_legacy_generation(previous_outer)
    local outer_changed=outer_signature~=previous_outer and not same_parts(previous_outer_parts,outer)
    db.last_rebuilt_cells=#cells
    -- Once per save: nature and enemies leave the land the instances' outward parts reach into (Instant build).
    local wild_once=not robots and db.outer_wild_rev~=1 and #regions>0
    if #cells==0 and not outer_changed and not wild_once then
      if tx and tx.planning then insert_tasks{{kind='world_slot_commit'}} end
      return
    end
    if robots then
      job.robot_active_scopes={}
      for _,cell in ipairs(cells) do
        job.robot_active_scopes[cell.id]=true
        fold_robot_cell(cell,player)
      end
      if outer_changed then job.robot_active_scopes[0]=true end
    end
    M.scan_patches(cells)
    local tasks={}
    local incremental,shadow={},{}
    if robots then
      local function check_tiles(parts)
        for _,part in ipairs(parts) do
          assert(#(part.snapshot.tiles or {})==0,'Fabric robot mode cannot reconcile authored tiles yet.')
        end
      end
      check_tiles(outer)
      for _,cell in ipairs(cells) do check_tiles(generations[cell.id]) end
    end
    if outer_changed then
      local additions,removed,settings=Builder.outer_changes(previous_outer_parts,outer)
      if robots then
        tasks[#tasks+1]={kind='robot_scope',cell=0,wanted=desired_robot_specs(outer,true),outer_settings=settings}
      end
      if next(removed) then tasks[#tasks+1]={kind='outer_removals',removed=removed} end
      for _,part in ipairs(additions) do
        tasks[#tasks+1]={kind='generate_region',surface=sf,bounds=S.shift_bounds(S.bounds(part.snapshot),part.center)}
        if not robots and not wild_once then
          tasks[#tasks+1]={kind='clear_wild_region',bounds=S.shift_bounds(S.bounds(part.snapshot),part.center)}
        end
        tasks[#tasks+1]={kind='place',snapshot=part.snapshot,center=part.center,cell=0,additive=true}
      end
    end
    if wild_once then
      local at=1
      for _,region in ipairs(regions) do
        table.insert(tasks,at,{kind='generate_region',surface=sf,bounds=region})
        table.insert(tasks,at+1,{kind='clear_wild_region',bounds=region,once=true});at=at+2
      end
    end
    for _,cell in ipairs(cells) do
      local generations_before=before and before.generations or db.world_generations
      local previous=generations_before and generations_before[cell.id] or legacy_generations[cell.id]
      local pending=RobotBuilder.work()
      local needs_robot_merge=robots and pending and pending.scopes[cell.id]
      -- The difference between two lists of parts holds only for an instance that stands as its list says. A piece
      -- the list names but a later paste replaced is on both lists and was never built: Exit lane's chosen signal
      -- and rails stayed out of the World after Stitch. Such an instance is rendered anew from its parts.
      local lacking=false
      if previous and cell.baseline then
        local have,neighbor={},{}
        for _,e in ipairs(cell.baseline.entities or {}) do have[Builder.plan_key(e,cell.center)]=true end
        for _,ref in ipairs(cell.items) do if ref.neighbor then neighbor[ref.id]=true end end
        for _,part in ipairs(previous) do if not neighbor[part.ref] and not lacking then
          for _,e in ipairs(part.snapshot.entities or {}) do
            if not have[Builder.plan_key(e,part.center)] then lacking=true;break end
          end
        end end
      end
      local additions=not lacking and not forced[cell.id] and not needs_robot_merge and cell.observed and Builder.plan(previous,generations[cell.id])
      if additions and not Builder.has_overlap(additions,cell) then
        incremental[cell.id] = additions
      elseif cell.baseline then
        assert(cell.observed, 'Fabric has no ownership evidence for instance ' .. cell.id)
        shadow[cell.id]=true
      else
        shadow[cell.id]=true
        if not cache[cell.id] then tasks[#tasks+1]={kind='generate_region',surface=sf,bounds=cell.bounds} end
        if not robots then
          tasks[#tasks+1]={kind='world_fresh',cell=cell.id}
          local tile=M.world_floor() -- the grid's floor (floor.lua); none lays nothing
          if tile then tile_tasks(tasks,sf,cell.bounds,tile) end
        end
      end
      if tx and tx.planning then
        tx.group_cells[cell.id]=true
      else
        initialize_groups(cell)
      end
    end
    for _,cell in ipairs(cells) do
      local additions = incremental[cell.id]
      if additions then
        if robots then tasks[#tasks+1]={kind='robot_scope',cell=cell.id,wanted=desired_robot_specs(generations[cell.id]),plan=additions} end
        if next(additions.removals) or next(additions.removed_links) then
          tasks[#tasks+1]={kind='incremental_remove',cell=cell.id,plan=additions}
        end
        for _,part in ipairs(additions.parts) do
          tasks[#tasks+1]={kind='place',snapshot=part.snapshot,center=part.center,cell=cell.id,additive=true,ghosts=part.ghosts}
        end
      else
        tasks[#tasks+1]={kind='world_shadow',cell=cell.id,placements=plans[cell.id],fill=true}
      end
    end
    tasks[#tasks+1]={kind=robots and 'world_finish_robots' or 'world_finish_rails'}
    for _,cell in ipairs(cells) do
      local groups,owners
      if robots then
        local parts_by_ref={}
        groups,owners={},{}
        for _,part in ipairs(generations[cell.id]) do
          local parts=parts_by_ref[part.ref] or {}
          parts[#parts+1]=part
          parts_by_ref[part.ref]=parts
        end
        for _,ref in ipairs(cell.items) do
          local group={id=ref.id,neighbor=ref.neighbor,name=M.ref_name(ref),icon=ref.icon,parts=parts_by_ref[ref.id] or {}}
          groups[#groups+1]=group
          tasks[#tasks+1]={kind='group',cell=cell.id,ref=ref.id,accepted=group}
          for _,part in ipairs(group.parts) do
            for _,entity in ipairs(part.snapshot.entities) do
              local key=Builder.plan_key(entity,part.center)
              if not group.neighbor or not owners[key] then owners[key]=group.id end
            end
          end
        end
      else
        for _,ref in ipairs(cell.items) do tasks[#tasks+1]={kind='group',cell=cell.id,ref=ref.id} end
      end
      tasks[#tasks+1]={kind='baseline',cell=cell.id,additions=incremental[cell.id],shadow=shadow[cell.id],
        accepted_groups=groups,accepted_owners=owners}
    end
    tasks[#tasks+1]={kind='world_cache',cache=candidates,generations=generations,outer_signature=outer_signature,regions=regions,outer_generation=outer}
    if tx and tx.planning then
      tx.effects=tasks
      local preparation={}
      for _,step in ipairs(tasks) do
        if step.kind=='world_shadow' then
          preparation[#preparation+1]={kind=step.kind,cell=step.cell,placements=step.placements,prepare_only=true}
        end
      end
      preparation[#preparation+1]={kind='world_slot_commit'}
      insert_tasks(preparation)
    else
      insert_tasks(tasks)
    end
  elseif task.kind=='world_slot_commit' then
    local tx=world_transaction(job)
    local instant=tx.remove and db.sandbox==true and not db.attached and job.build_mode=='instant'
    assert(instant or not tx.instant_retirement,'Finish the saved Instant retirement before changing build mode.')
    if tx.instant_retirement then
      InstantRetirement.deliver(tx.instant_retirement)
      Builder.check_instant_observations(tx.instant_retirement,db.cells,player.force)
    end
    for _,cell in ipairs(db.cells) do
      assert(tx.planned[cell.id],'The world layout changed while planning this edit.')
    end
    local prepared={}
    for _,step in ipairs(tx.effects or {}) do
      if step.kind=='world_shadow' then
        for _,planned in ipairs(assert(tx.shadow_tasks[step.cell],'Slot composition is not ready.')) do
          prepared[#prepared+1]=planned
        end
      else
        prepared[#prepared+1]=step
      end
    end
    if instant then
      for _,step in ipairs(prepared) do
        if step.kind=='place' or step.kind=='incremental_configure' or step.kind=='floor' then
          -- This Remove exposes other authored content. Keep the ordinary
          -- policy until placement can be proven before retiring old bodies.
          instant=false
          break
        end
      end
      assert(instant or not tx.instant_retirement,'A saved retirement cannot add or configure bodies.')
    end
    local retirement=instant and (tx.instant_retirement or InstantRetirement.new(db.world_surface))
    local captures={}
    local final_tasks={}
    for _,step in ipairs(prepared) do
      if not (instant and (step.kind=='incremental_remove' or step.kind=='outer_removals')) then
        final_tasks[#final_tasks+1]=step
      end
      if not tx.instant_retirement and (step.kind=='incremental_remove' or step.kind=='incremental_configure') then
        local cell=db.cells[step.cell]
        local robots=job.build_mode=='robots'
        if not captures[step.cell] then
          captures[step.cell]={S.capture(db.world_surface,player.force,cell.bounds,cell.center,nil,robots)}
        end
        local capture=captures[step.cell]
        if step.kind=='incremental_remove' then
          if instant then
            local previous=db.world_generations and db.world_generations[cell.id]
              or read_legacy_generation((db.world_cell_cache_v2 or {})[cell.id])
            Builder.plan_instant_cell(retirement,cell,step.plan,capture[1],capture[2],capture[3],previous)
          else
            local work=robots and RobotBuilder.work()
            local owns=work and function(entity) return RobotBuilder.owns_removal(work,entity) end
            Builder.check_removals(cell,step.plan,capture[1],capture[2],capture[3],robots,owns)
          end
        else
          Builder.check_configuration(cell,step.plan,capture[1],capture[2],capture[3],step.staging)
        end
      elseif step.kind=='outer_removals' and not tx.instant_retirement then
        local receipts=db.world_outer_receipts or {}
        local function would_transfer(_,entity) return outer_destination(db,entity) end
        if instant then
          retirement.outer_ids=retirement.outer_ids or {}
          for _,id in ipairs(Builder.plan_instant_outer(retirement,receipts,step.removed,player.force,would_transfer)) do
            retirement.outer_ids[#retirement.outer_ids+1]=id
          end
        else
          Builder.check_outer_removals(receipts,step.removed,player.force,would_transfer,job.build_mode=='robots')
        end
      elseif step.kind=='place' and step.additive and job.build_mode=='robots' then
        RobotBuilder.validate_snapshot(step.snapshot)
      end
    end
    if instant then
      tx.instant_retirement=retirement
      Builder.execute_instant_retirement(retirement,player.force)
      local receipts=db.world_outer_receipts or {}
      for _,id in ipairs(retirement.outer_ids or {}) do
        local entity=receipts[id]
        local cell=entity and entity.valid and entity.force==player.force and Builder.world_key(entity)==id and outer_destination(db,entity)
        if cell then
          job.transferred_outer=job.transferred_outer or {}
          job.transferred_outer[cell.id]=job.transferred_outer[cell.id] or {}
          job.transferred_outer[cell.id][id]=entity
        end
        receipts[id]=nil
      end
    end
    for _,cell in ipairs(db.cells) do
      local planned=tx.planned[cell.id]
      cell.items=planned.items
      cell.neighbor_order_initialized=planned.neighbors
      if tx.group_cells[cell.id] then initialize_groups(cell) end
    end
    db.next_ref,db.last_rebuilt_cells=tx.next_ref,tx.last_count
    if tx.insert then M.record_usage(tx.insert.template_id) end
    for index,id in pairs(tx.assignments or {}) do if tx.before[index]~=id then M.record_usage(id) end end
    db.preview_cache={}
    tx.committed=true
    tx.instant_retirement=nil
    tx.effects,tx.scratch,tx.planned,tx.shadow_tasks,tx.before_composition=nil,nil,nil,nil,nil
    insert_tasks(final_tasks)
  elseif task.kind=='world_cache' then
    db.world_cell_cache_v2=task.cache;db.world_generations=task.generations
    db.world_outer_signature=task.outer_signature;db.world_outer_regions=task.regions
    db.world_outer_generation=task.outer_generation
    db.world_outer_receipts=db.world_outer_receipts or {}
    for id in pairs(job.robot_outer_removals or {}) do db.world_outer_receipts[id]=nil end
    for id,entity in pairs(job.build_receipts and job.build_receipts[0] or {}) do db.world_outer_receipts[id]=entity end
  elseif task.kind=='outer_removals' then
    db.world_outer_receipts=db.world_outer_receipts or {}
    local robots=job.build_mode=='robots'
    local request=robots and function(id,entity)
      RobotBuilder.request_removal(robot_work(job),id,entity,player.force,0)
    end
    local owns=robots and function(entity) return RobotBuilder.owns_removal(robot_work(job),entity) end
    job.transferred_outer=job.transferred_outer or {}
    Builder.remove_outer(db.world_outer_receipts,task.removed,player.force,
      function(_,entity) return outer_destination(db,entity) end,
      function(id,entity)
        local cell=outer_destination(db,entity)
        if cell then
          local transfers=job.transferred_outer[cell.id] or {}
          job.transferred_outer[cell.id]=transfers
          transfers[id]=entity
        end
      end,request,owns)
  elseif task.kind=='delete_instance' then InstanceDelete.run(M,player,task,job)
  elseif task.kind=='world_fresh' then
    local cell=db.cells[task.cell]
    local transfers=job.transferred_outer and job.transferred_outer[cell.id]
    for _,entity in ipairs(db.world_surface.find_entities_filtered{area=cell.bounds}) do
      local obstacle=M.fresh_obstacle(db,entity,cell.bounds,player.force,transfers)
      if obstacle=='remove' then
        if entity.type=='cliff' then entity.destroy{do_cliff_correction=true} else entity.destroy{raise_destroy=true} end
      elseif obstacle=='block' then
        -- Built there after the click (the check before the work found nothing): named, so it can be taken away.
        error('Fabric cannot build '..cell.name..': '..(entity.type=='entity-ghost' and entity.ghost_name or entity.name)
          ..' at ('..entity.position.x..', '..entity.position.y..') stands on its square. Remove it and press Retry.')
      end
    end
  elseif task.kind=='world_settle_fresh' or task.kind=='outside_clear' then
    error('This saved Fabric job contains a legacy world mutation. Load its pre-build backup to recover.')
  elseif task.kind=='world_shadow' then
    local cell=db.cells[task.cell]
    local scratch=owned_scratch_surface('build_planning_surface','Fabric Builder Planning')
    local tx=task.prepare_only and world_transaction(job)
    if tx then tx.scratch[#tx.scratch+1]={surface=scratch,bounds=cell.bounds} end
    generate(scratch,cell.bounds)
    S.clear(scratch,cell.bounds)
    floor(scratch,cell.bounds,'refined-concrete')
    -- An instance's square belongs to the instance. Its own parts are composed first, in their order; what a
    -- neighbour extends into the square is then added only where a spot is free, and never replaces anything.
    local fill={}
    for _,placement in ipairs(task.placements) do
      if placement.neighbor then fill[#fill+1]=placement
      else S.place(scratch,player.force,placement.snapshot,placement.center,cell.bounds) end
    end
    S.settle(scratch,player.force)
    -- A step planned by an older version (work that was stopped and comes out of a save) does not say which
    -- placements are a neighbour's: it runs as it was planned, and the instance is rendered once more afterwards.
    if task.fill then
      job.neighbor_left=job.neighbor_left or {}
      job.neighbor_left[cell.id]=fill[1] and fill_neighbors(scratch,player.force,cell,fill) or {}
    end
    local desired,_,staged=S.capture(scratch,player.force,cell.bounds,cell.center,nil,job.build_mode=='robots')
    if job.build_mode=='robots' then keep_boundary_signals(desired,cell,task.placements) end
    local previous=cell.baseline or S.empty()
    -- What was left out here is tried again with every render: in the baseline it stands for no object, and
    -- planned against it, it was never built, also once its spot was free.
    if cell.left_out and next(cell.left_out) then
      previous=S.copy(previous)
      local kept,numbers={},{}
      for _,e in ipairs(previous.entities or {}) do
        if cell.left_out[Builder.spec_key(e,cell.center)] and not (cell.observed and cell.observed[e.entity_number]) then
        else kept[#kept+1]=e;numbers[e.entity_number]=true end
      end
      local wires={}
      for _,w in ipairs(previous.wires or {}) do if numbers[w[1]] and numbers[w[3]] then wires[#wires+1]=w end end
      previous.entities,previous.wires=kept,wires
    end
    if job.build_mode=='robots' and #(previous.tiles or {})>0 then
      previous=S.copy(previous);previous.tiles={}
    end
    local plan=Builder.plan({{snapshot=previous,center=cell.center}},{{snapshot=desired,center=cell.center}},staged)
    assert(plan,'Fabric could not safely resolve the desired composition of instance '..cell.id)
    job.shadow_plans=job.shadow_plans or {}
    job.shadow_plans[cell.id]=plan
    local tasks={}
    if job.build_mode=='robots' then
      tasks[#tasks+1]={kind='robot_scope',cell=cell.id,wanted=desired_robot_specs{{snapshot=desired,center=cell.center}},plan=plan,center=cell.center,staging=staged}
    end
    if next(plan.removals) or next(plan.removed_links) then
      tasks[#tasks+1]={kind='incremental_remove',cell=cell.id,plan=plan}
    end
    if next(plan.settings) or #plan.tiles>0 then
      tasks[#tasks+1]={kind='incremental_configure',cell=cell.id,plan=plan,staging=staged}
    end
    for _,part in ipairs(plan.parts) do
      tasks[#tasks+1]={kind='place',snapshot=part.snapshot,center=part.center,cell=cell.id,additive=true,ghosts=part.ghosts}
    end
    tasks[#tasks+1]={kind='clear',surface=scratch,bounds=cell.bounds}
    if tx then tx.shadow_tasks[cell.id]=tasks else insert_tasks(tasks) end
  elseif task.kind=='incremental_remove' then
    local cell=db.cells[task.cell]
    local robots=job.build_mode=='robots'
    local current,observed,sources=S.capture(db.world_surface,player.force,cell.bounds,cell.center,nil,robots)
    local request=robots and function(id,entity) RobotBuilder.request_removal(robot_work(job),id,entity,player.force,task.cell) end
    local owns=robots and function(entity) return RobotBuilder.owns_removal(robot_work(job),entity) end
    Builder.remove(cell,task.plan,current,observed,sources,request,owns)
  elseif task.kind=='incremental_configure' then
    local cell=db.cells[task.cell]
    local robots=job.build_mode=='robots'
    assert(not robots or #task.plan.tiles==0,'Fabric robot mode cannot reconcile authored tiles yet.')
    local current,observed,sources=S.capture(db.world_surface,player.force,cell.bounds,cell.center,nil,robots)
    job.configured=job.configured or {}
    job.configured[cell.id]=job.configured[cell.id] or {}
    Builder.configure(cell,task.plan,current,observed,sources,task.staging,db.world_surface,job.configured[cell.id])
  elseif task.kind=='robot_scope' then
    local work=robot_work(job)
    local cell=db.cells[task.cell]
    local function configure_late_body(entry,latest)
      if task.cell==0 and latest.part then
        return configure_outer_body(db.world_surface,player.force,entry.body,entry.id,entry.spec,latest.spec,latest.part)
      end
      local source=task.staging and task.staging[latest.spec.entity_number]
      if not cell or not source or not source.valid or source.type=='entity-ghost' then
        return false,'The latest settings for '..entry.id..' could not be applied to its already built body.'
      end
      local function exact_payload()
        local data,_,runtime_sources=S.capture(db.world_surface,player.force,cell.bounds,cell.center,nil,true)
        for _,record in ipairs(data.entities) do
          if runtime_sources[record.entity_number]==entry.body then return record end
        end
      end
      local before=exact_payload()
      if not before or D.signature(before)~=D.signature(entry.spec) then
        return false,'The exact built body for '..entry.id..' changed before its settings could be updated.'
      end
      local ok,err=pcall(Builder.copy_settings,entry.body,source)
      if not ok then return false,tostring(err) end
      local after=exact_payload()
      if not after or D.signature(after)~=D.signature(latest.spec) then
        return false,'The engine did not confirm the latest settings for '..entry.id..'.'
      end
      return true
    end
    local respawn=RobotBuilder.reconcile_scope(work,task.cell,task.wanted,configure_late_body)
    for _,change in ipairs(task.outer_settings or {}) do
      local entity=(db.world_outer_receipts or {})[change.id]
      if entity and entity.valid and entity.surface==db.world_surface and entity.force==player.force
        and Builder.world_key(entity)==change.id and not work.robot_build.builds[change.id] then
        local configured,reason,local_change=configure_outer_body(db.world_surface,player.force,
          entity,change.id,change.before,change.after,change.part)
        assert(configured or local_change,reason)
      end
    end
    for id,removed in pairs(respawn) do
      if cell and removed.unit then Builder.forget_mined_robot_unit(cell,removed.unit) end
      local pending=false
      for _,part in ipairs(task.plan and task.plan.parts or {}) do
        for _,spec in ipairs(part.snapshot.entities) do
          if Builder.plan_key(spec,part.center)==id then pending=true;break end
        end
        if pending then break end
      end
      if not pending then
        local snapshot=S.empty()
        snapshot.entities={removed.desired.spec}
        local part={snapshot=snapshot,center=removed.desired.center,cell=task.cell}
        if task.plan then
          task.plan.parts[#task.plan.parts+1]=part
          task.plan.count=task.plan.count+1
        end
        work.build_receipts[task.cell]=work.build_receipts[task.cell] or {}
        RobotBuilder.request_build(work,db.world_surface,player.force,part,work.build_receipts[task.cell])
      end
    end
  elseif task.kind=='place' and task.additive then
    if job.build_mode~='robots' and not job.synchronous and not Builder.ready_to_place(db.world_surface,player.force,task) then
      job.wait_reason='Charting Fabric build site'
      return false
    end
    job.wait_reason=nil
    job.build_receipts=job.build_receipts or {}
    local receipts=job.build_receipts[task.cell] or (job.transferred_outer and job.transferred_outer[task.cell]) or {}
    job.build_receipts[task.cell]=receipts
    if job.build_mode=='robots' then
      local work=robot_work(job)
      work.build_receipts[task.cell]=work.build_receipts[task.cell] or {}
      for id,entity in pairs(receipts) do work.build_receipts[task.cell][id]=entity end
      RobotBuilder.request_build(work,db.world_surface,player.force,task,work.build_receipts[task.cell])
    else
      job.deferred_rails=job.deferred_rails or {}
      Builder.place(db.world_surface,player.force,task,receipts,job.deferred_rails)
    end
  elseif task.kind=='world_finish_robots' then
    local work=robot_work(job)
    work.force_index=player.force.index
    work.configured=work.configured or {}
    local scopes={}
    local next_task=job.index+1
    while job.tasks[next_task] do
      local step=job.tasks[next_task]
      if step.kind~='group' and step.kind~='baseline' then break end
      table.remove(job.tasks,next_task)
      scopes[step.cell]=scopes[step.cell] or {tasks={},shadow_plans={},configured=work.configured,build_receipts=work.build_receipts,build_mode='robots'}
      local scope=scopes[step.cell]
      scope.tasks[#scope.tasks+1]=step
      scope.shadow_plans[step.cell]=job.shadow_plans and job.shadow_plans[step.cell]
      if step.kind=='baseline' then
        scope.plan=step.additions or scope.shadow_plans[step.cell]
        scope.owners=step.accepted_owners
      end
      if job.configured then work.configured[step.cell]=job.configured[step.cell] end
    end
    for id,scope in pairs(scopes) do work.scopes[id]=scope end
    if job.robot_active_scopes and job.robot_active_scopes[0] then work.scopes[0]={tasks={}} end
    if job.robot_build then
      for _,entry in pairs(job.robot_build.builds) do
        if entry.cell==0 then work.scopes[0]=work.scopes[0] or {tasks={}} end
      end
    end
    if job.robot_build then
      -- Pre-background saves did not store removal scope. Rebind exact
      -- marked objects by their physically containing Fabric cell.
      for _,entry in pairs(job.robot_build.removals) do
        if not entry.cell then
          if entry.entity.valid then
            entry.position,entry.prototype,entry.quality=entry.entity.position,entry.entity.name,entry.entity.quality.name
            for _,cell in ipairs(db.cells) do
              if S.inside(entry.entity.position,cell.bounds) then entry.cell=cell.id;break end
            end
          end
          entry.cell=entry.cell or 0
          if entry.cell==0 then work.scopes[0]=work.scopes[0] or {tasks={}} end
        end
      end
    end
    RobotBuilder.await(work,true)
  elseif task.kind=='world_finish_rails' then
    Builder.settle_rails(job.deferred_rails,job.build_receipts)
  elseif task.kind=='place' or task.kind=='settle' or task.kind=='rewire' then
    error('This saved Fabric job contains a legacy world mutation. Load its pre-build backup to recover.')
  elseif task.kind=='group' and task.accepted then
    local cell=db.cells[task.cell]
    local accepted=task.accepted
    local group={name=accepted.name,icon=accepted.icon,entities={}}
    cell.groups[accepted.id]=group
    for _,part in ipairs(accepted.parts) do
      for _,spec in ipairs(part.snapshot.entities) do
        local entity=S.find(db.world_surface,spec,part.center)
        if entity and entity.force==player.force and entity.quality.name==(spec.quality or 'normal') then
          group.entities[#group.entities+1]=entity
        end
      end
    end
  elseif task.kind=='group' then
    local cell=db.cells[task.cell];local ref
    for _,r in ipairs(cell.items) do if r.id==task.ref then ref=r end end
    if not ref then return end
    local group=cell.groups[ref.id]
    local layers=ref.neighbor and cell_layers(db.cells[ref.neighbor]) or M.layers(ref.template_id,nil,ref.slot_assignments)
    local center=ref.neighbor and db.cells[ref.neighbor].center or cell.center
    for _,layer in ipairs(layers) do
      local snapshot=ref.neighbor and layer.snapshot or S.transform(layer.snapshot,ref)
      for _,e in ipairs(snapshot.entities or {}) do
        if S.inside({x=e.position.x+center.x,y=e.position.y+center.y},cell.bounds) then
          local real=S.find(db.world_surface,e,center);if real then group.entities[#group.entities+1]=real end
        end
      end
    end
  elseif task.kind=='robot_discard' then robot_discard_now(player,task)
  elseif task.kind=='robot_rebind' then
    local cell=db.cells[task.cell]
    if cell then rebind_rebuilt(cell,job.build_receipts and job.build_receipts[cell.id]);M.scan_patches({cell}) end
  elseif task.kind=='baseline' then
    local cell=db.cells[task.cell]
    -- What a Discard by robots built again is this instance's own object again (robot_discard_now).
    if job.build_mode=='robots' and cell then rebind_rebuilt(cell,job.build_receipts and job.build_receipts[cell.id]) end
    M.update_instance_tag(player,cell)
    if job.neighbor_left and job.neighbor_left[cell.id] then
      cell.neighbor_left=job.neighbor_left[cell.id];cell.neighbor_fill_rev=1
    end
    local repair=M.capture_refill(cell)
    -- Robots lay no floor: a baseline taken in robot mode holds no tiles, and later readings of it leave tiles out
    -- in Instant build too (tiles_ignored). A full reading in Instant build holds the tiles again.
    local partial=task.additions or (task.shadow and job.shadow_plans[cell.id])
    if job.build_mode=='robots' then
      if not cell.baseline or not partial then cell.tiles_ignored=true end
    elseif not partial or not cell.baseline then cell.tiles_ignored=M.world_floor()==nil end -- with no floor the ground is no change
    if task.shadow or not cell.baseline then cell.capture_rev=M.CAPTURE_REV end
    if not cell.baseline and job.build_mode~='robots' then cell.floor_laid=M.world_floor() or 'none' end
    local current, observed, sources = S.capture(db.world_surface,player.force,cell.bounds,cell.center,nil,job.build_mode=='robots' or cell.tiles_ignored==true)
    local additions=task.additions or (task.shadow and job.shadow_plans[cell.id])
    if additions then
      cell.baseline=cell.baseline or S.empty()
      cell.observed=cell.observed or {}
      cell.exact_baseline_bounds=true
      Builder.confirm(cell,additions,current,observed,sources,job.build_receipts and job.build_receipts[cell.id] or {},
        job.configured and job.configured[cell.id],job.build_mode=='robots')
      -- An incremental render adds only what it built; what Fabric built here before and the older reading
      -- missed already stood, was never planned, and would stay a stranger to the instance.
      if repair then complete_baseline(cell,current,observed) end
    else
      cell.baseline, cell.observed = current, observed
      cell.exact_baseline_bounds=true
    end
    cell.owners={}
    for _,ref in ipairs(task.accepted_groups or cell.items) do
      for _,entity in ipairs((cell.groups[ref.id] or {}).entities or {}) do
        if entity.valid then local key=entity.name..'@'..(entity.position.x-cell.center.x)..','..(entity.position.y-cell.center.y);if not ref.neighbor or not cell.owners[key] then cell.owners[key]=ref.id end end
      end
    end
    if not additions then
      for _,ref in ipairs(cell.items) do M.apply_world_changes(cell,ref.patches or {}) end
      -- What was built by hand is put back like every other local change.
      M.apply_world_changes(cell,cell.hand or {})
    end
  end
end
local function reference_dependencies(template,references)
  local versions={}
  local function visit(id)
    assert(id~=template.id,'A template cannot reference itself, even indirectly.')
    if versions[id] then return end
    local source=assert(M.template(id),'A referenced template is unavailable.')
    versions[id]=source.version
    for _,ref in ipairs(source.committed_refs or {}) do
      if not ref.preview_only then
        visit(ref.template_id)
        for _,filler in pairs(ref.slot_assignments or {}) do visit(filler) end
      end
    end
  end
  for _,ref in ipairs(references) do
    if not ref.preview_only then
      visit(ref.template_id)
      for _,filler in pairs(ref.slot_assignments or {}) do visit(filler) end
    end
  end
  return versions
end
local rotation_only={
  ['rail-signal']=true,['rail-chain-signal']=true,['train-stop']=true,
}
local function validate_mirrored_publication(target,own)
  local function restricted(id,assignments,proposed,seen)
    if seen[id] then return false end
    seen[id]=true
    local template=assert(M.template(id),'A referenced template is unavailable.')
    local changed=proposed and template==target
    local snapshot=changed and own or template.snapshot
    for _,entity in ipairs(snapshot.entities or {}) do
      local prototype=prototypes.entity[entity.name]
      if rotation_only[prototype and prototype.type or entity.name] then
        seen[id]=nil
        return true
      end
    end
    for _,ref in ipairs(changed and template.children or template.committed_refs or {}) do
      if not ref.preview_only and restricted(ref.template_id,ref.slot_assignments,proposed,seen) then
        seen[id]=nil
        return true
      end
    end
    for _,slot in pairs(assignments or {}) do
      if restricted(slot,nil,proposed,seen) then
        seen[id]=nil
        return true
      end
    end
    seen[id]=nil
    return false
  end
  local function validate(references,new_draft)
    for _,ref in ipairs(references) do
      if ref.template_id and not ref.preview_only and (ref.flip_horizontal or ref.flip_vertical)
        and restricted(ref.template_id,ref.slot_assignments,true,{}) then
        local inherited=not new_draft and restricted(ref.template_id,ref.slot_assignments,false,{})
        assert(inherited,'A mirrored placement would contain a rail signal or train stop. Change that reference to rotation-only before publishing.')
      end
    end
  end
  validate(target.children,true)
  for _,other in ipairs(M.catalog()) do
    if other~=target then validate(other.committed_refs or {},false) end
  end
  for _,cell in ipairs(M.store().cells) do validate(cell.items,false) end
end
function M.has_version(t,version) return Versions.contains(t,version) end
function M.version_numbers(t) return Versions.list(t) end
function M.commit(player,t,own_override,library_source)
  local own=own_override or M.capture(t)
  local db=M.store()
  if db.build_mode=='robots' then
    local deployed=false
    for _,cell in ipairs(db.cells) do
      for _,ref in ipairs(cell.items) do
        if ref.template_id and M.depends(ref.template_id,t.id) then deployed=true end
        for _,filler in pairs(ref.slot_assignments or {}) do
          if M.depends(filler,t.id) then deployed=true end
        end
      end
    end
    if deployed then RobotBuilder.validate_snapshot(own) end
  end
  local previous=Versions.initialize(t,reference_dependencies(t,t.committed_refs))
  local dependencies=reference_dependencies(t,t.children)
  validate_mirrored_publication(t,own)
  local baseline=not own_override and t.area and t.area.baseline or M.signature(t.snapshot)
  local unchanged=M.signature(own)==baseline and ref_signature(t.children)==ref_signature(t.committed_refs)
      and stable(previous.slot_definitions)==stable(t.slot_definitions or {})
      and previous.slot_eligible==(t.slot_eligible or false) and stable(previous.slot_anchor)==stable(t.slot_anchor)
      and not Links.pending(t)
  -- The floor is the grid's, not this template's: storing it is no new version, and the World follows by itself.
  if Floor.commit(t,M.floor_grid(t)) then M.store().floor_report=nil end
  local drafts={}
  if not unchanged then
    for _,other in ipairs(M.catalog()) do if other~=t and other.area and M.depends(other.id,t.id,nil,true) then drafts[other.id]=M.capture(other) end end
  end
  local published_version=unchanged and t.version or t.version+1
  if library_source then
    BlueprintRecords.accept(t,own,library_source.record,library_source.binding,t.children,published_version,M.signature)
  else
    BlueprintRecords.write(t,own,t.children,published_version,M.signature)
  end
  if unchanged then
    t.draft_dirty=false;t.edit_version=t.version
    return t.version
  end
  M.store().preview_cache={}
  Versions.publish(t,own,t.children,dependencies)
  -- What stands in the editor is now what is stored. Its re-render is queued behind the World's work, and the
  -- count of pending changes must not wait for it: read against the old baseline (or from the list cached before
  -- the Stitch) it said "1 pending changes" while the World's work stood stopped (fuzz, seed 33).
  t.review_cache=nil
  if not own_override and t.area and t.area.built then
    t.area.baseline=M.signature(own)
    t.area.review_baseline,t.area.review_observed=S.copy(own),nil
  end
  Links.commit(player,t,own)
  local followed=Slots.reanchor(t)
  if #followed>0 then
    M.store().slot_revision=(M.store().slot_revision or 0)+1
    player.print(Slots.reanchor_text(t,followed))
  end
  M.render_editor(player,t)
  for _,other in ipairs(M.catalog()) do
    if drafts[other.id] then M.render_editor(player,other,drafts[other.id])
    elseif other.area and other.origin_id==t.id then clear_origin(other.area);M.underlay(player,other) end
  end
  M.rebuild_world(player)
  return t.version
end
function M.prepare_blueprint_binding(title)
  return BlueprintRecords.prepare(title)
end
M.blueprint_label_problem=BlueprintRecords.label_problem
M.blueprint_refresh_problem=BlueprintRecords.refresh_problem
function M.bind_blueprint(player,t,title,expected_export)
  assert(not M.check_dirty(t),'Commit or discard the local draft before binding a Game blueprint.')
  local own,record,binding=BlueprintRecords.bind(t,title,expected_export,M.signature)
  return M.commit(player,t,own,{record=record,binding=binding})
end
function M.refresh_blueprint(player,t)
  assert(not M.check_dirty(t),'Commit or discard the local draft before refreshing the Game blueprint.')
  local own,record,binding=BlueprintRecords.refresh(t)
  return M.commit(player,t,own,{record=record,binding=binding})
end
function M.checkout(player,t,version)
  if version==t.version then return M.discard(player,t) end
  local saved=assert(Versions.get(t,version),'Unknown template version')
  reference_dependencies(t,saved.references)
  M.ensure_area(player,t)
  t.children=saved.references;t.edit_version=version;t.draft_dirty=true
  M.render_editor(player,t,saved.snapshot)
end
function M.discard(player,t)
  Links.discard(t)
  Floor.discard(t)
  t.children=S.copy(t.committed_refs);t.edit_version=t.version;t.draft_dirty=false;M.render_editor(player,t)
end
function M.usage_counts()
  local db=M.store()
  if not db.usage_counts then
    db.usage_counts={}
    local defaults={['Universal request']=5,['Bay spine']=4,['Trash sender']=3,['Bayspine Requester']=2,['Bayspine Provider']=1}
    for _,t in ipairs(M.catalog()) do if defaults[t.name] then db.usage_counts[t.id]=defaults[t.name] end end
  end
  return db.usage_counts
end
function M.record_usage(id)
  local counts=M.usage_counts();counts[id]=(counts[id] or 0)+1
end
function M.validate_build_template(template_id,assignments)
  if M.store().build_mode~='robots' then return end
  for _,layer in ipairs(M.layers(template_id,nil,assignments)) do RobotBuilder.validate_snapshot(layer.snapshot) end
end

function M.add_reference(player,state,template_id,position,transform)
  local db=M.store();local source=assert(M.template(template_id))
  local target=state.workspace=='collection' and state.parent_template or state.camera_area
  assert(target,'Move the camera into an instance or template first.')
  if state.workspace=='collection' then
    assert(not M.depends(template_id,target.id),'This reference would create a template cycle.')
  else
    M.validate_build_template(template_id)
  end
  local center=state.workspace=='collection' and target.area.center or target.center
  local ref=prepare_ref{id=db.next_ref,template_id=template_id,x=position.x-center.x,y=position.y-center.y,
    preview_only=state.workspace=='collection' and state.placement and state.placement.preview_only or false,
    direction=transform and transform.direction or 0,flip_horizontal=transform and transform.flip_horizontal or false,flip_vertical=transform and transform.flip_vertical or false}
  local index;local preceding=0;for _,item in ipairs(state.placement and state.placement.order or {}) do if item.placement_draft then index=preceding+1;break end;preceding=preceding+(item.neighbor_group and #(item.members or {}) or 1) end
  if state.workspace~='collection' and db.build_mode=='robots' then
    local job=assert(storage.fabric_job,'Add instance templates through the Fabric command queue.')
    assert(not world_transaction(job),'A world edit is already active.')
    job.world_transaction={cell=target.id,insert=ref,index=index,group_cells={},scratch={},shadow_tasks={}}
    M.rebuild_world(player)
    return ref
  end
  db.next_ref=db.next_ref+1;M.record_usage(template_id)
  if state.workspace=='collection' then
    -- Placed freely, the game pasted the template before Fabric saw it and may have replaced own objects (a
    -- shift-build replaces what is in the way). The own objects are those captured before that paste; captured now,
    -- the replaced ones were lost from the template. (Max's Bay spine lost 2 substations, 3 signals and a rail.)
    local own=state.placement and state.placement.before or M.capture(target);table.insert(target.children,math.min(index or (#target.children+1),#target.children+1),ref);target.draft_dirty=true
    M.render_editor(player,target,own)
  else table.insert(target.items,math.min(index or (#target.items+1),#target.items+1),ref);M.rebuild_world(player) end
  return ref
end
-- How one reference is drawn in the editor: 'built', 'ghost' or 'hidden'. Display only: the template and its
-- references stay as they are, nothing here is a change to stitch. A reference added as "not part of this template" is drawn as
-- ghosts and a contained one is built, unless the player switched it for now (area.ref_as); hiding wins over both.
function M.reference_display(t,ref)
  local area=t.area;if not area then return ref.preview_only and 'ghost' or 'built' end
  if (area.hidden_refs or {})[ref.id] then return 'hidden' end
  return (area.ref_as or {})[ref.id] or (ref.preview_only and 'ghost' or 'built')
end
function M.reference_hidden(t,id) return t.area and (t.area.hidden_refs or {})[id] or false end
-- The base grid under t is its origin template as stored, with everything that is part of it (M.flatten): a
-- template made part of the grid stands under every template that sits on it, whatever t's own reference to it
-- shows. Returns the grid template when `target` is in it and the grid is shown, else nil.
function M.in_base_grid(t,target)
  local origin=t.origin_id and t.show_underlay~=false and M.template(t.origin_id);if not origin then return nil end
  local seen={}
  local function has(id)
    if id==target then return true end
    if seen[id] then return false end;seen[id]=true
    local x=M.template(id);if not x then return false end
    for _,ref in ipairs(x.committed_refs or {}) do if not ref.preview_only then
      if has(ref.template_id) then return true end
      for _,filler in pairs(ref.slot_assignments or {}) do if has(filler) then return true end end
    end end
    return false
  end
  return has(origin.id) and origin or nil
end
-- The names of the templates that are part of t's base grid, for the button that shows and hides it.
function M.base_grid_parts(t)
  local origin=t.origin_id and M.template(t.origin_id);if not origin then return nil end
  local names,seen={},{}
  for _,ref in ipairs(origin.committed_refs or {}) do
    local x=not ref.preview_only and M.template(ref.template_id)
    if x and not seen[x.id] then seen[x.id]=true;names[#names+1]=x.name end
  end
  return origin,names
end
local function redraw_reference(player,t,ref,before)
  -- Building or unbuilding a reference re-renders the template; between two ghost states the underlay is enough.
  if before=='built' or M.reference_display(t,ref)=='built' then M.render_editor(player,t,M.capture(t)) else M.underlay(player,t) end
end
local function child(t,id) for _,ref in ipairs(t.children) do if ref.id==id then return ref end end end
function M.toggle_reference(player,t,id)
  local area=t.area;local ref=area and child(t,id);if not ref then return end
  local before=M.reference_display(t,ref)
  area.hidden_refs=area.hidden_refs or {};area.hidden_refs[id]=not area.hidden_refs[id] or nil
  redraw_reference(player,t,ref,before)
end
-- Switch one reference between really built and ghosts, for as long as the player wants to look at it that way.
function M.toggle_reference_built(player,t,id)
  local area=t.area;local ref=area and child(t,id);if not ref then return end
  local before=M.reference_display(t,ref)
  area.hidden_refs=area.hidden_refs or {};area.hidden_refs[id]=nil -- asking for built or ghosts also shows it
  area.ref_as=area.ref_as or {}
  local natural=ref.preview_only and 'ghost' or 'built'
  local now=before=='hidden' and 'ghost' or area.ref_as[id] or natural -- hidden: the button is not pressed, a click builds
  local want=now=='built' and 'ghost' or 'built'
  area.ref_as[id]=want~=natural and want or nil
  redraw_reference(player,t,ref,before)
end
-- Part of the template or context only. This is an edit to the template, stitched like any other; how the
-- reference is shown here stays as it was, so nothing is re-rendered and no own object is touched.
-- *"wäre noch meine eigene Option, wenn ich das gereferenced reinbaken will"* (Max, 2026-12-02)
function M.toggle_reference_member(player,t,id)
  local area=t.area;local ref=area and child(t,id);if not ref then return end
  local before=M.reference_display(t,ref)
  -- A context reference that contains this template cannot become part of it: that is a cycle.
  if ref.preview_only and M.depends(ref.template_id,t.id) then return end
  ref.preview_only=not ref.preview_only
  if before~='hidden' then
    area.ref_as=area.ref_as or {}
    area.ref_as[id]=before~=(ref.preview_only and 'ghost' or 'built') and before or nil
  end
  t.review_cache=nil
end
function M.remove_reference(player,state,id)
  local target=state.workspace=='collection' and state.parent_template or state.camera_area
  if not target then return end
  local list=state.workspace=='collection' and target.children or target.items
  for index,ref in ipairs(list) do
    if ref.id==id and not ref.neighbor and not ref.origin then
      if state.workspace=='collection' then
        local own=M.capture(target)
        table.remove(list,index)
        target.draft_dirty=true
        M.render_editor(player,target,own)
      else
        local job=assert(storage.fabric_job,'Remove instance templates through the Fabric command queue.')
        assert(not world_transaction(job),'A world edit is already active.')
        job.world_transaction={cell=target.id,ref=id,remove=true,group_cells={},scratch={},shadow_tasks={}}
        M.rebuild_world(player)
      end
      return
    end
  end
end
function M.reorder(player,state,id,index)
  local target=state.workspace=='collection' and state.parent_template or state.camera_area
  if not target then return end
  local list=state.workspace=='collection' and target.children or target.items
  local found
  for i,ref in ipairs(list) do if ref.id==id then found=i;break end end
  if not found or found==index then return end
  local own=state.workspace=='collection' and M.capture(target)
  for i,ref in ipairs(list) do if ref.id==id then table.remove(list,i);table.insert(list,math.max(1,math.min(#list+1,index)),ref);break end end
  if own then target.draft_dirty=true;M.render_editor(player,target,own) else M.rebuild_world(player) end
end
function M.apply_order(player,state,order)
  local target=state.workspace=='collection' and state.parent_template or state.camera_area
  if not target then return end
  local list=state.workspace=='collection' and target.children or target.items
  local own=state.workspace=='collection' and M.capture(target)
  local by_id={};for _,ref in ipairs(list) do by_id[ref.id]=ref end
  local sorted={};for _,ref in ipairs(order) do
    if ref.neighbor_group then
      for _,actual in ipairs(list) do if actual.neighbor and by_id[actual.id] then sorted[#sorted+1]=actual;by_id[actual.id]=nil end end
    elseif by_id[ref.id] then sorted[#sorted+1]=by_id[ref.id];by_id[ref.id]=nil end
  end
  for _,ref in ipairs(list) do if by_id[ref.id] then sorted[#sorted+1]=ref end end
  if own then target.children=sorted;target.draft_dirty=true;M.render_editor(player,target,own)
  else target.items=sorted;M.rebuild_world(player) end
end
function M.create(player,options)
  local db=M.store();local origin=options.origin_id and M.template(options.origin_id)
  assert(not origin or origin.is_origin,'Choose an Origin Template.')
  local w=origin and origin.width or options.width or 160
  local h=origin and origin.height or options.height or 160
  local padding=options.padding or 32
  assert(w>=16 and w<=512 and h>=16 and h<=512 and w%2==0 and h%2==0,'Dimensions must be even numbers between 16 and 512.')
  assert(padding>=0 and padding<=256 and padding%2==0,'Padding must be an even number between 0 and 256.')
  local id=db.next_template_id or 1
  for existing in pairs(db.templates) do id=math.max(id,existing+1) end
  db.next_template_id=id+1
  local t={id=id,name=options.name,icon=options.icon or 'item/blueprint',category=options.category or 'Other',
    is_template=true,is_origin=options.is_origin or false,origin_id=options.origin_id,width=w,height=h,padding=padding,
    snapshot=S.empty(),children={},committed_refs={},version=1,edit_version=1,show_underlay=true}
  db.templates[id]=t;db.order[#db.order+1]=id
  Slots.configure(t,options.slot_count or 0,options.slot_eligible)
  M.ensure_area(player,t);return t
end
function M.assign_slot(player,state,ref_id,index,id)
  local target=state.parent_template or state.camera_area
  for _,ref in ipairs(state.parent_template and target.children or target.items) do if ref.id==ref_id then
    local assignments=S.copy(ref.slot_assignments or {});assignments[index]=id~=0 and id or nil
    return M.assign_slots(player,state,ref_id,assignments)
  end end
end
function M.assign_slots(player,state,ref_id,assignments)
  local target=state.parent_template or state.camera_area;assert(target,'Choose an instance or template.')
  local list=state.parent_template and target.children or target.items
  local ref;for _,entry in ipairs(list) do if entry.id==ref_id then ref=entry end end
  assert(ref and ref.template_id,'Missing host reference')
  if helpers.table_to_json(ref.slot_assignments or {})==helpers.table_to_json(assignments) then return end
  local host=M.template(ref.template_id)
  for index,id in pairs(assignments) do
    local filler=M.template(id);local why=Slots.incompatible_reason(host,Slots.entry(host,index),filler)
    assert(not why,Slots.name(host,index)..' cannot take '..(filler and filler.name or 'this template')..': '..(why or '')..'.')
    if state.parent_template then assert(not M.depends(id,target.id),'This assignment would create a cycle.') end
  end
  if not state.parent_template then
    local job=assert(storage.fabric_job,'Apply instance slots through the Fabric command queue.')
    assert(not world_transaction(job),'A world edit is already active.')
    job.world_transaction={
      cell=target.id,ref=ref.id,before=S.copy(ref.slot_assignments or {}),assignments=S.copy(assignments),
      group_cells={},scratch={},shadow_tasks={},
    }
    return M.rebuild_world(player)
  end
  local own=M.capture(target)
  for index,id in pairs(assignments) do
    if not ref.slot_assignments or ref.slot_assignments[index]~=id then M.record_usage(id) end
  end
  ref.slot_assignments=S.copy(assignments)
  M.store().preview_cache={}
  target.draft_dirty=true
  M.render_editor(player,target,own)
end
function M.update_instance_tag(player,cell)
  cell.icon=cell.icon or 'item/blueprint'
  local kind,name=cell.icon:match('^([^/]+)/(.+)$')
  local icon={type=kind=='virtual-signal' and 'virtual' or kind,name=name}
  if cell.chart_tag and cell.chart_tag.valid then cell.chart_tag.icon=icon;cell.chart_tag.text=cell.name
  else player.force.chart(M.store().world_surface,cell.bounds);cell.chart_tag=player.force.add_chart_tag(M.store().world_surface,{position=cell.center,text=cell.name,icon=icon}) end
end
-- What stands on the square of a new instance, for Instant build. Nature and enemies are removed for it: a tree,
-- rock, cliff, nest, worm or biter holds nothing of the player's. What the player (or a friendly force) built is
-- never removed. Ore stays under the floor; items on the ground, robots in flight and parts of neighbouring
-- instances that reach in are neither removed nor in the way.
local fresh_ignored={resource=true,['item-entity']=true,['highlight-box']=true,character=true,['character-corpse']=true,
  ['construction-robot']=true,['logistic-robot']=true,corpse=true,['rail-remnants']=true,fire=true,explosion=true,
  smoke=true,['smoke-with-trigger']=true,['particle-source']=true,projectile=true,beam=true,stream=true,sticker=true,
  ['speech-bubble']=true,['artillery-flare']=true,lightning=true,['tile-ghost']=true} -- a floor ordered there blocks no object
local fresh_nature={tree=true,['simple-entity']=true,cliff=true,fish=true}
function M.fresh_obstacle(db,entity,bounds,force,transfers)
  if not entity.valid or fresh_ignored[entity.type] or not S.inside(entity.position,bounds) then return nil end
  if entity.type=='entity-ghost' and entity.force.name=='Fabric Preview' and entity.tags and entity.tags.fabric_preview then return nil end
  if Builder.transferred(entity,transfers) or Builder.transferred(entity,db.world_outer_receipts) then return nil end
  -- Other neutral objects (a crash site's wreck) may hold something: they are named, not removed.
  if force.is_enemy(entity.force) or (entity.force.name=='neutral' and fresh_nature[entity.type]) then return 'remove' end
  return 'block'
end
function M.create_instance(player,position)
  local db=M.store();local w,h=db.world_width,db.world_height
  local center={x=math.floor((position.x+w/2)/w)*w,y=math.floor((position.y+h/2)/h)*h}
  for _,cell in ipairs(db.cells) do if cell.center.x==center.x and cell.center.y==center.y then return cell end end
  M.validate_build_template(db.world_origin)
  local id=#db.cells+1;local bounds=box(center,w,h)
  if db.build_mode~='robots' then
    -- Refused before anything starts: a stop in the middle of the work would leave a half-made instance and no way on.
    local sf=db.world_surface
    sf.request_to_generate_chunks(center,math.ceil(math.max(w,h)/64)+1);sf.force_generate_chunk_requests()
    local first,count=nil,0
    for _,entity in ipairs(sf.find_entities_filtered{area=bounds}) do
      if M.fresh_obstacle(db,entity,bounds,player.force)=='block' then count=count+1;first=first or entity end
    end
    if first then
      local ghost=first.type=='entity-ghost'
      player.print({'','[Fabric] Create instance refused: ',ghost and {'',first.ghost_localised_name,' (ghost)'} or first.localised_name,
        ' at [gps='..first.position.x..','..first.position.y..','..sf.name..'] stands on the square',
        count>1 and (', and '..(count-1)..' more objects') or '',
        '. Fabric removes trees, rocks, cliffs and enemies for a new instance, nothing else. Remove '
        ..(count>1 and 'them' or 'it')..' and click again. Nothing was changed.'})
      return nil
    end
  end
  -- A new instance takes the lowest number no instance has: deleting Instance 2 frees its name.
  local taken={};for _,other in ipairs(db.cells) do taken[other.name]=true end
  local number=1;while taken['Instance '..number] do number=number+1 end
  local cell={id=id,name='Instance '..number,center=center,bounds=bounds,left_top=bounds.left_top,right_bottom=bounds.right_bottom,items={},groups={}}
  cell.items[1]=prepare_ref{id=db.next_ref,template_id=db.world_origin,origin=true,x=0,y=0};db.next_ref=db.next_ref+1
  db.cells[id]=cell
  Links.created(player,cell)
  cell.border=rendering.draw_rectangle{surface=db.world_surface,left_top=bounds.left_top,right_bottom=bounds.right_bottom,color={.2,.9,1},width=2}
  M.rebuild_world(player);return cell
end
-- Deletes an instance and everything on its square, as if it had never been created (instance_delete.lua).
function M.delete_instance(player,id,keep_hand)
  local db=M.store();local cell=assert(db.cells[id],'Fabric cannot find that instance any more.')
  queue{kind='delete_instance',center={x=cell.center.x,y=cell.center.y},keep_hand=keep_hand or false}
  M.rebuild_world(player)
end
-- Templates stitched before anchors followed their objects: repaired once, each said to the player.
function M.repair_anchors(player)
  local db=M.store()
  if db.anchors_follow==1 then return end
  db.anchors_follow=1
  for _,t in ipairs(M.catalog()) do
    if t.snapshot then
      local followed=Slots.reanchor(t)
      if #followed>0 then
        player.print(Slots.reanchor_text(t,followed))
        M.refresh_metadata(player,t)
      end
    end
  end
end
function M.refresh_metadata(player,t)
  M.store().preview_cache={};M.store().slot_revision=(M.store().slot_revision or 0)+1
  for _,other in ipairs(M.catalog()) do
    if other.area and M.depends(other.id,t.id,nil,true) then local own=M.capture(other);M.render_editor(player,other,own) end
  end
  M.rebuild_world(player)
end
function M.configure_world(player,id)
  local db=M.store();local origin=assert(M.template(id));assert(origin.is_origin,'Select an Origin Template.')
  if db.world_width then assert(origin.width==db.world_width and origin.height==db.world_height,'World dimensions are fixed. Choose an origin with the same dimensions.') end
  db.world_origin=id;db.world_width=origin.width;db.world_height=origin.height
  if #db.cells==0 and db.build_mode=='robots' then return end
  if #db.cells==0 then
    local names={'Amber Voyager','Starlit Weaver','Copper Horizon','Silent Pioneer'}
    for i=1,4 do
      local center={x=((i-1)%2)*origin.width,y=math.floor((i-1)/2)*origin.height}
      local c={id=i,name=names[i],center=center,items={},groups={},bounds=box(center,origin.width,origin.height)}
      c.left_top=c.bounds.left_top;c.right_bottom=c.bounds.right_bottom
      db.cells[i]=c;generate(db.world_surface,c.bounds)
      c.border=rendering.draw_rectangle{surface=db.world_surface,left_top=c.left_top,right_bottom=c.right_bottom,color={0.5,0.5,0.5},width=2}
    end
    local defaults={{3,4,5,8},{3,7,8},{10},{12,13}}
    for i,ids in ipairs(defaults) do for _,template_id in ipairs(ids) do
      db.cells[i].items[#db.cells[i].items+1]=prepare_ref{id=db.next_ref,template_id=template_id,x=0,y=0};db.next_ref=db.next_ref+1
    end end
  end
  for _,cell in ipairs(db.cells) do
    local origin_ref
    for _,ref in ipairs(cell.items) do if ref.origin then origin_ref=ref end end
    if origin_ref then origin_ref.template_id=id or origin.id;prepare_ref(origin_ref)
    else table.insert(cell.items,1,prepare_ref{id=db.next_ref,template_id=origin.id,origin=true,x=0,y=0});db.next_ref=db.next_ref+1 end
  end
  M.rebuild_world(player)
end
function M.upgrade_layout(player)
  local db=M.store();local drafts={};local selected
  local current={}
  for _,cell in ipairs(db.cells) do current[cell.id]=S.capture(db.world_surface,player.force,cell.bounds,cell.center) end
  for _,t in ipairs(M.catalog()) do
    local b=S.bounds(t.snapshot)
    if t.source_version then t.padding=math.max(16,math.ceil(math.max(0,-t.width/2-b.left_top.x,-t.height/2-b.left_top.y,b.right_bottom.x-t.width/2,b.right_bottom.y-t.height/2)/2)*2) end
    if t.area then
      local own=M.capture(t);drafts[t.id]={own=own,dirty=t.draft_dirty}
      if player.surface==db.collection_surface and S.inside(player.position,t.area.edit_bounds) then selected=t end
      G.clear(t.area.underlay)
      if t.area.border.valid then t.area.border.destroy() end
      if t.area.padding_border.valid then t.area.padding_border.destroy() end
      S.clear(db.collection_surface,t.area.edit_bounds);floor(db.collection_surface,t.area.edit_bounds,'out-of-map');t.area=nil
    end
  end
  for _,t in ipairs(M.catalog()) do
    M.ensure_area(player,t)
    local draft=drafts[t.id];if draft then M.render_editor(player,t,draft.own);t.draft_dirty=draft.dirty end
  end
  if selected then player.teleport(selected.area.center,db.collection_surface) end
  for _,cell in ipairs(db.cells) do
    local found=false;for _,ref in ipairs(cell.items) do if ref.origin then found=true end end
    if not found then table.insert(cell.items,1,prepare_ref{id=db.next_ref,template_id=db.world_origin,origin=true,x=0,y=0});db.next_ref=db.next_ref+1 end
  end
  db.layout_revision=2
  for _,cell in ipairs(db.cells) do cell.baseline=nil end
  M.rebuild_world(player)
  for _,cell in ipairs(db.cells) do M.apply_world_changes(cell,D.compare(cell.baseline,current[cell.id])) end
  M.scan_patches()
end
function M.ensure(player)
  if storage.fabric_snapshot and storage.fabric_snapshot.ready then
    local db=storage.fabric_snapshot
    if not db.build_mode and not script.active_mods['fabric-ui-test-driver'] then db.build_mode='robots' end
    if db.build_mode~='robots' then
      if db.placement_revision~=4 then M.rebuild_world(player);db.placement_revision=4 end
      if db.layout_revision~=2 then M.upgrade_layout(player) end
    end
    Slots.seed();return db
  end
  for _,name in ipairs({'cybersyn2-combinator','ghost-scanner-ia','elevated-straight-rail','turbo-transport-belt'}) do
    assert(prototypes.entity[name],'Restart using play.sh to load the real library dependencies: '..name)
  end
  local mode=script.active_mods['fabric-ui-test-driver'] and 'instant' or 'robots'
  local db={schema=1,build_mode=mode,templates={},order={},cells={},next_ref=1,categories={'Base Grid','Requester','Provider','Trash','Gleba','Other'}}
  storage.fabric_snapshot=db
  db.collection_surface=surface('Fabric Templates');db.collection_surface.always_day=true
  db.world_surface=surface('Fabric World');db.world_surface.always_day=true
  for _,seed in ipairs(seeds) do
    local snapshot=S.transform(S.decode(seed.bp),{x=-80,y=-80})
    local b=S.bounds(snapshot)
    local padding=math.ceil(math.max(16,-80-b.left_top.x,-80-b.left_top.y,b.right_bottom.x-80,b.right_bottom.y-80)/2)*2
    local t={id=seed.id,name=seed.name,source_label=seed.source_label,source_version=seed.source_version,
      icon=seed.icon,category=seed.category,is_template=true,is_origin=seed.id==1,origin_id=seed.id~=1 and 1 or nil,
      width=160,height=160,padding=math.max(16,padding),snapshot=snapshot,children={},committed_refs={},
      version=seed.source_version,edit_version=seed.source_version,slots=S.copy(seed.slots),description=seed.description,show_underlay=true}
    db.templates[t.id]=t;db.order[#db.order+1]=t.id
  end
  -- The old mod's uses: declarations were live nested references, not copied content.
  for _,t in ipairs(M.catalog()) do
    local uses=t.description:match('uses:%s*([^\n]+)')
    if uses then
      for name,x,y in uses:gmatch('([^;]+)%s*=%s*([%-%.%d]+),%s*([%-%.%d]+)') do
        name=name:match('^%s*(.-)%s*$')
        for _,source in ipairs(M.catalog()) do if source.source_label==name then
          t.children[#t.children+1]=prepare_ref{id=db.next_ref,template_id=source.id,x=tonumber(x),y=tonumber(y)};db.next_ref=db.next_ref+1;break
        end end
      end
      t.committed_refs=S.copy(t.children)
    end
  end
  Slots.seed()
  M.configure_world(player,1)
  db.placement_revision=4;db.ready=true;db.layout_revision=2;db.neighbor_ui_revision=1
  for _,t in ipairs(M.catalog()) do M.ensure_area(player,t) end
  return db
end
function M.on_chunk(surface,bounds)
  local db=M.store();if not db then return end
  if surface==db.world_surface then
    if db.attached or db.build_mode=='robots' then return end
    floor(surface,bounds,'grass-1')
    local tile=M.world_floor()
    for _,cell in ipairs(db.cells) do if tile and S.intersects(cell.bounds,bounds) then
      local a=cell.bounds
      floor(surface,{left_top={x=math.max(a.left_top.x,bounds.left_top.x),y=math.max(a.left_top.y,bounds.left_top.y)},right_bottom={x=math.min(a.right_bottom.x,bounds.right_bottom.x),y=math.min(a.right_bottom.y,bounds.right_bottom.y)}},tile)
    end end
    return
  end
  if surface~=db.collection_surface then return end
  floor(surface,bounds,'out-of-map')
  for _,t in ipairs(M.catalog()) do
    if t.area and S.intersects(t.area.edit_bounds,bounds) then
      local a=t.area.edit_bounds
      floor(surface,{left_top={x=math.max(a.left_top.x,bounds.left_top.x),y=math.max(a.left_top.y,bounds.left_top.y)},
        right_bottom={x=math.min(a.right_bottom.x,bounds.right_bottom.x),y=math.min(a.right_bottom.y,bounds.right_bottom.y)}},'refined-concrete')
    end
  end
end
M.box=box
function M.robot_progress(limit,cell,offset)
  local work=RobotBuilder.work()
  local progress=work and work.robot_progress or {construction_pending=0,deconstruction_pending=0,
    construction_completed=0,deconstruction_completed=0,obstructed=0}
  local result=S.copy(progress)
  result.error=work and work.robot_conflict
  result.wait_reason=work and work.wait_reason
  if work and not result.error then
    for _,scope in pairs(work.scopes) do
      if scope.error then result.error=scope.error;break end
    end
  end
  local detail=RobotBuilder.status(work,limit,cell,offset)
  result.by_state,result.requests,result.recent=detail.by_state,detail.requests,detail.recent
  result.request_total,result.offset=detail.request_total,detail.offset
  return result
end

local function instant_when_ready(work)
  local db=M.store()
  if not db.instant_requested or storage.fabric_job then return end
  local player=game.get_player(db.instant_requested)
  if not work or not next(work.scopes) then
    M.set_build_mode('instant')
    if player then player.print('[Fabric] The open robot plans are finished. Instant build is on.') end
    return
  end
  db.instant_waited=(db.instant_waited or 0)+1
  if db.instant_waited>=20 then -- five seconds of checks without the plans closing
    db.instant_requested=nil;db.instant_waited=nil
    if player then player.print('[Fabric] Instant build stays off: '..(work.robot_conflict and tostring(work.robot_conflict):gsub('[%w_%-/]+%.lua:%d+: ','') or (work.instant_blocked and ('the plan step '..work.instant_blocked:gsub(':.*','')..' could not be built at once, something else stands there. Remove it by hand and tick Instant build again.') or 'the open robot plans did not close. Tick Instant build again in a moment.'))) end
  end
end
local function robot_tick()
  RobotBuilder.tick()
  if game.tick%60==7 then Links.tick() end
  local work=RobotBuilder.work()
  if game.tick%15==0 then instant_when_ready(work) end
  if not work or game.tick%15~=0 then return end
  local requests=work.robot_build
  local db=M.store()
  local force_index=work.force_index or (requests and requests.force) or db.force_index or game.forces.player.index
  local force=force_index and game.forces[force_index]
  if not force then return end
  local context={force=force}
  local ok,err=pcall(RobotBuilder.await,work,true)
  if not ok then work.robot_conflict=tostring(err);return end
  local foreground=storage.fabric_job
  local active=foreground and foreground.robot_active_scopes or {}
  for id,scope in pairs(work.scopes) do
    if not active[id] and not scope.error and RobotBuilder.snapshot_ready(work,id) then
      local finalized,message=xpcall(function()
        if id==0 then
          -- What was left out outside every instance is taken out of what Fabric remembers as built there.
          if work.skipped and work.skipped[0] then M.settle_left_out(work) end
          db.world_outer_receipts=db.world_outer_receipts or {}
          for _,entry in pairs(requests and requests.removals or {}) do
            if entry.cell==0 then db.world_outer_receipts[entry.id]=nil end
          end
          for key,body in pairs(work.build_receipts[0] or {}) do db.world_outer_receipts[key]=body end
        else
          for _,task in ipairs(scope.tasks) do M.run_task(context,task,scope) end
        end
      end,debug.traceback)
      if finalized then
        RobotBuilder.retire_scope(work,id)
        work.scopes[id]=nil
        work.build_receipts[id]=nil
        -- The instance's change list is read again once its robot work is done (a Stitch or Discard with robots
        -- leaves it open until then); only an instance whose list is on screen is read.
        if id~=0 then for _,s in pairs(storage.players or {}) do
          s.world_dirty_cells=s.world_dirty_cells or {}
          local d=s.world_dirty_cells[id];if d then d.last=game.tick else s.world_dirty_cells[id]={first=game.tick,last=game.tick} end
        end end
        if work.skipped then work.skipped[id]=nil;if not next(work.skipped) then work.skipped=nil end end
      else
        scope.error=tostring(message)
        work.robot_conflict=scope.error
        log('[Fabric robot confirmation] '..scope.error)
      end
    end
  end
end

function M.register_robot_events(events) RobotBuilder.register(events,robot_tick) end
function M.has_robot_work()
  local work=RobotBuilder.work()
  return work~=nil and next(work.scopes)~=nil
end
function M.set_build_mode(mode)
  local db=M.store()
  db.build_mode=mode;db.instant_requested=nil;db.instant_waited=nil
  for _,peer in pairs(game.players) do
    local settings=peer.gui.screen.fabric_settings
    if settings then -- an open settings window offers "Apply and rebuild World" by build mode
      for _,child in ipairs(settings.children) do
        if child.type=='button' and child.tags.action=='settings_apply' then
          child.enabled=mode~='robots'
          child.tooltip=mode=='robots' and 'Rebuilding the World replaces cell contents at once, so it needs Instant build. Robot mode reconciles through the Fabric queue.' or ''
        end
      end
    end
    local sidebar=peer.gui.screen.fabric_ui_controls
    if sidebar and sidebar.fabric_instant_build then sidebar.fabric_instant_build.state=mode=='instant' end
  end
end
-- Instant build was asked for while robot plans were open: fulfil them at once; robot_tick switches the mode as
-- soon as the plans have been finalized.
function M.finish_robot_work_instantly(player)
  local work=RobotBuilder.work()
  local done,left=RobotBuilder.complete_instantly(work)
  local db=M.store();db.instant_requested=player.index;db.instant_waited=nil
  -- What could not be built is said where it is, with a map link and a red frame, as a finished Stitch says it.
  RobotBuilder.say_left_out(work,{player},function(n)
    return n..(n==1 and ' part of the open robot plans has' or ' parts of the open robot plans have')
      ..' no room and '..(n==1 and 'was' or 'were')..' left out.'
  end)
  for _,kept in ipairs(work and work.left_there or {}) do
    player.print('[Fabric] Left where it is, not removed: '..kept.id..(kept.cause and (' ('..tostring(kept.cause):gsub('[%w_%-/]+%.lua:%d+: ','')..')') or '')..'.')
  end
  if work then work.left_there=nil end
  return done,left
end
function M.retry_background_construction(cell)
  local work=RobotBuilder.work()
  return work and RobotBuilder.retry(work,cell) or 0
end
function M.retry_robot_requests(job)
  local work=RobotBuilder.work()
  if work then
    RobotBuilder.retry(work)
    for _,scope in pairs(work.scopes) do scope.error=nil end
  end
  if job then RobotBuilder.retry(job) end
end
Slots.bind(M)
Links.bind(M)
M.links=Links
M.floor=Floor
-- The World follows the grid's floor, one block per call (floor.lua); a square whose tiles Fabric reads is left be.
function M.follow_floor()
  local db=M.store();if not (db and db.ready and db.world_origin and db.world_surface) then return nil end
  return Floor.follow(db,function(cell) return not tiles_ignored(db,cell) end)
end
return M
