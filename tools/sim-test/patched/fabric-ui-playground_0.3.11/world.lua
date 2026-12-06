local R=require('__fabric-ui-playground__/runtime')
local S=require('__fabric-ui-playground__/snapshots')
local G=require('__fabric-ui-playground__/ghosts')
local Preview=require('__fabric-ui-playground__/world_preview')
-- Hover feedback and camera focus for real template references.
local M={styles={"Border", "Soft fill", "Border + fill", "Group area", "Pulsing soft fill", "Markers"}}
local function clear_preview_objects(entries)
  for _,entry in ipairs(entries or {}) do
    if entry.object.valid then entry.object.destroy() end
  end
end
function M.clear(state)
  G.clear(state.preview_ghosts) -- shared with other drawers: never destroy a preview ghost directly
  state.preview_ghosts=nil
  clear_preview_objects(state.slot_preview_objects)
  clear_preview_objects(state.placement_preview_objects)
  state.slot_preview_objects=nil
  state.slot_preview_mode=nil
  state.placement_preview_objects=nil
  state.placement_preview_mode=nil
  state.placement_edit_preview=nil
  -- Remove persistent baseline ghosts from the earlier prototype on reload.
  local demo=state.world_demo
  for _,fixture in pairs(demo and demo.override_examples or {}) do
    for _,key in ipairs({"old","before","deleted"}) do
      local entity=fixture[key]
      if entity and entity.valid then entity.destroy() end
      fixture[key]=nil
    end
  end
  for _, object in pairs(state.highlight_objects or {}) do
    if object.valid then object.destroy() end
  end
  state.highlight_objects=nil
  state.highlight_fills=nil
  state.highlight_id=nil
  state.hover_element=nil
  if state.parent_template then R.preview_conflicts(state.parent_template) end -- the marks follow what is shown
end
function M.sync_previews(player,state)
  state.slot_preview_mode=Preview.sync(player,state.slot_preview_objects,state.slot_preview_mode)
  state.placement_preview_mode=Preview.sync(player,state.placement_preview_objects,state.placement_preview_mode)
end
function M.draw_placement_preview(player,state,snapshot,center)
  state.placement_preview_objects={}
  state.placement_preview_mode=Preview.mode(player)
  Preview.draw(player,state.placement_preview_objects,state.placement_preview_mode,snapshot,center)
