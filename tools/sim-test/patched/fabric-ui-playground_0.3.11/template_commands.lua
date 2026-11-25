-- Templater application commands. No GUI, selection or player-session state.
local R=require('__fabric-ui-playground__/runtime')
local M={}
function M.supports(action)
  return action=='edit_commit' or action=='edit_discard' or action=='edit_checkout'
    or action=='edit_bind_blueprint' or action=='edit_refresh_blueprint'
end
local function target(command)
  assert(type(command)=='table' and M.supports(command.action),'Unsupported template command')
  local id=command.template_id or command.id -- id supports existing buttons/saves.
  assert(type(id)=='number' and id>0 and id%1==0,'Template ID required')
  assert(not command.id or not command.template_id or command.id==command.template_id,'Conflicting template IDs')
  local template=assert(R.template(id),'Unknown template')
  if command.expected_version~=nil then
    assert(command.expected_version==template.version,'Template version changed; command is stale')
  end
  if command.action=='edit_checkout' then
    local version=command.version
    assert(type(version)=='number' and version>=0 and version%1==0,'Historical version required')
    assert(R.has_version(template,version),'Unknown template version')
  end
  return template
end
function M.prepare(command)
  local template=target(command)
  local prepared={
    action=command.action,
    template_id=template.id,
    expected_version=template.version,
    version=command.action=='edit_checkout' and command.version or nil,
  }
  if command.action=='edit_bind_blueprint' then
    prepared.blueprint_label=command.blueprint_label
    prepared.expected_export=R.prepare_blueprint_binding(command.blueprint_label)
  end
  return prepared
end
function M.execute(player,command)
  -- Revalidate after queueing, including after save/load. Never redirect to the
  -- currently selected template. Capture the target's draft at execution time.
  local template=target(command)
  if command.action=='edit_commit' then R.commit(player,template)
  elseif command.action=='edit_checkout' then R.checkout(player,template,command.version)
  elseif command.action=='edit_bind_blueprint' then
    R.bind_blueprint(player,template,command.blueprint_label,command.expected_export)
  elseif command.action=='edit_refresh_blueprint' then R.refresh_blueprint(player,template)
  else R.discard(player,template) end
end
function M.versions(id)
  return R.version_numbers(assert(R.template(id),'Unknown template'))
end
return M
