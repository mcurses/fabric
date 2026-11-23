local root = assert(arg[1])
local prefix = '__fabric-ui-playground__/'
package.loaded[prefix .. 'snapshots'] = dofile(root .. '/snapshots.lua')
package.loaded[prefix .. 'templater_versions'] = dofile(root .. '/templater_versions.lua')
package.loaded[prefix .. 'blueprint_records'] = dofile(root .. '/blueprint_records.lua')
package.loaded[prefix .. 'instant_retirement'] = dofile(root .. '/instant_retirement.lua')
for _, name in ipairs({'builder', 'diff', 'ghosts', 'fixtures/library', 'reference_claims', 'robot_builder'}) do
  package.loaded[prefix .. name] = {}
end
package.loaded[prefix .. 'slots'] = {bind = function() end}
local R = dofile(root .. '/runtime.lua')
package.loaded[prefix .. 'runtime'] = R
local Commands = dofile(root .. '/template_commands.lua')
local Versions = package.loaded[prefix .. 'templater_versions']

local function own(name, number)
  return {entities = {{name = name, entity_number = number, position = {x = 0.5, y = 0.5}}}}
end

local template = {
  id = 1, version = 7, snapshot = own('iron-chest', 1),
  children = {{id = 5, template_id = 2}}, committed_refs = {{id = 5, template_id = 2}},
}
local filler = {
  id = 2, version = 2, snapshot = own('small-lamp', 1),
  children = {}, committed_refs = {},
}
storage = {fabric_snapshot = {templates = {template, filler}, order = {1, 2}, cells = {}}}

local rebuilds = 0
local draft = own('iron-chest', 100)
R.capture = function() return draft end
R.render_editor = function(_, t, rendered) draft = rendered or t.snapshot end
R.ensure_area = function() end
R.rebuild_world = function() rebuilds = rebuilds + 1 end

template.name = 'Renamed'
draft.entities[1].direction = 0
draft.entities[1].tags = {fabric_playground_cut_v1 = {op = 1}}
assert(R.commit({}, template) == 7 and rebuilds == 0, 'Label and incidental capture fields never publish')

draft = own('steel-chest', 100)
assert(R.commit({}, template) == 8 and rebuilds == 1)
assert(Versions.get(template, 8).dependencies[2] == 2)
assert(Versions.get(template, 7).snapshot.entities[1].name == 'iron-chest')
local old = Versions.get(template, 7)
old.snapshot.entities[1].name = 'attempt to change archive'
old.references[1].template_id = 1
assert(Versions.get(template, 7).snapshot.entities[1].name == 'iron-chest')
assert(Versions.get(template, 7).references[1].template_id == 2)

assert(not pcall(Commands.prepare, {action = 'edit_checkout', id = 1, version = 6}))
local checkout = Commands.prepare{action = 'edit_checkout', template_id = 1, version = 7}
Commands.execute({}, checkout)
assert(template.version == 8 and template.edit_version == 7 and template.draft_dirty)
assert(template.snapshot.entities[1].name == 'steel-chest' and draft.entities[1].name == 'iron-chest')
assert(rebuilds == 1, 'Checkout cannot change placed instances')
assert(R.commit({}, template) == 9 and rebuilds == 2)
assert(not pcall(Commands.execute, {}, checkout), 'A delayed checkout must validate the published revision')
assert(table.concat(Commands.versions(1), ',') == '7,8,9')
assert(Versions.get(template, 8).snapshot.entities[1].name == 'steel-chest')

local reset = Commands.prepare{action = 'edit_checkout', id = 1, version = 9}
Commands.execute({}, reset)
assert(template.version == 9 and template.edit_version == 9 and not template.draft_dirty and rebuilds == 2)
print('PASS immutable template versions, metadata-only no-op, checkout and revert')
