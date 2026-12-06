-- Requests are kept in the saved Builder job. Only native, material-consuming
-- construction and mining callbacks can satisfy them.
local S=require('__fabric-ui-playground__/snapshots')
local Builder=require('__fabric-ui-playground__/builder')
local D=require('__fabric-ui-playground__/diff')
local RobotOrders=require('__fabric-ui-playground__/robot_orders')
local M={}
local token_tag='fabric_robot_request'
M.token_tag=token_tag

local function state(job)
  job.robot_build=job.robot_build or {builds={},removals={},ghost_units={},robot_orders={},players={}}
  return job.robot_build
end

-- A robot request marks the trees, rocks and cliffs under its ghost for deconstruction (a shift-paste). When the
-- ghost goes without being built, the marks go with it, unless another ghost of the force still stands on them.
-- A deleted instance left 113 trees marked around its square with nothing left to build there.
local nature={tree=true,['simple-entity']=true,cliff=true}
function M.release_nature(ghost)
  if not (ghost and ghost.valid and ghost.type=='entity-ghost') then return end
  local surface,force=ghost.surface,ghost.force
  for _,n in ipairs(surface.find_entities_filtered{area=ghost.bounding_box,to_be_deconstructed=true}) do
    if n.valid and nature[n.type] then
      local covered=false
      for _,other in ipairs(surface.find_entities_filtered{area=n.bounding_box,type='entity-ghost',force=force}) do
        if other~=ghost then covered=true;break end
      end
      if not covered then n.cancel_deconstruction(force) end
    end
  end
end
function M.work(create)
  local db=storage.fabric_snapshot
  if not db then return nil end
  if create and not db.robot_work then
    -- New plans keep to the present rules from their start (tell_repair in M.await).
    db.robot_work={build_receipts={},scopes={},plan_repair_rev=1}
  end
  return db.robot_work
end

local function evidence(entry,state_name,unit)
  return {
    tick=game.tick,cell=entry.cell,surface=entry.surface,force=entry.force,key=entry.id,
    prototype=entry.prototype or (entry.spec and entry.spec.name),
    quality=entry.quality or (entry.spec and entry.spec.quality) or 'normal',
    position=S.copy(entry.position),state=state_name,unit=unit,
    issued_tick=entry.issued_tick,order=entry.token or entry.unit,
  }
end

