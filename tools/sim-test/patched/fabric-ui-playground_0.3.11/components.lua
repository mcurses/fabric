-- Shared runtime GUI primitives; use Factorio's native title/action styles.
local M={icons={stitch="fabric-ui-stitch",submit="utility/export_slot",reset="utility/reset",reset_white="utility/reset_white",apply_white="utility/check_mark_white"}}
-- Every pop-up that belongs to the Edit Instance / Edit Template window opens right beside it (left of it when the
-- screen ends there). Returns false when that window is not on screen; the caller then keeps its own place.
-- A pop-up opens beside the Edit window, and beside the pop-ups already open there, never on top of one: the
-- Reference dialog, its template picker and its position picker all opened at the same spot and covered each
-- other. (Max, 2026-12-03: "yes build 1–4 and fix those five")
function M.beside(player,panel,width)
  local root=player.gui.screen.fabric_ui_playground
  if not (root and root.valid and root.visible) or panel==root then return false end
  local scale=player.display_scale;local res=player.display_resolution
  local tags=panel.tags;tags.fabric_beside_width=width;panel.tags=tags
  local right=root.location.x+428*scale;local left=root.location.x
  for _,other in pairs(player.gui.screen.children) do
    local w=other~=panel and other.valid and other.visible and other.tags.fabric_beside_width
    if w then
      local x=other.location.x
      if x>=root.location.x then right=math.max(right,x+(w+8)*scale) else left=math.min(left,x) end
    end
  end
  local x=right
  if x+width*scale>res.width then x=math.max(0,left-(width+8)*scale) end
  panel.auto_center=false
  panel.location={x=x,y=math.max(0,math.min(root.location.y,res.height-240*scale))}
  return true
end
function M.reference_frame(parent,options)
  options=options or {};options.type='frame';options.style='train_schedule_station_frame'
  local row=parent.add(options);row.style.padding=4
  return row
end
function M.reference_remove(parent,options)
  options=options or {};options.type='sprite-button';options.sprite='utility/close';options.style='train_schedule_delete_button'
  local button=parent.add(options);button.style.margin=0;button.style.width=16;button.style.height=28
  return button
end
function M.titlebar(frame,options)
  local bar=frame.add{type="flow",name="titlebar",direction="horizontal",raise_hover_events=true}
  bar.style.height=28
  bar.style.vertical_align="center"
  bar.style.horizontal_spacing=4
  bar.style.horizontally_stretchable=true
  local title=bar.add{type="label",caption=options.title,style="frame_title"}
  title.drag_target=frame
  local drag=bar.add{type="empty-widget",style="draggable_space_header",raise_hover_events=true}
  drag.style.horizontally_stretchable=true
  drag.style.height=24
  drag.drag_target=frame
  for _,action in ipairs(options.icon_actions or {}) do
    bar.add{type="sprite-button",name=action.name,sprite=((action.sprite=="fabric-ui-eye" or action.sprite=="fabric-ui-map-white" or action.sprite=="fabric-ui-neighbors-white") and not helpers.is_valid_sprite_path(action.sprite)) and "utility/search" or action.sprite,
      style="frame_action_button",tags=action.tags,tooltip=action.tooltip,toggled=action.toggled or false}
  end
  bar.add{type="sprite-button",name="close_window",sprite="utility/close",
    style="close_button",tags=options.close_tags,
    tooltip=options.close_tooltip or "Close"}
  return bar
end
-- Both template commits and instance bulk actions use these exact controls.
function M.action_stack(parent,id,actions,enabled)
  local stack=parent.add{type="flow",direction="vertical",name="bulk_actions"}
  stack.style.vertical_spacing=4
  for _,spec in ipairs(actions) do
    local button=stack.add{type="button",
      caption="[img="..M.icons[spec.icon].."]  "..spec.caption,
      tags={action=spec.action,id=id},enabled=enabled}
    button.style.width=388; button.style.height=36; button.style.padding=4
  end
  return stack
end
-- Session navigation stays outside content windows, including when they close.
function M.meta_bar(player)
  local existing=player.gui.top.fabric_ui_meta
  if existing and existing.tags.version==5 then return existing end
  if existing then existing.destroy() end
  local bar=player.gui.top.add{type="frame",name="fabric_ui_meta",direction="horizontal",tags={version=5}}
  bar.style.padding=4
  for _,spec in ipairs({
    {"World","world"},{"Template Library","collection"},{"Tune","tuning"},{"Reload","reload"},
  }) do
    local button=bar.add{type="button",name="go_"..spec[2],caption=spec[1],tags={action=spec[2]}}
    button.style.height=28
    button.style.padding=4
  end
  local sample=bar.add{type="button",name="sample_edits",caption="Add sample edits",visible=false}
  sample.style.height=28; sample.style.padding=4
  return bar
end
-- Tabs of the templates opened in this session: click switches to that template's editor, x drops the tab.
function M.meta_tabs(player,state,template_of)
  local bar=M.meta_bar(player)
  -- The workspace the player is in is pressed in; with nothing to close there, a click could only do nothing.
  local window=player.gui.screen.fabric_ui_playground
  for name,label in pairs({world='the World',collection='the Template Library'}) do
    local button=bar['go_'..name]
    if button then
      local here=state.workspace==name
      button.toggled=here;button.enabled=not here or window~=nil
      button.tooltip=here and ('You are in '..label..'.') or ('Go to '..label..'.')
    end
  end
  local current=state.workspace=='collection' and state.parent_template and state.parent_template.id
  local shown=player.gui.screen.fabric_ui_playground~=nil
  local list,parts={},{tostring(current),tostring(shown)}
  for _,id in ipairs(state.open_templates or {}) do
    local t=template_of(id)
    if t then list[#list+1]=t;parts[#parts+1]=id..':'..t.name..':'..tostring(t.icon) end
  end
  local signature=table.concat(parts,'|')
  if bar.open_templates and bar.open_templates.tags.signature==signature then return end
  if bar.open_templates then bar.open_templates.destroy() end
  local tabs=bar.add{type='flow',name='open_templates',direction='horizontal',tags={signature=signature}}
  tabs.style.vertical_align='center';tabs.style.left_margin=12;tabs.style.horizontal_spacing=2
  for _,t in ipairs(list) do
    -- The tab of the template the Edit window shows could only do nothing: greyed out, and it says so.
    local open=t.id==current and shown
    local button=tabs.add{type='button',caption=(t.icon and ('[img='..t.icon..'] ') or '')..t.name,toggled=t.id==current,
      enabled=not open,tags={action='library_select',id=t.id},
      tooltip=open and (t.name..' is open in the Edit window.') or ('Switch to '..t.name)}
    button.style.height=28;button.style.padding=4;button.style.minimal_width=0
    M.reference_remove(tabs,{tags={action='tab_close',id=t.id},tooltip='Close this tab (the template stays in the library)'}).style.right_margin=6
  end
end
function M.sample_action(player,spec)
  local button=M.meta_bar(player).sample_edits
  button.visible=spec~=nil
  if spec then
    button.caption=spec.caption
    button.tags={action=spec.action,id=spec.id}
  end
end
return M
