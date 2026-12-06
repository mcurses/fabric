local Identity = require('__fabric-ui-playground__/identity/service')
local router = require('__fabric-ui-playground__/events')
local events = router.editor
local handover=require('handover')
local cleanup=require('__fabric-ui-playground__/cleanup')
local R=require('runtime')
R.register_robot_events(router.robot)
local S=require('__fabric-ui-playground__/snapshots')
S.bind_observer(Identity.observe, Identity.cooperative_mapping)
local W=require('workspaces')
local ui=require('ui')
local world=require('world')
local review=require('overrides')
local hand=require('__fabric-ui-playground__/hand')
local metadata=require('metadata')
local placement=require('placement')
local placement_editor=require('__fabric-ui-playground__/placement_editor')
local instance_commands=require('__fabric-ui-playground__/instance_commands')
local navigation=require('navigation')
local library=require('library')
local components=require('components')
local settings=require('fabric_settings')
local jobs=require('jobs')
local commands_api=require('__fabric-ui-playground__/commands')
local template_commands=require('template_commands')
local usages=require('usages')
local Slots=require('slots')
local slot_commands=require('__fabric-ui-playground__/slot_commands')
local InstanceDelete=require('__fabric-ui-playground__/instance_delete')
local dismiss=require('__fabric-ui-playground__/dismiss')
Slots.bind_preview(world.clear)
Slots.bind_picker(placement)
local handle_click
local job_button
local test_profile = script.active_mods['fabric-ui-test-driver'] ~= nil
local attach_test = test_profile and script.test_arg=='robot-attach'
local demo_test = test_profile and script.test_arg and script.test_arg:match('^demo%-')
local builder_test = test_profile and script.test_arg
  and (script.test_arg=='builder' or script.test_arg:match('^builder:%d+$')
    or script.test_arg=='robot-builder' or script.test_arg:match('^robot%-builder:%d+$'))

local function participates(player)
  local saved = storage.players and storage.players[player.index]
  local db=R.store()
  if db and db.attached then return player.force.index==db.force_index end
  return test_profile or (saved and saved.snapshot_schema ~= nil)
end

local function can_open(player)
  if participates(player) then return true end
  player.print('An administrator can attach Fabric to this surface with /fabric attach.')
  return false
end
local function state(p)
  storage.players=storage.players or {}
  local s=storage.players[p.index] or {builds=0};storage.players[p.index]=s
  W.init(s);W.attach(p,s);return s
end
local function sync(p,s) W.select_camera(p,s) end
local function safe(p,fn)
  local ok,err=pcall(fn)
  if not ok then if storage.fabric_job and storage.fabric_job.executing then error(err) end;log(err);p.print('[Fabric] '..jobs.plain(err)) end
end
local function refresh(p,s)
  if storage.fabric_job and not storage.fabric_job.finishing then return end
  sync(p,s)
  if p.gui.screen[ui.root] then ui.build(p,s) end
end
local function sandbox(p)
  p.cheat_mode=true;p.force.research_all_technologies()
  if p.controller_type~=defines.controllers.editor then p.set_controller{type=defines.controllers.editor} end
  game.tick_paused=false
end
-- Every window opened from the Edit window belongs to it and to the template or instance it shows. When the Edit
-- window closes, or shows something else, all of them close and a running anchor pick ends. One rule, one place.
local function close_children(p,s)
  if s.placement then placement.close(p,s) end
  placement_editor.close(p,s);usages.close(p)
  if p.gui.screen[review.panel_name] then review.close(p,s) end
  hand.close(p,s)
  for _,name in ipairs{placement.name,'fabric_template_picker','fabric_position_picker',metadata.name,metadata.category_name,'fabric_remove_confirm'} do
    local panel=p.gui.screen[name];if panel and panel.valid then panel.destroy() end
  end
  s.slot_picker=nil
  -- A delete question or a name being typed belongs to the slot row it stands in: it ends with the window's content.
  s.slot_delete_ask=nil;s.slot_rename=nil;s.remove_ask=nil;s.instance_delete_ask=nil
  if s.anchor_pick then Slots.cancel(p,s) end
  s.link_pick=nil
end
local function shown(p,s)
  local root=p.gui.screen[ui.root]
  if not (root and root.valid and root.visible) then return nil end
  local target=s.workspace=='collection' and s.parent_template or s.camera_area
  return (s.workspace or '')..':'..tostring(target and target.id)
end
local function open_editor(p,s)
  s.pending_order=nil;s.pending_neighbors=nil;s.pending_slots=nil;s.drag=nil;world.clear(s)
  if not R.store().attached then sandbox(p) end
  library.close(p);sync(p,s);ui.build(p,s);p.gui.screen[ui.root].bring_to_front();ui.raise_rows(p,s)
end
-- After a world edit was dropped before it started (refused, or "Cancel" on its stopped panel).
local function job_rejected(player,job)
  local s=storage.players[player.index]
  local ref=job.payload and (job.payload.ref_id or job.payload.id)
  if s and job.action=='placement_finish' then placement.close(player,s);refresh(player,s) end
  if s and ref then
    if s.pending_slots then s.pending_slots[ref]=nil end
    safe(player,function() world.clear(s);refresh(player,s) end)
  end
end
local function tick_job()
  if storage.fabric_job and not storage.fabric_job.error then jobs.tick(handle_click,function(p,job)
      for name in pairs(job.close_panels) do local panel=p.gui.screen[name];if panel then panel.destroy() end end
      local s=storage.players[p.index]
      if job.close_panels.fabric_ui_add_template then placement.close(p,s) end
      if job.action=='slot_apply' and job.payload and job.payload.ref_id then
        if s.pending_slots then s.pending_slots[job.payload.ref_id]=nil end
      end
      if job.action=='remove_confirm' and job.payload and job.payload.id and s.pending_slots then
        s.pending_slots[job.payload.id]=nil
      end
      if job.action=='apply_order' or job.action=='placement_confirm' or job.action=='remove_confirm' or job.action=='toggle_neighbors' then s.pending_order=nil;s.drag=nil end
      s.world_dirty=job.world_dirty or false
      s.template_dirty=job.template_dirty or nil
      if job.world_dirty or job.template_dirty then
        for _,peer in pairs(storage.players) do
          if job.world_dirty then peer.world_dirty=true end
          if job.template_dirty then peer.template_dirty=true end
        end
      end
      local migration=p.gui.top.fabric_neighbor_upgrade;if migration then migration.destroy() end
      local gone=job.deleted_instance
      if gone then
        p.print('[Fabric] '..gone.name..' deleted: '..gone.objects..(gone.objects==1 and ' object' or ' objects')..(gone.robots and ' marked for the robots to take away' or ' removed')
          ..(gone.kept_by_hand>0 and (', '..gone.kept_by_hand..' placed by hand left standing') or '')..'. Its square is free land.')
      end
      if s.parent_template then review.changes(s.parent_template,true) end
      refresh(p,s)
      if s.override_selected then review.show(p,s,s.override_selected) end
      commands_api.complete(job)
    end,job_rejected) end
end
script.on_init(function()
  storage.players={}
  storage.fabric_refresh_requested=true
end)
script.on_configuration_changed(function()
  storage.fabric_refresh_requested=true
  local db=R.store()
  if db and not db.attached and (not test_profile or demo_test) then
    db.sandbox=true
    db.build_mode=db.build_mode or 'robots'
  end
end)
-- The World is read again only where something changed and only where it is shown: reading an instance costs
-- 50 to 280 ms (a blueprint of its square). Its change list is shown only for the instance under the camera (the
-- World rows, the review panel, "Placed by hand"), and every render reads its instances itself first, so a changed
-- instance stays queued until it is shown there. It waits until nothing has changed there for half a second (robots
-- build in bursts), but never longer than ten seconds. A request for the whole World (s.world_dirty) queues every
-- instance. Read all at once, every robot build and every pentapod dying in Max's save froze the game for 0.8 s.
local SCAN_QUIET,SCAN_LATEST=30,600
local function next_dirty_cell(p,s,tick)
  local db=R.store()
  if not db then return end
  if s.world_dirty then
    s.world_dirty=false
    s.world_dirty_cells=s.world_dirty_cells or {}
    for _,cell in ipairs(db.cells or {}) do s.world_dirty_cells[cell.id]={first=-SCAN_LATEST,last=-SCAN_LATEST} end
  end
  local dirty=s.world_dirty_cells
  if not dirty then return end
  local shown=s.camera_area and (p.gui.screen[ui.root] or s.override_selected or hand.is_open(p)) and s.camera_area.id
  local found,known
  for _,cell in ipairs(db.cells or {}) do
    local d=dirty[cell.id]
    if d then
      known=true
      if cell.id==shown and (tick-d.last>=SCAN_QUIET or tick-d.first>=SCAN_LATEST) then found=cell;dirty[cell.id]=nil end
    end
  end
  if not known or not next(dirty) then s.world_dirty_cells=nil end
  return found
