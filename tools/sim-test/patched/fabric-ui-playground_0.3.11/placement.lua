local runtime=require("__fabric-ui-playground__/runtime")
local snapshots=require("__fabric-ui-playground__/snapshots")
local world_areas=require("__fabric-ui-playground__/world_areas")
-- Shared add/reference dialog using native blueprint placement.
local components=require("__fabric-ui-playground__/components")
local workspaces=require("__fabric-ui-playground__/workspaces")
local ghosts=require('__fabric-ui-playground__/ghosts')
local world=require('__fabric-ui-playground__/world')
local M={name="fabric_ui_add_template",tool="blueprint",rotated_tool="fabric-ui-place",draft_id=-1000000}
local restricted_types={['rail-signal']=true,['rail-chain-signal']=true,['train-stop']=true}
local rotations={0,4,8,12}
local mirror_reason='Templates with rail signals or train stops use rotation-only placement.'

local function robot_world(player,draft,db)
  return draft and not draft.parent and db and db.build_mode=='robots' and player.surface==db.world_surface
end

local function camera_matches(player,view)
  local position=player.position
  return player.surface==view.surface and player.controller_type==view.controller
    and math.abs(position.x-view.focus.x)<.15 and math.abs(position.y-view.focus.y)<.15
    and math.abs(player.zoom-view.focus_zoom)<.001
end

local function restore_camera(player,draft)
  local view=draft and draft.preview_view
  if not view then return end
  draft.preview_view=nil
  if camera_matches(player,view) then
    world.focus_position(player,view.surface,view.position)
    player.zoom=view.zoom
  end
end

local function frame_camera(player,draft,snapshot,center)
  local entities=snapshot.entities or {}
  local display=player.display_resolution
  if #entities==0 or display.width<1 or display.height<1 or player.zoom<=0 then return end
  local view=draft.preview_view
  if view and not camera_matches(player,view) then
    -- The player took over the camera while the preview was visible.
    draft.preview_view=nil
    return
  end
  local left,top,right,bottom=math.huge,math.huge,-math.huge,-math.huge
  for _,entity in ipairs(entities) do
    local x,y=center.x+entity.position.x,center.y+entity.position.y
    local box=prototypes.entity[entity.name].selection_box
    local radius=math.max(math.abs(box.left_top.x),math.abs(box.left_top.y),
      math.abs(box.right_bottom.x),math.abs(box.right_bottom.y))+.5
    left,top=math.min(left,x-radius),math.min(top,y-radius)
    right,bottom=math.max(right,x+radius),math.max(bottom,y+radius)
  end
  local position,zoom=player.position,player.zoom
  -- Reserve the edges for game controls and the right-aligned picker. The
  -- Retina tile scale also gives a safe estimate on standard-density screens.
  local width,height=display.width*.56,display.height*.63
  local pixels_per_tile=64*zoom
  local half_width,half_height=width/(2*pixels_per_tile),height/(2*pixels_per_tile)
  if left>=position.x-half_width and right<=position.x+half_width
    and top>=position.y-half_height and bottom<=position.y+half_height then return end
  local bounds=draft.cell.bounds
  local destination={
    x=math.max(bounds.left_top.x+.5,math.min(bounds.right_bottom.x-.5,(left+right)/2)),
    y=math.max(bounds.left_top.y+.5,math.min(bounds.right_bottom.y-.5,(top+bottom)/2)),
  }
  local span_x=2*math.max(destination.x-left,right-destination.x)
  local span_y=2*math.max(destination.y-top,bottom-destination.y)
  view=view or {surface=player.surface,position=position,zoom=zoom}
  world.focus_position(player,view.surface,destination)
  player.zoom=math.min(zoom,width/(64*span_x),height/(64*span_y))
  view.focus,view.focus_zoom,view.controller=player.position,player.zoom,player.controller_type
  draft.preview_view=view
end

function M.can_mirror(id,assignments)
  for _,layer in ipairs(runtime.layers(id,nil,assignments)) do
    for _,entity in ipairs(layer.snapshot.entities or {}) do
      local prototype=prototypes.entity[entity.name]
      if restricted_types[prototype and prototype.type or entity.name] then return false,mirror_reason end
    end
  end
  return true
