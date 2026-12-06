-- Neighbour links: roboports of the base grid that join a new instance to a finished neighbour while robots build it.
--
-- Until an instance stands complete it cannot request its own material: its Universal request is still a ghost. The
-- player therefore marks, in the base grid template, up to four roboports as links, one per side of the square. They
-- stand in that template's editor as its own objects, but the World does not build them with the rest. When a new
-- instance is created while robots build, the one marked roboport that faces a neighbour whose robot network reaches
-- it is placed as a ghost; the neighbour's robots build it, its area joins both networks, and the neighbour's material builds the new
-- instance. Once every part of the instance stands, Fabric marks it for deconstruction and says so.
-- *"wenn ich eine neue Cell mache, dann bleibt eine Verbindung in irgendeine Richtung immer connected, solange bis das
-- Grid Template komplett gebaut ist und dann wird es automatisch deconstructed"* (Max, 2026-12-06), and on where it
-- stands: *"marked roboports in the grid template -> yes, no default spot"* (Max, 2026-12-06).
local S=require('__fabric-ui-playground__/snapshots')
local RobotBuilder=require('__fabric-ui-playground__/robot_builder')
local Floor=require('__fabric-ui-playground__/floor')
local M={}
local R
function M.bind(runtime) R=runtime end

M.SIDES={'north','east','south','west'}
local STEP={north={0,-1},east={1,0},south={0,1},west={-1,0}}

-- The side of the square a marked roboport serves is the side it lies toward, read from its position in the
-- template. A roboport on a diagonal of the square (or at its centre) lies toward two sides at once and is refused.
function M.side(position)
  local ax,ay=math.abs(position.x),math.abs(position.y)
  if ax==ay then return nil end
  if ay>ax then return position.y<0 and 'north' or 'south' end
  return position.x>0 and 'east' or 'west'
end
local function key(mark) return mark.name..'@'..mark.position.x..','..mark.position.y end
M.key=key

