local components=require("__fabric-ui-playground__/components")
local runtime=require("__fabric-ui-playground__/runtime")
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
  if existing and existing.tags.version==8 and existing.tags.complete then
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
    {"Library"},{"View Template Library","library"},{"+ Sew new Template","template_new"},{"Edit"},{"Edit on Map","edit_current"},{"Settings"},{"Fabric Settings","fabric_settings"},
  }) do
    if not spec[2] then panel.add{type="label",caption=spec[1],style="caption_label"}.style.top_margin=8 else
    local button=panel.add{type="button",caption=spec[1],tags={action=spec[2]}}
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
function M.instance_status(player,state)
  sync_build_mode(player)
  local panel=player.gui.screen.fabric_instance_status
  if state.workspace~='world' and not state.parent_template then if panel then panel.visible=false end;return end
  if not panel then
    panel=player.gui.screen.add{type='frame',name='fabric_instance_status',direction='vertical'};panel.style.width=244
    panel.add{type='label',name='subject',caption='',style='bold_label'}.style.maximal_width=220
    panel.add{type='button',name='edit',caption='Edit instance',raise_hover_events=true}.style.width=220
  end
  local template=state.workspace=='collection' and state.parent_template
  local cell=template or state.camera_area;panel.visible=true
  panel.subject.caption=cell and ((cell.icon and ('[img='..cell.icon..'] ') or '')..cell.name) or 'No Instance'
  panel.edit.caption=template and 'Edit template' or (cell and 'Edit instance' or 'Create instance')
  panel.edit.tags=cell and {action='edit_current'} or {action='create_instance',preview_create=true}
  panel.location={x=math.max(0,player.display_resolution.width-248*player.display_scale),y=400*player.display_scale}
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
