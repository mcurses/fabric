local adapter = 'fabric-ui-test'
local api = 'fabric-v1'
local stop_at = {x = 63, y = -19}

local function track(action, observed)
  helpers.write_file('demo-campaign-observations.jsonl', helpers.table_to_json{
    tick = game.tick, action = action, observed = observed,
  } .. '\n', true)
end

local function find(element, action, reference)
  local tags = element.tags
  if tags.action == action and (not reference or tags.id == reference) then return element end
  for _, child in ipairs(element.children) do
    local match = find(child, action, reference)
    if match then return match end
  end
end

local function click(player, element)
  remote.call(adapter, 'click', player.index, assert(element, 'Missing the real GUI removal control'))
end

local function references(data)
  local bay, grid
  for _, ref in ipairs(data.items) do
    if ref.id == storage.bay then bay = ref end
    if ref.id == storage.grid then grid = ref end
  end
  return bay, grid
end

script.on_event(defines.events.on_robot_mined_entity, function(event)
  if not storage.phase or not event.entity.valid or event.entity.surface.name ~= 'nauvis' then return end
  local unit = event.entity.unit_number
  assert(event.robot.valid and event.robot.name == 'construction-robot', 'Expected actual construction robot')
  storage.native_mines = storage.native_mines + 1
  if unit ~= storage.stop_unit then return end
  local count = event.buffer.get_item_count('train-stop')
  assert(count == 1, 'Native worker failed to retrieve the train stop item')
  storage.stop_mined = true
  track('exact-train-stop-native-mined', {unit = unit, robot = event.robot.unit_number, returned = count})
end)

script.on_event(defines.events.on_tick, function()
  local player = game.get_player(1)
  if not player or game.tick % 5 ~= 0 or storage.phase == 'done' then return end
  local view = remote.call(adapter, 'inspect', player.index)
  local world = assert(game.surfaces[view.world_surface])
  assert(world.name == 'nauvis' and view.build_mode == 'robots')
  if not storage.phase then
    assert(script.test_arg == 'demo-report-remove' and not view.job)
    local host, origin
    for _, t in ipairs(view.catalog) do
      if t.name == 'Bay spine' then host = t.id end
      if t.name == 'The Grid' and t.is_origin then origin = t.id end
    end
    assert(host and origin, 'Exact report is missing its authored templates')
    local cell
    for _, c in ipairs(view.cells) do
      if c.center.x == 0 and c.center.y == 0 then cell = c; break end
    end
    assert(cell, 'Could not find the actual report instance')
    storage.cell = cell.id
    for _, r in ipairs(cell.items) do
      if r.template_id == host and not r.neighbor then
        local slots = r.slot_assignments or {}
        assert(slots[1] == 6 and not slots[2] and slots[3] == 6, 'Expected the exact reported prior Slot 1 and 3 assignments')
        storage.bay = r.id
      end
      if r.template_id == origin and r.origin then storage.grid = r.id end
    end
    assert(storage.bay and storage.grid)
    storage.stop = assert(world.find_entity('train-stop', stop_at), 'Expected the specific live stop from the GUI failure')
    storage.stop_unit = storage.stop.unit_number
    assert(storage.stop.direction == 8 and not storage.stop.to_be_deconstructed())
    for _, port in ipairs(world.find_entities_filtered{name = 'roboport', force = player.force}) do
      if port.position.x < 0 then storage.protected = port; break end
    end
    assert(storage.protected, 'Expected a separate original Grid roboport')
    storage.pending = world.find_entities_filtered{type = 'entity-ghost', force = player.force}
    assert(#storage.pending > 0, 'This must be the actual partially built report save')
    storage.native_mines = 0
    storage.started = game.tick
    assert(player.teleport(cell.center, world), 'Could not focus the report instance')
    local open = player.gui.top.add{type = 'button', tags = {action = 'edit_current'}}
    click(player, open)
    if open.valid then open.destroy() end
    local editor = assert(player.gui.screen.fabric_ui_playground, 'Actual instance editor did not open')
    click(player, find(player.gui.screen, 'remove', storage.bay))
    local dialog = assert(player.gui.screen.fabric_remove_confirm, 'Actual remove confirmation did not open')
    assert(editor.valid)
    storage.phase = 'confirmed'
    click(player, find(dialog, 'remove_confirm', storage.bay))
    track('exact-report-bay-remove-confirmed', {ref = storage.bay, grid = storage.grid,
      stop = storage.stop_unit, pending_ghosts = #storage.pending})
    return
  end

  assert(game.tick - storage.started < 6600, 'Native report removal did not settle')
  assert(not (view.job and view.job.error), view.job and view.job.error)
  if view.job then return end
  local bay, grid = references(view.cells[storage.cell])
  if bay then
    track('report-bay-removal-rejected', {ref = bay.id, dialog_open = player.gui.screen.fabric_remove_confirm ~= nil,
      stop_present = storage.stop.valid, stop_marked = storage.stop.valid and storage.stop.to_be_deconstructed()})
  end
  assert(not bay and grid and grid.origin, 'Confirmation did not remove only the saved Bay spine reference')
  assert(storage.protected.valid and not storage.protected.to_be_deconstructed(), 'Separate original Grid roboport changed')
  assert(not player.gui.screen.fabric_remove_confirm and not player.gui.screen.fabric_loading,
    'Successful removal did not close its modal and release the editor')
  local work = remote.call(api, 'construction_status', 1)
  assert(not work.error, work.error)
  if storage.phase == 'confirmed' then
    assert(work.deconstruction_pending > 0, 'GUI must release while native demolition continues')
    assert(storage.stop_mined or (storage.stop.valid and storage.stop.to_be_deconstructed()),
      'The exact held train stop was not marked for native work')
    local cancelled = 0
    for _, ghost in ipairs(storage.pending) do if not ghost.valid then cancelled = cancelled + 1 end end
    assert(cancelled > 0, 'No obsolete pending Bay construction was superseded')
    local footer = assert(player.gui.screen.fabric_ui_playground_footer, 'Missing actual instance footer')
    click(player, footer.add_template)
    assert(player.gui.screen.fabric_ui_add_template, 'The next Add a Template click did not open its panel')
    track('confirmation-closed-and-next-add-opened', {grid = grid.id, demolition = work.deconstruction_pending,
      construction = work.construction_pending, superseded = cancelled})
    storage.phase = 'settle'
  end
  if not storage.stop_mined or work.deconstruction_pending > 0 then
    if game.tick % 300 == 0 then
      track('bay-native-demolition-progress', {mined = storage.native_mines, states = work.by_state,
        demolition = work.deconstruction_pending, construction = work.construction_pending})
    end
    return
  end
  assert(not storage.stop.valid, 'The mined exact train stop still exists')
  track('bay-native-demolition-settled', {grid = grid.id, mined = storage.native_mines, restored_work = work.construction_pending})
  storage.phase = 'done'
  log('DEMO_CAMPAIGN_PASS')
  script.finish_test(true)
end)
