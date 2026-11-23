-- Disposable replacement control script for the exact legacy mod. No legacy
-- ticks, configuration migrations, GUI actions or world writes are registered.
local BLOCK = 160
local COOP = 'cooperative-blueprinting-v1'
local BELTS = {['transport-belt'] = true, ['underground-belt'] = true, splitter = true,
  loader = true, ['loader-1x1'] = true, ['linked-belt'] = true}

local function sorted_keys(source)
  local keys = {}
  for key in pairs(source or {}) do keys[#keys + 1] = key end
  table.sort(keys, function(a,b)
    if type(a) ~= type(b) then return type(a) < type(b) end
    if type(a) == 'number' or type(a) == 'string' then return a < b end
    return tostring(a) < tostring(b)
  end)
  return keys
end

local function write_line(name, value, append)
  helpers.write_file(name, helpers.table_to_json(value) .. '\n', append)
end

local function attr(object, key)
  local ok, value = pcall(function() return object[key] end)
  if ok then return value end
end

local opaque = {}
local function packed(value, path, trail)
  local kind = type(value)
  if kind == 'number' and (value ~= value or value == math.huge or value == -math.huge) then
    return {number = tostring(value)}
  end
  if kind == 'string' or kind == 'number' or kind == 'boolean' then return value end
  if kind == 'table' then
    trail = trail or {}
    if not trail[value] then
      trail[value] = true
      local entries = {}
      for _, key in ipairs(sorted_keys(value)) do
        local child = path .. '/' .. tostring(key)
        entries[#entries + 1] = {key = packed(key, child .. '/key', trail), value = packed(value[key], child, trail)}
      end
      trail[value] = nil
      return {entries = entries}
    end
    kind = 'cycle'
  end
  local object = attr(value, 'object_name') or kind
  local descriptor = {opaque = object, valid = attr(value, 'valid'), index = attr(value, 'index'),
    unit_number = attr(value, 'unit_number')}
  opaque[#opaque + 1] = {path = path, object = object}
  return descriptor
end

local function subset(source, excluded)
  local out = {}
  for key, value in pairs(source or {}) do if not excluded[key] then out[key] = value end end
  return out
end

local function position(value) return value and {x = value.x, y = value.y} end

local function ghost_name(entity)
  if entity.type == 'entity-ghost' or entity.type == 'tile-ghost' then return entity.ghost_name end
end

local function entity_key(entity)
  local p = entity.position
  return table.concat({entity.surface.index,entity.name,ghost_name(entity) or '',
    p.x,p.y,entity.direction,entity.quality.name,entity.unit_number or ''}, '|')
end

local function inventory_state(entity)
  if entity.type == 'entity-ghost' or entity.type == 'tile-ghost' then return {} end
  local result = {}
  for index = 1, entity.get_max_inventory_index() do
    local inventory = entity.get_inventory(index)
    if inventory and inventory.valid and not inventory.is_empty() then
      result[#result + 1] = {index = index, contents = inventory.get_contents()}
    end
  end
  return result
end

local function stack_state(stack)
  if not (stack and stack.valid_for_read) then return end
  local row = {name = stack.name, count = stack.count, quality = stack.quality.name}
  if stack.is_blueprint or stack.is_blueprint_book or stack.is_deconstruction_item or stack.is_upgrade_item then
    row.export = stack.export_stack()
  end
  return row
end

local function wire_state(entity)
  local result = {}
  for _, connector in pairs(entity.get_wire_connectors(false)) do
    for _, connection in pairs(connector.connections) do
      local other = connection.target
      local row = {source = connector.wire_connector_id, target = other.wire_connector_id,
        other = entity_key(other.owner), origin = connection.origin}
      result[#result + 1] = row
    end
  end
  table.sort(result, function(a,b) return helpers.table_to_json(a) < helpers.table_to_json(b) end)
  return result
end

local function entity_state(entity)
  local p = entity.position
  local row = {key = entity_key(entity), name = entity.name, ghost_name = ghost_name(entity),
    type = entity.type, force = entity.force.name, direction = entity.direction, quality = entity.quality.name,
    x = p.x, y = p.y, surface = entity.surface.index, unit_number = entity.unit_number,
    description = attr(entity,'combinator_description'), inventory = inventory_state(entity), wires = wire_state(entity)}
  local marked = entity.to_be_deconstructed()
  if marked then row.deconstruction = true end
  local fluid_count = attr(entity,'fluids_count') or 0
  if fluid_count > 0 then
    row.fluid = {}
    for index = 1, fluid_count do
      local fluid = entity.get_fluid(index)
      if fluid then row.fluid[#row.fluid + 1] = {index = index, contents = fluid} end
    end
  end
  if BELTS[entity.type] then
    row.transport = {}
    for index = 1, entity.get_max_transport_line_index() do
      local line = entity.get_transport_line(index)
      if line and #line > 0 then row.transport[#row.transport + 1] = {index = index, contents = line.get_contents()} end
    end
  end
  if entity.type == 'inserter' then row.held_stack = stack_state(entity.held_stack) end
  return row
end

local function block_area(block)
  local origin = (storage.origin or {})[block.surface] or {x = 0, y = 0}
  local x, y = origin.x + BLOCK * block.bx, origin.y + BLOCK * block.by
  return {{x,y},{x+BLOCK,y+BLOCK}}
end

local function world_snapshot(phase)
  local output = phase .. '-world.jsonl'
  write_line(output, {kind = 'world',tick = game.tick}, false)
  local managed = {}
  for _, block in pairs(storage.blocks) do managed[block.surface] = true end
  local force = assert(game.forces.player)
  for _, index in ipairs(sorted_keys(managed)) do
    local surface = assert(game.surfaces[index])
    local entities = surface.find_entities_filtered{force = force}
    local result = {}
    for _, entity in pairs(entities) do result[#result + 1] = entity_state(entity) end
    table.sort(result, function(a,b) return a.key < b.key end)
    write_line(output, {kind = 'surface',index = index,name = surface.name,
      total_entities = surface.count_entities_filtered{},player_entities = result}, true)
  end
  local settings = phase .. '-cooperative.jsonl'
  write_line(settings, {kind = 'cooperative',tick = game.tick}, false)
  local inv = game.create_inventory(1)
  for _, key in ipairs(sorted_keys(storage.blocks)) do
    local block = storage.blocks[key]
    local stack = inv[1]
    stack.set_stack{name = 'blueprint'}
    local params = {surface = assert(game.surfaces[block.surface]), force = force, area = block_area(block),
      include_station_names = true, include_trains = false, include_fuel = false, include_modules = true}
    if remote.interfaces[COOP] and remote.interfaces[COOP].create_blueprint then
      remote.call(COOP, 'create_blueprint', stack, params)
    else
      stack.create_blueprint(params)
    end
    write_line(settings, {kind = 'block',key = key,surface = block.surface,
      bp = stack.is_blueprint_setup() and stack.export_stack() or nil}, true)
  end
  inv.destroy()
end

local function export_legacy()
  assert(type(storage.modules) == 'table' and type(storage.blocks) == 'table', 'Existing Block Versions state required')
  local target = 'legacy.jsonl'
  local headline = {kind = 'manifest',schema = 1,tick = game.tick,block_size = BLOCK,
    mods = script.active_mods,source_label = storage.source_label,source_kind = storage.source_kind, surfaces = {}}
  for _, surface in pairs(game.surfaces) do headline.surfaces[#headline.surfaces + 1] = {index = surface.index,
    name = surface.name,origin = position((storage.origin or {})[surface.index])} end
  write_line(target, headline, false)
  opaque = {}
  for _, key in ipairs(sorted_keys(storage.modules)) do
    local module = storage.modules[key]
    write_line(target, {kind = 'module',key = key,raw = packed(subset(module, {versions = true}), 'modules/'..key)}, true)
    for _, version in ipairs(sorted_keys(module.versions)) do
      local record = module.versions[version]
      write_line(target, {kind = 'version',key = key,version = version,
        raw = packed(record, 'modules/'..key..'/versions/'..version)}, true)
    end
  end
  for _, key in ipairs(sorted_keys(storage.blocks)) do
    write_line(target, {kind = 'block',key = key,raw = packed(storage.blocks[key], 'blocks/'..key)}, true)
  end
  local function excluded(key)
    return key == 'modules' or key == 'blocks' or key == 'conflict_cache' or key == 'sig_cache'
  end
  local remainder = {}
  for key, value in pairs(storage) do if not excluded(key) then remainder[key] = value end end
  write_line(target, {kind = 'storage',excluded = {'modules','blocks','conflict_cache','sig_cache'},
    raw = packed(remainder, 'storage')}, true)
  if storage.inv and storage.inv.valid then
    local contents = {}
    for index = 1, #storage.inv do
      local row = stack_state(storage.inv[index])
      if row then contents[#contents + 1] = {index = index, stack = row} end
    end
    write_line(target, {kind = 'legacy_inventory',slots = #storage.inv,contents = contents}, true)
  end
  local library_found = false
  for _, record in pairs(game.blueprints) do
    if record.valid and record.type == 'blueprint-book' and record.label == storage.source_label then
      library_found = true
      write_line(target, {kind = 'library',label = record.label,bp = record.export_record()}, true)
    end
  end
  write_line(target, {kind = 'diagnostics',library_found = library_found,opaque = opaque}, true)
end

local function decode_probe()
  local path = 'shadow-decode.jsonl'
  write_line(path, {kind = 'decode',tick = game.tick}, false)
  for _, key in ipairs(sorted_keys(storage.modules)) do
    local module = storage.modules[key]
    for _, version in ipairs(sorted_keys(module.versions)) do
      local record = module.versions[version]
      if record.bp then
        local decoded = assert(helpers.json_to_table(helpers.decode_string(record.bp:sub(2))).blueprint,
          'Expected a blueprint revision: ' .. key .. ':' .. version)
        local row = {kind = 'revision',module = key,version = version,
          entities = #(decoded.entities or {}),tiles = #(decoded.tiles or {}),connections = #(decoded.wires or {})}
        for _, entity in ipairs(decoded.entities or {}) do row.connections = row.connections + #(entity.wires or {}) end
        write_line(path, row, true)
      end
    end
  end
end

commands.add_command('bv-rehearse', 'Read and decode archived Block Versions without advancing the world', function()
  local tick = game.tick
  world_snapshot('before')
  export_legacy()
  decode_probe()
  world_snapshot('after')
  assert(game.tick == tick, 'World comparison must finish within one tick')
  helpers.write_file('ready.txt', tostring(tick), false)
end)
