local adapter = 'fabric-ui-test'
local api = 'fabric-v1'
local name = 'QA edit on resumed stalled save'
local trace_name = 'demo-campaign-observations.jsonl'

local function record(action, data)
  storage.actions = (storage.actions or 0) + 1
  helpers.write_file(trace_name, helpers.table_to_json{
    tick = game.tick, action = action, observed = data, number = storage.actions,
  } .. '\n', true)
end

local function inspect(player)
  return remote.call(adapter, 'inspect', player.index)
end

local function find(root, action)
  if root.tags.action == action then return root end
  for _, child in ipairs(root.children) do
    local element = find(child, action)
    if element then return element end
  end
end

local function open(player, action, tags)
  tags = tags or {}
  tags.action = action
  local element = player.gui.top.add{type = 'button', tags = tags}
  remote.call(adapter, 'click', player.index, element)
  if element.valid then element.destroy() end
end

local function first_ghost(name)
  local world = assert(game.surfaces[name], 'Could not find the saved Fabric gameplay surface')
  return world.find_entities_filtered{type = 'entity-ghost', force = 'player', limit = 1}[1]
end

script.on_event(defines.events.on_tick, function()
  local player = game.get_player(1)
  if not player or game.tick % 5 ~= 0 or storage.done then return end
  assert(script.test_arg == 'demo-unblock')
  local view = inspect(player)
  if not storage.phase then
    storage.started = game.tick
    storage.phase = 'recover'
    storage.original_ghost = assert(first_ghost(view.world_surface or 'Fabric World'), 'The stalled save must have existing native ghosts')
    record('original-native-orders-present', {job = view.job, ghost = storage.original_ghost.unit_number})
  end
  assert(game.tick - storage.started <= 500, 'The old native wait still holds the shared edit queue')
  if storage.phase == 'recover' then
    if view.job then return end
    local native = remote.call(api, 'construction_status')
    assert(native.construction_pending > 0, 'The released job must retain pending construction')
    assert(storage.original_ghost.valid, 'Migration removed an existing ghost')
    assert(not player.gui.screen.fabric_loading, 'Old progress panel still covers normal UI')
    record('stalled-apply-unblocked', {pending = native.construction_pending, queue_idle = true})
    local chosen = assert(view.catalog[1], 'The saved template catalog is missing')
    open(player, 'library_select', {id = chosen.id})
    open(player, 'metadata_open')
    local metadata = assert(player.gui.screen.fabric_ui_metadata, 'Could not edit metadata on migrated save')
    metadata.template_name.text = name
    remote.call(adapter, 'click', player.index, assert(find(metadata, 'metadata_save')))
    storage.template = chosen.id
    storage.version = chosen.version
    storage.phase = 'edit'
  elseif storage.phase == 'edit' then
    if view.job then return end
    local chosen
    for _, entry in ipairs(view.catalog) do if entry.id == storage.template then chosen = entry; break end end
    assert(chosen and chosen.name == name and chosen.version == storage.version, 'The new GUI edit did not settle')
    assert(storage.original_ghost.valid, 'The unrelated metadata edit replaced a pending ghost')
    local native = remote.call(api, 'construction_status')
    assert(native.construction_pending > 0, 'Native pending work disappeared during the edit')
    record('gui-edit-settled-while-original-native-orders-pending', {template = chosen.id, pending = native.construction_pending})
    storage.done = true
    log('DEMO_CAMPAIGN_PASS ' .. storage.actions)
    script.finish_test(true)
  end
end)
