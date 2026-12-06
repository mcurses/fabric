local M = {}

local rails = {
  ['straight-rail'] = true,
  ['half-diagonal-rail'] = true,
  ['curved-rail-a'] = true,
  ['curved-rail-b'] = true,
  ['elevated-straight-rail'] = true,
  ['elevated-half-diagonal-rail'] = true,
  ['elevated-curved-rail-a'] = true,
  ['elevated-curved-rail-b'] = true,
  ['rail-ramp'] = true,
  ['rail-support'] = true,
}

local elevated_track = {
  'elevated-straight-rail', 'elevated-half-diagonal-rail',
  'elevated-curved-rail-a', 'elevated-curved-rail-b', 'rail-ramp',
}

local removable = {
  ['display-panel'] = true,
  ['infinity-container'] = true,
  ['infinity-pipe'] = true,
  ['inserter'] = true,
  ['pipe'] = true,
  ['pipe-to-ground'] = true,
  ['pump'] = true,
  ['radar'] = true,
  ['rocket-silo'] = true,
}

function M.policy(entity)
  local known=entity.name=='roboport' or entity.name=='train-stop' or entity.name=='storage-tank'
  return (removable[entity.type] or rails[entity.name] or known),
    rails[entity.name]
end

function M.salvage(entity)
  return entity.name == 'infinity-chest' and not entity.get_inventory(defines.inventory.chest).is_empty()
end

function M.legacy_stop_busy(stop)
  local station = remote.call('cybersyn', 'get_station', stop.unit_number)
  if station and station.deliveries_total > 0 then return true end
  local refueler = remote.call('cybersyn', 'get_refueler', stop.unit_number)
  if refueler and refueler.trains_total > 0 then return true end
  local depot = remote.call('cybersyn', 'get_depot', stop.unit_number)
  if not depot then return false end
  if depot.available_train_id then return true end
  for _, train in pairs(remote.call('cybersyn', 'read_global', 'trains') or {}) do
    if train.depot_id == stop.unit_number then return true end
  end
  return false
end

