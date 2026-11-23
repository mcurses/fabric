local root = assert(arg[1])
local first = {id = 74, template_id = 3, slot_assignments = {[1] = 6}}
local second = {id = 75, template_id = 3, slot_assignments = {[1] = 7}}
local target = {id = 9, items = {first}}
local other = {id = 10, items = {second}}
local applied
package.loaded['__fabric-ui-playground__/runtime'] = {
  store = function() return {cells = {[9] = target, [10] = other}} end,
  assign_slots = function(_, scope, ref, assignments)
    applied = {target = scope.camera_area, ref = ref, assignments = assignments}
  end,
}

local slots = dofile(root .. '/slot_commands.lua')
local state = {
  camera_area = target,
  pending_slots = {[74] = {assignments = {[1] = 8}, expected_assignments = {[1] = 6}}},
}
local command = slots.from_draft(state, 74)
state.camera_area = other
state.pending_slots[74].assignments[1] = 9
slots.execute({}, command)
assert(applied.target == target and applied.ref == 74 and applied.assignments[1] == 8)

assert(not pcall(slots.prepare, {cell_id = 10, ref_id = 74, assignments = {}}))
assert(not pcall(slots.prepare, {cell_id = 9, ref_id = 74, assignments = {[-1] = 6}}))
first.slot_assignments[1] = 7
assert(not pcall(slots.execute, {}, command))
state.camera_area = target
assert(not pcall(slots.from_draft, state, 74))
print('PASS slot command owns its target and values and rejects stale edits')
