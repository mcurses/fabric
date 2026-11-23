local source = assert(arg[1])
for _, name in ipairs{'snapshots', 'diff', 'instant_retirement'} do
  package.preload['__fabric-ui-playground__/' .. name] = function()
    return assert(loadfile(source .. '/' .. name .. '.lua'))()
  end
end
local Builder = assert(loadfile(source .. '/builder.lua'))()

local center = {x=0, y=0}
local a = {name='small-lamp', position={x=1.5, y=0.5}, entity_number=7}
local b = {name='small-lamp', position={x=2.5, y=0.5}, entity_number=8}
local a_key, b_key = Builder.plan_key(a, center), Builder.plan_key(b, center)
local a_live, b_live = {valid=true}, {valid=true}
local a_observed, b_observed = {id='U12', unit=12}, {id='U13', unit=13}
local current = {entities={a,b}}
local sources = {[7]=a_live, [8]=b_live}
local observed = {[7]=a_observed, [8]=b_observed}
local receipts = {[a_key]=a_live, [b_key]=b_live}

local function cell()
  local folded = {name=a.name, position=a.position, entity_number=100}
  return {center=center, baseline={entities={folded}, tiles={}}, observed={[100]=a_observed}}
end

local function plan(parts, count)
  return {parts={{snapshot={entities=parts}, center=center}}, count=count,
    settings={}, removals={}, removed_links={}, links={}, tiles={}}
end

local test = cell()
Builder.confirm(test, plan({a,b}, 2), current, observed, sources, receipts, nil, true)
assert(#test.baseline.entities==2 and test.baseline.entities[1].entity_number==100)
assert(test.observed[100]==a_observed and test.observed[101]==b_observed)

Builder.confirm(test, plan({a,b}, 2), current, observed, sources, receipts, nil, true)
assert(#test.baseline.entities==2 and test.observed[100]==a_observed and test.observed[101]==b_observed)

local function fails(planned, captures, live, proven, native, message)
  local original = cell()
  local ok, err = pcall(Builder.confirm, original, planned, current, captures, live, proven, nil, native)
  assert(not ok and tostring(err):find(message, 1, true), tostring(err))
  assert(#original.baseline.entities==1 and original.observed[100]==a_observed)
end

local both = plan({a,b}, 2)
fails(both, observed, sources, {[b_key]=b_live}, true, 'could not confirm every placed entity')
fails(both, observed, sources, {[a_key]={valid=true},[b_key]=b_live}, true, 'could not confirm every placed entity')
fails(both, observed, sources, receipts, false, 'could not confirm every placed entity')
fails(both, {[7]=a_observed,[8]={id='U14',unit=12}}, sources, receipts, true, 'ambiguous placement evidence')
fails(plan({a,a}, 2), observed, sources, receipts, true, 'placement plan repeats')
fails(plan({a,b}, 3), observed, sources, receipts, true, 'inconsistent entity count')
print('PASS exact native receipt confirmation for fresh and previously folded bodies')