function M.legacy_private(entity)
  if script.active_mods.cybersyn ~= '2.1.2' or not (remote.interfaces.cybersyn
    and remote.interfaces.cybersyn.read_global and remote.interfaces.cybersyn.get_station
    and remote.interfaces.cybersyn.get_refueler and remote.interfaces.cybersyn.get_depot) then
    return nil, 'the legacy Cybersyn controller cannot be verified'
  end
  local unit = entity.unit_number
  local output = remote.call('cybersyn', 'read_global', 'to_output', unit)
  if not (output and output.valid and output.unit_number and output.name == 'cybersyn-combinator-output'
    and output.surface == entity.surface and output.force == entity.force
    and output.position.x == entity.position.x and output.position.y == entity.position.y) then
    return nil, 'the legacy Cybersyn controller cannot be verified'
  end
  for _, connector in pairs(output.get_wire_connectors(false)) do
    for _, connection in ipairs(connector.connections) do
      if connection.origin ~= defines.wire_origin.script or connection.target.owner ~= entity then
        return nil, 'the legacy Cybersyn controller has a connection outside this change'
      end
    end
  end
  local stop = remote.call('cybersyn', 'read_global', 'to_stop', unit)
  if stop and stop.valid and (stop.get_stopped_train() or #stop.get_train_stop_trains() > 0 or M.legacy_stop_busy(stop)) then
    return nil, 'its Cybersyn station has ongoing train work'
  end
  return {[output.unit_number] = output}
end

local function cybersyn2_query(query)
  if script.active_mods.cybersyn2~='0.5.1' or not (remote.interfaces.cybersyn2 and remote.interfaces.cybersyn2.query) then
    return nil,false
  end
  local result=remote.call('cybersyn2','query',query)
  if not (result and result.type) then return nil,false end
  return result.data,true
end

-- A delivery to or from the station that is still under way. Cybersyn2 keeps a completed or failed delivery for
-- 15 minutes; counted as under way, every requester that had a delivery lately could not be removed (fuzz, seed 29:
-- 195 failed and 1 running delivery on one stop). Returns the count, or nil with no answer from Cybersyn2.
local function active_deliveries(node)
  local deliveries,checked=cybersyn2_query{type='deliveries',node_id=node}
  if not checked or not deliveries then return nil end
  local n=0
  for _,delivery in pairs(deliveries) do
    if delivery.state~='completed' and delivery.state~='failed' then n=n+1 end
  end
  return n
end

local function deliveries_reason(node)
  local n=active_deliveries(node)
  if not n then return 'its Cybersyn2 deliveries cannot be read' end
  if n>0 then
    return n==1 and 'a Cybersyn2 train delivery to or from its station is under way'
      or 'Cybersyn2 train deliveries to or from its station are under way ('..n..')'
  end
end

function M.cybersyn2_controller_reason(entity)
  if not (remote.interfaces.things and remote.interfaces.things.get_thing_id) then
    return 'its Cybersyn2 controller cannot be verified'
  end
  local err,thing=remote.call('things','get_thing_id',entity)
  if err or not thing then return 'its Cybersyn2 controller cannot be verified' end
  local result=cybersyn2_query{type='combinators',ids={thing}}
  local controller=result and result[1]
  if not (controller and controller.id==thing and controller.real_entity==entity) then
    return 'its Cybersyn2 station controller cannot be verified'
  end
  local mode=controller.mode
  if mode~='station' and mode~='dt' and mode~='wagon_split' then
    return 'its Cybersyn2 controller is not a supported station mode'
  end
  if not controller.node_id then
    if mode~='station' then return 'its Cybersyn2 controller is not bound to a verified stop' end
    return
  end
  local busy=deliveries_reason(controller.node_id)
  if busy then return busy end
  local nodes=cybersyn2_query{type='stops',ids={controller.node_id}}
  local node=nodes and nodes[1]
  if not (node and node.id==controller.node_id and node.entity and node.entity.valid
    and node.entity.type=='train-stop' and node.entity.force==entity.force and node.entity.surface==entity.surface) then
    return 'its Cybersyn2 station cannot be verified'
  end
  if node.entity.get_stopped_train() or #node.entity.get_train_stop_trains()>0 then
    return 'its Cybersyn2 station has ongoing train work'
  end
end

-- The fluid an object holds, in words ("it still holds 1200 water"), or nil when it holds none. Removed, by
-- robots or at once, the fluid is lost with it.
function M.fluid_held(entity)
  -- An infinity pipe conjures its fluid, like an infinity chest its items: nothing is lost with it.
  if entity.type == 'infinity-pipe' or entity.get_fluid_count() <= 0 then return nil end
  local parts = {}
  for name, amount in pairs(entity.get_fluid_contents()) do
    if amount > 0 then parts[#parts + 1] = string.format('%d', math.floor(amount + 0.5)) .. ' ' .. name end
  end
  table.sort(parts)
  return 'it still holds ' .. (parts[1] and table.concat(parts, ', ') or 'fluid')
end

function M.reason(entity)
  if not entity.can_be_destroyed() then return 'Factorio cannot safely destroy it' end
  local fluid = M.fluid_held(entity)
  if fluid then return fluid end
  if entity.type == 'inserter' and entity.held_stack.valid_for_read then return 'its hand contains items' end
  if entity.type == 'rocket-silo' and (entity.rocket or entity.crafting_progress > 0 or entity.rocket_parts > 0) then
    return 'its rocket is in progress'
  end
  if entity.name=='train-stop' then
    if script.active_mods.cybersyn=='2.1.2' and M.legacy_stop_busy(entity) then
      return 'its Cybersyn station has ongoing train work'
    end
    if script.active_mods.cybersyn2 then
      local node,checked=cybersyn2_query{type='stop',unit_number=entity.unit_number}
      if not checked then return 'its Cybersyn2 station cannot be read' end
      if node and node.entity~=entity then return 'its Cybersyn2 station belongs to another stop' end
      local busy=node and deliveries_reason(node.id)
      if busy then return busy end
    end
  end
end

local function expanded(bounds, distance)
  return {{bounds.left_top.x - distance, bounds.left_top.y - distance},
    {bounds.right_bottom.x + distance, bounds.right_bottom.y + distance}}
end

local function check_rail_dependencies(plan, target, world_key)
  if not rails[target.name] then return end
  local function check(dependent)
    if plan.targets[dependent.unit_number] ~= dependent then
      error('Fabric kept ' .. world_key(target) .. ' because it supports retained ' .. world_key(dependent))
    end
  end

  if target.name == 'rail-support' or target.name == 'rail-ramp' then
    local distance = assert(target.prototype.support_range, 'Unrecognized rail support distance.')
    for _, track in ipairs(target.surface.find_entities_filtered{
      area = expanded(target.bounding_box, distance), name = elevated_track}) do
      if track ~= target then check(track) end
    end
  end

  for _, dependent in ipairs(target.surface.find_entities_filtered{
    area = expanded(target.bounding_box, 2), type = {'rail-signal', 'rail-chain-signal', 'train-stop'}}) do
    if dependent.type == 'train-stop' then
      if dependent.connected_rail == target then check(dependent) end
    else
      for _, linked in ipairs(dependent.get_connected_rails()) do
        if linked == target then check(dependent) end
      end
    end
  end
end

function M.new(surface)
  return {surface = surface, entries = {}, targets = {}, wires = {}, cursor = 1}
end

function M.add(plan, entry)
  local unit = assert(entry.entity.unit_number, 'Exact retirement requires an engine unit number.')
  assert(not plan.targets[unit], 'A unit appears twice in the Instant retirement plan.')
  entry.unit = unit
  entry.action = entry.entity.name == 'infinity-chest' and 'recover' or 'destroy'
  plan.targets[unit] = entry.entity
  plan.entries[#plan.entries + 1] = entry
end

local function retirement_order(entry)
  if entry.entity.name == 'rail-support' or entry.entity.name == 'rail-ramp' then return 3 end
  if rails[entry.entity.name] then return 2 end
  if entry.entity.name == 'train-stop' then return 1 end
  return 0
end

function M.prepare(plan, force, world_key, blocker)
  for i = plan.cursor, #plan.entries do
    local entry = plan.entries[i]
    local entity = entry.entity
    -- Once removal has begun, the game itself may turn a neighbour around (an underground belt whose
    -- partner just went). Its unit number still proves it is the same object.
    assert(entity.valid and entity.unit_number == entry.unit and entity.surface == plan.surface
      and entity.force == force and (plan.started or world_key(entity) == entry.id),
      'Fabric lost the exact retirement target ' .. entry.id)
    local reason = blocker(entity, entry.allowed_wires, false, false, true)
    assert(not reason, 'Fabric kept ' .. entry.id .. ' because ' .. tostring(reason))
    check_rail_dependencies(plan, entity, world_key)
  end
end

function M.deliver(plan)
  local stock = plan.stock
  if not stock then return end
  local inventory = stock.inventory
  while stock.slot <= #inventory do
    local stack = inventory[stock.slot]
    if stack.valid_for_read then
      local count = stack.count
      local drops = stock.surface.spill_item_stack{
        position = stock.position, stack = stack, allow_belts = false, enable_looted = false,
        use_start_position_on_failure = true,
      }
      local delivered = 0
      for _, drop in ipairs(drops) do delivered = delivered + drop.stack.count end
      assert(delivered <= count, 'Factorio returned an unexpected count for recovered items.')
      if delivered == count then
        stack.clear()
      else
        stack.count = count - delivered
        error('Fabric kept the undelivered items in the retirement job. Press Retry to deliver them.')
      end
    end
    stock.slot = stock.slot + 1
  end
  inventory.destroy()
  plan.stock = nil
end

function M.execute(plan, force, world_key, blocker)
  if not plan.started then
    table.sort(plan.entries, function(a, b)
      local phase_a, phase_b = retirement_order(a), retirement_order(b)
      if phase_a ~= phase_b then return phase_a < phase_b end
      return a.unit < b.unit
    end)
  end
  M.deliver(plan)
  M.prepare(plan, force, world_key, blocker)
  for _, wire in ipairs(plan.wires) do
    if wire.a.valid and wire.b.valid and wire.a.is_connected_to(wire.b) then
      assert(wire.a.owner.surface == plan.surface and wire.b.owner.surface == plan.surface
        and wire.a.owner.force == force and wire.b.owner.force == force,
        'Fabric lost an exact retirement wire endpoint.')
      plan.started = true
      assert(wire.a.disconnect_from(wire.b), 'Fabric could not disconnect an authored wire.')
    end
  end
  plan.wires = {}
  while plan.cursor <= #plan.entries do
    local entry = plan.entries[plan.cursor]
    local entity = entry.entity
    -- Once removal has begun, the game itself may turn a neighbour around (an underground belt whose
    -- partner just went). Its unit number still proves it is the same object.
    assert(entity.valid and entity.unit_number == entry.unit and entity.surface == plan.surface
      and entity.force == force and (plan.started or world_key(entity) == entry.id),
      'Fabric lost the exact retirement target ' .. entry.id)
    local reason = blocker(entity, entry.allowed_wires, false, false, true)
    assert(not reason, 'Fabric kept ' .. entry.id .. ' because ' .. tostring(reason))
    check_rail_dependencies(plan, entity, world_key)
    plan.started = true
    if entry.action == 'recover' and M.salvage(entity) then
      -- The capacity covers every existing chest slot and the mined shell.
      -- Ownership of the script inventory is persisted before mining raises events.
      local chest = entity.get_inventory(defines.inventory.chest)
      local inventory = game.create_inventory(#chest + 1)
      plan.stock = {inventory = inventory, surface = entity.surface, position = entity.position, slot = 1}
      assert(entity.mine{inventory = inventory, force = false, raise_destroyed = true},
        'Factorio could not mine ' .. entry.id .. ' into its recovery inventory.')
    else
      assert(entity.destroy{raise_destroy = true}, 'Fabric could not retire ' .. entry.id)
    end
    plan.cursor = plan.cursor + 1
    M.deliver(plan)
  end
end

return M
