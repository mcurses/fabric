local components=require("__fabric-ui-playground__/components")
local runtime=require("__fabric-ui-playground__/runtime")
local S=require("__fabric-ui-playground__/snapshots")
local Slots=require("__fabric-ui-playground__/slots")
local M={dialog="fabric_ui_new_template"}
M.tuning_fields={
  {key="icon_size",label="Icon size",default=20,min=12,max=48},
  {key="icon_gap",label="Icon → title gap",default=7,min=0,max=40},
  {key="icon_x",label="Icon ← / →",default=0,min=-12,max=24},
  {key="icon_y",label="Icon ↑ / ↓",default=0,min=-16,max=16},
  {key="title_y",label="Title ↑ / ↓",default=0,min=-16,max=16},
}
function M.tuning(state)
  state.navigation_tuning=state.navigation_tuning or {}
  for _,f in ipairs(M.tuning_fields) do
    if state.navigation_tuning[f.key]==nil then state.navigation_tuning[f.key]=f.default end
  end
  return state.navigation_tuning
end
function M.apply_tuning(player,state)
  local panel=player.gui.screen.fabric_ui_controls
  if not panel or not panel.header then return end
  local t=M.tuning(state)
  local icon=panel.header.brand
  icon.style.size=t.icon_size
  icon.style.stretch_image_to_widget_size=true
  icon.style.left_margin=t.icon_x
  icon.style.right_margin=t.icon_gap-4
  icon.style.top_margin=t.icon_y; icon.style.bottom_margin=-t.icon_y
  panel.header.title_text.style.top_margin=t.title_y
  panel.header.title_text.style.bottom_margin=-t.title_y
end
local function sync_build_mode(player)
  local panel=player.gui.screen.fabric_ui_controls
  local toggle=panel and panel.fabric_instant_build
  local db=runtime.store()
  if toggle and db and toggle.state~=(db.build_mode=='instant') then
    toggle.state=db.build_mode=='instant'
  end
end
function M.show(player,state)
  local old=player.gui.left.fabric_ui_controls
  if old then old.destroy() end
  local existing=player.gui.screen.fabric_ui_controls
  if state and state.navigation_closed then
    if existing then existing.destroy() end
    return
  end
  if existing and existing.tags.version==8 and existing.tags.complete and existing.edit_here then
    pcall(function() existing.children[1].children[1].sprite="fabric-ui-brand" end)
    M.apply_tuning(player,state)
    sync_build_mode(player)
    return
  end
  if existing then existing.destroy() end
  local panel=player.gui.screen.add{type="frame",name="fabric_ui_controls",direction="vertical"}
  panel.style.width=230
  local scale=player.display_scale
  panel.location={x=12*scale,y=math.min(330*scale,math.max(80*scale,player.display_resolution.height-210*scale))}
  local title=panel.add{type="flow",name="header",direction="horizontal"}
  title.style.horizontal_spacing=4
  title.style.vertical_align="center"
  local ok,icon=pcall(function()
    return title.add{type="sprite",name="brand",sprite="fabric-ui-brand",tooltip="Fabric"}
  end)
  if not ok then icon=title.add{type="sprite",name="brand",sprite="item/blueprint",tooltip="Fabric"} end
  icon.style.size=28
  local caption=title.add{type="label",name="title_text",caption="Fabric",style="frame_title"}
  caption.drag_target=panel
  local drag=title.add{type="empty-widget",style="draggable_space_header"}
  drag.style.horizontally_stretchable=true; drag.style.height=24; drag.drag_target=panel
  title.style.horizontally_stretchable=true
  title.add{type="sprite-button",sprite="utility/close",style="close_button",tags={action="fabric_controls_close"}}
  for _,spec in ipairs({
    {"Library"},{"View Template Library","library"},{"+ Sew new Template","template_new"},{"Edit"},{"Edit on Map","edit_current","edit_here"},{"Settings"},{"Fabric Settings","fabric_settings"},
  }) do
    if not spec[2] then panel.add{type="label",caption=spec[1],style="caption_label"}.style.top_margin=8 else
    local button=panel.add{type="button",name=spec[3],caption=spec[1],tags={action=spec[2]},raise_hover_events=spec[3]~=nil}
    button.style.width=206; button.style.height=32
    end
  end
  local db=runtime.store()
  if db and db.sandbox and not db.attached then
    panel.add{type='checkbox',name='fabric_instant_build',caption='Instant build',
      state=db.build_mode=='instant',tags={action='instant_build'},
      tooltip='Sandbox only. Build new placements immediately.'}
  end
  panel.tags={complete=true,version=8}
  M.apply_tuning(player,state)
