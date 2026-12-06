-- Saveable, single-writer queue. Each step is a native blueprint layer or a
-- bounded floor batch; no coroutine or closure is stored in the save file.
local R=require('__fabric-ui-playground__/runtime')
local M={}
local function copy(value,seen)
  local kind=type(value)
  if kind~='table' then
    assert(kind=='nil' or kind=='string' or kind=='boolean' or kind=='number','Commands must contain only data')
    return value
  end
  assert(not getmetatable(value),'Commands must contain plain tables')
  seen=seen or {};assert(not seen[value],'Commands must not contain cycles');seen[value]=true
  local out={}
  for k,v in pairs(value) do
    assert(type(k)=='string' or type(k)=='number','Invalid command key')
    out[k]=copy(v,seen)
  end
  seen[value]=nil;return out
end
-- No GUI objects are required to submit or execute a command.
function M.start_command(player,tags,data)
  if storage.fabric_job then return false end
  local payload=copy(tags);assert(type(payload)=='table' and type(payload.action)=='string','Command action required')
  local arguments=copy(data)
  storage.fabric_job={player=player.index,payload=payload,action=payload.action,data=arguments,tasks={},index=1,started=game.tick,command=true,close_panels={}}
  return true
end
-- Presentation adapter for existing UI callers. Execution owns a data snapshot.
function M.start(player,element,data,command)
  if not M.start_command(player,command or element.tags,data) then return false end
  local job=storage.fabric_job
  job.element=element
  local world=storage.fabric_snapshot
  job.plan_only_ui=world and world.build_mode=='robots'
  if element.type=='button' then
    job.caption=element.caption
    element.enabled=false
    element.caption=job.plan_only_ui and 'Applying plan…' or 'Working…  0%'
  end
  if job.plan_only_ui then return true end
  if element.type=='button' then
    local parent=element.parent
    if (parent.type=='flow' or parent.type=='frame') and parent.direction=='vertical' then
      local bar=parent.add{type='progressbar',value=0}
      bar.style.width=math.max(32,element.style.minimal_width or 300);bar.style.height=4;bar.style.top_margin=-8;bar.style.color={.2,.8,.3}
      local index;for i,child in ipairs(parent.children) do if child==element then index=i;break end end
      for i=#parent.children,index+2,-1 do parent.swap_children(i,i-1) end
      storage.fabric_job.button_progress=bar
    end
  end
  local old=player.gui.screen.fabric_loading;if old then old.destroy() end
  local panel=player.gui.screen.add{type='frame',name='fabric_loading',direction='vertical'}
  panel.add{type='label',name='status',caption='Preparing…'}
  panel.add{type='progressbar',name='progress',value=0}.style.width=300
  panel.location={x=math.max(0,(player.display_resolution.width-332*player.display_scale)/2),y=math.max(0,player.display_resolution.height-100*player.display_scale)}
  return true
end
-- An error as a sentence for the player: without the file and line prefixes Lua puts in front.
function M.plain(err)
  local text=tostring(err):gsub('[%w_%-/]+%.lua:%d+: ','')
  if not text:find('[%.!%?]$') then text=text..'.' end
  return text
