-- Unlink drops Fabric's records without issuing any engine build or removal.
local S = require('__fabric-ui-playground__/snapshots')
local D = require('__fabric-ui-playground__/diff')
local M = {}

local function site(entity, center)
  return (entity.position.x + center.x) .. ',' .. (entity.position.y + center.y)
end

local function remaining_wires(snapshot, removed)
  local wires = {}
  for _, wire in ipairs(snapshot.wires or {}) do
    if not removed[wire[1]] and not removed[wire[3]] then wires[#wires + 1] = wire end
  end
  return wires
end

local function check_footprint(cell, ref, layers)
  for _, layer in ipairs(layers) do
    local snapshot = S.transform(layer.snapshot, ref)
    assert(#(snapshot.tiles or {}) == 0, 'Unlink requires individually owned pieces; this reference has authored tiles')
    if #(snapshot.entities or {}) > 0 then
      local footprint = S.shift_bounds(S.bounds(snapshot), cell.center)
      assert(footprint.left_top.x >= cell.bounds.left_top.x and footprint.left_top.y >= cell.bounds.left_top.y
        and footprint.right_bottom.x <= cell.bounds.right_bottom.x and footprint.right_bottom.y <= cell.bounds.right_bottom.y,
        'Unlink requires a reference wholly inside its Fabric instance')
    end
  end
end

local function assert_exclusive(db, cell, ref, entity)
  for _, other in pairs(db.cells) do
    if other ~= cell then
      assert(not S.inside(entity.position, other.bounds), 'Unlink cannot drop a piece in another Fabric instance')
    end
    for id, group in pairs(other.groups or {}) do
      if other ~= cell or id ~= ref.id then
        for _, existing in ipairs(group.entities or {}) do
          assert(existing ~= entity, 'Unlink cannot drop a shared piece')
        end
      end
    end
  end
  for _, existing in pairs(db.world_outer_receipts or {}) do
    assert(existing ~= entity, 'Unlink cannot drop a piece owned by an outer placement')
  end
end

function M.plan(db, cell, ref, force, layers)
  local generation = db.world_generations and db.world_generations[cell.id]
  assert(generation and db.world_cell_cache_v2 and db.world_cell_cache_v2[cell.id]
    and cell.baseline and cell.observed and cell.owners and cell.groups,
    'Rebuild this Fabric instance before unlinking')
  check_footprint(cell, ref, layers)

  local authored, remaining = {}, {}
  for _, part in ipairs(generation) do
    if part.ref == ref.id then
      for _, entity in ipairs(part.snapshot.entities or {}) do
        authored[site(entity, part.center)] = true
      end
    else
      remaining[#remaining + 1] = part
    end
  end
  for _, part in ipairs(remaining) do
    for _, entity in ipairs(part.snapshot.entities or {}) do
      assert(not authored[site(entity, part.center)], 'Unlink cannot drop a position shared with another placement')
    end
  end

  local group = assert(cell.groups[ref.id], 'Rebuild this Fabric instance before unlinking')
  local grouped = {}
  for _, entity in ipairs(group.entities or {}) do
    if entity.valid and entity.unit_number then grouped[entity.unit_number] = entity end
  end
  local baseline, removed, units, count = {}, {}, {}, 0
  local owners, observed = S.copy(cell.owners), S.copy(cell.observed)
  for _, piece in ipairs(cell.baseline.entities or {}) do
    local key = piece.name .. '@' .. D.key(piece)
    if owners[key] == ref.id then
      local position = site(piece, cell.center)
      local claim = cell.observed[piece.entity_number]
      local actual = S.find(db.world_surface, piece, cell.center)
      local now = actual and actual.force == force and S.observe(actual)
      assert(authored[position] and claim and now and now.unit == claim.unit and now.id == claim.id
        and grouped[now.unit] == actual, 'an object of this placement was removed or replaced by hand; discard or stitch that patch first')
      assert_exclusive(db, cell, ref, actual)
      units[now.unit] = actual
      grouped[now.unit] = nil
      authored[position] = nil
      removed[piece.entity_number] = true
      observed[piece.entity_number] = nil
      owners[key] = nil
      count = count + 1
    else
      baseline[#baseline + 1] = piece
    end
  end
  assert(not next(authored) and not next(grouped), 'Unlink cannot verify every piece of this reference')
  for _, change in ipairs(ref.patches or {}) do
    local after = change.after_observation
    -- An object added by hand was never part of the reference; it simply stays where it is.
    assert(change.kind == 'Added' or (change.kind == 'Changed' and after and units[after.unit]),
      'Unlink cannot tell which object a removal recorded for this placement belongs to; discard or stitch that patch first')
  end

  return {
    entities = baseline, wires = remaining_wires(cell.baseline, removed), observed = observed, owners = owners,
    units = units, count = count, generation = remaining, signature = helpers.table_to_json(remaining),
  }
end

function M.apply(db, cell, ref, plan)
  cell.baseline.entities = plan.entities
  cell.baseline.wires = plan.wires
  cell.observed = plan.observed
  cell.owners = plan.owners
  cell.groups[ref.id] = nil
  cell.unlinked_units = cell.unlinked_units or {}
  for unit, entity in pairs(plan.units) do cell.unlinked_units[unit] = entity end
  for index, item in ipairs(cell.items) do
    if item == ref then table.remove(cell.items, index); break end
  end
  db.world_generations[cell.id] = plan.generation
  db.world_cell_cache_v2[cell.id] = plan.signature
end

function M.is_unlinked(units, entity)
  return units and entity and entity.valid and units[entity.unit_number] == entity
end

-- Preserve the boundary when ordinary patch scanning sees the detached body.
function M.exclude_unlinked(snapshot, observed, sources, units)
  if not units then return end
  for unit, entity in pairs(units) do
    if not entity.valid then units[unit] = nil end
  end
  local kept, removed = {}, {}
  for _, piece in ipairs(snapshot.entities or {}) do
    local number = piece.entity_number
    local entity = sources[number]
    if M.is_unlinked(units, entity) then
      removed[number] = true
      if observed then observed[number] = nil end
    else
      kept[#kept + 1] = piece
    end
  end
  snapshot.entities, snapshot.wires = kept, remaining_wires(snapshot, removed)
end

return M
