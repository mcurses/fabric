local S = require('__fabric-ui-playground__/snapshots')
local D = require('__fabric-ui-playground__/diff')
local InstantRetirement = require('__fabric-ui-playground__/instant_retirement')
local M = {}

local function key(entity, offset)
  local x, y = entity.position.x, entity.position.y
  if offset then x, y = x + offset.x, y + offset.y end
  return entity.name .. '@' .. x .. ',' .. y .. ':' .. (entity.direction or 0)
    .. ':' .. (entity.quality or 'normal')
end

local function world_key(entity)
  local ghost = entity.type == 'entity-ghost'
  return key{
    name = ghost and entity.ghost_name or entity.name,
    position = entity.position,
    direction = entity.direction,
    quality = entity.quality.name,
  }
end

M.plan_key=key
M.world_key=world_key

local function links(snapshot, keys)
  local result = {}
  for _, wire in ipairs(snapshot.wires or {}) do
    local a, b = keys[wire[1]], keys[wire[3]]
    if a and b then
      local left, right = a .. ':' .. wire[2], b .. ':' .. wire[4]
      local signature = left < right and (left .. '>' .. right) or (right .. '>' .. left)
      result[signature] = {a, wire[2], b, wire[4]}
    end
  end
  return result
end

local function tile_changes(old, new)
  local prior, changes = {}, {}
  for _, tile in ipairs(old or {}) do prior[D.key(tile)] = tile end
  for _, tile in ipairs(new or {}) do
    local id = D.key(tile)
    if not prior[id] or prior[id].name ~= tile.name then
      changes[#changes + 1] = {before = prior[id], after = tile}
    end
    prior[id] = nil
  end
  for _, tile in pairs(prior) do changes[#changes + 1] = {before = tile} end
  return changes
end

-- Geometric keys describe authored intent. Runtime ownership below requires
-- an exact build receipt or an existing identity observation from this cell.
function M.plan(previous, desired, staging)
  if not previous or (not staging and #previous ~= #desired) then return nil end
  local result = {parts = {}, links = {}, removed_links = {}, removals = {}, settings = {}, tiles = {}, count = 0}
  -- The same parts in another order (a slot moved up or down) stand exactly as they stand: nothing to do. Compared
  -- place by place they looked like a removal and an addition of every object, and the full rebuild that followed
  -- could not be confirmed under robots.
  if #previous == #desired then
    local function signature(part)
      return tostring(part.ref) .. '@' .. part.center.x .. ',' .. part.center.y .. ':' .. helpers.table_to_json(part.snapshot)
    end
    local old, reordered = {}, false
    for index, part in ipairs(previous) do
      local s = signature(part); old[s] = (old[s] or 0) + 1
      if not reordered and signature(desired[index]) ~= s then reordered = true end
    end
    if reordered then
      local same = true
      for _, part in ipairs(desired) do
        local s = signature(part)
        if not old[s] or old[s] == 0 then same = false break end
        old[s] = old[s] - 1
      end
      if same then return result end
    end
  end
  local existing, surviving, new = {}, {}, {}
  for index = 1, math.max(#previous, #desired) do
    local old, part = previous[index], desired[index]
    if old and part and (old.ref ~= part.ref or old.center.x ~= part.center.x or old.center.y ~= part.center.y) then return nil end
    local center = (part or old).center
    local snapshot = part and part.snapshot or S.empty()
    local old_snapshot = old and old.snapshot or S.empty()
    local retained, old_keys = {}, {}
    for _, entity in ipairs(old_snapshot.entities or {}) do
      local id = key(entity, center)
      if retained[id] then return nil end
      retained[id] = D.signature(entity)
      old_keys[entity.entity_number] = id
      existing[id] = (existing[id] or 0) + 1
    end
    local additions = S.copy(snapshot)
    additions.entities, additions.tiles, additions.wires = {}, {}, {}
    local new_keys, seen, ghosts = {}, {}, {}
    for _, entity in ipairs(snapshot.entities or {}) do
      local id = key(entity, center)
      if seen[id] then return nil end
      seen[id], new_keys[entity.entity_number], surviving[id] = true, id, true
      if retained[id] then
        if retained[id] ~= D.signature(entity) then
          if not staging then return nil end
          result.settings[id] = S.copy(entity)
        end
        retained[id] = nil
      else
        if new[id] then return nil end
        new[id] = true
        additions.entities[#additions.entities + 1] = S.copy(entity)
        local source = staging and staging[entity.entity_number]
        if source and source.valid and source.type == 'entity-ghost' then ghosts[entity.entity_number] = true end
        result.count = result.count + 1
      end
    end
    local tiles = tile_changes(old_snapshot.tiles, snapshot.tiles)
    if #tiles > 0 and not staging then return nil end
    for _, change in ipairs(tiles) do result.tiles[#result.tiles + 1] = S.copy(change) end
    for id in pairs(retained) do result.removals[id] = true end
    local old_links, new_links = links(old_snapshot, old_keys), links(snapshot, new_keys)
    for signature, wire in pairs(old_links) do
      if not new_links[signature] then result.removed_links[signature] = wire end
    end
    for signature, wire in pairs(new_links) do
      if not old_links[signature] then result.links[signature] = wire end
    end
    if #additions.entities > 0 then
      result.parts[#result.parts + 1] = {snapshot = additions, center = center, ghosts = ghosts}
    end
  end
  for id in pairs(new) do if existing[id] then return nil end end
  for id in pairs(result.removals) do if surviving[id] or existing[id] > 1 then return nil end end
  return result
end

function M.has_overlap(plan, cell)
  local occupied = {}
  for _, entity in ipairs(cell.baseline.entities) do
    local position = {x = entity.position.x + cell.center.x, y = entity.position.y + cell.center.y}
    occupied[position.x .. ',' .. position.y] = true
  end
  for _, part in ipairs(plan.parts) do
    for _, entity in ipairs(part.snapshot.entities) do
      local position = {x = entity.position.x + part.center.x, y = entity.position.y + part.center.y}
      if occupied[position.x .. ',' .. position.y] then return true end
    end
  end
  return false
end

function M.outer_changes(previous, desired)
  local old, wanted = {}, {}
  for _, part in ipairs(previous or {}) do
    for _, entity in ipairs(part.snapshot.entities) do
      local id = key(entity, part.center)
      old[id] = old[id] or entity
    end
  end
  local parts, settings = {}, {}
  for _, part in ipairs(desired) do
    local snapshot = S.copy(part.snapshot)
    snapshot.entities, snapshot.tiles, snapshot.wires = {}, {}, {}
    local local_keys = {}
    for _, entity in ipairs(part.snapshot.entities) do
      local id = key(entity, part.center)
      if not wanted[id] then
        if not old[id] then
          snapshot.entities[#snapshot.entities + 1] = entity
          local_keys[entity.entity_number] = true
        elseif D.signature(old[id]) ~= D.signature(entity) then
          settings[#settings + 1] = {id = id, before = old[id], after = entity, part = part}
        end
      end
      wanted[id] = true
    end
    for _, wire in ipairs(part.snapshot.wires or {}) do
      if local_keys[wire[1]] and local_keys[wire[3]] then snapshot.wires[#snapshot.wires + 1] = wire end
    end
    if #snapshot.entities > 0 then parts[#parts + 1] = {snapshot = snapshot, center = part.center} end
  end
  local removed = {}
  for id in pairs(old) do if not wanted[id] then removed[id] = true end end
  return parts, removed, settings
end

function M.remember_placement(receipts, entities)
  for _, entity in ipairs(entities) do
    if entity.valid and entity.type ~= 'entity-ghost' then receipts[world_key(entity)] = entity end
  end
end

local function blocked(id, reason)
  error('Fabric could not place ' .. id .. ' (' .. reason .. '). Clear its footprint and press Retry, or leave it out.')
end

function M.ready_to_place(surface, force, task)
  local missing = {}
  for _, entity in ipairs(task.snapshot.entities or {}) do
    local position = {x = entity.position.x + task.center.x, y = entity.position.y + task.center.y}
    local x, y = math.floor(position.x / 32), math.floor(position.y / 32)
    if not force.is_chunk_charted(surface, {x, y}) then missing[x .. ',' .. y] = {x, y} end
  end
  if not next(missing) then
    task.chart_started = nil
    return true
  end
  task.chart_started = task.chart_started or game.tick
  if game.tick - task.chart_started > 300 then
    task.chart_started = nil
    error('Fabric build site is waiting for charting. Press Retry when the site is charted.')
  end
  local keys = {}
  for id in pairs(missing) do keys[#keys + 1] = id end
  table.sort(keys)
  for _, id in ipairs(keys) do
    local chunk = missing[id]
    if not force.is_chunk_requested_for_charting(surface, chunk) then
      local x, y = chunk[1] * 32, chunk[2] * 32
      force.chart(surface, {{x, y}, {x + 31, y + 31}})
    end
  end
  return false
end

-- An object of a template that does not fit in one place (something else stands there) is left out in that place
-- and the work goes on: nothing is deleted and nothing gets stuck. The cell remembers the object as wanted but
-- missing, so the instance lists it as a local difference, and the player is told what stands where.
-- Only running work can leave something out; a direct call without a job still stops with the reason.
local function leave_out(part, id, entity, cause)
  local job = storage.fabric_job
  if not job then return false end
  local cell = part.cell or 0
  job.skipped = job.skipped or {}
  job.skipped[cell] = job.skipped[cell] or {}
  if not job.skipped[cell][id] then
    local spec = S.copy(entity)
    spec.position = {x = entity.position.x + part.center.x, y = entity.position.y + part.center.y}
    job.skipped[cell][id] = {spec = spec, cause = tostring(cause)}
  end
  return true
end
-- With what the open robot plans left out when Instant build finished them at once (RobotBuilder.complete_instantly).
function M.left_out(cell_id)
  local job = storage.fabric_job
  local own = job and job.skipped and job.skipped[cell_id]
  local db = storage.fabric_snapshot
  local work = db and db.robot_work
  local robots = work and work.skipped and work.skipped[cell_id]
  if not robots then return own or {} end
  if not own then return robots end
  local both = {}
  for id, entry in pairs(robots) do both[id] = entry end
  for id, entry in pairs(own) do both[id] = entry end
  return both
end

-- A set of objects to pass over, keyed by what identifies an object. A LuaEntity is no table key: the same object
-- found twice is two keys (a == b holds, t[a] finds nothing for b), so every set of objects to ignore ignored
-- nothing, and in_the_way named trees beside the nest that really refused a part (sim, 2026-12-06).
local function ident(actual)
  return actual.unit_number and ('#' .. actual.unit_number) or (actual.name .. '@' .. actual.position.x .. ',' .. actual.position.y)
end
local function keyed(ignore)
  if not ignore or ignore.keyed then return ignore end
  local out = {keyed = true}
  for k in pairs(ignore) do
    if type(k) == 'string' then out[k] = true elseif k.valid then out[ident(k)] = true end
  end
  return out
end
local function ignored(ignore, actual) return ignore ~= nil and ignore[ident(actual)] == true end

-- What stands in the way of this object here, as text; nil when nothing foreign does. OUT, when given, receives
-- the objects named, so a caller can say whose they are.
local function in_the_way(surface, force, entity, center, ignore, out)
  ignore = keyed(ignore)
  local at = {x = entity.position.x + center.x, y = entity.position.y + center.y}
  local found, seen = {}, {}
  local proto = prototypes.entity[entity.name]
  local rail = proto.type:find('rail', 1, true)
  local function note(actual)
    if not actual.valid or #found >= 2 or ignored(ignore, actual) then return end
    local ghost = actual.type == 'entity-ghost'
    if ghost and actual.force.name == 'Fabric Preview' then return end
    local label = (ghost and 'a ghost of ' .. actual.ghost_name or actual.name) .. ' at (' .. actual.position.x .. ', ' .. actual.position.y .. ')'
    if not seen[label] then seen[label] = true; found[#found + 1] = label; if out then out[#out + 1] = actual end end
  end
  -- By position alone the search finds whatever covers the spot (a roboport whose centre is two tiles away).
  for _, actual in ipairs(surface.find_entities_filtered{position = at}) do
    local kind = actual.type == 'entity-ghost' and actual.ghost_type or actual.type
    if not (rail and kind:find('rail', 1, true)) and actual.type ~= 'character' then note(actual) end
  end
  if not found[1] and not surface.can_place_entity{name = entity.name, position = at, direction = entity.direction,
    force = force, build_check_type = defines.build_check_type.manual} then
    local box, quarter = proto.collision_box, (entity.direction or 0) % 8 == 4
    local w = math.max(.4, (quarter and box.right_bottom.y - box.left_top.y or box.right_bottom.x - box.left_top.x) / 2 - .05)
    local h = math.max(.4, (quarter and box.right_bottom.x - box.left_top.x or box.right_bottom.y - box.left_top.y) / 2 - .05)
    -- A slanted or curved rail covers more ground than its box says.
    if rail then w, h = w + 2, h + 2 end
    for _, actual in ipairs(surface.find_entities_filtered{area = {{at.x - w, at.y - h}, {at.x + w, at.y + h}}}) do
      local ghost = actual.type == 'entity-ghost'
      local kind = ghost and actual.ghost_type or actual.type
      -- A signal or stop is also refused while its rail is missing; only a found object is a cause.
      if prototypes.entity[ghost and actual.ghost_name or actual.name].collision_mask.layers.object
        and not (rail and kind:find('rail', 1, true)) then note(actual) end
    end
    -- A rail is also refused by the rails and signals of another track crossing its ground. They lie on the rail
    -- layer, not the object layer, and were never named: a Bay spine diagonal over the World's straight track
    -- stopped the whole Stitch with only Retry (Max, 2026-12-03: "stuck again in latest save").
    if rail and not proto.type:find('signal', 1, true) and not found[1] then
      for _, actual in ipairs(surface.find_entities_filtered{area = {{at.x - w + 2, at.y - h + 2}, {at.x + w - 2, at.y + h - 2}}}) do
        local ghost = actual.type == 'entity-ghost'
        local kind = ghost and actual.ghost_type or actual.type
        if (kind:find('rail', 1, true) or kind == 'train-stop')
          and not (actual.name == entity.name and actual.position.x == at.x and actual.position.y == at.y) then note(actual) end
      end
      if not found[1] then found[1] = 'another track' end
    end
  end
  return found[1] and table.concat(found, ', ') or nil
end

M.in_the_way = in_the_way

-- What keeps an object from standing where it is to be built now, in the World as it stands: in_the_way, and
-- for a rail signal also a signal beside it. Two signals that guard the same rail end exclude each other without
-- sharing ground, both on the rail layer, so in_the_way found nothing between The Grid's signal and Provider
-- block's: "Build it now" was offered, and its paste would have replaced the standing signal. Not for a
-- composition in progress, where a signal is refused while its own rail is not pasted yet.
function M.in_the_way_now(surface, force, entity, center, ignore, out)
  ignore = keyed(ignore)
  local cause = in_the_way(surface, force, entity, center, ignore, out)
  local kind = prototypes.entity[entity.name].type
  if cause or not (kind == 'rail-signal' or kind == 'rail-chain-signal') then return cause end
  local at = {x = entity.position.x + center.x, y = entity.position.y + center.y}
  if surface.can_place_entity{name = entity.name, position = at, direction = entity.direction, force = force,
    build_check_type = defines.build_check_type.manual} then return nil end
  local found = {}
  for _, actual in ipairs(surface.find_entities_filtered{area = {{at.x - 2.5, at.y - 2.5}, {at.x + 2.5, at.y + 2.5}},
    type = {'rail-signal', 'rail-chain-signal', 'entity-ghost'}}) do
    local ghost = actual.type == 'entity-ghost'
    local name = ghost and actual.ghost_name or actual.name
    local signal = prototypes.entity[name].type == 'rail-signal' or prototypes.entity[name].type == 'rail-chain-signal'
    if signal and #found < 2 and not ignored(ignore, actual) and not (ghost and actual.force.name == 'Fabric Preview')
      and not (actual.position.x == at.x and actual.position.y == at.y and actual.direction == (entity.direction or 0)) then
      found[#found + 1] = (ghost and 'a ghost of ' .. name or name) .. ' at (' .. actual.position.x .. ', ' .. actual.position.y .. ')'
      if out then out[#out + 1] = actual end
    end
  end
  return found[1] and table.concat(found, ', ') or nil
end

-- Instant build takes nature and enemies out of the way of what it places: a tree, rock, cliff, nest, worm or
-- biter holds nothing of the player's. Parts that reach beyond an instance's square land on wild land too
-- (Max, 2026-12-01: a new instance next to trees and nests stopped with no way on).
local nature = {tree = true, ['simple-entity'] = true, cliff = true, fish = true}
local function clear_wild_area(surface, force, area)
  for _, actual in ipairs(surface.find_entities_filtered{area = area}) do
    if actual.valid and actual.type ~= 'entity-ghost' then
      if actual.force.name == 'neutral' and nature[actual.type] then
        if actual.type == 'cliff' then actual.destroy{do_cliff_correction = true} else actual.destroy{raise_destroy = true} end
      elseif force.is_enemy(actual.force) then
        actual.destroy{raise_destroy = true}
      end
    end
  end
end
local function clear_wild(surface, force, entities, center)
  for _, entity in ipairs(entities) do
    local proto = prototypes.entity[entity.name]
    local at = {x = entity.position.x + center.x, y = entity.position.y + center.y}
    local box, quarter = proto.collision_box, (entity.direction or 0) % 8 == 4
    local w = (quarter and box.right_bottom.y - box.left_top.y or box.right_bottom.x - box.left_top.x) / 2
    local h = (quarter and box.right_bottom.x - box.left_top.x or box.right_bottom.y - box.left_top.y) / 2
    if proto.type:find('rail', 1, true) then w, h = w + 2, h + 2 end
    clear_wild_area(surface, force, {{at.x - w, at.y - h}, {at.x + w, at.y + h}})
  end
end
function M.clear_wild_region(surface, force, bounds, cells)
  for _, actual in ipairs(surface.find_entities_filtered{area = bounds}) do
    if actual.valid and actual.type ~= 'entity-ghost'
      and ((actual.force.name == 'neutral' and nature[actual.type]) or force.is_enemy(actual.force)) then
      local inside = false
      for _, cell in ipairs(cells) do if S.inside(actual.position, cell.bounds) then inside = true; break end end
      if not inside then
        if actual.type == 'cliff' then actual.destroy{do_cliff_correction = true} else actual.destroy{raise_destroy = true} end
      end
    end
  end
end
M.spec_key = key

function M.place(surface, force, part, receipts, deferred_rails)
  local skip = {}
  local pending = S.copy(part.snapshot)
  pending.entities = {}
  local expected, included = {}, {}
  for _, entity in ipairs(part.snapshot.entities) do
    local id = key(entity, part.center)
    local placed = receipts[id]
    if placed and placed.valid and world_key(placed) == id and placed.force == force then
      if placed.type == 'entity-ghost' then
        local _, revived = placed.silent_revive{raise_revive = true}
        if revived then receipts[id] = revived end
      end
    else
      local position = {x = entity.position.x + part.center.x, y = entity.position.y + part.center.y}
      for _, occupant in ipairs(surface.find_entities_filtered{position = position, radius = 0.05}) do
        if occupant.valid and world_key(occupant) == id
          and not (occupant.type == 'entity-ghost' and occupant.force.name == 'Fabric Preview'
            and occupant.tags and occupant.tags.fabric_preview) then
          if leave_out(part, id, entity, 'the same object already stands there and is not this instance\'s') then
            skip[id] = true
          else
            blocked(id, 'unclaimed unit ' .. tostring(occupant.unit_number) .. ' of force ' .. occupant.force.name)
          end
        end
      end
      receipts[id] = nil
      if not skip[id] then
        expected[id], included[entity.entity_number] = true, true
        pending.entities[#pending.entities + 1] = entity
      end
    end
  end
  local wires = {}
  for _, wire in ipairs(pending.wires or {}) do
    if included[wire[1]] and included[wire[3]] then wires[#wires + 1] = wire end
  end
  pending.wires = wires
  local produced = {}
  local function paste()
    for _, placed in ipairs(S.place(surface, force, pending, part.center, nil, true)) do
      if placed.valid then
        local id = world_key(placed)
        if expected[id] and placed.force == force then
          receipts[id] = placed
        else
          produced[#produced + 1] = placed.type .. ' ' .. id
        end
      end
    end
  end
  local function stands(entity, id)
    local placed = receipts[id]
    if not (placed and placed.valid) then return false end
    if placed.type ~= 'entity-ghost' then return true end
    local kind = prototypes.entity[entity.name].type
    return (part.ghosts and part.ghosts[entity.entity_number]) or (deferred_rails and (kind:find('rail', 1, true) or kind == 'train-stop')) or false
  end
  clear_wild(surface, force, pending.entities, part.center)
  paste()
  -- One object that does not fit makes the game refuse the whole layer. Those with something in their way are
  -- left out and the rest is pasted again, until nothing new turns up.
  if storage.fabric_job then
    for _ = 1, 4 do
      local found = false
      for _, entity in ipairs(pending.entities) do
        local id = key(entity, part.center)
        if not skip[id] and not stands(entity, id) then
          local cause = in_the_way(surface, force, entity, part.center)
          local job = storage.fabric_job
          if not cause and job.leave_at == job.index and not surface.can_place_entity{name = entity.name,
            position = {x = entity.position.x + part.center.x, y = entity.position.y + part.center.y},
            direction = entity.direction, force = force, build_check_type = defines.build_check_type.manual}
            and not prototypes.entity[entity.name].type:find('signal', 1, true)
            and prototypes.entity[entity.name].type ~= 'train-stop' then
            cause = 'the game refuses it here'
          elseif cause then
            cause = cause .. ' is in the way'
          end
          if cause and leave_out(part, id, entity, cause) then
            skip[id], found = true, true
            local ghost = receipts[id]
            if ghost and ghost.valid and ghost.type == 'entity-ghost' then ghost.destroy() end
            receipts[id] = nil
          end
        end
      end
      if not found then break end
      local rest, kept = {}, {}
      for _, entity in ipairs(pending.entities) do
        local id = key(entity, part.center)
        if not skip[id] and not stands(entity, id) then rest[#rest + 1] = entity; kept[entity.entity_number] = true end
      end
      pending.entities = rest
      local rest_wires = {}
      for _, wire in ipairs(pending.wires or {}) do
        if kept[wire[1]] and kept[wire[3]] then rest_wires[#rest_wires + 1] = wire end
      end
      pending.wires = rest_wires
      if not rest[1] then break end
      paste()
    end
  end
  for _, entity in ipairs(part.snapshot.entities) do
    local id = key(entity, part.center)
    local placed = receipts[id]
    local allow_ghost = part.ghosts and part.ghosts[entity.entity_number]
    local prototype = prototypes.entity[entity.name]
    if skip[id] then
      -- left out above
    elseif allow_ghost and (not placed or not placed.valid)
      and (prototype.type == 'rail-signal' or prototype.type == 'rail-chain-signal')
      and not next(entity.control_behavior or {}) and not next(entity.tags or {}) then
      placed = surface.create_entity{
        name = 'entity-ghost', inner_name = entity.name,
        position = {x = entity.position.x + part.center.x, y = entity.position.y + part.center.y},
        direction = entity.direction, quality = entity.quality, force = force,
        expires = false, raise_built = true,
      }
      if placed and world_key(placed) == id then receipts[id] = placed end
    end
    local deferred=not skip[id] and deferred_rails and receipts[id]==placed and placed and placed.valid
      and placed.type=='entity-ghost'
      and (prototype.type:find('rail',1,true) or prototype.type=='train-stop')
    if skip[id] then
      -- left out above
    elseif deferred then
      deferred_rails[id]={entity=placed,cell=part.cell,required=not allow_ghost}
    elseif (not receipts[id] or not placed or not placed.valid or (not allow_ghost and placed.type == 'entity-ghost'))
      and next(skip) and leave_out(part, id, entity, 'it needs an object that was left out here') then
      -- A signal whose rail was left out, a part the game refuses without its neighbour.
      skip[id] = true
      if placed and placed.valid and placed.type == 'entity-ghost' then placed.destroy() end
      receipts[id] = nil
    elseif (not receipts[id] or not placed or not placed.valid or (not allow_ghost and placed.type == 'entity-ghost'))
      and storage.fabric_job and storage.fabric_job.leave_at == storage.fabric_job.index
      and leave_out(part, id, entity, (function()
        local cause = in_the_way(surface, force, entity, part.center)
        return cause and (cause .. ' is in the way') or 'the game refuses it here'
      end)()) then
      -- "Leave it out" on the panel of stopped work: what still cannot be built is left out like any part without
      -- room, listed with its spot, and tried again with the next Stitch. Retry alone was no way on when nothing
      -- the player could clear was found (Max, 2026-12-03: "stuck again in latest save").
      skip[id] = true
      if placed and placed.valid and placed.type == 'entity-ghost' then placed.destroy() end
      receipts[id] = nil
    elseif not receipts[id] or not placed or not placed.valid or (not allow_ghost and placed.type == 'entity-ghost') then
      local position = {x = entity.position.x + part.center.x, y = entity.position.y + part.center.y}
      local occupants = {}
      -- By position alone the search finds whatever covers the spot (a roboport whose centre is two tiles away);
      -- a radius search only finds objects centred there and left the player without the cause.
      local seen = {}
      for _, search in ipairs{{position = position}, {position = position, radius = 0.5}} do
        for _, actual in ipairs(surface.find_entities_filtered(search)) do
          local label = actual.valid and (actual.type == 'entity-ghost' and 'ghost ' or '') .. world_key(actual)
          if label and not seen[label] then seen[label] = true; occupants[#occupants + 1] = label end
        end
      end
      if not occupants[1] then
        -- Nothing covers this spot, yet the step built nothing: one object that does not fit refuses the whole
        -- layer, and the first missing one is not the one in the way. Look through the layer for those the game
        -- refuses and name what reaches into their ground (rails and signals share ground with rails).
        local causes = {}
        for _, other in ipairs(part.snapshot.entities) do
          local other_id = key(other, part.center)
          local standing = receipts[other_id]
          if not (standing and standing.valid) and #causes < 3 and not causes[other_id] then
            local at = {x = other.position.x + part.center.x, y = other.position.y + part.center.y}
            if not surface.can_place_entity{name = other.name, position = at, direction = other.direction, force = force,
              build_check_type = defines.build_check_type.manual} then
              local proto = prototypes.entity[other.name]
              local box, quarter = proto.collision_box, (other.direction or 0) % 8 == 4
              local w = math.max(.4, (quarter and box.right_bottom.y - box.left_top.y or box.right_bottom.x - box.left_top.x) / 2 - .05)
              local h = math.max(.4, (quarter and box.right_bottom.x - box.left_top.x or box.right_bottom.y - box.left_top.y) / 2 - .05)
              local rail = proto.type:find('rail', 1, true)
              -- A slanted or curved rail covers more ground than its box says.
              if rail then w, h = w + 2, h + 2 end
              local found = {}
              for _, actual in ipairs(surface.find_entities_filtered{area = {{at.x - w, at.y - h}, {at.x + w, at.y + h}}}) do
                local ghost = actual.type == 'entity-ghost'
                local kind = ghost and actual.ghost_type or actual.type
                if prototypes.entity[ghost and actual.ghost_name or actual.name].collision_mask.layers.object
                  and not (rail and kind:find('rail', 1, true)) and #found < 2 then
                  found[#found + 1] = (ghost and 'ghost ' or '') .. world_key(actual)
                end
              end
              -- A signal or stop is also refused while its rail is missing; only a found object is a cause.
              if found[1] then causes[#causes + 1] = table.concat(found, ', ') .. ' is in the way of ' .. other_id end
            end
          end
        end
        if causes[1] then
          error('Fabric could not build here: ' .. table.concat(causes, '; ')
            .. '. Remove it there (or build around it), then press Retry.')
        end
      end
      if occupants[1] then
        error('Fabric could not build ' .. id .. ': ' .. table.concat(occupants, ', ')
          .. ' is in the way. Remove it there (or build around it), then press Retry.')
      end
      blocked(id, (allow_ghost and 'staged ghost' or 'required body') .. ' unconfirmed on '
        .. surface.get_tile(position).name .. '; nothing stands there'
        .. '; other build output ' .. table.concat(produced, ', '))
    end
  end
end

function M.settle_rails(pending, receipts)
  local keys={}
  for id in pairs(pending or {}) do keys[#keys+1]=id end
  table.sort(keys)
  for _=1,#keys do
    local progressed=false
    for _,id in ipairs(keys) do
      local request=pending[id]
      if request then
        local ghost=request.entity
        if not ghost.valid or world_key(ghost)~=id then
          blocked(id,'the exact construction ghost was changed')
        end
        local box=ghost.bounding_box
        clear_wild_area(ghost.surface,ghost.force,{{box.left_top.x-2,box.left_top.y-2},{box.right_bottom.x+2,box.right_bottom.y+2}})
        local _,body=ghost.silent_revive{raise_revive=true}
        if body then
          assert(world_key(body)==id,'Fabric observed an unexpected rail build result for '..id)
          receipts[request.cell][id]=body
          pending[id]=nil
          progressed=true
        end
      end
    end
    if not progressed then break end
  end
  for _,id in ipairs(keys) do
    if pending[id] then
      local request=pending[id]
      if request.required then
        -- Left out, not a stop: the rail's support or track is missing because that part was left out before,
        -- and a stop here could only be left by loading an older save. The part is tried again with the next Stitch.
        local ghost,job=request.entity,storage.fabric_job
        if not (job and ghost.valid) then blocked(id,'the authored rail still needs its support or track') end
        job.skipped=job.skipped or {}
        job.skipped[request.cell]=job.skipped[request.cell] or {}
        job.skipped[request.cell][id]=job.skipped[request.cell][id] or {cause='its support or track is missing',
          spec={name=ghost.ghost_name,position={x=ghost.position.x,y=ghost.position.y},direction=ghost.direction,quality=ghost.quality.name}}
        receipts[request.cell][id]=nil
        ghost.destroy()
      end
      pending[id]=nil
    end
  end
end

local removable = {
  ['arithmetic-combinator'] = true,
  ['assembling-machine'] = true,
  ['constant-combinator'] = true,
  ['container'] = true,
  ['decider-combinator'] = true,
  ['electric-pole'] = true,
  ['furnace'] = true,
  ['lamp'] = true,
  ['logistic-container'] = true,
  ['rail-chain-signal'] = true,
  ['rail-signal'] = true,
  ['selector-combinator'] = true,
  ['splitter'] = true,
  ['transport-belt'] = true,
  ['underground-belt'] = true,
  ['wall'] = true,
}

local function wire_key(a, a_id, b, b_id)
  local left, right = a .. ':' .. a_id, b .. ':' .. b_id
  return left < right and (left .. '>' .. right) or (right .. '>' .. left)
end

local native_removable={
  inserter=true,['loader']=true,['loader-1x1']=true,['display-panel']=true,
}
local ground_rails={
  ['straight-rail']=true,['half-diagonal-rail']=true,['curved-rail-a']=true,['curved-rail-b']=true,
}
local native_rail_pieces={
  ['straight-rail']=true,['half-diagonal-rail']=true,['curved-rail-a']=true,['curved-rail-b']=true,
  ['elevated-straight-rail']=true,['elevated-half-diagonal-rail']=true,
  ['elevated-curved-rail-a']=true,['elevated-curved-rail-b']=true,
  -- Ramps and supports cannot be mined while elevated rails rest on them; robots take the rails first. Marking them
  -- is safe, so "not minable right now" is no reason to refuse (only the entity's own minable flag is).
  ['rail-ramp']=true,['rail-support']=true,
}
local cybersyn_children={
  _trigger='cybersyn2-circuit-trigger',
  _red_latch='things-decider-combinator-invisible',
  _green_latch='things-decider-combinator-invisible',
}

local function cybersyn_private_wires(entity)
  if entity.name~='cybersyn2-combinator' or not script.active_mods.cybersyn2
    or not (remote.interfaces.things and remote.interfaces.things.get_children) then return nil end
  -- Things owns these exact children and removes them in its native mining
  -- handler. A different child or any external helper wire is protected.
  local err,children=remote.call('things','get_children',entity)
  if err or not children then return nil end
  local private={[entity.unit_number]=entity}
  for name,descriptor in pairs(children) do
    local child=descriptor.entity
    if descriptor.thing or not (child and child.valid and child.unit_number and child.name==cybersyn_children[name]
      and child.surface==entity.surface and child.force==entity.force
      and child.position.x==entity.position.x and child.position.y==entity.position.y) then return nil end
    private[child.unit_number]=child
  end
  for _,child in pairs(private) do
    if child~=entity then
      for _,connector in pairs(child.get_wire_connectors(false)) do
        for _,connection in ipairs(connector.connections) do
          local owner=connection.target.owner
          if connection.origin~=defines.wire_origin.script or private[owner.unit_number]~=owner then return nil end
        end
      end
    end
  end
  return private
end

-- "Leave it there" on the panel of stopped work: the step that stopped goes on without removing what cannot be
-- removed. Such an object stays in the World as it is and is listed to the player when the work is done.
local function left_in_place(id,reason)
  local job=storage.fabric_job
  -- Once left there, an object stays left for the rest of the job: a world edit checks its removals in one step
  -- and carries them out in a later one.
  if not (reason and job and (job.leave_at==job.index or (job.left and job.left[id]))) then return false end
  job.left=job.left or {}
  if not job.left[id] then job.left[id]=tostring(reason) end
  return true
end

local supports={['rail-ramp']=true,['rail-support']=true}
local elevated_rails={'elevated-straight-rail','elevated-half-diagonal-rail','elevated-curved-rail-a','elevated-curved-rail-b'}
-- An elevated rail that stays rests on this ramp or support: it cannot be taken away under it.
local function rests_on_kept(entity,leaving)
  for _,rail in ipairs(entity.surface.find_entities_filtered{area=entity.bounding_box,name=elevated_rails}) do
    if rail.valid and not leaving[rail.unit_number] then return true end
  end
  return false
end

local function removal_blocker(entity, allowed_wires, native, already_owned, instant, explicit)
  -- Vanilla roboports may be mined by the native network, which returns their
  -- stored robots and items. Instant removal cannot meet that contract.
  local native_rail = native and native_rail_pieces[entity.name]
  local native_stop = native and entity.name == 'train-stop'
  -- An infinity chest conjures its contents, so robots could never empty it: the robot plan removes it at once
  -- (RobotBuilder.request_removal), and nothing is lost with it. Refused, a Stitch of Provider block (mall) that
  -- deleted one stopped in robot mode (sim of Max's save, 2026-12-06).
  local native_infinity = native and entity.type == 'infinity-container'
  local native_policy = native and (native_removable[entity.type] or entity.name == 'roboport' or native_rail or native_stop or native_infinity)
  local instant_policy, instant_rail
  if instant then instant_policy, instant_rail = InstantRetirement.policy(entity) end
  if instant_rail and not entity.can_be_destroyed() then return 'Factorio cannot safely remove the rail' end
  -- Instant build without a saved retirement destroys the object directly. Any kind may go that Factorio lets go
  -- and that holds nothing: a list of kinds stopped a whole Stitch at the first storage tank (Max, 2026-11-29).
  local direct = not native and not instant
  if direct then
    if ground_rails[entity.name] and not entity.can_be_destroyed() then return 'a train occupies the rail' end
    local reason = InstantRetirement.reason(entity)
    if reason then return reason end
  end
  -- Named by the player in Discard or Stitch: any kind may go that Factorio lets go
  -- and that holds nothing (checked below).
  local named = explicit and entity.can_be_destroyed()
  if not (removable[entity.type] or native_policy or instant_policy or direct or named) then
    return 'its prototype has no verified Fabric deconstruction policy'
  end
  -- Removed directly, a ramp or support may go too when the rails resting on it go in the same step; that is
  -- checked against the whole removal (rests_on_kept) and they are destroyed first.
  local direct_support = direct and supports[entity.name]
  if not (entity.minable or ((instant_rail or native_rail or direct_support) and entity.minable_flag)) then
    return 'the game does not let it be taken away while something rests on it or it is locked'
  end
  if native_rail and not entity.can_be_destroyed() then return 'a train occupies the rail' end
  if (native_stop or ((instant or explicit or direct) and entity.name == 'train-stop'))
    and (entity.get_stopped_train() or #entity.get_train_stop_trains() > 0) then
    return 'a train is stopped or scheduled here'
  end
  if entity.to_be_deconstructed() and not already_owned then return 'waiting for deconstruction' end
  if instant then
    local reason = InstantRetirement.reason(entity)
    if reason then return reason end
  end
  -- An infinity chest conjures its contents; nothing is lost with it.
  if not native and not (instant and InstantRetirement.salvage(entity))
    and not (direct and entity.type=='infinity-container') then
    for index = 1, entity.get_max_inventory_index() do
      local inventory = entity.get_inventory(index)
      if inventory and not inventory.is_empty() then return 'its inventory still contains items' end
    end
  end
  if (entity.type == 'assembling-machine' or entity.type == 'furnace') and entity.get_fluid_count() > 0 then
    return 'it still contains fluid'
  end
  if not native and (entity.type == 'transport-belt' or entity.type == 'splitter' or entity.type == 'underground-belt') then
    for index = 1, entity.get_max_transport_line_index() do
      if #entity.get_transport_line(index) > 0 then return 'its belt still contains items' end
    end
  end
  if entity.type == 'assembling-machine' or entity.type == 'furnace' then
    if entity.crafting_progress > 0 then return 'it is crafting' end
  end
  local private=native and cybersyn_private_wires(entity)
  if (instant or not native) and entity.name=='cybersyn2-combinator' then
    local reason=InstantRetirement.cybersyn2_controller_reason(entity)
    if reason then return reason end
    private=cybersyn_private_wires(entity)
    if not private then return 'its private circuit children could not be verified' end
  end
  if instant and entity.name=='cybersyn-combinator' then
    local reason
    private,reason=InstantRetirement.legacy_private(entity)
    if reason then return reason end
  end
  if native and entity.name=='cybersyn2-combinator' and not private then
    return 'its private circuit children could not be verified'
  end
  for _, connector in pairs(entity.get_wire_connectors(false)) do
    for _, connection in ipairs(connector.connections) do
      local target = connection.target
      local signature = wire_key(world_key(entity), connector.wire_connector_id, world_key(target.owner), target.wire_connector_id)
      -- Ordinary same-force pole-to-pole copper is managed by Factorio's electric grid: a pole wires itself to the
      -- poles around it when it is built (a slot's substation to the Grid's pole), no template records that wire,
      -- and it goes with the pole however the pole is removed, by robots, by hand or by Instant build. Both
      -- neighbouring poles stay. Refusing it stopped every Instant removal of a slot that holds a substation.
      local copper = entity.type == 'electric-pole' and target.owner.type == 'electric-pole'
        and target.owner.force == entity.force and connector.wire_connector_id == defines.wire_connector_id.pole_copper
        and target.wire_connector_id == defines.wire_connector_id.pole_copper
      local internal=private and connection.origin==defines.wire_origin.script and private[target.owner.unit_number]==target.owner
      local allowed=allowed_wires and allowed_wires[signature]
      if instant and allowed then
        allowed=(allowed.a==connector and allowed.b==target) or (allowed.b==connector and allowed.a==target)
      end
      local authorized=copper or allowed
      if not internal and (connection.origin~=defines.wire_origin.player or not authorized) then
        return 'it has a connection outside this change'
      end
    end
  end
end

function M.check_native_body(entity)
  local reason=removal_blocker(entity,nil,true)
  assert(not reason,'Fabric kept '..world_key(entity)..' because '..tostring(reason))
end

-- Fold only acknowledged native effects into an observed cell before its
-- desired generation is superseded. Historic and foreign rows are distinct.
function M.fold_robot(cell,current,observed,sources,receipts,removals,builds,configured,accepted,owners)
  local known,entities,ids,serial={}, {}, {},0
  local exact_current={}
  for _,record in ipairs(current.entities) do
    local observation=observed[record.entity_number]
    if observation then exact_current[observation.unit]=record end
  end
  for _,record in ipairs(cell.baseline.entities) do
    local number=record.entity_number
    serial=math.max(serial,number)
    local observation=cell.observed[number]
    local removal=observation and removals[observation.unit]
    if removal and removal.mined_tick and not removal.entity.valid then
      cell.observed[number]=nil
    else
      local id=key(record,cell.center)
      local desired=accepted and accepted.settings[id]
      local live=observation and exact_current[observation.unit]
      if configured and configured[id] and desired and live and D.signature(live)==D.signature(desired) then
        record=S.copy(desired)
        record.entity_number=number
      end
      entities[#entities+1]=record
      known[id]=true
      ids[number]=true
    end
  end
  for _,record in ipairs(current.entities) do
    local id=key(record,cell.center)
    local body=receipts[id]
    local birth=builds[id]
    if birth and not birth.obsolete and body and body==sources[record.entity_number] and observed[record.entity_number] and not known[id] then
      serial=serial+1
      local authored=S.copy(birth.spec)
      authored.entity_number=serial
      authored.position=S.copy(record.position)
      entities[#entities+1]=authored
      cell.observed[serial]=observed[record.entity_number]
      local owner_key=record.name..'@'..D.key(record)
      cell.owners=cell.owners or {}
      cell.owners[owner_key]=(owners and owners[id]) or birth.owner or cell.owners[owner_key]
      known[id]=true
    end
  end
  local wires={}
  for _,wire in ipairs(cell.baseline.wires or {}) do
    if ids[wire[1]] and ids[wire[3]] then wires[#wires+1]=wire end
  end
  cell.baseline.entities,cell.baseline.wires=entities,wires
end

function M.forget_mined_robot_unit(cell,unit)
  if not (cell.baseline and cell.observed) then return end
  local number
  for candidate,observation in pairs(cell.observed) do
    if observation.unit==unit then number=candidate;break end
  end
  if not number then return end
  local retained={}
  for _,entity in ipairs(cell.baseline.entities) do
    if entity.entity_number~=number then retained[#retained+1]=entity end
  end
  local wires={}
  for _,wire in ipairs(cell.baseline.wires or {}) do
    if wire[1]~=number and wire[3]~=number then wires[#wires+1]=wire end
  end
  cell.baseline.entities,cell.baseline.wires=retained,wires
  cell.observed[number]=nil
end

function M.removal_reason(entity)
  return removal_blocker(entity,nil,nil,nil,nil,true)
end

function M.require_safe_removal(entity)
  local reason = removal_blocker(entity,nil,nil,nil,nil,true)
  assert(not reason, 'Fabric kept ' .. world_key(entity) .. ' because ' .. tostring(reason))
end

local function plan_outer_removals(receipts,removed,force,would_transfer,native,owns_removal,instant)
  local ids,targets={},{}
  for id in pairs(removed) do ids[#ids+1]=id end
  table.sort(ids)
  for _,id in ipairs(ids) do
    local entity=receipts[id]
    if entity and entity.valid and entity.force==force and world_key(entity)==id and not would_transfer(id,entity) then
      local reason=removal_blocker(entity,nil,native,owns_removal and owns_removal(entity),instant)
      if not left_in_place(id,reason) then
        assert(not reason,'Fabric kept '..id..' because '..tostring(reason))
        targets[id]=entity
      end
    end
  end
  return ids,targets
end

function M.check_outer_removals(receipts,removed,force,would_transfer,native)
  plan_outer_removals(receipts,removed,force,would_transfer,native)
end

function M.remove_outer(receipts,removed,force,would_transfer,transfer,request,owns_removal)
  local ids,targets=plan_outer_removals(receipts,removed,force,would_transfer,request~=nil,owns_removal)
  for _,id in ipairs(ids) do
    local target=targets[id]
    if target and request then
      request(id,target)
    else
      if target then
        assert(target.destroy{raise_destroy=true},'Fabric could not remove '..id)
      else
        local entity=receipts[id]
        if entity and entity.valid and entity.force==force and world_key(entity)==id then transfer(id,entity) end
      end
      receipts[id]=nil
    end
  end
end

function M.transferred(entity, receipts)
  return receipts and receipts[world_key(entity)]==entity
end

local function matching(before, after)
  return before and after and before.id == after.id and before.unit == after.unit
end

local function current_owners(cell, current, observed, sources)
  local old = {}
  for _, entity in ipairs(cell.baseline.entities) do old[key(entity, cell.center)] = entity end
  local owned = {}
  for _, entity in ipairs(current.entities) do
    local id = key(entity, cell.center)
    local baseline = old[id]
    if baseline and matching(cell.observed[baseline.entity_number], observed[entity.entity_number]) then
      owned[id] = {record = entity, entity = sources[entity.entity_number], baseline = baseline}
    end
  end
  return owned
end

local function default_tank_temperature(behavior)
  local signal=behavior and behavior.temperature_signal
  return signal and signal.name=='signal-T' and signal.type=='virtual'
    and next(behavior)=='temperature_signal' and not next(behavior,'temperature_signal')
end

local function matches_instant_authored(cell,record,target,id,previous)
  -- Older synchronous captures could bind exact entities before Things
  -- published controller tags or the tank's temperature signal was visible.
  local missing_settings=(record.name=='cybersyn2-combinator' and not target.baseline.tags and record.tags)
    or (record.name=='storage-tank' and not target.baseline.control_behavior and default_tank_temperature(record.control_behavior))
  if not (missing_settings and previous) then return false end
  local reference=(cell.owners or {})[record.name..'@'..D.key(record)]
  local expected
  if reference then
    for _,part in ipairs(previous) do
      if part.ref==reference then
        for _,authored in ipairs(part.snapshot.entities) do
          if key(authored,part.center)==id then
            if expected then return false end
            expected=authored
          end
        end
      end
    end
  end
  return expected and D.signature(record)==D.signature(expected)
end

local function plan_removal(cell,plan,current,observed,sources,native,owns_removal,instant,previous)
  local owned = current_owners(cell, current, observed, sources)
  local wires, allowed_wires = {}, {}
  local signatures = {}
  for signature in pairs(plan.removed_links) do signatures[#signatures + 1] = signature end
  table.sort(signatures)
  for _, signature in ipairs(signatures) do
    local wire = plan.removed_links[signature]
    local a, b = owned[wire[1]], owned[wire[3]]
    if a and b then
      local ac, bc = a.entity.get_wire_connector(wire[2], false), b.entity.get_wire_connector(wire[4], false)
      if ac and bc and ac.is_connected_to(bc) then
        local connection={a=ac,b=bc}
        wires[#wires+1]=connection
        allowed_wires[signature]=instant and connection or true
      end
    end
  end
  local removals = {}
  for _, record in ipairs(current.entities) do
    local id = key(record, cell.center)
    local target = plan.removals[id] and owned[id]
    -- A moved, replaced, or locally modified entity remains an override.
    local signature=target and D.signature(record)
    if target and (signature==D.signature(target.baseline)
      or (instant and matches_instant_authored(cell,record,target,id,previous))) then
      -- Without an owner record the object may not be Fabric's to take: it stays, and the stop offers "Leave it there".
      local reason = not (cell.owners or {})[record.name .. '@' .. D.key(record)] and 'no record shows which template built it'
        or removal_blocker(target.entity,allowed_wires,native,owns_removal and owns_removal(target.entity),instant)
      if not left_in_place(id,reason) then
        assert(not reason, 'Fabric kept ' .. id .. ' because ' .. tostring(reason) .. '.')
        local removal={id=id,entity=target.entity}
        if instant then
          removal.allowed_wires=allowed_wires
          removal.cell=cell.id
          removal.signature=signature
          removal.observation=observed[record.entity_number]
        end
        removals[#removals+1]=removal
      end
    end
  end
  if not native and not instant then
    -- Destroyed directly: rails first, then what they rest on, and never a ramp or support under a rail that stays.
    local leaving={}
    for _,removal in ipairs(removals) do if removal.entity.unit_number then leaving[removal.entity.unit_number]=true end end
    local kept={}
    for _,removal in ipairs(removals) do
      if supports[removal.entity.name] and not removal.entity.minable and rests_on_kept(removal.entity,leaving) then
        local reason='an elevated rail that stays rests on it'
        if not left_in_place(removal.id,reason) then
          error('Fabric kept '..removal.id..' because '..reason..'.')
        end
      else kept[#kept+1]=removal end
    end
    removals={}
    for _,removal in ipairs(kept) do if not supports[removal.entity.name] then removals[#removals+1]=removal end end
    for _,removal in ipairs(kept) do if supports[removal.entity.name] then removals[#removals+1]=removal end end
  end
  return wires,removals
end

function M.check_removals(cell,plan,current,observed,sources,native,owns_removal)
  plan_removal(cell,plan,current,observed,sources,native,owns_removal)
end

function M.remove(cell,plan,current,observed,sources,request,owns_removal)
  -- Without robots the caller passes false, not nil: judge the removal as the preflight did.
  local wires,removals=plan_removal(cell,plan,current,observed,sources,request and true or false,owns_removal)
  if not request then
    for _,wire in ipairs(wires) do
      assert(wire.a.disconnect_from(wire.b),'Fabric could not disconnect an authored wire')
    end
  end
  for _, removal in ipairs(removals) do
    if request then
      request(removal.id,removal.entity)
    else
      assert(removal.entity.destroy{raise_destroy = true}, 'Fabric could not remove ' .. removal.id)
    end
  end
end

function M.plan_instant_outer(retirement,receipts,removed,force,would_transfer)
  local ids,targets=plan_outer_removals(receipts,removed,force,would_transfer,false,nil,true)
  for _,id in ipairs(ids) do
    if targets[id] then InstantRetirement.add(retirement,{id=id,entity=targets[id]}) end
  end
  return ids
end

function M.plan_instant_cell(retirement,cell,plan,current,observed,sources,previous)
  local wires,removals=plan_removal(cell,plan,current,observed,sources,false,nil,true,previous)
  for _,wire in ipairs(wires) do retirement.wires[#retirement.wires+1]=wire end
  for _,removal in ipairs(removals) do InstantRetirement.add(retirement,removal) end
end

function M.check_instant_observations(retirement,cells,force)
  local captures={}
  for index=retirement.cursor,#retirement.entries do
    local entry=retirement.entries[index]
    if entry.cell then
      local cell=assert(cells[entry.cell],'The retirement instance is missing.')
      if not captures[cell.id] then
        local snapshot,observed,sources=S.capture(retirement.surface,force,cell.bounds,cell.center)
        local units={}
        for _,record in ipairs(snapshot.entities) do
          local observation=observed[record.entity_number]
          if observation then
            units[observation.unit]={entity=sources[record.entity_number],record=record,observation=observation}
          end
        end
        captures[cell.id]=units
      end
      local live=captures[cell.id][entry.unit]
      assert(live and live.entity==entry.entity and (retirement.started or (matching(live.observation,entry.observation)
        and D.signature(live.record)==entry.signature)),'Fabric kept the changed retirement target '..entry.id)
    end
  end
end

function M.execute_instant_retirement(retirement,force)
  InstantRetirement.execute(retirement,force,world_key,removal_blocker)
end

function M.copy_settings(target, source)
  local removed = target.copy_settings(source)
  for _, stack in ipairs(removed or {}) do
    target.surface.spill_item_stack{position = target.position, stack = stack, allow_belts = false}
  end
  -- Mods built on the Things library (Cybersyn 2 combinators) keep an object's settings in their own store, which
  -- the game's copy does not carry. Hand them over through the library, so the object really has the new settings.
  if remote.interfaces['things-tags-v1'] then
    local ok, err, tags = pcall(remote.call, 'things-tags-v1', 'get_tags', source)
    if ok and not err and tags then pcall(remote.call, 'things-tags-v1', 'set_tags', target, tags) end
  end
end

local function plan_settings(cell,plan,current,observed,sources,staging)
  local owned=current_owners(cell,current,observed,sources)
  local ids,settings={},{}
  for id in pairs(plan.settings) do ids[#ids+1]=id end
  table.sort(ids)
  for _,id in ipairs(ids) do
    local target,desired=owned[id],plan.settings[id]
    if target and D.signature(target.record)==D.signature(target.baseline) then
      local source=staging[desired.entity_number]
      assert(source and source.valid and source.type~='entity-ghost','Fabric could not prepare settings for '..id)
      settings[#settings+1]={id=id,target=target.entity,source=source}
    end
  end
  return settings
end

function M.check_configuration(cell,plan,current,observed,sources,staging)
  plan_settings(cell,plan,current,observed,sources,staging)
end

function M.configure(cell,plan,current,observed,sources,staging,surface,progress)
  for _,settings in ipairs(plan_settings(cell,plan,current,observed,sources,staging)) do
    M.copy_settings(settings.target,settings.source)
    progress[settings.id]=true
  end
  local tiles = {}
  for _, change in ipairs(plan.tiles) do
    local position = (change.after or change.before).position
    position = {x = position.x + cell.center.x, y = position.y + cell.center.y}
    if surface.get_tile(position).name == (change.before and change.before.name or 'refined-concrete') then
      tiles[#tiles + 1] = {name = change.after and change.after.name or 'refined-concrete', position = position}
    end
  end
  if #tiles > 0 then surface.set_tiles(tiles, false, false, true, false) end
end

function M.confirm(cell,plan,current,observed,sources,receipts,settings_applied,native)
  local baseline = cell.baseline
  local known, last_id, retained = {}, 0, {}
  -- A part that was left out stands for no object in the baseline; planned again, it is replaced by what is built.
  local replanned = {}
  for _, part in ipairs(plan.parts) do
    for _, entity in ipairs(part.snapshot.entities) do replanned[key(entity, part.center)] = true end
  end
  local function gone(entity, id)
    return plan.removals[id] or (replanned[id] and not cell.observed[entity.entity_number])
  end
  for _, entity in ipairs(baseline.entities) do
    local id = key(entity, cell.center)
    if not gone(entity, id) then
      known[id] = entity.entity_number
      local desired = plan.settings[id]
      if desired then
        local authored = S.copy(desired)
        authored.entity_number = entity.entity_number
        retained[#retained + 1] = authored
      else
        retained[#retained + 1] = entity
      end
    end
    last_id = math.max(last_id, entity.entity_number)
  end

  local left_out = M.left_out(cell.id)
  local expected, expected_count, planned, missing = {}, 0, {}, {}
  local wanted = {}
  for _,part in ipairs(plan.parts) do
    for _,entity in ipairs(part.snapshot.entities) do
      local id = key(entity, part.center)
      assert(not planned[id], 'Fabric placement plan repeats ' .. id)
      planned[id] = true
      expected_count = expected_count + 1
      if left_out[id] then missing[#missing + 1] = id else expected[id] = true end
      wanted[id] = entity
    end
  end
  assert(expected_count == plan.count, 'Fabric placement plan has an inconsistent entity count')
  expected_count = expected_count - #missing

  local indexes, owned, additions = {}, {}, {}
  local confirmed, confirmed_units, confirmed_count = {}, {}, 0
  for _, entity in ipairs(current.entities) do
    local id = key(entity, cell.center)
    local index = known[id]
    local before = index and cell.observed[index]
    local after = observed[entity.entity_number]
    local real = sources[entity.entity_number]
    local matches_baseline = matching(before, after)
    local has_receipt = expected[id] and after and real and real.valid and receipts[id] == real
    if has_receipt and (not matches_baseline or native) then
      -- Another edit can fold a received native body into this cell before
      -- its saved scope confirms. Its live receipt still proves the placement.
      local unit = after.unit or after.id
      assert(unit and not confirmed[id] and not confirmed_units[unit],
        'Fabric received ambiguous placement evidence for ' .. id)
      confirmed[id], confirmed_units[unit] = true, true
      confirmed_count = confirmed_count + 1
    end
    if matches_baseline then
      -- The cell's record of applied settings is shared by every open plan of the cell; only this plan's count here.
      if settings_applied and settings_applied[id] and plan.settings[id] then
        assert(D.signature(entity) == D.signature(plan.settings[id]), 'Fabric could not confirm settings for ' .. id)
      end
      owned[id] = real
      indexes[id] = index
    elseif has_receipt then
      assert(not index and after, 'Fabric could not confirm ownership of ' .. id)
      last_id = last_id + 1
      -- What this place should hold is what the template says, not what stood there in the moment after the
      -- paste: the game writes a wired tank's circuit setting once its wire is connected, and other mods write
      -- their tags a tick later. Recording the bare capture listed those as changes nobody made.
      local copy = S.copy(wanted[id] or entity)
      copy.entity_number = last_id
      copy.position = S.copy(entity.position)
      additions[#additions + 1] = {entity = copy, observed = after}
      owned[id], indexes[id] = real, last_id
    elseif native and not planned[id] and not index and after and real and real.valid and receipts[id] == real then
      -- Built by this robot plan, and a later reference has since taken its ground in the composition: it is
      -- still the instance's own, by Fabric's own record, never "Placed by hand". The next render replaces it.
      last_id = last_id + 1
      local copy = S.copy(entity)
      copy.entity_number = last_id
      additions[#additions + 1] = {entity = copy, observed = after}
      owned[id], indexes[id] = real, last_id
    end
  end
  assert(confirmed_count == expected_count, 'Fabric could not confirm every placed entity')

  if native then
    local removed={}
    for signature in pairs(plan.removed_links) do removed[#removed+1]=signature end
    table.sort(removed)
    for _,signature in ipairs(removed) do
      local wire=plan.removed_links[signature]
      local a,b=owned[wire[1]],owned[wire[3]]
      if a and b then
        local ac,bc=a.get_wire_connector(wire[2],false),b.get_wire_connector(wire[4],false)
        if ac and bc and ac.is_connected_to(bc) then
          assert(ac.disconnect_from(bc),'Fabric could not disconnect an authored wire')
        end
      end
    end
  end

  local added_wires = {}
  local signatures = {}
  for signature in pairs(plan.links) do signatures[#signatures + 1] = signature end
  table.sort(signatures)
  for _, signature in ipairs(signatures) do
    local wire = plan.links[signature]
    local a, b = owned[wire[1]], owned[wire[3]]
    -- A deliberate local deletion or replacement retains priority over an
    -- authored addition. An unrelated body at that position stays untouched.
    if a and b then
      local ac, bc = a.get_wire_connector(wire[2], true), b.get_wire_connector(wire[4], true)
      assert(ac and bc, 'Fabric could not find an authored wire connector')
      assert(ac.is_connected_to(bc) or ac.connect_to(bc, false), 'Fabric could not connect an authored wire')
      added_wires[#added_wires + 1] = {indexes[wire[1]], wire[2], indexes[wire[3]], wire[4]}
    end
  end

  local keys = {}
  for _, entity in ipairs(baseline.entities) do
    local id = key(entity, cell.center)
    if not gone(entity, id) then
      keys[entity.entity_number] = id
    else
      cell.observed[entity.entity_number] = nil
    end
  end
  local previous_wires = links(baseline, keys)
  local wires = {}
  for signature, wire in pairs(previous_wires) do
    if not plan.removed_links[signature] then
      wires[#wires + 1] = {known[wire[1]], wire[2], known[wire[3]], wire[4]}
    end
  end
  for _, wire in ipairs(added_wires) do wires[#wires + 1] = wire end
  for _, record in ipairs(additions) do
    retained[#retained + 1] = record.entity
    cell.observed[record.entity.entity_number] = record.observed
  end
  -- What was left out belongs to what this place should hold, but no object of the cell stands for it: the
  -- instance then lists it as a local difference, and Fabric never treats what stands there as its own.
  table.sort(missing)
  for _, id in ipairs(missing) do
    if not known[id] then
      last_id = last_id + 1
      local copy = S.copy(left_out[id].spec)
      copy.entity_number = last_id
      copy.position = {x = copy.position.x - cell.center.x, y = copy.position.y - cell.center.y}
      retained[#retained + 1] = copy
      cell.observed[last_id] = nil
      cell.left_out = cell.left_out or {}
      cell.left_out[id] = left_out[id].cause
    end
  end
  if #plan.tiles > 0 then
    local tiles = {}
    for _, tile in ipairs(baseline.tiles) do tiles[D.key(tile)] = tile end
    for _, change in ipairs(plan.tiles) do
      tiles[D.key(change.after or change.before)] = change.after
    end
    local sorted = {}
    for id in pairs(tiles) do sorted[#sorted + 1] = id end
    table.sort(sorted)
    baseline.tiles = {}
    for _, id in ipairs(sorted) do baseline.tiles[#baseline.tiles + 1] = tiles[id] end
  end
  baseline.entities, baseline.wires = retained, wires
end

return M
