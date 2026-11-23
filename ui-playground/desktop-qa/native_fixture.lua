-- Disposable setup helper. This mod is removed before a checkpoint is handed to the desktop runner.
local interface = 'fabric-native-fixture-prep'
local stations = {
  {action = 'place', x = 544, y = 544, state = 'empty'},
  {action = 'ghost', x = 598, y = 544, state = 'empty'},
  {action = 'cancel-ghost', x = 544, y = 598, state = 'ghost'},
  {action = 'remove', x = 598, y = 598, state = 'body'},
  {action = 'cancel-remove', x = 544, y = 652, state = 'marked'},
  {action = 'finish-remove', x = 744, y = 544, state = 'body', robots = true},
}

local rail_types = {
  ['straight-rail'] = true, ['half-diagonal-rail'] = true,
  ['curved-rail-a'] = true, ['curved-rail-b'] = true,
  ['elevated-straight-rail'] = true, ['elevated-half-diagonal-rail'] = true,
  ['elevated-curved-rail-a'] = true, ['elevated-curved-rail-b'] = true,
  ['legacy-straight-rail'] = true, ['legacy-curved-rail'] = true, ['rail-ramp'] = true,
}
local rail_context = {['rail-support'] = true, ['rail-signal'] = true, ['rail-chain-signal'] = true,
  ['train-stop'] = true}
local excluded_neighbor = {['entity-ghost'] = true, ['tile-ghost'] = true, character = true, roboport = true,
  locomotive = true, ['cargo-wagon'] = true, ['fluid-wagon'] = true, ['artillery-wagon'] = true}

local function at(position, x, y)
  return {x = position.x + x, y = position.y + y}
end

local function is_rail_context(entity)
  return rail_types[entity.type] or rail_context[entity.type]
end

local function detail(entity)
  return {name = entity.name, position = entity.position, direction = entity.direction, unit = entity.unit_number,
    ghost_name = entity.type == 'entity-ghost' and entity.ghost_name or nil}
end

local function rectangle(site, radius)
  return {{site.x - radius, site.y - radius}, {site.x + radius, site.y + radius}}
end

