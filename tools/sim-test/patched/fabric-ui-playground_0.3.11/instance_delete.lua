-- Deleting an instance: everything on its square goes, and the instance with it, as if it had never been created.
-- The square is free land afterwards, and an instance can be created there again. What a neighbour's template
-- reaches into the square stays: it is the neighbour's, and it now lies outside every square. The neighbours are
-- composed again without the deleted instance, so what it reached into their squares goes too.
-- *"Ich habe jetzt eine Instance gebaut und ich würde die gerne restlos löschen, so als hätte ich sie nie gebaut.
-- Das müsste eigentlich auch so in dem Edit Instance Window einen Delete-Button geben für die gesamte Instance."*
-- (Max, 2026-12-06)
local S=require('__fabric-ui-playground__/snapshots')
local Builder=require('__fabric-ui-playground__/builder')
local InstantRetirement=require('__fabric-ui-playground__/instant_retirement')
local RobotBuilder=require('__fabric-ui-playground__/robot_builder')
local M={}

-- Not objects of the square: ore, items on the ground, robots in flight, the player, remnants and effects.
local skip={resource=true,['item-entity']=true,['highlight-box']=true,character=true,['character-corpse']=true,
  ['construction-robot']=true,['logistic-robot']=true,corpse=true,['rail-remnants']=true,fire=true,explosion=true,
  smoke=true,['smoke-with-trigger']=true,['particle-source']=true,projectile=true,beam=true,stream=true,sticker=true,
  ['speech-bubble']=true,['artillery-flare']=true,lightning=true}
local ghostly={['entity-ghost']=true,['tile-ghost']=true,['item-request-proxy']=true}
local supports={['rail-ramp']=true,['rail-support']=true}
local rolling={car=true,['spider-vehicle']=true,locomotive=true,['cargo-wagon']=true,['fluid-wagon']=true,['artillery-wagon']=true,['infinity-cargo-wagon']=true}

function M.find(db,center)
  for index,cell in ipairs(db.cells) do
    if cell.center.x==center.x and cell.center.y==center.y then return cell,index end
  end
end

local function id_of(e) return e.unit_number or Builder.world_key(e) end
local function name_of(e) return (e.type=='entity-ghost' or e.type=='tile-ghost') and e.ghost_name or e.name end

-- What the neighbours' templates put on this square, by key: these objects stay.
local function reaching_in(R,db,cell)
  local keep={}
  for _,ref in ipairs(cell.items or {}) do
    local other=ref.neighbor and db.cells[ref.neighbor]
    if other then
      for _,layer in ipairs(R.cell_layers(other)) do
        for _,e in ipairs(layer.snapshot.entities or {}) do
          if S.inside({x=other.center.x+e.position.x,y=other.center.y+e.position.y},cell.bounds) then
            keep[Builder.plan_key(e,other.center)]=true
          end
        end
      end
    end
  end
  return keep
end

local function hand_keys(cell)
  local keys={}
  for _,c in ipairs(cell.hand or {}) do
    if c.after and not c.tile then keys[c.after.name..'@'..c.after.position.x..','..c.after.position.y]=true end
  end
  return keys
end

