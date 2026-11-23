local adapter = 'fabric-ui-test'
local api = 'fabric-v1'
local mixed = script.test_arg == 'demo-mixed-provider'
local sample = {x = 54.5, y = 28.5}
local rail_position = {x = 61, y = -7}

local function record(event, observed)
  helpers.write_file('demo-campaign-observations.jsonl', helpers.table_to_json{
    tick = game.tick, action = event, observed = observed,
  } .. '\n', true)
end

local function inspect(player)
  return remote.call(adapter, 'inspect', player.index)
end

local function find(element, action, slot, value)
  local tags = element.tags
  if tags.action == action and (not slot or tags.slot == slot) and (value == nil or tags.value == value)
    and (not tags.id or tags.id == storage.reference) then return element end
  for _, child in ipairs(element.children) do
    local matching = find(child, action, slot, value)
    if matching then return matching end
  end
end

local function click(player, element)
  remote.call(adapter, 'click', player.index, assert(element, 'Missing the real saved GUI action'))
end

local function focus(player, center, world)
  assert(player.teleport(center, world), 'Could not focus the real saved Grid')
  local open = player.gui.top.add{type = 'button', tags = {action = 'edit_current'}}
  click(player, open)
  if open.valid then open.destroy() end
end

local function choice(player, slot, template)
  click(player, find(player.gui.screen, 'slot_open', slot))
  local picker = assert(player.gui.screen.fabric_template_picker, 'Actual slot picker failed to open')
  return assert(find(picker, 'slot_assign', slot, template), 'Requested real template option is missing')
end

local function baseline(player, world)
  local native = remote.call(api, 'construction_status', 1)
  return {construction = native.construction_pending, demolition = native.deconstruction_pending,
    player_ghosts = world.count_entities_filtered{type = 'entity-ghost', force = player.force}}
end

local function assert_no_orders(player, world)
  local now = baseline(player, world)
  assert(now.construction == storage.before.construction and now.demolition == storage.before.demolition
    and now.player_ghosts == storage.before.player_ghosts and not remote.call(adapter, 'busy'),
    'Picker preview changed actual native work: ' .. helpers.table_to_json(now))
  for _, ghost in ipairs(world.find_entities_filtered{type = 'entity-ghost', force = player.force}) do
    assert(storage.original_ghosts[ghost.unit_number], 'Picker preview replaced an existing native ghost')
  end
end

local function row_at(rows, prototype, position)
  for _, row in ipairs(rows or {}) do
    if row.slot == 3 and row.reference == storage.reference and row.prototype == prototype
      and ((position and row.position.x == position.x and row.position.y == position.y)
        or (not position and row.position.x >= 51 and row.position.x <= 70 and row.position.y >= 20 and row.position.y <= 43)) then
      return row
    end
  end
end

local function same(first, second)
  for k, value in pairs(first or {}) do if (second or {})[k] ~= value then return false end end
  for k, value in pairs(second or {}) do if (first or {})[k] ~= value then return false end end
  return true
end

local function reference(view)
  for _, item in ipairs(view.cells[storage.cell].items) do
    if item.id == storage.reference then return item end
  end
  error('The saved Bay spine reference disappeared')
end

local function finish()
  storage.phase = 'done'
  log('DEMO_CAMPAIGN_PASS')
  script.finish_test(true)
end

script.on_event(defines.events.on_robot_mined_entity, function(event)
  local entity = event.entity
  if storage.phase ~= 'provider-applied' or not entity.valid or entity.unit_number ~= storage.rail_unit then return end
  assert(event.robot.valid and event.robot.name == 'construction-robot', 'The old exact rail was not removed by a native robot')
  local returned = event.buffer.get_item_count('rail')
  assert(returned == 1, 'The exact existing rail did not return one rail item')
  storage.rail_mined = entity.unit_number
  record('mixed-provider-native-rail-removal', {unit = entity.unit_number, robot = event.robot.unit_number, returned = returned})
end)

