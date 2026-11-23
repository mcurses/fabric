local api = 'fabric-v1'
local world_name = 'Fabric Builder World'
local draft_name = 'Fabric Builder Drafts'
local lamp = 'small-lamp'
local publish_request = 'robot-publish'
local overlap_request = 'robot-overlap'
local partial_request = 'robot-partial-overlap'
local readd_request = 'robot-readd'
local repeated_request = 'robot-reapply-same-input'
local remove_request = 'robot-remove'
local foreign_build_request = 'robot-foreign-mark-build'
local foreign_remove_request = 'robot-foreign-mark-remove'
local foreign_readd_request = 'robot-foreign-mark-readd'
local renamed = 'Builder fixture renamed with native ghosts pending'
local server_restart = script.test_arg == nil
local reloaded = false
local checkpoint_requested = false

script.on_load(function() reloaded = true end)

local function trace(event, data)
  local line = helpers.table_to_json{tick = game.tick, event = event, data = data}
  helpers.write_file('robot-observations.jsonl', line .. '\n', true)
end

local function input()
  local seed = script.test_arg and tonumber(script.test_arg:match('^robot%-builder:(%d+)$'))
  if not seed then return {pieces = 3, partial_stock = 1, row = server_restart and .5 or -3.5, robots = 4} end
  local rng = game.create_random_generator(seed)
  local pieces = rng(2, 4)
  return {seed = seed, pieces = pieces, partial_stock = rng(1, pieces - 1), row = rng(-2, 2) * 2 + .5, robots = rng(2, 5)}
end

local function position(center, index)
  return {x = center.x - 5.5 + index * 2, y = center.y + storage.input.row}
end

local function key(p)
  return p.x .. ',' .. p.y
end

local function create(surface, force, name, x, y)
  return assert(surface.create_entity{name = name, position = {x, y}, force = force, raise_built = true},
    'Failed to create robot test fixture: ' .. name)
end

local function setup_network(surface, force, center)
  local x, y = center.x, center.y
  local generator = create(surface, force, 'electric-energy-interface', x + 8, y + 13)
  generator.electric_buffer_size = 100000000
  generator.power_production = 10000000
  generator.energy = generator.electric_buffer_size
  local pole = create(surface, force, 'substation', x + 12, y + 12)
  local port = create(surface, force, 'roboport', x + 8, y + 8)
  local on_hand = port.get_inventory(defines.inventory.roboport_robot)
  assert(on_hand.insert{name = 'construction-robot', count = storage.input.robots} == storage.input.robots)
  local storage_chest_name = prototypes.entity['storage-chest'] and 'storage-chest' or 'logistic-chest-storage'
  local chest = create(surface, force, storage_chest_name, x + 12.5, y + 7.5)
  local unrelated = create(surface, force, 'steel-chest', x - 8.5, y + 8.5)
  assert(unrelated.get_inventory(defines.inventory.chest).insert{name = 'iron-gear-wheel', count = 19} == 19)
  local foreign = assert(surface.create_entity{name = 'entity-ghost', inner_name = 'transport-belt',
    position = {x - 8.5, y - 8.5}, force = force, expires = false, raise_built = true})
  return {
    port = port, chest = chest, unrelated = unrelated, foreign = foreign,
    assets = {generator, pole, port, chest, unrelated},
    asset_units = {generator.unit_number, pole.unit_number, port.unit_number, chest.unit_number, unrelated.unit_number},
  }
end

local function inventory(network)
  return network.chest.get_inventory(defines.inventory.chest)
end

local function check_assets()
  for _, network in ipairs(storage.networks) do
    for index, asset in ipairs(network.assets) do
      assert(asset.valid and asset.unit_number == network.asset_units[index], 'Builder changed unrelated infrastructure')
      assert(not asset.to_be_deconstructed(), 'Builder ordered unrelated infrastructure removed')
    end
    assert(network.unrelated.get_inventory(defines.inventory.chest).get_item_count('iron-gear-wheel') == 19,
      'Builder changed unrelated chest contents')
    assert(network.foreign.valid and network.foreign.ghost_name == 'transport-belt',
      'Builder discarded an unrelated non-Fabric ghost')
  end