local function ground(world, force)
  for _, site in ipairs(stations) do world.request_to_generate_chunks(site, 2) end
  world.force_generate_chunk_requests()
  for _, site in ipairs(stations) do
    local area = rectangle(site, 25)
    assert(world.count_entities_filtered{area = area, force = force} == 0, 'Disposable station intersects original player assets')
    for _, entity in ipairs(world.find_entities_filtered{area = area}) do
      if entity.force == game.forces.neutral or entity.force == game.forces.enemy then entity.destroy() end
    end
    local fill = {}
    for x = site.x - 25, site.x + 25 do
      for y = site.y - 25, site.y + 25 do
        local tile = world.get_tile(x, y)
        if tile.collides_with('water_tile') then fill[#fill + 1] = {name = 'landfill', position = {x, y}} end
      end
    end
    world.set_tiles(fill, true, false)
    force.chart(world, area)
  end
end

local function authored_neighbor(templates, original)
  local p = original.position
  local nearby = templates.find_entities_filtered{area = rectangle(p, 18), force = original.force}
  local candidates = {}
  for _, candidate in ipairs(nearby) do
    if candidate ~= original and not excluded_neighbor[candidate.type] and candidate.unit_number
      and not candidate.has_flag('not-blueprintable') and candidate.to_be_deconstructed() == false then
      local c = candidate.position
      local distance = (c.x - p.x)^2 + (c.y - p.y)^2
      candidates[#candidates + 1] = {entity = candidate, distance = distance}
    end
  end
  table.sort(candidates, function(a, b)
    if a.distance == b.distance then return a.entity.unit_number < b.entity.unit_number end
    return a.distance < b.distance
  end)
  return candidates
end

local function copy_layout(world, force, source, site, nearby)
  local dx = site.x - 2 * math.floor(source.position.x / 2)
  local dy = site.y - 2 * math.floor(source.position.y / 2)
  local target = at(source.position, dx, dy)
  local clones = {}
  local function copy(entity)
    local result = world.create_entity{
      name = entity.name, position = at(entity.position, dx, dy), direction = entity.direction,
      force = force, quality = entity.quality.name,
    }
    if result then clones[#clones + 1] = result end
    return result
  end
  if is_rail_context(source) then
    for _, role in ipairs{'support', 'rail', 'attachment'} do
      for _, info in ipairs(nearby) do
        local candidate = info.entity
        if (role == 'support' and candidate.type == 'rail-support')
          or (role == 'rail' and rail_types[candidate.type])
          or (role == 'attachment' and rail_context[candidate.type] and candidate.type ~= 'rail-support') then
          copy(candidate)
        end
      end
    end
  end
  local function can_build()
    return world.can_place_entity{name = source.name, position = target, direction = source.direction,
      force = force, build_check_type = defines.build_check_type.manual}
  end
  local nearby_entity
  for _, item in ipairs(nearby) do
    if not is_rail_context(item.entity) then
      local candidate = copy(item.entity)
      if candidate then
        if can_build() then nearby_entity = candidate; break end
        candidate.destroy()
      end
    end
  end
  if not nearby_entity then
    for _, candidate in ipairs(clones) do
      if candidate.valid and not excluded_neighbor[candidate.type] then nearby_entity = candidate; break end
    end
  end
  return target, nearby_entity, clones, can_build()
end

local function planner_anchors(source, position, clones)
  local anchors = {}
  if not rail_types[source.type] then return anchors end
  local travel, connection = defines.rail_direction, defines.rail_connection_direction
  for _, side in ipairs{travel.front, travel.back} do
    for _, turn in ipairs{connection.left, connection.straight, connection.right} do
      local authored = source.get_connected_rail{rail_direction = side, rail_connection_direction = turn}
      if authored then
        local p = at(authored.position, position.x - source.position.x, position.y - source.position.y)
        for _, clone in ipairs(clones) do
          if clone.valid and clone.name == authored.name and clone.position.x == p.x and clone.position.y == p.y then
            anchors[#anchors + 1] = {entity = detail(clone), side = side, turn = turn}
          end
        end
      end
    end
  end
  return anchors
end

local function check_states(world, force, templates, prototype)
  local probe = stations[1]
  local sources = templates.find_entities_filtered{name = prototype, force = force}
  table.sort(sources, function(a, b) return a.unit_number < b.unit_number end)
  for index, source in ipairs(sources) do
    if index > 100 then break end
    local nearby = authored_neighbor(templates, source)
    local position, neighbor, clones, legal = copy_layout(world, force, source, probe, nearby)
    local target
    if legal and neighbor then
      target = world.create_entity{name = source.name, position = position, direction = source.direction,
        force = force, quality = source.quality.name}
    end
    local linked = not rail_types[source.type] or #planner_anchors(source, position, clones) > 0
    local compatible = linked and target and target.valid and target.minable and target.can_be_destroyed()
      and target.order_deconstruction(force)
    if target and target.valid then target.destroy() end
    for _, clone in ipairs(clones) do if clone.valid then clone.destroy() end end
    if compatible then return source, nearby end
  end
  error('No authored example supports the prepared placement and deconstruction checks: ' .. prototype)
end

local function worksite(world, force, site)
  local function make(name, x, y)
    return assert(world.create_entity{name = name, position = at(site, x, y), force = force}, name)
  end
  local port = make('roboport', 18, 14)
  local chest = make('storage-chest', 20.5, 11.5)
  local power = make('electric-energy-interface', 18.5, 19.5)
  power.electric_buffer_size = 100000000
  power.power_production = 10000000
  power.energy = power.electric_buffer_size
  make('substation', 22, 18)
  assert(port.get_inventory(defines.inventory.roboport_robot).insert{name = 'construction-robot', count = 8} == 8)
  return port, chest
end

local function prepare(prototype)
  assert(not storage.prepared, 'Use a separate disposable save for each prototype')
  local player = assert(game.get_player(1))
  local force = player.force
  local world = assert(game.surfaces.nauvis)
  local templates = assert(game.surfaces['Fabric Templates'])
  assert(remote.call('fabric-v1', 'catalog').build_mode == 'robots', 'Expected the exact report in robot mode')
  storage.prepared = true
  ground(world, force)
  local source, nearby = check_states(world, force, templates, prototype)
  local ingredient = assert(source.prototype.items_to_place_this[1], 'Prototype has no native placement item')
  local item = ingredient.name
  local page = player.get_active_quick_bar_page(1) or 1
  local filter = game.create_inventory(1)
  assert(filter[1].set_stack{name = item})
  player.set_quick_bar_slot(page, 1, filter[1])
  filter.destroy()
  local on_hand = player.get_item_count(item)
  if on_hand > 0 then player.remove_item{name = item, count = on_hand} end
  local result = {prototype = prototype, source = detail(source), source_surface = templates.name, world = world.name,
    item = item, quickbar_page = page, quickbar_slot = 1, stations = {}}
  for _, site in ipairs(stations) do
    local pos, neighbor, clones, legal = copy_layout(world, force, source, site, nearby)
    assert(neighbor and legal, 'No legal authored-neighbor footprint for ' .. site.action)
    local target
    local params = {name = source.name, position = pos, direction = source.direction, force = force,
      quality = source.quality.name}
    if site.state == 'ghost' then
      params.inner_name, params.name, params.expires = source.name, 'entity-ghost', false
      target = assert(world.create_entity(params), 'Could not stage ordinary ghost for cancellation')
    elseif site.state ~= 'empty' then
      target = assert(world.create_entity(params), 'Could not stage an ordinary body for the planner')
      if site.state == 'marked' then
        assert(target.order_deconstruction(force) and target.to_be_deconstructed(), 'Could not stage exact pending mark')
      end
    end
    local observed = {action = site.action, state = site.state, position = pos, direction = source.direction,
      neighbor = detail(neighbor), nearby_authored = {}, target = target and detail(target),
      ground_tile = world.get_tile(pos).name,
      interaction = rail_types[source.type] and 'rail-planner' or 'quickbar',
      rail_plan_anchors = planner_anchors(source, pos, clones)}
    for _, clone in ipairs(clones) do
      if clone.valid and is_rail_context(clone) then observed.nearby_authored[#observed.nearby_authored + 1] = detail(clone) end
    end
    if site.action == 'place' then
      local stock = assert(world.create_entity{name = 'steel-chest', position = at(site, -18.5, 14.5), force = force})
      assert(stock.get_inventory(defines.inventory.chest).insert{name = item, count = 12} == 12)
      observed.stock = detail(stock)
    elseif site.robots then
      local port, chest = worksite(world, force, site)
      observed.robot_port, observed.robot_storage = detail(port), detail(chest)
      storage.port, storage.robot_storage, storage.robot_target = port, chest, target
    end
    result.stations[#result.stations + 1] = observed
  end
  storage.player, storage.result = player, result
  return result
end

local function finish()
  local player, port, chest = storage.player, storage.port, storage.robot_storage
  local network = port.logistic_network
  if port.energy == 0 or not network or not chest.logistic_network
    or network.network_id ~= chest.logistic_network.network_id or network.available_construction_robots ~= 8 then
    return {ready = false}
  end
  local world = port.surface
  local labels = {}
  for _, station in ipairs(storage.result.stations) do
    local position = station.position
    local networks = world.find_logistic_networks_by_construction_area(position, player.force)
    if station.action == 'finish-remove' then
      assert(#networks == 1 and networks[1].network_id == network.network_id,
        'Native demolition target is outside the powered construction area')
      station.available_robots = network.available_construction_robots
    else
      for _, other in ipairs(networks) do
        assert(other.all_construction_robots == 0, 'Native bots could modify this station before the desktop action')
      end
      station.available_robots = 0
    end
    local chunk = {math.floor(position.x / 32), math.floor(position.y / 32)}
    if not player.force.is_chunk_charted(world, chunk) then return {ready = false} end
    labels[#labels + 1] = {position = position, text = 'QA ' .. station.action}
  end
  for _, label in ipairs(labels) do assert(player.force.add_chart_tag(world, label)) end
  -- Keep the actor's controller and gear. The map labels identify the six stations.
  return {ready = true, available_robots = network.available_construction_robots, plan = storage.result}
end

remote.add_interface(interface, {prepare = prepare, finish = finish})
