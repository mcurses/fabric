-- Real-engine queue regression. One transition per engine tick, no drain loop.
local jobs=require('__fabric-ui-playground__/jobs')
script.on_event(defines.events.on_tick,function(e)
  local p=game.get_player(1)
  if not p then return end
  storage.phase=storage.phase or 0
  local function dispatch(event)
    assert(event.command.action=='queue-regression' and event.command.value==42)
    assert(not event.element,'execution must not require a GUI element')
    storage.dispatched=e.tick
  end
  local function complete()
    assert(e.tick>storage.dispatched,'completion must occur on a later engine tick')
    storage.completed=true
  end
  if storage.phase==0 then
    local button=p.gui.top.add{type='button',caption='Regression',tags={action='queue-regression',value=42}}
    assert(jobs.start(p,button,{value=12}))
    button.destroy()
    storage.phase=1
  elseif storage.phase==1 then
    jobs.tick(dispatch,complete)
    assert(storage.dispatched and not storage.completed)
    storage.phase=2
  elseif storage.phase==2 then
    jobs.tick(dispatch,complete)
    assert(storage.completed and not storage.fabric_job)
    log('COMMAND_DESTROYED_GUI_PASS')
    storage.completed=nil;storage.dispatched=nil
    assert(jobs.start_command(p,{action='queue-regression',value=42}))
    storage.phase=3
  elseif storage.phase==3 then
    jobs.tick(dispatch,complete);storage.phase=4
  elseif storage.phase==4 then
    jobs.tick(dispatch,complete)
    assert(storage.completed and not storage.fabric_job)
    assert(jobs.start_command(p,{action='intentional-failure'}))
    jobs.tick(function() error('intentional command regression failure') end,function() error('must not finish') end)
    assert(storage.fabric_job.command_failed and storage.fabric_job.error)
    storage.phase=5
    game.reload_mods()
  elseif storage.phase==5 then
    assert(storage.fabric_job.command_failed,'Failure state must survive Lua reload')
    storage.fabric_job.error=nil -- Simulate the old reload path clearing errors.
    local falsely_completed=false
    jobs.tick(function() error('must not redispatch') end,function() falsely_completed=true end)
    assert(not falsely_completed and storage.fabric_job,'A failed command cannot become a successful empty job')
    storage.fabric_job=nil
    log('FAILED_COMMAND_RELOAD_PASS')
    log('COMMAND_QUEUE_PASS');script.finish_test(true)
    storage.phase=6
  end
end)