end
-- What the object under the cursor belongs to: which template put it there, in which instance, in which slot.
local slot_cache={}
local function slot_of(ref,name,x,y)
  if not next(ref.slot_assignments or {}) then return nil end
  local host=runtime.template(ref.template_id)
  local stamp=ref.template_id..':'..(host and host.version or 0)..':'..serpent.line(ref.slot_assignments)
  local cached=slot_cache[ref.id]
  if not cached or cached.stamp~=stamp then
    cached={stamp=stamp,keys={}}
    for _,layer in ipairs(runtime.layers(ref.template_id,nil,ref.slot_assignments)) do
      if layer.slot then
        for _,e in ipairs(S.transform(layer.snapshot,ref).entities or {}) do cached.keys[e.name..'@'..e.position.x..','..e.position.y]=layer.slot end
      end
    end
    slot_cache[ref.id]=cached
  end
  return cached.keys[name..'@'..x..','..y]
end
local function belongs_to(player,state)
  local e=player.selected
  if not (e and e.valid) or e.type=='character' then return nil end
  local db=runtime.store();if not db then return nil end
  local ghost=e.type=='entity-ghost'
  local name=ghost and e.ghost_name or e.name
  local what=(prototypes.entity[name] and '[entity='..name..'] ' or '')..(ghost and 'Planned: ' or '')
  if e.surface==db.world_surface then
    for _,cell in ipairs(db.cells or {}) do
      local b=cell.bounds
      if e.position.x>=b.left_top.x and e.position.x<b.right_bottom.x and e.position.y>=b.left_top.y and e.position.y<b.right_bottom.y then
        local x,y=e.position.x-cell.center.x,e.position.y-cell.center.y
        local owner=(cell.owners or {})[name..'@'..x..','..y]
        for _,ref in ipairs(cell.items or {}) do
          if ref.id==owner then
            local slot=slot_of(ref,name,x,y)
            local filler=slot and runtime.template(ref.slot_assignments[slot])
            if filler then return what..filler.name..' in '..Slots.name(runtime.template(ref.template_id),slot)..' of '..ref.name..', '..cell.name end
            return what..ref.name..', '..cell.name
          end
        end
        return what..'placed by hand in '..cell.name..' (no template)'
      end
    end
    return what..'outside every instance'
  end
  local t=state.workspace=='collection' and state.parent_template
  if t and t.area and e.surface==db.collection_surface then
    for _,child in ipairs(t.children or {}) do
      for _,other in ipairs((t.area.groups[child.id] or {}).entities or {}) do
        if other==e then return what..'from the inserted template '..child.name end
      end
    end
    for _,other in ipairs(t.area.origin_entities or {}) do
      if other==e then
        local origin=runtime.template(t.origin_id)
        return what..'grid underneath'..(origin and (' ('..origin.name..')') or '')..', not part of this template'
      end
    end
    return what..'part of '..t.name
  end
  return nil
