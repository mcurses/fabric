-- "Placed by hand": what the player built in an instance himself and no template has. It is the instance's own
-- content, so it is one closed line in the Edit window, never a patch of a template. Opened, it shows counts per
-- kind of object, and the one deliberate way to make some of it part of a template: select objects on the map,
-- choose the template, stitch.
local components=require('__fabric-ui-playground__/components')
local R=require('__fabric-ui-playground__/runtime')
local D=require('__fabric-ui-playground__/diff')
local M={panel_name='fabric_ui_hand',tool='fabric-ui-select',mark_limit=400}

local function cell_of(state) return state.workspace=='world' and state.camera_area or nil end
local function key(c) return c.after.name..'@'..D.key(c.after) end
function M.count(state) local cell=cell_of(state);return cell and #(cell.hand or {}) or 0 end

local function clear_marks(state)
  for _,object in ipairs(state.hand_marks or {}) do if object.valid then object.destroy() end end
  state.hand_marks=nil
end
-- Frames on the map around some hand-built objects, for this player only.
local function mark(player,state,changes,color)
  local cell=cell_of(state);if not cell then return end
  local surface=R.store().world_surface;local center=cell.center --[[@as {x:number,y:number}]]
  state.hand_marks=state.hand_marks or {}
  for i,c in ipairs(changes) do
    if i>M.mark_limit then break end
    local e=c.after;local proto=not c.tile and prototypes.entity[e.name]
    local box=proto and proto.selection_box or {left_top={x=-.5,y=-.5},right_bottom={x=.5,y=.5}}
    local w,h=(box.right_bottom.x-box.left_top.x)/2,(box.right_bottom.y-box.left_top.y)/2
    if (e.direction or 0)%8==4 then w,h=h,w end
    local x,y=center.x+e.position.x,center.y+e.position.y
    state.hand_marks[#state.hand_marks+1]=rendering.draw_rectangle{surface=surface,players={player},color=color,width=2,
      left_top={x-w,y-h},right_bottom={x+w,y+h}}
  end
