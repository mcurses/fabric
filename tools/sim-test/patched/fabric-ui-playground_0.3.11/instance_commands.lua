-- World reference commands operate on a named cell and reference from the save.
local runtime = require('__fabric-ui-playground__/runtime')
local placement = require('__fabric-ui-playground__/placement')
local snapshots = require('__fabric-ui-playground__/snapshots')
local claims = require('__fabric-ui-playground__/reference_claims')
local M = {}

local function positive_id(value)
  return type(value) == 'number' and value > 0 and value % 1 == 0
end

local function coordinate(value)
  return type(value) == 'number' and value == value and math.abs(value) < 1000000
end

function M.supports(action)
  return action == 'update_placement' or action == 'unlink_reference'
end

local function target(command)
  assert(type(command) == 'table' and M.supports(command.action), 'Unsupported instance command')
  assert(positive_id(command.cell_id) and positive_id(command.ref_id), 'Instance and reference IDs are required')
  local db = assert(runtime.store(), 'Fabric workspace is unavailable')
  local cell = assert(db.cells[command.cell_id], 'Unknown Fabric instance')
  local ref
  for _, item in ipairs(cell.items) do
    if item.id == command.ref_id then ref = item; break end
  end
  assert(ref, 'Unknown reference in this Fabric instance')
  assert(ref.template_id and not ref.neighbor and not ref.origin, 'Select a placed template reference')
  assert(runtime.template(ref.template_id), 'Unknown template in this Fabric reference')
  return cell, ref, db
end

local function current(cell, ref)
  return {
    position = {x = cell.center.x + (ref.x or 0), y = cell.center.y + (ref.y or 0)},
    direction = ref.direction or 0,
    flip_horizontal = ref.flip_horizontal or false,
    flip_vertical = ref.flip_vertical or false,
  }
end

local function with_defaults(transform, old)
  assert(type(transform) == 'table', 'Placement settings must be a table')
  local position = transform.position
  if position == nil then position = old.position end
  assert(type(position) == 'table' and coordinate(position.x) and coordinate(position.y),
    'An explicit map position is required')
  local result = {position = {x = position.x, y = position.y}}
  for _, field in ipairs({'direction', 'flip_horizontal', 'flip_vertical'}) do
    local value = transform[field]
    if value == nil then value = old[field] end
    result[field] = value
  end
  return result
end

local function same(a, b)
  return a.position.x == b.position.x and a.position.y == b.position.y
    and a.direction == b.direction and a.flip_horizontal == b.flip_horizontal and a.flip_vertical == b.flip_vertical
end

local function desired(cell, ref, command, before)
  local transform = with_defaults(command, before)
  assert(snapshots.inside(transform.position, cell.bounds), 'The placement anchor is outside its Fabric instance')
  local allowed, reason = placement.check_transform(ref.template_id, transform, ref.slot_assignments)
  assert(allowed, reason)
  return transform
end

function M.prepare(command)
  local cell, ref = target(command)
  local before = current(cell, ref)
  if command.expected ~= nil then
    assert(same(with_defaults(command.expected, before), before), 'Reference placement changed; command is stale')
  end
  local payload = command.action == 'unlink_reference' and {} or desired(cell, ref, command, before)
  payload.action = command.action
  payload.cell_id = cell.id
  payload.ref_id = ref.id
  payload.expected_template_id = ref.template_id
  payload.expected = before
  return payload
end

function M.execute(player, command)
  local cell, ref, db = target(command)
  local before = current(cell, ref)
  local expected = command.expected
  assert(ref.template_id == command.expected_template_id and type(expected) == 'table'
    and type(expected.position) == 'table' and same(expected, before), 'Reference placement changed; command is stale')
  if command.action == 'unlink_reference' then
    local layers = runtime.layers(ref.template_id, nil, ref.slot_assignments)
    local plan = claims.plan(db, cell, ref, player.force, layers)
    claims.apply(db, cell, ref, plan)
    return {cell_id = cell.id, ref_id = ref.id, unlinked = plan.count}
  end
  local transform = desired(cell, ref, command, before)
  local changed = not same(transform, before)
  if changed then
    ref.x = transform.position.x - cell.center.x
    ref.y = transform.position.y - cell.center.y
    ref.direction = transform.direction
    ref.flip_horizontal = transform.flip_horizontal
    ref.flip_vertical = transform.flip_vertical
    runtime.rebuild_world(player)
  end
  transform.cell_id = cell.id
  transform.ref_id = ref.id
  transform.changed = changed
  return transform
end

return M
