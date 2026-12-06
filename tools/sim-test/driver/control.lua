-- Sim driver: what a player would see of Fabric's GUI, and the gestures a player could make on it, for a
-- headless server. Gestures go through Fabric's own `fabric-ui-test` interface, so the mod's real event handlers run.
-- Every answer is written to script-output/sim/out.json (RCON answers are cut at 4 kB); RCON returns only the nonce.

local FABRIC = 'fabric-ui-playground'
local ROOTS = {'top', 'left', 'center', 'screen', 'relative'}
local GESTURE = {
  button = 'click', ['sprite-button'] = 'click', checkbox = 'check', radiobutton = 'check',
  ['drop-down'] = 'select', ['list-box'] = 'select', textfield = 'text', ['text-box'] = 'text',
}

local function plain(value)
  if value == nil then return nil end
  if type(value) == 'string' then return value ~= '' and value or nil end
  if type(value) == 'table' then
    if value[1] == '' then
      local parts = {}
      for i = 2, #value do parts[#parts + 1] = plain(value[i]) or '' end
      return table.concat(parts)
    end
    return serpent.line(value)
  end
  return tostring(value)
end

local function answer(nonce, data)
  helpers.write_file('sim/out.json', helpers.table_to_json({nonce = nonce, data = data}), false)
  return nonce
end

-- Calls visit(element, depth) for every element a player could see: Fabric's own, visible, with visible parents.
local function walk(player, visit)
  local function descend(element, depth)
    if not element.visible then return end
    visit(element, depth)
    for _, child in pairs(element.children) do descend(child, depth + 1) end
  end
  for _, root in ipairs(ROOTS) do
    for _, child in pairs(player.gui[root].children) do
      if child.get_mod() == FABRIC then descend(child, 0) end
    end
  end
end

local function find(player, index)
  local found
  walk(player, function(element) if element.index == index then found = element end end)
  return found
end

local function describe(element, depth)
  local tags = element.tags
  local record = {
    i = element.index, depth = depth, type = element.type, name = element.name ~= '' and element.name or nil,
    caption = plain(element.caption), tooltip = plain(element.tooltip), enabled = element.enabled,
    action = tags.action, tag_id = tags.id, tag_slot = tags.slot, tag_value = tags.value,
  }
  local kind = element.type
  record.gesture = GESTURE[kind]
  if tags.fabric_ui_row then record.gesture = 'click'; record.row = 'instance row' end
  if tags.override_change then record.gesture = 'click'; record.row = 'change row' end
  if tags.fabric_slot_grip then record.gesture = 'drag'; record.row = 'slot grip' end
  if tags.action and not record.gesture then record.gesture = 'click' end -- labels can be buttons too
  if tags.preview_slot or tags.preview_create or tags.preview_template or tags.preview_anchor ~= nil then
    record.hover = true
  end
  if kind == 'sprite-button' or kind == 'sprite' then record.sprite = element.sprite ~= '' and element.sprite or nil end
  if kind == 'checkbox' or kind == 'radiobutton' then record.state = element.state end
  if kind == 'drop-down' or kind == 'list-box' then
    record.selected = element.selected_index
    record.items = {}
    for i, item in ipairs(element.items) do record.items[i] = plain(item) or '' end
  end
  if kind == 'textfield' or kind == 'text-box' then record.text = element.text end
  if kind == 'progressbar' then record.value = element.value end
  if depth == 0 and element.parent.name == 'screen' then
    local at = element.location
    record.at = at and {x = at.x, y = at.y} or nil
  end
  return record
end

local function world_surface(index)
  return game.surfaces[remote.call('fabric-ui-test', 'inspect', index).world_surface]
end