end
events.on_event(defines.events.on_tick,function(e)
  if attach_test or (test_profile and script.test_arg=='unit') then return end
  if not storage.fabric_patches_rescanned and storage.players then
    -- Patch counts stored by an older version include robot plan progress; count them again once.
    storage.fabric_patches_rescanned=true
    for _,s in pairs(storage.players) do s.world_dirty=true end
  end
  if not storage.fabric_hand_rescanned and storage.players and not storage.fabric_job then
    -- A save of an older version lists what the player built in an instance as a template's patches. Counted again
    -- once, and only when no work is under way: finished work resets the request.
    storage.fabric_hand_rescanned=true
    for _,s in pairs(storage.players) do s.world_dirty=true end
  end
  if not storage.fabric_slot_fills and R.store() then
    -- Once per save: slot previews of an older version become context fills (on_configuration_changed does not
    -- run when only the code changed).
    storage.fabric_slot_fills=true;R.migrate_slot_previews()
  end
  if not storage.fabric_tank_owners and R.store() and not storage.fabric_job then
    -- Once per save: turned storage tanks an older version built have no owner record (`complete_owners`).
    storage.fabric_tank_owners=true
    for _,cell in ipairs(R.store().cells or {}) do R.complete_owners(cell) end
  end
  if e.tick%60==0 then jobs.sweep_marks() end
  if e.tick%10==3 and not storage.fabric_job and R.store() then
    -- The World follows the grid's floor (floor.lua), one block at a time: after a Stitch that changed it, for a new
    -- instance built by robots, and once for the instances of older saves that never got it. Said once, when done.
    local line=R.follow_floor()
    if line then for _,p in pairs(game.players) do if participates(p) then p.print('[Fabric] '..line) end end end
  end
  if (storage.fabric_world_repair_rev or 0)<R.CAPTURE_REV and storage.players and not storage.fabric_job and R.store() and R.store().world_cell_cache_v2 then
    -- Once per save: an older version let a neighbour's outward parts replace an instance's own objects, and built
    -- outward parts around trees. The world is rendered once more by the present rules (Instant build only; in
    -- robots mode it happens with the next change of the world).
    storage.fabric_neighbor_repair=true;storage.fabric_world_repair_rev=R.CAPTURE_REV
    local p
    for _,candidate in pairs(game.players) do if participates(candidate) then p=candidate;break end end
    -- Where two references overlap, the World leaves out what the editor leaves out: every template that has
    -- references is rendered once, which records it (ref.drop), before the World is rendered.
    if p then for _,t in pairs(R.store().templates or {}) do
      if t.committed_refs and t.committed_refs[2] then R.rerender_stored(p,t) end
    end end
    storage.fabric_drop_changed=nil
    if p and R.store().build_mode~='robots' and R.needs_world_repair() then
      p.print('Fabric renders the World once more by its present rules: what a neighbouring instance extends into an instance no longer replaces anything there, nature leaves the land the outward rails reach into, rail signals at an instance\'s edge that were missing are built, and where two references overlap the World builds the piece the template shows.')
      jobs.start_command(p,{action='rebuild_instance'})
    end
  end
  if storage.fabric_drop_changed and not storage.fabric_job and storage.players and R.store() and R.store().world_cell_cache_v2
    and R.store().build_mode~='robots' then
    -- The editor found that the World builds another piece where two references overlap (collect_overlaps).
    storage.fabric_drop_changed=nil
    for _,candidate in pairs(game.players) do if participates(candidate) then
      candidate.print('Fabric renders the World once more: where two references overlap, it builds the piece the template shows.')
      jobs.start_command(candidate,{action='rebuild_instance'});break
    end end
  end
  if e.tick%60==0 and storage.fabric_job and storage.fabric_job.error then
    local owner=game.get_player(storage.fabric_job.player)
    if owner then jobs.refresh_stop_buttons(owner);jobs.keep_on_screen(owner) end
  end
  if storage.fabric_refresh_requested then
    storage.fabric_refresh_requested=nil
    if R.store() and not R.store().attached and R.retire_world_rows() then
      for _,s in pairs(storage.players or {}) do s.pending_order=nil;s.override_selected=nil;s.review_changes=nil end
      for _,p in pairs(game.players) do local panel=p.gui.screen.fabric_ui_overrides;if panel then panel.destroy() end end
    end
    for _,p in pairs(game.connected_players) do if participates(p) then safe(p,function()
      local s=state(p);sync(p,s);
      if not script.active_mods['fabric-ui-test-driver'] and not R.store().attached and R.store().slots_fix_backup~=2 then R.store().slots_fix_backup=2;game.auto_save('fabric-slot-fixes') end
      if not script.active_mods['fabric-ui-test-driver'] and not R.store().attached and not R.store().slots_ui_backup then R.store().slots_ui_backup=true;game.auto_save('fabric-before-slots') end
      if not script.active_mods['fabric-ui-test-driver'] and not R.store().attached and not R.store().responsive_backup then R.store().responsive_backup=true;game.auto_save('fabric-responsive-backup') end
      if not R.store().world_cell_cache_v2 and not storage.fabric_job then R.run_task(p,{kind='world',prime=true}) end
      for _,cell in ipairs(R.store().cells) do R.update_instance_tag(p,cell) end
      if s.parent_template then R.underlay(p,s.parent_template);s.template_dirty=true end;components.meta_bar(p);navigation.show(p,s)
      if not storage.fabric_job and p.gui.screen[ui.root] then ui.build(p,s) end
      if not script.active_mods['fabric-ui-test-driver'] and not R.store().attached and not R.store().test_cleanup_done and not storage.fabric_job then
        game.auto_save('fabric-before-template-cleanup')
        local button=p.gui.top.fabric_cleanup_templates or p.gui.top.add{type='button',name='fabric_cleanup_templates',caption='Cleaning template library',visible=false,tags={action='cleanup_templates'}}
        jobs.start(p,button)
      end
      if not R.store().neighbor_ui_revision and not storage.fabric_job then
        local button=p.gui.top.fabric_neighbor_upgrade or p.gui.top.add{type='button',name='fabric_neighbor_upgrade',caption='Updating neighbor priorities',visible=false,tags={action='neighbor_defaults'}}
        jobs.start(p,button)
      end
    end) end end
  end
  if storage.fabric_job then tick_job();return end
  if R.store() and not R.store().attached and R.store().anchors_follow~=1 then
    for _,p in pairs(game.connected_players) do if participates(p) then safe(p,function() R.repair_anchors(p) end);break end end
  end
  for _,p in pairs(game.connected_players) do
    local s=storage.players and storage.players[p.index]
    if s and s.snapshot_schema then
      if s.placement and s.placement.build and s.placement.build.tick<e.tick then
        local draft=s.placement
        if not draft.queued then
          local build=draft.build
          if jobs.start_command(p,{action='placement_finish',build=build}) then draft.queued=true end
        end
      end
      if e.tick%6==0 then safe(p,function() if W.select_camera(p,s) and p.gui.screen[ui.root] then ui.build(p,s) end end) end
      library.tick(p,s)
      safe(p,function() dismiss.tick(p,s,e.tick,handle_click) end)
      if e.tick%6==0 then
        navigation.instance_status(p,s)
        if s.placement_edit_preview and not p.gui.screen[placement_editor.name] then world.clear(s) end
        world.sync_previews(p,s)
      end
      if s.preview_pending and e.tick>=s.preview_pending.tick then
        local hover=s.preview_pending;s.preview_pending=nil
        if hover.element.valid then safe(p,function() if hover.slot_tags then Slots.preview(p,s,hover.slot_tags) else placement.preview(p,s,hover.id,hover.position) end;s.hover_element=hover.element.index end) end
      end
      if s.template_dirty and s.parent_template then
        s.template_dirty=nil
        safe(p,function()
          review.changes(s.parent_template,true);ui.refresh_summary(p,s)
          if s.reviewing_parent and s.override_selected then review.show(p,s,s.override_selected) end
        end)
      end
      world.tick(s,e.tick)
      if s.slot_drag and e.tick-s.slot_drag.tick>=20 then
        local drag=s.slot_drag;s.slot_drag=nil
        safe(p,function()
          if drag.to~=drag.slot and s.parent_template and not storage.fabric_job then
            local button=p.gui.top.fabric_slot_drop or p.gui.top.add{type='button',name='fabric_slot_drop',visible=false}
            button.tags={action='slot_move',slot=drag.slot,to=drag.to}
            s.slot_delete_ask=nil;s.slot_rename=nil
            jobs.start(p,button,{})
          else ui.layout(p,s,nil,true) end
        end)
      end
      if s.drag and e.tick-s.drag.tick>=45 then
        local drag=s.drag;s.drag=nil;if s.placement then s.placement.order=drag.preview;placement.restore_preview(p,s) else s.pending_order=drag end
        safe(p,function() ui.layout(p,s,nil,true) end)
      end
      -- The parts robots wait on change without a change in the World (a ghost refused): the rows and the open list
      -- are drawn again only when that set changed, which costs nothing while it stands still.
      if e.tick%30==3 and s.workspace=='world' and s.camera_area and not s.drag and not s.pending_order and not s.placement then
        local rev=R.robot_waits_rev()
        if s.waits_rev~=rev then
          s.waits_rev=rev
          safe(p,function() if p.gui.screen[ui.root] then ui.refresh_rows(p,s) end;if s.override_selected and p.gui.screen[review.panel_name] then review.show(p,s,s.override_selected) end end)
        end
      end
      if e.tick%6==0 and s.workspace=='world' and not s.drag and not s.pending_order and not s.placement and (s.world_dirty or s.world_dirty_cells) then
        safe(p,function() local cell=next_dirty_cell(p,s,e.tick);if not cell then return end;R.scan_patches({cell});if p.gui.screen[ui.root] then ui.refresh_rows(p,s) end;if s.override_selected then review.show(p,s,s.override_selected) end;hand.refresh(p,s) end)
      end
    end
  end
end)
events.on_event(defines.events.on_player_created,function(e)
  if attach_test or (test_profile and script.test_arg=='unit') then return end
  local p=game.get_player(e.player_index)
  if test_profile then
    safe(p,function()
      sandbox(p)
      if builder_test then return end
      local s=state(p);sync(p,s)
      if s.parent_template then R.underlay(p,s.parent_template);s.template_dirty=true end
      components.meta_bar(p);navigation.show(p,s)
    end)
  end
end)
events.on_event('fabric-ui-reload',function(e)
  local player = game.get_player(e.player_index)
  if player and player.admin and participates(player) then game.reload_mods() end
end)
events.on_event('fabric-ui-open',function(e)
  local player = game.get_player(e.player_index)
  if player and can_open(player) then safe(player,function() open_editor(player,state(player)) end) end
end)
for key,d in pairs{left={-1,0},right={1,0},up={0,-1},down={0,1}} do
  events.on_event('fabric-placement-'..key,function(e)
    local p=game.get_player(e.player_index)
    if p and participates(p) and not storage.fabric_job then safe(p,function() placement.nudge(p,state(p),d[1],d[2]) end) end
  end)
