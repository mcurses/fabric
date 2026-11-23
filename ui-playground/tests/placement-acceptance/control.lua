local api = 'fabric-v1'
local source = {
  {name = 'steel-chest', x = 0.5, y = -3.5},
  {name = 'constant-combinator', x = 2.5, y = -3.5},
}
local placement_anchor = {x = 6, y = 0}
local update_anchor = {x = 0, y = -12}
local update_chunk = {x = 0, y = -1}
local ui = 'fabric-ui-test'

local function control(root, action)
  if root.tags and root.tags.action == action then return root end
  for _, child in ipairs(root.children) do
    local found = control(child, action)
    if found then return found end
  end
end

local function click(player, root, action)
  remote.call(ui, 'click', player.index, assert(control(root, action), 'Missing visible action ' .. action))
end

local function assert_preview_idle(player, world)
  local view = remote.call(ui, 'inspect', player.index)
  assert(view.preview_count == 0, 'World placement preview must never create an entity ghost')
  assert(world.count_entities_filtered{type = 'entity-ghost'} == storage.preview_ghosts)
  local progress = remote.call(api, 'construction_status')
  assert(progress.construction_pending == 0 and not view.job, 'Preview scheduled native work')
  return view.placement_preview
end

local function submit(player, id, command)
  local result = remote.call(api, 'submit', player.index, id, command)
  assert(result.status == 'queued', 'Expected command to queue: ' .. id)
end

local function settled(player, id)
  local result = remote.call(api, 'status', player.index, id)
  assert(result.status == 'queued' or result.status == 'running' or result.status == 'settled',
    result.error or ('Unexpected status for ' .. id .. ': ' .. result.status))
  return result.status == 'settled' and result or nil
end

local function exact(surface, name, x, y)
  local entity = surface.find_entity(name, {x = x, y = y})
  assert(entity and entity.position.x == x and entity.position.y == y, 'Missing exact world entity: ' .. name)
  return entity
end

local function assert_origins(world)
  for index, center in ipairs(storage.fixture.instances) do
    for piece, item in ipairs(source) do
      local entity = exact(world, item.name, center.x + item.x, center.y + item.y)
      assert(entity.unit_number == storage.originals[index][piece], 'Placement update rebuilt an unrelated instance entity')
      if piece == 1 then
        assert(entity.get_inventory(defines.inventory.chest).get_item_count('iron-plate') == 11,
          'Placement update altered an unrelated chest inventory')
      end
    end
  end
end

