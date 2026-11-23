local adapter = 'fabric-ui-test'
local api = 'fabric-v1'
local mode, seed_text = (script.test_arg or ''):match('^demo%-campaign:([a-z]+):(%d+)$')
local trace_name = 'demo-campaign-observations.jsonl'

local function world()
  return (assert(game.surfaces[storage.world_name], 'The save has no Fabric gameplay surface'))
end

local function record(action, data)
  storage.actions = (storage.actions or 0) + 1
  helpers.write_file(trace_name, helpers.table_to_json{
    tick = game.tick, action = action, observed = data, number = storage.actions,
  } .. '\n', true)
end

local function find(element, action, id, slot, value)
  local tags = element.tags
  if tags.action == action and (not id or tags.id == id) and (not slot or tags.slot == slot)
    and (value == nil or tags.value == value) then
    return element
  end
  for _, child in ipairs(element.children) do
    local match = find(child, action, id, slot, value)
    if match then return match end
  end
end

local function click(player, element, name)
  assert(element and element.valid and element.enabled, 'Missing usable GUI action: ' .. name)
  remote.call(adapter, 'click', player.index, element)
end

local function command(player, action, tags)
  tags = tags or {}
  tags.action = action
  local button = player.gui.top.add{type = 'button', tags = tags}
  click(player, button, action)
  if button.valid then button.destroy() end
end

local function inspect(player)
  local view = remote.call(adapter, 'inspect', player.index)
  storage.world_name = assert(view.world_surface, 'Could not resolve the saved Fabric gameplay surface')
  return view
end

local function template(view, id)
  for _, entry in ipairs(view.catalog) do if entry.id == id then return entry end end
  error('Saved catalog is missing template ' .. id)
end

local function count_ghosts()
  return world().count_entities_filtered{type = 'entity-ghost', force = 'player'}
end

local function enter_world(player, cell)
  assert(player.teleport(cell.center, world()), 'Could not focus the saved world instance')
  command(player, 'edit_current')
  assert(player.gui.screen.fabric_ui_playground, 'The real world editor failed to open')
  assert(player.surface == world(), 'The real editor is not focused on the delivered world')
  local row = inspect(player).cells[cell.id]
  assert(row.name == cell.name and row.first_ref_id == cell.first_ref_id, 'World focus selected a different saved cell')
  record('open-instance', {id = row.id, title = row.name, references = row.refs, surface = player.surface.name})
end