end
function M.check_transform(id,transform,assignments)
  if transform==nil then return true end
  if type(transform)~='table' then return false,'Placement settings must be a table.' end
  local direction=transform.direction==nil and 0 or transform.direction
  if not (direction==0 or direction==4 or direction==8 or direction==12) then
    return false,'Choose a rotation of 0°, 90°, 180°, or 270°.'
  end
  if (transform.flip_horizontal~=nil and type(transform.flip_horizontal)~='boolean')
      or (transform.flip_vertical~=nil and type(transform.flip_vertical)~='boolean') then
    return false,'Mirror settings must be true or false.'
  end
  if transform.flip_horizontal or transform.flip_vertical then return M.can_mirror(id,assignments) end
  return true
end
local function rotation_picker(panel)
  if panel.fabric_placement_rotation then return panel.fabric_placement_rotation end
  local rotation=panel.add{type='flow',name='fabric_placement_rotation',direction='horizontal'}
  rotation.add{type='label',caption='Rotation'}
  rotation.add{type='drop-down',name='fabric_placement_angle',items={'0°','90°','180°','270°'},selected_index=1,
    tags={action='placement_transform_preview'}}
  rotation.add{type='checkbox',name='fabric_placement_flip_h',caption='Mirror X',state=false,
    tags={action='placement_transform_preview'}}
  rotation.add{type='checkbox',name='fabric_placement_flip_v',caption='Mirror Y',state=false,
    tags={action='placement_transform_preview'}}
  return rotation
