local slot_tuning=require('__fabric-ui-playground__/slot_tuning')
local runtime=require("__fabric-ui-playground__/runtime")
local world_areas=require("__fabric-ui-playground__/world_areas")
local navigation=require("__fabric-ui-playground__/navigation")
local components=require("__fabric-ui-playground__/components")
local overrides=require("__fabric-ui-playground__/overrides")
local hand=require('__fabric-ui-playground__/hand')
local highlight_styles=require("__fabric-ui-playground__/world").styles
local M = {root="fabric_ui_playground", revision="35"}
local ROW_HEIGHT, ROW_STEP, LIST_TOP = 36, 40, 52
local Slots=require('__fabric-ui-playground__/slots')
local usages=require('__fabric-ui-playground__/usages')
local function row_step(item)
  local t=item.template_id and runtime.template(item.template_id)
  local list=t and Slots.list(t) or {}
  local n,groups,last=#list,0,nil
  for _,e in ipairs(list) do if e.group and e.group~=last then groups=groups+1 end;last=e.group end
  return ROW_STEP+(n>0 and (8+n*32+groups*24) or 0)+(item.pending_slots and 52 or 0)
end
local function total_height(items) local n=0;for _,item in ipairs(items) do n=n+row_step(item) end;return n end
local function visible_items(state)
  local items=(state.drag and state.drag.preview) or (state.pending_order and state.pending_order.preview) or (state.placement and state.placement.order) or state.items
  if state.placement then
    local copy={};local found=false;for _,ref in ipairs(items) do if ref.placement_draft then copy[#copy+1]=state.placement.row;found=true else copy[#copy+1]=ref end end
    if not found then copy[#copy+1]=state.placement.row end;items=copy
  end
  local actual={};for _,ref in ipairs(state.items or {}) do actual[ref.id]=ref end
  do local kept={};for _,ref in ipairs(items) do if ref.slot==nil then kept[#kept+1]=ref end end;items=kept end -- a slot fill is listed in its slot
  local resolved={};for _,ref in ipairs(items) do local item=actual[ref.id] or ref;local draft=state.pending_slots and state.pending_slots[item.id];if draft then local copy={};for k,v in pairs(item) do copy[k]=v end;copy.slot_assignments=draft.assignments;copy.pending_slots=true;item=copy end;resolved[#resolved+1]=item end;items=resolved
  if state.workspace=='world' and state.camera_area and not (state.pending_neighbors==true or (state.pending_neighbors==nil and state.camera_area.neighbors_expanded)) then
    local out={};local group
    for _,ref in ipairs(items) do
      if ref.neighbor and not ref.neighbor_group then
        if not group then group={id=-state.camera_area.id,neighbor_group=true,neighbor=true,name='Neighbors',icon='utility/list_view',members={},patches={}};out[#out+1]=group end
        group.members[#group.members+1]=ref
        for _,patch in ipairs(ref.patches or {}) do group.patches[#group.patches+1]=patch end
      else out[#out+1]=ref end
    end
    return out
  end
  return items
end
local function slot_height(state)
  local t=state.parent_template;if not t then return 0 end
  local height=96+#(t.slot_definitions or {})*44+(t.slot_eligible and 36 or 0)
  for i in ipairs(t.slot_definitions or {}) do if Slots.fill_ref(t.children,i) then height=height+40 end end
  if t.is_origin then height=height+60+32*#runtime.links.edited(t) end -- the "Neighbour links" rows
  return height
end
-- The base grid's row above the references (M.grid_row): a frame of 40 and the gap after it.
local function grid_height(state) local t=state.parent_template;return (t and t.origin_id and state.workspace=='collection') and 44 or 0 end
local function list_top(state) return LIST_TOP+((state.workspace=="collection" or state.world_camera_mode) and 28 or 0)+(state.parent_template and 92 or 0)+slot_height(state)+grid_height(state) end
local WINDOW_WIDTH, ROW_WIDTH, NAME_WIDTH = 420, 396, 272
local icons = {
  ["Iron Plate Pickup"]="item/iron-plate",
  ["Copper Plate Pickup"]="item/copper-plate",
  ["Steel Dropoff"]="item/steel-plate",
}

-- The closed "Placed by hand" line under the templates of an instance.
local HAND_ROOM=40
local function hand_room(state) return state.workspace=='world' and state.camera_area and HAND_ROOM or 0 end
local function refresh_hand(player,state)
  local footer=player.gui.screen[M.root.."_footer"]
  local button=footer and footer.hand_row
  if not button then return end
  local count=hand.count(state)
  button.visible=hand_room(state)>0
  button.caption='Placed by hand  ·  '..(count==0 and 'nothing' or (count..(count==1 and ' object' or ' objects')))
  button.toggled=hand.is_open(player)
  button.tooltip='What you built in this instance yourself. It belongs to the instance and to no template.\n'
    ..(hand.is_open(player) and 'Click to close the list.' or 'Click to see it by kind, or to stitch some of it into a template.')
end
local function row_name(id) return M.root.."_row_"..id end

function M.close(player)
  components.sample_action(player,nil)
  -- Clean up controls from the discarded scrolling experiment on reload.
  for _, suffix in ipairs({"_scroll","_thumb"}) do
    local old=player.gui.screen[M.root..suffix]
    if old then old.destroy() end
  end
  for _, element in pairs(player.gui.screen.children) do
    if element.name == M.root or element.name == 'fabric_edit_placement' or element.name == overrides.panel_name or element.name == hand.panel_name or element.name == M.root.."_tuning" or element.name == M.root.."_footer" or element.name == M.root.."_review" or element.tags.fabric_ui_row or element.tags.fabric_slot_grip then element.destroy() end
  end
end

-- Restore the composite window's stacking without moving or rebuilding rows.
function M.raise_rows(player,state)
  for _, item in ipairs(visible_items(state)) do
    local row=player.gui.screen[row_name(item.id)]
    if row then row.bring_to_front() end
  end
  if state.drag then
    local active=player.gui.screen[row_name(state.drag.id)]
    if active then active.bring_to_front() end
  end
  local footer=player.gui.screen[M.root.."_footer"]
  if footer then footer.bring_to_front() end
  local review=player.gui.screen[M.root.."_review"]
  if review then review.bring_to_front() end
  for _,element in pairs(player.gui.screen.children) do if element.tags.fabric_slot_grip then element.bring_to_front() end end
  local panel=player.gui.screen[M.root.."_tuning"]
  if panel then panel.bring_to_front() end
  local detail=player.gui.screen[overrides.panel_name]
  if detail then detail.bring_to_front() end
  local by_hand=player.gui.screen[hand.panel_name]
  if by_hand then by_hand.bring_to_front() end
  for _,name in ipairs({'fabric_ui_metadata','fabric_ui_category','fabric_ui_add_template','fabric_template_picker','fabric_position_picker','fabric_remove_confirm','fabric_edit_placement','fabric_usages','fabric_slot_picker','fabric_anchor_prompt'}) do
    local modal=player.gui.screen[name];if modal then modal.bring_to_front() end
  end
end

function M.layout(player, state, moving_id, raise_rows)
  local root=player.gui.screen[M.root]
  if not root then return end
  local scale=player.display_scale
  local origin=root.location
  local row_offset=0
  for i, item in ipairs(visible_items(state)) do
    local row=player.gui.screen[row_name(item.id)]
    if row then
      if item.id ~= moving_id then
        local x=math.floor(origin.x+12*scale)
        local y=math.floor(origin.y+(list_top(state)+row_offset)*scale)
        if row.location.x ~= x or row.location.y ~= y then row.location={x=x,y=y} end
      end
    end
    row_offset=row_offset+row_step(item)
  end
  local footer=player.gui.screen[M.root.."_footer"]
  if footer then
    footer.apply_order.visible=state.pending_order~=nil or state.pending_neighbors~=nil
    footer.apply_order.caption=state.pending_neighbors~=nil and "Apply changes" or "Apply order"
    footer.style.height=((state.pending_order or state.pending_neighbors~=nil) and 76 or 36)+hand_room(state)
    root.style.height=(list_top(state)+52)+total_height(visible_items(state))+((state.pending_order or state.pending_neighbors~=nil) and 40 or 0)+hand_room(state)
    footer.location={x=math.floor(origin.x+12*scale),
      y=math.floor(origin.y+(list_top(state)+4+total_height(visible_items(state)))*scale)}
  end
  local review=player.gui.screen[M.root.."_review"]
  if review then review.location={x=math.floor(origin.x+12*scale),y=math.floor(origin.y+72*scale)} end
  M.layout_slot_grips(player,state)
  if raise_rows then M.raise_rows(player,state) end
end

-- The slot rows' tops inside the window: the slot manager starts 36 above its end (the "References" label and gaps),
-- its "Slots" label takes 28, each row its frame height and a gap of 4.
local function slot_row_tops(state)
  local t=state.parent_template;local tops={}
  local y=list_top(state)-slot_height(state)-36+28
  for i in ipairs(t and t.slot_definitions or {}) do
    tops[i]=y;y=y+(Slots.fill_ref(t.children,i) and 80 or 40)+4
  end
  return tops,y
end
function M.layout_slot_grips(player,state)
  local root=player.gui.screen[M.root];if not root then return end
  local scale=player.display_scale;local tops=slot_row_tops(state)
  local tune=slot_tuning.values(state,'slots')
  for i,top in pairs(tops) do
    local frame=player.gui.screen[M.root..'_slotgrip_'..i]
    if frame and not (state.slot_drag and state.slot_drag.slot==i) then
      frame.where.visible=false
      frame.location={x=math.floor(root.location.x+(12+4)*scale),y=math.floor(root.location.y+(top+4+(tune.row_y or 0))*scale)}
    end
  end
end
-- Where a dragged slot grip would put its slot: the row whose middle it has passed.
function M.slot_drop(player,state,slot,y)
  local root=player.gui.screen[M.root];if not root then return slot end
  local tops,bottom=slot_row_tops(state)
  local local_y=(y-root.location.y)/player.display_scale+14
  local to=1
  for i,top in ipairs(tops) do
    local next_top=tops[i+1] or bottom
    if local_y>=(top+next_top)/2 then to=i+1 end
  end
  return math.max(1,math.min(#tops,to))
end

function M.move(player, state, id, y)
  local root=player.gui.screen[M.root]
  if not root then return end
  local local_y=(y-root.location.y)/player.display_scale-list_top(state)
  local destination,offset=1,0
  for i,item in ipairs(visible_items(state)) do
    if local_y>=offset+row_step(item)/2 then destination=i+1 end
    offset=offset+row_step(item)
  end
  destination=math.max(1,math.min(#visible_items(state),destination))
  state.drag=state.drag or {id=id,tick=game.tick}
  state.drag.destination=destination
  state.drag.preview=state.drag.preview or {table.unpack(visible_items(state))}
  local list=state.drag.preview
  for i,item in ipairs(list) do if item.id==id then table.remove(list,i);table.insert(list,destination,item);break end end
  local target=state.workspace=="collection" and state.parent_template or state.camera_area
  state.items=target and (state.workspace=="collection" and target.children or target.items) or {}
  state.world_demo.groups=target and (state.workspace=="collection" and target.area.groups or target.groups) or {}
  -- Never reposition the frame currently controlled by the mouse.
  M.layout(player,state,id)
end

local tuning_fields={
  {key="row_offset",label="Whole row ↑ / ↓",default=-5,min=-12,max=12},
  {key="icon_offset",label="Icon ↑ / ↓",default=1,min=-8,max=8},
  {key="text_offset",label="Text ↑ / ↓",default=0,min=-8,max=8},
  {key="control_offset",label="Grip and × ↑ / ↓",default=1,min=-8,max=8},
  {key="icon_size",label="Icon size",default=24,min=16,max=28},
}
local function tuning(state)
  state.tuning=state.tuning or {}
  for _, f in ipairs(tuning_fields) do
    if state.tuning[f.key]==nil then state.tuning[f.key]=f.default end
  end
  return state.tuning
end
local function offset(element,value)
  element.style.top_margin=value
  element.style.bottom_margin=-value
end
function M.apply_tuning(player,state)
  slot_tuning.apply(player.gui.screen[M.root],state)
  local t=tuning(state)
  for _, item in ipairs(visible_items(state)) do
    local row=player.gui.screen[row_name(item.id)]
    if row and row.contents then
      local c=row.contents
      offset(c,t.row_offset)
      offset(c.icon_slot,t.icon_offset)
      c.icon_slot.icon.style.size=t.icon_size
      offset(c.item_name,t.text_offset)
      offset(c.grip,t.control_offset)
      offset(c.remove,t.control_offset)
    end
  end
end
function M.show_tuning(player,state)
  local old=player.gui.screen[M.root.."_tuning"]
  if old then old.destroy(); return end
  local change_mode=state.tuning_target=="changes" or
    (not state.tuning_target and player.gui.screen[overrides.panel_name]~=nil)
  local slot_mode=state.tuning_target=="slots" or state.tuning_target=="slot_previews"
  local header_mode=state.tuning_target=="header"
  state.tuning_target=slot_mode and state.tuning_target or (header_mode and "header" or (change_mode and "changes" or "references"))
  local fields=slot_mode and slot_tuning.fields_for(state.tuning_target) or header_mode and navigation.tuning_fields or (change_mode and overrides.tuning_fields or tuning_fields)
  local t=slot_mode and slot_tuning.values(state,state.tuning_target) or header_mode and navigation.tuning(state) or (change_mode and overrides.tuning(state) or tuning(state))
  local panel=player.gui.screen.add{type="frame",name=M.root.."_tuning",direction="vertical"}
  components.titlebar(panel,{title="Live UI tuning",close_tags={action="tuning"}})
  panel.add{type="drop-down",name="tuning_target",items={"Reference rows","Change rows","Fabric title","Slot rows","Slot preview rows"},
    selected_index=slot_mode and (state.tuning_target=="slots" and 4 or 5) or header_mode and 3 or (change_mode and 2 or 1),tags={action="tuning_target"}}
  if not change_mode and not header_mode and not slot_mode then
  panel.add{type="label",caption="World highlight"}
  panel.add{type="drop-down",name="highlight_style_picker",items=highlight_styles,
    selected_index=state.highlight_style or 5,tags={action="highlight_style"}}
  panel.add{type="label",caption="Choose a style, then hover a linked row."}
  panel.add{type="button",caption="Restore demo rows",tags={action="restore_world_rows"}}
  panel.add{type="line"}
  end
  panel.add{type="label",caption="Negative = up · changes apply immediately"}
  for _, f in ipairs(fields) do
    local line=panel.add{type="flow",direction="horizontal"}
    line.style.vertical_align="center"
    line.add{type="label",caption=f.label}.style.width=170
    local minus=line.add{type="button",caption="−",tags={action="tune",key=f.key,delta=-1}}
    minus.style.width=28; minus.style.padding=0
    line.add{type="label",name="tuning_value",caption=tostring(t[f.key])}.style.width=32
    local plus=line.add{type="button",caption="+",tags={action="tune",key=f.key,delta=1}}
    plus.style.width=28; plus.style.padding=0
  end
  panel.add{type="button",caption="Done",tags={action="tuning"}}
  local root=(header_mode and player.gui.screen.fabric_ui_controls) or player.gui.screen[overrides.panel_name] or player.gui.screen[M.root] or panel
  local scale=player.display_scale
  local x=root.location.x+(WINDOW_WIDTH+8)*scale
  if x+350*scale>player.display_resolution.width then x=root.location.x-350*scale end
  panel.location={x=math.max(0,x),y=math.max(0,math.min(root.location.y,player.display_resolution.height-540*scale))}
end
function M.select_tuning(player,state,index)
  local panel=player.gui.screen[M.root.."_tuning"]
  if panel then panel.destroy() end
  state.tuning_target=({"references","changes","header","slots","slot_previews"})[index] or "references"
  M.show_tuning(player,state)
end
function M.adjust(player,state,element)
  local slot_mode=state.tuning_target=="slots" or state.tuning_target=="slot_previews"
  local header_mode=state.tuning_target=="header"
  local change_mode=state.tuning_target=="changes"
  local t=slot_mode and slot_tuning.values(state,state.tuning_target) or header_mode and navigation.tuning(state) or (change_mode and overrides.tuning(state) or tuning(state))
  for _, f in ipairs(slot_mode and slot_tuning.fields_for(state.tuning_target) or header_mode and navigation.tuning_fields or (change_mode and overrides.tuning_fields or tuning_fields)) do
    if f.key==element.tags.key then
      t[f.key]=math.max(f.min,math.min(f.max,t[f.key]+element.tags.delta))
      element.parent.tuning_value.caption=tostring(t[f.key])
      if header_mode then navigation.apply_tuning(player,state)
      elseif change_mode then overrides.apply_tuning(player,state) else M.apply_tuning(player,state) end
      return
    end
  end
end

-- The three switches of a slot fill (Slots.fill), as a reference row has them: shown or hidden, ghosts or built,
-- and fixed in the slot (part of the template) or only a preview there. Built fresh with the row it sits in.
local function fill_switches(parent,t,fill,slot_name)
  local filler=runtime.template(fill.template_id);local name=filler and filler.name or fill.name
  local display=runtime.reference_display(t,fill);local hidden=display=='hidden'
  local belongs=fill.preview_only and ('It only shows what could stand in '..slot_name..'; the slot stays open.') or ('It is fixed in '..slot_name..', however it is shown.')
  local eye=parent.add{type='sprite-button',name='fill_show',sprite=hidden and 'utility/close_black' or 'fabric-ui-eye',style='tool_button',
    tags={action='ref_toggle',id=fill.id},tooltip=(hidden and (name..' is hidden here'..M.grid_note(t,fill)..'. Click to show it. ') or (name..' is shown here. Click to hide it. '))..belongs}
  eye.style.size=28
  local built=parent.add{type='sprite-button',name='fill_built',sprite='utility/ghost_cursor',style='tool_button',toggled=display=='built',
    tags={action='ref_built',id=fill.id},tooltip=display=='built' and (name..' is really built here. Click to show it as ghosts. '..belongs)
      or (name..(hidden and (' is hidden'..M.grid_note(t,fill)..'.') or ' is shown as ghosts.')..' Click to build it here for real. '..belongs)}
  built.style.size=28
  local member=parent.add{type='sprite-button',name='fill_member',sprite='utility/check_mark',style='tool_button',toggled=not fill.preview_only,
    tags={action='ref_member',id=fill.id},
    tooltip=fill.preview_only and (name..' is only a preview in '..slot_name..': whoever uses '..t.name..' can still fill the slot. Click to fix it there: every instance builds it, and the slot is no longer offered or passed on (after Stitch).')
      or (name..' is fixed in '..slot_name..': every instance of '..t.name..' builds it, and the slot is not offered or passed on. Click to make it a preview only; the slot opens again after Stitch.')}
  member.style.size=28
  return hidden
end

local function create_row(player,item,state)
    local row=components.reference_frame(player.gui.screen,{name=row_name(item.id), direction="vertical",
      tags={fabric_ui_row=true, id=item.id}})
    row.style.width=ROW_WIDTH
    row.style.height=row_step(item)-4
    row.style.padding=4
    row.style.vertical_align="top"
    local contents=row.add{type="flow", name="contents", direction="horizontal"}
    contents.style.margin=0
    contents.style.padding=0
    contents.style.height=28
    contents.style.horizontal_spacing=4
    contents.style.vertical_align="center"
    local slot=contents.add{type="flow",name="icon_slot",direction="horizontal"}
    slot.style.size=28
    slot.style.vertical_align="center"
    slot.style.horizontal_align="center"
    local icon=slot.add{type="sprite", name="icon", sprite=item.icon or icons[item.name] or "item/blueprint"}
    icon.style.size=28
    icon.style.margin=0
    icon.style.stretch_image_to_widget_size=true
    local name=contents.add{type="label", name="item_name", caption=item.name, tooltip=item.name.." · Click to locate and inspect", style="bold_label"}
    name.style.margin=0
    name.style.height=28
    name.style.vertical_align="center"
    name.style.width=NAME_WIDTH
    name.style.single_line=true
    name.style.horizontally_stretchable=false
    name.style.horizontally_squashable=false
    local grip=contents.add{type="empty-widget", name="grip", style="draggable_space_in_train_schedule", tooltip="Drag to reorder"}
    grip.style.margin=0
    grip.style.width=60
    grip.style.height=28
    grip.drag_target=row
    local show=contents.add{type='sprite-button',name='show',sprite='fabric-ui-eye',style='tool_button',tags={action='ref_toggle',id=item.id}}
    show.style.size=28;show.style.margin=0;show.visible=false
    local built=contents.add{type='sprite-button',name='built',sprite='utility/ghost_cursor',style='tool_button',tags={action='ref_built',id=item.id}}
    built.style.size=28;built.style.margin=0;built.visible=false
    local member=contents.add{type='sprite-button',name='member',sprite='utility/check_mark',style='tool_button',tags={action='ref_member',id=item.id}}
    member.style.size=28;member.style.margin=0;member.visible=false
    local remove=components.reference_remove(contents,{name="remove",
      tags={action="remove", id=item.id}, tooltip="Remove "..item.name})
    remove.style.margin=0
    remove.style.width=16
    remove.style.height=28
    remove.visible=not item.neighbor and not item.origin
    if item.placement_draft then name.style.font_color={1,.75,.25};name.tooltip='Not added yet · click to see where it lands · drag to choose priority';remove.tags={action='placement_close'} end
    if item.neighbor then name.style.font_color={0.55,0.8,1};name.tooltip="Neighbor contribution · built only where this instance has room, whatever the order" end
    local function enable_hover(element)
      element.raise_hover_events=true
      for _, child in pairs(element.children) do enable_hover(child) end
    end
    local host=item.template_id and runtime.template(item.template_id)
    local entries=host and Slots.list(host) or {}
    -- In a template editor every slot line says whether the slot is passed on to whoever uses this template.
    local editing=state and state.parent_template and state.workspace=='collection'
    if #entries>0 then
      local slots=row.add{type='flow',name='slots',direction='vertical'};slots.style.left_margin=24;slots.style.vertical_spacing=4;slots.style.top_margin=4
      local last
      for _,slot in ipairs(entries) do local i=slot.key
        if slot.group and slot.group~=last then
          local head=slots.add{type='label',name='group_'..#slots.children,caption='From '..slot.group,style='caption_label'}
          head.style.height=20;head.tooltip='Slots of '..slot.group..', passed on by '..host.name
        end
        last=slot.group
        local line=slots.add{type='flow',name='line_'..tostring(i),direction='horizontal'};line.style.height=28;line.style.vertical_align='center'
        local label=line.add{type='label',raise_hover_events=true,tags={action='slot_patches',id=item.id,slot=i}}
        label.style.width=66;label.style.height=28;label.style.vertical_align='center'
        local names={'Empty'};local ids={0};local selected=1
        local assignment=item.slot_assignments and item.slot_assignments[i]
        -- In a template editor a slot of a reference is filled by a slot fill of the template being edited.
        local fill=editing and Slots.fill_ref(state.parent_template.children,'r'..item.id..'.'..tostring(i))
        if fill then assignment=fill.template_id end
        for _,t in ipairs(Slots.choices(host,slot)) do
          names[#names+1]='[img='..t.icon..'] '..t.name;ids[#ids+1]=t.id
          if t.id==assignment then selected=#ids end
        end
        if assignment and selected==1 then names[#names+1]='Unavailable · '..(runtime.template(assignment).name);ids[#ids+1]=assignment;selected=#ids end
        local active=slot.active
        if not active then names={slot.anchor and 'Commit or reselect the source anchor' or 'Select an anchor in the source template'};ids={0};selected=1 end
        if editing then
          local filled=assignment~=nil and not (fill and fill.preview_only);local context=item.preview_only
          local passed=not filled and not context and Slots.passed(item,i)
          local owner=state.parent_template.name
          local pass=line.add{type='sprite-button',name='pass',sprite='utility/export_slot',style='tool_button',toggled=passed,enabled=not filled and not context,
            tags={action='slot_pass',id=item.id,slot=i},
            tooltip=context and (host.name..' is only context here, so its slots are not passed on. Make it part of '..owner..' to pass them on.')
              or filled and ((fill and 'Fixed here, so whoever uses '..owner..' cannot choose it. Make the fill a preview only, or empty the slot, to pass it on.' or 'Filled here, so whoever uses '..owner..' cannot choose it. Empty it to pass it on.'))
              or passed and ('Passed on: every instance of '..owner..' can fill this slot.\nClick to keep it inside '..owner..'. After Stitch, instances that filled it lose what they put there.')
              or ('Kept inside '..owner..': its instances do not see it.\nClick to pass it on.')}
          pass.style.size=28
        end
        local picker=line.add{type='button',caption=names[selected],enabled=active,raise_hover_events=true,tags={action='slot_open',id=item.id,slot=i}}
        picker.style.width=editing and (fill and 94 or 190) or 222;picker.style.horizontal_align='left';picker.tooltip=names[selected]
        if fill then fill_switches(line,state.parent_template,fill,slot.short or slot.name) end
        line.add{type='sprite-button',sprite='utility/rename_icon',style='tool_button',enabled=assignment~=nil,tags={action='library_select',id=assignment},tooltip=assignment and 'Edit this template' or 'Nothing is chosen for this slot yet, so there is no template to edit'}.style.size=28
        components.reference_remove(line,{enabled=assignment~=nil,tags={action='slot_assign',id=item.id,slot=i,value=0},tooltip=assignment and 'Empty this slot' or 'This slot is already empty'})
      end
      if item.pending_slots then local apply=slots.add{type='button',caption='Apply',tags={action='slot_apply',id=item.id}};apply.style.width=348;apply.style.height=36;apply.style.top_margin=8 end
    end
    enable_hover(contents)
end

function M.refresh_summary(player,state)
  local root=player.gui.screen[M.root]
  if root and state.parent_template then M.refresh_grid_row(root,state.parent_template) end
  if root and state.parent_template and root.editing_subject then
    local count=overrides.pending_count(state.parent_template)
    local subject=state.parent_template.name.." ("..(state.parent_template.category or "Base Grid")..")"
    root.editing_subject.template_name.tooltip=subject
    root.editing_subject.template_name.caption=subject
    local review=player.gui.screen[M.root.."_review"]
    if review then
      review.review_changes.enabled=count>0
      review.review_changes.tooltip=count>0 and "" or "Nothing to review: this template equals what is stored."
    end
    root.editing_subject.pending_count.caption=(count>0 and "[color=1,0.72,0.3]•[/color]  " or "")..count.." pending "..(count==1 and "change" or "changes")
  end
end

local function update_slot_badges(row,item,host)
  if not row.slots then return end
  local counts={}
  for _,patch in ipairs(item.patches or {}) do
    if patch.slot then counts[patch.slot]=(counts[patch.slot] or 0)+1 end
  end
  for _,slot in ipairs(Slots.list(host)) do
    local i=slot.key
    local line=row.slots['line_'..tostring(i)];if not line then break end
    local label=line.children[1]
    local count=counts[i] or 0
    local caption=(slot.short or slot.name)..(count>0 and ' [color=1,0.72,0.3]•[/color]' or '')
    local tooltip=count>0 and (count..' slot patches · click to inspect') or 'No patches in this slot'
    if label.caption~=caption then label.caption=caption end
    if label.tooltip~=tooltip then label.tooltip=tooltip end
    -- Clickable only while there is something to inspect: a click on an empty slot's name could only do nothing.
    local action=count>0 and 'slot_patches' or nil
    if label.tags.action~=action then label.tags=action and {action=action,id=item.id,slot=i} or {} end
  end
end

function M.refresh_rows(player,state)
  local root=player.gui.screen[M.root]
  if not root then return end
  local wanted={}
  -- Parts the robot plan of this instance waits on, per reference (listed as "Waits" in its changes).
  local waits=state.workspace=='world' and state.camera_area and runtime.robot_wait_counts(state.camera_area) or {}
  for _, item in ipairs(visible_items(state)) do
    wanted[item.id]=true
    local row=player.gui.screen[row_name(item.id)]
    local host=item.template_id and runtime.template(item.template_id)
    local revision=helpers.table_to_json({host and host.slot_definitions or {},host and Slots.list(host) and helpers.table_to_json((function() local k={} for _,e in ipairs(Slots.list(host)) do k[#k+1]=e.name..'|'..tostring(e.active) end return k end)()) or '',item.slots_kept or {},state.workspace or '',(function()
      -- the slot fills of this reference: what fills them, whether fixed, how shown
      local t=state.parent_template;local k={}
      if t and state.workspace=='collection' then for _,r in ipairs(t.children) do if r.slot~=nil and tostring(r.slot):match('^r'..item.id..'%.') then
        k[#k+1]=tostring(r.slot)..'='..r.template_id..(r.preview_only and 'c' or 'p')..runtime.reference_display(t,r)
      end end end
      return table.concat(k,',') end)(),item.slot_assignments or {},item.pending_slots or false,item.name,item.placement_draft or false,runtime.store().slot_revision or 0})
    if row and row.tags.slot_revision~=revision then row.destroy();row=nil end
    if not row then create_row(player,item,state);row=player.gui.screen[row_name(item.id)];row.tags={fabric_ui_row=true,id=item.id,slot_revision=revision} end
    update_slot_badges(row,item,host)
    local count=overrides.count(item)
    -- Parts of a neighbour that have no room in this instance: the row shows the dot, its panel lists them.
    local refused=item.neighbor and state.workspace=='world' and state.camera_area
      and #runtime.neighbor_left(state.camera_area,type(item.neighbor)=='number' and item.neighbor or nil) or 0
    local waiting=0
    if item.neighbor_group then for _,member in ipairs(item.members or {}) do waiting=waiting+(waits[member.id] or 0) end else waiting=waits[item.id] or 0 end
    local label=player.gui.screen[row_name(item.id)].contents.item_name
    label.caption=item.name..(item.placement_draft and " [color=1,0.75,0.25](Draft)[/color]" or "")..(item.preview_only and " [color=0.55,0.8,1](context)[/color]" or "")..((count>0 or refused>0 or waiting>0) and "  [color=1,0.72,0.3]•[/color]" or "")
    local eye=row.contents.show;local built=row.contents.built;local member=row.contents.member;local t=state.parent_template
    if eye and built and member then
      -- Two display switches per reference in the template editor: shown or hidden, and built or ghosts. They take
      -- their room from the drag grip (60) and the name, so the row keeps its width.
      local shown_here=state.workspace=='collection' and t and not item.placement_draft and not item.neighbor and not item.origin and true or false
      local display=shown_here and runtime.reference_display(t,item) or nil
      local hidden=display=='hidden'
      eye.visible=shown_here;built.visible=shown_here;member.visible=shown_here
      row.contents.grip.style.width=shown_here and 28 or 60;label.style.width=shown_here and NAME_WIDTH-64 or NAME_WIDTH
      -- The third switch is the one that is not display: pressed in, the reference is part of the template (Stitch
      -- stores it, every instance builds it); out, it is context only. Like any edit it reaches the World at Stitch.
      member.toggled=not item.preview_only
      local cycle=item.preview_only and t and item.template_id and runtime.depends(item.template_id,t.id)
      member.enabled=not cycle
      member.tooltip=cycle and (item.name..' is context only. It contains '..t.name..', so it cannot become part of it.')
        or item.preview_only
        and (item.name..' is context only: Stitch does not store it and the World does not build it. Click to make it part of this template; the instances build it after Stitch.')
        or (item.name..' is part of this template: every instance builds it. Click to make it context only; the instances lose it after Stitch.')
      eye.sprite=hidden and 'utility/close_black' or 'fabric-ui-eye'
      -- A row says two different things and each has one place. Whether the reference belongs to the template
      -- (stored by Stitch, placed in the World) is the one word behind its name. How it is shown here is told by
      -- the two buttons alone: no second word for it behind the name.
      local belongs=item.preview_only and 'It is not part of this template: Stitch does not store it.' or 'It is part of this template, however it is shown.'
      local grid=shown_here and M.grid_note(t,item) or ''
      eye.tooltip=hidden and (item.name..' is hidden here'..grid..'. Click to show it. '..belongs) or (item.name..' is shown here. Click to hide it. '..belongs)
      built.toggled=display=='built'
      built.tooltip=display=='built' and (item.name..' is really built here, so the game shows its helpers. Click to show it as ghosts. '..belongs)
        or (item.name..(hidden and (' is hidden'..grid..'.') or ' is shown as ghosts.')..' Click to build it here for real. '..belongs)
      if hidden then label.caption='[color=0.55,0.55,0.55]'..label.caption..'[/color]' end
    end
    -- Removing a reference asks in its own row, no pop-up, in the words of where it stands: a template in the
    -- Library loses it as a pending edit, an instance in the World loses it at once.
    -- (Max, 2026-12-03: "yes build 1–4 and fix those five")
    local asking=state.remove_ask and state.remove_ask.id==item.id and state.remove_ask.workspace==state.workspace
    for _,child in ipairs{'item_name','grip','show','built','member','remove'} do
      local el=row.contents[child];if el and asking then el.visible=false end
    end
    if row.contents.remove_question then row.contents.remove_question.destroy() end
    if row.contents.remove_yes then row.contents.remove_yes.destroy() end
    if row.contents.remove_no then row.contents.remove_no.destroy() end
    if asking then
      local library=state.workspace=='collection' and state.parent_template
      local where=library and state.parent_template.name or 'this instance'
      local q=row.contents.add{type='label',name='remove_question',caption='Remove from '..where..'?',style='bold_label',
        tooltip=library and ('Removes '..item.name..' from '..where..'. It is a pending change: Discard brings it back; the World follows at Stitch.')
          or ('Removes '..item.name..' from this instance in the World now.')}
      q.style.width=NAME_WIDTH-180;q.style.font_color={1,0.63,0.1};q.style.single_line=true
      local yes=row.contents.add{type='button',name='remove_yes',caption='Remove',style='red_button',tags={action='remove_confirm',id=item.id},
        tooltip='Remove '..item.name..' from '..where..'.'}
      yes.style.width=88;yes.style.height=28
      local no=row.contents.add{type='button',name='remove_no',caption='Cancel',tags={action='remove_cancel',id=item.id},tooltip='Keep '..item.name..'.'}
      no.style.width=88;no.style.height=28
    elseif not row.contents.item_name.visible then
      row.contents.item_name.visible=true;row.contents.grip.visible=true
      row.contents.remove.visible=not item.neighbor and not item.origin
    end
    label.tooltip=(item.neighbor and "Neighbor · cannot be removed · built only where this instance has room\n" or "")..item.name..(count>0 and (" · "..count.." patches") or " · No patches")..(refused>0 and (" · "..refused..(refused==1 and " part has" or " parts have").." no room here") or "")..(waiting>0 and (" · robots wait on "..waiting..(waiting==1 and " part" or " parts")..": its spot is taken") or "")..(item.preview_only and "\nContext: shown beside this template to see how things fit, not part of it" or "").."\nClick to locate and inspect"
  end
  for _, element in pairs(player.gui.screen.children) do
    if element.tags.fabric_ui_row and not wanted[element.tags.id] then element.destroy() end
  end
  if state.override_selected and not wanted[state.override_selected] and not state.reviewing_parent then overrides.close(player,state) end
  root.style.height=(list_top(state)+52)+total_height(visible_items(state))+hand_room(state)
  root.list_space.style.height=total_height(visible_items(state))+8+hand_room(state)
  refresh_hand(player,state)
  M.refresh_summary(player,state)
  M.apply_tuning(player,state)
  M.layout(player,state,nil,true)
end

-- The base grid under a template has its own row above the references, with a reference row's display switches
-- and "Restore grid": shown or hidden, built or ghosts. It is named with what is part of it: a template made part
-- of the grid stands under every template on it, and a hidden reference to the same template does not hide it.
-- Max saw Universal request standing in Trash sender with its row hidden, not knowing it came with The Grid.
-- *"Und restore Grid, eine zweite Grid Option in jedem Template, Edit Template Window. Show grid only as ghosts.
-- Damit haben wir eine komplette Grid-Zeile, die mehrere Funktionen hat."* (Max, 2026-12-06)
local function grid_name(t)
  local origin,parts=runtime.base_grid_parts(t)
  if not origin then return nil end
  return origin.name..(parts[1] and (', with '..table.concat(parts,', ')) or ''),origin
end
function M.grid_row(root,t)
  local name,origin=grid_name(t);if not origin then return end
  local frame=components.reference_frame(root,{name='grid_row',direction='horizontal'})
  frame.style.width=ROW_WIDTH;frame.style.height=40;frame.style.padding=4;frame.style.bottom_margin=4
  local contents=frame.add{type='flow',name='contents',direction='horizontal'}
  contents.style.height=28;contents.style.horizontal_spacing=4;contents.style.vertical_align='center'
  local icon=contents.add{type='sprite',name='icon',sprite=origin.icon or 'item/blueprint'};icon.style.size=28;icon.style.stretch_image_to_widget_size=true
  -- 388 inside the frame: the icon, four switches of 28 and five gaps of 4 leave 228 for the name.
  local label=contents.add{type='label',name='grid_name',caption='Base grid · '..name,style='bold_label'}
  label.style.width=228;label.style.height=28;label.style.single_line=true;label.style.vertical_align='center'
  for _,b in ipairs{{'grid_show','fabric-ui-eye','toggle_underlay'},{'grid_built','utility/ghost_cursor','grid_built'},{'grid_floor','tile/refined-concrete','grid_floor'},{'grid_restore','utility/reset','restore_grid'}} do
    contents.add{type='sprite-button',name=b[1],sprite=b[2],style='tool_button',tags={action=b[3]}}.style.size=28
  end
  M.refresh_grid_row(root,t)
end
function M.refresh_grid_row(root,t)
  local row=root.grid_row;if not (row and row.valid and t.origin_id) then return end
  local c=row.contents;local name=grid_name(t);if not name then return end
  local display=runtime.grid_display(t);local hidden=display=='hidden'
  local own='It is not part of '..t.name..': Stitch stores nothing of it, and showing it is no change.'
  c.grid_name.caption=(hidden and '[color=0.55,0.55,0.55]' or '')..'Base grid · '..name..(hidden and '[/color]' or '')
  c.grid_name.tooltip='The base grid under '..t.name..': '..name..'. '..own
  c.grid_show.sprite=hidden and 'utility/close_black' or 'fabric-ui-eye'
  c.grid_show.tooltip=hidden and ('The base grid ('..name..') is hidden here. Click to show it.')
    or ('The base grid ('..name..') is shown here. Click to hide it.')
  c.grid_built.toggled=display=='built'
  c.grid_built.tooltip=display=='built' and ('The base grid is really built here, with power and roboport range; you can remove its parts to build there. Click to show it as ghosts. '..own)
    or ('The base grid is '..(hidden and 'hidden' or 'shown as ghosts')..' here. Click to build it here for real. '..own)
  -- The grid's floor (floor.lua): a setting of the grid, an edit until Stitch, followed by every instance on it.
  local grid=runtime.floor_grid(t);local Floor=runtime.floor
  local floor,stored=Floor.edited(t,grid),Floor.stored(grid)
  local pending=Floor.pending(t,grid)
  c.grid_floor.toggled=floor~='none'
  c.grid_floor.tooltip=(floor~='none' and ('Floor: '..Floor.caption(floor)..'. Every instance on '..grid.name..' gets it in its square, laid at once or as ghosts for the robots, on natural ground only. Click for no floor.')
    or ('Floor: none. Instances on '..grid.name..' get no floor; what was laid or ordered stays. Click to lay refined concrete.'))
    ..(pending and (' Changed from '..Floor.caption(stored):lower()..': one pending change, stored for the grid by Stitch, undone by Discard.') or ' Changing it is an edit: Stitch stores it for the grid.')
  local state=runtime.grid_restorable(t)
  local reason
  if display~='built' then reason=hidden and 'The base grid is hidden here: there is nothing built to restore. Show it with the eye first.'
    or 'The base grid is shown as ghosts here: there is nothing built to restore. Build it with the button beside this one first.'
  elseif not state or state.missing==0 then reason='Nothing of the base grid is missing here.'
  elseif state.free==0 then reason=state.missing..(state.missing==1 and ' part' or ' parts')..' of the base grid '..(state.missing==1 and 'is' or 'are')..' missing here, and none has room: your own objects or a reference stand there. Remove what stands there to make room.' end
  c.grid_restore.enabled=reason==nil
  c.grid_restore.tooltip=reason or ('Restore grid: builds again the '..state.missing..(state.missing==1 and ' part' or ' parts')..' of the base grid missing here, where the spot is free now'
    ..(state.missing>state.free and not state.rail_back and (' ('..(state.missing-state.free)..' have no room)') or '')..'. Your own objects stay as they are; nothing of '..t.name..' changes.')
end
-- What a hidden reference row adds when its template stands here anyway, as part of the shown base grid.
function M.grid_note(t,item)
  local origin=t and item.template_id and runtime.in_base_grid(t,item.template_id)
  if not origin then return '' end
  return (t.grid_as=='ghost' and ', but it is shown here anyway as ghosts, as part of the base grid (' or ', but it stands here anyway as part of the base grid (')
    ..origin.name..'); the eye on the Base grid row above hides the grid'
end
-- What the Edit window shows, so a button that would open the same thing can say it is open.
function M.shows(kind,id) return kind..' '..tostring(id) end
function M.build(player, state)
  state.drag=nil
  local old=player.gui.screen[M.root]
  if old then state.location=old.location end
  M.close(player)
  local root=player.gui.screen.add{type="frame", name=M.root, direction="vertical", raise_hover_events=true,
    tags={shows=state.parent_template and M.shows('template',state.parent_template.id)
      or state.camera_area and M.shows('instance',state.camera_area.id) or nil}}
  root.style.width=WINDOW_WIDTH
  root.style.padding=12
  local window_height=(list_top(state)+52)+total_height(visible_items(state))
  root.style.height=window_height
  local actions={}
  if state.parent_template then
    actions[#actions+1]={name='usages',sprite='fabric-ui-map-white',tags={action='show_usages'},tooltip='Show Usages'}
  elseif state.camera_area then
    actions[#actions+1]={name='neighbors',sprite='fabric-ui-neighbors-white',tags={action='toggle_neighbors'},tooltip='Group or expand neighbors'}
  end
  components.titlebar(root,{title=state.workspace=='collection' and 'Edit Template' or 'Edit Instance',close_tags={action='close'},icon_actions=actions})
  if state.parent_template then usages.button(player) end
  components.meta_bar(player)
  navigation.show(player,state)
  if state.workspace=="world" and state.world_camera_mode then
    local subject=root.add{type="flow",name="instance_subject",direction="horizontal"}
    subject.style.height=24; subject.style.vertical_align="center"; subject.style.width=ROW_WIDTH
    -- Deleting an instance takes it and everything on its square out of the World: it asks in this row, no pop-up.
    -- (Max, 2026-12-06: "Das müsste eigentlich auch so in dem Edit Instance Window einen Delete-Button geben für
    -- die gesamte Instance.")
    local cell=state.camera_area
    local ask=cell and state.instance_delete_ask and state.instance_delete_ask.cell==cell.id and state.instance_delete_ask
    if ask then
      local n=ask.objects
      local what=n..(n==1 and ' object' or ' objects')
      local hand=ask.by_hand>0 and (', '..ask.by_hand..' of them placed by hand') or ''
      local planned=(ask.planned or 0)>0 and (', and '..ask.planned..' planned '..(ask.planned==1 and 'part' or 'parts')..' not built yet') or ''
      local how=ask.robots and 'Robots take them away; the instance is gone at once.' or 'They are removed at once.'
      local held=ask.holding>0 and ('\n'..ask.holding..(ask.holding==1 and ' object holds' or ' objects hold')..' items or fluid, e.g. '
        ..ask.first_holding..(ask.robots and '; robots take it along.' or '; Fabric stops there and offers "Leave it there".')) or ''
      local question=subject.add{type='label',caption='Delete '..cell.name..'?',style='bold_label',
        tooltip='Deletes '..cell.name..' and everything on its square: '..what..hand..planned..'. '..how
          ..' What a neighbour reaches into the square stays. The square becomes free land.'..held}
      question.style.font_color={1,0.63,0.1};question.style.width=ask.by_hand>0 and 110 or 200
      question.style.maximal_width=ask.by_hand>0 and 110 or 200
      local yes=subject.add{type='button',caption='Delete',style='red_button',tags={action='instance_delete',id=cell.id,keep_hand=false},
        tooltip='Delete '..cell.name..' with all '..what..' on its square'..(ask.by_hand>0 and ', also what was placed by hand' or '')..'.'}
      yes.style.width=ask.by_hand>0 and 64 or 92;yes.style.height=24
      if ask.by_hand>0 then
        local keep=subject.add{type='button',caption='Keep hand-placed',tags={action='instance_delete',id=cell.id,keep_hand=true},
          tooltip='Delete '..cell.name..', but leave '..(ask.by_hand==1 and 'the object' or ('the '..ask.by_hand..' objects'))..' placed by hand standing where '..(ask.by_hand==1 and 'it is.' or 'they are.')}
        keep.style.width=136;keep.style.height=24
      end
      local no=subject.add{type='button',caption='Cancel',tags={action='instance_delete_cancel'},tooltip='Keep '..cell.name..'.'}
      no.style.width=ask.by_hand>0 and 70 or 92;no.style.height=24
    else
      subject.add{type="label",caption=cell and ((cell.icon and ("[img="..cell.icon.."] ") or "")..cell.name) or "Outside instance areas",
        style="bold_label"}
      if cell then
        subject.add{type="sprite-button",sprite="utility/rename_icon",
          style="mini_button_aligned_to_text_vertically_when_centered",
          tags={action="metadata_open"},tooltip="Edit instance name"}
        local gap=subject.add{type="empty-widget"};gap.style.horizontally_stretchable=true
        local delete=subject.add{type="sprite-button",sprite="utility/trash",style="tool_button_red",
          tags={action="instance_delete_ask"},tooltip="Delete "..cell.name.." and everything on its square, as if it had never been created. Asks first."}
        delete.style.width=24;delete.style.height=24;delete.style.padding=0
      end
    end
  end
  if state.workspace=="collection" then
    local subject=root.add{type="flow",name="editing_subject",direction="horizontal"}
    subject.style.height=24
    subject.style.vertical_align="center"
    local name=subject.add{type="label",name="template_name",
      caption=state.parent_template and state.parent_template.name or "Outside template areas",
      style="bold_label"}
    name.style.maximal_width=202
    name.tooltip=state.parent_template and state.parent_template.name or nil
    if state.parent_template then
      subject.add{type="sprite-button",name="edit_metadata",sprite="utility/rename_icon",
        style="mini_button_aligned_to_text_vertically_when_centered",
        tags={action="metadata_open"},tooltip="Edit name and category"}
      local gap=subject.add{type="empty-widget"}
      gap.style.horizontally_stretchable=true
      subject.style.horizontally_stretchable=true
      subject.add{type="label",name="pending_count",caption="",style="caption_label"}
    end
  end
  if state.parent_template then
    local slot=root.add{type="empty-widget",name="review_slot"}
    slot.style.height=36; slot.style.bottom_margin=24
    local review_frame=player.gui.screen.add{type="frame",name=M.root.."_review",direction="vertical",style="invisible_frame"}
    review_frame.style.padding=0; review_frame.style.width=ROW_WIDTH; review_frame.style.height=36
    local review=review_frame.add{type="button",name="review_changes",caption="[img="..components.icons.submit.."]  View Changes",tags={action="template_changes"}}
    review.style.width=ROW_WIDTH
    review.style.height=36
    local t=state.parent_template
    local manager=root.add{type='flow',direction='vertical'};manager.style.height=slot_height(state);manager.style.vertical_spacing=4
    local grips={}
    manager.add{type='label',caption='Slots',style='caption_label'}.style.height=24
    local function anchor_row(i,anchor,label)
      local fill=i>0 and Slots.fill_ref(t.children,i) or nil
      local preview=fill and runtime.template(fill.template_id)
      local frame
      if i>0 then
        frame=components.reference_frame(manager,{direction='vertical',raise_hover_events=true,tags={preview_anchor=i}})
        frame.style.width=396;frame.style.height=preview and 80 or 40
      end
      local line=(frame or manager).add{type='flow',direction='horizontal',raise_hover_events=true,tags={preview_anchor=i,slot_tune_kind='slots'}}
      line.style.height=28;line.style.width=388;line.style.horizontal_spacing=4;line.style.vertical_align='center'
      -- Deleting a slot takes what fills it out of every instance: the × asks in the row itself, no pop-up.
      -- (Max, 2026-12-02: "aus Versehen mit einem Klicken Slot gelöscht. Da hätte ich gerne eine Confirmation.")
      local ask=state.slot_delete_ask
      if i>0 and ask and ask.template==t.id and ask.slot==i then
        local uses=0
        for _,cell in ipairs(runtime.store().cells) do for _,ref in ipairs(cell.items or {}) do
          if ref.template_id==t.id and (ref.slot_assignments or {})[i] then uses=uses+1 end
        end end
        local question=line.add{type='label',name='slot_label',caption='Delete '..label..'?',style='bold_label',
          tooltip='Deletes '..label..' from '..t.name..'. What is filled into it is taken out of '..uses..(uses==1 and ' instance' or ' instances')..' in the World.'}
        question.style.width=192;question.style.font_color={1,0.63,0.1}
        local yes=line.add{type='button',caption='Delete',style='red_button',tags={action='slot_delete',slot=i},
          tooltip='Delete '..label..' and take what fills it out of '..uses..(uses==1 and ' instance' or ' instances')..'.'}
        yes.style.width=92;yes.style.height=28
        local no=line.add{type='button',caption='Cancel',tags={action='slot_delete_cancel',slot=i},tooltip='Keep '..label..'.'}
        no.style.width=92;no.style.height=28
      else
      if i>0 then
        -- Room for the drag grip. Factorio drags only whole windows, so the grip is its own small window laid over
        -- this spot (M.layout_slot_grips). (Max, 2026-12-05: "Ich muss die Spots reordern können auf … drag and drop handle.")
        local handle=line.add{type='empty-widget',name='slot_handle'};handle.style.width=16;handle.style.height=28
        grips[#grips+1]={slot=i,label=label}
      end
      local renaming=i>0 and state.slot_rename and state.slot_rename.template==t.id and state.slot_rename.slot==i
      if renaming then
        local field=line.add{type='textfield',name='slot_label',text=label,tags={rename_slot=i},tooltip='Enter or the check mark saves the name. An empty name gives the slot its number back.'}
        field.style.width=130;field.focus();field.select_all()
        line.add{type='sprite-button',name='slot_rename',sprite='utility/check_mark',style='tool_button',tags={action='slot_rename_save',slot=i},tooltip='Save the name'}.style.size=24
      else
        line.add{type='label',name='slot_label',caption=label..(anchor and ('  [entity='..anchor.name..']') or ' · inactive'),tooltip=label,style='bold_label',raise_hover_events=true,tags={preview_anchor=i}}.style.width=i>0 and 130 or 176
        if i>0 then line.add{type='sprite-button',name='slot_rename',sprite='utility/rename_icon',style='tool_button',tags={action='slot_rename_open',slot=i},tooltip='Rename '..label}.style.size=24 end
      end
      local space=line.add{type='empty-widget',raise_hover_events=true,tags={preview_anchor=i}};space.style.horizontally_stretchable=true
      local change=line.add{type='button',name='anchor_button',caption=anchor and 'Change anchor' or 'Select anchor',raise_hover_events=true,tags={action='slot_anchor_pick',slot=i,preview_anchor=i}}
      change.style.width=i>0 and (preview and 224 or 130) or 170;change.style.height=28
      local picking=state.anchor_pick
      if picking and picking.template_id==t.id and picking.slot==i then
        change.caption='Click an object…';change.tags={action='anchor_cancel',preview_anchor=i}
        change.tooltip='Click an object of this template on the map to make it the anchor. Click here to cancel.'
        change.style.font_color={1,0.63,0.1};change.style.hovered_font_color={1,0.63,0.1}
      end
      if i>0 and not preview then
        local button=line.add{type='button',name='preview_button',caption='Preview',enabled=anchor~=nil,raise_hover_events=true,tags={action='slot_preview_open',slot=i,preview_anchor=i}}
        button.style.width=90;button.style.height=28
      end
      if i>0 then components.reference_remove(line,{name='slot_remove',tags={action='slot_delete_ask',slot=i,preview_anchor=i},raise_hover_events=true,tooltip='Delete '..label..' and what fills it (asks first)'}) end
      end
      if preview then
        local row=components.reference_frame(frame,{direction='horizontal',raise_hover_events=true,tags={preview_anchor=i}})
        row.style.width=388;row.style.height=36
        local contents=row.add{type='flow',direction='horizontal',raise_hover_events=true,tags={preview_anchor=i,slot_tune_kind='slot_previews'}}
        contents.style.width=380;contents.style.height=28;contents.style.horizontal_spacing=4;contents.style.vertical_align='center'
        local icon=contents.add{type='sprite',name='preview_icon',sprite=preview.icon or 'item/blueprint',raise_hover_events=true,tags={preview_anchor=i}};icon.style.size=28
        -- The fill's one word is whether it is fixed in the slot; how it is shown is told by the switches alone.
        local context=fill and fill.preview_only or false
        local caption=preview.name..(context and ' [color=0.55,0.8,1](context)[/color]' or '')
        local name=contents.add{type='label',name='slot_label',caption=caption,style='bold_label',tooltip=preview.name,raise_hover_events=true,tags={preview_anchor=i}}
        name.style.width=196;name.style.single_line=true -- slot_tuning sets the final width; it must leave room for the switches and the Edit button
        if fill_switches(contents,t,fill,label) then name.caption='[color=0.55,0.55,0.55]'..caption..'[/color]' end
        contents.add{type='sprite-button',sprite='utility/rename_icon',style='tool_button',tags={action='library_select',id=preview.id},tooltip='Edit this template'}.style.size=28
        components.reference_remove(contents,{name='slot_remove',tags={action='slot_preview_remove',slot=i,preview_anchor=i},raise_hover_events=true,
          tooltip=context and ('Remove '..preview.name..' from '..label) or ('Take '..preview.name..' out of '..label..': a pending change, the slot opens again after Stitch')})
      end
    end
    for i,slot in ipairs(t.slot_definitions or {}) do anchor_row(i,slot.anchor,slot.name or ('Slot '..i)) end
    manager.add{type='button',caption='+ Add a Slot',enabled=#(t.slot_definitions or {})<32,tags={action='slot_add'}}.style.width=396
    manager.add{type='checkbox',caption='Can be filled into a slot',state=t.slot_eligible or false,enabled=#(t.slot_definitions or {})==0,tags={action='slot_eligible'}}
    if t.slot_eligible then anchor_row(0,t.slot_anchor,'Template anchor') end
    -- A base grid marks its roboports that link a new instance to a neighbour's robot network (link_ports.lua). They
    -- stand here as the template's own; the World builds one only while robots build a new instance beside one.
    if t.is_origin then
      local Links=runtime.links
      manager.add{type='label',caption='Neighbour links',style='caption_label',
        tooltip='Roboports marked here are not built with the rest of '..t.name..'. When robots build a new instance, the one on the side of a neighbour whose robots reach it stands as a ghost, joins both networks so the neighbour\'s material builds the new instance, and is removed once the new instance stands complete. One per side; the side is the one the roboport lies toward.'}.style.height=24
      for _,m in ipairs(Links.edited(t)) do
        local line=manager.add{type='flow',direction='horizontal'}
        line.style.height=28;line.style.width=388;line.style.vertical_align='center'
        local side=m.side:sub(1,1):upper()..m.side:sub(2)
        line.add{type='label',caption='[entity='..m.name..']  '..side..' link  ('..m.position.x..', '..m.position.y..')'}.style.width=300
        local gap=line.add{type='empty-widget'};gap.style.horizontally_stretchable=true
        line.add{type='sprite-button',sprite='entity/'..m.name,style='tool_button',toggled=true,tags={action='link_unmark',key=Links.key(m)},
          tooltip='Marked: this roboport links a new instance to the robot network of its neighbour to the '..m.side..' while robots build it, and is removed once the instance stands. In the World it is built only then. Click to unmark (a pending change until Stitch).'}.style.size=28
      end
      local picking=state.link_pick and state.link_pick.template_id==t.id
      local button=manager.add{type='button',caption=picking and 'Click a roboport…' or 'Mark a roboport as link',tags={action=picking and 'link_cancel' or 'link_pick'},
        tooltip=picking and ('Click a roboport of '..t.name..' on the map to mark it as the link toward the side it lies toward. Click here to cancel.')
          or ('Choose a roboport of '..t.name..' on the map as the link toward the neighbour on the side it lies toward. A pending change until Stitch.')}
      button.style.width=396;button.style.height=28
      if picking then button.style.font_color={1,0.63,0.1};button.style.hovered_font_color={1,0.63,0.1} end
    end
    if #grips>1 then for _,g in ipairs(grips) do
      local frame=player.gui.screen.add{type='frame',name=M.root..'_slotgrip_'..g.slot,direction='horizontal',style='invisible_frame',tags={fabric_slot_grip=g.slot}}
      frame.style.padding=0;frame.style.height=28
      local grip=frame.add{type='empty-widget',name='grip',style='draggable_space_in_train_schedule',
        tooltip='Drag '..g.label..' up or down to give it another place. What fills it in every instance moves with it; nothing in the World changes.'}
      grip.style.width=16;grip.style.height=28;grip.style.margin=0;grip.drag_target=frame
      local where=frame.add{type='label',name='where',style='bold_label',visible=false};where.style.left_margin=4
    end end
    if t.origin_id and state.workspace=='collection' then M.grid_row(root,t) end
    local section=root.add{type="label",caption="References",style="caption_label"}
    section.style.height=24
  end
  local list_space=root.add{type="empty-widget",name="list_space"}
  list_space.style.height=total_height(visible_items(state))+8
  -- A click raises its top-level frame before Lua handles the event. Keeping
  -- this footer separate prevents an Add click from covering every row.
  local footer=player.gui.screen.add{type="frame",name=M.root.."_footer",direction="vertical",style="invisible_frame"}
  footer.style.width=ROW_WIDTH
  footer.style.height=36
  local apply=footer.add{type='button',name='apply_order',caption='Apply order',tags={action='apply_order'},visible=state.pending_order~=nil}
  apply.style.width=ROW_WIDTH;apply.style.height=36
  local add=footer.add{type="button", name="add_template", caption=state.workspace=="collection" and "+ Reference a Template" or "+ Add a Template",
    style="train_schedule_add_interrupt_station_button", tags={action="add"}}
  if state.workspace=='world' and not state.camera_area then add.caption='Create instance';add.tags={action='create_instance',preview_create=true};add.raise_hover_events=true end
  add.enabled=state.workspace~="collection" or state.parent_template~=nil
  add.style.width=ROW_WIDTH
  add.style.height=36
  local by_hand=footer.add{type='button',name='hand_row',tags={action='hand_open'},style='train_schedule_add_interrupt_station_button'}
  by_hand.style.width=ROW_WIDTH;by_hand.style.height=36;by_hand.style.top_margin=4;by_hand.style.horizontal_align='left'
  footer.style.height=36+hand_room(state)
  refresh_hand(player,state)
  if state.location then root.location=state.location else
    root.location={x=math.max(0,(player.display_resolution.width-WINDOW_WIDTH*player.display_scale)/2),
      y=math.max(0,(player.display_resolution.height-window_height*player.display_scale)/2)}
  end
  -- The game's own Map editor panel fills the top left corner (about 470 x 310); stay clear of it.
  local scale=player.display_scale
  if player.controller_type==defines.controllers.editor and root.location.x<474*scale and root.location.y<310*scale then
    root.location={x=math.min(480*scale,math.max(0,player.display_resolution.width-WINDOW_WIDTH*scale)),y=root.location.y}
  end
  M.refresh_rows(player,state)
  if state.override_selected then overrides.show(player,state,state.override_selected)
  elseif state.hand_open then hand.show(player,state) end
end

M.visible_items=visible_items
return M