end
-- Where two references of the open template want the same ground, one row per spot: "Go there" and the two
-- pieces. The one that is built is pressed in; a click on the other builds it instead. This is an edit, stored by
-- Stitch. *"I want to choose the piece that wins"*, *"ich will es auswählen können"* (Max, 2026-12-03)
local MAX_OVERLAP_ROWS=6
local function overlap_rows(panel,template)
  local area=template and template.area
  local list=area and area.overlaps or {}
  local rev=template and (template.id..':'..(area and area.overlap_rev or 0)) or ''
  if panel.overlaps and panel.overlaps.tags.rev==rev then return end
  if panel.overlaps then panel.overlaps.destroy() end
  local box=panel.add{type='flow',name='overlaps',direction='vertical',tags={rev=rev}}
  box.style.vertical_spacing=4
  box.visible=list[1]~=nil
  if not list[1] then return end
  local names,seen={},{}
  for _,ref in ipairs(template.children) do seen[ref.name or '']=(seen[ref.name or ''] or 0)+1 end
  for i,ref in ipairs(template.children) do
    names[ref.id]=(ref.name or 'Reference')..((seen[ref.name or ''] or 0)>1 and (' ('..i..')') or '')
  end
  local function piece(name,ref) return {'',prototypes.entity[name] and prototypes.entity[name].localised_name or name,' of ',names[ref] or 'a reference'} end
  local head=box.add{type='label',caption='[color=1,0.72,0.3]'..#list..(#list==1 and ' place where two references want' or ' places where two references want')
    ..' the same ground. The refused piece is a ghost: click it on the map to keep it instead. Here: pressed in is the piece that is built.[/color]'}
  head.style.single_line=false;head.style.maximal_width=220
  for i,o in ipairs(list) do
    if i>MAX_OVERLAP_ROWS then
      local more=box.add{type='label',caption='… and '..(#list-MAX_OVERLAP_ROWS)..' more: the ghosts on the map'};more.style.maximal_width=220
      break
    end
    local line=box.add{type='flow',direction='horizontal'};line.style.horizontal_spacing=4;line.style.vertical_align='center'
    line.add{type='sprite-button',sprite='utility/gps_map_icon',style='tool_button',tags={action='overlap_goto',index=i},
      tooltip='Go there: show this spot'}.style.size=28
    local other=o.against[1]
    local refused=line.add{type='button',caption='[img=entity/'..o.name..'] '..(names[o.ref] or ''),tags={action='overlap_win',index=i,side='blocked'},
      tooltip={'',piece(o.name,o.ref),' is not built here (ghost). Click to build it instead of ',piece(other.name,other.ref),
        #o.against>1 and (' and '..(#o.against-1)..' more') or '','.'}}
    refused.style.width=92;refused.style.height=28;refused.style.horizontal_align='left';refused.style.left_padding=4;refused.style.right_padding=0
    local built=line.add{type='button',caption='[img=entity/'..other.name..'] '..(names[other.ref] or ''),toggled=true,enabled=false,
      tags={action='overlap_win',index=i,side='standing'},
      tooltip={'',piece(other.name,other.ref),' is built here. To build the other piece, click it.'}}
    built.style.width=92;built.style.height=28;built.style.horizontal_align='left';built.style.left_padding=4;built.style.right_padding=0
  end
end
function M.instance_status(player,state)
  sync_build_mode(player)
  local panel=player.gui.screen.fabric_instance_status
  if state.workspace~='world' and not state.parent_template then if panel then panel.visible=false end;return end
  if not panel then
    panel=player.gui.screen.add{type='frame',name='fabric_instance_status',direction='vertical'};panel.style.width=244
    panel.add{type='label',name='subject',caption='',style='bold_label'}.style.maximal_width=220
    panel.add{type='button',name='edit',caption='Edit instance',raise_hover_events=true}.style.width=220
  end
  if not panel.pointed then
    local pointed=panel.add{type='label',name='pointed',caption=''}
    pointed.style.single_line=false;pointed.style.maximal_width=220
  end
  local e=player.selected
  local key=e and e.valid and ((e.unit_number or e.name)..'@'..e.position.x..','..e.position.y) or ''
  if state.pointed_key~=key or game.tick%60==0 then
    state.pointed_key=key
    local ok,text=pcall(belongs_to,player,state) -- a hint only; it must never stop the game
    if not ok then log('[Fabric] hover hint: '..tostring(text));text=nil end
    panel.pointed.caption=text or '';panel.pointed.visible=text~=nil
  end
  local template=state.workspace=='collection' and state.parent_template
  local cell=template or state.camera_area;panel.visible=true
  if template and player.surface.index==runtime.store().collection_surface.index then -- remembered per template, for coming back
    state.template_views=state.template_views or {}
    local seen={x=player.position.x,y=player.position.y}
    local ok,zoom=pcall(function() return player.zoom end);if ok then seen.zoom=zoom end
    state.template_views[template.id]=seen
  end
  panel.subject.caption=cell and ((cell.icon and ('[img='..cell.icon..'] ') or '')..cell.name) or 'No Instance'
  -- While robots build an instance with a neighbour's material, its status says in which direction it is linked
  -- (link_ports.lua). *"in dem Instance Status steht drin, in welche Richtung das gerade noch gelinkt ist"* (Max, 2026-12-06)
  if not panel.linked then
    local linked=panel.add{type='label',name='linked',caption='',index=2};linked.style.single_line=false;linked.style.maximal_width=220
    linked.style.font_color={1,0.63,0.1};linked.visible=false
  end
  local link_cell=not template and cell or nil
  if state.link_status_cell~=(link_cell and link_cell.id) or game.tick%60==0 then
    state.link_status_cell=link_cell and link_cell.id
    local text,why=runtime.links.status(link_cell)
    panel.linked.caption=text and ('[entity=roboport] '..text) or '';panel.linked.tooltip=why or '';panel.linked.visible=text~=nil
    -- Parts the robot plan waits on are said here too, so the instance's status shows it before any window opens.
    if not panel.waits then
      local waits=panel.add{type='label',name='waits',caption='',index=3};waits.style.single_line=false;waits.style.maximal_width=220
      waits.style.font_color={1,0.63,0.1};waits.visible=false
    end
    local n=link_cell and runtime.robot_wait_count(link_cell) or 0
    panel.waits.caption=n>0 and ('[img=utility/warning_icon] Robots wait on '..n..(n==1 and ' part' or ' parts')..': see the changes list') or ''
    panel.waits.tooltip=n>0 and ('No ghost could be placed for '..(n==1 and 'it' or 'them')..': something stands on '..(n==1 and 'its spot' or 'their spots')
      ..'. Edit instance lists '..(n==1 and 'it' or 'them')..' as "Waits" under the changes of the template that wants '..(n==1 and 'it' or 'them')
      ..', with what is in the way and "Go there". Fabric removes nothing for '..(n==1 and 'it' or 'them')..'; the ghost is placed by itself once the spot is free.') or ''
    panel.waits.visible=n>0
  end
  panel.edit.caption=template and 'Edit template' or (cell and 'Edit instance' or 'Create instance')
  panel.edit.tags=cell and {action='edit_current'} or {action='create_instance',preview_create=true}
  -- An Edit button for what the Edit window already shows could only do nothing: greyed out, and it says so.
  local window=player.gui.screen.fabric_ui_playground
  local open=cell and window and window.valid and window.tags.shows~=nil
    and window.tags.shows==((template and 'template ' or 'instance ')..tostring(cell.id))
  panel.edit.enabled=not open
  panel.edit.tooltip=open and (cell.name..' is open in the Edit window.') or ''
  -- The button lives in the left Fabric panel, named after what it opens; here only while that panel is closed.
  local side=player.gui.screen.fabric_ui_controls
  local here=side and side.visible and side.edit_here
  if here then
    here.caption=cell and ('Edit '..cell.name) or 'Create instance here'
    here.tags=panel.edit.tags
    here.enabled=panel.edit.enabled;here.tooltip=panel.edit.tooltip
  end
  panel.edit.visible=not here
  if not panel.conflicts then
    local conflicts=panel.add{type='label',name='conflicts',caption=''}
    conflicts.style.single_line=false;conflicts.style.maximal_width=220
  end
  if template and (game.tick%90==0 or (template.area and template.area.conflicts_due)) then
    local fine,why=pcall(runtime.preview_conflicts,template)
    if not fine and state.conflict_error~=why then state.conflict_error=why;log('[Fabric] preview conflicts: '..tostring(why)) end
  end
  local count=template and template.area and template.area.conflict_count or 0
  panel.conflicts.visible=count>0
  panel.conflicts.caption='[color=1,0.35,0.3]'..count..(count==1 and ' object overlaps' or ' objects overlap')..' a reference or preview (marked red); nothing of this template was changed[/color]'
  overlap_rows(panel,template)
  local ok,err=pcall(components.meta_tabs,player,state,runtime.template) -- never stops the game
  if not ok and state.tabs_error~=err then state.tabs_error=err;log('[Fabric] open templates: '..tostring(err)) end
  -- Left of the game's right-hand column (research, shortcuts, minimap), at the top. Below the minimap is where the
  -- game shows the panel of the object under the cursor; a frame there covers it.
  panel.location={x=math.max(0,player.display_resolution.width-(248+268)*player.display_scale),y=0}
end
function M.close(player,state)
  state.navigation_closed=true
  local panel=player.gui.screen.fabric_ui_controls
  if panel then panel.destroy() end
end
function M.toggle(player,state)
  if player.gui.screen.fabric_ui_controls then M.close(player,state)
  else state.navigation_closed=false; M.show(player,state) end
end
function M.close_new(player)
  local dialog=player.gui.screen[M.dialog]
  if dialog then dialog.destroy() end
end
return M
