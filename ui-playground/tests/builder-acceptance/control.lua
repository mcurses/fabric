local interface = 'fabric-ui-test'
local api = 'fabric-v1'
local initialize_id, publish_id, reconcile_id = 'builder-initialize', 'builder-publish', 'builder-reconcile'
local blocked_id = 'builder-blocked'
local position = {
  chest = {x = -2.5, y = 0.5},
  combinator = {x = 0.5, y = 0.5},
  lamp = {x = 2.5, y = 0.5},
  blocked_lamp = {x = 5.5, y = 0.5},
}
local names = {chest = 'steel-chest', combinator = 'constant-combinator', lamp = 'small-lamp', blocked_lamp = 'small-lamp'}
local red = defines.wire_connector_id.circuit_red
local server_restart = script.test_arg == nil
local reloaded = false

script.on_load(function() reloaded = true end)

local function trace(event, data)
  helpers.write_file('builder-observations.jsonl', helpers.table_to_json{tick = game.tick, event = event, data = data} .. '\n', true)
end

local function point(center, offset)
  return {x = center.x + offset.x, y = center.y + offset.y}
end

local function scenario_input()
  local seed = script.test_arg and tonumber(script.test_arg:match('^builder:(%d+)$'))
  if not seed then
    return {translation = {x = 0, y = 0}, stock = 37, override_instance = 1, extra_chests = 0}
  end
  local rng = game.create_random_generator(seed)
  return {
    seed = seed,
    translation = {x = (rng(0, 4) - 2) * 2, y = (rng(0, 4) - 2) * 2},
    stock = rng(1, 99),
    override_instance = rng(1, 2),
    extra_chests = rng(1, 5),
  }
end

local function at(center, kind)
  return point(point(center, position[kind]), storage.input.translation)
end

local function extra_position(center, index)
  return point(point(center, {x = -11.5 + index * 2, y = 8.5}), storage.input.translation)
end

local function get(surface, center, kind)
  return surface.find_entity(names[kind], at(center, kind))
end

local function place(surface, center, kind, force)
  return assert(surface.create_entity{
    name = names[kind], position = at(center, kind), force = force,
    raise_built = true,
  }, 'Could not place ' .. kind)
end

local function connector(entity)
  return assert(entity.get_wire_connector(red, true))
end

local function publish(player, request_id, previous_version)
  local command = {
    action = 'edit_commit', template_id = storage.fixture.template, expected_version = previous_version,
  }
  local status = remote.call(api, 'submit', player.index, request_id, command)
  assert(status.status == 'queued', 'Publish must enter the real application queue')
  trace('submit', {request = request_id, command = command, status = status})
end

local function status(player, request_id)
  local job = remote.call(api, 'status', player.index, request_id)
  assert(job.status ~= 'failed' and job.status ~= 'interrupted' and job.status ~= 'unknown',
    job.error or ('Unexpected job status: ' .. job.status))
  return job
end

local function verify_placement_validation(player)
  local catalog = remote.call(api, 'catalog')
  local command = {
    action = 'place_template', cell_id = #catalog.instances + 1, template_id = storage.fixture.template,
    position = storage.fixture.instances[1], expected_version = storage.fixture.version,
  }
  local function reject(request, expected)
    local ok, failure = pcall(remote.call, api, 'submit', player.index, request, command)
    assert(not ok and tostring(failure):find(expected, 1, true), 'Unexpected placement result: ' .. tostring(failure))
    assert(remote.call(api, 'status', player.index, request).status == 'unknown',
      'Invalid placement must leave no pending application request')
    trace('placement-rejected', {request = request, command = command, error = expected})
  end
  reject('builder-unknown-instance', 'Unknown Fabric instance')
  command.cell_id = catalog.instances[1].id
  command.expected_version = storage.fixture.version + 1
  reject('builder-stale-placement', 'Template version changed')
end