end
events.on_event('fabric-keep-piece',function(e)
  local p=game.get_player(e.player_index)
  if not (p and participates(p)) or storage.fabric_job then return end
  if p.cursor_stack and p.cursor_stack.valid_for_read or p.cursor_ghost then return end
  local s=state(p);local template=s.workspace=='collection' and s.parent_template
  local ghost=p.selected;local index=template and R.overlap_at(template,ghost)
  if not (template and index and ghost) then return end
  local text='Kept: [entity='..ghost.ghost_name..']'
  safe(p,function()
    R.choose_overlap(p,template,index,'blocked');review.changes(template,true);refresh(p,s)
    p.create_local_flying_text{text=text,create_at_cursor=true}
  end)
end)
events.on_event('fabric-ui-screenshot',function(e) local p=game.get_player(e.player_index);game.take_screenshot{player=p,show_gui=true,path='fabric-ui/'..game.tick..'.png'} end)
handle_click=function(e)
  if job_button and job_button(e) then return end
  if e.command then
    local player=assert(game.get_player(e.player_index),'Unknown player')
    assert(participates(player),'Your force does not own this Fabric workspace.')
  end
  if e.command and e.command.action=='slot_apply' and e.command.ref_id then
    local player=assert(game.get_player(e.player_index),'Unknown player')
    local workspace=storage.players and storage.players[player.index]
    if workspace then world.clear(workspace) end
    return slot_commands.execute(player,e.command)
  end
  if e.command and template_commands.supports(e.command.action) then
    template_commands.execute(assert(game.get_player(e.player_index),'Unknown player'),e.command)
    -- The count of pending changes follows a Stitch at once, not only when the World's work behind it is done:
    -- stopped there, the editor still said "1 pending changes" for what was already stored (fuzz, seed 33).
    if e.command.action=='edit_commit' then
      for _,p in pairs(game.players) do
        local s=storage.players and storage.players[p.index]
        if s and s.parent_template then ui.refresh_summary(p,s) end
      end
    end
    return
  end
  if e.command and instance_commands.supports(e.command.action) then
    storage.fabric_job.result=instance_commands.execute(assert(game.get_player(e.player_index),'Unknown player'),e.command)
    return
  end
  if e.command and e.command.action=='placement_finish' then
    local player=assert(game.get_player(e.player_index),'Unknown player')
    local s=storage.players[player.index]
    local draft=s and s.placement
    if not (draft and draft.queued and draft.build and draft.build.tick==e.command.build.tick) then return end
    draft.build=e.command.build
    for _,entity in ipairs(draft.built or {}) do if entity.valid then entity.destroy() end end
    if draft.parent and draft.before then R.render_editor(player,draft.parent,draft.before) end
    -- A mirrored paste of a template that may only turn is refused without ending the placement: the template
    -- stays in the cursor and the player places it again. (A refusal that closed it lost the whole placement.)
    local allowed,reason=placement.check_transform(draft.template.id,draft.build)
    if not allowed and draft.free then
      draft.build=nil;draft.queued=nil;draft.built=nil;draft.before=nil
      player.print('[Fabric] Not placed: '..reason..' Press F or G to undo the mirroring and click again; Q cancels.')
      return
    end
    player.clear_cursor()
    placement.finish(player,s,draft.build.position)
    return
  end
  if e.command and e.command.action=='place_template' then
    local reference=commands_api.place(assert(game.get_player(e.player_index),'Unknown player'),e.command)
    storage.fabric_job.result={reference_id=reference.id}
    return
  end
  if not e.command and (not e.element or not e.element.valid or (not test_profile and e.element.get_mod()~=script.mod_name)) then return end
  local p=game.get_player(e.player_index)
  if not p or not participates(p) then return end
  safe(p,function()
    local s=state(p);local t=e.command or e.element.tags
    if t.action and not e.command then pcall(function() -- what was clicked, for reading a test session afterwards
      local el=e.element;local caption=el and el.valid and type(el.caption)=='string' and el.caption or ''
      log('[Fabric click] tick '..game.tick..' '..t.action..' "'..caption..'" '..helpers.table_to_json(t):sub(1,240)
        ..' in '..tostring(s.workspace)..(s.parent_template and (' template "'..s.parent_template.name..'"') or '')
        ..(s.camera_area and s.camera_area.name and (' instance "'..s.camera_area.name..'"') or '')
        ..' mode '..tostring(R.store().build_mode))
    end) end
    ui.raise_rows(p,s)
    local job=storage.fabric_job
    if job and not job.executing then
      -- A click while work is under way or stopped says why nothing happens, and shows the stopped panel.
      if not e.command then
        local panel=p.gui.screen.fabric_loading
        if panel and panel.valid then panel.bring_to_front() end
        pcall(function() p.create_local_flying_text{create_at_cursor=true,text=job.error
          and 'Fabric is stopped: choose a way on in its panel first'
          or 'Fabric is still building: this works once it is done'} end)
      end
      return
    end
    if t.action=='slot_eligible' and not e.data then return end
    if t.action=='slot_assign' and not e.data then e.data={value=t.value} end
    local expensive={cleanup_templates=true,edit_commit=true,edit_discard=true,change_reset=true,patch_accept=true,patch_commit=true,patch_discard=true,
      hand_stitch=true,placement_confirm=true,apply_order=true,remove_confirm=true,metadata_save=true,rebuild_instance=true,create_instance=true,instance_delete=true,slot_apply=true,slot_delete=true,slot_move=true,anchor_apply=true,edit_checkout=true,edit_bind_blueprint=true,edit_refresh_blueprint=true}
    if not job and (t.action=='slot_add' or t.action=='slot_eligible') then local count=#(s.parent_template.slot_definitions or {})+(t.action=='slot_add' and 1 or 0);local eligible=t.action=='slot_eligible' and e.data.value or false;local ok,reason=Slots.can_configure(s.parent_template,count,eligible);if not ok then p.print(reason);refresh(p,s);return end end
    if t.action=='metadata_save' and not job then local ok,reason=metadata.validate(p);if not ok then p.print(reason);return end end
    if not job and (t.action=='change_reset' or t.action=='patch_accept' or t.action=='patch_commit' or t.action=='patch_discard')
      and review.blocked_in_robot_mode(s,t.id) then p.print('[Fabric] '..review.robot_mode_reason);return end
    if expensive[t.action] and not job then
      if t.action=='edit_checkout' then
        local version_picker=e.element.parent.version_picker
        t.version=version_picker.tags.versions[version_picker.selected_index]
      elseif t.action=='edit_bind_blueprint' then
        t.blueprint_label=e.element.parent.blueprint_label.text
      end
      local command=template_commands.supports(t.action) and template_commands.prepare(t) or nil
      if t.action=='slot_apply' then
        command=slot_commands.from_draft(s,t.id)
        if not command then return end
      end
      if command then world.clear(s) end -- UI feedback belongs to this adapter.
      jobs.start(p,e.element,e.data,command);return
    end
    if not t.action then
      local el=e.element
      while el and el.valid do
        if el.tags.fabric_ui_row and e.element.name~='grip' then
          if s.placement and el.tags.id==placement.draft_id then placement.locate(p,s);return end
          s.review_slot=nil;s.reviewing_parent=nil;world.focus(p,s,el.tags.id);review.show(p,s,el.tags.id);return
        elseif el.tags.override_change then review.preview(p,s,el.tags.id,el.tags.change,true);return
        elseif el.name==ui.root then ui.raise_rows(p,s);return end
        el=el.parent
      end
      return
    end
    local a=t.action;local before=shown(p,s)
    if a=='neighbor_defaults' then R.neighbors();R.rebuild_world(p);R.store().neighbor_ui_revision=1
    elseif a=='cleanup_templates' then
      placement.close(p,s);world.clear(s);ui.close(p);s.override_selected=nil;s.reviewing_parent=nil;s.pending_slots=nil;s.pending_order=nil
      cleanup.run(p);sync(p,s)
    elseif a=='reload' then if p.admin then game.reload_mods() end
    elseif a=='world' or a=='collection' then if a=='collection' and not R.store().attached then sandbox(p) end;placement.close(p,s);s.pending_slots=nil;s.pending_order=nil;s.pending_neighbors=nil;W.switch(p,s,a);ui.close(p)
    elseif a=='edit_current' then open_editor(p,s)
    elseif a=='fabric_controls_close' then navigation.close(p,s)
    elseif a=='anchor_cancel' then Slots.cancel(p,s);if p.gui.screen[ui.root] then ui.build(p,s) end
    elseif a=='link_pick' then if s.anchor_pick then Slots.cancel(p,s) end;R.links.pick(p,s);if p.gui.screen[ui.root] then ui.build(p,s) end
    elseif a=='link_cancel' then R.links.cancel(s);if p.gui.screen[ui.root] then ui.build(p,s) end
    elseif a=='link_unmark' then if s.parent_template then R.links.unmark(s.parent_template,t.key) end;refresh(p,s)
    elseif a=='slot_anchor_pick' then Slots.pick(p,s,t.slot);if p.gui.screen[ui.root] then ui.build(p,s) end
    elseif a=='slot_patches' then s.reviewing_parent=nil;s.review_slot=t.slot;review.show(p,s,t.id)
    elseif a=='slot_preview_open' then Slots.author_picker(p,s,t.slot)
    elseif a=='slot_preview_pick' then
      local panel=p.gui.screen.fabric_template_picker;if panel then panel.destroy() end;s.slot_picker=nil
      Slots.author_select(p,s,t.slot,t.value);refresh(p,s)
    elseif a=='slot_preview_remove' then
      if s.parent_template then world.clear(s);Slots.fill(p,s,t.slot,0);refresh(p,s) end
    elseif a=='slot_open' then Slots.picker(p,s,t.id,t.slot)
    elseif a=='slot_pass' then
      -- Whether a reference's slot is passed on is an edit of the template: pending until Stitch, undone by Discard.
      local host=s.parent_template
      for _,ref in ipairs(host and host.children or {}) do if ref.id==t.id then
        local key=tostring(t.slot);ref.slots_kept=ref.slots_kept or {}
        if ref.slots_kept[key] then ref.slots_kept[key]=nil else ref.slots_kept[key]=true end
        if not next(ref.slots_kept) then ref.slots_kept=nil end
        host.review_cache=nil
      end end
      ui.refresh_rows(p,s);ui.refresh_summary(p,s)
    elseif a=='slot_picker_close' then local panel=p.gui.screen.fabric_template_picker;if panel then panel.destroy() end;s.slot_picker=nil;Slots.preview_drafts(p,s)
    elseif a=='slot_assign' and s.parent_template and s.workspace=='collection' then
      -- In a template editor a reference's slot is filled by a slot fill of the template: a reference of its own,
      -- context by default, with the switches of a reference (Slots.fill). An older fill stored on the reference
      -- itself is taken out with it.
      local panel=p.gui.screen.fabric_template_picker;if panel then panel.destroy() end;s.slot_picker=nil;world.clear(s)
      local host=s.parent_template
      for _,ref in ipairs(host.children) do if ref.id==t.id and ref.slot_assignments and ref.slot_assignments[t.slot] then
        ref.slot_assignments=S.copy(ref.slot_assignments);ref.slot_assignments[t.slot]=nil
      end end
      Slots.fill(p,s,'r'..t.id..'.'..tostring(t.slot),e.data.value)
      ui.refresh_rows(p,s);refresh(p,s)
    elseif a=='slot_assign' then
      local panel=p.gui.screen.fabric_template_picker;if panel then panel.destroy() end;s.slot_picker=nil;world.clear(s)
      Slots.draft(p,s,t.id,t.slot,e.data.value)
      -- In a template editor the choice takes effect at once, like every edit there: the reference is then drawn
      -- with it (as ghosts or built) and checked for conflicts. Only the World keeps the choice as a draft until
      -- Apply, because there it costs building.
      local draft=s.parent_template and s.pending_slots and s.pending_slots[t.id]
      if draft then s.pending_slots[t.id]=nil;world.clear(s);R.assign_slots(p,s,t.id,draft.assignments) end
      ui.refresh_rows(p,s)
    elseif a=='slot_apply' then
      local draft=s.pending_slots and s.pending_slots[t.id];world.clear(s)
      if draft then R.assign_slots(p,s,t.id,draft.assignments);s.pending_slots[t.id]=nil end
    elseif a=='slot_add' then Slots.configure(s.parent_template,#(s.parent_template.slot_definitions or {})+1,false);R.store().slot_revision=(R.store().slot_revision or 0)+1;refresh(p,s)
    elseif a=='slot_delete' then s.slot_delete_ask=nil;s.slot_rename=nil;Slots.remove(s.parent_template,t.slot);R.refresh_metadata(p,s.parent_template)
    elseif a=='slot_delete_ask' then s.slot_delete_ask={template=s.parent_template.id,slot=t.slot};s.slot_rename=nil;refresh(p,s)
    elseif a=='slot_delete_cancel' then s.slot_delete_ask=nil;refresh(p,s)
    elseif a=='slot_move' then s.slot_delete_ask=nil;s.slot_rename=nil;Slots.move(s.parent_template,t.slot,t.to);R.refresh_metadata(p,s.parent_template)
    elseif a=='slot_rename_open' then s.slot_rename={template=s.parent_template.id,slot=t.slot};s.slot_delete_ask=nil;refresh(p,s)
    elseif a=='slot_rename_save' then
      local field=e.element and e.element.valid and e.element.parent and e.element.parent.slot_label
      if field and field.type=='textfield' then Slots.rename(s.parent_template,t.slot,field.text) end
      s.slot_rename=nil;R.store().slot_revision=(R.store().slot_revision or 0)+1;refresh(p,s)
    elseif a=='slot_eligible' then Slots.configure(s.parent_template,#(s.parent_template.slot_definitions or {}),e.data.value);R.store().slot_revision=(R.store().slot_revision or 0)+1;refresh(p,s)
    elseif a=='anchor_apply' then R.refresh_metadata(p,R.template(e.data.id))
    elseif a=='create_instance' then
      local cell=R.create_instance(p,t.position or p.position)
      if job and cell then job.result={cell_id=cell.id} end
      sync(p,s);refresh(p,s)
    elseif a=='instance_delete_ask' then
      local cell=s.camera_area
      if cell then
        R.scan_patches({cell})
        local counts=InstanceDelete.counts(R,cell,p.force)
        counts.cell=cell.id;s.instance_delete_ask=counts
      end
      refresh(p,s)
    elseif a=='instance_delete_cancel' then s.instance_delete_ask=nil;refresh(p,s)
    elseif a=='instance_delete' then
      s.instance_delete_ask=nil
      R.delete_instance(p,t.id,t.keep_hand)
      if not job then sync(p,s);refresh(p,s) end
    elseif a=='show_usages' then usages.show(p,s)
    elseif a=='usages_close' then usages.close(p)
    elseif a=='usage_focus' then usages.focus(p,s,t.index);ui.build(p,s)
    elseif a=='toggle_neighbors' then
      local cell=s.camera_area
      if cell then
        local current=s.pending_neighbors;if current==nil then current=cell.neighbors_expanded or false end
        s.pending_neighbors=not current
        if s.pending_neighbors==(cell.neighbors_expanded or false) then s.pending_neighbors=nil end
        ui.refresh_rows(p,s)
      end
    elseif a=='library' then library.show(p,s)
    elseif a=='library_close' then library.close(p)
    elseif a=='library_select' then
      -- Templates are edited in the map editor (what is placed is built at once, previews are drawn). Opening one
      -- straight from the World, by a slot's Edit button or a tab, must switch there like the Edit button does.
      if not R.store().attached then sandbox(p) end
      placement.close(p,s);s.pending_slots=nil;s.pending_order=nil;s.pending_neighbors=nil;library.close(p);W.focus_template(p,s,t.id);ui.build(p,s)
    elseif a=='template_new' then metadata.show(p,s,true)
    elseif a=='metadata_open' then metadata.show(p,s)
    elseif a=='metadata_close' then metadata.close(p)
    elseif a=='category_new' then metadata.new_category(p)
    elseif a=='category_close' then metadata.close_category(p)
    elseif a=='category_create' then metadata.create_category(p,s)
    elseif a=='metadata_save' then
      local saved,created=metadata.save(p,s)
      if saved then if created then library.close(p);ui.build(p,s) end;refresh(p,s);if p.gui.screen[library.name] then library.show(p,s) end end
    elseif a=='fabric_settings' then settings.show(p)
    elseif a=='settings_close' then settings.close(p)
    elseif a=='settings_apply' then settings.apply(p);refresh(p,s)
    elseif a=='ref_member' then
      if s.parent_template then R.toggle_reference_member(p,s.parent_template,t.id);s.parent_template.review_cache=nil;review.changes(s.parent_template,true);ui.refresh_rows(p,s);refresh(p,s) end
    elseif a=='ref_toggle' or a=='ref_built' then
      -- The pointer rests on the row: drop its hover preview first, or a hidden reference stays on screen until
      -- the pointer leaves.
      if s.parent_template then
        world.clear(s);s.highlight_id=nil
        if a=='ref_built' then R.toggle_reference_built(p,s.parent_template,t.id) else R.toggle_reference(p,s.parent_template,t.id) end
        ui.refresh_rows(p,s)
        if Slots.fill_ref and (function() for _,r in ipairs(s.parent_template.children) do if r.id==t.id then return type(r.slot)=='number' end end end)() then refresh(p,s) end -- a fill of an own slot sits in the slot list
      end
    elseif a=='toggle_underlay' then
      local template=s.parent_template
      if template then
        R.toggle_grid(p,template)
        ui.refresh_rows(p,s) -- the grid row, and a hidden row says whether its template stands here anyway, with the base grid
      end
    elseif a=='grid_built' then
      if s.parent_template then R.toggle_grid_built(p,s.parent_template);ui.refresh_rows(p,s) end
    elseif a=='grid_floor' then
      -- The grid's floor: an edit, counted and stored by Stitch (floor.lua), so the summary and its count follow.
      local template=s.parent_template
      if template and R.floor_grid(template) then R.floor.toggle(template,R.floor_grid(template));refresh(p,s) end
    elseif a=='restore_grid' then
      if s.parent_template then
        local line=R.restore_grid(p,s.parent_template)
        if line then p.print('[Fabric] '..line);pcall(function() p.create_local_flying_text{text=line,create_at_cursor=true} end) end
        ui.refresh_rows(p,s)
      end
    elseif a=='template_changes' then
      if s.parent_template then s.reviewing_parent=true;review.edit(p,s,s.parent_template.id,nil,'edit_start') end
    elseif a=='edit_start' or a=='edit_exit' then
      review.edit(p,s,t.id,nil,a);sync(p,s);ui.refresh_summary(p,s);ui.refresh_rows(p,s)
    elseif a=='change_reset' or a=='patch_accept' or a=='patch_commit' or a=='patch_discard' then
      review.edit(p,s,t.id,t.change,a);sync(p,s);ui.refresh_summary(p,s);ui.refresh_rows(p,s)
    elseif a=='change_goto' then review.go_to(p,s,t.id,t.change)
    elseif a=='hand_open' then
      -- One panel beside the Edit window at a time: the hand-built list and a template's patches take turns.
      if hand.is_open(p) then hand.close(p,s) else if p.gui.screen[review.panel_name] then review.close(p,s) end;hand.show(p,s) end
      ui.refresh_rows(p,s)
    elseif a=='hand_close' then hand.close(p,s);ui.refresh_rows(p,s)
    elseif a=='hand_pick' then hand.pick(p,s)
    elseif a=='hand_clear' then hand.clear_selection(p,s)
    elseif a=='hand_stitch' then hand.stitch(p,s);sync(p,s);ui.refresh_summary(p,s);ui.refresh_rows(p,s)
    elseif a=='overrides_close' then review.close(p,s)
    elseif a=='patch_template' then
      for _,ref in ipairs(s.items) do if ref.id==t.id and ref.template_id then
        local source=s.review_slot and ref.slot_assignments and ref.slot_assignments[s.review_slot] or ref.template_id;review.close(p,s);W.focus_template(p,s,source);ui.build(p,s);break
      end end
    elseif a=='rebuild_instance' then R.rebuild_world(p);refresh(p,s)
    elseif a=='overlap_win' then
      local template=s.workspace=='collection' and s.parent_template
      if not template then p.print('[Fabric] Choosing a piece works in the template editor; open the template first.')
      else
        local said=R.choose_overlap(p,template,t.index,t.side);review.changes(template,true);refresh(p,s)
        if said then p.print('[Fabric] '..said) end
      end
    elseif a=='overlap_goto' then
      local template=s.parent_template;local area=s.workspace=='collection' and template and template.area
      local o=area and (area.overlaps or {})[t.index]
      if area and o then world.go_there(p,R.store().collection_surface,{x=area.center.x+o.position.x,y=area.center.y+o.position.y}) end
    elseif a=='neighbor_goto' then
      review.neighbor_go_to(p,s,t.index)
    elseif a=='wait_goto' then
      review.wait_go_to(p,s,t.index)
    elseif a=='apply_order' then
      local order=s.pending_order;s.pending_order=nil;s.drag=nil
      if s.pending_neighbors~=nil and s.camera_area then s.camera_area.neighbors_expanded=s.pending_neighbors;s.pending_neighbors=nil;if not s.camera_area.neighbors_expanded then R.collapse_neighbors(s.camera_area) end end
      if order then R.apply_order(p,s,order.preview) else R.rebuild_world(p) end;refresh(p,s)
    elseif a=='add' then
      if s.parent_template or s.camera_area then s.pending_order=nil;placement.show(p,s);ui.refresh_rows(p,s) else p.print('Move the camera into an instance or template first.') end
    elseif a=='placement_edit' then
      local cell=s.camera_area
      if cell then
        for _,reference in ipairs(cell.items) do
          if reference.id==t.id and not reference.origin and not reference.neighbor then
            placement_editor.show(p,s,cell,reference)
            break
          end
        end
      end
    elseif a=='placement_edit_apply' or a=='placement_edit_unlink' then
      local command=instance_commands.prepare(placement_editor.read(e.element))
      if jobs.start(p,e.element,nil,command) then
        storage.fabric_job.close_panels[placement_editor.name]=true
        if s.placement_edit_preview then world.clear(s) end
      end
    elseif a=='placement_edit_close' then placement_editor.close(p,s)
    elseif a=='placement_positions' then placement.positions(p,s)
    elseif a=='placement_position_pick' then placement.position_pick(p,s,t.index)
    elseif a=='placement_offset' then if not storage.fabric_job then placement.nudge(p,s,t.dx,t.dy) end
    elseif a=='placement_toggle_preview' then s.placement.preview_enabled=not s.placement.preview_enabled;placement.restore_preview(p,s)
      if e.element and e.element.valid then local on=s.placement.preview_enabled and true or false;e.element.toggled=on;e.element.tooltip=on and 'The placement preview is shown. Click to hide it.' or 'The placement preview is hidden. Click to show it.' end
    elseif a=='placement_picker' then placement.picker(p,s);if not p.gui.screen.fabric_template_picker and s.pending_slots then Slots.preview_drafts(p,s) end
    elseif a=='placement_pick' then placement.pick(p,s,t.index);ui.refresh_rows(p,s)
    elseif a=='placement_close' then placement.close(p,s);ui.refresh_rows(p,s)
    elseif a=='placement_confirm' then if placement.confirm(p,s) then refresh(p,s) end
    elseif a=='remove' then s.remove_ask={id=t.id,workspace=s.workspace};ui.refresh_rows(p,s)
    elseif a=='remove_cancel' then s.remove_ask=nil;ui.refresh_rows(p,s)
    elseif a=='remove_confirm' then
      s.remove_ask=nil
      s.pending_order=nil;s.drag=nil
      R.remove_reference(p,s,t.id);sync(p,s);ui.refresh_rows(p,s)
    elseif a=='tuning' then ui.show_tuning(p,s)
    elseif a=='tune' then ui.adjust(p,s,e.element)
    elseif a=='tab_close' then
      for i,id in ipairs(s.open_templates or {}) do if id==t.id then table.remove(s.open_templates,i);break end end
    elseif a=='close' then if s.placement then placement.close(p,s) end
      local picker=p.gui.screen.fabric_template_picker;if picker then picker.destroy() end;s.slot_picker=nil;s.pending_slots=nil;s.pending_order=nil;s.pending_neighbors=nil;s.drag=nil;s.location=p.gui.screen[ui.root].location;world.clear(s);ui.close(p)
    end
    if before and shown(p,s)~=before then close_children(p,s) end
    ui.raise_rows(p,s)
  end)
end
events.on_event(defines.events.on_gui_click,function(e)
  handle_click(e)
  -- A window opened by the click is the newest: E closes it first.
  local p=not e.command and e.player_index and game.get_player(e.player_index)
  local s=p and storage.players and storage.players[p.index]
  if s and s.snapshot_schema then dismiss.sync(p,s) end
end)
-- E and Escape, as the player has them bound: confirms that a Fabric window the game just closed was closed by a key.
for _,name in ipairs{'fabric-dismiss-character','fabric-dismiss-menu'} do
  events.on_event(name,function(e)
    local p=game.get_player(e.player_index);local s=p and storage.players and storage.players[p.index]
    if s and participates(p) then safe(p,function() dismiss.key(p,s,handle_click) end) end
  end)
end
events.on_event(defines.events.on_gui_hover,function(e)
  if not e.element.valid then return end
  local p=game.get_player(e.player_index);local s=storage.players and storage.players[p.index];if not s then return end
  local el=e.element
  if storage.fabric_job then return end
  if el.tags.preview_slot or el.tags.preview_create then s.preview_pending={element=el,slot_tags=el.tags,tick=game.tick+20};return end
  if el.tags.preview_template then s.preview_pending={element=el,id=el.tags.preview_template,position=el.tags.preview_position,tick=game.tick+20};return end
  while el and el.valid do
    if el.tags.preview_anchor~=nil then safe(p,function() Slots.highlight_anchor(p,s,el.tags.preview_anchor);s.hover_element=e.element.index end);return end
    if el.tags.fabric_ui_row and s.pending_slots and next(s.pending_slots) then Slots.preview_drafts(p,s);s.hover_element=e.element.index;return end
    if el.tags.fabric_ui_row and s.placement then return end
    if el.tags.fabric_ui_row then safe(p,function() world.highlight(p,s,el.tags.id);s.hover_element=e.element.index end);return
    elseif el.tags.override_change then safe(p,function() review.preview(p,s,el.tags.id,el.tags.change,false);s.hover_element=e.element.index end);return
    elseif el.tags.hand_kind then safe(p,function() hand.hover(p,s,el.tags.hand_kind);s.hover_element=e.element.index end);return
    elseif el.name==ui.root then ui.raise_rows(p,s);return end
    el=el.parent
  end
end)
events.on_event(defines.events.on_gui_leave,function(e)
  local s=storage.players and storage.players[e.player_index]
  if s and e.element.valid then
    if s.preview_pending and s.preview_pending.element==e.element then s.preview_pending=nil end
    if s.hover_element==e.element.index then
      local p=game.get_player(e.player_index)
      safe(p,function()
      world.clear(s)
      hand.leave(p,s)
      if s.author_hover and s.parent_template then s.author_hover=nil;R.underlay(p,s.parent_template) end
      if s.pending_slots and next(s.pending_slots) then
        if s.placement and not s.placement.template then placement.restore_preview(p,s) end
        Slots.preview_drafts(p,s)
      elseif s.placement then placement.restore_preview(p,s)
      elseif s.override_selected then review.preview(p,s,s.override_selected) end
      end)
    end
  end
end)
events.on_event(defines.events.on_gui_selection_state_changed,function(e)
  if not e.element.valid or (not test_profile and e.element.get_mod()~=script.mod_name) then return end
  local p=game.get_player(e.player_index)
  local a=e.element.tags.action
  if not p or not participates(p) or not a then return end
  safe(p,function()
    local s=state(p)
    if a=='slot_assign' then jobs.start(p,e.element,{value=e.element.tags.ids[e.element.selected_index]})
    elseif a=='placement_template' or a=='placement_position' then placement.refresh(p,s);ui.refresh_rows(p,s)
    elseif a=='placement_transform_preview' and not storage.fabric_job then placement.restore_preview(p,s)
    elseif a=='placement_edit_preview' and not storage.fabric_job then placement_editor.preview(p,s)
    elseif a=='metadata_layout' then metadata.layout(p)
    elseif a=='hand_target' then hand.choose(p,s,e.element.selected_index)
    elseif a=='tuning_target' then ui.select_tuning(p,s,e.element.selected_index)
    elseif a=='highlight_style' then world.set_style(p,s,e.element.selected_index) end
  end)
end)
events.on_event(defines.events.on_gui_text_changed,function(e)
  if not e.element.valid or (not test_profile and e.element.get_mod()~=script.mod_name) then return end
  local action=e.element.tags.action
  if action=='blueprint_label_typed' then
    local button=e.element.parent and e.element.parent.bind_blueprint
    if button and button.valid then review.bind_state(button,e.element.text,e.element.tags.pending) end
    return
  end
  if storage.fabric_job then return end
  if action~='placement_search' and action~='placement_edit_preview' then return end
  local p=game.get_player(e.player_index)
  if not p or not participates(p) then return end
  safe(p,function()
    local s=state(p)
    if action=='placement_edit_preview' then placement_editor.preview(p,s)
    else s.preview_pending=nil;placement.fill_picker(p,s) end
  end)
end)
-- Enter in a slot's name field saves the name, as the check mark beside it does.
events.on_event(defines.events.on_gui_confirmed,function(e)
  local field=e.element
  if not (field and field.valid and field.tags.rename_slot) or (not test_profile and field.get_mod()~=script.mod_name) then return end
  local save=field.parent and field.parent.slot_rename
  if save and save.valid then handle_click{player_index=e.player_index,element=save} end
end)
events.on_event(defines.events.on_gui_checked_state_changed,function(e)
  if not e.element.valid or (not test_profile and e.element.get_mod()~=script.mod_name) then return end
  local player=game.get_player(e.player_index)
  if not player or not participates(player) then return end
  if e.element.tags.action=='slot_eligible' then
    handle_click{player_index=player.index,element=e.element,data={value=e.element.state}}
  elseif e.element.tags.action=='placement_transform_preview' or e.element.tags.action=='placement_edit_preview' then
    if storage.fabric_job then return end
    safe(player,function()
      local s=state(player)
      if e.element.tags.action=='placement_edit_preview' then placement_editor.preview(player,s)
      else placement.restore_preview(player,s) end
    end)
  elseif e.element.tags.action=='instant_build' then
    local db=R.store()
    if not db or not db.sandbox or db.attached then return end
    if storage.fabric_job and not storage.fabric_job.robot_progress then
      e.element.state=db.build_mode=='instant'
      player.print('Wait for the current Fabric step before changing build mode.')
      return
    end
    local mode=e.element.state and 'instant' or 'robots'
    if mode=='instant' and R.has_robot_work() then
      -- Robots short of materials would never finish these plans, and Instant build exists for exactly that case.
      e.element.state=false
      local done=R.finish_robot_work_instantly(player)
      player.print('[Fabric] Finishing the open robot plans at once ('..done..' steps). Instant build switches on when they are closed.')
      return
    end
    R.set_build_mode(mode)
    storage.fabric_refresh_requested=true
  end
end)
events.on_event(defines.events.on_gui_opened,function(e)
  local s=storage.players and storage.players[e.player_index]
  if s then dismiss.opened(game.get_player(e.player_index),s,e) end
  if s and s.link_pick and e.entity then local p=game.get_player(e.player_index);safe(p,function() if R.links.select(p,s,e.entity,Slots.own_under) then refresh(p,s) end end);return end
  if s and s.anchor_pick and e.entity then local p=game.get_player(e.player_index);safe(p,function() local id=Slots.select(p,s,e.entity);if id then local button=p.gui.top.fabric_anchor_apply or p.gui.top.add{type='button',name='fabric_anchor_apply',visible=false,tags={action='anchor_apply'}};jobs.start(p,button,{id=id}) end end) end
end)
events.on_event(defines.events.on_gui_location_changed,function(e)
  if not e.element.valid then return end
  local p=game.get_player(e.player_index);local s=storage.players and storage.players[p.index];if not s then return end
  safe(p,function()
    if e.element.name==ui.root then s.location=e.element.location;ui.layout(p,s,nil,true)
    elseif e.element.tags.fabric_slot_grip then
      -- A slot grip being dragged: say where the slot would go; it is dropped once the grip rests (on_tick).
      local slot=e.element.tags.fabric_slot_grip;local to=ui.slot_drop(p,s,slot,e.element.location.y)
      s.slot_drag={slot=slot,to=to,tick=game.tick}
      local t=s.parent_template;local def=t and (t.slot_definitions or {})[to]
      e.element.where.caption=to==slot and 'stays here' or ('→ place '..to..(def and (' ('..(def.name or ('Slot '..to))..' moves '..(to<slot and 'down' or 'up')..')') or ''))
      e.element.where.visible=true
    elseif e.element.tags.fabric_ui_row then if s.placement and e.element.tags.id~=placement.draft_id then ui.layout(p,s,nil,true);return end;s.drag=s.drag or {id=e.element.tags.id};s.drag.tick=game.tick;ui.move(p,s,e.element.tags.id,e.element.location.y) end
  end)
end)
events.on_event(defines.events.on_player_changed_surface,function(e)
  local p=game.get_player(e.player_index);local s=storage.players and storage.players[p.index]
  if s and s.snapshot_schema then safe(p,function() if W.sync(p,s) then close_children(p,s);ui.close(p) end end) end
end)
events.on_event(defines.events.on_lua_shortcut,function(e)
  if e.prototype_name=='fabric-ui-library' then
    local p=game.get_player(e.player_index)
    if p and can_open(p) then safe(p,function() navigation.toggle(p,state(p)) end) end
  end
end)
events.on_event(defines.events.on_pre_build,function(e)
  local p=game.get_player(e.player_index);local s=storage.players and storage.players[p.index]
  if s and s.placement and not s.placement.queued and s.placement.free and (not s.placement.cursor or s.placement.cursor==placement.tool) then
    local transform={direction=e.direction,flip_horizontal=e.flip_horizontal,flip_vertical=e.flip_vertical}
    -- Native 2x2 absolute snapping rotates/mirrors around the grid square's
    -- center (1,1), while stored references transform around their origin.
    local pivot=S.point({x=1,y=1},transform)
    -- The game snaps the blueprint to the 2x2 grid square the cursor is in; e.position is the cursor itself.
    -- Taken unsnapped, a click on an odd tile stored the reference one tile off from its ghost. (Max, 2026-12-03:
    -- "Der Ghost ist immer 1 versetzt zu dem, wie es dann wirklich geplaced wird.")
    local cx,cy=math.floor(e.position.x/2)*2,math.floor(e.position.y/2)*2
    local position={x=cx+1-pivot.x,y=cy+1-pivot.y}
    s.placement.build={position=position,direction=e.direction,flip_horizontal=e.flip_horizontal,flip_vertical=e.flip_vertical,tick=e.tick}
    s.placement.built={}
    if s.parent_template then s.placement.before=R.capture(s.parent_template) end
  end
end)
events.on_event(defines.events.on_player_selected_area,function(e)
  placement.select(storage.players and storage.players[e.player_index],e)
  local p=game.get_player(e.player_index);local s=storage.players and storage.players[e.player_index]
  if p and s then safe(p,function() hand.select(p,s,e) end) end
end)
-- Which instances a change in the World touches: those whose square holds one of the points. Reading an instance
-- again costs 50 to 280 ms (a blueprint of its square), so a change outside every square reads nothing.
local function cells_at(db,points)
  local out={}
  for _,cell in ipairs(db.cells or {}) do
    local b=cell.bounds
    if b then for _,p in ipairs(points) do
      if p.x>=b.left_top.x-1 and p.x<=b.right_bottom.x+1 and p.y>=b.left_top.y-1 and p.y<=b.right_bottom.y+1 then
        out[#out+1]=cell.id;break
      end
    end end
  end
  return out
end
local function mark_workspace_dirty(surface,entity,tiles)
  local db=R.store()
  if not db or not surface then return end
  local key=surface==db.world_surface and 'world_dirty' or surface==db.collection_surface and 'template_dirty'
  if not key then return end
  local cells
  if key=='world_dirty' and (entity or tiles) then
    -- An instance holds only objects of the player's force: a pentapod dying or a tree mined there changes nothing
    -- Fabric reads. In Max's save every such event read all five instances again (0.8 s).
    if entity and entity.force.index~=game.forces[db.force_index or 'player'].index then return end
    local points={}
    if entity then points[1]=entity.position end
    for _,t in ipairs(tiles or {}) do points[#points+1]=t.position end
    cells=cells_at(db,points)
    if not cells[1] then return end
  end
  if storage.fabric_job then
    storage.fabric_job[key]=true
  elseif cells then
    for _,s in pairs(storage.players or {}) do
      s.world_dirty_cells=s.world_dirty_cells or {}
      for _,id in ipairs(cells) do
        local d=s.world_dirty_cells[id]
        if d then d.last=game.tick else s.world_dirty_cells[id]={first=game.tick,last=game.tick} end
      end
    end
  else
    for _,s in pairs(storage.players or {}) do s[key]=true end
  end
  -- Something was built or removed in a template editor: the conflict marks are checked again on the next tick,
  -- not only with the slow regular pass.
  if key=='template_dirty' then
    for _,s in pairs(storage.players or {}) do
      local t=s.parent_template;if t and t.area then t.area.conflicts_due=true end
    end
  end
end

events.on_event(defines.events.on_built_entity,function(e)
  local s=storage.players and storage.players[e.player_index]
  if e.entity and e.entity.valid then mark_workspace_dirty(e.entity.surface,e.entity) end
  local draft=s and s.placement
  if draft and draft.build and draft.built and not draft.queued and draft.build.tick==e.tick then
    draft.built[#draft.built+1]=e.entity
  end
end)
local function world_changed(e)
  local player=e.player_index and game.get_player(e.player_index)
  local state=player and storage.players and storage.players[player.index]
  -- E or Escape on a Fabric window closes it like its close button (dismiss.lua).
  if e.name==defines.events.on_gui_closed and player and state and dismiss.closed(player,state,e,handle_click) then return end
  if player and state and state.link_pick and e.gui_type==defines.gui_type.none then
    state.link_pick=nil;if player.gui.screen[ui.root] then ui.build(player,state) end
  end
  if state and state.anchor_pick and e.gui_type==defines.gui_type.none then
    Slots.cancel(player,state);if player.gui.screen[ui.root] then ui.build(player,state) end
  end
  local entity=e.entity or e.destination or e.ghost
  -- Closing a window that shows no object changes nothing on the map.
  if e.name==defines.events.on_gui_closed and not (entity and entity.valid) then return end
  local surface=entity and entity.valid and entity.surface
    or e.surface_index and game.surfaces[e.surface_index]
    or player and player.surface
  mark_workspace_dirty(surface,entity and entity.valid and entity or nil,e.tiles)
end
events.on_event({defines.events.on_player_mined_entity,defines.events.on_robot_mined_entity,defines.events.on_robot_built_entity,
  defines.events.on_entity_died,defines.events.on_player_rotated_entity,defines.events.on_entity_settings_pasted,
  defines.events.on_gui_closed,defines.events.on_player_built_tile,defines.events.on_player_mined_tile,
  -- Removing a ghost, flipping, marking and undo change the map as well; without them a template's change list
  -- stayed stale until the template was reopened.
  defines.events.on_pre_ghost_deconstructed,defines.events.on_player_flipped_entity,
  defines.events.on_marked_for_upgrade,defines.events.on_cancelled_upgrade,
  defines.events.on_marked_for_deconstruction,defines.events.on_cancelled_deconstruction,
  defines.events.on_undo_applied,defines.events.on_redo_applied},world_changed)
events.on_event(defines.events.on_player_cursor_stack_changed,function(e)
  local p=game.get_player(e.player_index);local s=storage.players and storage.players[p.index]
  local draft=s and s.placement
  if draft and draft.free and not draft.build and (not p.cursor_stack.valid_for_read or p.cursor_stack.name~=(draft.cursor or placement.tool)) then
    placement.close(p,s)
  end
  if s then safe(p,function() hand.cursor_changed(p,s) end) end
end)
-- The cursor means the real object, never a preview ghost lying over it: mining, rotating, opening and copying act on
-- what is selected, and a preview ghost cannot be mined ("item cannot be mined"). The game prefers the ghost, so the
-- selection is moved to the object under it, the one of the same kind first. *"i wanna remove the signal, not the
-- ghost"* (Max, 2026-12-02)
events.on_event(defines.events.on_selected_entity_changed,function(e)
  local p=game.get_player(e.player_index)
  local ghost=p and p.selected
  if not (ghost and ghost.valid and ghost.type=='entity-ghost' and ghost.force.name=='Fabric Preview') then return end
  -- A piece refused where two references overlap stays selected: a click on it keeps it (fabric-keep-piece).
  -- "I want to choose the piece on the map … I click the rail and say keep this one." (Max, 2026-12-03)
  local s=p and storage.players and storage.players[p.index]
  if s and s.workspace=='collection' and R.overlap_at(s.parent_template,ghost) then return end
  local best
  for _,o in pairs(ghost.surface.find_entities_filtered{position=ghost.position,force=p--[[@as LuaPlayer]].force}) do
    -- A ghost of the player's own force is an own object too: a base grid's link roboport (link_ports.lua).
    if o.valid and (o.type=='entity-ghost' or o.prototype.selectable_in_game) and o.name~='fabric-editor-power' then
      if o.name==ghost.ghost_name or (o.type=='entity-ghost' and o.ghost_name==ghost.ghost_name) then best=o;break end
      best=best or o
    end
  end
  if best and p then p.selected=best end
end)
events.on_event(defines.events.on_chunk_generated,function(e) R.on_chunk(e.surface,e.area) end)
local function attach_workspace(player, size)
  assert(not R.store(), 'This save already has a Fabric workspace.')
  assert(player.force==game.forces.player,'Fabric currently supports the default player force.')
  assert(type(size)=='number' and size>=16 and size<=512 and size%2==0,
    'Use an even grid size between 16 and 512.')
  local surface=player.physical_surface
  local draft_surface=game.create_surface('Fabric Drafts '..surface.index,{
    autoplace_settings={entity={treat_missing_as_default=false,settings={}},
      decorative={treat_missing_as_default=false,settings={}}},
  })
  draft_surface.always_day=true
  local db={
    ready=true, schema=1, attached=true, build_mode='robots', force_index=player.force.index,
    world_surface=surface, collection_surface=draft_surface, world_width=size, world_height=size,
    templates={}, order={}, cells={}, categories={'Other'}, next_ref=1,
    layout_revision=2, placement_revision=4, neighbor_ui_revision=1,
  }
  storage.fabric_snapshot=db
  local origin=R.create(player,{name='Grid origin',width=size,height=size,padding=0,is_origin=true})
  db.world_origin=origin.id
  return db
end

local function retry_active_job()
  local job=storage.fabric_job
  if job and job.error and not job.command_failed then
    R.retry_robot_requests(job)
    job.error=nil
  elseif not job then
    return R.retry_background_construction()
  end
end

local function dismiss_failure()
  local job=storage.fabric_job
  if not commands_api.dismiss_failed_command() then return false end
  local owner=game.get_player(job.player)
  local panel=owner and owner.gui.screen.fabric_loading
  if panel then panel.destroy() end
  if job.button_progress and job.button_progress.valid then job.button_progress.destroy() end
  if job.element and job.element.valid then
    job.element.enabled=true
    if job.caption then job.element.caption=job.caption end
  end
  storage.fabric_refresh_requested=true
  return true
end
-- The two buttons on the panel of stopped work do what /fabric dismiss-failure and /fabric retry do.
job_button=function(e)
  local element=e.element
  local action=not e.command and element and element.valid and element.tags.action
  if action~='job_dismiss' and action~='job_retry' and action~='job_leave' and action~='job_cancel' then return false end
  local player=game.get_player(e.player_index)
  local job=storage.fabric_job
  if not player then return true end
  -- An admin, or the player whose own step stopped, may release it.
  if not (player.admin or (job and job.player==player.index)) then player.print('[Fabric] Only an admin or the player who started this step can release it.');return true end
  safe(player,function()
    if action=='job_dismiss' then dismiss_failure()
    elseif action=='job_cancel' then
      jobs.cancel(player,job_rejected)
      local s=storage.players[player.index]
      if s then refresh(player,s) end
    else
      if action=='job_leave' and job and job.error and not job.command_failed then
        job.leave_at=job.index
      end
      retry_active_job()
      local panel=player.gui.screen.fabric_loading
      if panel and panel.job_buttons then panel.job_buttons.destroy();panel.status.caption='Retrying…';if panel.reason then panel.reason.destroy() end end
    end
  end)
  return true
end

local function fabric_command(event)
  local player = event.player_index and game.get_player(event.player_index)
  if not player then return end
  local attach_size=event.parameter and event.parameter:match('^attach%s+(%d+)$')
  if event.parameter=='attach' or attach_size then
    if not player.admin then player.print('Only an administrator can attach Fabric.');return end
    if player.controller_type~=defines.controllers.character then
      player.print('Return to your character before attaching Fabric.');return
    end
    safe(player,function()
      attach_workspace(player,tonumber(attach_size) or 64)
      local workspace=state(player)
      open_editor(player,workspace)
      components.meta_bar(player)
      navigation.show(player,workspace)
    end)
  elseif event.parameter == 'demo' then
    if R.store() and R.store().attached then player.print('This save already uses a Fabric robot workspace.');return end
    if not player.admin then
      player.print('A save administrator can start the Fabric demo.')
      return
    end
    safe(player, function()
      sandbox(player)
      local workspace = state(player)
      R.store().sandbox=true
      R.store().build_mode=R.store().build_mode or 'robots'
      open_editor(player, workspace)
      components.meta_bar(player)
      navigation.show(player, workspace)
      storage.fabric_refresh_requested = true
    end)
  elseif can_open(player) then
    safe(player, function()
      if event.parameter == 'reload' and player.admin then game.reload_mods()
      elseif event.parameter == 'retry' and player.admin then
        retry_active_job()
      elseif event.parameter == 'dismiss-failure' and player.admin then
        dismiss_failure()
      elseif event.parameter == 'save' and player.admin then game.auto_save('fabric-responsive-backup')
      else
        local workspace=state(player)
        workspace.navigation_closed=false
        open_editor(player,workspace)
        navigation.show(player,workspace)
      end
    end)
  end
end

commands.add_command('fabric','Open Fabric. Use /fabric attach [size] for robot construction or /fabric demo in a scratch save.',fabric_command)
commands.add_command('ui','Open Fabric.',fabric_command)

remote.add_interface('fabric-v1', {
  submit = commands_api.submit,
  status = commands_api.status,
  construction_status = function(limit,cell_id,offset) return R.robot_progress(limit,cell_id,offset) end,
  retry_construction = commands_api.retry_construction,
  retry = commands_api.retry,
  catalog = commands_api.catalog,
  template_versions = template_commands.versions,
})

-- Enabled only by the disposable integration-test profile.
if script.active_mods['fabric-ui-test-driver'] then
  remote.add_interface('fabric-ui-test',{
    prepare_attached_workspace=function(index, size)
      assert(attach_test,'Attached fixture only')
      local player=assert(game.get_player(index))
      attach_workspace(player,size)
      state(player)
      return R.store().collection_surface.index
    end,
    focus_attached_template=function(index)
      assert(attach_test and R.store().attached,'Attached fixture only')
      local player=assert(game.get_player(index))
      W.focus_template(player,state(player),R.store().world_origin)
    end,
    retry_demo_slot=function()
      assert(demo_test and storage.fabric_job and storage.fabric_job.action=='slot_apply','Demo slot retry fixture only')
      retry_active_job()
    end,
    set_robot_mode=function()
      assert(builder_test or demo_test or (script.test_arg==nil and game.is_multiplayer()),'Robot fixture only')
      assert(not storage.fabric_job,'A Fabric job is active')
      R.store().build_mode='robots'
    end,
    prepare_builder_fixture=function(index,seed)
      assert(builder_test or (script.test_arg==nil and game.is_multiplayer()),
        'Builder fixture requires its disposable test scenario')
      local player=assert(game.get_player(index))
      local settings={seed=seed or 1,peaceful_mode=true,autoplace_controls={},default_enable_all_autoplace_controls=false}
      local db={schema=1,ready=true,templates={},order={},cells={},next_ref=1,
        categories={'Other'},layout_revision=2,placement_revision=4,neighbor_ui_revision=1,
        world_width=32,world_height=32,
        world_surface=game.create_surface('Fabric Builder World',settings),
        collection_surface=game.create_surface('Fabric Builder Drafts',settings)}
      storage.fabric_snapshot=db
      local template=R.create(player,{name='Builder fixture',width=32,height=32,padding=0,is_origin=true})
      db.world_origin=template.id
      local a=assert(R.create_instance(player,{x=0,y=0}),'the square is occupied')
      local b=assert(R.create_instance(player,{x=96,y=0}),'the square is occupied')
      storage.players[index]=nil
      local s=state(player)
      sync(player,s)
      R.run_task(player,{kind='world',prime=true})
      return {template=template.id,version=template.version,draft=template.area.center,
        instances={a.center,b.center}}
    end,
    prepare_handover=function(index)
      local p=game.get_player(index);local catalog=handover.prepare(p);open_editor(p,state(p));return catalog
    end,
    drain=function(index)
      local n=0
      while storage.fabric_job do
        assert(not storage.fabric_job.error,storage.fabric_job.error)
        local job=storage.fabric_job
        job.synchronous=true -- Legacy scenario helpers run multiple steps within one real tick.
        tick_job()
        job.synchronous=nil
        n=n+1;assert(n<10000,'Job must terminate')
      end
      local s=storage.players[index];while s.library_queue do library.tick(game.get_player(index),s) end
      return n
    end,
    text=function(index,element) script.get_event_handler(defines.events.on_gui_text_changed){player_index=index,element=element} end,
    checked=function(index,element) script.get_event_handler(defines.events.on_gui_checked_state_changed){player_index=index,element=element} end,
    opened=function(index,entity) script.get_event_handler(defines.events.on_gui_opened){player_index=index,entity=entity} end,
    -- E pressed: the game closes the opened GUI (on_gui_closed, raised by the engine) and the linked custom input
    -- fires, in either order. Returns the name of the window that was the opened GUI.
    press=function(index,key_first)
      local p=assert(game.get_player(index));local was=p.opened_gui_type==defines.gui_type.custom and p.opened
      local name=was and was.valid and was.name or nil
      ---@diagnostic disable-next-line: missing-fields
      local key=function() script.get_event_handler('fabric-dismiss-character'){player_index=index,input_name='fabric-dismiss-character',tick=game.tick} end
      if key_first then key() end
      p.opened=nil
      if not key_first then key() end
      return name
    end,
    -- The player opens an object while a Fabric window is the opened GUI (the engine raises closed, then opened).
    open_entity=function(index,entity) local p=assert(game.get_player(index));p.opened=entity;return p.opened_gui_type end,
    opened_gui=function(index)
      local p=assert(game.get_player(index));local o=p.opened
      return {type=p.opened_gui_type,name=p.opened_gui_type==defines.gui_type.custom and o and o.valid and o.name or nil,
        entity=p.opened_gui_type==defines.gui_type.entity and o and o.valid and o.name or nil}
    end,
    busy=function() return storage.fabric_job~=nil end,
    -- Test adapter uses the same saved command queue as GUI actions. It is not
    -- an agent integration and is absent from ordinary production profiles.
    submit_command=function(index,command,data)
      local supported={edit_commit=true,edit_discard=true,rebuild_instance=true,create_instance=true}
      assert(type(command)=='table' and supported[command.action],'Unsupported command adapter action')
      if template_commands.supports(command.action) then command=template_commands.prepare(command) end
      local p=assert(game.get_player(index),'Unknown player')
      return jobs.start_command(p,command,data)
    end,

    click=function(index,element)
      script.get_event_handler(defines.events.on_gui_click){player_index=index,element=element}
    end,
    move=function(index,element) script.get_event_handler(defines.events.on_gui_location_changed){player_index=index,element=element} end,
    hover=function(index,element) script.get_event_handler(defines.events.on_gui_hover){player_index=index,element=element} end,
    leave=function(index,element) script.get_event_handler(defines.events.on_gui_leave){player_index=index,element=element} end,
    select=function(index,element)
      script.get_event_handler(defines.events.on_gui_selection_state_changed){player_index=index,element=element}
    end,
    inspect=function(index)
      local player=assert(game.get_player(index))
      local s=state(player);local db=R.store();local out={world_surface=db.world_surface.name,build_mode=db.build_mode,
        progress_panel=player.gui.screen.fabric_loading~=nil,retired_world_rows=#(db.retired_world_rows or {}),preview_count=#(s.preview_ghosts or {}),last_rebuilt_cells=db.last_rebuilt_cells,catalog={},cells={},selected=s.parent_template and s.parent_template.id,review_count=#(s.review_changes or {}),highlight_count=#(s.highlight_objects or {}),usages=s.usages,job=storage.fabric_job and {index=storage.fabric_job.index,total=#storage.fabric_job.tasks,
        error=storage.fabric_job.error,action=storage.fabric_job.action,phase=storage.fabric_job.wait_phase}}
      local function render_witnesses(entries)
        local result={}
        for _,entry in ipairs(entries or {}) do
          if entry.object.valid then
            local players={}
            for _,viewer in ipairs(entry.object.players or {}) do players[#players+1]=type(viewer)=='number' and viewer or viewer.index end
            result[#result+1]={id=entry.object.id,reference=entry.reference,slot=entry.slot,
              prototype=entry.prototype,position=S.copy(entry.position),surface=entry.object.surface.index,
              players=players,mode=entry.object.render_mode}
          end
        end
        return result
      end
      out.slot_preview=render_witnesses(s.slot_preview_objects)
      out.placement_preview=render_witnesses(s.placement_preview_objects)
      for _,t in ipairs(R.catalog()) do
        out.catalog[#out.catalog+1]={id=t.id,name=t.name,category=t.category,icon=t.icon,width=t.width,height=t.height,padding=t.padding,
          origin_id=t.origin_id,is_origin=t.is_origin,entities=#(t.snapshot.entities or {}),refs=#t.children,committed_refs=#t.committed_refs,
          captures=t.capture_serial or 0,slot_count=#(t.slot_definitions or {}),slot_eligible=t.slot_eligible,slot_anchor=t.slot_anchor,slot_definitions=t.slot_definitions,preview_refs=(function() local n=0;for _,r in ipairs(t.children) do if r.preview_only then n=n+1 end end;return n end)(),version=t.version,dirty=R.dirty(t),underlay=t.area and #t.area.underlay or 0,center=t.area and t.area.center}
      end
      for _,c in ipairs(db.cells) do local patches=0;for _,ref in ipairs(c.items) do patches=patches+#(ref.patches or {}) end;out.cells[#out.cells+1]={id=c.id,name=c.name,neighbors_expanded=c.neighbors_expanded or false,refs=#c.items,items=S.copy(c.items),center=c.center,patches=patches,first_ref_id=c.items[1] and c.items[1].id} end
      return out
    end
  })
end
