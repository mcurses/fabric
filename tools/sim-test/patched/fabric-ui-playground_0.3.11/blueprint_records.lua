-- Opt-in binding to an existing writable record in the save's blueprint shelf.
-- The marker survives renames. Copies of a marker are ambiguous and freeze it.
local S = require('__fabric-ui-playground__/snapshots')
local M = {}
local marker = '[Fabric template '
local metadata = '[Fabric metadata v1 '
local shelved = 'Game blueprint record'

local function writable(record)
  return record.valid and record.type == 'blueprint' and record.valid_for_write and not record.is_preview
end

local function description(record)
  return record.blueprint_description or ''
end

local function token_present(record, token)
  for line in description(record):gmatch('[^\n]+') do
    if line == marker .. token .. ']' then return true end
  end
  return false
end

local function select_record(matches, missing)
  local selected
  local function visit(records)
    for _, record in pairs(records) do
      if record.valid and record.type == 'blueprint-book' then
        visit(record.contents)
      elseif writable(record) and matches(record) then
        assert(not selected, shelved .. ' is ambiguous')
        selected = record
      end
    end
  end
  visit(game.blueprints)
  return assert(selected, missing or (shelved .. ' is missing'))
end

local function resolve(binding)
  return select_record(function(record) return token_present(record, binding.token) end,
    'The bound Game blueprint is unavailable; its published version is frozen')
end

local function read(record)
  if not record.is_blueprint_setup() then return S.empty() end
  local snapshot = assert(S.decode(record.export_record()), 'Could not read the Game blueprint')
  snapshot.label, snapshot.description, snapshot.icons = nil, nil, nil
  snapshot['snap-to-grid'], snapshot['absolute-snapping'], snapshot['position-relative-to-grid'] = nil, nil, nil
  snapshot.entities = snapshot.entities or {}
  snapshot.tiles = snapshot.tiles or {}
  return snapshot
end

-- Why a label cannot be bound now, in the player's words, or nil: known before the click, so the button says it.
function M.label_problem(title)
  if type(title) ~= 'string' or not title:match('%S') then return 'Type the label of a blueprint in the Game library first.' end
  local ok, err = pcall(select_record, function(candidate) return candidate.label == title end)
  if ok then return nil end
  if tostring(err):find('ambiguous', 1, true) then
    return 'Several blueprints in the Game library are labelled "' .. title .. '". Give the one to bind a label of its own.'
  end
  return 'No blueprint in the Game library is labelled "' .. title .. '" (the label must match exactly, and the blueprint must not be read-only).'
end

-- Why the bound blueprint cannot be read now, or nil.
function M.refresh_problem(template)
  if not template.library_binding then return 'This template is not bound to a Game blueprint.' end
  local ok = pcall(resolve, template.library_binding)
  if ok then return nil end
  return 'The bound Game blueprint is no longer in the Game library, or is there more than once; the stored version stays as it is.'
end

function M.prepare(title)
  assert(type(title) == 'string' and #title > 0, 'Game blueprint label required')
  local record = select_record(function(candidate) return candidate.label == title end)
  return record.export_record()
end

-- Conversion through LuaItemStack keeps Factorio's per-entity wire fields and
-- cooperative blueprint tags intact when writing a LuaRecord.
local function replace(record, snapshot, new_description, signature)
  local entities = record.get_blueprint_entities() or {}
  local tiles = record.get_blueprint_tiles() or {}
  local old_description = description(record)
  local inv, stack = S.stack(snapshot)
  local ok, err = pcall(function()
    record.set_blueprint_entities(stack.get_blueprint_entities() or {}, false)
    record.set_blueprint_tiles(stack.get_blueprint_tiles() or {})
    record.blueprint_description = new_description
    assert(signature(read(record)) == signature(snapshot), 'Game blueprint did not round-trip the published content')
  end)
  inv.destroy()
  if ok then return end
  record.set_blueprint_entities(entities, false)
  record.set_blueprint_tiles(tiles)
  record.blueprint_description = old_description
  error(err)
end

local function document(record, binding, template, references, version)
  local lines = {}
  for line in (description(record) .. '\n'):gmatch('(.-)\n') do
    if line:sub(1, #marker) ~= marker and line:sub(1, #metadata) ~= metadata then
      lines[#lines+1] = line
    end
  end
  if #lines == 1 and lines[1] == '' then lines = {} end
  lines[#lines+1] = marker .. binding.token .. ']'
  local plain_refs = {}
  for i, reference in ipairs(references) do
    plain_refs[i] = {
      id = reference.id, template_id = reference.template_id, x = reference.x,
      y = reference.y, direction = reference.direction, preview_only = reference.preview_only,
      flip_horizontal = reference.flip_horizontal, flip_vertical = reference.flip_vertical,
      slot_assignments = reference.slot_assignments,
    }
  end
  lines[#lines+1] = metadata .. helpers.encode_string(helpers.table_to_json{
    version = version, references = plain_refs, slot_definitions = template.slot_definitions,
    slot_eligible = template.slot_eligible, slot_anchor = template.slot_anchor,
  }) .. ']'
  return table.concat(lines, '\n')
end

function M.bind(template, title, expected_export, signature)
  assert(not template.library_binding, 'Template already has a Game blueprint record')
  local record = select_record(function(candidate) return candidate.label == title end)
  assert(record.export_record() == expected_export, 'Game blueprint changed since the command was queued')
  for line in description(record):gmatch('[^\n]+') do
    assert(line:sub(1, #marker) ~= marker, 'Game blueprint is already bound')
  end
  local snapshot = read(record)
  local binding = {token = tostring(template.id), signature = signature(snapshot)}
  return snapshot, record, binding
end

function M.accept(template, snapshot, record, binding, references, version, signature)
  record.blueprint_description = document(record, binding, template, references, version)
  binding.signature = signature(snapshot)
  template.library_binding = binding
  if record.label and #record.label > 0 then template.name = record.label end
end

function M.refresh(template)
  local binding = assert(template.library_binding, 'Template has no Game blueprint record')
  local record = resolve(binding)
  return read(record), record, binding
end

function M.write(template, snapshot, references, version, signature)
  local binding = template.library_binding
  if not binding then return end
  local record = resolve(binding)
  local existing = read(record)
  assert(signature(existing) == binding.signature, 'Game blueprint changed externally; refresh it before publishing')
  local new_description = document(record, binding, template, references, version)
  if signature(existing) ~= signature(snapshot) then
    replace(record, snapshot, new_description, signature)
  else
    record.blueprint_description = new_description
  end
  binding.signature = signature(snapshot)
  if record.label and #record.label > 0 then template.name = record.label end
end

return M