local function expect_preserved(world, center, index)
  local prior = storage.before[index]
  local chest = assert(get(world, center, 'chest'), 'Missing old chest')
  local combinator = assert(get(world, center, 'combinator'), 'Missing old combinator')
  assert(chest.unit_number == prior.chest and combinator.unit_number == prior.combinator,
    'Publish replaced an existing instance entity')
  assert(chest.get_inventory(defines.inventory.chest).get_item_count('iron-plate') == storage.input.stock,
    'Publish changed chest contents')
  assert(combinator.get_control_behavior().enabled == (index ~= storage.input.override_instance),
    'Local settings must survive in the selected instance only')
  assert(connector(chest).is_connected_to(connector(combinator)), 'Publish removed an existing circuit wire')
  for number, unit in ipairs(prior.extras) do
    local extra = assert(world.find_entity('wooden-chest', extra_position(center, number)), 'Missing retained seeded chest')
    assert(extra.unit_number == unit, 'Publish replaced a retained seeded chest')
  end
  return combinator
end

local function verify_publication(world)
  local units = {}
  for index, center in ipairs(storage.fixture.instances) do
    local combinator = expect_preserved(world, center, index)
    local lamp = assert(get(world, center, 'lamp'), 'Missing new lamp in instance ' .. index)
    assert(connector(combinator).is_connected_to(connector(lamp)), 'Missing published wire to new lamp')
    units[index] = lamp.unit_number
  end
  return units
end

local function verify_previous_publication(world)
  for index, unit in ipairs(verify_publication(world)) do
    assert(unit == storage.published_units[index], 'A later request replaced an existing lamp')
  end
end