remote.add_interface('fabric-sim', {
  view = function(index, nonce)
    local player = assert(game.get_player(index))
    local elements = {}
    walk(player, function(element, depth) elements[#elements + 1] = describe(element, depth) end)
    return answer(nonce, {tick = game.tick, elements = elements})
  end,

  -- kind: click | check | select | text | hover | leave | drag
  act = function(index, nonce, kind, element_index, argument)
    local player = assert(game.get_player(index))
    -- E pressed: the game closes the opened GUI and the key's custom input fires (argument: key event first).
    if kind == 'press' then
      local name = remote.call('fabric-ui-test', 'press', index, argument == true)
      return answer(nonce, {ok = true, closed = name})
    end
    local element = find(player, element_index)
    if not element then return answer(nonce, {ok = false, reason = 'no visible Fabric element has this number'}) end
    if kind ~= 'hover' and kind ~= 'leave' and not element.enabled then
      return answer(nonce, {ok = false, reason = 'the control is greyed out', tooltip = plain(element.tooltip)})
    end
    local call = kind
    if kind == 'check' then
      element.state = not element.state
      call = 'checked'
    elseif kind == 'select' then
      element.selected_index = argument
    elseif kind == 'text' then
      element.text = argument
    elseif kind == 'drag' then
      element.location = {x = argument.x, y = argument.y}
      call = 'move'
    end
    remote.call('fabric-ui-test', call, index, element)
    return answer(nonce, {ok = true})
  end,

  state = function(index, nonce)
    local player = assert(game.get_player(index))
    local seen = remote.call('fabric-ui-test', 'inspect', index)
    local out = {
      tick = game.tick, build_mode = seen.build_mode, job = seen.job, selected_template = seen.selected,
      review_count = seen.review_count, preview_count = seen.preview_count, progress_panel = seen.progress_panel,
      player = {surface = player.surface.name, controller = player.controller_type, opened = player.opened_gui_type,
        -- Where the view is: "Go there" moves it, and the fuzz must see that as a change.
        at = {x = math.floor(player.position.x), y = math.floor(player.position.y)}},
      templates = {}, instances = {}, surfaces = {},
    }
    for _, t in ipairs(seen.catalog) do
      out.templates[#out.templates + 1] = {id = t.id, name = t.name, category = t.category, version = t.version,
        dirty = t.dirty, entities = t.entities, refs = t.refs, slots = t.slot_count}
    end
    for _, cell in ipairs(seen.cells) do
      local refs = {}
      for _, ref in ipairs(cell.items) do
        local slots = {}
        for slot, template in pairs(ref.slot_assignments or {}) do slots[#slots + 1] = {slot = slot, template = template} end
        refs[#refs + 1] = {id = ref.id, template = ref.template_id, neighbor = ref.neighbor and true or false,
          patches = #(ref.patches or {}), slots = slots}
      end
      out.instances[#out.instances + 1] = {id = cell.id, name = cell.name, center = cell.center,
        patches = cell.patches, refs = refs}
    end
    for _, surface in pairs(game.surfaces) do
      local total = surface.count_entities_filtered{}
      if total > 0 then
        out.surfaces[#out.surfaces + 1] = {name = surface.name, entities = total,
          ghosts = surface.count_entities_filtered{type = 'entity-ghost'},
          marked = surface.count_entities_filtered{to_be_deconstructed = true}}
      end
    end
    return answer(nonce, out)
  end,

  -- Entities and ghosts of the world surface near a point, for the "remove something by hand" gesture.
  entities = function(index, nonce, x, y, radius, limit)
    local surface = world_surface(index)
    local list = {}
    for _, entity in pairs(surface.find_entities_filtered{position = {x, y}, radius = radius}) do
      if entity.type ~= 'character' and entity.type ~= 'construction-robot' and entity.type ~= 'logistic-robot' then
        local ghost = entity.type == 'entity-ghost'
        list[#list + 1] = {name = ghost and entity.ghost_name or entity.name, ghost = ghost,
          x = entity.position.x, y = entity.position.y}
        if #list >= limit then break end
      end
    end
    return answer(nonce, {surface = surface.name, entities = list})
  end,

  mine = function(index, nonce, name, x, y)
    local player = assert(game.get_player(index))
    local surface = world_surface(index)
    for _, entity in pairs(surface.find_entities_filtered{position = {x, y}, radius = 0.6}) do
      local ghost = entity.type == 'entity-ghost'
      if (ghost and entity.ghost_name or entity.name) == name then
        local ok, mined = pcall(player.mine_entity, entity, true)
        if not (ok and mined) and entity.valid then entity.destroy{raise_destroy = true} end
        return answer(nonce, {ok = true, by = (ok and mined) and 'player' or 'script'})
      end
    end
    return answer(nonce, {ok = false, reason = 'nothing with that name there'})
  end,
})