script.on_event(defines.events.on_tick, function()
  local player = game.get_player(1)
  if not player then return end
  if not storage.phase then
    storage.fixture = remote.call('fabric-ui-test', 'prepare_builder_fixture', player.index)
    local center = storage.fixture.draft
    local draft = game.surfaces['Fabric Builder Drafts']
    for _, item in ipairs(source) do
      assert(draft.create_entity{name = item.name, position = {center.x + item.x, center.y + item.y},
        force = player.force, raise_built = true})
    end
    submit(player, 'placement-publish', {action = 'edit_commit', template_id = storage.fixture.template,
      expected_version = storage.fixture.version})
    storage.phase = 'publish'
    return
  end

  local world = game.surfaces['Fabric Builder World']
  if storage.phase == 'publish' and settled(player, 'placement-publish') then
    storage.originals = {}
    for index, center in ipairs(storage.fixture.instances) do
      storage.originals[index] = {}
      for piece, item in ipairs(source) do
        local entity = exact(world, item.name, center.x + item.x, center.y + item.y)
        storage.originals[index][piece] = entity.unit_number
        if piece == 1 then
          assert(entity.get_inventory(defines.inventory.chest).insert{name = 'iron-plate', count = 11} == 11)
        end
      end
    end
    storage.cell = remote.call(api, 'catalog').instances[1].id
    submit(player, 'placement-add', {action = 'place_template', cell_id = storage.cell,
      template_id = storage.fixture.template, expected_version = storage.fixture.version + 1, position = placement_anchor})
    storage.phase = 'place'
  elseif storage.phase == 'place' then
    local completed = settled(player, 'placement-add')
    if not completed then return end
    storage.reference = assert(completed.result.reference_id)
    for _, item in ipairs(source) do
      exact(world, item.name, placement_anchor.x + item.x, placement_anchor.y + item.y)
    end
    player.teleport(storage.fixture.draft, game.surfaces['Fabric Builder Drafts'])
    player.force.cancel_charting(world)
    player.force.unchart_chunk(update_chunk, world)
    assert(not player.force.is_chunk_charted(world, update_chunk), 'Placement update must start on an uncharted target')
    submit(player, 'placement-update', {action = 'update_placement', cell_id = storage.cell,
      ref_id = storage.reference, expected = {position = placement_anchor}, position = update_anchor,
      direction = defines.direction.east})
    storage.phase = 'update'
  elseif storage.phase == 'update' then
    local completed = settled(player, 'placement-update')
    if not completed then return end
    local result = completed.result
    assert(result.changed and result.ref_id == storage.reference and result.direction == defines.direction.east,
      'Update must report the changed transform on the same reference')
    assert(result.position.x == update_anchor.x and result.position.y == update_anchor.y, 'Wrong accepted anchor')
    assert(player.force.is_chunk_charted(world, update_chunk), 'Builder must chart the target before placing')
    storage.detached = {}
    for _, item in ipairs(source) do
      assert(not world.find_entity(item.name, {placement_anchor.x + item.x, placement_anchor.y + item.y}),
        'Placement update left an older copy')
      local moved = exact(world, item.name, update_anchor.x - item.y, update_anchor.y + item.x)
      storage.detached[item.name] = moved
      if item.name == 'constant-combinator' then
        assert(moved.direction == defines.direction.east, 'Expected rotated combinator')
      end
    end
    assert_origins(world)
    local references = remote.call(api, 'catalog').instances[1].references
    assert(#references == 2 and references[2].id == storage.reference, 'Update created a duplicate reference')
    log('PLACEMENT_FRESH_CHART_PASS')
    local inventory = storage.detached['steel-chest'].get_inventory(defines.inventory.chest)
    assert(inventory.insert{name = 'copper-plate', count = 17} == 17)
    submit(player, 'placement-unlink', {action = 'unlink_reference', cell_id = storage.cell,
      ref_id = storage.reference, expected = {position = update_anchor, direction = defines.direction.east}})
    storage.phase = 'unlink'
  elseif storage.phase == 'unlink' then
    local completed = settled(player, 'placement-unlink')
    if not completed then return end
    assert(completed.result.unlinked == #source and completed.result.ref_id == storage.reference)
    submit(player, 'placement-unlinked-rebuild', {action = 'rebuild_instance'})
    storage.phase = 'rebuild'
  elseif storage.phase == 'rebuild' and settled(player, 'placement-unlinked-rebuild') then
    assert_origins(world)
    local references = remote.call(api, 'catalog').instances[1].references
    assert(#references == 1 and references[1].id ~= storage.reference, 'Unlink left a managed reference')
    for _, item in ipairs(source) do
      local detached = exact(world, item.name, update_anchor.x - item.y, update_anchor.y + item.x)
      assert(detached == storage.detached[item.name], 'Reconcile modified the detached LuaEntity')
    end
    local inventory = storage.detached['steel-chest'].get_inventory(defines.inventory.chest)
    assert(inventory.get_item_count('copper-plate') == 17, 'Unlink or reconcile altered the detached inventory')
    log('UNLINK_REFERENCE_ACCEPTANCE_PASS')
    log('PLACEMENT_UPDATE_ACCEPTANCE_PASS')
    remote.call(ui, 'set_robot_mode', player.index)
    local center = storage.fixture.instances[1]
    assert(player.teleport(center, world))
    storage.phase = 'open-preview'
  elseif storage.phase == 'open-preview' then
    local panel = player.gui.screen.fabric_instance_status
    if not panel or panel.edit.tags.action ~= 'edit_current' then return end
    click(player, panel, 'edit_current')
    player.set_controller{type=defines.controllers.remote, surface=world, position=storage.fixture.instances[1]}
    click(player, player.gui.screen.fabric_ui_playground_footer, 'add')
    click(player, player.gui.screen.fabric_ui_add_template, 'placement_picker')
    local picker = player.gui.screen.fabric_template_picker
    storage.preview_option = assert(control(picker, 'placement_pick'))
    assert(storage.preview_option.tags.preview_template == storage.fixture.template)
    storage.preview_ghosts = world.count_entities_filtered{type = 'entity-ghost'}
    remote.call(ui, 'hover', player.index, storage.preview_option)
    storage.preview_tick = game.tick
    storage.phase = 'check-placement-hover'
  elseif storage.phase == 'check-placement-hover' and game.tick - storage.preview_tick >= 25 then
    local rows = assert_preview_idle(player, world)
    assert(#rows == #source, 'Expected each authored entity in the visible placement overlay')
    local by_name = {}
    for _, row in ipairs(rows) do by_name[row.prototype] = row end
    local center = storage.fixture.instances[1]
    for _, entity in ipairs(source) do
      local row = assert(by_name[entity.name], 'Missing exact placement overlay prototype')
      assert(row.position.x == center.x + entity.x and row.position.y == center.y + entity.y)
      assert(row.surface == world.index and #row.players == 1 and row.players[1] == player.index)
      assert(row.mode == (player.render_mode == defines.render_mode.chart and 'chart' or 'game'))
    end
    remote.call(ui, 'leave', player.index, storage.preview_option)
    assert(#assert_preview_idle(player, world) == 0, 'Leaving the picker did not clear the overlay')
    for _, row in ipairs(rows) do
      assert(not rendering.get_object_by_id(row.id), 'Stale hover overlay survived its leave callback')
    end
    remote.call(ui, 'click', player.index, storage.preview_option)
    assert(#assert_preview_idle(player, world) == #source, 'Selected draft did not show a local overlay')
    local placement = player.gui.screen.fabric_ui_add_template
    click(player, placement, 'placement_positions')
    local positions = player.gui.screen.fabric_position_picker
    local custom
    for _, button in ipairs(positions.children) do
      if button.caption=='Custom' then custom=button end
    end
    remote.call(ui, 'click', player.index, assert(custom))
    local angle=placement.fabric_placement_rotation.fabric_placement_angle
    angle.selected_index=2
    remote.call(ui, 'select', player.index, angle)
    for _, row in ipairs(assert_preview_idle(player,world)) do
      local spec=row.prototype==source[1].name and source[1] or source[2]
      assert(row.position.x==center.x-spec.y and row.position.y==center.y+spec.x,
        'Rotated draft preview did not follow the selected angle')
    end
    assert(#assert_preview_idle(player,world)==#source,'Custom rotation lost its draft overlay')
    click(player, player.gui.screen.fabric_ui_add_template, 'placement_close')
    assert(#assert_preview_idle(player, world) == 0, 'Canceling the draft did not clear the overlay')
    assert(#remote.call(api, 'catalog').instances[1].references == 1)
    log('PLACEMENT_WORLD_PREVIEW_ACCEPTANCE_PASS')
    script.finish_test(true)
  end
end)
