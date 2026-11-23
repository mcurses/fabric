local root = assert(arg[1])
local prefix = '__fabric-ui-playground__/'
local function copy(value)
  if type(value) ~= 'table' then return value end
  local result = {}
  for key, child in pairs(value) do result[key] = copy(child) end
  return result
end
local decoded = {}
package.loaded[prefix .. 'snapshots'] = {
  decode = function(value) return copy(decoded[value]) end,
  empty = function() return {entities = {}, tiles = {}} end,
  stack = function(snapshot)
    return {destroy = function() end}, {
      get_blueprint_entities = function() return copy(snapshot.entities) end,
      get_blueprint_tiles = function() return copy(snapshot.tiles) end,
    }
  end,
}
helpers = {
  table_to_json = function(value) return tostring(value.version) end,
  encode_string = function(value) return value end,
}
local function make_record(label, writable, name)
  local entities = {{name = name}}
  local tiles = {}
  local record = {label = label, valid = true, valid_for_write = writable,
    type = 'blueprint', blueprint_description = 'Original description'}
  record.get_blueprint_entities = function() return copy(entities) end
  record.get_blueprint_tiles = function() return copy(tiles) end
  record.is_blueprint_setup = function() return #entities + #tiles > 0 end
  record.set_blueprint_entities = function(value)
    assert(record.valid_for_write)
    entities = copy(value)
  end
  record.set_blueprint_tiles = function(value)
    assert(record.valid_for_write)
    tiles = copy(value)
  end
  record.export_record = function()
    local export = record.label .. '|' .. record.blueprint_description .. '|' .. (entities[1] and entities[1].name or '')
    decoded[export] = {entities = copy(entities), tiles = copy(tiles), label = record.label}
    return export
  end
  return record
end
local record = make_record('Chest template', true, 'iron-chest')
local personal = make_record('Chest template', false, 'small-lamp')
local book = {valid = true, type = 'blueprint-book', contents = {record}}
game = {blueprints = {book, personal}}
local Records = dofile(root .. '/blueprint_records.lua')
local function signature(snapshot)
  return snapshot.entities[1] and snapshot.entities[1].name or ''
end
local template = {id = 42, version = 3}
local expected = Records.prepare('Chest template')
record.label = 'New title'
assert(not pcall(Records.bind, template, 'Chest template', expected, signature))
assert(not template.library_binding)
local snapshot, selected, binding = Records.bind(template, 'New title', Records.prepare('New title'), signature)
assert(selected == record and snapshot.entities[1].name == 'iron-chest')
Records.accept(template, snapshot, selected, binding, {}, 3, signature)
assert(template.library_binding == binding and template.name == 'New title')
assert(record.blueprint_description:find('Original description', 1, true))
assert(record.blueprint_description:find('[Fabric metadata v1 3]', 1, true))
print('PASS only a unique writable Game blueprint can be bound, with a saved source precondition')

record.label = 'Renamed after binding'
Records.write(template, {entities = {{name = 'steel-chest'}}, tiles = {}}, {}, 4, signature)
assert(record.get_blueprint_entities()[1].name == 'steel-chest')
assert(template.name == 'Renamed after binding' and binding.signature == 'steel-chest')
record.set_blueprint_entities{{name = 'wooden-chest'}}
assert(not pcall(Records.write, template, {entities = {}, tiles = {}}, {}, 5, signature))
assert(record.get_blueprint_entities()[1].name == 'wooden-chest')
local new, source, source_binding = Records.refresh(template)
Records.accept(template, new, source, source_binding, {}, 5, signature)
assert(binding.signature == 'wooden-chest')
print('PASS bound publication keeps renames and requires explicit refresh after out-of-band content changes')

local duplicate = make_record('Copied record', true, 'steel-chest')
duplicate.blueprint_description = record.blueprint_description
book.contents = {record, duplicate}
assert(not pcall(Records.refresh, template))
assert(not pcall(Records.write, template, {entities = {}, tiles = {}}, {}, 6, signature))
book.contents = {}
assert(not pcall(Records.refresh, template))
assert(binding.signature == 'wooden-chest')
assert(record.get_blueprint_entities()[1].name == 'wooden-chest')
print('PASS ambiguous and missing sources freeze the published blueprint')