-- The marks are stored with Stitch (t.link_ports) and edited until then (t.link_draft; nil while unchanged).
function M.committed(t) return t.link_ports or {} end
function M.edited(t) return t.link_draft or t.link_ports or {} end
local function signature(list)
  local keys={};for _,m in ipairs(list or {}) do keys[#keys+1]=key(m) end
  table.sort(keys);return table.concat(keys,';')
end
function M.pending(t) return t.link_draft~=nil and signature(t.link_draft)~=signature(t.link_ports) end
function M.discard(t) t.link_draft=nil end
-- One change per mark set or taken off, in the template's change list.
function M.changes(t)
  local out={}
  if not M.pending(t) then return out end
  local old,new={},{}
  for _,m in ipairs(M.committed(t)) do old[key(m)]=m end
  for _,m in ipairs(t.link_draft) do new[key(m)]=m end
  for k,m in pairs(new) do if not old[k] then out[#out+1]={kind='Marked as link',link=key(m),after={name=m.name,position=S.copy(m.position)}} end end
  for k,m in pairs(old) do if not new[k] then out[#out+1]={kind='Link unmarked',link=key(m),before={name=m.name,position=S.copy(m.position)}} end end
  table.sort(out,function(a,b) return a.link<b.link end)
  return out
end
-- Takes one change back (its row's reset button).
function M.revert(t,change)
  local before=M.edited(t);local list={}
  for _,m in ipairs(M.edited(t)) do if key(m)~=change.link then list[#list+1]=m end end
  if change.kind=='Link unmarked' then for _,m in ipairs(M.committed(t)) do if key(m)==change.link then list[#list+1]=S.copy(m) end end end
  t.link_draft=list;t.review_cache=nil
  if not M.pending(t) then t.link_draft=nil end
  M.show(t,before)
end
-- Stitch: the edited marks are stored. A mark whose roboport no longer stands in the template is dropped, said.
function M.commit(player,t,own)
  local standing={}
  for _,e in ipairs(own.entities or {}) do standing[e.name..'@'..e.position.x..','..e.position.y]=true end
  local kept,dropped={},{}
  for _,m in ipairs(M.edited(t)) do if standing[key(m)] then kept[#kept+1]=m else dropped[#dropped+1]=m end end
  t.link_ports=kept;t.link_draft=nil
  for _,m in ipairs(dropped) do
    player.print('[Fabric] '..t.name..': the '..m.side..' link roboport at ('..m.position.x..', '..m.position.y
      ..') no longer stands there, so its mark is dropped. Mark the roboport again where it stands now.')
  end
end

-- What the World builds of a template: its snapshot without the marked roboports. Kept per template while its
-- snapshot and marks are the same, so the base grid is not copied on every read.
local stripped={}
function M.strip(t)
  local marks=t.link_ports
  if not marks or not marks[1] then return t.snapshot end
  local sig=signature(marks)
  local hit=stripped[t.id]
  if hit and hit.source==t.snapshot and hit.sig==sig and hit.count==#(t.snapshot.entities or {}) then return hit.snapshot end
  local drop={};for _,m in ipairs(marks) do drop[key(m)]=true end
  local copy=S.copy(t.snapshot);local kept,gone={},{}
  for _,e in ipairs(copy.entities or {}) do
    if drop[e.name..'@'..e.position.x..','..e.position.y] then gone[e.entity_number]=true else kept[#kept+1]=e end
  end
  copy.entities=kept
  local wires={}
  for _,w in ipairs(copy.wires or {}) do if not gone[w[1]] and not gone[w[3]] then wires[#wires+1]=w end end
  copy.wires=wires
  stripped[t.id]={source=t.snapshot,sig=sig,count=#(t.snapshot.entities or {}),snapshot=copy}
  return copy
end

-- The template editor: the player clicks a roboport of the template while "Mark a roboport as link" waits.
function M.pick(player,state)
  local t=state.parent_template;if not t then return end
  state.link_pick={template_id=t.id}
  pcall(function() player.create_local_flying_text{text='Click a roboport of '..t.name,create_at_cursor=true} end)
end
function M.cancel(state) state.link_pick=nil end
local function say(player,text)
  player.print(text)
  pcall(function() player.create_local_flying_text{text=text,create_at_cursor=true} end)
end
function M.select(player,state,entity,own_under)
  local pick=state.link_pick;if not pick then return false end
  local t=R.template(pick.template_id)
  if not (t and t.area) then state.link_pick=nil;return false end
  entity=own_under(t,entity)
  local sf=R.store().collection_surface
  if not entity or not entity.valid or (entity.type=='entity-ghost' and entity.force.name=='Fabric Preview') or entity.surface~=sf or not S.inside(entity.position,t.area.edit_bounds) then
    say(player,'Nothing of '..t.name..' stands there. Click a roboport of this template.');return false
  end
  if R.not_own(t)[S.entity_key(entity)] then say(player,'That belongs to a reference or the base grid. Click a roboport of '..t.name..' itself.');return false end
  local kind=entity.type=='entity-ghost' and entity.ghost_type or entity.type
  local name=entity.type=='entity-ghost' and entity.ghost_name or entity.name
  if kind~='roboport' then say(player,'That is not a roboport. Only a roboport can link two networks.');return false end
  local position={x=entity.position.x-t.area.center.x,y=entity.position.y-t.area.center.y}
  local side=M.side(position)
  if not side then
    say(player,'This roboport lies on a diagonal of the square, toward two sides at once. Place it nearer one side, then mark it.')
    return false
  end
  local mark={name=name,position=position,side=side}
  local list={}
  for _,m in ipairs(M.edited(t)) do
    if key(m)==key(mark) then state.link_pick=nil;player.opened=nil;return true end -- already marked: nothing to do
    if m.side==side then
      say(player,'The '..side..' side already has its link roboport at ('..m.position.x..', '..m.position.y..'). Unmark it first.')
      return false
    end
    list[#list+1]=S.copy(m)
  end
  list[#list+1]=mark
  t.link_draft=list;t.review_cache=nil
  if not M.pending(t) then t.link_draft=nil end
  state.link_pick=nil;player.opened=nil
  M.show(t)
  return true
end
function M.unmark(t,mark_key)
  local before=M.edited(t);local list={}
  for _,m in ipairs(M.edited(t)) do if key(m)~=mark_key then list[#list+1]=S.copy(m) end end
  t.link_draft=list;t.review_cache=nil
  if not M.pending(t) then t.link_draft=nil end
  M.show(t,before)
end
-- In the base grid's editor a marked roboport always stands as a ghost of the player's force: it is the template's
-- own (captured, stitched, clicked, mined like any own object), and the ghost says it is not built with the rest.
-- An unmarked one stands built again. *"im Grid Template sind die Links immer als Ghosts angezeigt"* (Max, 2026-12-06)
-- The swap makes a new object on the spot; the editor's change list knows objects by identity, so the one read when
-- the template was opened is carried over to it (else the change list shows the roboport deleted and added).
local function observed(area,m,entity)
  if not (entity and entity.valid and area.review_observed and area.review_baseline) then return end
  for _,e in ipairs(area.review_baseline.entities or {}) do
    if e.name==m.name and e.position.x==m.position.x and e.position.y==m.position.y then area.review_observed[e.entity_number]=S.observe(entity) end
  end
end
function M.show(t,before)
  local area=t and t.area;if not (area and t.is_origin) then return end
  local sf=R.store().collection_surface
  local marked,all={},{}
  for _,m in ipairs(M.edited(t)) do marked[key(m)]=true;all[key(m)]=m end
  for _,m in ipairs(M.committed(t)) do all[key(m)]=m end
  for _,m in ipairs(t.link_draft or {}) do all[key(m)]=m end
  for _,m in ipairs(before or {}) do all[key(m)]=m end
  for k,m in pairs(all) do
    local p={x=area.center.x+m.position.x,y=area.center.y+m.position.y}
    -- One object on the spot, never a stack: a ghost while marked, built while not.
    local ghosts,built={},{}
    for _,e in ipairs(sf.find_entities_filtered{position=p}) do
      if e.valid and e.force.name~='Fabric Preview' and e.position.x==p.x and e.position.y==p.y then
        if e.type=='entity-ghost' and e.ghost_name==m.name then ghosts[#ghosts+1]=e elseif e.name==m.name then built[#built+1]=e end
      end
    end
    if marked[k] then
      local force,direction
      for _,e in ipairs(built) do force,direction=e.force,e.direction;e.destroy() end
      for i=2,#ghosts do ghosts[i].destroy() end
      if not ghosts[1] and force then observed(area,m,sf.create_entity{name='entity-ghost',inner_name=m.name,position=p,force=force,direction=direction}) end
    else
      for i=(built[1] and 1 or 2),#ghosts do ghosts[i].destroy() end
      if not built[1] and ghosts[1] then local _,entity=ghosts[1].revive();observed(area,m,entity) end
    end
  end
end

-- The World.
local function db() return storage.fabric_snapshot end
-- An instance is finished when its robot plan is closed and its floor laid: every part of it stands, and the
-- grid's floor (floor.lua) is down. This decides when its own link retires; it does not decide which neighbour may
-- build the link (see `network` below). The floor is ordered only after the parts and a few hundred tiles at a time
-- (floor.lua), so the link stays through it: the robots and the concrete that lay it come over the link, as they
-- came for the parts, and the new square's own network may hold no robots of its own when the link goes.
function M.finished(cell)
  return Floor.parts_stand(cell) and not Floor.waiting(db(),cell)
end
-- A placed link roboport is Fabric's own record: never read as part of a square (not a change, not "Placed by hand",
-- never stitched into a template). S.capture asks this for every object it reads.
local function spot_key(surface_index,p) return surface_index..':'..p.x..','..p.y end
function M.foreign(entity)
  local spots=db() and db().link_spots
  if not spots or not next(spots) then return false end
  local id=spots[spot_key(entity.surface.index,entity.position)]
  if not id then return false end
  local link=db().links and db().links[id]
  local name=entity.type=='entity-ghost' and entity.ghost_name or entity.name
  return link~=nil and link.name==name
end
S.foreign=M.foreign

-- A new instance in robot mode asks for its link; it is placed once its robot plan has started (M.tick).
function M.created(player,cell)
  local store=db()
  if store.build_mode~='robots' then return end
  store.links=store.links or {}
  local old=store.links[cell.id]
  -- One link per instance, ever: never a second one. An entry of another instance under the same id (one deleted
  -- before) does not count.
  if old and old.center and old.center.x==cell.center.x and old.center.y==cell.center.y then return end
  store.links[cell.id]={state='wanted',player=player.index,center={x=cell.center.x,y=cell.center.y}}
end
local function tell(link,text)
  local player=link.player and game.get_player(link.player)
  if player then player.print(text) else game.print(text) end
end
local function gps(store,p) return '[gps='..p.x..','..p.y..','..store.world_surface.name..']' end
local ignored={resource=true,['item-entity']=true,character=true,['construction-robot']=true,['logistic-robot']=true,
  corpse=true,['rail-remnants']=true,fire=true,explosion=true,smoke=true,['smoke-with-trigger']=true,
  ['particle-source']=true,projectile=true,beam=true,stream=true,sticker=true,['speech-bubble']=true,['highlight-box']=true,
  ['tile-ghost']=true}
local nature={tree=true,['simple-entity']=true,cliff=true,fish=true}
local function neighbour_at(store,cell,side)
  local step=STEP[side]
  local x,y=cell.center.x+step[1]*store.world_width,cell.center.y+step[2]*store.world_height
  for _,other in ipairs(store.cells) do
    if other~=cell and other.center.x==x and other.center.y==y then return other end
  end
end
-- A neighbour can build the link when a robot network of its own reaches the link's spot: a roboport standing in its
-- square, in a network with construction robots whose construction area covers the spot. Its robot plan need not be
-- closed: a plan that waits on a few parts (or on a robot order the game cancelled) leaves that network working. Asking
-- for a closed plan refused every neighbour in Max's save, where every plan waited on two or three inserters.
local function network(store,neighbor,p,force)
  for _,net in ipairs(store.world_surface.find_logistic_networks_by_construction_area(p,force)) do
    if net.valid and net.all_construction_robots>0 then
      for _,c in ipairs(net.cells) do
        local o=c.owner
        if o and o.valid and S.inside(o.position,neighbor.bounds) and not M.foreign(o) then return true end
      end
    end
  end
  return false
end
-- An instance whose own roboports already stand in one network with a neighbour's needs no link: that neighbour's
-- robots reach it already (Instance 6 in Max's save, rendered before the marks were set).
local function joined(store,cell,force)
  for _,port in ipairs(store.world_surface.find_entities_filtered{area=cell.bounds,type='roboport',force=force}) do
    local net=port.valid and not M.foreign(port) and port.logistic_network
    if net and net.all_construction_robots>0 then
      for _,c in ipairs(net.cells) do
        local o=c.owner
        if o and o.valid and not S.inside(o.position,cell.bounds) and not M.foreign(o) then
          for _,side in ipairs(M.SIDES) do
            local neighbor=neighbour_at(store,cell,side)
            if neighbor and S.inside(o.position,neighbor.bounds) then return true end
          end
        end
      end
    end
  end
  return false
end
-- Why the link cannot be placed yet, said once per reason; the link keeps waiting and is tried again every second
-- until it stands or the instance does.
local function wait(link,reason,text)
  link.reason=text
  if link.told==reason then return end
  link.told=reason
  tell(link,text)
end
-- Places the link at one candidate's spot. Returns true when done (placed, or the roboport already stands there),
-- else the reason and the sentence that says it.
local function put(store,cell,link,choice,sf,force)
  local mark,neighbor,p=choice.mark,choice.neighbor,choice.p
  local box=prototypes.entity[mark.name].collision_box
  local area={left_top={x=p.x+box.left_top.x,y=p.y+box.left_top.y},right_bottom={x=p.x+box.right_bottom.x,y=p.y+box.right_bottom.y}}
  local clear={}
  for _,e in ipairs(sf.find_entities_filtered{area=area}) do
    if e.valid and not ignored[e.type] and not (e.type=='entity-ghost' and e.force.name=='Fabric Preview') then
      if e.force.name=='neutral' and nature[e.type] or force.is_enemy(e.force) then clear[#clear+1]=e
      elseif e.force==force and e.position.x==p.x and e.position.y==p.y and not M.foreign(e)
        and (e.name==mark.name or (e.type=='entity-ghost' and e.ghost_name==mark.name)) then
        -- The roboport already stands there (an instance rendered before the mark was set): it links already.
        link.state='gone';link.reason=nil
        return true
      else
        local what=e.type=='entity-ghost' and (e.ghost_name..' (ghost)') or e.name
        return false,'taken:'..choice.side..':'..what,'[Fabric] '..cell.name..' has no link roboport yet: the spot of the '..choice.side..' link roboport at '
          ..gps(store,p)..' is taken by '..what..'. Nothing was removed for it; Fabric places it once the spot is free.'
      end
    end
  end
  if sf.count_tiles_filtered{area=area,collision_mask='water_tile'}>0 then
    return false,'water:'..choice.side,'[Fabric] '..cell.name..' has no link roboport: the spot of the '..choice.side..' link roboport at '..gps(store,p)..' is water.'
  end
  for _,e in ipairs(clear) do if e.valid then e.order_deconstruction(force) end end
  -- Raised, so that other mods (a ghost scanner that passes the network's wants on to the trains) learn of it at once.
  if not sf.create_entity{name='entity-ghost',inner_name=mark.name,position=p,force=force,raise_built=true} then
    return false,'refused:'..choice.side,'[Fabric] '..cell.name..' has no link roboport yet: the game refused it at '..gps(store,p)..'.'
  end
  link.state='placed';link.name=mark.name;link.position=p;link.side=choice.side;link.neighbor=neighbor.id;link.reason=nil
  store.link_spots=store.link_spots or {}
  store.link_spots[spot_key(sf.index,p)]=cell.id
  tell(link,'[Fabric] '..cell.name..' is built with material from '..neighbor.name..': a link roboport stands as a ghost at '..gps(store,p)
    ..'. Fabric removes it once '..cell.name..' stands complete.')
  return true
end
local function place(store,cell,link)
  local origin=R.template(store.world_origin)
  local grid=origin and origin.name or 'the base grid'
  local base;for _,ref in ipairs(cell.items) do if ref.origin then base=ref end end
  local sf=store.world_surface;local force=game.forces[store.force_index or 'player']
  if joined(store,cell,force) then link.state='gone';link.reason=nil;return end
  -- Every mark, turned with the instance's base grid; the first whose neighbour's network reaches its spot is chosen.
  local candidates,marked,unreached={},{},{}
  for _,m in ipairs(origin and M.committed(origin) or {}) do
    local rel=S.point(m.position,base or {})
    local side=M.side(rel)
    if side and not marked[side] then
      marked[side]=true
      local neighbor=neighbour_at(store,cell,side)
      local p={x=cell.center.x+rel.x,y=cell.center.y+rel.y}
      if neighbor then
        if network(store,neighbor,p,force) then candidates[#candidates+1]={side=side,mark=m,neighbor=neighbor,p=p}
        else unreached[#unreached+1]=neighbor.name..' ('..side..')' end
      end
    end
  end
  if not candidates[1] then
    local beside={}
    for _,side in ipairs(M.SIDES) do
      local neighbor=neighbour_at(store,cell,side)
      if neighbor and not marked[side] then beside[#beside+1]=side end
    end
    if unreached[1] then
      wait(link,'unreached:'..table.concat(unreached,','),'[Fabric] '..cell.name..' has no link roboport yet: the robot network of '
        ..table.concat(unreached,' or ')..' does not reach the marked link spot yet. Fabric places it as soon as one does.')
    elseif beside[1] then
      wait(link,'unmarked:'..table.concat(beside,','),'[Fabric] '..cell.name..' has no link roboport yet: '..grid..' has no roboport marked as link toward '
        ..table.concat(beside,' or ')..', where '..(#beside==1 and 'its neighbour lies' or 'its neighbours lie')
        ..'. Open '..grid..', click "Mark a roboport as link" under "Neighbour links", click a roboport on that side and Stitch; Fabric places it then.')
    else
      wait(link,'alone','[Fabric] '..cell.name..' has no link roboport yet: no instance stands beside it whose robots could build one.')
    end
    return
  end
  -- The first candidate whose spot is free is placed; while none is, the first one's obstacle is said.
  local first
  for _,choice in ipairs(candidates) do
    local done,reason,text=put(store,cell,link,choice,sf,force)
    if done then return end
    first=first or {reason,text}
  end
  wait(link,first[1],first[2])
end
local function standing(store,link)
  local sf=store.world_surface
  for _,e in ipairs(sf.find_entities_filtered{position=link.position,force=game.forces[store.force_index or 'player']}) do
    if e.valid and e.position.x==link.position.x and e.position.y==link.position.y
      and (e.name==link.name or (e.type=='entity-ghost' and e.ghost_name==link.name)) then return e end
  end
end
local function retire(store,cell,link)
  link.state='done'
  local e=standing(store,link)
  if not e then return end -- the player removed it: nothing to say and nothing to put back
  if e.type=='entity-ghost' then
    e.destroy()
    tell(link,'[Fabric] '..cell.name..' stands complete: its link roboport at '..gps(store,link.position)..' was never built and is removed.')
  else
    e.order_deconstruction(game.forces[store.force_index or 'player'])
    tell(link,'[Fabric] '..cell.name..' stands complete and requests on its own: its link roboport at '..gps(store,link.position)..' is marked for deconstruction.')
  end
end
-- The instance's status while its link stands: the direction and the neighbour it is linked to.
function M.status(cell)
  local store=db();local link=cell and store and store.links and store.links[cell.id]
  if link and link.state=='wanted' and link.reason then
    return 'No link roboport yet',link.reason:gsub('^%[Fabric%] ','')
  end
  if not (link and link.state=='placed' and standing(store,link)) then return nil end
  local neighbor=store.cells[link.neighbor]
  return 'Linked '..link.side..' to '..(neighbor and neighbor.name or 'a neighbour')..' until built',
    'A link roboport at ('..link.position.x..', '..link.position.y..') joins this instance to the network of '..(neighbor and neighbor.name or 'its neighbour')
    ..', whose material builds it. Fabric marks it for deconstruction once every part of this instance stands. An instance has one link at most.'
end
-- Saves from before a link waited for a neighbour's network: an instance whose robot plan never closed and that has no
-- link record asks for one once (a link refused then was forgotten, so the instance could never get one).
local function repair(store)
  if store.links_rev==1 then return end
  store.links_rev=1
  store.links=store.links or {}
  local work=RobotBuilder.work()
  if store.build_mode~='robots' or not (work and work.scopes) then return end
  for _,cell in ipairs(store.cells) do
    if cell and not store.links[cell.id] and cell.baseline==nil and work.scopes[cell.id] then store.links[cell.id]={state='wanted',center={x=cell.center.x,y=cell.center.y}} end
  end
end
-- Every second from the robot tick: place what was asked for once the plan has started (and a neighbour's network
-- reaches it), retire once the plan is closed. An entry is kept after its link is gone: one link per instance, ever.
function M.tick()
  local store=db()
  if not store or storage.fabric_job then return end
  repair(store)
  if not store.links or not next(store.links) then return end
  for id,link in pairs(store.links) do
    local cell=store.cells[id]
    if not cell then
      store.links[id]=nil
    elseif link.state=='wanted' then
      local work=RobotBuilder.work()
      if store.build_mode~='robots' or M.finished(cell) then link.state='gone';link.reason=nil -- built without it
      elseif work and work.scopes and work.scopes[id] then place(store,cell,link) end
    elseif link.state=='placed' then
      if M.finished(cell) then retire(store,cell,link) end
    elseif link.state=='done' then
      if not standing(store,link) then
        if store.link_spots then store.link_spots[spot_key(store.world_surface.index,link.position)]=nil end
        link.state='gone'
      end
    elseif link.state~='gone' then
      link.state='gone'
    end
  end
end
return M
