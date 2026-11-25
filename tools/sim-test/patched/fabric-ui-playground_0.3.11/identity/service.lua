local events = require('__fabric-ui-playground__/events').identity
local RobotJobs=require('__fabric-ui-playground__/identity/robot-jobs')
-- Experimental snapshot UI. Unit continuity is evidence only within a living entity.
-- Namespaced clipboard/ghost receipts extend native cut; other mods' tags are preserved.
local Wires=require('__fabric-ui-playground__/identity/wires')
local BlueprintArea=require('__fabric-ui-playground__/identity/blueprint-area')
local PlacementGeometry=require('__fabric-ui-playground__/identity/placement-geometry')
remote.add_interface('fabric-placement-geometry',{project=function(model,pre)return PlacementGeometry.project(model,pre)end})
local function state()
 storage.playground=storage.playground or {next_id=0,surfaces={},pages={}}
 return storage.playground
end
local function sid(surface) return tostring(surface.index) end
local Eligibility=require('__fabric-ui-playground__/identity/eligibility')
local eligible=Eligibility.test
remote.add_interface('fabric-blueprint-eligibility',{report=Eligibility.report})
local function alloc(prefix)
 local s=state();s.next_id=s.next_id+1;return prefix..s.next_id
end
local function scope(surface)
 local st=state();local k=sid(surface)
 if not st.surfaces[k] then st.surfaces[k]={surface=surface.index,name=surface.name,revision=0,baseline={},units={},last={title='Initial baseline; no commits yet.',lines={}},initialized=false} end
 return st.surfaces[k]
