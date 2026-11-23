local S = require('__fabric-ui-playground__/snapshots')
local M = {}

function M.mode(player)
  return player.render_mode == defines.render_mode.chart and 'chart' or 'game'
end

function M.sync(player, entries, previous)
  if not entries then return nil end
  local mode = M.mode(player)
  if mode ~= previous then
    for _, entry in ipairs(entries) do
      if entry.object.valid then entry.object.render_mode = mode end
    end
  end
  return mode
end

function M.draw(player, entries, mode, snapshot, center, source)
  for _, spec in ipairs(snapshot.entities or {}) do
    local box = prototypes.entity[spec.name].selection_box
    local position = {x=center.x+spec.position.x, y=center.y+spec.position.y}
    local direction = math.floor((spec.direction or 0)/4)*4
    local first = S.point(box.left_top, {direction=direction})
    local second = S.point(box.right_bottom, {direction=direction})
    local object = rendering.draw_rectangle{
      surface=player.surface, players={player.index}, draw_on_ground=false, filled=true, render_mode=mode,
      color={r=0.05,g=0.35,b=0.46,a=0.46},
      left_top={x=position.x+math.min(first.x,second.x), y=position.y+math.min(first.y,second.y)},
      right_bottom={x=position.x+math.max(first.x,second.x), y=position.y+math.max(first.y,second.y)},
    }
    local entry = {object=object, prototype=spec.name, position=position}
    if source then entry.reference, entry.slot = source.reference, source.slot end
    entries[#entries+1] = entry
  end
end

return M
