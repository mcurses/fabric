local root = assert(arg[1])
local prefix = '__fabric-ui-playground__/'
local a = {id = 7, template_id = 5, x = -2, y = 4, flip_vertical = true}
local b = {id = 8, template_id = 5, x = 0, y = 0}
local origin = {id = 9, template_id = 5, origin = true}
local cell = {id = 3, center = {x = 20, y = -10},
  bounds = {left_top = {x = 4, y = -26}, right_bottom = {x = 36, y = 6}},
  items = {a, b, origin}}
local db = {cells = {[3] = cell}}
local player = {}
local builds = 0
package.loaded[prefix .. 'runtime'] = {
  store = function() return db end,
  template = function(id) return id == 5 and {id = 5} end,
  rebuild_world = function(actor) assert(actor == player); builds = builds + 1 end,
}
package.loaded[prefix .. 'snapshots'] = dofile(root .. '/snapshots.lua')
package.loaded[prefix .. 'diff'] = dofile(root .. '/diff.lua')
package.loaded[prefix .. 'reference_claims'] = dofile(root .. '/reference_claims.lua')
local restriction
package.loaded[prefix .. 'placement'] = {
  check_transform = function(id, transform, assignments)
    assert(id == 5)
    assert(assignments == a.slot_assignments or assignments == nil)
    if type(transform.flip_horizontal) ~= 'boolean' or type(transform.flip_vertical) ~= 'boolean' then
      return false, 'Invalid mirror settings'
    end
    if restriction and (transform.flip_horizontal or transform.flip_vertical) then
      return false, 'The resolved template requires rotation-only placement'
    end
    return transform.direction == 0 or transform.direction == 4 or transform.direction == 8,
      'Invalid rotation'
  end,
}
local Commands = dofile(root .. '/instance_commands.lua')
local input = {action = 'update_placement', cell_id = 3, ref_id = 7,
  position = {x = 16, y = -12}, direction = 4, flip_vertical = false}
local prepared = Commands.prepare(input)
assert(prepared.expected.position.x == 18 and prepared.expected.flip_vertical)
input.position.x = 22
a.x = -4
assert(not pcall(Commands.execute, player, prepared), 'A stale queued update cannot move a changed reference')
assert(builds == 0 and a.x == -4)
a.x = -2
local result = Commands.execute(player, prepared)
assert(result.changed and result.position.x == 16 and result.direction == 4)
assert(a.x == -4 and a.y == -2 and a.flip_vertical == false and b.x == 0)
assert(builds == 1)
print('PASS queued movement preserves relative anchor semantics and validates prior placement')

local no_op = Commands.prepare{action = 'update_placement', cell_id = 3, ref_id = 7}
assert(not Commands.execute(player, no_op).changed and builds == 1)
local moved = Commands.prepare{action = 'update_placement', cell_id = 3, ref_id = 7, flip_horizontal = true}
restriction = true
assert(not pcall(Commands.execute, player, moved), 'New nested restrictions must be checked at execution')
assert(not a.flip_horizontal and builds == 1)
assert(not pcall(Commands.prepare, {action = 'update_placement', cell_id = 3, ref_id = 7, flip_horizontal = true}))
assert(not pcall(Commands.prepare, {action = 'update_placement', cell_id = 3, ref_id = 7, direction = 2}))
assert(not pcall(Commands.prepare, {action = 'update_placement', cell_id = 3, ref_id = 7, flip_horizontal = 1}))
assert(not pcall(Commands.prepare, {action = 'update_placement', cell_id = 3, ref_id = 7, expected = {direction = 8}}))
assert(not pcall(Commands.prepare, {action = 'update_placement', cell_id = 3, ref_id = 7, position = {x = 36, y = 0}}))
assert(not pcall(Commands.prepare, {action = 'update_placement', cell_id = 3, ref_id = 9, direction = 4}))
assert(not pcall(Commands.prepare, {action = 'update_placement', cell_id = 2, ref_id = 7, direction = 4}))
assert(not pcall(Commands.prepare, {action = 'update_placement', cell_id = 3, ref_id = 3, direction = 4}))
print('PASS no-op updates, bounds, stale and ineligible transforms do not queue a rebuild')