end

local function network_ready(network)
  local robots = network.port.logistic_network
  local storage_network = network.chest.logistic_network
  return network.port.energy > 0 and robots and storage_network and robots.network_id == storage_network.network_id
    and robots.available_construction_robots == storage.input.robots
end

local function change_phase(phase)
  storage.phase = phase
  storage.phase_tick = game.tick
end

local function submit(player, request, version)
  local command = {action = 'edit_commit', template_id = storage.fixture.template, expected_version = version}
  local value = remote.call(api, 'submit', player.index, request, command)
  assert(value.status == 'queued', 'Command must queue: ' .. request)
  storage.actors[request] = player.index
  trace('submit', {request = request, command = command, status = value, actor = player.index})
end

local function status(player, request)
  local value = remote.call(api, 'status', storage.actors[request] or player.index, request)
  assert(value.status ~= 'unknown' and value.status ~= 'failed' and value.status ~= 'interrupted',
    value.error or ('Unexpected request state: ' .. value.status))
  return value
end

local function idle()
  return not remote.call('fabric-ui-test', 'busy')
end

local function progress()
  return remote.call(api, 'construction_status')
end

local function find_action(root, action)
  if root.tags.action == action then return root end
  for _, child in ipairs(root.children) do
    local found = find_action(child, action)
    if found then return found end
  end
end

local function click(player, element)
  remote.call('fabric-ui-test', 'click', player.index, assert(element, 'Missing expected GUI action'))
end

local function open(player, action, template)
  local element = player.gui.top.add{type = 'button', tags = {action = action, id = template}}
  click(player, element)
  if element.valid then element.destroy() end
end

local function rename_while_pending(player)
  open(player, 'library_select', storage.fixture.template)
  open(player, 'metadata_open')
  local form = assert(player.gui.screen.fabric_ui_metadata, 'Metadata form must open while robots lack stock')
  form.template_name.text = renamed
  click(player, find_action(form, 'metadata_save'))
  assert(not idle(), 'The GUI metadata edit must reach the real queue')
  assert(not player.gui.screen.fabric_loading, 'Robot-mode edit must leave normal UI available')
end

local function remember(event, destination)
  local entity = event.entity
  if not (storage.targets and entity and entity.valid and entity.surface.name == world_name and entity.name == lamp) then return end
  local target = key(entity.position)
  if not storage.targets[target] then return end
  local robot = event.robot
  assert(robot and robot.valid and robot.name == 'construction-robot', 'Expected actual native construction robot event')
  local entry = {position = entity.position, unit = entity.unit_number, robot = robot.unit_number}
  if destination == 'mined' then
    entry.returned = event.buffer.get_item_count(lamp)
    assert(entry.returned == 1, 'Robot did not receive the mined lamp')
  end
  assert(not storage[destination][target], 'Observed duplicate robot action at ' .. target)
  storage[destination][target] = entry
  trace(destination, entry)
end

script.on_event(defines.events.on_robot_built_entity, function(event) remember(event, 'built') end)
script.on_event(defines.events.on_robot_mined_entity, function(event) remember(event, 'mined') end)

