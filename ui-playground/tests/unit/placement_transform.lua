local root = assert(arg[1])
local prefix = '__fabric-ui-playground__/'
for _, name in ipairs({'snapshots', 'world_areas', 'components', 'ghosts', 'world_preview'}) do
  package.loaded[prefix .. name] = {}
end
package.loaded[prefix .. 'workspaces'] = {select_camera = function() end}
package.loaded[prefix .. 'world'] = {clear = function() end}

local lamp = {snapshot = {entities = {{name = 'small-lamp'}}}}
local signal = {snapshot = {entities = {{name = 'modified-rail-signal'}}}}
local chain = {snapshot = {entities = {{name = 'rail-chain-signal'}}}}
local stop = {snapshot = {entities = {{name = 'train-stop'}}}}
prototypes = {entity = {
  ['small-lamp'] = {type = 'lamp'},
  ['modified-rail-signal'] = {type = 'rail-signal'},
  ['rail-chain-signal'] = {type = 'rail-chain-signal'},
  ['train-stop'] = {type = 'train-stop'},
}}

local placed
local template = {id = 2, name = 'Rail station', icon = 'item/train-stop'}
package.loaded[prefix .. 'runtime'] = {
  layers = function(id, _, assignments)
    if id == 2 then return {lamp, signal} end
    if id == 3 then return {lamp, chain} end
    if assignments then return {lamp, stop} end
    return {lamp}
  end,
  store = function() return {} end,
  template = function() return template end,
  add_reference = function(_, _, id, position, transform)
    placed = {id = id, position = position, direction = transform.direction}
  end,
}
local placement = dofile(root .. '/placement.lua')
assert(placement.check_transform(1, {direction = 12, flip_vertical = true}))
assert(placement.check_transform(2, {direction = 4}))
assert(not placement.check_transform(1, {direction = 2}))
assert(not placement.check_transform(1, {direction = false}))
assert(not placement.check_transform(1, {flip_horizontal = 'false'}))
for _, id in ipairs({2, 3}) do
  local allowed, reason = placement.check_transform(id, {flip_horizontal = true})
  assert(not allowed and reason:find('rail signals', 1, true))
end
assert(not placement.check_transform(1, {flip_vertical = true}, {[1] = 3}))
print('PASS placement validates rotations and rejects mirrors through nested and assigned pieces')

storage = {}
local tool, message
local panel = {
  template_picker = {selected_index = 1},
  position_picker = {selected_index = 2},
  fabric_placement_rotation = {fabric_placement_angle = {selected_index = 3},
    fabric_placement_flip_h = {}, fabric_placement_flip_v = {}},
  confirm = {}, template_button = {}, position_button = {}, hint = {},
  destroy = function() end,
}
local surface = {}
local player = {
  surface = surface,
  gui = {screen = {[placement.name] = panel}},
  cursor_stack = {set_stack = function(item) tool = item.name end},
  clear_cursor = function() return true end,
  print = function(text) message = text end,
}
local state = {items = {}, workspace = 'world'}
local draft = {catalog = {template}, items = state.items, surface = surface}
state.placement = draft
assert(not placement.confirm(player, state))
assert(draft.free and draft.rotation_only and panel.fabric_placement_rotation.visible and not panel.visible)
assert(tool == placement.rotated_tool and message:find('Drag', 1, true))
local area = {left_top = {x = 2, y = -4}, right_bottom = {x = 4, y = -2}}
placement.select(state, {item = tool, surface = {}, area = area, tick = 5})
assert(not draft.build and not placed, 'Selections on another surface cannot place this template')
placement.select(state, {item = tool, surface = surface, area = area, tick = 6})
assert(draft.build.tick == 6 and draft.build.direction == 8)
assert(not placed, 'Selecting an area only schedules Fabric placement')
assert(placement.finish(player, state, draft.build.position))
assert(placed.id == 2 and placed.direction == 8 and placed.position.x == 4 and placed.position.y == -2)
print('PASS restricted free placement uses a non-building rotation cursor')

local box = {left_top={x=-.5,y=-.5}, right_bottom={x=.5,y=.5}}
prototypes.entity['small-lamp'].selection_box = box
local preview = package.loaded[prefix .. 'world_preview']
preview.mode = function() return 'game' end
preview.draw = function() end
package.loaded[prefix .. 'world'].draw_placement_preview = function() end
local runtime = package.loaded[prefix .. 'runtime']
runtime.store = function() return {build_mode='robots',world_surface=surface} end
runtime.flatten = function() return {entities={{name='small-lamp',position={x=60,y=-24}}}} end
runtime.template = function() return {id=1} end
package.loaded[prefix .. 'world'].focus_position = function(actor, current_surface, position)
  assert(current_surface == surface)
  actor.position = position
end
player.position, player.zoom, player.controller_type = {x=0,y=0}, .47, 7
player.display_resolution = {width=1728,height=990}
state.placement = {preview_enabled=true,cell={center={x=0,y=0},
  bounds={left_top={x=-80,y=-80},right_bottom={x=80,y=80}}}}
placement.preview(player,state,1)
assert(player.position.x==60 and player.position.y==-24 and player.zoom==.47)
placement.restore_preview(player,state)
assert(player.position.x==0 and player.position.y==0 and player.zoom==.47)
placement.preview(player,state,1)
player.position={x=58,y=-22}
placement.restore_preview(player,state)
assert(player.position.x==58 and player.position.y==-22, 'Leaving a preview undid the user pan')
placement.preview(player,state,1)
assert(player.position.x==58 and player.position.y==-22, 'Visible previews should stay in the current view')
print('PASS world preview frames offscreen geometry and preserves a deliberate camera pan')