end
local function tint(alpha) return {r=0.2*alpha,g=0.9*alpha,b=alpha,a=alpha} end
function M.highlight(player,state,id)
  if state.highlight_id==id then return end
  M.clear(state)
  local demo=state.world_demo
  local group=demo and demo.groups[id]
  if id<0 and state.camera_area then
    group={entities={}}
    for _,ref in ipairs(state.camera_area.items) do if ref.neighbor then
      for _,entity in ipairs((demo.groups[ref.id] or {}).entities or {}) do group.entities[#group.entities+1]=entity end
    end end
  end
  if not group or not demo.surface.valid or player.surface.index~=demo.surface.index then return end
  local ref=id<0 and state.camera_area and R.neighbor_group(state.camera_area) or nil
  for _,item in ipairs(state.items or {}) do if item.id==id then ref=item;break end end
  if ref then
    local center,snapshot
    if state.workspace=='world' and state.camera_area then
      center=state.camera_area.center;snapshot=R.reference_snapshot(state.camera_area,ref)
    elseif state.parent_template and ref.template_id and R.reference_display(state.parent_template,ref)=='ghost' then -- hidden means hidden, also under the pointer; a built one needs no ghosts
      center=state.parent_template.area.center;snapshot=S.transform(R.flatten(ref.template_id,ref.slot_assignments),ref)
    end
    if snapshot then state.preview_ghosts=G.show(demo.surface,snapshot,center,function(e) return not S.find(demo.surface,e,center) end) end
  end
  state.highlight_id=id
  state.highlight_objects={}
  state.highlight_fills={}
  local mode=state.highlight_style or 5
  local function rectangle(left_top,right_bottom,filled)
    local object=rendering.draw_rectangle{
      color=filled and tint(0.18) or tint(1),width=3,filled=filled,
      left_top=left_top,right_bottom=right_bottom,surface=demo.surface,
      players={player.index},draw_on_ground=false,
    }
    state.highlight_objects[#state.highlight_objects+1]=object
    if filled then state.highlight_fills[#state.highlight_fills+1]=object end
  end
  local bounds
  for _, entity in ipairs(group.entities) do
    if entity.valid then
      local box=entity.prototype.selection_box
      local left={entity=entity,offset=box.left_top}
      local right={entity=entity,offset=box.right_bottom}
      if mode==4 then
        local b=entity.bounding_box
        if not bounds then bounds={left_top={x=b.left_top.x,y=b.left_top.y},right_bottom={x=b.right_bottom.x,y=b.right_bottom.y}}
        else
          bounds.left_top.x=math.min(bounds.left_top.x,b.left_top.x)
          bounds.left_top.y=math.min(bounds.left_top.y,b.left_top.y)
          bounds.right_bottom.x=math.max(bounds.right_bottom.x,b.right_bottom.x)
          bounds.right_bottom.y=math.max(bounds.right_bottom.y,b.right_bottom.y)
        end
      elseif mode==6 then
        state.highlight_objects[#state.highlight_objects+1]=rendering.draw_text{
          text="▼",surface=entity.surface,target={entity=entity,offset={0,box.left_top.y-0.8}},
          color=tint(1),scale=2,alignment="center",players={player.index},
        }
      else
        if mode==2 or mode==3 or mode==5 then rectangle(left,right,true) end
        if mode==1 or mode==3 then rectangle(left,right,false) end
      end
    end
  end
  if bounds then
    rectangle(bounds.left_top,bounds.right_bottom,true)
    rectangle(bounds.left_top,bounds.right_bottom,false)
  end
end
function M.set_style(player,state,index)
  if not M.styles[index] then return end
  local id=state.highlight_id
  M.clear(state)
  state.highlight_style=index
  if id then M.highlight(player,state,id) end
end
function M.tick(state,tick)
  if (state.highlight_style or 5)~=5 then return end
  local alpha=0.10+0.18*(0.5+0.5*math.sin(tick*math.pi/45))
  for _, object in ipairs(state.highlight_fills or {}) do
    if object.valid then object.color=tint(alpha) end
  end
end
function M.focus_position(player,surface,position)
  if player.controller_type==defines.controllers.editor or player.controller_type==defines.controllers.god then
    player.teleport(position,surface)
  else
    player.set_controller{type=defines.controllers.remote,position=position,surface=surface}
  end
end
-- A "Go there" button always answers: the spot is ringed for two seconds, and when the view already stands on it
-- the chat says so. A second click on the same row moved nothing and said nothing (fuzz).
function M.go_there(player,surface,position)
  local here=player.surface==surface and math.abs(player.position.x-position.x)<0.5 and math.abs(player.position.y-position.y)<0.5
  rendering.draw_circle{color={1,0.63,0.1},radius=1.5,width=3,filled=false,target=position,surface=surface,players={player},time_to_live=120}
  if here then player.print('[Fabric] Already there: the spot is in the middle of the screen, ringed in orange.');return end
  M.focus_position(player,surface,position)
end
-- A row click always answers too: the reference is outlined for two seconds, and when the view already stands on
-- it the chat says so. A second click on the same row moved nothing and said nothing (fuzz, seed 30).
local function locate(player,surface,box,name)
  local center={x=(box[1].x+box[2].x)/2,y=(box[1].y+box[2].y)/2}
  rendering.draw_rectangle{color={1,0.63,0.1},width=3,filled=false,left_top=box[1],right_bottom=box[2],surface=surface,
    players={player},time_to_live=120}
  if player.surface==surface and math.abs(player.position.x-center.x)<0.5 and math.abs(player.position.y-center.y)<0.5 then
    player.print('[Fabric] Already there: '..(name or 'this reference')..' is in the middle of the screen, outlined in orange.')
    return
  end
  M.focus_position(player,surface,center)
end
function M.focus(player,state,id)
  local demo=state.world_demo
  local group=demo and demo.groups[id]
  if id<0 and state.camera_area then
    group={entities={}}
    for _,ref in ipairs(state.camera_area.items) do if ref.neighbor then
      for _,entity in ipairs((demo.groups[ref.id] or {}).entities or {}) do group.entities[#group.entities+1]=entity end
    end end
  end
  if state.parent_template and demo and demo.surface.valid then
    for _,ref in ipairs(state.items or {}) do
      if ref.id==id and ref.preview_only then
        local snapshot=S.transform(R.flatten(ref.template_id,ref.slot_assignments),ref)
        local bounds=S.bounds(snapshot);local origin=state.parent_template.area.center
        locate(player,demo.surface,{{x=origin.x+bounds.left_top.x,y=origin.y+bounds.left_top.y},
          {x=origin.x+bounds.right_bottom.x,y=origin.y+bounds.right_bottom.y}},ref.name)
        M.highlight(player,state,id)
        return true
      end
    end
  end
  if not group or not demo.surface.valid then
    player.print("This reference has no buildings to locate.")
    return false
  end
  local x1,y1,x2,y2
  for _,entity in ipairs(group.entities) do
    if entity.valid then
      local b=entity.bounding_box
      x1=math.min(x1 or b.left_top.x,b.left_top.x)
      y1=math.min(y1 or b.left_top.y,b.left_top.y)
      x2=math.max(x2 or b.right_bottom.x,b.right_bottom.x)
      y2=math.max(y2 or b.right_bottom.y,b.right_bottom.y)
    end
  end
  if not x1 then player.print("This reference has no remaining buildings to locate."); return false end
  local name
  for _,ref in ipairs(state.items or {}) do if ref.id==id then name=ref.name end end
  locate(player,demo.surface,{{x=x1,y=y1},{x=x2,y=y2}},name)
  M.highlight(player,state,id)
  return true
end
return M
