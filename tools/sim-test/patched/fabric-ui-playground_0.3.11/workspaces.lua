local R=require('__fabric-ui-playground__/runtime')
local S=require('__fabric-ui-playground__/snapshots')
local world=require('__fabric-ui-playground__/world')
local M={}
function M.init(state) state.workspace=state.workspace or 'world' end

local function view(player, db, position, surface)
  if db.attached then
    player.set_controller{type=defines.controllers.remote,position=position,surface=surface}
  else
    player.teleport(position,surface)
  end
end
function M.attach(player,state)
  local db=R.ensure(player)
  if not state.snapshot_schema then
    local old=state.contexts
    state.contexts={world={world_demo={surface=db.world_surface,groups={},world_areas=db.cells}},
      collection={catalog=R.catalog(),categories=db.categories,world_demo={surface=db.collection_surface,areas={},groups={}}}}
    state.workspace='world';state.snapshot_schema=1;state.items={};state.next_id=db.next_ref
    state.parent_template=nil;state.camera_area=nil;state.override_selected=nil;state.editing_id=nil
    if not db.attached then player.teleport(db.cells[1] and db.cells[1].center or {0,0},db.world_surface) end
    -- Remove only the prior disposable prototype surfaces, never unrelated saves.
    for _,context in pairs(old or {}) do
      local sf=context.world_demo and context.world_demo.surface
      if sf and sf.valid and sf~=db.world_surface and sf~=db.collection_surface then
        local occupied=false
        for _,p in pairs(game.players) do if p.surface==sf then occupied=true end end
        if not occupied then game.delete_surface(sf) end
      end
    end
  end
  state.contexts.collection.catalog=R.catalog()
  return db
end
function M.select_camera(player,state)
  local db=M.attach(player,state)
  local old_template,old_area=state.parent_template,state.camera_area
  if player.surface==db.collection_surface then state.workspace='collection'
  elseif player.surface==db.world_surface then state.workspace='world'
  else
    if db.attached then state.camera_area=nil;state.parent_template=nil;state.items={} end
    return false
  end
  state.parent_template=nil;state.camera_area=nil
  if state.workspace=='collection' then
    local areas={}
    for _,t in ipairs(R.catalog()) do
      if t.area then
        areas[#areas+1]=t.area
        if S.inside(player.position,t.area.edit_bounds) then state.parent_template=t end
      end
    end
    state.world_demo=state.contexts.collection.world_demo;state.world_demo.areas=areas
    local t=state.parent_template
    state.items=t and t.children or {}
    state.world_demo.groups=t and t.area.groups or {}
    for _,area in ipairs(areas) do area.border.color=area.template==t and {0.2,0.9,1} or {0.5,0.5,0.5} end
  else
    state.world_camera_mode=true
    -- Where the player looks in the World is remembered all the time, not only when the top bar's buttons are
    -- used: an Edit button leaves the World too, and "World" brought him to the first instance, zoomed out.
    local ok,zoom=pcall(function() return player.zoom end)
    state.contexts.world.camera={x=player.position.x,y=player.position.y};state.contexts.world.zoom=ok and zoom or nil
    state.world_demo=state.contexts.world.world_demo
    for _,cell in ipairs(db.cells) do if S.inside(player.position,cell.bounds) then state.camera_area=cell end end
    local cell=state.camera_area
    state.items=cell and cell.items or {}
    state.world_demo.groups=cell and cell.groups or {}
    for _,c in ipairs(db.cells) do c.border.color=c==cell and {0.2,0.9,1} or {0.5,0.5,0.5} end
  end
  for _,ref in ipairs(state.items) do
    ref.name=R.ref_name(ref)
    if not ref.neighbor then ref.icon=R.template(ref.template_id).icon end
  end
  state.next_id=db.next_ref
  state.contexts[state.workspace].items=state.items
  if old_template~=state.parent_template or old_area~=state.camera_area then
    if old_template and old_template.area then for _,g in ipairs(old_template.area.underlay or {}) do if g.valid then g.destroy() end end;old_template.area.underlay={} end
    if state.parent_template then R.underlay(player,state.parent_template);state.template_dirty=true end
    world.clear(state);state.override_selected=nil;state.editing_id=nil;state.reviewing_parent=nil;state.drag=nil;state.pending_order=nil
    return true
  end
  return false
end
function M.switch(player,state,key)
  local db=M.attach(player,state);world.clear(state)
  if state.world_demo then
    local surface=state.workspace=='world' and db.world_surface or db.collection_surface
    -- Only where the player really is: state.workspace may still name the workspace he just left.
    if player.surface==surface then state.contexts[state.workspace].camera={x=player.position.x,y=player.position.y} end
  end
  state.workspace=key
  if key=='collection' then
    local t=R.template(1);local area=R.ensure_area(player,t)
    view(player,db,state.contexts.collection.camera or area.center,db.collection_surface)
  else
    local center=state.contexts.world.camera or (db.cells[1] and db.cells[1].center)
      or (player.physical_surface==db.world_surface and player.physical_position)
      or player.force.get_spawn_position(db.world_surface)
    view(player,db,center,db.world_surface)
  end
  player.zoom=key=='world' and state.contexts.world.zoom or 0.35
  if key=='collection' then -- back on a template that was left zoomed: keep its zoom
    local at=player.position
    for _,seen in pairs(state.template_views or {}) do
      if seen.zoom and math.abs(seen.x-at.x)<0.5 and math.abs(seen.y-at.y)<0.5 then player.zoom=seen.zoom end
    end
  end
  M.select_camera(player,state)
end
function M.categories(state) return R.store().categories end
function M.catalog(player,state) M.attach(player,state);return R.catalog() end
function M.source_template(player,state,item) return item.template_id and R.template(item.template_id) end
function M.focus_template(player,state,id)
  local db=M.attach(player,state);local t=assert(R.template(id));local area=R.ensure_area(player,t)
  -- Templates worked on in this session stay as tabs in the top bar, newest last, at most six.
  state.open_templates=state.open_templates or {}
  local known=false;for _,open in ipairs(state.open_templates) do if open==id then known=true end end
  if not known then state.open_templates[#state.open_templates+1]=id;if #state.open_templates>6 then table.remove(state.open_templates,1) end end
  world.clear(state)
  -- Come back to where this template was last looked at, and how closely (navigation.instance_status records it).
  local seen=state.template_views and state.template_views[id];local b=area.edit_bounds
  if seen and b and seen.x>=b.left_top.x and seen.x<=b.right_bottom.x and seen.y>=b.left_top.y and seen.y<=b.right_bottom.y then
    view(player,db,{x=seen.x,y=seen.y},db.collection_surface);player.zoom=seen.zoom or 0.35
  else
    view(player,db,area.center,db.collection_surface);player.zoom=0.35
  end
  M.select_camera(player,state);return true
end
function M.create_template(player,state,name,options)
  options=options or {};options.name=name
  local t=R.create(player,options);M.focus_template(player,state,t.id);return t
end
function M.sync(player,state)
  local before=state.workspace;M.select_camera(player,state);return before~=state.workspace
end
return M
