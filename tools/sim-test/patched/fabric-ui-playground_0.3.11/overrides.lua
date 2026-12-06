local components=require("__fabric-ui-playground__/components")
-- Whole-snapshot review for the functional prototype.
local R=require("__fabric-ui-playground__/runtime")
local world=require("__fabric-ui-playground__/world")
local M={panel_name="fabric_ui_overrides"}
local Hand=require('__fabric-ui-playground__/hand')
M.tuning_fields={
  {key="row_offset",label="Whole row ↑ / ↓",default=-10,min=-12,max=12},
  {key="icon_offset",label="Icons ↑ / ↓",default=6,min=-12,max=12},
  {key="text_offset",label="Text ↑ / ↓",default=7,min=-12,max=12},
  {key="control_offset",label="Actions ↑ / ↓",default=6,min=-12,max=12},
  {key="icon_size",label="Icon size",default=24,min=16,max=64},
  {key="gap",label="Column gap",default=6,min=0,max=32},
  {key="category_width",label="Category width",default=74,min=60,max=100},
  {key="before_arrow",label="Icon → gap",default=8,min=0,max=32},
  {key="after_arrow",label="→ Icon gap",default=8,min=0,max=32},
  {key="reset_inset",label="Reset button inset",default=1,min=0,max=40},
  {key="row_height",label="Row height",default=36,min=32,max=80},
}
function M.tuning(state)
  state.change_tuning=state.change_tuning or {}
  if not state.change_tuning_v2 then
    state.change_tuning={row_offset=-10,icon_offset=6,text_offset=7,control_offset=6,
      icon_size=24,gap=6,category_width=74,row_height=36,before_arrow=8,after_arrow=8}
    state.change_tuning_v2=true
  end
  for _,field in ipairs(M.tuning_fields) do
    if state.change_tuning[field.key]==nil then state.change_tuning[field.key]=field.default end
  end
  return state.change_tuning
