-- Factorio accepts one handler per event. Identity observes events before UI
-- handlers, because the editor can consume inputs and mutate the world.
local M = {identity = {}, robot = {}, editor = {}}
local identity, robot, editor = {}, {}, {}

local function in_workspace(surface)
  local workspace = storage.fabric_snapshot
  return surface == workspace.world_surface or surface == workspace.collection_surface
end

local function observes(event)
  if not storage.fabric_snapshot then return false end
  local entity = event.entity or event.ghost or event.destination
  if entity and entity.valid then return in_workspace(entity.surface) end
  if event.player_index then
    local player = game.get_player(event.player_index)
    return player and in_workspace(player.surface)
  end
  if event.mapping and type(event.mapping) == 'table' then
    for _, source in pairs(event.mapping) do
      if source.valid and in_workspace(source.surface) then return true end
    end
    return false
  end
  -- Tick and destruction callbacks can complete receipts for older events
  -- and do not always identify a surface or player.
  return true
end

local function bind_event(event)
  local observe, confirm, update = identity[event], robot[event], editor[event]
  script.on_event(event, function(payload)
    if observe and observes(payload) then observe(payload) end
    if confirm then confirm(payload) end
    if update then update(payload) end
  end)
end

local function configure(group, handlers)
  function group.on_event(events, handler)
    if type(events) ~= 'table' then events = {events} end
    for _, event in ipairs(events) do
      handlers[event] = handler
      bind_event(event)
    end
  end

  function group.get_event_handler(event)
    return handlers[event]
  end
end

configure(M.identity, identity)
configure(M.robot, robot)
configure(M.editor, editor)
return M
