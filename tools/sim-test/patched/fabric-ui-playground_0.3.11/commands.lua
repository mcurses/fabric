local slots = require('__fabric-ui-playground__/slot_commands')
local instances = require('__fabric-ui-playground__/instance_commands')
local jobs = require('__fabric-ui-playground__/jobs')
local runtime = require('__fabric-ui-playground__/runtime')
local templates = require('__fabric-ui-playground__/template_commands')
local placement = require('__fabric-ui-playground__/placement')
local snapshots = require('__fabric-ui-playground__/snapshots')
local M = {}

local function positive_id(value)
  return type(value) == 'number' and value > 0 and value % 1 == 0
end

local function coordinate(value)
  return type(value) == 'number' and value == value and math.abs(value) < 1000000
end

local function placement_target(command)
  local db = assert(runtime.store(), 'Fabric workspace is unavailable')
  local cell = assert(db.cells[command.cell_id], 'Unknown Fabric instance')
  local template = assert(runtime.template(command.template_id), 'Unknown template')
  assert(command.expected_version == nil or template.version == command.expected_version,
    'Template version changed; command is stale')
  assert(snapshots.inside(command.position, cell.bounds), 'The placement anchor is outside its Fabric instance')
  local allowed, reason = placement.check_transform(command.template_id, command)
  assert(allowed, reason)
  runtime.validate_build_template(command.template_id)
  return cell, template
end

local function prepare(command)
  if command.action == 'slot_apply' then return slots.prepare(command) end
  if templates.supports(command.action) then return templates.prepare(command) end
  if instances.supports(command.action) then return instances.prepare(command) end
  if command.action == 'rebuild_instance' then return {action = command.action} end
  if command.action == 'create_instance' or command.action == 'place_template' then
    local p = command.position
    assert(type(p) == 'table' and coordinate(p.x) and coordinate(p.y), 'An explicit map position is required')
    local payload = {action = command.action, position = {x = p.x, y = p.y}}
    if command.action == 'place_template' then
      assert(positive_id(command.cell_id) and positive_id(command.template_id), 'Instance and template IDs are required')
      local _, template = placement_target(command)
      payload.cell_id = command.cell_id
      payload.template_id = command.template_id
      payload.direction = command.direction or 0
      payload.flip_horizontal = command.flip_horizontal
      payload.flip_vertical = command.flip_vertical
      payload.expected_version = template.version
    end
    return payload
  end
  error('Unsupported Fabric command')
end

local function request_key(player_index, request_id)
  assert(type(player_index) == 'number' and player_index >= 1 and player_index % 1 == 0, 'Invalid player index')
  assert(type(request_id) == 'string' and #request_id > 0 and #request_id <= 128, 'Invalid request ID')
  return player_index .. '/' .. request_id
end

function M.submit(player_index, request_id, command)
  local key = request_key(player_index, request_id)
  assert(type(command) == 'table' and type(command.action) == 'string', 'Fabric command required')
  local player = assert(game.get_player(player_index), 'Unknown player')
  assert(storage.players and storage.players[player_index] and storage.players[player_index].snapshot_schema,
    'Player has no initialized Fabric workspace')
  local db = runtime.store()
  assert(not db.attached or player.force.index == db.force_index, 'Your force does not own this Fabric workspace')
  storage.fabric_requests = storage.fabric_requests or {}
  local previous = storage.fabric_requests[key]
  if previous then return M.status(player_index, request_id) end
  local payload = prepare(command)
  if not jobs.start_command(player, payload) then return {status = 'busy'} end
  storage.fabric_job.request_key = key
  storage.fabric_requests[key] = {action = payload.action, started = game.tick}
  return M.status(player_index, request_id)
end

function M.place(player, command)
  local cell = placement_target(command)
  return runtime.add_reference(player, {workspace = 'world', camera_area = cell},
    command.template_id, command.position, command)
end

function M.retry(player_index, request_id)
  local key = request_key(player_index, request_id)
  local job = storage.fabric_job
  if job and job.request_key == key and job.error and not job.command_failed then
    runtime.retry_robot_requests(job)
    job.error = nil
  end
  return M.status(player_index, request_id)
end

function M.retry_construction(player_index, cell_id)
  local player = assert(game.get_player(player_index), 'Unknown player')
  local db = assert(runtime.store(), 'Fabric workspace is unavailable')
  assert(storage.players and storage.players[player_index] and storage.players[player_index].snapshot_schema,
    'Player has no initialized Fabric workspace')
  assert(not db.attached or player.force.index == db.force_index, 'Your force does not own this Fabric workspace')
  assert(cell_id == nil or cell_id == 0 or positive_id(cell_id) and db.cells[cell_id], 'Unknown Fabric instance')
  if storage.fabric_job then return {status = 'busy'} end
  return {status = 'accepted', requeued = runtime.retry_background_construction(cell_id)}
end

function M.dismiss_failed_command()
  local job = storage.fabric_job
  if not (job and job.error and job.command_failed) then return false end
  if job.request_key then
    local record = storage.fabric_requests[job.request_key]
    record.finished = game.tick
    record.error = job.error
  end
  storage.fabric_job = nil
  return true
end

function M.complete(job)
  if job.request_key then
    local record = storage.fabric_requests[job.request_key]
    record.finished = game.tick
    record.result = job.result
    if job.build_mode == 'robots' then record.phase = 'plan_applied' end
  end
end

function M.status(player_index, request_id)
  local key = request_key(player_index, request_id)
  local record = storage.fabric_requests and storage.fabric_requests[key]
  if not record then return {status = 'unknown'} end
  local job = storage.fabric_job
  local result = {
    status = record.error and 'failed' or 'settled', action = record.action,
    started = record.started, finished = record.finished, result = record.result, error = record.error, phase = record.phase,
  }
  if job and job.request_key == key then
    result.status = job.error and 'failed' or job.command and 'queued' or 'running'
    if not job.error and job.wait_phase then result.status = job.wait_phase end
    result.wait_reason = job.wait_reason
    result.error = job.error
    result.robot_progress = job.robot_progress
    result.step = job.index
    result.steps = #job.tasks
  elseif not result.finished then
    result.status = 'interrupted'
  end
  return result
end

function M.catalog()
  local result = {templates = {}, instances = {}}
  local db = runtime.store()
  if not db or not db.ready then return result end
  result.build_mode = db.build_mode or 'instant'
  result.sandbox = db.sandbox == true
  for _, template in ipairs(runtime.catalog()) do
    result.templates[#result.templates + 1] = {id = template.id, name = template.name, version = template.version}
  end
  for _, cell in ipairs(db.cells) do
    local refs = {}
    for _, ref in ipairs(cell.items) do
      if not ref.neighbor then refs[#refs + 1] = {id = ref.id, template_id = ref.template_id, slot_assignments = snapshots.copy(ref.slot_assignments or {})} end
    end
    result.instances[#result.instances + 1] = {id = cell.id, name = cell.name, center = cell.center, references = refs}
  end
  return result
end

return M
