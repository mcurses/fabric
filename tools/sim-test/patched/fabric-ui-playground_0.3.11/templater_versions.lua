-- Published versions own their data. Drafts and read models receive copies.
local snapshots = require('__fabric-ui-playground__/snapshots')
local M = {}

local function record(template, dependencies)
  return {
    version = template.version,
    snapshot = snapshots.copy(template.snapshot),
    references = snapshots.copy(template.committed_refs),
    slot_definitions = snapshots.copy(template.slot_definitions or {}),
    slot_eligible = template.slot_eligible or false,
    slot_anchor = snapshots.copy(template.slot_anchor),
    dependencies = snapshots.copy(dependencies or {}),
  }
end

function M.initialize(template, dependencies)
  template.versions = template.versions or {}
  if not template.versions[template.version] then
    template.versions[template.version] = record(template, dependencies)
  end
  return template.versions[template.version]
end

function M.publish(template, snapshot, references, dependencies)
  M.initialize(template)
  template.snapshot = snapshots.copy(snapshot)
  template.committed_refs = snapshots.copy(references)
  template.version = template.version + 1
  template.edit_version = template.version
  template.draft_dirty = false
  M.initialize(template, dependencies)
  return template.version
end

function M.get(template, version)
  local saved = template.versions and template.versions[version]
  if saved then return snapshots.copy(saved) end
  if version == template.version then return record(template) end
end

function M.contains(template, version)
  return version == template.version or (template.versions and template.versions[version] ~= nil)
end

function M.list(template)
  local versions = {}
  for version in pairs(template.versions or {}) do
    versions[#versions + 1] = version
  end
  if not (template.versions and template.versions[template.version]) then
    versions[#versions + 1] = template.version
  end
  table.sort(versions)
  return versions
end

return M