-- What an object holds, in words ("12 iron-plate, 3 coal"), or nil.
local function holds(e)
  if e.type=='infinity-container' then return nil end
  local parts={}
  for index=1,e.get_max_inventory_index() do
    local inventory=e.get_inventory(index)
    if inventory and not inventory.is_empty() then
      for _,item in ipairs(inventory.get_contents()) do parts[#parts+1]=item.count..' '..item.name end
    end
  end
  if e.type=='transport-belt' or e.type=='splitter' or e.type=='underground-belt' then
    local n=0
    for index=1,e.get_max_transport_line_index() do n=n+#e.get_transport_line(index) end
    if n>0 then parts[#parts+1]=n..' items on the belt' end
  end
  if e.type=='inserter' and e.held_stack.valid_for_read then parts[#parts+1]=e.held_stack.count..' '..e.held_stack.name..' in its hand' end
  if e.get_fluid_count()>0 then parts[#parts+1]=math.floor(e.get_fluid_count())..' units of fluid' end
  if not parts[1] then return nil end
  local more=#parts>4 and (' and '..(#parts-4)..' more') or ''
  return table.concat(parts,', ',1,math.min(4,#parts))..more
end

-- What the square holds now, sorted into what goes and what stays.
function M.plan(R,db,cell,force,keep_hand)
  local reach=reaching_in(R,db,cell)
  local hand=hand_keys(cell)
  local plan={going={},outer={},objects=0,planned=0,by_hand=0,holding=0,first_holding=nil}
  for _,e in ipairs(db.world_surface.find_entities_filtered{area=cell.bounds,force=force}) do
    -- Trains and vehicles are the player's, never a part Fabric built: a train passing through the square stays.
    if e.valid and not skip[e.type] and not rolling[e.type] and S.inside(e.position,cell.bounds)
      and (ghostly[e.type] or e.prototype.selectable_in_game) and e.name~='fabric-editor-power' then
      local ghost=ghostly[e.type]
      local key=not ghost and Builder.world_key(e)
      local relative=name_of(e)..'@'..(e.position.x-cell.center.x)..','..(e.position.y-cell.center.y)
      if key and reach[key] and not plan.outer[key] then plan.outer[key]=e
      else
        local by_hand=hand[relative]
        if by_hand and not ghost then plan.by_hand=plan.by_hand+1 end
        if not (by_hand and keep_hand) then
          plan.going[#plan.going+1]=e
          -- A floor tile ghost goes too but is no part: 25600 of them would drown the count of planned parts.
          if ghost then if e.type~='tile-ghost' then plan.planned=plan.planned+1 end else
            plan.objects=plan.objects+1
            local held=holds(e)
            if held then plan.holding=plan.holding+1;plan.first_holding=plan.first_holding or (e.name..' ('..held..')') end
          end
        end
      end
    end
  end
  return plan
end

-- The counts the confirm row names, read when the player asks.
function M.counts(R,cell,force)
  local db=R.store()
  local all=M.plan(R,db,cell,force,false)
  return {objects=all.objects,planned=all.planned,by_hand=all.by_hand,holding=all.holding,first_holding=all.first_holding,robots=db.build_mode=='robots'}
end

-- Why an object cannot go at once, or nil. A red or green wire to something outside the square that stays stops
-- the deletion; wires inside the square go with what they join.
local function blocker(e,going,bounds)
  if ghostly[e.type] then return nil end
  if not e.can_be_destroyed() then return 'Factorio cannot destroy it (a train stands on it)' end
  local reason=InstantRetirement.reason(e)
  if reason and reason~=InstantRetirement.fluid_held(e) and reason~='its hand contains items' then return reason end
  local held=holds(e)
  if held then return 'it holds '..held end
  for _,connector in pairs(e.get_wire_connectors(false)) do
    if connector.wire_type~=defines.wire_type.copper then
      for _,connection in ipairs(connector.connections) do
        local owner=connection.target.owner
        if not going[id_of(owner)] and not S.inside(owner.position,bounds) then
          return 'it has a red or green wire to '..owner.name..' at ('..owner.position.x..', '..owner.position.y..'), outside this instance'
        end
      end
    end
  end
  return nil
end

local function remap_cells(db,removed)
  local function new(old)
    if type(old)~='number' or old<=0 then return old end
    if old==removed then return nil end
    return old>removed and old-1 or old
  end
  local function rekey(t)
    if not t then return nil end
    local out={}
    for k,v in pairs(t) do
      if type(k)=='number' and k>0 then local n=new(k);if n then out[n]=v end else out[k]=v end
    end
    return out
  end
  table.remove(db.cells,removed)
  for index,cell in ipairs(db.cells) do
    cell.id=index
    local items={}
    for _,ref in ipairs(cell.items or {}) do
      if ref.neighbor then local n=new(ref.neighbor);if n then ref.neighbor=n;items[#items+1]=ref end
      else items[#items+1]=ref end
    end
    cell.items=items
    for _,group in ipairs(cell.groups or {}) do if group.neighbor then group.neighbor=new(group.neighbor) end end
    if cell.neighbor_left then
      local kept={}
      for _,entry in ipairs(cell.neighbor_left) do
        if not entry.neighbor then kept[#kept+1]=entry
        else local n=new(entry.neighbor);if n then entry.neighbor=n;kept[#kept+1]=entry end end
      end
      cell.neighbor_left=kept
    end
  end
  db.world_cell_cache_v2=rekey(db.world_cell_cache_v2)
  db.world_cell_cache=rekey(db.world_cell_cache)
  db.world_generations=rekey(db.world_generations)
  if db.links then
    db.links=rekey(db.links)
    for _,link in pairs(db.links) do
      if link.neighbor then link.neighbor=new(link.neighbor) end
      local finished={}
      for _,f in ipairs(link.finished or {}) do local n=new(f.cell);if n then f.cell=n;finished[#finished+1]=f end end
      if link.finished then link.finished=finished end
    end
  end
  if db.link_spots then for spot,id in pairs(db.link_spots) do db.link_spots[spot]=new(id) end end
  if db.retired_world_rows then
    local kept={}
    for _,row in ipairs(db.retired_world_rows) do local n=new(row.cell);if n then row.cell=n;kept[#kept+1]=row end end
    db.retired_world_rows=kept
  end
  local work=RobotBuilder.work()
  if work then
    work.scopes=rekey(work.scopes) or {}
    work.build_receipts=rekey(work.build_receipts) or {}
    work.skipped=rekey(work.skipped)
    work.configured=rekey(work.configured)
    local requests=work.robot_build
    if requests then
      for _,entry in pairs(requests.builds or {}) do if entry.cell then entry.cell=new(entry.cell) end end
      for _,entry in pairs(requests.removals or {}) do if entry.cell then entry.cell=new(entry.cell) end end
    end
    for _,entry in ipairs(work.recent or {}) do if entry.cell then entry.cell=new(entry.cell) end end
  end
  for _,s in pairs(storage.players or {}) do s.world_dirty_cells=rekey(s.world_dirty_cells) end
end

-- The robot plan of the instance ends with it: its ghosts go, its removals are left to the robots unowned.
local function cancel_robot_plan(id)
  local work=RobotBuilder.work()
  if not work then return end
  local requests=work.robot_build
  if requests then
    for key,entry in pairs(requests.builds or {}) do
      if entry.cell==id then
        if entry.ghost and entry.ghost.valid then RobotBuilder.release_nature(entry.ghost);entry.ghost.destroy() end
        if entry.unit and requests.ghost_units then requests.ghost_units[entry.unit]=nil end
        requests.builds[key]=nil
        requests.ids_rev=(requests.ids_rev or 0)+1
      end
    end
    for unit,entry in pairs(requests.removals or {}) do if entry.cell==id then requests.removals[unit]=nil end end
  end
  if work.scopes then work.scopes[id]=nil end
  if work.build_receipts then work.build_receipts[id]=nil end
  if work.skipped then work.skipped[id]=nil end
  if work.configured then work.configured[id]=nil end
end

-- The task in the work queue. Everything is checked before anything is removed, so Retry starts clean.
function M.run(R,player,task,job)
  local db=R.store()
  local cell,index=M.find(db,task.center)
  if not cell then return end -- already deleted: a Retry of the steps after it
  local force=player.force
  local robots=db.build_mode=='robots'
  R.scan_patches({cell})
  local plan=M.plan(R,db,cell,force,task.keep_hand)
  local going={}
  for _,e in ipairs(plan.going) do going[id_of(e)]=true end
  if not robots then
    local leave=job.leave_at==job.index
    local kept={}
    for _,e in ipairs(plan.going) do
      local reason=e.valid and blocker(e,going,cell.bounds)
      if reason then
        if not leave then
          error('Fabric kept '..Builder.world_key(e)..' because '..reason..'. Nothing of '..cell.name..' was removed yet: '
            ..'empty or unwire it and press Retry, or leave it there and delete the rest.',0)
        end
        job.left=job.left or {};job.left[Builder.world_key(e)]=reason
        going[id_of(e)]=nil;kept[e]=true;plan.objects=plan.objects-1
      end
    end
    -- Ghosts first, then everything else, the ramps and supports last: an elevated rail rests on them.
    local function pass(accept)
      for _,e in ipairs(plan.going) do
        if e.valid and not kept[e] and accept(e) then
          if not e.destroy{raise_destroy=true} and e.valid then
            error('Fabric could not remove '..Builder.world_key(e)..' of '..cell.name..'. Press Retry.',0)
          end
        end
      end
    end
    pass(function(e) return ghostly[e.type] end)
    pass(function(e) return not supports[e.name] end)
    pass(function() return true end)
    -- The floor Fabric laid goes back to the ground under it.
    local tiles={}
    for _,tile in ipairs(db.world_surface.find_tiles_filtered{area=cell.bounds}) do
      local hidden=tile.hidden_tile
      if hidden then tiles[#tiles+1]={name=hidden,position=tile.position} end
    end
    if tiles[1] then db.world_surface.set_tiles(tiles,true,false,true,false) end
  else
    -- Robots take it away with what it holds; the instance is gone at once.
    for _,e in ipairs(plan.going) do
      if e.valid then
        if ghostly[e.type] then RobotBuilder.release_nature(e);e.destroy()
        elseif not e.to_be_deconstructed() then e.order_deconstruction(force) end
      end
    end
    -- The grid's floor (floor.lua) goes back to the ground under it, taken up by the robots.
    local floor=R.world_floor()
    if floor then
      for _,tile in ipairs(db.world_surface.find_tiles_filtered{area=cell.bounds,name=floor}) do
        if tile.hidden_tile and not tile.to_be_deconstructed(force) then tile.order_deconstruction(force) end
      end
    end
  end
  -- What the neighbours reach into the square stays, now as a part outside every square.
  job.transferred_outer=job.transferred_outer or {}
  local outer=job.transferred_outer[0] or {};job.transferred_outer[0]=outer
  for key,e in pairs(plan.outer) do if e.valid then outer[key]=e end end
  -- Its records: robot plan, link roboport, red frames, map tag and border.
  cancel_robot_plan(cell.id)
  if db.links then db.links[cell.id]=nil end
  if db.link_spots then for spot,id in pairs(db.link_spots) do if id==cell.id then db.link_spots[spot]=nil end end end
  if storage.fabric_left_marks then
    local marks={}
    for _,entry in ipairs(storage.fabric_left_marks) do
      if S.inside({x=entry.x,y=entry.y},cell.bounds) then if entry.mark and entry.mark.valid then entry.mark.destroy() end
      else marks[#marks+1]=entry end
    end
    storage.fabric_left_marks=marks
  end
  if cell.chart_tag and cell.chart_tag.valid then cell.chart_tag.destroy() end
  if cell.border and cell.border.valid then cell.border.destroy() end
  for _,s in pairs(storage.players or {}) do
    if s.camera_area==cell then s.camera_area=nil;s.items={} end
  end
  remap_cells(db,index)
  job.deleted_instance={name=cell.name,objects=plan.objects,kept_by_hand=task.keep_hand and plan.by_hand or 0,robots=robots}
end
return M