end
local S=require('__fabric-ui-playground__/snapshots')
local D=require('__fabric-ui-playground__/diff')
local G=require('__fabric-ui-playground__/ghosts')
function M.apply_tuning(player,state) end
function M.count(item) local n=0;for _,c in ipairs(item.patches or {}) do if not c.slot then n=n+1 end end;return n end
-- What changed among a template's references since Stitch, in words: the row of that change has no spot on the
-- map to show, so it says it. A row without anything to show is no control (fuzz: a click on it did nothing).
function M.reference_changes(t)
  local function name(r) local x=r.template_id and R.template(r.template_id);return (x and x.name) or r.name or 'A reference' end
  local function json(v) return helpers.table_to_json(v or {}) end
  local old={};for _,r in ipairs(t.committed_refs or {}) do old[r.id]=r end
  local now={};local out={}
  for _,r in ipairs(t.children) do
    now[r.id]=true;local o=old[r.id]
    if not o then out[#out+1]=name(r)..' added'..(r.preview_only and ' as context' or '')
    else
      local what={}
      if o.x~=r.x or o.y~=r.y then what[#what+1]='moved' end
      if (o.direction or 0)~=(r.direction or 0) or (o.flip_horizontal or false)~=(r.flip_horizontal or false)
        or (o.flip_vertical or false)~=(r.flip_vertical or false) then what[#what+1]='turned' end
      if (o.template_id or false)~=(r.template_id or false) then what[#what+1]='other template' end
      if tostring(o.slot)~=tostring(r.slot) then what[#what+1]='other slot' end
      if (o.preview_only or false)~=(r.preview_only or false) then what[#what+1]=r.preview_only and 'now context' or 'now part of it' end
      if json(o.slot_assignments)~=json(r.slot_assignments) then what[#what+1]='slot choice' end
      if R.wins_signature(o)~=R.wins_signature(r) then what[#what+1]='piece chosen' end
      if json(o.slots_kept)~=json(r.slots_kept) then what[#what+1]='slots kept or passed on' end
      if what[1] then out[#out+1]=name(r)..': '..table.concat(what,', ') end
    end
  end
  for _,r in ipairs(t.committed_refs or {}) do if not now[r.id] then out[#out+1]=name(r)..' removed' end end
  if not out[1] then out[1]='order changed' end
  return table.concat(out,'; ')
end
function M.changes(t,force)
  if t.review_cache and not force then return t.review_cache end
  local current,observed=R.capture(t)
  t.draft_dirty=t.area and R.signature(current)~=t.area.baseline or false
  local area=t.area
  local changes
  if area and area.review_observed and observed then
    changes=D.compare(area.review_baseline,current,area.review_observed,observed)
  elseif area and area.review_baseline then
    -- After a re-render the objects are new, so they are matched by spot; but against the same reading of the
    -- stored template the dirty check uses (area.baseline), never the stored snapshot itself: the game and other
    -- mods write onto pasted objects (constant combinators came out emptied and marked "#instanced"), and Science Exporter
    -- said "3 pending changes" while it had none (fuzz).
    changes=D.compare(area.review_baseline,current)
  else
    changes=D.compare(t.snapshot,current)
  end
  if R.refs_changed(t) then changes[#changes+1]={kind='References',reference=true,what=M.reference_changes(t)} end
  -- A roboport marked or unmarked as neighbour link is one change each (link_ports.lua).
  for _,c in ipairs(R.links.changes(t)) do changes[#changes+1]=c end
  -- The grid's floor chosen on the Base grid row (floor.lua): one change, shown in words like the references'.
  for _,c in ipairs(R.floor.changes(t,R.floor_grid(t))) do c.reference=true;changes[#changes+1]=c end
  t.review_cache=changes
  return changes
end
-- A re-render drops the cached list; the count is then computed afresh, never read as 0 from a missing list.
function M.pending_count(template)
  if not template.review_cache and template.area and template.area.built then M.changes(template) end
  return #(template.review_cache or {})
end
function M.close(player,state)
  local panel=player.gui.screen[M.panel_name];if panel then panel.destroy() end
  state.override_selected=nil;state.review_slot=nil;state.editing_id=nil;state.reviewing_parent=nil;state.review_changes=nil
  components.sample_action(player,nil);world.clear(state)
end
local function source_for(state,id)
  if id<0 and state.camera_area then return R.neighbor_group(state.camera_area),false end
  if state.reviewing_parent and state.parent_template and state.parent_template.id==id then return state.parent_template,true end
  for _,ref in ipairs(state.items) do if ref.id==id then
    if state.review_slot then return R.slot_reference(ref,state.review_slot),false end
    local copy={};for k,v in pairs(ref) do copy[k]=v end;copy.patches={}
    for _,c in ipairs(ref.patches or {}) do if not c.slot then copy.patches[#copy.patches+1]=c end end
    return copy,false
  end end
end
function M.show(player,state,id)
  -- One panel beside the Edit window at a time.
  Hand.close(player,state)
  local source,editing=source_for(state,id);if not source then return end
  if editing then M.changes(source,true) elseif state.workspace=='world' then R.scan_patches({state.camera_area});source=source_for(state,id);if not source then return end end
  local robots=not editing and state.workspace=='world' and R.store().build_mode=='robots'
  state.override_selected=id
  state.review_changes=editing and M.changes(source) or source.patches or {}
  local panel=player.gui.screen[M.panel_name]
  if not panel then
    panel=player.gui.screen.add{type='frame',name=M.panel_name,direction='vertical'};panel.style.width=420
    local root=player.gui.screen.fabric_ui_playground;local scale=player.display_scale
    local origin=root and root.location or {x=0,y=50};local edge=player.display_resolution.width-452*scale
    panel.location={x=math.max(0,math.min((origin.x+420*scale+edge)/2,player.display_resolution.width-420*scale)),y=math.max(0,origin.y)}
    components.beside(player,panel,420)
  end
  panel.clear()
  components.titlebar(panel,{title=editing and 'Template Changes' or 'Patches',close_tags={action=editing and 'edit_exit' or 'overrides_close',id=id}})
  local subject=panel.add{type='flow',direction='horizontal',name='patch_subject'};subject.style.vertical_align='center'
  subject.add{type='label',caption=source.name,style='bold_label'}.style.maximal_width=340
  if not editing and source.template_id then
    subject.add{type='sprite-button',name='go_to_template',sprite='utility/export_slot',style='mini_button_aligned_to_text_vertically_when_centered',tags={action='patch_template',id=id},tooltip='Edit source template in collection'}
    if state.camera_area and not source.origin and not state.review_slot then
      subject.add{type='button',caption='Placement',tags={action='placement_edit',id=id}}
    end
  end
  local list=panel.add{type='scroll-pane',name='change_list',horizontal_scroll_policy='never',vertical_scroll_policy='auto'}
  list.style.width=388;list.style.maximal_height=300
  -- A neighbour's parts that have no room in this instance are listed with the way to the spot. Nothing of this
  -- instance is ever removed for them (Max, 2026-12-01); they are tried again whenever the instance is rendered.
  local refused=(not editing and source.neighbor and state.camera_area)
    and R.neighbor_left(state.camera_area,type(source.neighbor)=='number' and source.neighbor or nil) or {}
  local waits=(not editing and state.workspace=='world' and state.camera_area) and M.waits_for(state.camera_area,source) or {}
  state.review_waits=waits
  if #state.review_changes==0 and #refused==0 and #waits==0 then list.add{type='label',caption='No changes'} end
  -- Parts the robot plan waits on: no ghost could be placed. The row says what is in the way now and offers the way
  -- there; Fabric removes nothing for it, and the ghost is placed by itself once the spot is free.
  for index,w in ipairs(waits) do
    local row=list.add{type='frame',direction='horizontal',style='train_schedule_station_frame'}
    row.style.width=374;row.style.height=40;row.style.padding=4;row.style.vertical_align='center'
    local kind=row.add{type='label',caption='Waits',style='bold_label'}
    kind.style.width=78;kind.style.font_color={1,0.63,0.1}
    local what=w.name..(w.facing and (' facing '..w.facing) or '')
    kind.tooltip='Robots build this '..what..' as soon as its spot is free. '
      ..(w.obstacle and ('In the way now: '..w.obstacle..'. ') or 'The spot is free now: its ghost is placed within a second. ')
      ..'Fabric removes nothing for it. Remove what is in the way and the ghost is placed by itself; until then the plan of this instance stays open.'
    row.add{type='sprite',sprite='entity/'..w.name}.style.size=26
    local why=row.add{type='label',caption=w.obstacle and ('[color=0.7,0.7,0.7]'..w.obstacle..'[/color]') or '[color=0.7,0.7,0.7]spot free, ghost coming[/color]',tooltip=kind.tooltip}
    why.style.maximal_width=210;why.style.single_line=true
    local gap=row.add{type='empty-widget'};gap.style.horizontally_stretchable=true
    row.add{type='sprite-button',sprite='utility/gps_map_icon',style='tool_button',tags={action='wait_goto',index=index},
      tooltip='Go there: show the spot where robots wait to build this '..w.name}
  end
  for _,item in ipairs(refused) do
    local entry=item.entry
    local row=list.add{type='frame',direction='horizontal',style='train_schedule_station_frame'}
    row.style.width=374;row.style.height=40;row.style.padding=4;row.style.vertical_align='center'
    local kind=row.add{type='label',caption='No room',style='bold_label'}
    kind.style.width=78
    kind.tooltip='The neighbouring instance reaches into this one with this part, but '
      ..(entry.cause and ('its spot is taken: '..entry.cause) or 'the game does not allow it beside what this instance has there')
      ..'. Nothing of this instance was removed for it. It is built by itself once this instance\'s templates leave the spot free.'
    row.add{type='sprite',sprite='entity/'..entry.name}.style.size=26
    row.add{type='label',caption='('..entry.position.x..', '..entry.position.y..')'}.style.font_color={.7,.7,.7}
    local gap=row.add{type='empty-widget'};gap.style.horizontally_stretchable=true
    row.add{type='sprite-button',sprite='utility/gps_map_icon',style='tool_button',tags={action='neighbor_goto',index=item.index},
      tooltip='Go there: show the spot where this part has no room'}
  end
  for i,c in ipairs(state.review_changes) do
    -- A row is clicked to show its object on the map; a reference change has none, so its row says what changed
    -- and is not clickable.
    local row=list.add{type='frame',direction='horizontal',style='train_schedule_station_frame',
      tags=not c.reference and {override_change=true,id=id,change=i} or {}}
    row.style.width=374;row.style.height=40;row.style.padding=4;row.style.vertical_align='center'
    local kind=row.add{type='label',caption=c.left_out and 'No room' or c.kind,style='bold_label'}
    kind.style.width=78
    if c.reference then
      local what=row.add{type='label',caption=c.what or ''};what.style.maximal_width=240;what.style.single_line=true
      what.tooltip=c.floor and (c.what..'. Stitch stores it for the grid and every instance on it follows; the floor switch on the Base grid row takes it back.')
        or ('Changed among the references since the last Stitch: '..(c.what or '')..'. Their rows in the Edit window show each one.')
      kind.tooltip=what.tooltip
    end
    -- A "No room" row: where it is, what is in the way now, and one button that builds the object once the spot is free.
    local no_room=c.left_out and not editing and state.camera_area
    local in_way=no_room and R.no_room_cause(state.camera_area,c)
    if c.left_out then
      kind.tooltip='The template has this object, but here it was left out: '..c.left_out
        ..'. Nothing was removed for it. Clear the spot, then press "Build it now".'
    end
    local function icon(e)
      if e then row.add{type='sprite',sprite=(c.tile and 'tile/' or 'entity/')..e.name}.style.size=26 end
    end
    icon(c.before)
    if c.before and c.after then row.add{type='label',caption='→'} end
    icon(c.after)
    local e=c.after or c.before
    if e then row.add{type='label',caption='('..e.position.x..', '..e.position.y..')'}.style.font_color={.7,.7,.7} end
    local gap=row.add{type='empty-widget'};gap.style.horizontally_stretchable=true
    if no_room then
      row.add{type='sprite-button',sprite='utility/gps_map_icon',style='tool_button',tags={action='change_goto',id=id,change=i},
        tooltip='Go there: show the spot where this object has no room'}
      local build=row.add{type='button',caption='Build it now',tags={action='change_reset',id=id,change=i},enabled=not in_way,
        tooltip=in_way and ('Not yet: '..in_way..' is in the way. Remove it there, then this button builds the object.')
          or (robots and 'The spot is free. Robots build the object the template has here.' or 'The spot is free. Build the object the template has here.')}
      build.style.minimal_width=0;build.style.width=104;build.style.height=28;build.style.left_padding=4;build.style.right_padding=4
    else
      if not editing and not source.neighbor then row.add{type='sprite-button',sprite='utility/check_mark',style='tool_button',tags={action='patch_accept',id=id,change=i},enabled=not next(source.slot_assignments or {}),
        tooltip=next(source.slot_assignments or {}) and 'Edit the filled slot templates directly in the collection to stitch their changes.'
          or (robots and 'Stitch this change into the source template. It stays here as it is; robots carry it out in the other instances that use the template.' or 'Stitch this change into the source template')} end
      row.add{type='sprite-button',sprite='utility/reset',style='tool_button',tags={action='change_reset',id=id,change=i},
        tooltip=robots and 'Discard this change: robots put back what the template has here' or 'Discard this change'}
    end
    local function hover(el) el.raise_hover_events=true;for _,child in ipairs(el.children) do hover(child) end end;hover(row)
  end
  local actions=components.action_stack(panel,id,{{caption='Stitch into Template',icon='stitch',action=editing and 'edit_commit' or 'patch_commit'},
    {caption='Discard Changes',icon='reset',action=editing and 'edit_discard' or 'patch_discard'}},#state.review_changes>0 and not source.neighbor)
  -- A button that is off says why (CLAUDE.md: a control that cannot work is greyed out with the reason).
  if source.neighbor then
    for _,button in ipairs(actions.children) do button.tooltip='A neighbour\'s parts are changed in the neighbour\'s own instance.' end
  elseif #state.review_changes==0 then
    for _,button in ipairs(actions.children) do button.tooltip='There are no changes here.' end
  elseif robots then
    actions.children[1].tooltip='Stitch these changes into the source template. They stay here as they are; robots carry them out in the other instances that use the template.'
    actions.children[2].tooltip='Discard these changes: robots put back what the template has here. Nothing placed by hand is touched.'
  end
  if not editing and next(source.slot_assignments or {}) then actions.children[1].enabled=false;actions.children[1].tooltip='Edit the filled slot templates directly in the collection to stitch their changes.' end
  if editing then
    local versions=R.version_numbers(source)
    if #versions>1 then
      local items={}
      for _,version in ipairs(versions) do items[#items+1]='Version '..version end
      local controls=panel.add{type='flow',direction='horizontal'}
      controls.add{type='drop-down',name='version_picker',items=items,selected_index=#items,tags={versions=versions}}
      controls.add{type='button',caption='Load into draft',tags={action='edit_checkout',id=source.id}}
    end
    local record_controls=panel.add{type='flow',direction='horizontal'}
    -- Both buttons replace the template with the blueprint's content: with unstitched edits they could only refuse.
    local pending=#state.review_changes
    local busy=pending>0 and ('Stitch or discard the '..pending..(pending==1 and ' pending change' or ' pending changes')
      ..' first: this replaces the template with the Game blueprint.') or nil
    if source.library_binding then
      local why=busy or R.blueprint_refresh_problem(source)
      record_controls.add{type='button',caption='Refresh from Game blueprint',tags={action='edit_refresh_blueprint',id=source.id},
        enabled=why==nil,tooltip=why or 'Read the bound Game blueprint again and store it as the next version of this template.'}
    else
      local label=record_controls.add{type='textfield',name='blueprint_label',tags={action='blueprint_label_typed',id=source.id,pending=pending},
        tooltip='Enter the exact label of an existing blueprint in the Game library'}
      label.style.width=170
      -- Greyed out until the label names one blueprint in the Game library: enabled otherwise, it could only refuse.
      local bind=record_controls.add{type='button',name='bind_blueprint',caption='Bind Game blueprint',tags={action='edit_bind_blueprint',id=source.id}}
      M.bind_state(bind,'',pending)
    end
  end
  panel.bring_to_front()
  M.preview(player,state,id)
end
-- The "Bind Game blueprint" button for the label typed so far: enabled only when a click can bind, else why not.
function M.bind_state(button,text,pending)
  local why=(pending or 0)>0 and ('Stitch or discard the '..pending..(pending==1 and ' pending change' or ' pending changes')
    ..' first: this replaces the template with the Game blueprint.') or R.blueprint_label_problem(text)
  button.enabled=why==nil
  button.tooltip=why or ('Bind this template to the Game blueprint labelled "'..text..'" and store its content as the next version.')
end
-- The "Go there" button of a "No room" row.
function M.go_to(player,state,id,change)
  local c=(state.review_changes or {})[change];local cell=state.camera_area
  local e=c and (c.after or c.before)
  if not e or not cell then return end
  world.go_there(player,R.store().world_surface,{x=cell.center.x+e.position.x,y=cell.center.y+e.position.y})
  M.preview(player,state,id,change,false)
end
-- The waiting parts of an instance that belong to this row: a reference's own, or every neighbour's for the
-- Neighbors row.
function M.waits_for(cell,source)
  local out={}
  local neighbors={}
  for _,ref in ipairs(cell.items or {}) do if ref.neighbor then neighbors[ref.id]=true end end
  for _,w in ipairs(R.robot_waits(cell)) do
    if (source.neighbor_group and neighbors[w.ref]) or (not source.neighbor_group and w.ref==source.id) then out[#out+1]=w end
  end
  return out
end
-- The "Go there" button of a "Waits" row.
function M.wait_go_to(player,state,index)
  local w=(state.review_waits or {})[index]
  if w then world.go_there(player,R.store().world_surface,w.position) end
end
function M.neighbor_go_to(player,state,index)
  local entry=state.camera_area and (state.camera_area.neighbor_left or {})[index]
  if entry then world.go_there(player,R.store().world_surface,entry.position) end
end
function M.edit(player,state,id,change,action)
  local source,editing=source_for(state,id);if not source then return end
  if action=='edit_exit' then M.close(player,state);return end
  local changes=state.review_changes or {}
  local selected=change and {changes[change]} or changes
  world.clear(state)
  if editing then
    if action=='change_reset' then
      if selected[1].link then R.links.revert(source,selected[1])
      elseif selected[1].floor then R.floor.discard(source);source.review_cache=nil
      elseif selected[1].reference then
        -- Taking the reference change back also takes its built objects out of the editor.
        local own=R.capture(source);source.children=S.copy(source.committed_refs);R.render_editor(player,source,own)
      else R.render_editor(player,source,D.apply(R.capture(source),selected,true)) end
      R.check_dirty(source)
    end
  elseif state.workspace=='world' then
    R.patch_action(player,state.camera_area,source,selected,action=='patch_commit' or action=='patch_accept')
  end
  if not storage.fabric_job then M.show(player,state,id) end
end
function M.preview(player,state,id,index,focus)
  local source,editing=source_for(state,id)
  if not source then return end
  world.clear(state)
  local area=editing and source.area or (state.workspace=='collection' and state.parent_template and state.parent_template.area or state.camera_area)
  if not area then return end
  local center=area.center
  local changes=index and {(state.review_changes or {})[index]} or state.review_changes or {}
  if not editing and state.workspace=='collection' and #changes==0 then world.highlight(player,state,id);return end
  local snapshot=S.empty();state.highlight_objects={}
  for _,c in ipairs(changes) do if not c.reference then
    local color=c.kind=='Deleted' and {1,.25,.2} or (c.kind=='Added' and {.25,1,.4} or {1,.75,.2})
    for _,e in ipairs({c.after or c.before,c.after and c.before or nil}) do
      local pos={x=center.x+e.position.x,y=center.y+e.position.y}
      local real=not c.tile and S.find(player.surface,e,center)
      local proto=not c.tile and prototypes.entity[e.name]
      local b=real and real.bounding_box
      local sb=proto and proto.selection_box or {left_top={x=-.5,y=-.5},right_bottom={x=.5,y=.5}}
      local lt=b and b.left_top or {x=pos.x+sb.left_top.x,y=pos.y+sb.left_top.y}
      local rb=b and b.right_bottom or {x=pos.x+sb.right_bottom.x,y=pos.y+sb.right_bottom.y}
      state.highlight_objects[#state.highlight_objects+1]=rendering.draw_rectangle{surface=player.surface,left_top=lt,right_bottom=rb,color=color,width=index and 5 or 3,draw_on_ground=false,players={player.index}}
      if not real and not c.tile then snapshot.entities[#snapshot.entities+1]=e end
    end
  end end
  state.preview_ghosts=G.show(player.surface,snapshot,center)
  if focus and changes[1] and not changes[1].reference then local e=changes[1].after or changes[1].before;player.teleport({center.x+e.position.x,center.y+e.position.y}) end
end
return M
