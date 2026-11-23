local root=assert(arg[1]);local templates={[1]={id=1,version=3},[2]={id=2,version=9}}
local calls={}
package.loaded['__fabric-ui-playground__/runtime']={
  template=function(id) return templates[id] end,
  commit=function(player,t) calls[#calls+1]={'commit',t.id};t.version=t.version+1 end,
  discard=function(player,t) calls[#calls+1]={'discard',t.id} end,
}
local commands=dofile(root..'/template_commands.lua')
-- No game, storage, GUI, selected template, or review state exists in this test.
local input={action='edit_commit',template_id=1}
local prepared=commands.prepare(input)
input.template_id=2
commands.execute({},prepared)
assert(calls[1][1]=='commit' and calls[1][2]==1 and templates[1].version==4 and templates[2].version==9)
assert(not pcall(commands.execute,{},prepared),'stale publication must not execute twice')
assert(#calls==1)
print('PASS explicit target and stale queued publication')
local discard=commands.prepare{action='edit_discard',template_id=2,expected_version=9}
commands.execute({},discard)
assert(calls[2][1]=='discard' and calls[2][2]==2 and templates[2].version==9)
print('PASS discard requires no editor state and preserves published version')
for _,bad in ipairs({{action='edit_commit'},{action='edit_commit',id=99},{action='edit_commit',id=-1},
  {action='edit_commit',id=1,template_id=2},{action='edit_commit',id=1,expected_version=3}}) do
  assert(not pcall(commands.prepare,bad),'invalid command must fail before queuing')
end
local old=commands.prepare{action='edit_commit',id=1}
assert(old.template_id==1 and old.expected_version==4)
print('PASS invalid commands rejected and existing button IDs translated')
