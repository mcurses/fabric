local components = require('__fabric-ui-playground__/components')
local placement = require('__fabric-ui-playground__/placement')
local runtime = require('__fabric-ui-playground__/runtime')
local snapshots = require('__fabric-ui-playground__/snapshots')
local world = require('__fabric-ui-playground__/world')
local claims = require('__fabric-ui-playground__/reference_claims')
local M = {name = 'fabric_edit_placement'}

function M.close(player,state)
  local panel = player.gui.screen[M.name]
  if panel then panel.destroy() end
  if state and state.placement_edit_preview then world.clear(state) end
end

function M.show(player, state, cell, reference)
  M.close(player,state)
  local panel = player.gui.screen.add{type = 'frame', name = M.name, direction = 'vertical'}
  components.titlebar(panel, {
    title = 'Edit placement',
    close_tags = {action = 'placement_edit_close'},
  })
  local fields = panel.add{type = 'table', name = 'fabric_transform_fields', column_count = 2}
  fields.add{type = 'label', caption = 'Horizontal offset'}
  fields.add{type = 'textfield', name = 'fabric_offset_x', text = tostring(reference.x or 0),
    tags = {action='placement_edit_preview'}}
  fields.add{type = 'label', caption = 'Vertical offset'}
  fields.add{type = 'textfield', name = 'fabric_offset_y', text = tostring(reference.y or 0),
    tags = {action='placement_edit_preview'}}
  local direction = reference.direction or 0
  fields.add{type = 'label', caption = 'Rotation'}
  fields.add{
    type = 'drop-down', name = 'fabric_transform_angle',
    items = {'0°', '90°', '180°', '270°'}, selected_index = math.floor(direction / 4) + 1,
    tags = {action='placement_edit_preview'},
  }
  local can_mirror, reason = placement.check_transform(reference.template_id, {flip_horizontal = true}, reference.slot_assignments)
  for _, axis in ipairs({'horizontal', 'vertical'}) do
    fields.add{type = 'label', caption = axis == 'horizontal' and 'Mirror horizontally' or 'Mirror vertically'}
    fields.add{
      type = 'checkbox', name = 'fabric_mirror_' .. axis, caption = '',
      state = can_mirror and not not reference['flip_' .. axis], enabled = can_mirror, tooltip = reason,
      tags = {action='placement_edit_preview'},
    }
  end
  local expected = {
    position = {x = cell.center.x + (reference.x or 0), y = cell.center.y + (reference.y or 0)},
    direction = direction,
    flip_horizontal = reference.flip_horizontal or false,
    flip_vertical = reference.flip_vertical or false,
  }
  panel.add{type = 'button', name='apply_placement', caption = 'Apply placement', tags = {
    action = 'placement_edit_apply', cell_id = cell.id, ref_id = reference.id, expected = expected,
    center_x = cell.center.x, center_y = cell.center.y,
  }}
  -- Unlink is checked here, without changing anything: when it cannot work, the button is grey and says why,
  -- instead of a click that stops with an error.
  local can_unlink, why = pcall(function()
    claims.plan(runtime.store(), cell, reference, player.force, runtime.layers(reference.template_id, nil, reference.slot_assignments))
  end)
  why = not can_unlink and tostring(why):gsub('^.-:%d+: ', '') or nil
  panel.add{type = 'button', name = 'unlink_placement', caption = 'Unlink', enabled = can_unlink,
    tooltip = can_unlink and 'Detach this placement and keep its buildings' or ('Unlink is not possible here: ' .. why .. '.'), tags = {
    action = 'placement_edit_unlink', cell_id = cell.id, ref_id = reference.id, expected = expected,
  }}
  local scale=player.display_scale
  panel.location={x=math.max(12*scale,player.display_resolution.width-368*scale),
                  y=math.floor(player.display_resolution.height*.53)}
  components.beside(player,panel,360)
end

function M.read(button)
  local tags = button.tags
  if tags.action == 'placement_edit_unlink' then
    return {action = 'unlink_reference', cell_id = tags.cell_id, ref_id = tags.ref_id, expected = tags.expected}
  end
  local fields = button.parent.fabric_transform_fields
  local x, y = tonumber(fields.fabric_offset_x.text), tonumber(fields.fabric_offset_y.text)
  assert(x and y, 'Enter a numeric horizontal and vertical offset.')
  return {
    action = 'update_placement', cell_id = tags.cell_id, ref_id = tags.ref_id, expected = tags.expected,
    position = {x = tags.center_x + x, y = tags.center_y + y},
    direction = (fields.fabric_transform_angle.selected_index - 1) * 4,
    flip_horizontal = fields.fabric_mirror_horizontal.state,
    flip_vertical = fields.fabric_mirror_vertical.state,
  }
end

function M.preview(player,state)
  if state.placement_edit_preview then world.clear(state) end
  local panel=player.gui.screen[M.name]
  local cell=state.camera_area
  if not panel or not cell or player.surface~=runtime.store().world_surface then return end
  local button=panel.apply_placement
  if not button or button.tags.cell_id~=cell.id then return end
  -- Apply stays grey, with the reason, while an offset is not a number (it was clickable and stopped with an error).
  local fields=panel.fabric_transform_fields
  local numeric=tonumber(fields.fabric_offset_x.text)~=nil and tonumber(fields.fabric_offset_y.text)~=nil
  button.enabled=numeric
  button.tooltip=numeric and '' or 'Enter a number in both offset fields.'
  local ok,desired=pcall(M.read,button)
  if not ok or not snapshots.inside(desired.position,cell.bounds) then return end
  local ref
  for _,item in ipairs(cell.items) do if item.id==desired.ref_id then ref=item;break end end
  if not ref or not placement.check_transform(ref.template_id,desired,ref.slot_assignments) then return end
  local old=desired.expected
  if old.position.x==desired.position.x and old.position.y==desired.position.y and old.direction==desired.direction
    and old.flip_horizontal==desired.flip_horizontal and old.flip_vertical==desired.flip_vertical then return end
  local snapshot=snapshots.transform(runtime.flatten(ref.template_id,ref.slot_assignments),desired)
  world.clear(state)
  world.draw_placement_preview(player,state,snapshot,desired.position)
  state.placement_edit_preview=true
end

return M