local function world_units(world)
  local units = {}
  for _, entity in ipairs(world.find_entities_filtered{force = 'player'}) do
    if entity.type ~= 'character' then
      units[#units + 1] = entity.name .. '/' .. tostring(entity.unit_number)
    end
  end
  table.sort(units)
  return table.concat(units, ',')
end

local function charted(player, world, entity_position)
  local chunk = {x = math.floor(entity_position.x / 32), y = math.floor(entity_position.y / 32)}
  return player.force.is_chunk_charted(world, chunk)
end

local function world_layout(player, world)
  local entities = {}
  for _, entity in ipairs(world.find_entities_filtered{force = player.force}) do
    if entity.type ~= 'character' then
      entities[#entities + 1] = {name = entity.name, unit = entity.unit_number, position = entity.position}
    end
  end
  local expected = {}
  for index, center in ipairs(storage.fixture.instances) do
    expected[index] = {}
    for kind in pairs(position) do
      local p = at(center, kind)
      expected[index][kind] = {position = p, tile = world.get_tile(p).name, charted = charted(player, world, p)}
    end
  end
  return {entities = entities, expected = expected}
end

script.on_event(defines.events.on_tick, function(event)
  local player = game.get_player(1)
  if not player then return end
  local phase = storage.phase
  if not phase then
    storage.input = scenario_input()
    assert(script.test_arg == 'builder' or storage.input.seed or (server_restart and game.is_multiplayer()))
    storage.fixture = remote.call(interface, 'prepare_builder_fixture', player.index, storage.input.seed)
    trace('input', storage.input)
    trace('fixture', storage.fixture)
    local world = game.surfaces['Fabric Builder World']
    for _, center in ipairs(storage.fixture.instances) do
      player.force.chart(world, {{center.x - 16, center.y - 16}, {center.x + 16, center.y + 16}})
    end
    storage.phase = 'prepare'
    return
  end

  local world = game.surfaces['Fabric Builder World']
  local drafts = game.surfaces['Fabric Builder Drafts']
  if phase == 'prepare' then
    for _, center in ipairs(storage.fixture.instances) do
      for kind in pairs(position) do
        if not charted(player, world, at(center, kind)) then return end
      end
      for number = 1, storage.input.extra_chests do
        if not charted(player, world, extra_position(center, number)) then return end
      end
    end
    local center = storage.fixture.draft
    local chest = place(drafts, center, 'chest', player.force)
    local combinator = place(drafts, center, 'combinator', player.force)
    assert(connector(chest).connect_to(connector(combinator)))
    for number = 1, storage.input.extra_chests do
      assert(drafts.create_entity{name = 'wooden-chest', position = extra_position(center, number), force = player.force, raise_built = true})
    end
    verify_placement_validation(player)
    publish(player, initialize_id, storage.fixture.version)
    storage.phase = 'initialize'
    return
  end
  if phase == 'initialize' and status(player, initialize_id).status == 'settled' then
    trace('initial-world', world_layout(player, world))
    storage.before = {}
    for index, center in ipairs(storage.fixture.instances) do
      local chest = assert(get(world, center, 'chest'), 'Initial publish did not build a chest')
      local combinator = assert(get(world, center, 'combinator'), 'Initial publish did not build a combinator')
      assert(connector(chest).is_connected_to(connector(combinator)), 'Initial publish did not connect the circuit wire')
      local stock = storage.input.stock
      assert(chest.get_inventory(defines.inventory.chest).insert{name = 'iron-plate', count = stock} == stock)
      if index == storage.input.override_instance then combinator.get_control_behavior().enabled = false end
      local extras = {}
      for number = 1, storage.input.extra_chests do
        local extra = assert(world.find_entity('wooden-chest', extra_position(center, number)), 'Missing seeded chest on initial publish')
        extras[number] = extra.unit_number
      end
      storage.before[index] = {chest = chest.unit_number, combinator = combinator.unit_number, extras = extras}
    end
    local combinator = get(drafts, storage.fixture.draft, 'combinator')
    local lamp = place(drafts, storage.fixture.draft, 'lamp', player.force)
    assert(connector(combinator).connect_to(connector(lamp)))
    publish(player, publish_id, storage.fixture.version + 1)
    storage.phase = 'publish'
  elseif phase == 'publish' then
    local lamps = 0
    for _, center in ipairs(storage.fixture.instances) do
      if get(world, center, 'lamp') then lamps = lamps + 1 end
    end
    local job = status(player, publish_id)
    assert(job.status ~= 'settled', 'Publish finished before any partial world checkpoint')
    if lamps == 1 then
      assert(job.status == 'running')
      storage.checkpoint = {tick = event.tick, index = job.step, total = job.steps}
      storage.phase = 'checkpoint'
      trace('checkpoint', {request = publish_id, status = job, units = world_units(world), world = world_layout(player, world)})
      log('BUILDER_CHECKPOINT_PASS')
      if server_restart then
        game.server_save('fabric-builder-mid-job')
      else
        game.reload_mods()
      end
    end
  elseif phase == 'checkpoint' then
    if server_restart and not reloaded then return end
    assert(reloaded, 'The scenario must continue after the engine reloads its Lua state')
    assert(event.tick > storage.checkpoint.tick, 'Resume must advance the game')
    local job = status(player, publish_id)
    if job.status ~= 'settled' then
      assert(job.status == 'running' and job.step >= storage.checkpoint.index and job.steps == storage.checkpoint.total,
        'Resumed job lost execution position')
      return
    end
    local duplicate = remote.call(api, 'submit', player.index, publish_id, {
      action = 'edit_commit', template_id = storage.fixture.template, expected_version = storage.fixture.version + 1,
    })
    assert(duplicate.status == 'settled' and duplicate.finished == job.finished, 'Reload lost request idempotency')
    storage.published_units = verify_publication(world)
    storage.world_units = world_units(world)
    trace('resumed', {request = publish_id, status = job, units = storage.world_units})
    local command = {action = 'rebuild_instance'}
    local reconcile = remote.call(api, 'submit', player.index, reconcile_id, command)
    assert(reconcile.status == 'queued')
    trace('submit', {request = reconcile_id, command = command, status = reconcile})
    storage.phase = 'reconcile'
    log('BUILDER_PUBLICATION_RESUME_PASS')
  elseif phase == 'reconcile' and status(player, reconcile_id).status == 'settled' then
    verify_previous_publication(world)
    assert(world_units(world) == storage.world_units, 'Repeat reconciliation altered another world entity')
    local state = remote.call(interface, 'inspect', player.index)
    assert(state.last_rebuilt_cells == 0, 'Repeat reconciliation must schedule zero world changes')
    trace('no-op', {request = reconcile_id, affected_instances = 0, units = storage.world_units})
    local footprint = at(storage.fixture.instances[1], 'blocked_lamp')
    local blocker = assert(world.create_entity{name = 'steel-chest', position = footprint, force = player.force, raise_built = true})
    assert(blocker.get_inventory(defines.inventory.chest).insert{name = 'iron-gear-wheel', count = 19} == 19)
    storage.blocker = {unit = blocker.unit_number, position = footprint}
    trace('player-blocker', storage.blocker)
    place(drafts, storage.fixture.draft, 'blocked_lamp', player.force)
    publish(player, blocked_id, storage.fixture.version + 2)
    storage.phase = 'blocked-publication'
  elseif phase == 'blocked-publication' then
    local job = remote.call(api, 'status', player.index, blocked_id)
    assert(job.status ~= 'settled', 'Builder settled while the published footprint was obstructed')
    assert(job.status ~= 'unknown' and job.status ~= 'interrupted', 'Builder lost the obstructed request')
    if job.status ~= 'blocked' and job.status ~= 'failed' then return end
    trace('blocked', {request = blocked_id, status = job, units = world_units(world)})
    assert(job.error and job.error:find('could not place', 1, true), job.error or 'Missing placement failure')
    local blocker = assert(world.find_entity('steel-chest', storage.blocker.position), 'Fabric destroyed the external blocker')
    assert(blocker.unit_number == storage.blocker.unit, 'Fabric replaced the external blocker')
    local inventory = blocker.get_inventory(defines.inventory.chest)
    assert(inventory.get_item_count('iron-gear-wheel') == 19, 'Fabric altered the external blocker inventory')
    assert(not get(world, storage.fixture.instances[1], 'blocked_lamp'), 'Fabric built through the external blocker')
    verify_previous_publication(world)
    log('BUILDER_OBSTRUCTION_PRESERVATION_PASS')
    assert(inventory.remove{name = 'iron-gear-wheel', count = 19} == 19)
    assert(blocker.destroy{raise_destroy = true}, 'The test actor could not clear the confirmed blocker')
    trace('player-cleared-blocker', {unit = storage.blocker.unit, recovered_items = 19})
    local resumed = remote.call(api, 'retry', player.index, blocked_id)
    assert(resumed.status == 'running' and resumed.started == job.started and resumed.step == job.step,
      'Retry must resume the same saved request and step')
    storage.retry_started = job.started
    storage.phase = 'retry-publication'
    trace('retry', {request = blocked_id, status = resumed})
  elseif phase == 'retry-publication' then
    local job = status(player, blocked_id)
    if job.status ~= 'settled' then return end
    assert(job.started == storage.retry_started and job.finished > job.started, 'Retry must settle the original request')
    local built = {}
    for index, center in ipairs(storage.fixture.instances) do
      local lamp = assert(get(world, center, 'blocked_lamp'), 'Recovered publication did not build its lamp in instance ' .. index)
      built[index] = lamp.unit_number
    end
    verify_previous_publication(world)
    trace('retry-settled', {request = blocked_id, status = job, new_units = built, units = world_units(world)})
    storage.phase = 'done'
    log('BUILDER_OBSTRUCTION_RETRY_PASS')
    log('BUILDER_ACCEPTANCE_PASS')
    if server_restart then
      helpers.write_file('builder-restart-pass.txt', 'BUILDER_ACCEPTANCE_PASS', false)
    else
      script.finish_test(true)
    end
  end
end)
