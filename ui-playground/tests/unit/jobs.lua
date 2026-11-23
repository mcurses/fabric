-- Regression: delayed commands must survive destruction of the originating GUI.
local root=assert(arg[1],'mod directory required')
package.path=root..'/?.lua;'..package.path
local executed=0
package.loaded['__fabric-ui-playground__/runtime']={run_task=function() executed=executed+1 end}
local jobs=dofile(root..'/jobs.lua')
log=function() end
local function fixture()
  storage={};executed=0
  local screen={}
  local function node(spec)
    local n={valid=true,style={},type=spec.type,caption=spec.caption}
    n.add=function(child) local c=node(child);if child.name then n[child.name]=c end;return c end
    n.destroy=function() n.valid=false;if spec.name then screen[spec.name]=nil end end
    return n
  end
  screen.add=function(spec) local n=node(spec);screen[spec.name]=n;return n end
  local p={index=1,gui={screen=screen},display_resolution={width=1000,height=800},display_scale=1,print=function() end}
  game={tick=1,get_player=function(i) if i==1 then return p end end}
  return p
end
local function finish(dispatch)
  local completed=false
  for _=1,5 do game.tick=game.tick+1;jobs.tick(dispatch,function() completed=true end);assert(not storage.fabric_job or not storage.fabric_job.error,storage.fabric_job and storage.fabric_job.error) end
  assert(completed and not storage.fabric_job,'queue must finish')
end
local p=fixture()
local button={valid=true,type='button',caption='Build',enabled=true,tags={action='create_instance',nested={id=7}},parent={type='flow',direction='horizontal'}}
assert(jobs.start(p,button,{position={x=5,y=9}}))
button.tags.nested.id=99;button.valid=false
finish(function(e)
  assert(e.command and e.command.action=='create_instance','dispatch must use saved command, not GUI')
  assert(e.command.nested.id==7,'command must be copied at submission')
  assert(e.data.position.x==5)
  storage.fabric_job.tasks={{kind='build'}}
end)
assert(executed==1)
print('PASS destroyed UI retains queued command')
p=fixture();p.gui=nil
local command={action='rebuild_instance'};local data={position={x=2,y=3}}
assert(jobs.start_command(p,command,data))
data.position.x=90;command.action='wrong'
assert(not jobs.start_command(p,{action='create_instance'}),'busy queue must reject new work')
finish(function(e) assert(e.command.action=='rebuild_instance' and e.data.position.x==2);storage.fabric_job.tasks={{kind='build'}} end)
assert(executed==1)
print('PASS command path works without GUI and owns its payload')
p=fixture();assert(jobs.start_command(p,{action='rebuild_instance'}))
jobs.tick(function() error('intentional failure') end,function() error('must not complete') end)
assert(storage.fabric_job.error:find('intentional failure',1,true))
assert(not storage.fabric_job.executing and storage.fabric_job.command_failed)
jobs.tick(function() error('must not redispatch') end,function() error('must not report completion') end)
assert(storage.fabric_job.error)
-- Even an older reload path clearing the error cannot convert failure to success.
storage.fabric_job.error=nil
local falsely_completed=false
jobs.tick(function() error('must not redispatch') end,function() falsely_completed=true end)
assert(not falsely_completed and storage.fabric_job.command_failed)
print('PASS dispatch failures remain observable and do not complete')
p=fixture()
local cycle={action='rebuild_instance'};cycle.self=cycle
assert(not pcall(jobs.start_command,p,cycle))
assert(not storage.fabric_job,'invalid input must not reserve queue')
assert(not pcall(jobs.start_command,p,{action='rebuild_instance',callback=function() end}))
assert(not storage.fabric_job)
print('PASS non-saveable command payloads are rejected atomically')
p=fixture()
local legacy={valid=true,tags={action='legacy'}}
storage.fabric_job={player=1,element=legacy,action='legacy',command=true,tasks={},index=1,close_panels={}}
finish(function(e) assert(e.command.action=='legacy') end)
print('PASS readable legacy jobs migrate to data commands')
p=fixture()
storage.fabric_job={player=1,element={valid=false},action='legacy',command=true,tasks={},index=1,close_panels={}}
jobs.tick(function() error('must not dispatch lost arguments') end,function() error('must not silently complete') end)
assert(storage.fabric_job.error:find('cannot recover',1,true))
print('PASS unrecoverable legacy jobs fail visibly')

p=fixture()
local runtime=package.loaded['__fabric-ui-playground__/runtime']
runtime.reject_unstarted_world_edit=function(job) return job.slot_admitted~=true end
storage.fabric_requests={case={started=game.tick}}
assert(jobs.start_command(p,{action='slot_apply',ref_id=74}))
storage.fabric_job.request_key='case'
jobs.tick(function() error('preflight failure') end,function() error('must not complete') end)
assert(not storage.fabric_job,'preflight failures must free the queue')
assert(storage.fabric_requests.case.phase=='preflight' and storage.fabric_requests.case.error:find('preflight failure',1,true))
assert(jobs.start_command(p,{action='slot_apply',ref_id=74}),'a new edit must be accepted')
jobs.tick(function()
  storage.fabric_job.slot_admitted=true
  error('native execution failure')
end,function() error('must not complete') end)
assert(storage.fabric_job and storage.fabric_job.error:find('native execution failure',1,true),
  'an admitted operation must retain recoverable progress')
print('PASS slot preflight releases the queue and admitted failures retain progress')

p=fixture()
storage.fabric_snapshot={build_mode='robots'}
button={valid=true,type='button',caption='Apply',enabled=true,tags={action='slot_apply'}}
assert(jobs.start(p,button))
assert(button.caption=='Applying plan…' and not button.enabled)
assert(not p.gui.screen.fabric_loading,'the robot plan must not show physical job progress')
finish(function() end)
assert(button.caption=='Apply' and button.enabled)
print('PASS robot planning shows brief command feedback without a progress panel')
