local adapter = 'fabric-ui-test'
local api = 'fabric-v1'
local removing = script.test_arg == 'demo-remove-dialog'
local name = 'QA Native Lamp'
local trace_name = 'demo-campaign-observations.jsonl'

local function record(action, data)
  storage.actions = (storage.actions or 0) + 1
  helpers.write_file(trace_name, helpers.table_to_json{
    tick = game.tick, action = action, observed = data, number = storage.actions,
  } .. '\n', true)
end

local function find(panel, action, ref)
  if panel.tags.action == action and (not ref or panel.tags.id == ref) then return panel end
  for _, child in ipairs(panel.children) do
    local button = find(child, action, ref)
    if button then return button end
  end
end

local function gui(player, action)
  local button = player.gui.top.add{type = 'button', tags = {action = action}}
  remote.call(adapter, 'click', player.index, button)
  if button.valid then button.destroy() end
end

local function world()
  return (assert(game.surfaces[storage.world_name],
    'The supplied save must include its real Fabric world'))
end

local function script_asset(surface, force, position, prototype)
  return assert(surface.create_entity{name = prototype, position = position, force = force, raise_built = true},
    'Fixture support placement failed: ' .. prototype)
end

local function locate_site(view, force)
  local surface = world()
  for _, cell in ipairs(view.cells) do
    for _, y in ipairs({-58, -30, 0, 30, 58}) do
      for _, x in ipairs({-58, -30, 0, 30, 58}) do
        local center = {x = cell.center.x + x, y = cell.center.y + y}
        local area = {{center.x - 10, center.y - 4}, {center.x + 14, center.y + 14}}
        if surface.count_entities_filtered{area = area} == 0 and surface.can_place_entity{
          name = 'small-lamp', position = {center.x + .5, center.y + .5}, force = force,
        } then return {x = center.x, y = center.y, cell = cell.id, name = cell.name} end
      end
    end
  end
  error('No empty 24×18 location inside the real demo instances')
end

local function provision(player)
  local site, surface = storage.site, world()
  local function place(prototype, x, y)
    return script_asset(surface, player.force, {site.x + x, site.y + y}, prototype)
  end
  local port = place('roboport', 6, 6)
  local power = place('electric-energy-interface', 6, 11)
  power.electric_buffer_size = 100000000
  power.power_production = 10000000
  power.energy = power.electric_buffer_size
  local pole = place('substation', 10, 10)
  local chest = place(prototypes.entity['storage-chest'] and 'storage-chest' or 'logistic-chest-storage', 10.5, 5.5)
  local protected = place('steel-chest', -6.5, 6.5)
  assert(port.get_inventory(defines.inventory.roboport_robot).insert{name = 'construction-robot', count = 3} == 3)
  assert(protected.get_inventory(defines.inventory.chest).insert{name = 'iron-gear-wheel', count = 7} == 7)
  storage.chest, storage.port, storage.protected = chest, port, protected
  storage.assets = {port, power, pole, chest, protected}
end

local function submit(player, id, payload)
  local answer = remote.call(api, 'submit', player.index, id, payload)
  assert(answer.status == 'queued', 'Action failed to queue: ' .. id)
  record('queue-' .. id, {payload = payload, result = answer})
end

local function status(player, id)
  local answer = remote.call(api, 'status', player.index, id)
  assert(answer.status ~= 'failed' and answer.status ~= 'unknown' and answer.status ~= 'interrupted',
    answer.error or 'Unexpected Fabric request state: ' .. answer.status)
  return answer
end

local function safe_assets()
  for _, entity in ipairs(storage.assets) do
    assert(entity.valid and not entity.to_be_deconstructed(), 'Fabric altered preexisting test infrastructure')
  end
  assert(storage.protected.get_inventory(defines.inventory.chest).get_item_count('iron-gear-wheel') == 7,
    'Fabric altered a nearby unrelated chest inventory')
end

local function remove_dialog(player)
  local screen = player.gui.screen
  local row = assert(find(screen, 'remove', storage.reference), 'The authored reference must have a real Remove button')
  remote.call(adapter, 'click', player.index, row)
  local dialog = assert(screen.fabric_remove_confirm, 'Remove dialog did not open')
  local confirm = assert(find(dialog, 'remove_confirm', storage.reference), 'Missing actual Remove confirmation')
  remote.call(adapter, 'click', player.index, confirm)
  assert(remote.call(adapter, 'busy'), 'Remove confirmation did not enter the real queue')