script.on_event(defines.events.on_tick, function()
  local player = game.get_player(1)
  if not player or game.tick % 5 ~= 0 or storage.phase == 'done' then return end
  local view = inspect(player)
  local world = assert(game.surfaces[view.world_surface])
  assert(world.name == 'nauvis', 'This regression requires the exact Nauvis gameplay save')
  if not storage.phase then
    assert(mixed or script.test_arg == 'demo-slot-preview')
    assert(not view.job and view.build_mode == 'robots', 'Expected an idle robot-mode save')
    local spine
    for _, template in ipairs(view.catalog) do
      if template.name == 'Bay spine' then spine = template.id end
      if template.name == 'Bayspine Requester' then storage.requester = template.id end
      if template.name == 'Bayspine Provider' then storage.provider = template.id end
    end
    assert(spine and storage.requester and storage.provider, 'Saved slot templates are missing')
    local center
    for _, cell in ipairs(view.cells) do
      for _, ref in ipairs(cell.items) do
        if ref.template_id == spine and not ref.neighbor and cell.center.x == 0 and cell.center.y == 0 then
          storage.cell, storage.reference, center = cell.id, ref.id, cell.center
          storage.original = ref.slot_assignments or {}
        end
      end
    end
    assert(center, 'Expected the actual central Bay spine')
    storage.started = game.tick
    storage.before = baseline(player, world)
    storage.original_ghosts = {}
    for _, ghost in ipairs(world.find_entities_filtered{type = 'entity-ghost', force = player.force}) do
      storage.original_ghosts[ghost.unit_number] = true
    end
    record('loaded-saved-slot-reference', {reference = storage.reference, assignments = storage.original, native = storage.before})
    focus(player, center, world)
    if not mixed then
      click(player, choice(player, 1, storage.requester))
      click(player, choice(player, 2, storage.requester))
      local staged = inspect(player).slot_preview or {}
      -- An actual report save may already have a pending Slot 3 selection.
      if row_at(staged, 'turbo-transport-belt', sample) then
        click(player, find(player.gui.screen, 'slot_assign', 3, 0))
        staged = inspect(player).slot_preview or {}
      end
      storage.baseline_preview = table_size(staged)
      local character = player.character
      if character and character.valid then
        storage.character, storage.character_position = character, character.position
      end
      storage.option = choice(player, 3, storage.requester)
      assert(storage.option.tags.preview_slot == storage.requester, 'The actual option does not raise a slot preview')
      remote.call(adapter, 'hover', player.index, storage.option)
      storage.hover_tick = game.tick
      storage.phase = storage.original[3] == storage.requester and 'same-option' or 'hover'
      if storage.phase == 'hover' then storage.sample = sample end
      record('draft-first-two-and-hover-third', {option = storage.option.caption, previews = storage.baseline_preview})
    else
      storage.rail = assert(world.find_entity('straight-rail', rail_position), 'Missing actual Grid rail at (61,-7)')
      storage.rail_unit = storage.rail.unit_number
      click(player, choice(player, 1, storage.requester))
      click(player, choice(player, 2, storage.provider))
      click(player, choice(player, 3, storage.requester))
      assert_no_orders(player, world)
      click(player, find(player.gui.screen, 'slot_apply'))
      storage.phase = 'provider-applied'
      record('applied-mixed-slot-choices', {requester = storage.requester, provider = storage.provider, rail = storage.rail_unit})
    end
    return
  end
  assert(game.tick - storage.started < (mixed and 2400 or 300), 'Timed out during ' .. storage.phase)
  if storage.phase == 'provider-applied' then
    if view.job then
      assert(not view.job.error, view.job.error)
      return
    end
    local slots = reference(view).slot_assignments or {}
    assert(slots[1] == storage.requester and slots[2] == storage.provider and slots[3] == storage.requester,
      'Mixed Requester/Provider/Requester Apply did not commit')
    if not storage.provider_released then
      local native = baseline(player, world)
      assert(not player.gui.screen.fabric_loading and native.construction > 0
        and (storage.rail_mined or (storage.rail.valid and storage.rail.to_be_deconstructed())),
        'Mixed slot Apply must release the editor while the exact native rail change remains operative')
      storage.provider_released = true
      record('mixed-slot-apply-released', {assignments = slots, native = native})
    end
    if not storage.rail_mined then return end
    assert(not storage.rail.valid, 'The mines callback did not retire the old exact rail')
    record('mixed-provider-native-rail-retired', {unit = storage.rail_mined})
    finish()
  else
    assert_no_orders(player, world)
    assert(same(storage.original, reference(view).slot_assignments), 'Hover or choice wrote committed assignments')
    if storage.character then
      assert(storage.character.valid and storage.character.position.x == storage.character_position.x
        and storage.character.position.y == storage.character_position.y, 'The picker moved the player character')
    end
    if game.tick < storage.hover_tick + 25 then return end
    local previews = view.slot_preview
    if storage.phase == 'same-option' then
      assert(not row_at(previews, 'turbo-transport-belt', sample) and table_size(previews or {}) == storage.baseline_preview,
        'Hovering the already-applied Slot 3 choice re-rendered committed artwork')
      record('same-committed-choice-left-real-orders-untouched', {existing_native = storage.before, overlays = storage.baseline_preview})
      click(player, find(player.gui.screen.fabric_template_picker, 'placement_picker'))
      storage.option = choice(player, 3, storage.provider)
      remote.call(adapter, 'hover', player.index, storage.option)
      storage.hover_tick = game.tick
      storage.phase = 'hover'
      return
    end
    local target = row_at(previews, 'turbo-transport-belt', storage.sample)
    if not target then
      record('hover-preview-missing', {camera = player.position, overlays = table_size(previews or {}),
        preview_ghosts = view.preview_count})
      error('No real Slot 3 turbo-belt preview in its world footprint')
    end
    storage.sample = target.position
    local object = assert(rendering.get_object_by_id(target.id), 'Missing the live world rendering')
    assert(object.valid and object.visible and object.surface == world and target.surface == world.index
      and object.players and #object.players == 1 and object.players[1].index == player.index,
      'Slot preview did not render for only the inspecting player on Nauvis')
    assert(view.preview_count == 0 and table_size(previews) > storage.baseline_preview,
      'Hover must add Slot 3 artwork without creating any entity ghosts')
    if storage.phase == 'hover' then
      record('hover-rendered-world-entity', {id = target.id, prototype = target.prototype, position = target.position,
        surface = world.name, player = player.index, count = table_size(previews)})
      remote.call(adapter, 'leave', player.index, storage.option)
      local after = inspect(player)
      assert(not row_at(after.slot_preview, 'turbo-transport-belt', storage.sample)
        and not object.valid and table_size(after.slot_preview or {}) == storage.baseline_preview,
        'Leaving Slot 3 did not clear only the transient overlay')
      record('leave-cleared-hover', {retained = table_size(after.slot_preview or {})})
      remote.call(adapter, 'hover', player.index, storage.option)
      storage.hover_tick = game.tick
      storage.phase = 'choose'
    else
      click(player, storage.option)
      local selected = inspect(player)
      local draft = row_at(selected.slot_preview, 'turbo-transport-belt', storage.sample)
      assert(not player.gui.screen.fabric_template_picker and draft and not object.valid and draft.id ~= target.id,
        'Choosing Slot 3 did not replace transient hover with only the staged draft preview')
      assert_no_orders(player, world)
      record('choice-cleared-transient-hover-without-native-order', {draft = draft.id, hover = target.id})
      finish()
    end
  end
end)
