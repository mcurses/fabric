local runtime=require("__fabric-ui-playground__/runtime")
local world_areas=require("__fabric-ui-playground__/world_areas")
local components=require("__fabric-ui-playground__/components")
local workspaces=require("__fabric-ui-playground__/workspaces")
local M={name="fabric_ui_metadata",category_name="fabric_ui_category"}
local function destroy(player,name)
  local panel=player.gui.screen[name]
  if panel then panel.destroy() end
end
function M.close(player)
  if storage.fabric_job and not storage.fabric_job.finishing then storage.fabric_job.close_panels[M.name]=true;return end

  destroy(player,M.name); destroy(player,M.category_name)
end
function M.show(player,state,creating)
  local instance=not creating and state.workspace=="world" and state.camera_area
  if not creating and not instance and not state.parent_template then return end
  M.close(player)
  workspaces.catalog(player,state)
  local template=creating and {name="New Template"} or instance or state.parent_template
  local panel=player.gui.screen.add{type="frame",name=M.name,direction="vertical",tags={id=template.id,creating=creating or false,instance=instance~=nil and instance~=false}}
  panel.style.width=380
  components.titlebar(panel,{title=creating and "Sew new Template" or (instance and "Edit Instance" or "Edit Metadata"),close_tags={action="metadata_close"}})
  panel.add{type="label",caption="Name",style="caption_label"}
  panel.add{type="textfield",name="template_name",text=template.name}.style.width=348
  panel.add{type="label",caption="Icon",style="caption_label"}.style.top_margin=8
  local kind,icon_name=(template.icon or "item/blueprint"):match("^([^/]+)/(.+)$")
  local picker=panel.add{type="choose-elem-button",name="template_icon",elem_type="signal",
    tooltip="Choose template icon"}
  picker.elem_value={type=kind=="virtual-signal" and "virtual" or kind,name=icon_name}
  if not instance then
  panel.add{type="label",caption="Category",style="caption_label"}.style.top_margin=8
  local categories=workspaces.categories(state)
  local selected=1
  for i,name in ipairs(categories) do if name==template.category then selected=i end end
  panel.add{type="drop-down",name="category",items=categories,selected_index=selected}.style.width=348
  panel.add{type="button",caption="+ New Category",tags={action="category_new"}}.style.width=348
  if creating then
    panel.add{type="checkbox",name="origin_template",caption="Origin Template",state=false,
      tooltip="Defines a layout and can be shown as an underlay. It is not an inherited reference."}
    panel.add{type="label",caption="Layout",style="caption_label"}
    local names={"Custom size"};local ids={0}
    for _,entry in ipairs(runtime.catalog()) do if entry.is_origin then names[#names+1]=entry.name;ids[#ids+1]=entry.id end end
    panel.add{type="drop-down",name="origin_picker",items=names,selected_index=#names>1 and 2 or 1,
      tags={action="metadata_layout",ids=ids}}.style.width=348
    local sizes=panel.add{type="flow",name="sizes",direction="horizontal"}
    sizes.add{type="label",caption="Width"}
    sizes.add{type="textfield",name="cell_width",text="160",numeric=true,allow_decimal=false,allow_negative=false}.style.width=72
    sizes.add{type="label",caption="Height"}
    sizes.add{type="textfield",name="cell_height",text="160",numeric=true,allow_decimal=false,allow_negative=false}.style.width=72
    panel.add{type="label",caption="Editing padding (each side)",style="caption_label"}
    panel.add{type="textfield",name="padding",text="32",numeric=true,allow_decimal=false,allow_negative=false}.style.width=100
  elseif template.width then
    panel.add{type="label",caption=template.width.." × "..template.height.." · padding "..template.padding..(template.is_origin and " · Origin Template" or "")}
  end

  end
  local save=panel.add{type="button",caption=creating and "Sew new Template" or "Save",tags={action="metadata_save"}}
  save.style.width=348; save.style.height=36; save.style.top_margin=12
  panel.auto_center=true
  if creating then M.layout(player) end
end
function M.layout(player)
  local panel=player.gui.screen[M.name]
  if not panel or not panel.origin_picker then return end
  local id=panel.origin_picker.tags.ids[panel.origin_picker.selected_index]
  local origin=id~=0 and runtime.template(id)
  panel.sizes.cell_width.enabled=not origin
  panel.sizes.cell_height.enabled=not origin
  if origin then panel.sizes.cell_width.text=tostring(origin.width);panel.sizes.cell_height.text=tostring(origin.height) end
end
function M.new_category(player)
  destroy(player,M.category_name)
  local panel=player.gui.screen.add{type="frame",name=M.category_name,direction="vertical"}
  panel.style.width=320
  components.titlebar(panel,{title="New Category",close_tags={action="category_close"}})
  panel.add{type="textfield",name="category_name",text=""}.style.width=288
  panel.add{type="button",caption="Create Category",tags={action="category_create"}}.style.width=288
  panel.auto_center=true; panel.category_name.focus()
end
function M.close_category(player) destroy(player,M.category_name) end
function M.create_category(player,state)
  local panel=player.gui.screen[M.category_name]
  local editor=player.gui.screen[M.name]
  if not panel or not editor then return false end
  local name=panel.category_name.text:match("^%s*(.-)%s*$")
  if name=="" then return false end
  local categories=workspaces.categories(state)
  local index
  for i,category in ipairs(categories) do if category:lower()==name:lower() then index=i end end
  if not index then categories[#categories+1]=name; index=#categories end
  editor.category.items=categories; editor.category.selected_index=index
  M.close_category(player)
  return true
end
function M.show_world(player,state,id)
  local cell=state.camera_area;if not cell then return end
  runtime.scan_patches({cell})
  local ref;for _,r in ipairs(cell.items) do if r.id==id and r.world_snapshot then ref=r end end
  if not ref then return end
  M.close(player)
  local panel=player.gui.screen.add{type='frame',name=M.name,direction='vertical',tags={world_ref=id,world_cell=cell.id}}
  panel.style.width=380
  components.titlebar(panel,{title='Save World as Template',close_tags={action='metadata_close'}})
  panel.add{type='label',caption='Name',style='caption_label'}
  panel.add{type='textfield',name='template_name',text='World'}.style.width=348
  panel.add{type='label',caption='Icon',style='caption_label'}
  panel.add{type='choose-elem-button',name='template_icon',elem_type='signal'}.elem_value={type='item',name='landfill'}
  panel.add{type='label',caption='Category',style='caption_label'}
  panel.add{type='drop-down',name='category',items=workspaces.categories(state),selected_index=1}.style.width=348
  panel.add{type='label',caption='Replaces this World row at the same position in the list.'}.style.maximal_width=348
  panel.add{type='button',caption='Save as Template',tags={action='metadata_save'}}.style.width=348
  panel.auto_center=true
end
function M.validate(player) return true end
function M.save(player,state)
  local panel=player.gui.screen[M.name]
  if not panel then return false end
  local name=panel.template_name.text:match("^%s*(.-)%s*$")
  if name=="" then panel.template_name.focus(); return false end
  if panel.tags.instance then
    local demo=state.contexts.world.world_demo
    for _,area in ipairs(runtime.store().cells) do
      if area.id==panel.tags.id then
        world_areas.rename(demo,area,name)
        local signal=panel.template_icon.elem_value
        area.icon=signal and ((signal.type=='virtual' and 'virtual-signal' or (signal.type or 'item'))..'/'..signal.name) or 'item/blueprint'
        runtime.update_instance_tag(player,area)
        M.close(player)
        return true
      end
    end
    return false
  end
  local category=workspaces.categories(state)[panel.category.selected_index]
  local signal=panel.template_icon.elem_value
  local icon=signal and ((signal.type=="virtual" and "virtual-signal" or (signal.type or "item")).."/"..signal.name) or "item/blueprint"
  if panel.tags.world_ref then
    runtime.convert_world(player,runtime.store().cells[panel.tags.world_cell],panel.tags.world_ref,{name=name,category=category,icon=icon})
    M.close(player);return true,false
  end
  if panel.tags.creating then
    local origin=panel.origin_picker.tags.ids[panel.origin_picker.selected_index]
    local options={origin_id=origin~=0 and origin or nil,is_origin=panel.origin_template.state,
      width=tonumber(panel.sizes.cell_width.text),height=tonumber(panel.sizes.cell_height.text),
      padding=tonumber(panel.padding.text),category=category,icon=icon}
    if not options.width or not options.height or not options.padding then player.print("Enter dimensions and padding.");return false end
    local template=workspaces.create_template(player,state,name,options)
    template.category=category
    template.icon=icon
    M.close(player)
    return true,true
  end
  local template
  for _,entry in ipairs(workspaces.catalog(player,state)) do
    if entry.id==panel.tags.id then template=entry; break end
  end
  if not template then return false end
  local old_name=template.name
  template.name=name
  template.category=category
  template.icon=icon
  local function update_references(items)
    for _,reference in ipairs(items or {}) do
      if reference.template_id==template.id then reference.icon=icon end
    end
  end
  for _,context in pairs(state.contexts) do update_references(context.items) end
  for _,entry in ipairs(state.contexts.collection.catalog) do update_references(entry.children) end
  if template.edit_draft then template.edit_draft.name=name end
  local demo=state.contexts.collection.world_demo
  for _,area in ipairs(demo.areas) do
    if area.template.id==template.id then
      if area.label and area.label.valid then area.label.text=name
      else
        -- Older saves did not keep label references.
        for _,object in pairs(rendering.get_all_objects()) do
          if object.valid and object.type=="text" and object.text==old_name then object.text=name end
        end
      end
    end
  end
  M.close(player)
  return true
end
return M