end

local function reference_exists(view)
  for _, ref in ipairs(view.cells[storage.site.cell].items) do
    if ref.id == storage.reference then return true end
  end
  return false
end

local function observing(event, operation)
  if not storage.site or not event.entity.valid or event.entity.surface ~= world()
    or event.entity.name ~= 'small-lamp' then return end
  local location = event.entity.position
  if location.x ~= storage.site.x + .5 or location.y ~= storage.site.y + .5 then return end
  assert(event.robot.valid and event.robot.name == 'construction-robot', 'Expected a real native construction robot')
  storage[operation] = event.entity.unit_number
  record('native-robot-' .. operation, {unit = event.entity.unit_number, robot = event.robot.unit_number})
end

script.on_event(defines.events.on_robot_built_entity, function(e) observing(e, 'built') end)
script.on_event(defines.events.on_robot_mined_entity, function(e) observing(e, 'mined') end)

script.on_event(defines.events.on_tick, function()
  local player = game.get_player(1)
  if not player or game.tick % 5 ~= 0 or storage.phase == 'done' then return end
  local phase = storage.phase
  if not phase then
    assert(script.test_arg == 'demo-native' or removing)
    local view = remote.call(adapter, 'inspect', player.index)
    assert(not view.job and view.build_mode == 'robots', 'Provided save must start idle in native robot mode')
    storage.world_name = assert(view.world_surface)
    storage.site = locate_site(view, player.force)
    provision(player)
    gui(player, 'edit_current')
    gui(player, 'template_new')
    local form = assert(player.gui.screen.fabric_ui_metadata, 'Template authoring form did not open')
    form.template_name.text = name
    form.origin_picker.selected_index = 1
    remote.call(adapter, 'select', player.index, form.origin_picker)
    form.sizes.cell_width.text = '32'
    form.sizes.cell_height.text = '32'
    form.padding.text = '0'
    form.template_icon.elem_value = {type = 'item', name = 'small-lamp'}
    remote.call(adapter, 'click', player.index, assert(find(form, 'metadata_save')))
    storage.phase = 'create'
  elseif phase == 'create' then
    if remote.call(adapter, 'busy') then return end
    local result = remote.call(adapter, 'inspect', player.index)
    local template
    for _, entry in ipairs(result.catalog) do if entry.name == name then template = entry; break end end
    assert(template and result.selected == template.id, 'New template was not made in the real demo collection')
    assert(player.surface ~= world(), 'Authoring must open the separate Templates world')
    storage.collection_name = player.surface.name
    storage.template = template
    record('create-template-through-gui', {id = template.id})
    script_asset(player.surface, player.force, {template.center.x + .5, template.center.y + .5}, 'small-lamp')
    submit(player, 'publish-source', {action = 'edit_commit', template_id = template.id, expected_version = template.version})
    storage.phase = 'publish'
  elseif phase == 'publish' then
    if status(player, 'publish-source').status ~= 'settled' then return end
    submit(player, 'place-authored-lamp', {action = 'place_template', template_id = storage.template.id,
      expected_version = storage.template.version + 1, cell_id = storage.site.cell,
      position = {x = storage.site.x, y = storage.site.y}})
    storage.phase = 'unstocked'
  elseif phase == 'unstocked' then
    local answer = status(player, 'place-authored-lamp')
    if answer.status ~= 'settled' then return end
    storage.reference = assert(answer.result.reference_id)
    assert(not remote.call(adapter, 'busy'), 'Unstocked native placement must release the foreground queue')
    local position = {storage.site.x + .5, storage.site.y + .5}
    assert(world().count_entities_filtered{type = 'entity-ghost', ghost_name = 'small-lamp', position = position, radius = .05} == 1,
      'Expected an exact native ghost in the existing demo world')
    safe_assets()
    record('queue-released-while-awaiting-material', {instance = storage.site.name, status = answer})
    assert(storage.chest.get_inventory(defines.inventory.chest).insert{name = 'small-lamp', count = 1} == 1)
    record('supply-native-material', {item = 'small-lamp', count = 1})
    storage.phase = 'build'
  elseif phase == 'build' then
    assert(not remote.call(adapter, 'busy'), 'Native construction must not reacquire the foreground queue')
    if not storage.built then return end
    local physical = assert(world().find_entity('small-lamp', {storage.site.x + .5, storage.site.y + .5}))
    assert(storage.built == physical.unit_number, 'Settlement did not use actual robot placement')
    assert(storage.chest.get_inventory(defines.inventory.chest).get_item_count('small-lamp') == 0)
    safe_assets()
    if removing and remote.call(api, 'construction_status', 1).request_total > 0 then return end
    record('native-construction-settled', {unit = physical.unit_number})
    if removing then
      local near = {storage.site.x + 2.5, storage.site.y + .5}
      local neighbor = script_asset(world(), player.force, near, 'constant-combinator')
      local red = defines.wire_connector_id.circuit_red
      local connector = assert(neighbor.get_wire_connector(red, true))
      local lamp_connector = assert(physical.get_wire_connector(red, true))
      assert(lamp_connector.connect_to(connector, false, defines.wire_origin.player), 'Could not create fixture external circuit')
      storage.protected_link = {lamp = lamp_connector, neighbor = connector, entity = neighbor}
      assert(player.teleport(storage.site, world()))
      gui(player, 'edit_current')
      remove_dialog(player)
      storage.phase = 'remove-rejected'
      record('remove-confirms-with-external-wire', {ref = storage.reference, unit = physical.unit_number})
      return
    end
    local center = storage.template.center
    local authored = assert(game.surfaces[storage.collection_name].find_entity('small-lamp', {center.x + .5, center.y + .5}))
    assert(authored.destroy{raise_destroy = true})
    submit(player, 'publish-source-removal', {action = 'edit_commit', template_id = storage.template.id,
      expected_version = storage.template.version + 1})
    storage.phase = 'mine'
  elseif phase == 'remove-rejected' then
    if remote.call(adapter, 'busy') then return end
    local view = remote.call(adapter, 'inspect', player.index)
    local dialog = assert(player.gui.screen.fabric_remove_confirm, 'Rejected removal should keep its confirmation open')
    local protected = storage.protected_link
    assert(reference_exists(view) and find(player.gui.screen, 'remove', storage.reference),
      'Rejected removal lost the saved row')
    assert(protected.entity.valid and protected.lamp.is_connected_to(protected.neighbor),
      'Rejected removal changed the unrelated circuit')
    assert(find(dialog, 'remove_confirm', storage.reference).enabled and not player.gui.screen.fabric_loading,
      'Rejected removal left the confirmation locked')
    record('remove-rejected-row-retained', {ref = storage.reference, unit = storage.built})
    remote.call(adapter, 'click', player.index, assert(find(dialog, 'remove_cancel')))
    assert(not player.gui.screen.fabric_remove_confirm, 'The next Cancel click did not close the rejected dialog')
    assert(protected.lamp.disconnect_from(protected.neighbor, defines.wire_origin.player), 'Could not release the fixture protection')
    remove_dialog(player)
    storage.phase = 'remove-success'
  elseif phase == 'remove-success' then
    if remote.call(adapter, 'busy') then return end
    assert(not player.gui.screen.fabric_remove_confirm and not reference_exists(remote.call(adapter, 'inspect', player.index)),
      'Successful removal did not close the dialog and remove the saved reference')
    local slot = assert(find(player.gui.screen, 'slot_open'), 'Another real control must be available after removal')
    remote.call(adapter, 'click', player.index, slot)
    assert(player.gui.screen.fabric_template_picker, 'Next picker click after removal did not work')
    record('remove-success-closed-and-next-click-worked', {ref = storage.reference})
    storage.phase = 'done'
    log('DEMO_CAMPAIGN_PASS ' .. storage.actions)
    script.finish_test(true)
  elseif phase == 'mine' then
    if status(player, 'publish-source-removal').status ~= 'settled' then return end
    if not storage.mined then return end
    assert(storage.mined == storage.built, 'Native deconstruction did not mine the exact built body')
    assert(not world().find_entity('small-lamp', {storage.site.x + .5, storage.site.y + .5}))
    if storage.chest.get_inventory(defines.inventory.chest).get_item_count('small-lamp') ~= 1 then return end
    safe_assets()
    record('native-deconstruction-returned', {unit = storage.mined, returned = 1})
    storage.phase = 'done'
    log('DEMO_CAMPAIGN_PASS ' .. storage.actions)
    script.finish_test(true)
  end
end)
