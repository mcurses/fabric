local api = 'fabric-ui-test'
local legacy = script.test_arg == 'demo-slot-reproduce'
local server = script.test_arg == nil
local cycle = script.test_arg == 'demo-slot-cycle'
local overlap = script.test_arg == 'demo-slots-overlap'
local fresh = script.test_arg == 'demo-slot-fresh' or cycle or overlap
local filename = 'demo-slot-observations.jsonl'

local function demo_world()
  return (assert(game.surfaces[storage.world_name], 'Could not resolve the Fabric gameplay surface'))
end

local function trace(event, data)
  helpers.write_file(filename, helpers.table_to_json{tick = game.tick, event = event, data = data} .. '\n', true)
end

local function find(element, action, reference, slot, value)
  local tags = element.tags
  if tags.action == action and (not reference or tags.id == reference)
    and (not slot or tags.slot == slot) and (not value or tags.value == value) then
    return element
  end
  for _, child in ipairs(element.children) do
    local match = find(child, action, reference, slot, value)
    if match then return match end
  end
end

local function select_target(view)
  local target, spine, requester
  for _, row in ipairs(view.catalog) do
    if row.name == 'Bay spine' then spine = row.id end
    if row.name == 'Bayspine Requester' then requester = row.id end
  end
  assert(spine and requester, 'Demo fixture is missing its Bay spine and Bayspine Requester')
  local names = {}
  for _, cell in ipairs(view.cells) do
    names[#names + 1] = cell.name
    if cell.name == 'Red Science' or fresh then
      for _, ref in ipairs(cell.items) do
        if ref.template_id == spine and not ref.neighbor then
          assert(not target, 'Demo fixture contains multiple Bay spine references in Red Science')
          target = {cell = cell.id, center = cell.center, reference = ref.id, requester = requester,
            initial_assignment = ref.slot_assignments and ref.slot_assignments[1], name = cell.name}
        end
      end
    end
  end
  assert(target, 'Could not locate a qualifying Bay spine in demo cells: ' .. table.concat(names, ', '))
  return target
end

local function click(player, element)
  assert(element, 'Expected a real demo GUI element')
  remote.call(api, 'click', player.index, element)
end

local function act_on_slot(player, requested, slot)
  slot = slot or 1
  local address = storage.target
  local world = demo_world()
  assert(player.teleport(address.center, world), 'Could not enter ' .. address.name)
  local open = player.gui.top.add{type = 'button', name = 'demo_slot_qa', tags = {action = 'edit_current'}}
  click(player, open)
  if open.valid then open.destroy() end
  if requested == 0 then
    click(player, find(player.gui.screen, 'slot_assign', address.reference, slot, 0))
  else
    click(player, find(player.gui.screen, 'slot_open', address.reference, slot))
    local picker = assert(player.gui.screen.fabric_template_picker, 'Slot picker did not open')
    click(player, find(picker, 'slot_assign', address.reference, slot, requested))
  end
  click(player, find(player.gui.screen, 'slot_apply', address.reference))
end

local function marked(world)
  return {
    bodies = world.count_entities_filtered{force = 'player', invert = false, type = 'entity-ghost'},
    requester = world.count_entities_filtered{force = 'player', type = 'entity-ghost', ghost_name = 'requester-chest'},
  }
end

local function native_key(name, position)
  return name .. '@' .. position.x .. ',' .. position.y
end

local function supply_remaining(player, world, progress)
  local chest = assert(world.find_entity('storage-chest', {11.5, 3.5}), 'Missing designated native logistics stock')
  local inventory = chest.get_inventory(defines.inventory.chest)
  local needed = {}
  local function collect(orders)
    for _, order in ipairs(orders) do
      if order.kind == 'construction' and order.state ~= 'built' then
        local place = assert(prototypes.entity[order.prototype].items_to_place_this[1], 'Missing item for ' .. order.prototype)
        local stock = needed[place.name] or {name = place.name, count = 0, quality = order.quality}
        assert(stock.quality == order.quality, 'Unexpected mixed-quality stock in the demonstration')
        stock.count = stock.count + place.count
        needed[place.name] = stock
      end
    end
  end
  collect(progress.requests)
  for offset = 100, progress.request_total - 1, 100 do
    collect(remote.call('fabric-v1', 'construction_status', 100, storage.target.cell, offset).requests)
  end
  local added = 0
  for _, stock in pairs(needed) do
    local have = inventory.get_item_count{name = stock.name, quality = stock.quality}
    if stock.count > have then
      stock.count = stock.count - have
      assert(inventory.insert(stock) == stock.count, 'Could not provision ' .. stock.name)
      added = added + stock.count
    end
  end
  trace('supplied-remaining-slot-material', {items = added, supporting_chest = chest.unit_number, actor = player.index})
end

local function run_overlap(player, world, view, ref)
  if view.job or (storage.second_released and game.tick % 15 ~= 0) then return end
  assert(ref and ref.slot_assignments[1] == storage.target.requester, 'Slot 1 declaration was lost')
  assert(ref.slot_assignments[2] == storage.target.requester,
    'Slot 2 did not commit while Slot 1 remained active')
  local status = remote.call('fabric-v1', 'construction_status', 100, storage.target.cell, 0)
  assert(not status.error, status.error)
  if not storage.second_released then
    assert(not player.gui.screen.fabric_loading and status.construction_pending > 0,
      'Slot 2 must release the real GUI while native work remains')
    assert(storage.overlap_port.valid and storage.overlap_port.to_be_deconstructed(),
      'Slot 2 did not mark the exact Grid roboport')
    assert(not world.find_entity('turbo-transport-belt', {54.5, .5}),
      'Replacement appeared before the native roboport left its footprint')
    trace('slot2-apply-returned-while-native-orders-remain', {
      pending = status.construction_pending, demolition = status.deconstruction_pending, port = storage.overlap_port.unit_number,
    })
    for key, first in pairs(storage.first_orders) do
      assert(first.ghost.valid or storage.built_locations[key],
        'The overlapping edit discarded a still-desired Slot 1 ghost: ' .. key)
    end
    supply_remaining(player, world, status)
    storage.second_released = true
  end
  if not storage.native_port_mined then return end
  if status.construction_pending > 0 or status.deconstruction_pending > 0 then return end
  assert(not storage.overlap_port.valid, 'Original port survived its native demolition')
  for key, first in pairs(storage.first_orders) do
    local unit = assert(storage.built_locations[key], 'Slot 1 lacks a native build callback at ' .. key)
    local observation = assert(storage.native_bodies[unit])
    local body = observation.entity
    if first.ghost.valid or not body.valid then
      local nearby = {}
      for _, entity in ipairs(world.find_entities_filtered{position = first.position, radius = .1}) do
        nearby[#nearby + 1] = {name = entity.name, position = entity.position, unit = entity.unit_number}
      end
      trace('first-slot-body-mismatch', {key = key, callback_unit = unit, callback_body_valid = body.valid,
        ghost_valid = first.ghost.valid, nearby = nearby})
      error('Slot 1 physical entity did not survive the overlapping edit: ' .. key)
    end
    assert(body.unit_number == unit and body.name == first.name and body.position.x == first.position.x
      and body.position.y == first.position.y, 'Slot 1 body was moved or replaced: ' .. key)
  end
  for _, at in ipairs{{53.5,.5},{54.5,.5},{54.5,1.5}} do
    local body = assert(world.find_entity('turbo-transport-belt', at), 'Expected a belt in the retired port footprint')
    assert(storage.built_locations[native_key(body.name, body.position)] == body.unit_number,
      'Replacement must have been completed by a real native robot')
  end
  assert(storage.protected_port.valid and not storage.protected_port.to_be_deconstructed(),
    'Slot 2 mistakenly changed a separate Grid roboport')
  trace('overlapping-native-slots-settled', {built = table_size(storage.native_bodies), mined_port = storage.native_port_mined,
    assignment = ref.slot_assignments, protected_port = storage.protected_port.unit_number})
  storage.phase = 'done'
  log('DEMO_SLOT_RECOVERY_PASS')
  script.finish_test(true)
end

script.on_event(defines.events.on_robot_built_entity, function(event)
  if not (fresh and (storage.phase == 'applied' or storage.phase == 'overlap-slot2') and event.entity.valid
      and event.entity.surface == demo_world()) then return end
  local body = event.entity
  assert(event.robot.valid and event.robot.name == 'construction-robot', 'Expected an exact native robot build')
  storage.native_bodies = storage.native_bodies or {}
  assert(not storage.native_bodies[body.unit_number], 'Duplicate native construction receipt')
  storage.native_bodies[body.unit_number] = {unit = body.unit_number, name = body.name, position = body.position, entity = body}
  if overlap then
    storage.built_locations[native_key(body.name, body.position)] = body.unit_number
  end
end)

script.on_event(defines.events.on_robot_mined_entity, function(event)
  if not event.entity.valid or not storage.world_name or event.entity.surface ~= demo_world() then return end
  local unit = event.entity.unit_number
  if storage.phase == 'overlap-slot2' and unit == storage.overlap_port_unit then
    assert(event.robot.valid and event.robot.name == 'construction-robot', 'The exact roboport must be mined by a native worker')
    assert(event.buffer.get_item_count('roboport') == 1, 'Native robot did not receive the exact roboport item')
    storage.native_port_mined = unit
    trace('native-grid-roboport-mined', {unit = unit, robot = event.robot.unit_number, returned = 1})
    return
  end
  if storage.phase ~= 'remove-requester' or not storage.native_bodies[unit] then return end
  assert(event.robot.valid and event.robot.name == 'construction-robot', 'Expected an exact native robot removal')
  storage.native_mined = storage.native_mined or {}
  assert(not storage.native_mined[unit], 'Duplicate native removal receipt')
  storage.native_mined[unit] = true
end)

script.on_event(defines.events.on_tick, function()
  local player = game.get_player(1)
  if not player or game.tick % 5 ~= 0 or storage.phase == 'done' then return end
  if storage.phase == 'legacy-stopped' then
    if server then return end
    storage.phase = nil
  end
  local view = remote.call(api, 'inspect', player.index)
  storage.world_name = assert(view.world_surface or ((legacy or server) and 'Fabric World'),
    'Current Fabric versions must expose the configured world')
  local world = demo_world()
  local job = view.job
  if not storage.phase then
    storage.target = select_target(view)
    storage.started = game.tick
    local target_cell = view.cells[storage.target.cell]
    trace('loaded', {job = job, cell = target_cell.name, ownership = target_cell.ownership,
      target = storage.target, build_mode = view.build_mode})
    storage.ghosts_before = marked(world)
    if fresh then
      assert(not storage.target.initial_assignment, 'Fresh fixture must start before the Slot 1 assignment')
      assert(not job, 'Fresh fixture must be saved before the slot job starts')
      assert(view.build_mode == 'robots', 'The starter must already use native robot mode')
    end
    if job then
      assert(job.error and job.error:find('no ownership evidence', 1, true), job.error or 'Unrelated saved Fabric job')
      assert(not legacy and not server, 'Original fixture already contains the stopped job')
      remote.call(api, 'retry_demo_slot', player.index)
      trace('retry-existing', job)
      storage.phase = storage.target.initial_assignment == storage.target.requester and 'applied' or 'clearing'
      return
    end
    if not legacy and not server and not fresh then remote.call(api, 'set_robot_mode') end
    if overlap then
      storage.overlap_port = assert(world.find_entity('roboport', {54, 1}), 'Missing original Grid roboport at (54, 1)')
      for _, port in ipairs(world.find_entities_filtered{name = 'roboport', force = player.force}) do
        if port.position.x < 0 then storage.protected_port = port; break end
      end
      assert(storage.protected_port, 'Missing another Grid roboport to protect')
      storage.first_orders, storage.built_locations = {}, {}
    end
    local selection = storage.target.initial_assignment == storage.target.requester and 0 or storage.target.requester
    act_on_slot(player, selection)
    trace('applied-slot', {target = storage.target, selection = selection})
    storage.phase = selection == 0 and 'clearing' or 'applied'
    return
  end
  if job and job.error then
    trace('stopped', job)
    if legacy or server then
      assert(job.error:find('no ownership evidence for instance 1', 1, true), job.error)
      storage.phase = 'legacy-stopped'
      log('DEMO_SLOT_LEGACY_REPRO_PASS')
      if server then game.server_save('fabric-demo-slot-stopped') else script.finish_test(true) end
      return
    end
    error(job.error)
  end
  if legacy or server then return end
  local target = storage.target
  if job then
    local stage = job.index .. '/' .. job.total .. '/' .. tostring(job.phase)
    if storage.last_stage ~= stage then
      storage.last_stage = stage
      trace('planning-progress', job)
    end
  end
  local ref
  for _, item in ipairs(view.cells[target.cell].items) do
    if item.id == target.reference then ref = item; break end
  end
  if storage.phase == 'overlap-slot2' then
    run_overlap(player, world, view, ref)
    return
  end
  if storage.phase == 'clearing' then
    if job then return end
    assert(ref and not (ref.slot_assignments and ref.slot_assignments[1]), 'Clear did not remove the saved slot assignment')
    storage.ghosts_before = marked(world)
    act_on_slot(player, target.requester)
    trace('applied-requester', target)
    storage.phase = 'applied'
    return
  end
  if storage.phase == 'remove-requester' then
    if job then return end
    assert(ref and not (ref.slot_assignments and ref.slot_assignments[1]), 'Clear did not remove the saved slot assignment')
    local remaining = 0
    for _, native in pairs(storage.native_bodies) do
      local body = native.entity
      if body and body.valid then
        remaining = remaining + 1
        assert(body.to_be_deconstructed(), 'Clearing the slot did not mark one of its exact pieces')
      end
    end
    if not storage.recorded_clear_release then
      assert(remaining > 0 and not player.gui.screen.fabric_loading,
        'Clear must release the queue while its native deconstruction is still pending')
      storage.recorded_clear_release = true
      trace('requester-clear-returned-with-native-orders', {pending = remaining})
    end
    if remaining > 0 then return end
    local mined = table_size(storage.native_mined or {})
    assert(mined == 161, 'Expected 161 native removals for the exact slot-created units, got ' .. mined)
    trace('requester-native-deconstruction-settled', {bodies = mined})
    storage.phase = 'done'
    log('DEMO_SLOT_RECOVERY_PASS')
    script.finish_test(true)
    return
  end
  assert(ref and ref.slot_assignments and ref.slot_assignments[1] == target.requester, 'Slot assignment was not retained')
  local now = marked(world)
  if not storage.recorded_ghosts and now.bodies > storage.ghosts_before.bodies then
    trace('requester-ghosts', {job = job, before = storage.ghosts_before, after = now})
    storage.recorded_ghosts = true
  end
  if not storage.recorded_ghosts then return end
  if fresh then
    if job then return end
    if not storage.recorded_release then
      assert(now.bodies > 0 and not player.gui.screen.fabric_loading,
        'Real GUI Apply must release its queue and loading panel before native construction finishes')
      local sidebar = player.gui.screen.fabric_ui_controls
      local instant = sidebar and sidebar.fabric_instant_build
      assert(not instant or not instant.state, 'The saved Instant build checkbox must agree with robot mode')
      trace('requester-apply-returned-with-native-orders', {pending_ghosts = now.bodies, queued = false,
        build_mode = view.build_mode, instant_checkbox_present = instant ~= nil, instant_checkbox_checked = instant and instant.state or false})
      storage.recorded_release = true
      if overlap then
        for _, ghost in ipairs(world.find_entities_filtered{type = 'entity-ghost', force = player.force}) do
          local key = native_key(ghost.ghost_name, ghost.position)
          storage.first_orders[key] = {ghost = ghost, name = ghost.ghost_name, position = ghost.position}
        end
        assert(table_size(storage.first_orders) == 161, 'Expected the first slot to queue its 161 exact ghosts')
      end
    end
    if overlap then
      local built = table_size(storage.native_bodies or {})
      if built == 0 then return end
      assert(built < 161 and now.bodies > 0 and storage.overlap_port.valid,
        'Slot 2 must start while Slot 1 has a mixture of live bodies and ghosts')
      trace('slot1-partial-before-slot2-apply', {built = built, ghosts = now.bodies, port = storage.overlap_port.unit_number})
      storage.overlap_port_unit = storage.overlap_port.unit_number
      act_on_slot(player, target.requester, 2)
      storage.phase = 'overlap-slot2'
      return
    end
    if table_size(storage.native_bodies or {}) < 161 then return end
    local count, prototypes_built = 0, {}
    for unit, native in pairs(storage.native_bodies or {}) do
      local entity = world.find_entity(native.name, native.position)
      if not entity or entity.unit_number ~= unit then
        for _, actual in ipairs(world.find_entities_filtered{name = native.name, position = native.position, radius = .1}) do
          if actual.unit_number == unit then entity = actual; break end
        end
      end
      assert(entity and entity.unit_number == unit, 'Construction settlement lost native body ' .. unit)
      native.entity = entity
      count = count + 1
      prototypes_built[native.name] = (prototypes_built[native.name] or 0) + 1
    end
    assert(count == 161, 'Expected 161 native requester-slot builds, got ' .. count)
    trace('requester-native-settled', {bodies = count, prototypes = prototypes_built, target = target})
    if cycle then
      act_on_slot(player, 0)
      storage.phase = 'remove-requester'
      trace('cleared-requester-through-gui', target)
      return
    end
  end
  storage.phase = 'done'
  log('DEMO_SLOT_RECOVERY_PASS')
  script.finish_test(true)
end)