local S = package.loaded[prefix .. 'snapshots']
local D = package.loaded[prefix .. 'diff']
local Claims = package.loaded[prefix .. 'reference_claims']
local own_piece = {name = 'iron-chest', position = {x = -4, y = -2}, entity_number = 4}
local other_piece = {name = 'small-lamp', position = {x = 0, y = 0}, entity_number = 5}
local own_blueprint = {name = own_piece.name, position = {x = 0, y = 0}, entity_number = 1}
player.force = {}
local chest = {valid = true, unit_number = 34, force = player.force, inventory = 60,
  position = {x = 16, y = -12}, identity = {id = 'F34', unit = 34}}
local lamp = {valid = true, unit_number = 35, force = player.force,
  position = {x = 20, y = -10}, identity = {id = 'F35', unit = 35}}
chest.wired_to = lamp
cell.groups = {[7] = {entities = {chest}}, [8] = {entities = {lamp}}}
cell.baseline = {entities = {own_piece, other_piece}, wires = {{4, 1, 5, 1}}}
cell.observed = {[4] = S.copy(chest.identity), [5] = S.copy(lamp.identity)}
cell.owners = {[own_piece.name .. '@' .. D.key(own_piece)] = 7, [other_piece.name .. '@' .. D.key(other_piece)] = 8}
local own_part = {ref = 7, center = cell.center, snapshot = {entities = {own_piece}}}
local other_part = {ref = 8, center = cell.center, snapshot = {entities = {other_piece}}}
db.world_generations = {[3] = {own_part, other_part}}
db.world_cell_cache_v2 = {[3] = 'before'}
db.world_surface = {}
prototypes = {entity = {}}
helpers = {table_to_json = function(parts) return tostring(#parts) end}
local layers = {{snapshot = {entities = {own_blueprint}}}}
package.loaded[prefix .. 'runtime'].layers = function() return layers end
S.bind_observer(function(entity) return entity.identity end)
S.find = function(surface, piece)
  assert(surface == db.world_surface)
  return piece == own_piece and chest or lamp
end
local request = Commands.prepare{action = 'unlink_reference', cell_id = 3, ref_id = 7}
local function denied()
  assert(not pcall(Commands.execute, player, request))
  assert(cell.items[1] == a and cell.groups[7].entities[1] == chest and #cell.baseline.entities == 2)
  assert(chest.valid and chest.inventory == 60 and chest.wired_to == lamp and builds == 1)
end
own_blueprint.position.x = 100
denied()
own_blueprint.position.x = 0
cell.groups[8].entities[2] = chest
denied()
cell.groups[8].entities[2] = nil
db.world_outer_receipts = {old = chest}
denied()
db.world_outer_receipts = nil
chest.identity.id = 'F36'
denied()
chest.identity.id = 'F34'
a.patches = {{kind = 'Added'}}
denied()
a.patches = {{kind = 'Changed', after_observation = S.copy(chest.identity)}}

local detached = Commands.execute(player, request)
assert(detached.unlinked == 1 and #cell.items == 2 and cell.items[1] == b and not cell.groups[7])
assert(cell.baseline.entities[1] == other_piece and #cell.baseline.entities == 1 and #cell.baseline.wires == 0)
assert(not cell.observed[4] and cell.observed[5].id == 'F35')
assert(cell.owners[other_piece.name .. '@' .. D.key(other_piece)] == 8)
assert(cell.unlinked_units[34] == chest)
assert(db.world_generations[3][1] == other_part and #db.world_generations[3] == 1)
assert(db.world_cell_cache_v2[3] == '1' and builds == 1)
assert(chest.valid and chest.inventory == 60 and chest.wired_to == lamp)
print('PASS unlink forgets exact exclusive ownership while preserving the original world objects')

local capture = {entities = {own_piece, other_piece}, wires = {{4, 1, 5, 1}}}
local observed = {[4] = S.copy(chest.identity), [5] = S.copy(lamp.identity)}
Claims.exclude_unlinked(capture, observed, {[4] = chest, [5] = lamp}, cell.unlinked_units)
assert(#capture.entities == 1 and capture.entities[1] == other_piece and not observed[4] and #capture.wires == 0)
local successor = {valid = true, unit_number = 34}
capture.entities[2] = own_piece
Claims.exclude_unlinked(capture, observed, {[4] = successor, [5] = lamp}, cell.unlinked_units)
assert(#capture.entities == 2, 'The exclusion belongs to the exact detached object')
print('PASS subsequent captures exclude only the detached runtime object')