local function inspect_site(world, state)
  local completed, ghosts, absent, ghost_objects = 0, 0, 0, {}
  for target, pos in pairs(storage.targets) do
    local matches = world.find_entities_filtered{type = 'entity-ghost', ghost_name = lamp, position = pos, radius = .05}
    assert(#matches <= 1, 'Duplicate native ghosts at ' .. target)
    local body = world.find_entity(lamp, pos)
    if body then
      assert(#matches == 0, 'Native ghost remains alongside the completed body at ' .. target)
      local event = storage.built[target]
      assert(event and event.unit == body.unit_number, 'Lamp appeared without a corresponding native robot build')
      completed = completed + 1
    elseif #matches == 1 then
      ghosts = ghosts + 1
      ghost_objects[target] = matches[1]
    else
      absent = absent + 1
    end
  end
  return {completed = completed, ghosts = ghosts, absent = absent, status = state}, ghost_objects
end

local function have_same_ghosts(world, expected, allow_charting)
  local observed, fresh_ghosts = inspect_site(world)
  assert(observed.completed == 0, 'A native body appeared before restock')
  if not allow_charting then
    assert(observed.ghosts == storage.input.pieces * 2 and observed.absent == 0,
      'Every unstocked piece must remain queued as one exact native ghost')
  end
  for target, ghost in pairs(expected) do
    assert(ghost.valid and fresh_ghosts[target] == ghost, 'Unchanged pending construction was replaced at ' .. target)
  end
  return observed, fresh_ghosts
end

local function assert_canceled(world)
  for target, original in pairs(storage.canceled) do
    assert(not original.ghost.valid, 'Superseded Fabric ghost survived at ' .. target)
    assert(not world.find_entity(lamp, original.position), 'Superseded ghost produced a body')
    assert(world.count_entities_filtered{type = 'entity-ghost', ghost_name = lamp,
      position = original.position, radius = .05} == 0, 'Superseded position contains another ghost')
  end
end

local function set_overlap_targets(draft, force)
  local old_pos = position(storage.fixture.draft, 1)
  local old = assert(draft.find_entity(lamp, old_pos))
  assert(old.destroy{raise_destroy = true})
  local added = position(storage.fixture.draft, storage.input.pieces + 1)
  create(draft, force, lamp, added.x, added.y)
  storage.canceled = {}
  storage.indices = {}
  for index = 2, storage.input.pieces + 1 do storage.indices[#storage.indices + 1] = index end
  for _, center in ipairs(storage.fixture.instances) do
    local old_target = key(position(center, 1))
    storage.canceled[old_target] = {position = storage.targets[old_target], ghost = storage.ghosts[old_target]}
    storage.ghosts[old_target] = nil
    storage.targets[old_target] = nil
    local new_target = position(center, storage.input.pieces + 1)
    storage.targets[key(new_target)] = new_target
  end
end

local function revise_partial(draft, world, force, remove, add)
  local retained = {}
  local _, ghosts = inspect_site(world)
  for _, index in ipairs(storage.indices) do retained[index] = true end
  for _, index in ipairs(remove) do
    retained[index] = nil
    local pos = position(storage.fixture.draft, index)
    local entity = assert(draft.find_entity(lamp, pos), 'Missing authored lamp before overlapping edit')
    assert(entity.destroy{raise_destroy = true})
    for _, center in ipairs(storage.fixture.instances) do
      local target = key(position(center, index))
      if ghosts[target] then storage.canceled[target] = {position = storage.targets[target], ghost = ghosts[target]} end
      storage.targets[target] = nil
    end
  end
  for _, index in ipairs(add) do
    retained[index] = true
    local pos = position(storage.fixture.draft, index)
    create(draft, force, lamp, pos.x, pos.y)
    for _, center in ipairs(storage.fixture.instances) do
      local target = position(center, index)
      local at = key(target)
      storage.targets[at] = target
      storage.canceled[at] = nil
    end
  end
  storage.indices = {}
  for index in pairs(retained) do storage.indices[#storage.indices + 1] = index end
  table.sort(storage.indices)
end

local function move_workers(count, restore, first_already_provisioned)
  for index, network in ipairs(storage.networks) do
    local robots = network.port.get_inventory(defines.inventory.roboport_robot)
    local n = index == 1 and first_already_provisioned and count - 1 or count
    local stack = {name = 'construction-robot', count = n}
    local changed = restore and robots.insert(stack) or robots.remove(stack)
    assert(changed == n, 'Could not change the disposable native robot supply')
  end
end

script.on_event(defines.events.on_tick, function()
  local player = game.get_player(1)
  if not player then return end
  local phase = storage.phase
  if phase == 'done' then return end
  if not phase then
    assert(script.test_arg == 'robot-builder' or script.test_arg and script.test_arg:match('^robot%-builder:%d+$')
      or server_restart and game.is_multiplayer(), 'Use the isolated robot acceptance runner')
    storage.input = input()
    storage.fixture = remote.call('fabric-ui-test', 'prepare_builder_fixture', player.index, storage.input.seed)
    remote.call('fabric-ui-test', 'set_robot_mode')
    storage.actors = {}
    local other = game.get_player(2)
    if other and other.force == player.force then
      remote.call('fabric-ui-test', 'inspect', other.index)
      storage.second_actor = other.index
    end
    local world = game.surfaces[world_name]
    if server_restart then
      -- The disk checkpoint tests robot persistence on known ground with no connected clients.
      local tiles = {}
      for _, center in ipairs(storage.fixture.instances) do
        for x = center.x - 10, center.x + 14 do
          for y = center.y - 10, center.y + 15 do
            tiles[#tiles + 1] = {name = 'grass-1', position = {x, y}}
          end
        end
      end
      world.set_tiles(tiles)
      for _, center in ipairs(storage.fixture.instances) do
        local x, y = math.floor(center.x / 32), math.floor(center.y / 32)
        for dx = -1, 0 do
          for dy = -1, 0 do
            world.set_chunk_generated_status({x + dx, y + dy}, defines.chunk_generated_status.entities)
          end
        end
      end
      player.force.chart_all(world)
    end
    storage.targets, storage.built, storage.mined, storage.networks = {}, {}, {}, {}
    for index, center in ipairs(storage.fixture.instances) do
      storage.networks[index] = setup_network(world, player.force, center)
      for piece = 1, storage.input.pieces do
        local pos = position(center, piece)
        storage.targets[key(pos)] = pos
      end
    end
    trace('input', storage.input)
    trace('fixture', storage.fixture)
    change_phase('power')
    return
  end

  assert(game.tick - storage.phase_tick <= 2000, 'Robot acceptance phase exceeded its tick bound: ' .. phase)
  local world = game.surfaces[world_name]
  local draft = game.surfaces[draft_name]
  if phase == 'power' then
    for _, network in ipairs(storage.networks) do if not network_ready(network) then return end end
    assert(storage.networks[1].port.logistic_network.network_id ~= storage.networks[2].port.logistic_network.network_id,
      'The two robot sites should have independent logistics stock')
    move_workers(storage.input.robots, false)
    for _, network in ipairs(storage.networks) do assert(inventory(network).get_item_count(lamp) == 0) end
    for piece = 1, storage.input.pieces do
      local pos = position(storage.fixture.draft, piece)
      create(draft, player.force, lamp, pos.x, pos.y)
    end
    trace('initial-stock', {first = 0, second = 0, available_robots = 0})
    submit(player, publish_request, storage.fixture.version)
    change_phase('zero-stock-publish')
  elseif phase == 'zero-stock-publish' then
    local job = status(player, publish_request)
    if job.status ~= 'settled' then return end
    assert(idle(), 'Unstocked native construction must release the foreground queue')
    local raw = inspect_site(world)
    local reports = progress()
    assert(raw.completed == 0 and reports.construction_pending == storage.input.pieces * 2,
      'The zero-stock edit must release the queue with every construction order recorded')
    if raw.absent > 0 then
      if not storage.awaited_initial_chart then
        local unavailable = {}
        for _, order in ipairs(reports.requests) do
          if order.state == 'awaiting_chart' then
            local at = order.position
            local chunk = {math.floor(at.x / 32), math.floor(at.y / 32)}
            unavailable[#unavailable + 1] = {position = at, surface = order.surface,
              charted = player.force.is_chunk_charted(world, chunk), generated = world.is_chunk_generated(chunk)}
          end
        end
        trace('orders-recorded-before-chart', {observed = raw, construction = reports.by_state, unavailable = unavailable})
        storage.awaited_initial_chart = true
      end
      return
    end
    local observed, ghosts = have_same_ghosts(world, {})
    storage.ghosts = ghosts
    check_assets()
    trace('zero-stock-apply-returned', {observed = observed, request = job, queue_idle = true, construction = reports})
    log('ROBOT_QUEUE_RELEASE_PASS')
    local duplicate = remote.call(api, 'submit', player.index, publish_request, {
      action = 'edit_commit', template_id = storage.fixture.template, expected_version = storage.fixture.version,
    })
    assert(duplicate.status == 'settled' and duplicate.started == job.started and duplicate.finished == job.finished and idle(),
      'Replay must return the original completed request without creating another edit')
    local first = position(storage.fixture.instances[1], 1)
    local target = key(first)
    storage.retry = {position = first, target = target, ghost = assert(storage.ghosts[target])}
    storage.retry.unit = storage.retry.ghost.unit_number
    storage.ghosts[target] = nil
    assert(storage.retry.ghost.destroy{raise_destroy = true})
    change_phase('external-ghost-cancel')
  elseif phase == 'external-ghost-cancel' then
    if game.tick - storage.phase_tick < 45 then return end
    local observation = have_same_ghosts(world, storage.ghosts, true)
    assert(idle() and observation.absent == 1 and not storage.retry.ghost.valid,
      'Canceling one ghost must leave its position empty until an explicit retry')
    local report = progress()
    assert(report.by_state.canceled_or_unproved == 1, 'Public status must identify the canceled native order')
    local retried = remote.call(api, 'retry_construction', player.index, 1)
    assert(retried.status == 'accepted' and retried.requeued == 1, 'Retry should requeue the canceled order only')
    trace('canceled-ghost-retry-accepted', {old = storage.retry.unit, result = retried})
    change_phase('external-ghost-retry')
  elseif phase == 'external-ghost-retry' then
    local observation, ghosts = have_same_ghosts(world, storage.ghosts, true)
    if observation.absent > 0 then return end
    local replacement = assert(ghosts[storage.retry.target])
    assert(replacement.unit_number ~= storage.retry.unit and idle(),
      'Retry must create a fresh native order without holding the foreground queue')
    storage.ghosts = ghosts
    trace('canceled-ghost-retried-with-fresh-unit', {old = storage.retry.unit, new = replacement.unit_number})
    log('ROBOT_EXPLICIT_RETRY_PASS')
    submit(player, repeated_request, storage.fixture.version + 1)
    change_phase('same-input')
  elseif phase == 'same-input' then
    local job = status(player, repeated_request)
    if job.status ~= 'settled' then return end
    assert(idle(), 'Repeated same input must release the edit queue')
    have_same_ghosts(world, storage.ghosts)
    trace('repeat-idempotent-same-input', {request = job, ghosts_retained = storage.input.pieces * 2})
    rename_while_pending(player)
    change_phase('pending-gui-edit')
  elseif phase == 'pending-gui-edit' then
    if not idle() then return end
    local catalog = remote.call(api, 'catalog')
    local updated
    for _, template in ipairs(catalog.templates) do
      if template.id == storage.fixture.template then updated = template; break end
    end
    assert(updated and updated.name == renamed and updated.version == storage.fixture.version + 1,
      'GUI edit did not settle while the first publication was physically pending')
    have_same_ghosts(world, storage.ghosts)
    trace('gui-edit-while-pending', {template = updated})
    set_overlap_targets(draft, player.force)
    submit(storage.second_actor and game.get_player(storage.second_actor) or player, overlap_request, storage.fixture.version + 1)
    change_phase('overlap')
  elseif phase == 'overlap' then
    local job = status(player, overlap_request)
    if job.status ~= 'settled' then return end
    assert(idle(), 'Overlapping edit must also release the queue while unstocked')
    local observed, current_ghosts = have_same_ghosts(world, storage.ghosts, true)
    if observed.absent > 0 then return end
    storage.ghosts = current_ghosts
    assert_canceled(world)
    check_assets()
    storage.checkpoint = {tick = game.tick, started = job.started, finished = job.finished}
    trace('overlap-checkpoint', {request = job, observed = observed, canceled = table_size(storage.canceled)})
    log('ROBOT_OVERLAP_PASS')
    change_phase('checkpoint')
    if server_restart then
      checkpoint_requested = true
      game.server_save('fabric-robot-mid-job')
    else
      game.reload_mods()
    end
  elseif phase == 'checkpoint' then
    if server_restart and checkpoint_requested then return end
    assert(reloaded and game.tick > storage.checkpoint.tick, 'Expected the pending native orders to survive restart')
    local job = status(player, overlap_request)
    assert(idle() and job.started == storage.checkpoint.started and job.finished == storage.checkpoint.finished
      and job.status == 'settled', 'A restart must keep the foreground edit closed while native orders are pending')
    local observed = have_same_ghosts(world, storage.ghosts)
    assert(progress().construction_pending == observed.ghosts, 'Restart lost the native construction ledger')
    assert_canceled(world)
    check_assets()
    trace('pending-restored', {request = job, observed = observed})
    move_workers(storage.input.robots, true)
    local partial = storage.input.partial_stock
    assert(inventory(storage.networks[1]).insert{name = lamp, count = partial} == partial)
    trace('partial-restock', {first = partial, second = 0})
    log('ROBOT_PENDING_RESTORE_PASS')
    change_phase('partial-stock')
  elseif phase == 'partial-stock' then
    local observed, ghosts = inspect_site(world)
    if observed.completed ~= storage.input.partial_stock then return end
    assert(observed.ghosts == storage.input.pieces * 2 - observed.completed and idle(),
      'Native construction from partial stock must leave the queue free')
    for _, network in ipairs(storage.networks) do if not network_ready(network) then return end end
    local center = storage.fixture.instances[1]
    local complete, pending
    for _, index in ipairs(storage.indices) do
      local target = key(position(center, index))
      if not complete and storage.built[target] then complete = index end
      if not pending and ghosts[target] then pending = index end
    end
    assert(complete and pending, 'The same instance must have both a native body and an outstanding ghost')
    local complete_at = position(center, complete)
    storage.partial_body = {position = complete_at, unit = storage.built[key(complete_at)].unit, index = complete}
    storage.temporary = storage.input.pieces + 2
    local new_piece = storage.input.pieces + 3
    move_workers(storage.input.robots, false)
    trace('same-instance-partial-before-edit', {built = storage.partial_body, pending = position(center, pending), added = new_piece})
    revise_partial(draft, world, player.force, {complete, pending}, {storage.temporary, new_piece})
    submit(storage.second_actor and game.get_player(storage.second_actor) or player, partial_request, storage.fixture.version + 2)
    change_phase('partial-overlap')
  elseif phase == 'partial-overlap' then
    local job = status(player, partial_request)
    if job.status ~= 'settled' then return end
    assert(idle(), 'A partial edit must release its queue before the native changes finish')
    local body = world.find_entity(lamp, storage.partial_body.position)
    assert(body and body.unit_number == storage.partial_body.unit and body.to_be_deconstructed(player.force),
      'A built piece should receive exact native deconstruction intent')
    assert_canceled(world)
    local observation = inspect_site(world)
    if observation.absent > 0 then return end
    assert(observation.completed + observation.ghosts == storage.input.pieces * 2,
      'Partial edit must add each newly authored ghost once')
    trace('same-instance-partial-edited', {request = job, observed = observation, marked = body.unit_number})
    local residents = storage.networks[1].port.get_inventory(defines.inventory.roboport_robot)
    assert(residents.insert{name = 'construction-robot', count = 1} == 1)
    change_phase('deconstruction-en-route')
  elseif phase == 'deconstruction-en-route' then
    local network = storage.networks[1].port.logistic_network
    if not network or network.all_construction_robots ~= 1 or network.available_construction_robots ~= 0 then return end
    local body = world.find_entity(lamp, storage.partial_body.position)
    assert(body and body.unit_number == storage.partial_body.unit and body.to_be_deconstructed(player.force),
      'The original body must remain while its deconstruction robot is en route')
    local robot = world.find_entities_filtered{type = 'construction-robot', force = player.force}[1]
    assert(robot and robot.unit_number, 'No actual flying construction robot')
    trace('native-deconstruction-en-route', {robot = robot.unit_number, target = body.unit_number})
    revise_partial(draft, world, player.force, {storage.temporary}, {storage.partial_body.index})
    submit(player, readd_request, storage.fixture.version + 3)
    change_phase('readd')
  elseif phase == 'readd' then
    local job = status(player, readd_request)
    if job.status ~= 'settled' then return end
    assert(idle(), 'Re-add must release the queue before native construction resumes')
    local body = world.find_entity(lamp, storage.partial_body.position)
    assert(body and body.unit_number == storage.partial_body.unit and not body.to_be_deconstructed(player.force),
      'Re-add must cancel Fabric deconstruction and preserve the exact prior body')
    assert_canceled(world)
    local observation = inspect_site(world)
    if observation.absent > 0 then return end
    assert(observation.completed == storage.input.partial_stock,
      'Latest edit did not reconcile to the expected physical pieces and ghosts')
    trace('same-instance-readd-reused-body', {request = job, observed = observation, unit = body.unit_number})
    log('ROBOT_PARTIAL_SUPERSESSION_PASS')
    move_workers(storage.input.robots, true, true)
    local first = storage.input.pieces - storage.input.partial_stock
    local second = storage.input.pieces
    assert(inventory(storage.networks[1]).insert{name = lamp, count = first} == first)
    assert(inventory(storage.networks[2]).insert{name = lamp, count = second} == second)
    trace('restock', {first = first, second = second})
    change_phase('build')
  elseif phase == 'build' then
    assert(idle(), 'The native build must not reacquire the foreground queue')
    local observed = inspect_site(world)
    if observed.completed ~= storage.input.pieces * 2 then return end
    assert(observed.ghosts == 0 and observed.absent == 0, 'Native construction left stale ghost receipts')
    for _, network in ipairs(storage.networks) do
      assert(inventory(network).get_item_count(lamp) == 0, 'Construction did not consume the provisioned stock')
      if not network_ready(network) then return end
    end
    check_assets()
    trace('construction-settled', observed)
    move_workers(storage.input.robots, false)
    for _, piece in ipairs(storage.indices) do
      local entity = assert(draft.find_entity(lamp, position(storage.fixture.draft, piece)), 'Draft lamp missing before removal')
      assert(entity.destroy{raise_destroy = true}, 'Test actor could not remove the authored lamp')
    end
    submit(player, remove_request, storage.fixture.version + 4)
    change_phase('deconstruction-order')
  elseif phase == 'deconstruction-order' then
    local job = status(player, remove_request)
    if job.status ~= 'settled' then return end
    assert(idle() and not next(storage.mined), 'Queued deconstruction must return before unavailable robots can mine')
    for target, pos in pairs(storage.targets) do
      local body = world.find_entity(lamp, pos)
      assert(body and body.unit_number == storage.built[target].unit and body.to_be_deconstructed(player.force),
        'Deconstruction intent did not preserve and mark the exact body')
    end
    assert(progress().deconstruction_pending == storage.input.pieces * 2, 'Physical removal must remain visible outside the edit job')
    trace('deconstruction-queued-idle', {request = job, marked = storage.input.pieces * 2})
    move_workers(storage.input.robots, true)
    change_phase('deconstruct')
  elseif phase == 'deconstruct' then
    assert(idle(), 'Native deconstruction reacquired the foreground queue')
    local observed = inspect_site(world)
    if observed.absent ~= storage.input.pieces * 2 then return end
    assert(observed.completed == 0 and observed.ghosts == 0, 'Deconstruction left authored bodies or ghosts')
    for target, built in pairs(storage.built) do
      local mined = storage.mined[target]
      assert(mined and mined.unit == built.unit, 'Deconstruction did not mine the exact robot-built unit')
    end
    for _, network in ipairs(storage.networks) do
      if inventory(network).get_item_count(lamp) ~= storage.input.pieces then return end
    end
    check_assets()
    trace('deconstruction-settled', {returned = storage.input.pieces * 2})
    log('ROBOT_DECONSTRUCTION_RETURN_PASS')
    storage.foreign_index = storage.input.pieces + 4
    local source = position(storage.fixture.draft, storage.foreign_index)
    create(draft, player.force, lamp, source.x, source.y)
    storage.targets = {}
    for _, center in ipairs(storage.fixture.instances) do
      local target = position(center, storage.foreign_index)
      storage.targets[key(target)] = target
    end
    storage.mark_target = position(storage.fixture.instances[1], storage.foreign_index)
    submit(player, foreign_build_request, storage.fixture.version + 5)
    change_phase('foreign-build')
  elseif phase == 'foreign-build' then
    if status(player, foreign_build_request).status ~= 'settled' then return end
    local body = world.find_entity(lamp, storage.mark_target)
    if not body then return end
    local event = assert(storage.built[key(storage.mark_target)], 'External mark fixture must use a robot-built body')
    assert(body.unit_number == event.unit)
    for _, network in ipairs(storage.networks) do if not network_ready(network) then return end end
    move_workers(storage.input.robots, false)
    storage.marked_body = body
    local at = position(storage.fixture.draft, storage.foreign_index)
    assert(draft.find_entity(lamp, at).destroy{raise_destroy = true})
    submit(player, foreign_remove_request, storage.fixture.version + 6)
    change_phase('foreign-mark')
  elseif phase == 'foreign-mark' then
    if status(player, foreign_remove_request).status ~= 'settled' then return end
    local body = storage.marked_body
    assert(body.valid and body.to_be_deconstructed(), 'Fabric must first own an exact deconstruction mark')
    body.cancel_deconstruction(player.force)
    assert(not body.to_be_deconstructed())
    assert(body.order_deconstruction(player.force) and body.to_be_deconstructed())
    storage.external_mark_tick = game.tick
    trace('external-cancel-and-remark-same-unit', {unit = body.unit_number})
    local source = position(storage.fixture.draft, storage.foreign_index)
    create(draft, player.force, lamp, source.x, source.y)
    submit(player, foreign_readd_request, storage.fixture.version + 7)
    change_phase('foreign-readd')
  elseif phase == 'foreign-readd' then
    local job = status(player, foreign_readd_request)
    if job.status ~= 'settled' then return end
    local body = storage.marked_body
    assert(game.tick > storage.external_mark_tick and idle() and body.valid and body.to_be_deconstructed(),
      'A later Fabric edit cancelled or removed a external deconstruction mark')
    local report = progress()
    local contested
    for _, order in ipairs(report.requests) do
      if order.unit == body.unit_number and order.kind == 'deconstruction' then contested = order; break end
    end
    assert(contested and contested.state == 'foreign_demolition_mark', 'Public status must identify the foreign mark')
    check_assets()
    trace('foreign-deconstruction-preserved', {unit = body.unit_number, state = contested.state, request = job})
    log('ROBOT_FOREIGN_MARK_PASS')
    change_phase('done')
    log('ROBOT_ACCEPTANCE_PASS')
    if server_restart then
      helpers.write_file('robot-restart-pass.txt', 'ROBOT_ACCEPTANCE_PASS', false)
    else
      script.finish_test(true)
    end
  end
end)