local function remember(work,entry,state_name,unit)
  if not work.scopes then return end
  work.recent=work.recent or {}
  work.recent[#work.recent+1]=evidence(entry,state_name,unit)
  if #work.recent>80 then table.remove(work.recent,1) end
end

local function active()
  local work=M.work()
  if work and work.robot_build then return work.robot_build,work end
  local job=storage.fabric_job
  return job and job.robot_build,job
end

local function slot(snapshot,force,surface,entry)
  local position=entry.position
  for _,entity in ipairs(surface.find_entities_filtered{position=position,radius=0.05}) do
    if entity.valid and Builder.world_key(entity)==entry.id
      and not (entity.type=='entity-ghost' and entity.tags and entity.tags.fabric_preview) then
      return false,'foreign_occupant'
    end
  end
  local one=S.empty()
  one.entities={S.copy(snapshot)}
  one.entities[1].entity_number=1
  for _,ghost in ipairs(S.request_ghosts(surface,force,one,entry.center)) do
    if ghost.valid and ghost.type=='entity-ghost' and ghost.force==force and Builder.world_key(ghost)==entry.id then
      return ghost
    end
  end
  return false,'obstructed'
end

local function order_build(requests,entry)
  local surface,force=game.surfaces[entry.surface],game.forces[entry.force]
  if not surface or not force then return end
  local x,y=math.floor(entry.position.x/32),math.floor(entry.position.y/32)
  local chunk={x,y}
  -- Dedicated servers can leave force chart requests queued with no connected
  -- players. Blueprint ghosts can be requested once terrain actually exists.
  if not surface.is_chunk_generated(chunk) then
    surface.request_to_generate_chunks(entry.position,0)
    entry.status='awaiting_chart'
    return
  end
  local ghost,reason=slot(entry.spec,force,surface,entry)
  if not ghost then entry.status=reason;return end
  storage.fabric_robot_nonce=(storage.fabric_robot_nonce or 0)+1
  local tags=ghost.tags or {}
  tags[token_tag]=storage.fabric_robot_nonce
  ghost.tags=tags
  entry.ghost,entry.unit,entry.token=ghost,ghost.unit_number,tags[token_tag]
  entry.status,entry.issued_tick='requested_ghost',game.tick
  -- No longer waiting: refused again later, it is said and framed again.
  entry.misses,entry.reported,entry.framed=nil,nil,nil
  requests.ghost_units[entry.unit]=entry
end

-- Checked before any work starts. What robots cannot do yet is said with the way on, since nothing was changed.
function M.validate_snapshot(snapshot)
  assert(#(snapshot.tiles or {})==0,'Robots cannot lay the floor tiles this template holds. Nothing was changed: '
    ..'press Dismiss (the edit stays unstitched), switch Instant build on and do it again.')
end

-- Things links ('@e' in a blueprint entity's tags: graph -> blueprint-local id of the other end -> edge data) are
-- made by Things when a blueprint holding both ends is pasted. A robot plan pastes one ghost at a time, so each
-- ghost carries no link; the plan keeps the template's links and makes them with Things' own call once both ends
-- stand (apply_links), the way a whole paste in Instant build gets them. A Cybersyn2 station's shared inventory
-- links in Provider block (mall) refused every robot Stitch of it (Max, 2026-12-06).
local function record_links(requests,part,surface,force)
  local by_local={}
  for _,spec in ipairs(part.snapshot.entities or {}) do
    local id=spec.tags and spec.tags['@i']
    if id~=nil then by_local[tostring(id)]=spec end
  end
  for _,spec in ipairs(part.snapshot.entities or {}) do
    for graph,targets in pairs(spec.tags and spec.tags['@e'] or {}) do
      for to_local,data in pairs(type(targets)=='table' and targets or {}) do
        local to_spec=by_local[tostring(to_local)]
        if to_spec then
          local from_id,to_id=Builder.plan_key(spec,part.center),Builder.plan_key(to_spec,part.center)
          local function at(s) return {name=s.name,x=s.position.x+part.center.x,y=s.position.y+part.center.y} end
          requests.links=requests.links or {}
          requests.links[graph..'|'..from_id..'|'..to_id]={graph=graph,from=from_id,to=to_id,from_at=at(spec),to_at=at(to_spec),
            data=data~=true and S.copy(data) or nil,cell=part.cell,surface=surface.index,force=force.index}
        end
      end
    end
  end
end

-- What stands for one end of a link: the object the plan built, else the object of that key on its spot (built
-- before this plan). A ghost does not count: the link waits until both ends are built.
local function link_end(requests,id,at,surface)
  local entry=requests.builds[id]
  if entry then
    if entry.body and entry.body.valid and entry.body.type~='entity-ghost' and Builder.world_key(entry.body)==id then return entry.body end
    return nil,true
  end
  for _,entity in ipairs(surface.find_entities_filtered{position={at.x,at.y},name=at.name}) do
    if Builder.world_key(entity)==id then return entity end
  end
end

-- Makes every recorded link whose two ends stand. A link waits while one end is still asked of the robots; one
-- whose end is neither asked for nor standing (it was left out) is dropped and said, and is recorded again with
-- the next Stitch that builds that end. Returns how many links still wait in CELL (all cells when nil).
function M.apply_links(requests,cell)
  local waiting=0
  if not (requests and requests.links) then return 0 end
  local lost={}
  for key,link in pairs(requests.links) do
    if cell==nil or link.cell==cell then
      local surface=game.surfaces[link.surface]
      local from,from_waits,to,to_waits
      if surface then
        from,from_waits=link_end(requests,link.from,link.from_at,surface)
        to,to_waits=link_end(requests,link.to,link.to_at,surface)
      end
      if from and to then
        local made,why=false,nil
        if remote.interfaces.things and remote.interfaces.things.modify_edge then
          local ok,result=pcall(remote.call,'things','modify_edge',link.graph,'create',from,to,link.data)
          local err=type(result)=='table' and result or {} ---@type {code:string?,message:string?}
          if ok and (result==nil or err.code=='edge_exists') then made=true
          else why=ok and tostring(err.message or err.code) or tostring(result) end
        else why='the Things mod is not active' end
        requests.links[key]=nil
        if not made then lost[#lost+1]={link=link,why=why} end
      elseif from_waits or to_waits then
        waiting=waiting+1
      else
        requests.links[key]=nil
        lost[#lost+1]={link=link,why='one end was not built'}
      end
    end
  end
  if not next(requests.links) then requests.links=nil end
  if lost[1] then
    local force=game.forces[requests.force]
    local list={}
    for i,l in ipairs(lost) do
      if i>4 then break end
      local a,surface=l.link.from_at,game.surfaces[l.link.surface]
      list[#list+1]=a.name..' at [gps='..a.x..','..a.y..(surface and (','..surface.name) or '')..'] to '..l.link.to_at.name..' ('..l.link.graph..': '..l.why..')'
    end
    local text='[Fabric] '..#lost..(#lost==1 and ' link' or ' links')..' of the template could not be made by the robot plan: '
      ..table.concat(list,'; ')..(#lost>#list and ('; and '..(#lost-#list)..' more') or '')
      ..'. The template keeps them; the next Stitch that builds the missing end makes them.'
    for _,player in pairs(force and force.players or {}) do player.print(text) end
  end
  return waiting
end

function M.request_build(job,surface,force,part,receipts)
  M.validate_snapshot(part.snapshot)
  local requests=state(job)
  requests.surface,requests.force=surface.index,force.index
  record_links(requests,part,surface,force)
  for _,spec in ipairs(part.snapshot.entities or {}) do
    local id=Builder.plan_key(spec,part.center)
    local prior=receipts[id]
    if not (prior and prior.valid and prior.force==force and Builder.world_key(prior)==id) and not requests.builds[id] then
      local entry={id=id,spec=spec,center=part.center,cell=part.cell,force=force.index,surface=surface.index,
        position={x=spec.position.x+part.center.x,y=spec.position.y+part.center.y}}
      requests.builds[id]=entry
      requests.ids_rev=(requests.ids_rev or 0)+1
      order_build(requests,entry)
    end
  end
end

function M.owns_removal(job,entity)
  local requests=job.robot_build
  local entry=requests and requests.removals[entity.unit_number]
  return entry and entry.entity==entity and entry.mark_owned~=false
end

function M.request_removal(job,id,entity,force,cell)
  local requests=state(job)
  requests.surface,requests.force=entity.surface.index,force.index
  local unit=assert(entity.unit_number,'Fabric cannot safely request deconstruction without an exact runtime unit.')
  local existing=requests.removals[unit]
  if existing and existing.mark_owned~=false then return end
  assert(not entity.to_be_deconstructed(),'The exact entity is already marked for deconstruction by another action.')
  local entry={entity=entity,unit=unit,id=id,cell=cell,force=force.index,surface=entity.surface.index,
    position=entity.position,prototype=entity.name,quality=entity.quality.name,
    status='requested_demolition',issued_tick=game.tick,mark_owned=true,issuing=true}
  requests.removals[unit]=entry
  if entity.type=='infinity-container' then
    -- It conjures its contents and robots could never empty it: removed at once, nothing is lost with it.
    entry.issuing=nil;entry.mined_tick=game.tick
    assert(entity.destroy{raise_destroy=true},'Fabric could not remove '..id)
    return
  end
  local ok,ordered=pcall(entity.order_deconstruction,force)
  entry.issuing=nil
  if not ok or not ordered then
    requests.removals[unit]=existing
    if not ok then error(ordered,0) end
    error('Factorio refused to mark '..id..' for deconstruction.')
  end
end

local function shape(entry,entity)
  return entity and entity.valid and entity.type~='entity-ghost' and entity.unit_number
    and entity.surface.index==entry.surface and entity.force.index==entry.force and Builder.world_key(entity)==entry.id
end

local function built(entry,event)
  local tag=event.tags and event.tags[token_tag]
  if entry.ghost.valid or tag~=entry.token or not shape(entry,event.entity) then return end
  if entry.body and entry.body~=event.entity then
    entry.conflict='Ambiguous construction callback for '..entry.id
    return
  end
  entry.body=event.entity
end

function M.tick()
  local requests=active()
  if not requests or not requests.surface then return end
  local sf=game.surfaces[requests.surface]
  local force=game.forces[requests.force]
  if not sf or not force then return end
  if next(requests.ghost_units) then
    local orders={}
    -- Every tick, as the proof in robot_built needs it; the robots come from the logistic networks (RobotOrders).
    for _,order in ipairs(RobotOrders.orders(sf)) do
      if order.force==force.index then
        local entry=requests.ghost_units[order.target_unit]
        if entry and not entry.body and order.target.valid and entry.ghost==order.target then
          -- A robot may hold orders for several ghosts: the set of the ghosts' units.
          orders[order.unit]=orders[order.unit] or {}
          orders[order.unit][entry.unit]=true
        end
      end
    end
    requests.previous_orders=requests.robot_orders
    requests.robot_orders={tick=game.tick,targets=orders}
  end
end

function M.robot_built(event)
  local requests=active()
  local robot=event.robot
  if not requests or not (robot and robot.valid and robot.surface.index==requests.surface) then return end
  local token=event.tags and event.tags[token_tag]
  for _,frame in ipairs{requests.robot_orders,requests.previous_orders or {}} do
    if frame.tick and game.tick-frame.tick<=1 then
      local units=frame.targets[robot.unit_number]
      -- A save from before kept one unit per robot.
      if type(units)=='number' then units={[units]=true} end
      for unit in pairs(units or {}) do
        local entry=requests.ghost_units[unit]
        if entry and token==entry.token then built(entry,event);return end
      end
    end
  end
  if token then
    for _,entry in pairs(requests.builds) do
      if entry.token==token then entry.unproved_tick=game.tick;return end
    end
  end
end

function M.player_pre(event)
  local requests=active()
  local player=requests and game.get_player(event.player_index)
  if not player or player.surface.index~=requests.surface then return end
  requests.players[event.player_index]=nil
  local stack=player.cursor_stack
  local place=stack and stack.valid_for_read and stack.prototype.place_result
  if not place then return end
  local sample
  for _,ghost in ipairs(player.surface.find_entities_filtered{position=event.position,type='entity-ghost',force=player.force}) do
    if ghost.valid and ghost.ghost_name==place.name and ghost.quality.name==stack.quality.name then
      local entry=requests.ghost_units[ghost.unit_number]
      if sample or not entry or entry.ghost~=ghost then return end
      sample={unit=entry.unit,tick=game.tick,item=stack.name,quality=stack.quality.name}
    end
  end
  requests.players[event.player_index]=sample
end

function M.player_built(event)
  local requests=active()
  local sample=requests and requests.players[event.player_index]
  if not sample or sample.tick~=game.tick then return end
  requests.players[event.player_index]=nil
  local items=event.consumed_items
  local item=items and #items==1 and items[1]
  if not item or not item.valid_for_read or item.name~=sample.item or item.quality.name~=sample.quality then return end
  local entry=requests.ghost_units[sample.unit]
  if entry then built(entry,event) end
end

local function mark_changed(event)
  local requests=active()
  local entity=event.entity
  if not requests or not (entity and entity.valid and entity.unit_number) then return end
  local entry=requests.removals[entity.unit_number]
  if entry and entry.entity==entity and not entry.issuing then entry.mark_owned=false end
end

function M.mined(event)
  local requests=active()
  local entity=event.entity
  if not requests or not (entity and entity.valid and entity.unit_number) then return end
  local entry=requests.removals[entity.unit_number]
  if entry and entry.mark_owned~=false and entry.entity==entity and entry.surface==entity.surface.index and entry.force==entity.force.index then
    entry.mined_tick=game.tick
  end
end

local function retire_build(work,requests,id,entry)
  remember(work,entry,'construction_superseded',entry.unit)
  if entry.unit then requests.ghost_units[entry.unit]=nil end
  requests.builds[id]=nil
  requests.ids_rev=(requests.ids_rev or 0)+1
  if work.build_receipts[entry.cell] then work.build_receipts[entry.cell][id]=nil end
end

local function remove_obsolete_body(work,entry)
  if not shape(entry,entry.body) then
    entry.conflict='The exact obsolete construction body for '..entry.id..' changed before it could be removed.'
    return false
  end
  if M.owns_removal(work,entry.body) then return true end
  local ok,reason=pcall(function()
    Builder.check_native_body(entry.body)
    M.request_removal(work,entry.id,entry.body,game.forces[entry.force],entry.cell)
  end)
  if not ok then
    entry.obsolete=true
    entry.conflict=tostring(reason)
  end
  return ok
end

function M.reconcile_scope(work,cell,wanted,reconfigure)
  local requests=state(work)
  local respawn={}
  for unit,entry in pairs(requests.removals) do
    if entry.cell==cell and wanted[entry.id] then
      if entry.entity.valid and Builder.world_key(entry.entity)==entry.id and entry.entity.force.index==entry.force then
        if entry.entity.to_be_deconstructed() then
          if entry.mark_owned~=false then
            entry.issuing=true
            entry.entity.cancel_deconstruction(game.forces[entry.force])
            entry.issuing=nil
            assert(not entry.entity.to_be_deconstructed(),'Factorio did not cancel its exact deconstruction mark.')
            remember(work,entry,'demolition_superseded',unit)
            requests.removals[unit]=nil
          end
        else
          remember(work,entry,'demolition_superseded',unit)
          requests.removals[unit]=nil
        end
      elseif entry.mined_tick and not entry.entity.valid then
        respawn[entry.id]={unit=unit,desired=wanted[entry.id]}
      end
    end
  end
  local ids={}
  for id,entry in pairs(requests.builds) do
    if entry.cell==cell then ids[#ids+1]=id end
  end
  table.sort(ids)
  for _,id in ipairs(ids) do
    local entry=requests.builds[id]
    local desired=wanted[id]
    local current_body=shape(entry,entry.body)
    if desired and entry.obsolete then entry.obsolete=nil;entry.conflict=nil end
    local settings_differ=desired and D.signature(desired.spec)~=D.signature(entry.spec)
    if current_body and settings_differ then
      local configured,reason=reconfigure(entry,desired)
      if configured then
        entry.spec,entry.center=desired.spec,desired.center
        entry.conflict=nil
      else
        entry.conflict=reason or ('Exact built object '..id..' needs settings reconciliation.')
      end
    elseif not desired or settings_differ then
      if desired then respawn[id]=respawn[id] or {desired=desired} end
      local superseded=true
      if current_body and not desired then
        -- A verified native build can arrive after the edit's preflight.
        -- Keep blocked demolition out of the foreground and retain its proof.
        superseded=remove_obsolete_body(work,entry)
      elseif entry.ghost and entry.ghost.valid and Builder.world_key(entry.ghost)==id
        and entry.ghost.force.index==entry.force and entry.ghost.tags and entry.ghost.tags[token_tag]==entry.token then
        M.release_nature(entry.ghost)
        entry.ghost.destroy{raise_destroy=true}
      end
      if superseded then retire_build(work,requests,id,entry) end
    end
  end
  return respawn
end

function M.snapshot_ready(work,cell)
  local requests=work.robot_build
  if not requests then return true end
  -- The cheap tests on every request first; the keys are read only once nothing else is missing.
  for _,entry in pairs(requests.builds) do
    if entry.cell==cell and not (entry.body and not entry.ghost.valid and not entry.conflict) then return false end
  end
  for _,entry in pairs(requests.builds) do
    if entry.cell==cell and not shape(entry,entry.body) then return false end
  end
  for _,entry in pairs(requests.removals) do
    if (entry.cell==cell or entry.cell==nil) and not (entry.mined_tick and not entry.entity.valid) then
      return false
    end
  end
  -- Every part stands: the template's Things links between them are made before the plan closes.
  return M.apply_links(requests,cell)==0
end

function M.retire_scope(work,cell)
  local requests=work.robot_build
  if not requests then return end
  for id,entry in pairs(requests.builds) do
    if entry.cell==cell then
      remember(work,entry,'built',entry.body and entry.body.valid and entry.body.unit_number)
      requests.builds[id]=nil
      requests.ids_rev=(requests.ids_rev or 0)+1
    end
  end
  for unit,entry in pairs(requests.removals) do
    if entry.cell==cell or (entry.cell==nil and entry.mined_tick and not entry.entity.valid) then
      remember(work,entry,'mined',unit)
      requests.removals[unit]=nil
    end
  end
end

local function availability(entry,removal)
  if entry.checked_tick and game.tick-entry.checked_tick<60 then return end
  entry.checked_tick=game.tick
  local surface,force=game.surfaces[entry.surface],game.forces[entry.force]
  local location=entry.position or (entry.entity and entry.entity.valid and entry.entity.position)
  if not surface or not force or not location then return end
  local networks=surface.find_logistic_networks_by_construction_area(location,force)
  local outcome='no_network'
  if #networks>0 then
    outcome='no_robots'
    for _,network in ipairs(networks) do
      if network.all_construction_robots>0 then
        if removal then outcome='requested_demolition';break end
        outcome='no_materials'
        for _,item in ipairs(prototypes.entity[entry.spec.name].items_to_place_this or {}) do
          if network.get_item_count{name=item.name,quality=entry.spec.quality or 'normal'}>=item.count then
            outcome='requested_ghost'
            break
          end
        end
        if outcome=='requested_ghost' then break end
      end
    end
  end
  entry.status=outcome
end

function M.status(work,limit,cell,offset)
  limit=math.floor(math.max(0,math.min(100,tonumber(limit) or 20)))
  offset=math.floor(math.max(0,tonumber(offset) or 0))
  local requests=work and work.robot_build
  local rows,counts={},{}
  local function append(entry,kind,unit)
    if cell and entry.cell~=cell then return end
    local status=entry.status or kind
    counts[status]=(counts[status] or 0)+1
    local row=evidence(entry,status,unit)
    row.kind=kind
    rows[#rows+1]=row
  end
  if requests then
    for _,entry in pairs(requests.builds) do
      if entry.obsolete then
        append(entry,'deconstruction',entry.body.valid and entry.body.unit_number or nil)
      else
        append(entry,'construction',entry.unit)
      end
    end
    for _,entry in pairs(requests.removals) do append(entry,'deconstruction',entry.unit) end
  end
  table.sort(rows,function(a,b) return a.key==b.key and a.kind<b.kind or a.key<b.key end)
  local total=#rows
  local page={}
  for index=offset+1,math.min(total,offset+limit) do page[#page+1]=rows[index] end
  local recent={}
  for _,entry in ipairs(work and work.recent or {}) do
    if not cell or entry.cell==cell then recent[#recent+1]=S.copy(entry) end
  end
  return {by_state=counts,requests=page,request_total=total,offset=offset,recent=recent}
end

-- A part whose ghost the game refuses even as a shift-paste (an enemy nest, an object the player built, another
-- track) is never left out in silence: each is said once with a map link and what is in the way, and gets a red
-- frame for as long as it waits (jobs.sweep_marks asks M.waits_on). Fabric removes nothing for it; the request is
-- retried every half second, so the ghost appears by itself once the spot is free. Its instance lists it as
-- "Waits" under its changes, with what is in the way now and "Go there". (Max, 2026-12-06: parts were "silently
-- gedroppt"; "if I click the edit instance window, will I know this right away?")
local function frame(entry)
  local surface=game.surfaces[entry.surface]
  if entry.framed or not surface then return end
  entry.framed=true
  local at=entry.position
  storage.fabric_left_marks=storage.fabric_left_marks or {}
  table.insert(storage.fabric_left_marks,{name=entry.spec.name,x=at.x,y=at.y,ghost_ok=true,wait={cell=entry.cell,id=entry.id},
    mark=rendering.draw_rectangle{color={1,0.2,0.15},width=4,surface=surface,
      left_top={at.x-0.6,at.y-0.6},right_bottom={at.x+0.6,at.y+0.6}}})
end
local function report_waiting(entries)
  table.sort(entries,function(a,b) return a.id<b.id end)
  local surface=game.surfaces[entries[1].surface]
  local force=game.forces[entries[1].force]
  if not (surface and force) then return end
  local list,enemy={},false
  storage.fabric_left_marks=storage.fabric_left_marks or {}
  for _,entry in ipairs(entries) do
    entry.reported=true
    local cause
    if entry.status=='foreign_occupant' then cause='the same object already stands there and is not this instance\'s'
    else
      -- Nature is not what refuses a shift-paste: the cause named is what is left beside it.
      local ignore={}
      for _,actual in ipairs(surface.find_entities_filtered{position=entry.position,radius=8,force='neutral',type={'tree','simple-entity','cliff','fish'}}) do
        ignore[actual]=true
      end
      local ok,found=pcall(Builder.in_the_way_now,surface,force,entry.spec,entry.center,ignore)
      cause=ok and found or 'the object it stands on is not built yet'
    end
    entry.cause=cause
    local at=entry.position
    if not enemy then
      for _,actual in ipairs(surface.find_entities_filtered{position=at,radius=4}) do
        if actual.valid and force.is_enemy(actual.force) then enemy=true;break end
      end
    end
    if #list<6 then list[#list+1]=entry.spec.name..' at [gps='..at.x..','..at.y..','..surface.name..'] ('..cause..')' end
    frame(entry)
  end
  local n=#entries
  local text='[Fabric] '..n..(n==1 and ' part waits' or ' parts wait')..' for '..(n==1 and 'its' or 'their')
    ..' spot; no ghost could be placed, and Fabric removes nothing for '..(n==1 and 'it' or 'them')..': '
    ..table.concat(list,'; ')..(n>#list and ('; and '..(n-#list)..' more') or '')..'. '
    ..(enemy and 'Clear the enemies there; ' or 'Clear the spot; ')
    ..'the ghost is placed by itself as soon as the spot is free. The instance lists '..(n==1 and 'it' or 'them')..' as "Waits" under its changes. Trees, rocks and cliffs are not on this list: where they are in the way, they are marked for deconstruction and the ghost stands.'
  for _,player in pairs(force.players) do player.print(text) end
end

-- The parts each instance's robot plan waits on: no ghost could be placed, even as a shift-paste. Kept by M.await
-- as {[cell]={[id]=true}}; waits_rev changes whenever the set does, so a window that lists them knows when to redraw.
function M.waiting()
  local requests=active()
  return requests and requests.waiting or {},requests and requests.waits_rev or 0,requests
end
function M.waits_on(cell,id)
  local requests=active()
  return requests~=nil and requests.waiting~=nil and requests.waiting[cell]~=nil and requests.waiting[cell][id]==true
end

-- The ids of the open requests in order, sorted again only when a request was added or retired (requests.ids_rev).
local sorted_ids=setmetatable({},{__mode='k'})
local function ordered_ids(requests)
  local cached=sorted_ids[requests.builds]
  if cached and cached.rev==(requests.ids_rev or 0) then return cached.ids end
  local ids={}
  for id in pairs(requests.builds) do ids[#ids+1]=id end
  table.sort(ids)
  sorted_ids[requests.builds]={rev=requests.ids_rev or 0,ids=ids}
  return ids
end

-- Reading a ghost's or a built object's key costs about 8 microseconds; 6774 open requests read every quarter
-- second were 57 ms each time in Max's save. Each call therefore reads the keys of at most KEY_READS requests, those
-- read longest ago, and keeps the answer on the request; the others are checked for validity only, so a changed key
-- is reported a few seconds later. Whether a robot built the exact ghost is not decided here: robot_built proves it
-- when the object is built, and snapshot_ready reads every key again before a square is finished.
local KEY_READS=200
local function due(entry,budget)
  if budget.left<=0 then return false end
  if entry.keys_tick and entry.keys_tick>budget.oldest then return false end
  budget.left=budget.left-1
  entry.keys_tick=game.tick
  return true
end

-- Whether the ghost of a pending request still is the ghost Fabric placed (its key and its token).
local function ghost_changed(entry,budget)
  if entry.keys_unit~=entry.unit then entry.keys_unit,entry.keys_tick,entry.ghost_changed=entry.unit,nil,nil end
  if not entry.ghost_changed and due(entry,budget) then
    entry.ghost_changed=Builder.world_key(entry.ghost)~=entry.id
      or not entry.ghost.tags or entry.ghost.tags[token_tag]~=entry.token
  end
  return entry.ghost_changed
end

-- Whether a built request's object still has the key it was built with: read at once for an object not seen
-- before, then within the round.
local function body_holds(entry,budget)
  if entry.keys_body~=entry.body then
    entry.keys_body,entry.keys_tick=entry.body,game.tick
    entry.body_ok=shape(entry,entry.body) and true or false
  elseif due(entry,budget) then
    entry.body_ok=shape(entry,entry.body) and true or false
  end
  return entry.body_ok
end

-- A request that cannot be fulfilled at once is left out, like a part without room in Instant build: Fabric's
-- ghost for it goes, nothing standing is removed, and the cell lists it as "No room" when its plan closes
-- (Builder.left_out reads work.skipped); outside every instance it is tried again with the next Stitch.
local function leave_out(work,requests,id,entry,cause,keep_ghost)
  if not cause then
    local surface,force=game.surfaces[entry.surface],game.forces[entry.force]
    local ok,found=false,nil
    if surface and force then ok,found=pcall(Builder.in_the_way_now,surface,force,entry.spec,entry.center) end
    -- Read now: a cause said while the plan waited may be gone (its rail stands since).
    cause=(ok and found) or entry.cause or 'the game refuses it here'
  end
  work.skipped=work.skipped or {}
  work.skipped[entry.cell]=work.skipped[entry.cell] or {}
  local spec=S.copy(entry.spec)
  spec.position=S.copy(entry.position)
  work.skipped[entry.cell][id]={spec=spec,cause=tostring(cause)}
  local ghost=entry.ghost
  if not keep_ghost and ghost and ghost.valid and ghost.type=='entity-ghost' and ghost.tags and ghost.tags[token_tag]==entry.token then M.release_nature(ghost);ghost.destroy() end
  remember(work,entry,'left_out',entry.unit)
  if entry.unit then requests.ghost_units[entry.unit]=nil end
  requests.builds[id]=nil
  requests.ids_rev=(requests.ids_rev or 0)+1
  if work.build_receipts[entry.cell] then work.build_receipts[entry.cell][id]=nil end
end

-- What a plan left out is said where it is, once: a line in the chat with map links and a red frame on each spot
-- (the frame goes once the object stands, jobs.sweep_marks). HEAD opens the line.
function M.say_left_out(work,players,head)
  local list,n,inside={},0,0
  local surface=storage.fabric_snapshot and storage.fabric_snapshot.world_surface
  if not (surface and surface.valid) then return 0 end
  for cell_id,cell in pairs(work and work.skipped or {}) do
    for _,entry in pairs(cell) do
      if not entry.said then
        entry.said=true;n=n+1;if cell_id~=0 then inside=inside+1 end
        local at=entry.spec.position
        if #list<6 then list[#list+1]=entry.spec.name..' at [gps='..at.x..','..at.y..','..surface.name..'] ('..entry.cause..')' end
        storage.fabric_left_marks=storage.fabric_left_marks or {}
        table.insert(storage.fabric_left_marks,{name=entry.spec.name,x=at.x,y=at.y,
          mark=rendering.draw_rectangle{color={1,0.2,0.15},width=4,surface=surface,time_to_live=36000,
            left_top={at.x-0.6,at.y-0.6},right_bottom={at.x+0.6,at.y+0.6}}})
      end
    end
  end
  if n==0 then return 0 end
  table.sort(list)
  local text='[Fabric] '..head(n)..' Nothing was removed for '..(n==1 and 'it' or 'them')..': '
    ..table.concat(list,'; ')..(n>#list and ('; and '..(n-#list)..' more') or '')..'. '
    ..(inside>0 and 'An instance lists what it lacks as "No room" under its changes: clear the spot and press "Build it now" on that row. ' or '')
    ..(n>inside and 'What lies outside an instance is tried again with the next Stitch.' or '')
  for _,player in pairs(players) do player.print(text) end
  return n
end

-- The object a step asked for, standing where its ghost was: of the same kind, direction, quality and force, and no
-- other step's. A robot that fetched the item from a chest beside the ghost built it before its order could be
-- read (RobotOrders), and Max's save kept 25 such parts open for good; the game's own record of what stands decides,
-- with the same identity rules as a proved build.
local function standing(requests,entry)
  local surface=game.surfaces[entry.surface]
  if not surface then return end
  for _,entity in ipairs(surface.find_entities_filtered{position=entry.position,name=entry.spec.name}) do
    if shape(entry,entity) then
      for _,other in pairs(requests.builds) do
        if other~=entry and other.body==entity then return end
      end
      return entity
    end
  end
end

-- Open plans of a save from before this rule are settled once by themselves, and the player is told in one line.
local PLAN_REV=1
local function tell_repair(work,adopted,lost)
  if work.plan_repair_rev==PLAN_REV then return end
  work.plan_repair_rev=PLAN_REV
  if adopted+lost==0 then return end
  local force=game.forces[work.robot_build.force]
  local text='[Fabric] The open robot plans of this save were repaired: '
    ..(adopted>0 and (adopted..(adopted==1 and ' part that robots had built counts' or ' parts that robots had built count')..' as built') or '')
    ..(adopted>0 and lost>0 and ', and ' or '')
    ..(lost>0 and (lost..(lost==1 and ' part whose ghost was gone was' or ' parts whose ghost was gone were')..' left out (listed below)') or '')..'.'
  for _,player in pairs(force and force.players or {}) do player.print(text) end
end

function M.await(job,passive)
  local requests=job.robot_build
  if not requests then return true end
  local progress={construction_pending=0,deconstruction_pending=0,construction_completed=0,deconstruction_completed=0,obstructed=0}
  local blocked
  local waiting={}
  local waits,waits_n={},0
  local ids=ordered_ids(requests)
  -- A key read within the last round (as many calls as it takes to read them all) is not read again.
  local budget={left=KEY_READS,oldest=game.tick-math.ceil(#ids/KEY_READS)*15}
  local lost,adopted={},0
  for _,id in ipairs(ids) do
    local entry=requests.builds[id]
    -- The ghost is gone and nothing proved is built from it: what stands there of the asked kind is the step's.
    if entry and not entry.obsolete and not entry.conflict and entry.ghost and not entry.ghost.valid
      and not (entry.body and entry.body.valid and body_holds(entry,budget)) then
      local body=standing(requests,entry)
      if body then
        entry.body,entry.keys_body,entry.adopted=body,nil,game.tick
        remember(job,entry,'built_unproved',body.unit_number)
        adopted=adopted+1
      end
    end
    if not entry then
      -- A request retired without a new order: the cached order is rebuilt next time.
      requests.ids_rev=(requests.ids_rev or 0)+1
    elseif entry.obsolete then
      blocked=blocked or entry.conflict
      progress.deconstruction_pending=progress.deconstruction_pending+1
      entry.status='blocked_demolition'
    elseif entry.conflict then
      blocked=blocked or entry.conflict
      progress.construction_pending=progress.construction_pending+1
      entry.status='configuration_conflict'
    elseif entry.body and not entry.ghost.valid and entry.body.valid and body_holds(entry,budget) then
      progress.construction_completed=progress.construction_completed+1
      entry.status='built'
      job.build_receipts[entry.cell]=job.build_receipts[entry.cell] or {}
      job.build_receipts[entry.cell][id]=entry.body
      requests.ghost_units[entry.unit]=nil
    else
      progress.construction_pending=progress.construction_pending+1
      if entry.ghost and not entry.ghost.valid then
        -- Its ghost was removed (by the player, the game, or built over) and nothing of its kind stands: left out
        -- like a part without room, never a plan that waits for good.
        entry.status='canceled_or_unproved'
        lost[#lost+1]=id
      elseif entry.ghost and ghost_changed(entry,budget) then
        if Builder.world_key(entry.ghost)==entry.id then
          -- Only the tag was lost (another mod rewrote the ghost's tags): it is put back, and the step goes on.
          local tags=entry.ghost.tags or {}
          tags[token_tag]=entry.token
          entry.ghost.tags=tags
          entry.ghost_changed=nil
          entry.status='requested_ghost'
        else
          -- The ghost was turned or replaced on the map: it is the player's now and stays; the step is left out.
          entry.status='changed_ghost'
          lost[#lost+1]=id
        end
      elseif entry.ghost then
        availability(entry,false)
      else
        if not entry.retry_tick or game.tick-entry.retry_tick>=30 then
          order_build(requests,entry)
          entry.retry_tick=game.tick
        end
        if not entry.ghost then
          progress.obstructed=progress.obstructed+1
          -- Refused twice (not only until its rail's ghost was placed in the same pass): said, with where and why.
          entry.misses=(entry.misses or 0)+1
          if entry.misses>=2 and entry.status~='awaiting_chart' then
            -- Said once; framed while it waits (a save from before had a frame that expired after ten minutes).
            if not entry.reported then waiting[#waiting+1]=entry else frame(entry) end
            local cell=entry.cell or 0
            waits[cell]=waits[cell] or {}
            waits[cell][id]=true
            waits_n=waits_n+1
          end
        end
      end
    end
  end
  for _,id in ipairs(lost) do
    local entry=requests.builds[id]
    local changed=entry.status=='changed_ghost'
    progress.construction_pending=progress.construction_pending-1
    leave_out(job,requests,id,entry,changed and 'its ghost was changed on the map' or nil,changed)
  end
  -- A link is made as soon as both its ends stand, not only when the whole plan closes: a station works while
  -- robots still wait on an unrelated rail.
  M.apply_links(requests)
  tell_repair(job,adopted,#lost)
  if lost[1] then
    local force=game.forces[requests.force]
    M.say_left_out(job,force and force.players or {},function(n)
      return n..(n==1 and ' part of the robot plans was' or ' parts of the robot plans were')
        ..' left out: '..(n==1 and 'its ghost is' or 'their ghosts are')..' gone and nothing was built.'
    end)
  end
  for _,entry in pairs(requests.removals) do
    -- Gone without a robot's mining callback (destroyed, or removed by a script): gone is what was asked.
    if not entry.entity.valid and not entry.mined_tick then entry.mined_tick=game.tick end
    if entry.mined_tick and not entry.entity.valid then
      progress.deconstruction_completed=progress.deconstruction_completed+1
      entry.status='mined'
    else
      progress.deconstruction_pending=progress.deconstruction_pending+1
      if entry.mark_owned==false then
        entry.status='foreign_demolition_mark'
        blocked=blocked or 'Fabric no longer owns the deconstruction mark for '..entry.id..'.'
      elseif not entry.entity.valid or (not entry.mined_tick and not entry.entity.to_be_deconstructed()) then
        entry.status='canceled_or_unproved'
        blocked=blocked or 'Exact deconstruction of '..entry.id..' was cancelled or could not be proved.'
      else
        availability(entry,true)
      end
    end
  end
  if waiting[1] then report_waiting(waiting) end
  -- The set of waiting parts per instance; its revision changes only when the set does.
  local same=true
  for cell,ids_now in pairs(waits) do
    local before=(requests.waiting or {})[cell]
    for id in pairs(ids_now) do if not (before and before[id]) then same=false;break end end
    if not same then break end
  end
  if same then
    local before_n=0
    for _,ids_before in pairs(requests.waiting or {}) do for _ in pairs(ids_before) do before_n=before_n+1 end end
    same=before_n==waits_n
  end
  if not same then requests.waits_rev=(requests.waits_rev or 0)+1 end
  requests.waiting=waits
  job.robot_progress=progress
  job.robot_conflict=blocked
  if blocked and not passive then error(blocked) end
  if progress.deconstruction_pending>0 then
    job.wait_reason='Awaiting deconstruction robots'
    job.wait_phase='awaiting_deconstruction'
    return false
  end
  if progress.construction_pending>0 then
    -- Which instance waits on how many parts, so the player knows where to look (its changes list names them).
    local where={}
    local cells=storage.fabric_snapshot and storage.fabric_snapshot.cells or {}
    for cell,ids_now in pairs(waits) do
      local n=0;for _ in pairs(ids_now) do n=n+1 end
      local named=cell~=0 and cells[cell] and cells[cell].name
      where[#where+1]={n=n,text=n..(n==1 and ' part' or ' parts')..' in '..(named or 'the land outside the instances')}
    end
    table.sort(where,function(a,b) return a.text<b.text end)
    local list={};for i,w in ipairs(where) do list[i]=w.text end
    job.wait_reason=waits_n>0 and ('Awaiting construction; robots wait for the spot of '..table.concat(list,', ')
      ..': see "Waits" under the instance\'s changes') or 'Awaiting construction robots and materials'
    job.wait_phase='awaiting_construction'
    return false
  end
  job.wait_reason=nil
  job.wait_phase=nil
  return true
end

-- The unit numbers an open plan of this cell has built (or placed as a ghost) and has removed. Until the plan
-- closes, the cell's baseline does not know them, so they would otherwise be listed as the player's patches.
function M.plan_units(work,cell)
  local built,removed,planned={},{},{}
  local requests=work and work.scopes[cell] and work.robot_build
  if not requests then return built,removed,planned end
  for id,entry in pairs(requests.builds) do
    if entry.cell==cell then
      planned[id]=true
      if entry.unit then built[entry.unit]=true end
      if entry.body and entry.body.valid and entry.body.unit_number then built[entry.body.unit_number]=true end
    end
  end
  for _,body in pairs(work.build_receipts[cell] or {}) do
    if body.valid and body.unit_number then built[body.unit_number]=true end
  end
  for unit,entry in pairs(requests.removals) do if entry.cell==cell then removed[unit]=true end end
  return built,removed,planned
end

-- What the robots would do first: the trees, rocks and cliffs a robot ghost was placed over are marked for
-- deconstruction (shift-paste); only those, under this ghost, are taken away.
local nature={tree=true,['simple-entity']=true,cliff=true,fish=true}
local function clear_marked_nature(ghost)
  for _,actual in ipairs(ghost.surface.find_entities_filtered{area=ghost.bounding_box,force='neutral',to_be_deconstructed=true}) do
    if actual.valid and nature[actual.type] then
      if actual.type=='cliff' then actual.destroy{do_cliff_correction=true} else actual.destroy{raise_destroy=true} end
    end
  end
end
-- The landfill a shift-paste ordered under a ghost over water: the ghost stands only once its ground does.
local function lay_ordered_ground(ghost)
  for _,tile in ipairs(ghost.surface.find_entities_filtered{area=ghost.bounding_box,type='tile-ghost',force=ghost.force}) do
    if tile.valid then tile.revive{raise_revive=true} end
  end
end

-- Sandbox only: fulfils every open request at once, in place of waiting for robots and materials, so that
-- the open plans can finish and the build mode can change. What cannot be built is left out (leave_out) and what
-- could not be removed stays where it is; switching Instant build on is never refused as a whole: one rail signal
-- that two references want on the same rail end kept Instance 6 of Max's save open for good, and Instant build
-- could not be switched on (fuzz, 2026-12-06). Returns how many requests were fulfilled and how many were left out.
function M.complete_instantly(work)
  local requests=work.robot_build
  local done,left=0,0
  work.instant_blocked=nil
  work.left_there=nil
  if not requests then return done,left end
  -- A plan whose ghost was removed by hand is blocked until its order is issued again.
  M.retry(work)
  -- Removals first: a new part often stands where an old one still is.
  for _,entry in pairs(requests.removals) do
    if not entry.entity.valid then
      entry.mined_tick=entry.mined_tick or game.tick -- already gone, whoever removed it
    elseif not (entry.mined_tick and not entry.entity.valid) then
      if entry.entity.valid then
        entry.mined_tick=game.tick
        entry.entity.destroy{raise_destroy=true}
        done=done+1
      else left=left+1 end
    end
  end
  -- Passes until nothing more stands: a plan is kept in no order, and an elevated rail revived before the rails it
  -- joins is refused, so one pass stopped Instant build on a rail that the next pass builds (sim, 2026-12-06).
  local pass,removals_left=0,left
  repeat
  pass=pass+1
  local before=done
  left=removals_left;work.instant_blocked=nil
  for _,entry in pairs(requests.builds) do
    if not (entry.body and not entry.ghost.valid) then
      if not entry.obsolete and not entry.conflict and not entry.ghost then order_build(requests,entry) end
      local body
      if not entry.obsolete and not entry.conflict and entry.ghost and entry.ghost.valid then
        clear_marked_nature(entry.ghost)
        lay_ordered_ground(entry.ghost)
        local _,revived=entry.ghost.revive{raise_revive=true}
        body=revived
      end
      if not body and entry.status=='foreign_occupant' then
        -- Exactly the wanted object already stands there (placed by hand): take it as built.
        local surface=game.surfaces[entry.surface]
        for _,entity in ipairs(surface and surface.find_entities_filtered{position=entry.position,radius=0.05} or {}) do
          -- No ghost was ever issued for it; the rest of the builder reads entry.ghost.valid and entry.unit.
          if shape(entry,entity) then body=entity;entry.ghost=entry.ghost or {valid=false};entry.unit=entry.unit or entity.unit_number;break end
        end
      end
      if body and body.valid then entry.body=body;entry.status='built';done=done+1 else left=left+1;work.instant_blocked=entry.id end
    end
  end
  -- A part on ground not generated yet is ordered again once the ground is there.
  for _,entry in pairs(requests.builds) do
    if entry.status=='awaiting_chart' then local surface=game.surfaces[entry.surface];if surface then surface.force_generate_chunk_requests() end;break end
  end
  until left==0 or (done==before and pass>1) or pass>=8
  -- What still does not stand is left out, and the plans close with the rest.
  left=0;work.instant_blocked=nil
  local ids={}
  for id in pairs(requests.builds) do ids[#ids+1]=id end
  table.sort(ids)
  for _,id in ipairs(ids) do
    local entry=requests.builds[id]
    if entry.obsolete then
      -- No longer wanted, and its removal was refused (it holds something): it stays where it is, Fabric's no more.
      if shape(entry,entry.body) then
        work.left_there=work.left_there or {}
        work.left_there[#work.left_there+1]={id=id,cause=entry.conflict}
      end
      retire_build(work,requests,id,entry)
    elseif not (entry.body and entry.ghost and not entry.ghost.valid and shape(entry,entry.body)) then
      leave_out(work,requests,id,entry,entry.conflict)
      left=left+1
    elseif entry.conflict then
      -- Built, but its settings could not be made the template's: it stays, and is left out as the template's own.
      leave_out(work,requests,id,entry,entry.conflict)
      left=left+1
    end
  end
  M.apply_links(requests)
  return done,left
end

function M.retry(job,cell)
  local requests=job.robot_build
  if not requests then return 0 end
  local requeued=0
  for id,entry in pairs(requests.builds) do
    if cell==nil or entry.cell==cell then
      if entry.obsolete then
        if remove_obsolete_body(job,entry) then
          retire_build(job,requests,id,entry)
          requeued=requeued+1
        end
      elseif entry.ghost and not entry.ghost.valid and not shape(entry,entry.body) then
        requests.ghost_units[entry.unit]=nil
        entry.ghost,entry.unit,entry.token,entry.body=nil,nil,nil,nil
        entry.conflict,entry.unproved_tick,entry.retry_tick=nil,nil,nil
        requeued=requeued+1
      end
    end
  end
  return requeued
end

function M.register(events,on_tick)
  events.on_event(defines.events.on_tick,on_tick or M.tick)
  events.on_event(defines.events.on_robot_built_entity,M.robot_built)
  events.on_event(defines.events.on_pre_build,M.player_pre)
  events.on_event(defines.events.on_built_entity,M.player_built)
  events.on_event({defines.events.on_marked_for_deconstruction,defines.events.on_cancelled_deconstruction},mark_changed)
  events.on_event({defines.events.on_player_mined_entity,defines.events.on_robot_mined_entity},M.mined)
end
return M