end
local function selected_changes(state)
  local out={};local cell=cell_of(state)
  for _,c in ipairs(cell and cell.hand or {}) do if state.hand_selected and state.hand_selected[key(c)] then out[#out+1]=c end end
  return out
end
local function redraw_selection(player,state)
  clear_marks(state)
  mark(player,state,selected_changes(state),{r=1,g=.75,b=.2})
end
local function end_pick(player,state)
  if not state.hand_picking then return end
  state.hand_picking=nil
  local stack=player.cursor_stack
  if stack and stack.valid_for_read and stack.name==M.tool then player.clear_cursor() end
end
local function footer_button(player,open)
  local footer=player.gui.screen.fabric_ui_playground_footer
  if footer and footer.valid and footer.hand_row then footer.hand_row.toggled=open end
end
function M.close(player,state)
  footer_button(player,false)
  end_pick(player,state);clear_marks(state)
  state.hand_open=nil;state.hand_selected=nil;state.hand_target=nil
  local panel=player.gui.screen[M.panel_name];if panel and panel.valid then panel.destroy() end
end
function M.is_open(player) local panel=player.gui.screen[M.panel_name];return panel~=nil and panel.valid end

function M.show(player,state)
  local cell=cell_of(state)
  if not cell then M.close(player,state);return end
  state.hand_open=true
  footer_button(player,true)
  redraw_selection(player,state)
  local panel=player.gui.screen[M.panel_name]
  if not panel then
    panel=player.gui.screen.add{type='frame',name=M.panel_name,direction='vertical'};panel.style.width=420
    components.beside(player,panel,420)
  end
  panel.clear()
  components.titlebar(panel,{title='Placed by hand',close_tags={action='hand_close'}})
  local hand=cell.hand or {}
  local intro=panel.add{type='label',caption=#hand==0 and ('Nothing in '..cell.name..' was built by hand.')
    or (#hand..(#hand==1 and ' object' or ' objects')..' in '..cell.name..' built by hand. They belong to this instance and to no template.')}
  intro.style.single_line=false;intro.style.maximal_width=388
  local kinds,order={},{}
  for _,c in ipairs(hand) do
    local name=(c.tile and 'tile/' or 'entity/')..c.after.name
    if not kinds[name] then kinds[name]={count=0,tile=c.tile,name=c.after.name};order[#order+1]=name end
    kinds[name].count=kinds[name].count+1
  end
  table.sort(order,function(a,b) if kinds[a].count~=kinds[b].count then return kinds[a].count>kinds[b].count end;return a<b end)
  if #order>0 then
    local list=panel.add{type='scroll-pane',name='hand_kinds',direction='vertical',style='naked_scroll_pane'}
    list.style.maximal_height=260;list.style.width=388
    for _,id in ipairs(order) do
      local kind=kinds[id]
      local proto=kind.tile and prototypes.tile[kind.name] or prototypes.entity[kind.name]
      local row=components.reference_frame(list,{direction='horizontal',raise_hover_events=true,tags={hand_kind=id},
        tooltip='Hover to see these objects on the map'..(kind.count>M.mark_limit and (' (the first '..M.mark_limit..')') or '')})
      row.style.width=374;row.style.height=32;row.style.vertical_align='center'
      if helpers.is_valid_sprite_path(id) then row.add{type='sprite',sprite=id,raise_hover_events=true}.style.size=24 end
      local label=row.add{type='label',caption=proto and proto.localised_name or kind.name,raise_hover_events=true};label.style.width=250
      local gap=row.add{type='empty-widget',raise_hover_events=true};gap.style.horizontally_stretchable=true
      row.add{type='label',caption=tostring(kind.count),style='bold_label',raise_hover_events=true}
    end
  end
  -- Making hand-built objects part of a template is a choice of objects and of a template, never a side effect
  -- of where they stand.
  local targets=R.hand_targets(cell)
  local selected=#selected_changes(state)
  local robots=R.store().build_mode=='robots'
  panel.add{type='line'}
  local head=panel.add{type='label',caption='Stitch into a template',style='bold_label'};head.style.top_margin=4
  local line=panel.add{type='flow',direction='horizontal'};line.style.vertical_align='center'
  local pick=line.add{type='button',name='hand_pick',tags={action='hand_pick'},enabled=#hand>0,
    caption=state.hand_picking and 'Drag over objects on the map…' or 'Select objects on the map',
    tooltip=#hand==0 and 'Nothing here was built by hand, so there is nothing to select.'
      or (state.hand_picking and 'Drag a box over hand-built objects; every drag adds to the selection. Click here to stop selecting.'
      or 'Gives you a selection tool: drag a box over the hand-built objects you mean. Objects of templates are never selected.')}
  pick.style.width=236
  local count=line.add{type='label',name='hand_selected',caption=selected..' selected'};count.style.width=96;count.style.left_margin=8
  line.add{type='sprite-button',sprite='utility/close',style='tool_button',tags={action='hand_clear'},enabled=selected>0,
    tooltip=selected>0 and 'Clear the selection' or 'Nothing is selected'}
  local names={'Choose a template…'}
  for _,target in ipairs(targets) do names[#names+1]=target.name end
  if (state.hand_target or 0)>#targets then state.hand_target=nil end
  local chooser=panel.add{type='drop-down',name='hand_target',items=names,selected_index=(state.hand_target or 0)+1,tags={action='hand_target'}}
  chooser.style.width=388;chooser.style.top_margin=4
  local target=targets[state.hand_target or 0]
  local t=target and R.template(target.ref.template_id)
  local why=robots and M.robot_mode_reason
    or selected==0 and 'Select objects on the map first.'
    or not target and 'Choose the template that should get the selected objects.'
    or (t and R.check_dirty(t)) and (t.name..' has changes in the Template Library that are not stitched yet. Stitch or discard them there first.')
    or nil
  local stitch=panel.add{type='button',name='hand_stitch',caption='Stitch into Template',tags={action='hand_stitch'},enabled=why==nil,
    tooltip=why or ('Adds the '..selected..(selected==1 and ' selected object' or ' selected objects')..' to '..t.name
      ..'. Every place that uses '..t.name..' gets them.')}
  stitch.style.width=388;stitch.style.height=36;stitch.style.top_margin=4
end

function M.pick(player,state)
  if state.hand_picking then end_pick(player,state)
  elseif player.clear_cursor() then
    player.cursor_stack.set_stack{name=M.tool,count=1};state.hand_picking=true
  end
  M.show(player,state)
end
-- The cursor no longer holds the selection tool (Q, or another item taken): selecting has ended, the selection stays.
function M.cursor_changed(player,state)
  if not state.hand_picking then return end
  local stack=player.cursor_stack
  if stack and stack.valid_for_read and stack.name==M.tool then return end
  state.hand_picking=nil
  if M.is_open(player) then M.show(player,state) end
end
function M.select(player,state,event)
  if event.item~=M.tool or not state.hand_open then return end
  local cell=cell_of(state);if not cell or event.surface~=R.store().world_surface then return end
  local area=event.area;local picked={}
  for _,entity in pairs(event.entities or {}) do
    if entity.valid then picked[(entity.type=='entity-ghost' and entity.ghost_name or entity.name)..'@'..(entity.position.x-cell.center.x)..','..(entity.position.y-cell.center.y)]=true end
  end
  state.hand_selected=state.hand_selected or {}
  local added=0
  for _,c in ipairs(cell.hand or {}) do
    local x,y=cell.center.x+c.after.position.x,cell.center.y+c.after.position.y
    local inside=x>=area.left_top.x and x<=area.right_bottom.x and y>=area.left_top.y and y<=area.right_bottom.y
    if not c.tile and (inside or picked[key(c)]) and not state.hand_selected[key(c)] then state.hand_selected[key(c)]=true;added=added+1 end
  end
  if added==0 then player.print('[Fabric] No hand-built object in that box. Objects that belong to a template cannot be selected here.') end
  redraw_selection(player,state);M.show(player,state)
end
function M.clear_selection(player,state)
  state.hand_selected=nil;clear_marks(state);M.show(player,state)
end
function M.choose(player,state,index)
  state.hand_target=index>1 and index-1 or nil;M.show(player,state)
end
function M.hover(player,state,id)
  local cell=cell_of(state);if not cell then return end
  local list={}
  for _,c in ipairs(cell.hand or {}) do if ((c.tile and 'tile/' or 'entity/')..c.after.name)==id then list[#list+1]=c end end
  clear_marks(state);mark(player,state,list,{r=.2,g=.9,b=1})
end
function M.leave(player,state) if state.hand_open then redraw_selection(player,state) end end
function M.stitch(player,state)
  local cell=cell_of(state);if not cell then return end
  local changes=selected_changes(state)
  local target=R.hand_targets(cell)[state.hand_target or 0]
  if #changes==0 or not target then return end
  end_pick(player,state)
  R.stitch_hand(player,cell,target,changes)
  if M.is_open(player) then M.show(player,state) end
end
-- After the map was scanned again: selected objects that are gone leave the selection.
function M.refresh(player,state)
  if not M.is_open(player) then return end
  if not cell_of(state) then M.close(player,state);return end
  if state.hand_selected then
    local keep={}
    for _,c in ipairs(selected_changes(state)) do keep[key(c)]=true end
    state.hand_selected=keep
  end
  redraw_selection(player,state);M.show(player,state)
end
return M