end
-- The offset moves a fixed position (Cell origin) in steps of 2 tiles: rails only fit on the 2-tile grid, and
-- the cursor of "Place freely" snaps to the same grid. (Max, 2026-12-03: "zu Rotation auch Offset, wo ich mit
-- Pfeiltasten hoch und runter X und Y verschieben kann.")
M.offset_step=2
local function offset_picker(panel)
  if panel.fabric_placement_offset then return panel.fabric_placement_offset end
  local row=panel.add{type='flow',name='fabric_placement_offset',direction='horizontal'}
  row.style.vertical_align='center';row.style.top_margin=4
  row.add{type='label',caption='Offset'}.style.width=52
  local function arrow(name,dx,dy,what)
    local b=row.add{type='sprite-button',name=name,sprite='utility/hint_arrow_'..name:match('_(%a+)$'),style='tool_button',
      tooltip='Move it '..M.offset_step..' tiles '..what..' (arrow key '..name:match('_(%a+)$')..' while this window is open)',
      tags={action='placement_offset',dx=dx,dy=dy}}
    b.style.size=28
  end
  local function value(name)
    local l=row.add{type='label',name=name,caption='0',tooltip='Tiles from the chosen position; the preview shows where it lands.'}
    l.style.width=44;l.style.horizontal_align='center'
  end
  arrow('offset_left',-1,0,'west');value('offset_x');arrow('offset_right',1,0,'east')
  arrow('offset_up',0,-1,'north');value('offset_y');arrow('offset_down',0,1,'south')
  return row
end
local function show_offset(panel,draft)
  local row=offset_picker(panel);local o=draft.offset or {x=0,y=0}
  local function text(axis,v) return axis..' '..(v>0 and '+' or '')..v end
  row.offset_x.caption=text('X',o.x);row.offset_y.caption=text('Y',o.y)
end
function M.nudge(player,state,dx,dy)
  local draft=state.placement;local panel=player.gui.screen[M.name]
  if not draft or not panel or not panel.visible or not panel.fabric_placement_offset or not panel.fabric_placement_offset.visible then return false end
  draft.offset=draft.offset or {x=0,y=0}
  draft.offset.x=draft.offset.x+dx*M.offset_step;draft.offset.y=draft.offset.y+dy*M.offset_step
  show_offset(panel,draft)
  M.restore_preview(player,state)
  return true
end
local function draft_transform(rotation,rotation_only)
  return {direction=rotations[rotation.fabric_placement_angle.selected_index],
    flip_horizontal=not rotation_only and rotation.fabric_placement_flip_h.state,
    flip_vertical=not rotation_only and rotation.fabric_placement_flip_v.state}
end
function M.close(player,state)
  if storage.fabric_job and not storage.fabric_job.finishing then storage.fabric_job.close_panels[M.name]=true;return end
  local panel=player.gui.screen[M.name]
  if panel then panel.destroy() end
  local picker=player.gui.screen.fabric_template_picker;if picker then picker.destroy() end
  local positions=player.gui.screen.fabric_position_picker;if positions then positions.destroy() end
  world.clear(state)
  restore_camera(player,state.placement)
  state.placement=nil;state.preview_pending=nil;state.drag=nil
end
function M.refresh(player,state)
  local panel=player.gui.screen[M.name]
  local draft=state.placement
  if not panel or not draft then return end
  local template=draft.catalog[panel.template_picker.selected_index]
  draft.template=template
  draft.row={id=M.draft_id,name=template and template.name or "New template",icon=template and template.icon or "item/blueprint",placement_draft=true}
  panel.confirm.enabled=template~=nil
  panel.position_button.enabled=template~=nil
  local rotation=rotation_picker(panel)
  rotation.visible=false
  offset_picker(panel).visible=false
  if not template then panel.template_button.caption='Click to select';panel.hint.caption='';return end
  if panel.template_button then panel.template_button.caption="[img="..template.icon.."]  "..template.name end
  template.position_presets={{name="Cell origin",x=0,y=0}}
  local choices={}
  for _,preset in ipairs(template.position_presets) do choices[#choices+1]=preset.name end
  choices[#choices+1]="Custom"
  local selected=panel.position_picker.selected_index
  panel.position_picker.items=choices
  panel.position_picker.selected_index=math.max(1,math.min(selected,#choices))
  panel.position_button.caption=choices[panel.position_picker.selected_index]
  local custom=panel.position_picker.selected_index==#choices
  local can_mirror,reason=M.can_mirror(template.id)
  local db=runtime.store()
  draft.rotation_only=not can_mirror
  -- Placing freely puts the template itself at the cursor (a blueprint: it is seen where it lands, R rotates it).
  -- Only where nothing can be built at once (robots, an attached save) is a spot selected instead; there the
  -- rotation is chosen here. A fixed position (Cell origin) takes its rotation from here too.
  -- (Max, 2026-12-02: "Hab aber kein Preview, wo ich es eigentlich gerade hinplace.")
  draft.selection_placement=db and (db.attached or db.build_mode=='robots') or false
  rotation.visible=not custom or draft.selection_placement
  panel.fabric_placement_offset.visible=not custom
  show_offset(panel,draft)
  rotation.fabric_placement_flip_h.visible=can_mirror
  rotation.fabric_placement_flip_v.visible=can_mirror
  local free_hint=draft.selection_placement and "Choose a point in the world with the placement cursor."
    or ("The template follows the cursor; R rotates it"..(can_mirror and ", F and G mirror it." or ". "..mirror_reason))
  panel.hint.caption=custom and free_hint or (not can_mirror and reason or "")
  panel.confirm.caption=custom and "Place freely" or (state.workspace=="collection" and "Reference Template" or "Add Template")
  M.preview(player,state,template.id,panel.position_picker.selected_index)
end
function M.show(player,state)
  M.close(player,state)
  state.placement={catalog=workspaces.catalog(player,state),items=state.items,
    surface=player.surface,preview_enabled=true,parent=state.parent_template,cell=state.camera_area,row={id=M.draft_id,name="New template",icon="item/blueprint",placement_draft=true}}
  local panel=player.gui.screen.add{type="frame",name=M.name,direction="vertical"}
  panel.style.width=380
  components.titlebar(panel,{title=state.workspace=="collection" and "Reference a Template" or "Add a Template",
    close_tags={action="placement_close"},icon_actions={{name="preview",sprite="fabric-ui-eye",tags={action="placement_toggle_preview"},toggled=true,tooltip="The placement preview is shown. Click to hide it."}}})
  panel.add{type="label",caption="Template",style="caption_label"}
  local names={}
  for _,template in ipairs(state.placement.catalog) do names[#names+1]=template.name end
  panel.add{type="drop-down",name="template_picker",items=names,selected_index=0,tags={action="placement_template"}}.style.width=348
  panel.template_picker.visible=false
  panel.add{type='button',name='template_button',caption='Select Template',tags={action='placement_picker'}}.style.width=348
  panel.add{type="label",caption="Position",style="caption_label"}.style.top_margin=12
  panel.add{type="drop-down",name="position_picker",items={"Center"},selected_index=1,tags={action="placement_position"}}.style.width=348
  panel.position_picker.visible=false
  panel.add{type='button',name='position_button',caption='Cell origin',tags={action='placement_positions'}}.style.width=348
  rotation_picker(panel).visible=false
  offset_picker(panel).visible=false
  if state.parent_template then panel.add{type='checkbox',name='preview_only',caption='Only as context (not part of this template)',state=true,tags={action='placement_preview_only'},tooltip='Ticked: the reference is only shown here to see how things fit; Stitch does not store it and the World does not get it. Unticked: it becomes part of this template. How it is shown (hidden, ghosts, built) is chosen on its row either way.'} end
  local hint=panel.add{type="label",name="hint",caption=""}
  hint.style.single_line=false; hint.style.maximal_width=348
  local button=panel.add{type="button",name="confirm",caption="Add Template",tags={action="placement_confirm"}}
  button.style.width=348; button.style.height=36; button.style.top_margin=12
  M.refresh(player,state)
  if robot_world(player,state.placement,runtime.store()) then
    local scale=player.display_scale
    panel.location={x=math.max(12*scale,player.display_resolution.width-404*scale),
      y=math.max(72*scale,math.min(522*scale,player.display_resolution.height-310*scale))}
  else
    panel.auto_center=true
  end
  components.beside(player,panel,372)
end
function M.fill_picker(player,state)
  local panel=player.gui.screen.fabric_template_picker;if not panel or not (state.slot_picker or state.placement) then return end
  local list=panel.results;list.clear()
  local query=panel.search.text:lower()
  local candidates={};local categories={}
  for i,t in ipairs((state.slot_picker or state.placement).catalog) do
    if query=='' or t.name:lower():find(query,1,true) or (t.category or 'Other'):lower():find(query,1,true) then
      candidates[#candidates+1]={template=t,index=i};categories[t.category or 'Other']=true
    end
  end
  local counts=runtime.usage_counts()
  local common={};for _,entry in ipairs(candidates) do if (counts[entry.template.id] or 0)>0 then common[#common+1]=entry end end
  table.sort(common,function(a,b)
    local x,y=counts[a.template.id] or 0,counts[b.template.id] or 0
    if x~=y then return x>y end;return a.template.name:lower()<b.template.name:lower()
  end)
  local function heading(name) list.add{type='label',caption=name,style='caption_label'}.style.top_margin=12 end
  local function button(entry)
    local t=entry.template
    local button=list.add{type='button',caption='[img='..t.icon..']  '..t.name,raise_hover_events=true,tags=state.slot_picker and {action=state.slot_picker.author and 'slot_preview_pick' or 'slot_assign',author=state.slot_picker.author,id=state.slot_picker.id,slot=state.slot_picker.slot,value=t.id,preview_slot=t.id} or {action='placement_pick',index=entry.index,preview_template=t.id}}
    button.style.width=306;button.style.horizontal_align='left'
    local parent=state.workspace=='collection' and state.parent_template
    if parent and runtime.depends(t.id,parent.id) then -- would put the template inside itself
      button.enabled=false;button.tooltip=t.id==parent.id and 'A template cannot go inside itself.' or t.name..' already contains '..parent.name..', so it cannot go inside it.'
    end
  end
  if #common>0 then heading('Most common');for i=1,math.min(5,#common) do button(common[i]) end end
  local sorted={};for name in pairs(categories) do sorted[#sorted+1]=name end;table.sort(sorted)
  for _,category in ipairs(sorted) do
    heading(category)
    for _,entry in ipairs(candidates) do if (entry.template.category or 'Other')==category then button(entry) end end
  end
  if #candidates==0 then list.add{type='label',caption='No matching templates'} end
end
function M.picker(player,state,slot)
  local old=player.gui.screen.fabric_template_picker
  if old then
    old.destroy()
    if not slot then state.slot_picker=nil;world.clear(state);M.restore_preview(player,state);return end
  end
  state.slot_picker=slot
  local panel=player.gui.screen.add{type='frame',name='fabric_template_picker',direction='vertical'};panel.style.width=360
  components.titlebar(panel,{title='Select Template',close_tags={action='placement_picker'}})
  panel.add{type='label',caption='Hover for preview'}
  panel.add{type='label',caption='Search',style='caption_label'}
  panel.add{type='textfield',name='search',text='',tags={action='placement_search'},tooltip='Search templates or categories'}.style.width=328
  local list=panel.add{type='scroll-pane',name='results',direction='vertical',horizontal_scroll_policy='never',vertical_scroll_policy='auto'}
  list.style.width=328;list.style.maximal_height=440
  M.fill_picker(player,state)
  local db=runtime.store()
  if slot and not slot.author and db.build_mode=='robots' and player.surface==db.world_surface
    or not slot and robot_world(player,state.placement,db) then
    if slot and slot.focus then world.focus_position(player,db.world_surface,slot.focus) end
    local scale=player.display_scale
    panel.location={x=math.max(12*scale,player.display_resolution.width-384*scale),y=72*scale}
  else
    panel.auto_center=true
  end
  -- Belongs to the Edit Instance / Edit Template window: open right beside it (left of it at the screen edge).
  components.beside(player,panel,360)
  panel.search.focus()
end
function M.pick(player,state,index)
  world.clear(state)
  local picker=player.gui.screen.fabric_template_picker;if picker then picker.destroy() end
  player.gui.screen[M.name].template_picker.selected_index=index;player.gui.screen[M.name].position_picker.selected_index=1;M.refresh(player,state)
end
function M.preview(player,state,id,preset_index)
  world.clear(state)
  local draft=state.placement;if not draft or not draft.preview_enabled then return end
  local target=draft.parent and draft.parent.area or draft.cell
  local template=runtime.template(id)
  local preset=preset_index and (template.position_presets or {})[preset_index]
  local panel=player.gui.screen[M.name]
  local custom=preset_index and not preset and panel and draft.template and draft.template.id==id
  if preset_index and not preset and not custom then return end
  if target then
    local o=preset and draft.offset or {x=0,y=0}
    local center={x=target.center.x+(preset and preset.x or 0)+o.x,y=target.center.y+(preset and preset.y or 0)+o.y}
    local snapshot=runtime.flatten(id)
    local db=runtime.store()
    if panel and panel.fabric_placement_rotation.visible then
      snapshot=snapshots.transform(snapshot,draft_transform(panel.fabric_placement_rotation,draft.rotation_only))
    end
    if robot_world(player,draft,db) then
      frame_camera(player,draft,snapshot,center)
    end
    if robot_world(player,draft,db) or (custom and not draft.parent and player.surface==db.world_surface) then
      world.draw_placement_preview(player,state,snapshot,center)
    else
      state.preview_ghosts=ghosts.show(player.surface,snapshot,center)
      if draft.parent then runtime.preview_conflicts(draft.parent) end
    end
    if draft.template and draft.template.id==id then M.conflicts(player,state,snapshot,center) end
  end
end
-- Geometric conflict feedback only; previews never alter the World surface.
function M.conflicts(player,state,snapshot,center)
  local draft=state.placement;local later={};local after=false
  for _,ref in ipairs(draft.order or {}) do
    if ref.placement_draft then after=true
    elseif after then
      local data
      if state.camera_area then data=runtime.reference_snapshot(state.camera_area,ref)
      elseif ref.template_id then data=snapshots.transform(runtime.flatten(ref.template_id,ref.slot_assignments),ref) end
      if data then for _,entity in ipairs(data.entities or {}) do later[#later+1]=entity end end
    end
  end
  local function bounds(entity)
    local proto=prototypes.entity[entity.name];local b=proto.collision_box
    local lt={x=math.huge,y=math.huge};local rb={x=-math.huge,y=-math.huge}
    for _,point in ipairs({b.left_top,{x=b.left_top.x,y=b.right_bottom.y},b.right_bottom,{x=b.right_bottom.x,y=b.left_top.y}}) do
      local q=snapshots.point(point,{direction=entity.direction or 0});q.x=q.x+entity.position.x;q.y=q.y+entity.position.y
      lt.x=math.min(lt.x,q.x);lt.y=math.min(lt.y,q.y);rb.x=math.max(rb.x,q.x);rb.y=math.max(rb.y,q.y)
    end
    return {left_top=lt,right_bottom=rb}
  end
  state.highlight_objects={}
  for _,entity in ipairs(snapshot.entities or {}) do
    local b=bounds(entity);local blocked=false
    for _,other in ipairs(later) do
      if snapshots.intersects(b,bounds(other)) then
        local a=prototypes.entity[entity.name].collision_mask.layers;local c=prototypes.entity[other.name].collision_mask.layers
        for layer in pairs(a) do if c[layer] then blocked=true;break end end
      end
      if blocked then break end
    end
    if blocked then state.highlight_objects[#state.highlight_objects+1]=rendering.draw_rectangle{surface=player.surface,
      left_top={x=center.x+b.left_top.x,y=center.y+b.left_top.y},right_bottom={x=center.x+b.right_bottom.x,y=center.y+b.right_bottom.y},
      color={1,.15,.1},width=3,draw_on_ground=false,players={player.index}} end
  end
end
function M.restore_preview(player,state)
  local draft=state.placement;local panel=player.gui.screen[M.name]
  if draft and draft.template and panel then
    M.preview(player,state,draft.template.id,panel.position_picker.selected_index)
  else
    restore_camera(player,draft)
  end
end
-- A click on the row of the reference not added yet shows where it lands: the dialog comes forward, the preview is
-- switched on and the camera goes to the landing spot. Without a template chosen, it says what is missing.
function M.locate(player,state)
  local draft=state.placement;local panel=player.gui.screen[M.name]
  if not draft then return end
  if panel and panel.valid then panel.bring_to_front() end
  if not draft.template then player.print('[Fabric] Not added yet: choose its template in the dialog first.');return end
  if not draft.preview_enabled and panel then
    draft.preview_enabled=true
    for _,child in ipairs(panel.children) do
      local eye=child.preview
      if eye and eye.valid then eye.toggled=true;eye.tooltip='The placement preview is shown. Click to hide it.' end
    end
  end
  local target=draft.parent and draft.parent.area or draft.cell
  local preset=panel and (draft.template.position_presets or {})[panel.position_picker.selected_index]
  if target and preset then
    local o=draft.offset or {x=0,y=0}
    world.focus_position(player,draft.surface or player.surface,{x=target.center.x+preset.x+o.x,y=target.center.y+preset.y+o.y})
  elseif not preset then
    player.print('[Fabric] Not added yet: "Place freely" puts '..draft.template.name..' at the cursor; click "Place freely" in the dialog.')
  end
  M.restore_preview(player,state)
end
function M.positions(player,state)
  local old=player.gui.screen.fabric_position_picker;if old then old.destroy();M.restore_preview(player,state);return end
  local draft=state.placement;if not draft or not draft.template then return end
  local panel=player.gui.screen.add{type='frame',name='fabric_position_picker',direction='vertical'}
  components.titlebar(panel,{title='Position',close_tags={action='placement_positions'}})
  for i,preset in ipairs(draft.template.position_presets) do
    panel.add{type='button',caption=preset.name,raise_hover_events=true,tags={action='placement_position_pick',index=i,preview_template=draft.template.id,preview_position=i}}.style.width=300
  end
  panel.add{type='button',caption='Custom',tags={action='placement_position_pick',index=#draft.template.position_presets+1}}.style.width=300
  panel.auto_center=true;components.beside(player,panel,360)
end
function M.position_pick(player,state,index)
  player.gui.screen[M.name].position_picker.selected_index=index
  local popup=player.gui.screen.fabric_position_picker;if popup then popup.destroy() end
  M.refresh(player,state)
end
function M.finish(player,state,position)
  local draft=state.placement
  if not draft or draft.items~=state.items or draft.surface~=player.surface or draft.parent~=state.parent_template then
    M.close(player,state); return false
  end
  local allowed,reason=M.check_transform(draft.template.id,draft.build)
  if not allowed then player.print(reason);M.close(player,state);return false end
  if state.workspace=='collection' and state.parent_template and runtime.depends(draft.template.id,state.parent_template.id) then
    player.print('[Fabric] '..draft.template.name..' already contains '..state.parent_template.name..', so it cannot be referenced inside it.')
    M.close(player,state)
    return false
  end
  local db=runtime.store()
  if db and db.attached and state.workspace=='world'
      and (not state.camera_area or not snapshots.inside(position,state.camera_area.bounds)) then
    player.print('Choose an anchor inside this Fabric instance.')
    M.close(player,state)
    return false
  end
  state.pending_order=nil;state.drag=nil
  world.clear(state)
  runtime.add_reference(player,state,draft.template.id,position,draft.build)
  workspaces.select_camera(player,state)
  M.close(player,state)
  return true
end
function M.select(state,event)
  local draft=state and state.placement
  if not draft or draft.build or draft.queued or not draft.free or draft.cursor~=M.rotated_tool or event.item~=M.rotated_tool or event.surface~=draft.surface then return end
  local area=event.area
  local x=(area.left_top.x+area.right_bottom.x)/2
  local y=(area.left_top.y+area.right_bottom.y)/2
  draft.build={position={x=math.floor(x/2+.5)*2,y=math.floor(y/2+.5)*2},
    direction=draft.direction,flip_horizontal=draft.flip_horizontal,flip_vertical=draft.flip_vertical,tick=event.tick}
end
function M.confirm(player,state)
  local panel=player.gui.screen[M.name]
  if not panel or not state.placement then return false end
  M.refresh(player,state)
  local draft=state.placement
  if not draft.template then return false end
  draft.preview_only=panel.preview_only and panel.preview_only.state or false
  local index=panel.position_picker.selected_index
  if index>#draft.template.position_presets then
    if not player.clear_cursor() then return false end
    -- The fixed-position preview is not where the template goes now: the cursor shows that.
    world.clear(state)
    local stack=player.cursor_stack
    if draft.selection_placement then
      stack.set_stack{name=M.rotated_tool,count=1}
      local transform=draft_transform(panel.fabric_placement_rotation,draft.rotation_only)
      draft.direction=transform.direction
      draft.flip_horizontal=transform.flip_horizontal
      draft.flip_vertical=transform.flip_vertical
      draft.cursor=M.rotated_tool
      draft.free=true
      panel.visible=false
      player.print('Drag a small selection where you want the template origin. Q cancels.')
      return false
    end
    stack.set_stack{name="blueprint",count=1}
    local snapshot=runtime.flatten(draft.template.id)
    snapshot['snap-to-grid']={x=2,y=2};snapshot['absolute-snapping']=true
    snapshot['position-relative-to-grid']={x=0,y=0}
    if #(snapshot.entities or {})>0 or #(snapshot.tiles or {})>0 then stack.import_stack(snapshots.encode(snapshot)) end
    if not stack.is_blueprint_setup() then
      stack.clear()
      panel.hint.caption="This template has no buildings to place yet."
      return false
    end
    stack.label=draft.template.name
    draft.cursor=M.tool
    draft.free=true
    panel.visible=false
    -- Mirroring is promised only where it is allowed: a template with rail signals or train stops turns only.
    player.print(draft.rotation_only and "Click to place the template. R rotates it; it cannot be mirrored ("
      ..(mirror_reason:gsub('%.$','')).."). Q cancels." or "Click to place the template. R rotates it, F and G mirror it; Q cancels.")
    return false
  end
  local preset=draft.template.position_presets[index]
  local target=state.workspace=="collection" and state.parent_template.area or state.camera_area
  if panel.fabric_placement_rotation.visible then draft.build=draft_transform(panel.fabric_placement_rotation,draft.rotation_only) end
  local o=draft.offset or {x=0,y=0}
  return M.finish(player,state,{x=target.center.x+preset.x+o.x,y=target.center.y+preset.y+o.y})
end
return M