end
local function registry()
 local st=state();if st.global_units and storage.fabric_runtime_refs then return st.global_units end
 local prior=st.global_units;local rows=prior or{};local refs={}
 st.registrations=st.registrations or{};st.registry_conflicts=st.registry_conflicts or{}
 -- One complete live-world migration populates exact runtime references,
 -- including known rows moved to another force/surface. The engine unit lookup
 -- API is insufficient: many blueprintable prototypes lack its required flag.
 for _,sf in pairs(game.surfaces)do for _,en in pairs(sf.find_entities())do
  if en.unit_number then local key=tostring(en.unit_number);local row=prior and prior[key]
   if not prior then local labels={};local n=0
    for _,other in pairs(st.surfaces)do local r=other.units[key];if r then row=row or r;if not labels[r.id]then labels[r.id]=true;n=n+1 end end end
    if row and n>1 then st.registry_conflicts[#st.registry_conflicts+1]={unit=en.unit_number,labels=labels};row.id=alloc('U');row.reason='registry-conflict'end
   end
   if row then rows[key]=row;refs[key]=en end
  end
 end end
 st.global_units=rows;storage.fabric_runtime_refs=refs
 return rows
end
local function runtime_row(e)return e and e.unit_number and registry()[tostring(e.unit_number)]end
local Registration=require('__fabric-ui-playground__/identity/runtime-registration')
Registration.init{state=state,registry=registry,scope=scope,alloc=alloc,eligible=eligible}
local Death
local function register(e,reason)local row=Registration.register(e,reason);if row and Death then Death.observed(e)end;return row end

local RuntimeOwners=require('__fabric-ui-playground__/identity/runtime-owners');RuntimeOwners.init(registry,function()return storage.fabric_runtime_refs end)
local function live_ids()return RuntimeOwners.live_ids()end
local Cut=require('__fabric-ui-playground__/identity/cut')
local History=require('__fabric-ui-playground__/identity/history')
Death=require('__fabric-ui-playground__/identity/death-ghost')
local Direct=require('__fabric-ui-playground__/identity/direct-placement')
local PlayerRevival=require('__fabric-ui-playground__/identity/player-revival')
local MinedItems=require('__fabric-ui-playground__/identity/mined-items');MinedItems.init{preserve_identity=false,scope=scope,register=register,eligible=eligible,live_ids=live_ids,input=Cut.input,direct_ready=Direct.ready,direct_pending_birth=Direct.pending_birth,direct_fresh_birth=Direct.fresh_birth,on_transfer=function(source,en,id)Cut.invalidate_id(id,'unique mined item receipt consumed');History.claimed(en.unit_number,id)end}
local Replace=require('__fabric-ui-playground__/identity/replacement');Replace.init{owner=RuntimeOwners.find,row=runtime_row,scope=scope,register=register,eligible=eligible,input=Cut.input,epoch=Cut.cursor_epoch,upgraded=History.upgraded,continued=function(unit,id,why)History.continued(unit,id,why);local en=storage.fabric_runtime_refs and storage.fabric_runtime_refs[tostring(unit)];if en and en.valid then MinedItems.engine_continued(id,en)end end}
History.init{source_ready=Cut.history_source_ready,owner=RuntimeOwners.find,row=runtime_row,scope=scope,register=register,eligible=eligible,world=function()return Cut.snapshot().namespace end,on_bound=function(h)Cut.history_bound(h)end,on_birth_scan=Cut.native_birth_scan_complete,on_redeconstruct=function(h,en,kind)Cut.history_redeconstructed(h,en,kind)end,on_ghost_recreated=function(h,en,kind)return Cut.history_recreated(h,en,kind)end,on_restore_claimed=function(id,unit,action,en)MinedItems.history_claimed(id,unit,action,en);Death.continued(unit,id,"proven native history restoration")end,on_continued=Death.continued,on_restore=function(id,en)Cut.invalidate_id(id,'native history restored this ID');return Death.history_reserved(id,en)end}
Cut.init{owner=RuntimeOwners.find,row=runtime_row,scope=scope,register=register,eligible=eligible,alloc=alloc,state=state,ghost_source=function(en)return Death.ghost_source(en)or History.accepted_ghost_source(en)end,delegate_accepted_ghost=History.delegate_accepted_ghost,delegate_ghost=function(en,proof,op)return Death.delegate_ghost(en,proof,op)end,ghost_removed_history=History.proven_ghost_removed,ghost_upgrade_frame=History.upgrade,ghost_upgrade_claim=History.ghost_upgraded_claim,history_input=History.interrupted,history_continued=function(unit,id,why)History.continued(unit,id,why);local en=storage.fabric_runtime_refs and storage.fabric_runtime_refs[tostring(unit)];if en and en.valid then MinedItems.engine_continued(id,en)end end,history_reject_birth=History.reject_birth,history_tick=function()PlayerRevival.tick();Direct.tick();MinedItems.tick();History.tick();Cut.retire_unverified_legacy_births();Death.tick()end,history_marked=History.marked,history_destroyed=History.destroyed,history_cancel=function(unit,why)History.invalidate_unit(unit,why);Death.invalidate_unit(unit,why)end}
Death.init{row=runtime_row,reference=function(unit)return storage.fabric_runtime_refs and storage.fabric_runtime_refs[tostring(unit)]end,eligible=eligible,register=Registration.register,owner=RuntimeOwners.find,history_conflicts=History.pending_conflict,history_inflight=History.inflight_restore,history_ambiguous=History.ambiguous,invalidate_cut=Cut.invalidate_id,on_claim=function(id,en)Cut.invalidate_id(id,'engine-contained death revival');History.continued(en.unit_number,id,'engine-contained death revival');MinedItems.engine_continued(id,en)end,on_manual_alias=function(unit)Cut.invalidate_unit(unit,'manual accepted engine ghost');History.invalidate_unit(unit,'manual accepted engine ghost')end}
local function json_canonical(x)
 if type(x)~='table' then return helpers.table_to_json({value=x}) end
 local keys={} for k in pairs(x)do keys[#keys+1]=k end;table.sort(keys,function(a,b)return tostring(a)<tostring(b)end)
 local r={} for _,k in ipairs(keys)do r[#r+1]=tostring(k)..'='..json_canonical(x[k])end;return '{'..table.concat(r,',')..'}'
end
local ModSettings=require('__fabric-ui-playground__/identity/mod-settings')
local function settings(e)
 -- Engine blueprint export captures supported recipe/control/filter/settings fields.
 -- Narrow area mapping selects exactly the observed entity, never identity by position.
 local inv=game.create_inventory(1);inv[1].set_stack{name='blueprint'}
 local ok,ret=pcall(function()
  local pos=e.position
  local map=inv[1].create_blueprint{surface=e.surface,force=e.force,area=BlueprintArea(e),include_station_names=true,include_trains=true}
  local index
  for i,v in pairs(map)do if v==e then index=i end end
  if not index then return nil end
  for _,b in pairs(inv[1].get_blueprint_entities() or {})do if b.entity_number==index then
   b.entity_number=nil;b.position=nil;b.direction=nil;b.tags=nil;b.connections=nil;b.neighbours=nil;b.wires=nil
   return ModSettings.attach(b,e)
  end end
 end)
 inv.destroy();return ok and ret or nil
end
local function snapshot(surface,force_settings)
 local s=scope(surface);local live={};local entities=surface.find_entities_filtered{force='player'}
 -- Register all endpoints first so iteration order cannot change wire labels.
 for _,en in pairs(entities)do if eligible(en)then register(en,s.initialized and 'unobserved'or'initial')end end
 for _,e in pairs(entities)do if eligible(e) then
  register(e,s.initialized and 'unobserved' or 'initial')
  local r=s.units[tostring(e.unit_number)];local ghost=e.type=='entity-ghost'
  s.settings_cache=s.settings_cache or {};local key=tostring(e.unit_number)
  if force_settings or not s.settings_cache[key] then local data=settings(e);if data then s.settings_cache[key]={data=data,verified_tick=game.tick,unavailable=false}else local previous=s.settings_cache[key]or{};s.settings_cache[key]={data=previous.data,verified_tick=previous.verified_tick,unavailable=true}end end
  local wire_data=Wires.snapshot(e,scope)
  live[r.id]={id=r.id,unit=e.unit_number,name=ghost and e.ghost_name or e.name,ghost=ghost,reason=r.reason,operation=r.operation,identity_candidates=r.identity_candidates,identity_candidate_count=r.identity_candidate_count,identity_candidate_count_lower_bound=r.identity_candidate_count_lower_bound,domain_unresolved=Eligibility.contextual(e),unresolved=false,lineage_proven=not(Eligibility.contextual(e) or r.reason~='accepted-new' and ((r.reason~='initial' and r.reason~='direct' and r.reason~='cut-transfer' and r.reason~='clipboard-copy' and r.reason~='engine-clone-copy' and r.reason~='item-receipt' and r.reason~='history-restored'and r.reason~='death-restored') or ghost)),position={x=e.position.x,y=e.position.y},direction=e.direction,quality=e.quality.name,wires=wire_data,wires_unverified=wire_data.unsupported==true,settings_unverified=s.settings_cache[key].unavailable or false,settings=s.settings_cache[key].data}
 end end
 return live
end
local function pos(r)return string.format('(%.1f, %.1f)',r.position.x,r.position.y)end
local function describe(r)return r.id..' '..r.name..' '..pos(r)..' [runtime '..r.unit..']'end
local CompleteDiff=require('__fabric-ui-playground__/identity/complete-diff')
local function diff(s,live)
 return CompleteDiff.compute(s.baseline,live,{tick=game.tick,describe=describe,pos=pos,canonical=json_canonical,settings_gap=ModSettings.coverage_gap,wires_gap=Wires.coverage_gap})
end
local function history(p)return p and state().history and state().history[p] == game.tick end
for _,name in ipairs({'undo','redo'})do
 events.on_event('fabric-pg-'..name,function(e)state().history=state().history or {};state().history[e.player_index]=game.tick;History.linked(name,e) end)
 -- The independent probe has linked controls. Applied events mark construction this tick too.
 events.on_event(defines.events['on_'..name..'_applied'],function(e)state().history=state().history or {};state().history[e.player_index]=game.tick;History.applied(name,e) end)
end
PlayerRevival.init{input=Cut.input,epoch=Cut.cursor_epoch,register=register,revive=function(e,proof)if not History.player_built(e,proof)then Cut.player_built(e,proof)end end}
Direct.init{eligible=eligible,row=runtime_row,register=register,alloc=alloc,input=Cut.input,epoch=Cut.cursor_epoch,mined=MinedItems.built}
events.on_event(defines.events.on_pre_build,function(e)
 Cut.pre(e);Replace.pre(e);MinedItems.pre(e);Direct.pre(e);PlayerRevival.pre(e)
end)
events.on_event(defines.events.on_built_entity,function(e)
 if History.built(e)then return end
 if Replace.built(e)then return end
 if PlayerRevival.built(e)then return end
 if Cut.built(e)then return end
 if not history(e.player_index)and Direct.built(e)then return end
 register(e.entity,'recreated-or-blueprint')
end)
events.on_event(defines.events.on_blueprint_settings_pasted,function(e)Cut.observe_merge(e);Cut.settings_pasted(e);History.settings_pasted(e)end)
events.on_event(defines.events.on_entity_died,Death.died)
events.on_event(defines.events.on_post_entity_died,Death.post)
events.on_event(defines.events.on_player_mined_entity,function(e)if e.entity and e.entity.valid and e.entity.type=='entity-ghost'then Death.invalidate_unit(e.entity.unit_number,'player mined exact engine death ghost')end;local replacement=Replace.mined(e);if not replacement then Cut.source_manually_mined(e);MinedItems.mined(e)end;History.mined(e)end)
events.on_event(defines.events.on_robot_built_entity,function(e)local job=RobotJobs.take(e.robot);if History.pending_robot_receipt(e,job)and History.robot_built(e,job)then return end;if Death.observed(e.entity)then return end;if Replace.robot_built(e)then return end;if History.robot_built(e,job)then return end;if not Cut.robot_built(e,job)then register(e.entity,'robot-recreated')end end)
events.on_event(defines.events.script_raised_built,function(e)History.observe_new_ghost(e.entity);register(e.entity,'script-unresolved')end)
events.on_event(defines.events.script_raised_revive,function(e)if not Death.observed(e.entity)then register(e.entity,'script-recreated')end end)
local old_robot_mined=events.get_event_handler(defines.events.on_robot_mined_entity);events.on_event(defines.events.on_robot_mined_entity,function(e)Replace.robot_mined(e);MinedItems.mined(e);if old_robot_mined then old_robot_mined(e)end end)
events.on_event(defines.events.on_marked_for_upgrade,History.upgrade)

-- Surface indices are reused by the engine. Cached per-surface baselines must not leak.
events.on_event(defines.events.on_surface_created,function(e)state().surfaces[tostring(e.surface_index)]=nil end)
events.on_event(defines.events.on_surface_deleted,function(e)
 state().surfaces[tostring(e.surface_index)]=nil
 History.invalidate_surface(e.surface_index)
 Death.invalidate_surface(e.surface_index)
end)
local EngineClone=require('__fabric-ui-playground__/identity/engine-clone');EngineClone.init{eligible=eligible,register=register,row=runtime_row,alloc=alloc}
local prior_cloned=events.get_event_handler(defines.events.on_entity_cloned)
events.on_event(defines.events.on_entity_cloned,function(e)if prior_cloned then prior_cloned(e)end;EngineClone.cloned(e)end)

local previous_destroyed=events.get_event_handler(defines.events.on_object_destroyed)
events.on_event(defines.events.on_object_destroyed,function(e)
 if previous_destroyed then previous_destroyed(e)end
 Direct.destroyed(e)
 Death.destroyed(e)
 Registration.destroyed(e)
end)

events.on_event(defines.events.on_surface_renamed, function(event)
 local tracked = state().surfaces[tostring(event.surface_index)]
 if tracked then tracked.name = game.surfaces[event.surface_index].name end
end)

return {
 cooperative_mapping = Cut.cooperative_mapping,
 observe = function(entity)
  if not eligible(entity) then return nil end
  local row = register(entity, 'initial')
  if row then
   local proved = row.reason == 'cut-transfer' or row.reason == 'history-restored'
    or row.reason == 'death-restored' or row.reason == 'engine-upgrade'
   return {id = row.id, unit = entity.unit_number, continued = proved}
  end
 end,
 snapshot = snapshot,
 compare = function(before, after) return diff({baseline = before}, after) end,
}