end
-- The panel of stopped work with its reason and buttons, moved up until all of it is on screen. Also called
-- while work stands stopped: a panel stored in a save keeps the place it had, and the window may have changed.
-- A red frame on a left-out object goes the moment the object stands there; it never outlives its reason.
-- Max created the next instance, all 254 left-out rails were built, and their frames stayed for ten minutes.
function M.sweep_marks()
  local db=R.store();local surface=db and db.world_surface
  if not (surface and surface.valid) then return end
  if not storage.fabric_left_marks then
    -- Frames drawn by an older version are not recorded: taken from what is drawn (only these frames expire).
    storage.fabric_left_marks={}
    for _,drawn in ipairs(rendering.get_all_objects(script.mod_name)) do
      if drawn.valid and drawn.type=='rectangle' and drawn.surface==surface and drawn.time_to_live>0 then
        local a,b=drawn.left_top.position,drawn.right_bottom.position
        if a and b then table.insert(storage.fabric_left_marks,{x=(a.x+b.x)/2,y=(a.y+b.y)/2,mark=drawn}) end
      end
    end
  end
  local kept={}
  for _,entry in ipairs(storage.fabric_left_marks) do
    if entry.mark.valid and entry.wait then
      -- A part robots wait on: framed exactly as long as it waits. An object of its kind on its spot is no answer:
      -- in Max's save the signal in the way was a rail signal turned the other way.
      if R.waits_on(entry.wait.cell,entry.wait.id) then kept[#kept+1]=entry else entry.mark.destroy() end
    elseif entry.mark.valid then
      local stands=false
      for _,actual in ipairs(surface.find_entities_filtered{position={entry.x,entry.y},name=entry.name}) do
        if actual.type~='entity-ghost' and actual.force.name=='player' then stands=true;break end
      end
      -- A part that waited for its spot in robot mode: its reason is gone once its ghost stands.
      if not stands and entry.ghost_ok then
        stands=surface.find_entities_filtered{position={entry.x,entry.y},ghost_name=entry.name,force='player',limit=1}[1]~=nil
      end
      if stands then entry.mark.destroy() else kept[#kept+1]=entry end
    end
  end
  storage.fabric_left_marks=kept
end
function M.keep_on_screen(player)
  local panel=player.gui.screen.fabric_loading
  local reason=panel and panel.reason
  if not reason then return end
  local text=type(reason.caption)=='string' and reason.caption or ''
  local height=(120+20*math.ceil(#text/34))*player.display_scale
  local at=panel.location
  if not at then return end
  local y=math.max(0,math.min(at.y,player.display_resolution.height-height))
  if y~=at.y then panel.location={x=at.x,y=y} end
end
-- The ways on from stopped work. Built anew at every stop (the reason, and with it the ways out, may differ from
-- the stop before) and whenever a panel lacks them: a panel that comes out of a save was built by the version that
-- stopped, and offered only Retry where this one offers "Leave it out" too.
local STOP_BUTTONS_REV=3
function M.stop_buttons(panel,job)
  if panel.job_buttons then panel.job_buttons.destroy() end
  local buttons=panel.add{type='flow',name='job_buttons',direction='horizontal',tags={rev=STOP_BUTTONS_REV}}
  if job.command_failed then buttons.add{type='button',caption='Dismiss',tags={action='job_dismiss'},tooltip='Drop the failed step and release the Fabric queue.'}
  else
    buttons.add{type='button',caption='Retry',tags={action='job_retry'},tooltip='Retry the saved step.'}
    -- Retry alone is no way out when the reason does not go away: the object can also be left where it is.
    local kept=job.error:match('Fabric kept (%S+) because')
    if kept then
      buttons.add{type='button',caption='Leave it there',tags={action='job_leave'},
        tooltip='Go on without removing '..kept..' (and whatever else of this step cannot be removed). It stays in the World as it is; everything else is still done.'}
      -- A world edit that has not started yet can still be dropped as if it had never been asked for.
      if job.cancelable then
        buttons.add{type='button',caption='Cancel',tags={action='job_cancel'},
          tooltip='Do not make this change: nothing was removed yet, and everything stays as it was.'}
      end
    elseif job.error:find('Fabric could not place',1,true) or job.error:find('Fabric could not build',1,true) then
      -- The same way on for what cannot be built: it is left out, listed with its spot, tried again later.
      buttons.add{type='button',caption='Leave it out',tags={action='job_leave'},
        tooltip='Go on without building what does not fit. Nothing is removed for it; it is listed with a map link and tried again with the next Stitch.'}
    end
  end
end
-- A stopped panel out of a save gets the present ways on.
function M.refresh_stop_buttons(player)
  local job=storage.fabric_job
  local panel=player.gui.screen.fabric_loading
  if not (job and job.error and panel and panel.valid) then return end
  local b=panel.job_buttons
  if not b or not b.tags or b.tags.rev~=STOP_BUTTONS_REV then M.stop_buttons(panel,job);M.keep_on_screen(player) end
end
-- Drops a world edit that has not started: nothing in the World changed. Returns what reject_unstarted_world_edit
-- returned; only when both are true is the job gone.
local function reject(player,job,rejected)
  local unlink=job.action=='unlink_reference'
  local cleaned,rolled_back=true,true
  if not unlink then cleaned,rolled_back=pcall(R.reject_unstarted_world_edit,job) end
  if not (cleaned and rolled_back) then return cleaned,rolled_back end
  local request=job.request_key and storage.fabric_requests[job.request_key]
  if request then
    request.error=job.error
    request.finished=game.tick
    request.phase='preflight'
  end
  storage.fabric_job=nil
  if job.button_progress and job.button_progress.valid then job.button_progress.destroy() end
  if job.element and job.element.valid then
    job.element.enabled=true
    if job.caption then job.element.caption=job.caption end
  end
  local panel=player.gui.screen.fabric_loading
  if panel then panel.destroy() end
  local label=job.action=='slot_apply' and 'Slot change' or unlink and 'Unlink' or (job.payload.action=='remove_confirm' and 'Template removal' or 'Template placement')
  local reason=M.plain(job.error):gsub('%. Use /fabric retry when ready%.$','.')
  player.print('[Fabric] '..label..' '..(job.cancelled and 'cancelled' or 'rejected')..': '..reason..' Nothing was changed.')
  if rejected then rejected(player,job) end
  return true,true
end
-- "Cancel" on a stopped world edit that has not started.
function M.cancel(player,rejected)
  local job=storage.fabric_job
  if not (job and job.error and job.cancelable) then return false end
  job.cancelled=true
  local cleaned,rolled_back=reject(player,job,rejected)
  if not (cleaned and rolled_back) then
    job.cancelled=nil
    error('Fabric could not drop the change: '..tostring(rolled_back),0)
  end
  return true
end
function M.tick(dispatch,complete,rejected)
  local job=storage.fabric_job;if not job or job.error or job.command_failed then return end
  local player=game.get_player(job.player);if not player then return end
  local screen=player.gui and player.gui.screen
  local ok,err=pcall(function()
    if job.command then
      -- Upgrade old saves only while the original element is still readable.
      if not job.payload then
        assert(job.element and job.element.valid,'Legacy queued command has lost its GUI; cannot recover its arguments')
        job.payload=copy(job.element.tags)
      end
      job.command=false;job.executing=true
      dispatch{player_index=player.index,command=copy(job.payload),data=copy(job.data)}
      job.executing=nil
      return
    end
    for _=1,8 do
      local task=job.tasks[job.index]
      if not task then
        job.finishing=true
        if job.button_progress and job.button_progress.valid then job.button_progress.destroy() end
        -- What was left there is no template's any more: it is the instance's own, "Placed by hand". The World is
        -- read again (only the instance on screen, lazily) so the list shows it now, not after the next change there.
        if job.left and next(job.left) then job.world_dirty=true end
        complete(player,job)
        if job.left then
          local list={}
          for id,reason in pairs(job.left) do list[#list+1]=id..' ('..reason..')' end
          table.sort(list)
          local more=#list>8 and (' and '..(#list-8)..' more') or ''
          player.print('[Fabric] Left where it is, not removed: '..table.concat(list,', ',1,math.min(8,#list))..more..'.')
        end
        if job.skipped then
          -- Said where it happened, with a map link per place and a red frame on the spot for ten minutes.
          local list,n,inside={},0,0
          local surface=R.store().world_surface
          for cell_id,cell in pairs(job.skipped) do
            for _,entry in pairs(cell) do
              n=n+1;if cell_id~=0 then inside=inside+1 end
              local at=entry.spec.position
              if #list<6 then list[#list+1]=entry.spec.name..' at [gps='..at.x..','..at.y..','..surface.name..'] ('..entry.cause..')' end
              storage.fabric_left_marks=storage.fabric_left_marks or {}
              table.insert(storage.fabric_left_marks,{name=entry.spec.name,x=at.x,y=at.y,
                mark=rendering.draw_rectangle{color={1,0.2,0.15},width=4,surface=surface,time_to_live=36000,
                  left_top={at.x-0.6,at.y-0.6},right_bottom={at.x+0.6,at.y+0.6}}})
            end
          end
          table.sort(list)
          R.settle_left_out(job)
          player.print('[Fabric] The work is done, but '..n..(n==1 and ' object has' or ' objects have')..' no room and '..(n==1 and 'was' or 'were')
            ..' left out. Nothing was removed for '..(n==1 and 'it' or 'them')..': '
            ..table.concat(list,'; ')..(n>#list and ('; and '..(n-#list)..' more') or '')..'. '
            ..(inside>0 and 'An instance lists what it lacks as "No room" under its changes: clear the spot and press "Build it now" on that row. ' or '')
            ..(n>inside and 'What lies outside an instance is tried again with the next Stitch.' or ''))
        end
        if job.element and job.element.valid then job.element.enabled=true;if job.caption then job.element.caption=job.caption end end
        local panel=screen and screen.fabric_loading;if panel then panel.destroy() end
        storage.fabric_job=nil
        return
      end
      if R.run_task(player,task)==false then break end
      job.index=job.index+1
      if task.kind~='floor' then break end
    end
    local fraction=(job.index-1)/math.max(1,#job.tasks)
    job.progress=math.max(job.progress or 0,math.min(.99,fraction))
    if job.button_progress and job.button_progress.valid then job.button_progress.value=job.progress end
    local percent=math.floor(job.progress*100)
    if not job.plan_only_ui and job.element and job.element.valid and job.element.type=='button' then
      job.element.caption={'',job.caption,'  ',percent,'%'}
    end
    local panel=screen and screen.fabric_loading
    if panel then
      panel.progress.value=job.progress
      panel.status.caption=job.wait_reason or ('Applying changes · '..percent..'%')
    end
  end)
  if not ok then
    job.command_failed=job.executing or job.command_failed
    job.error=tostring(err);job.executing=nil;job.in_task=nil;job.prepared=nil
    log('[Fabric job] '..job.error)
    local typed_slot=job.payload and job.payload.ref_id
    job.cancelable=nil
    -- Unlink checks everything before it changes anything, so its refusal leaves nothing to clean up.
    local unlink=job.action=='unlink_reference'
    if unlink or job.world_transaction or job.slot_transaction or job.action=='placement_finish'
      or (job.action=='slot_apply' and typed_slot and #job.tasks==0) then
      -- An object the edit would have to remove and cannot (a Cybersyn2 station a train is still delivering to) is
      -- no dead end: the step stops before it changes anything, with Retry, "Leave it there" and Cancel. Rejected
      -- outright, the reference could not be removed while a train stood jammed on its way (fuzz, seed 29).
      local tx=not unlink and (job.world_transaction or job.slot_transaction)
      if tx and not tx.committed and not (tx.instant_retirement and tx.instant_retirement.started)
        and job.error:match('Fabric kept (%S+) because') then
        job.cancelable=true
      else
        local cleaned,rolled_back=reject(player,job,rejected)
        if cleaned and rolled_back then return
        elseif not cleaned then
          log('[Fabric] Could not safely release the rejected world edit: '..tostring(rolled_back))
        end
      end
    end
    player.print('[Fabric] Operation stopped: '..M.plain(job.error)..(job.command_failed and ' Press Dismiss on the Fabric progress panel (or use /fabric dismiss-failure) to release the queue.' or ' Press Retry on the Fabric progress panel (or use /fabric retry) to retry the saved step.'))
    local panel=screen and screen.fabric_loading
    if screen and not panel then
      -- Robot mode shows no progress panel; stopped work still needs a visible place and a way out.
      panel=screen.add{type='frame',name='fabric_loading',direction='vertical'}
      panel.add{type='label',name='status'}
      panel.add{type='progressbar',name='progress',value=job.progress or 0}.style.width=300
      panel.location={x=math.max(0,(player.display_resolution.width-332*player.display_scale)/2),y=math.max(0,player.display_resolution.height-140*player.display_scale)}
    end
    if panel then
      panel.status.caption=job.command_failed and 'Stopped · command failed' or 'Stopped · waiting for retry'
      panel.status.tooltip=M.plain(job.error)
      -- The reason is on the panel itself, not only in a tooltip and the chat: stopped work says why where it stopped.
      if panel.reason then panel.reason.destroy() end
      local text=(M.plain(job.error):gsub(' Use /fabric retry when ready%.$',''))
      local reason=panel.add{type='label',name='reason',caption=text}
      reason.style.single_line=false;reason.style.width=300
      -- The panel grows with the reason and the buttons. It was placed for two lines at the lower screen edge, and
      -- the buttons, the only way on, ended below the screen (Max, 2026-12-01: "its cut off").
      M.keep_on_screen(player)
      -- Built anew at every stop: the reason, and with it the ways out, may differ from the stop before.
      M.stop_buttons(panel,job)
    end
    if job.plan_only_ui and job.element and job.element.valid and job.element.type=='button' then
      job.element.caption=job.command_failed and 'Stopped' or 'Stopped · see the Fabric panel'
    end
  end
end
return M
