local runtime = require('__fabric-ui-playground__/runtime')
local M = {}

local function positive_integer(value)
  return type(value) == 'number' and value > 0 and value % 1 == 0
end

local function copy_assignments(assignments)
  assert(type(assignments) == 'table', 'Slot assignments must be a table.')
  local result = {}
  for index, template in pairs(assignments) do
    -- A slot passed on from a reference is named 'r<reference id>.<its key there>' (Slots.list).
    assert((positive_integer(index) or (type(index) == 'string' and index:match('^r%d+%.') ~= nil)) and positive_integer(template),
      'Slots and templates require positive IDs.')
    result[index] = template
  end
  return result
end

local function equal(a, b)
  for index, template in pairs(a) do if b[index] ~= template then return false end end
  for index, template in pairs(b) do if a[index] ~= template then return false end end
  return true
end

local function resolve(command)
  local db = assert(runtime.store(), 'Fabric workspace is unavailable.')
  assert(positive_integer(command.ref_id), 'A placed template ID is required.')
  assert((command.cell_id == nil) ~= (command.parent_id == nil), 'Choose a single instance or template.')
  local target, references
  if command.cell_id then
    assert(positive_integer(command.cell_id), 'Invalid instance ID.')
    target = assert(db.cells[command.cell_id], 'Unknown Fabric instance.')
    references = target.items
  else
    assert(positive_integer(command.parent_id), 'Invalid parent template ID.')
    target = assert(runtime.template(command.parent_id), 'Unknown parent template.')
    references = target.children
  end
  for _, reference in ipairs(references) do
    if reference.id == command.ref_id and reference.template_id then return target, reference end
  end
  error('This placement no longer belongs to the selected instance or template.')
end

function M.prepare(command)
  local _, reference = resolve(command)
  local previous = reference.slot_assignments or {}
  if command.expected_assignments then
    assert(equal(copy_assignments(command.expected_assignments), previous), 'Slots changed before this edit could be applied.')
  end
  return {
    action = 'slot_apply', cell_id = command.cell_id, parent_id = command.parent_id, ref_id = reference.id,
    assignments = copy_assignments(command.assignments), expected_assignments = copy_assignments(previous),
  }
end

function M.from_draft(state, reference)
  local draft = state.pending_slots and state.pending_slots[reference]
  if not draft then return end
  return M.prepare{
    cell_id = not state.parent_template and state.camera_area and state.camera_area.id or nil,
    parent_id = state.parent_template and state.parent_template.id,
    ref_id = reference, assignments = draft.assignments, expected_assignments = draft.expected_assignments,
  }
end

function M.execute(player, command)
  local target, reference = resolve(command)
  assert(equal(command.expected_assignments, reference.slot_assignments or {}), 'Slots changed while this edit was queued.')
  local scope = command.parent_id and {parent_template = target} or {camera_area = target}
  runtime.assign_slots(player, scope, reference.id, command.assignments)
end

return M
