local source = assert(arg[1])
package.preload['__fabric-ui-playground__/snapshots'] = function()
  return assert(loadfile(source .. '/snapshots.lua'))()
end
local Diff = assert(loadfile(source .. '/diff.lua'))()

local function snapshot(x, number)
  return {entities = {{name = 'iron-chest', position = {x = x, y = 0.5}, entity_number = number}}}
end

local before = snapshot(0.5, 2)
local old = {[2] = {id = 'F1', unit = 101}}
local moved = Diff.compare(before, snapshot(2.5, 13), old, {[13] = {id = 'F1', unit = 112, continued = true}})
assert(#moved == 1 and moved[1].kind == 'Moved')
assert(moved[1].before_observation.unit == 101 and moved[1].after_observation.unit == 112)

local replaced = Diff.compare(before, snapshot(0.5, 13), old, {[13] = {id = 'F2', unit = 127}})
assert(#replaced == 2 and replaced[1].kind == 'Deleted' and replaced[2].kind == 'Added')

local unproved = Diff.compare(before, snapshot(2.5, 13), old, {[13] = {id = 'F1', unit = 112}})
assert(#unproved == 2 and unproved[1].kind == 'Deleted' and unproved[2].kind == 'Added')

local unchanged = Diff.compare(before, snapshot(0.5, 13), old, {[13] = {id = 'F1', unit = 101}})
assert(#unchanged == 0)

local duplicated = snapshot(0.5, 13)
duplicated.entities[2] = snapshot(1.5, 14).entities[1]
local candidates = {[13] = {id = 'F1', unit = 101}, [14] = {id = 'F1', unit = 157, continued = true}}
local ambiguous = Diff.compare(before, duplicated, old, candidates)
assert(#ambiguous == 3 and ambiguous[1].kind == 'Deleted')
print('PASS exact move proof, replacement, ambiguity and blueprint renumbering')