local function pick_cell(view, rng, candidate)
  local cells = {}
  for _, cell in ipairs(view.cells) do
    local refs = {}
    for _, ref in ipairs(cell.items) do
      if ref.template_id and not ref.neighbor and not ref.origin and candidate(ref) then refs[#refs + 1] = ref end
    end
    if #refs > 0 then cells[#cells + 1] = {cell = cell, refs = refs} end
  end
  assert(#cells > 0, 'No matching saved world instances')
  local row = cells[rng(1, #cells)]
  return row.cell, row.refs[rng(1, #row.refs)]
end

local function choose_slot(view, rng)
  local hosts = {}
  for _, entry in ipairs(view.catalog) do
    local slots = {}
    for number, slot in ipairs(entry.slot_definitions) do
      if slot.anchor then slots[#slots + 1] = number end
    end
    if #slots > 0 then hosts[entry.id] = slots end
  end
  local cell, reference = pick_cell(view, rng, function(ref) return hosts[ref.template_id] ~= nil end)
  local slots = hosts[reference.template_id]
  return cell, reference, slots[rng(1, #slots)]
end

local function assert_pending_control(player, action, id)
  local element = find(player.gui.screen, action, id)
  assert(element and element.valid, 'The editor did not stage ' .. action)
  return element
end

local function slot_flow(player, rng)
  local cell, reference, slot = choose_slot(inspect(player), rng)
  enter_world(player, cell)
  local before = count_ghosts()
  click(player, find(player.gui.screen, 'slot_open', reference.id, slot), 'slot picker')
  local picker = assert(player.gui.screen.fabric_template_picker, 'Saved slot did not open its picker')
  record('open-slot-picker', {cell = cell.name, reference = reference.id, slot = slot})
  local old_assignment = reference.slot_assignments and reference.slot_assignments[slot]
  local cards = {}
  for _, template in ipairs(inspect(player).catalog) do
    if template.id ~= old_assignment then
      local option = find(picker, 'slot_assign', reference.id, slot, template.id)
      if option then cards[#cards + 1] = {id = template.id, title = template.name, element = option} end
    end
  end
  local next_choice
  if #cards > 0 then
    next_choice = cards[rng(1, #cards)]
    click(player, next_choice.element, 'compatible saved filler')
  else
    assert(old_assignment, 'No compatible saved filler options')
    click(player, find(picker, 'slot_picker_close'), 'close unchanged slot picker')
    click(player, find(player.gui.screen, 'slot_assign', reference.id, slot, 0), 'stage an empty slot')
    next_choice = {title = 'Empty'}
  end
  assert_pending_control(player, 'slot_apply', reference.id)
  assert(count_ghosts() == before and not remote.call(adapter, 'busy'), 'Draft slot changed native world state')
  record('draft-slot-filler', {name = next_choice.title, cell = cell.name, reference = reference.id, slot = slot})
  if old_assignment then
    click(player, find(player.gui.screen, 'slot_open', reference.id, slot), 'reopen slot')
    click(player, find(assert(player.gui.screen.fabric_template_picker), 'slot_assign', reference.id, slot, old_assignment), 'restore slot choice')
  else
    click(player, find(player.gui.screen, 'slot_assign', reference.id, slot, 0), 'clear staged slot choice')
  end
  assert(not find(player.gui.screen, 'slot_apply', reference.id), 'Reverting draft left an Apply button')
  assert(count_ghosts() == before and not remote.call(adapter, 'busy'), 'Reverting slot draft changed the world')
  record('revert-slot-draft', {cell = cell.name, reference = reference.id, slot = slot, original = old_assignment})
end

local function reference_flow(player, rng)
  local cell, reference = pick_cell(inspect(player), rng, function() return true end)
  enter_world(player, cell)
  local before = count_ghosts()
  local row
  for _, element in ipairs(player.gui.screen.children) do
    if element.tags.fabric_ui_row and element.tags.id == reference.id then row = element; break end
  end
  click(player, assert(row and row.contents and row.contents.item_name, 'Saved reference row not found'), 'inspect reference')
  click(player, find(player.gui.screen, 'placement_edit', reference.id), 'edit saved reference')
  local panel = assert(player.gui.screen.fabric_edit_placement, 'Reference editor did not open')
  local fields = panel.fabric_transform_fields
  assert(tonumber(fields.fabric_offset_x.text) == (reference.x or 0)
    and tonumber(fields.fabric_offset_y.text) == (reference.y or 0), 'Placement editor did not read the saved transform')
  fields.fabric_offset_x.text = tostring((reference.x or 0) + 2)
  record('stage-reference-offset', {reference = reference.id, cell = cell.name, original = reference.x or 0})
  click(player, find(panel, 'placement_edit_close'), 'cancel saved reference edits')
  assert(not player.gui.screen.fabric_edit_placement and count_ghosts() == before, 'Cancel changed physical reference state')
  local latest = inspect(player).cells[cell.id]
  local saved
  for _, ref in ipairs(latest.items) do if ref.id == reference.id then saved = ref; break end end
  assert(saved and saved.x == reference.x, 'Cancelled transform mutated saved reference')
  record('cancel-reference-edit', {reference = reference.id, cell = cell.name})
end

local function collection_flow(player, rng)
  local view = inspect(player)
  local entry = view.catalog[rng(1, #view.catalog)]
  command(player, 'library_select', {id = entry.id})
  assert(inspect(player).selected == entry.id and player.surface.name == 'Fabric Templates', 'Wrong saved template opened')
  record('open-catalog-template', {name = entry.name, id = entry.id})
  command(player, 'metadata_open')
  local meta = assert(player.gui.screen.fabric_ui_metadata, 'Saved template metadata did not open')
  assert(meta.template_name.text == entry.name, 'Metadata did not show the saved template name')
  meta.template_name.text = entry.name .. ' (test draft)'
  record('draft-template-label', {name = entry.name, id = entry.id})
  click(player, find(meta, 'metadata_close'), 'cancel template metadata')
  local latest = template(inspect(player), entry.id)
  assert(not player.gui.screen.fabric_ui_metadata and latest.name == entry.name and latest.version == entry.version,
    'Cancelling metadata altered a saved template')
  record('cancel-template-metadata', {name = latest.name, id = latest.id})
  command(player, 'show_usages')
  local usages = assert(player.gui.screen.fabric_usages, 'Usages did not open for the saved template')
  local uses = inspect(player).usages
  assert(uses, 'Usages did not read the saved dependency graph')
  record('inspect-template-usage', {template = entry.name, count = #uses})
  click(player, find(usages, 'usages_close'), 'close dependency usage list')
  assert(not player.gui.screen.fabric_usages, 'Closing usages left the panel behind')
end

local function rejected(player, id, payload, label)
  local ok, reason = pcall(remote.call, api, 'submit', player.index, id, payload)
  assert(not ok and reason and not tostring(reason):find('Unsupported Fabric command', 1, true),
    'Expected a defined rejection for ' .. label .. ': ' .. tostring(reason))
  local status = remote.call(api, 'status', player.index, id)
  assert(status.status == 'unknown' and not remote.call(adapter, 'busy'), 'Malformed command occupied the saved queue')
  record(label, {action = payload.action, request = id, reason = tostring(reason)})
end

local function negative_flow(player, rng)
  local view = inspect(player)
  local cell, reference = pick_cell(view, rng, function() return true end)
  local entry = template(view, reference.template_id)
  local request = 'demo-negative-' .. seed_text
  local before = count_ghosts()
  rejected(player, request .. '-cell', {action = 'place_template', cell_id = #view.cells + 1,
    template_id = entry.id, position = cell.center, expected_version = entry.version}, 'reject-unknown-placement-cell')
  rejected(player, request .. '-version', {action = 'place_template', cell_id = cell.id,
    template_id = entry.id, position = cell.center, expected_version = entry.version + 1}, 'reject-stale-placement-version')
  rejected(player, request .. '-ref', {action = 'update_placement', cell_id = cell.id,
    ref_id = 999999, position = cell.center}, 'reject-unknown-placement-reference')
  local slot_cell, slot_ref, slot = choose_slot(view, rng)
  local incompatible = {}
  for number, old in pairs(slot_ref.slot_assignments or {}) do incompatible[number] = old end
  incompatible[slot] = slot_ref.template_id
  local request_id = request .. '-slot-preflight'
  local result = remote.call(api, 'submit', player.index, request_id, {
    action = 'slot_apply', cell_id = slot_cell.id, ref_id = slot_ref.id, assignments = incompatible,
    expected_assignments = slot_ref.slot_assignments or {},
  })
  assert(result.status == 'queued', 'Incompatible filler must reach queued validation')
  record('queue-invalid-slot-filler', {request = request_id, target = slot_cell.name, slot = slot, reference = slot_ref.id})
  storage.negative = {request = request_id, target = slot_cell, reference = slot_ref, ghosts = before}
  return true
end

local function metadata_flow(player, rng)
  local view = inspect(player)
  local entry = view.catalog[rng(1, #view.catalog)]
  command(player, 'library_select', {id = entry.id})
  assert(inspect(player).selected == entry.id, 'Wrong template selected for metadata change')
  record('open-template-to-rename', {name = entry.name, id = entry.id})
  command(player, 'metadata_open')
  local form = assert(player.gui.screen.fabric_ui_metadata)
  local renamed = 'QA ' .. seed_text .. ' ' .. entry.name
  form.template_name.text = renamed
  record('edit-saved-template-name', {previous = entry.name, desired = renamed})
  storage.rename = {id = entry.id, version = entry.version, name = renamed, ghosts = count_ghosts()}
  click(player, find(form, 'metadata_save'), 'commit template metadata')
  assert(remote.call(adapter, 'busy'), 'Metadata save did not enter the real queue')
  return true
end

local workflows = {slot = slot_flow, reference = reference_flow, collection = collection_flow,
  negative = negative_flow, metadata = metadata_flow}
script.on_event(defines.events.on_tick, function()
  if storage.finished or game.tick % 5 ~= 0 then return end
  local player = game.get_player(1)
  if not player then return end
  if storage.negative then
    local previous = storage.negative
    local result = remote.call(api, 'status', player.index, previous.request)
    if result.status == 'queued' or result.status == 'running' then return end
    assert(result.status == 'failed' and result.phase == 'preflight' and result.error,
      'Invalid slot must be rejected in preflight: ' .. helpers.table_to_json(result))
    assert(not remote.call(adapter, 'busy') and count_ghosts() == previous.ghosts, 'Failed preflight left queue or native work')
    local current
    for _, reference in ipairs(inspect(player).cells[previous.target.id].items) do
      if reference.id == previous.reference.id then current = reference; break end
    end
    assert(current, 'Failed preflight removed the saved reference')
    local old_slots, new_slots = previous.reference.slot_assignments or {}, current.slot_assignments or {}
    for index, value in pairs(old_slots) do assert(new_slots[index] == value, 'Failed slot preflight altered a saved assignment') end
    for index, value in pairs(new_slots) do assert(old_slots[index] == value, 'Failed slot preflight added an assignment') end
    record('reject-slot-preflight-and-release', {request = previous.request, error = result.error})
    enter_world(player, previous.target)
  elseif storage.rename then
    if remote.call(adapter, 'busy') then return end
    local entry = template(inspect(player), storage.rename.id)
    assert(entry.name == storage.rename.name and entry.version == storage.rename.version,
      'Metadata save failed or altered the published template version')
    assert(count_ghosts() == storage.rename.ghosts, 'Metadata save changed the world')
    record('persist-template-metadata', {id = entry.id, name = entry.name, version = entry.version})
  else
    assert(workflows[mode] and seed_text, 'Invalid demo campaign parameters')
    assert(not remote.call(adapter, 'busy'), 'Campaign requires an idle starting queue')
    local rng = game.create_random_generator(tonumber(seed_text))
    if workflows[mode](player, rng) then return end
  end
  local surface = world()
  if surface.planet and surface.planet.name == 'nauvis' then
    local visible = {}
    for _, candidate in pairs(game.surfaces) do
      if not player.force.get_surface_hidden(candidate) then visible[#visible + 1] = candidate.name end
    end
    table.sort(visible)
    assert(#visible == 2 and visible[1] == 'Fabric Templates' and visible[2] == 'nauvis',
      'The Nauvis demo must retain its gameplay and Templates worlds as its only visible worlds')
    record('verify-two-visible-worlds', {surfaces = visible, planet = surface.planet.name})
  end
  assert(storage.actions >= 3, 'Expected at least three checked actions')
  storage.finished = true
  log('DEMO_CAMPAIGN_PASS ' .. storage.actions)
  script.finish_test(true)
end)
