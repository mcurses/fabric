-- Loaded only in isolated headless regression profiles.

remote.add_interface('fabric-instant-removal-probe',{poll=function(ref_id)
  local p=assert(game.get_player(1))
  local db=assert(R.store())
  local s=assert(storage.players[1])
  local c=assert(s.camera_area)
  assert(not db.attached and db.build_mode=='instant' and c.name=='Placement QA')
  local ref; local origin
  for _,r in ipairs(c.items) do if r.id==ref_id then ref=r elseif r.origin then origin=r end end
  assert(origin,'Origin missing')
  local saved=storage.scratch_rail_probe
  local modal=p.gui.screen.fabric_remove_confirm
  if not saved then
    assert(ref and not storage.fabric_job and not modal,'Unexpected initial placement')
    local function find(element,action)
      if element.tags.action==action and element.tags.id==ref_id then return element end
      for _,child in ipairs(element.children) do local match=find(child,action);if match then return match end end
    end
    local event=script.get_event_handler(defines.events.on_gui_click)
    local world=db.world_surface
    local witness=world.find_entity('curved-rail-a',{1207,1302})
    local protected=world.find_entities_filtered{name='straight-rail',force=p.force,area={{-144,-144},{144,144}},limit=1}[1]
    assert(protected and protected.valid,'Missing neighboring authored network to protect')
    saved={witness=witness,can_destroy=witness and witness.can_be_destroyed(),protected=protected,protected_unit=protected.unit_number}
    saved.rails={}
    for _,e in ipairs(world.find_entities_filtered{position=c.center,radius=180}) do
      if (e.type:find('rail',1,true) or e.type=='train-stop' or e.type=='locomotive') and e.unit_number then
        saved.rails[e.unit_number] = e
      end
    end
    storage.scratch_rail_probe=saved
    event{player_index=1,element=assert(find(p.gui.screen,'remove'),'Actual Remove row absent')}
    event{player_index=1,element=assert(find(assert(p.gui.screen.fabric_remove_confirm),'remove_confirm'),'Actual Confirm button absent')}
    assert(storage.fabric_job,'GUI did not admit removal')
    return
  end
  if storage.fabric_job and not storage.fabric_job.error then return end
  assert(saved.protected.valid and saved.protected.unit_number==saved.protected_unit,'Separate original rail changed')
  local removed_rails={}
  for unit, entity in pairs(saved.rails) do
    if not entity.valid then removed_rails[#removed_rails+1]=unit end
  end
  if not ref then
    local footer=assert(p.gui.screen.fabric_ui_playground_footer)
    local next_button=assert(footer.add_template)
    if not p.gui.screen.fabric_ui_add_template then script.get_event_handler(defines.events.on_gui_click){player_index=1,element=next_button} end
    assert(p.gui.screen.fabric_ui_add_template,'Next actual Add a Template did not open')
  end
  return {next_open=p.gui.screen.fabric_ui_add_template~=nil,removed_rail_count=#removed_rails,removed=not ref,closed=not modal,rail_present=saved.witness and saved.witness.valid or false,
          rail_can_be_destroyed=saved.can_destroy,error=storage.fabric_job and storage.fabric_job.error}
end})

remote.add_interface('fabric-instant-negative',{prepare=function(kind)
  if storage.negative then return end
  local p=game.get_player(1)
  local db=R.store()
  local sf=db.world_surface
  local c=storage.players[1].camera_area
  local function near(name,r)
    return sf.find_entities_filtered{name=name,position=c.center,radius=r or 55,force=p.force}
  end
  local rail=sf.find_entity('curved-rail-a',{1207,1302})
  if kind=='stocked-tank' then
    rail=assert(sf.find_entities_filtered{name='storage-tank',position={1219.5,1335.5},radius=.1,force=p.force}[1])
    assert(rail.add_fluid(1,{name='water',amount=123})==123)
  elseif kind=='controller-override' or kind=='private-controller-wire' or kind=='controller-delivery' then
    rail=assert(sf.find_entity('cybersyn2-combinator',{1218.5,1330.5}))
    if kind=='controller-override' then
      assert(not remote.call('things','set_tag',rail,'pr',17))
    elseif kind=='controller-delivery' then
      local err,id=remote.call('things','get_thing_id',rail)
      assert(not err and id)
      local controller=assert(remote.call('cybersyn2','query',{type='combinators',ids={id}}).data[1])
      assert(controller.real_entity==rail and controller.node_id)
      storage.active_delivery_probe_node=controller.node_id
    else
      local err,children=remote.call('things','get_children',rail)
      assert(not err and children)
      local latch=assert(children._red_latch.entity)
      local position=assert(sf.find_non_colliding_position('constant-combinator',rail.position,6,0.5))
      local outside=assert(sf.create_entity{name='constant-combinator',force=p.force,position=position})
      local connector=assert(latch.get_wire_connector(defines.wire_connector_id.combinator_input_red,true))
      assert(connector.connect_to(outside.get_wire_connector(defines.wire_connector_id.circuit_red,true),
        false,defines.wire_origin.player))
      storage.negative_outside=outside
      storage.negative_latch=latch
    end
  elseif kind=='stocked-chest' then
    rail=assert(near('steel-chest')[1] or near('active-provider-chest')[1] or near('passive-provider-chest')[1] or near('requester-chest')[1], 'No ordinary chest')
    assert(rail.get_inventory(defines.inventory.chest).insert{name='iron-plate',count=23} == 23)
  elseif kind=='external-wire' then
    rail=assert(near('train-stop',75)[1])
    local position=assert(sf.find_non_colliding_position('constant-combinator',rail.position,6,0.5))
    local outside=assert(sf.create_entity{name='constant-combinator',force=p.force,position=position})
    assert(rail.get_wire_connector(defines.wire_connector_id.circuit_red,true).connect_to(
      outside.get_wire_connector(defines.wire_connector_id.circuit_red,true),false,defines.wire_origin.player))
    storage.negative_outside=outside
  elseif kind=='scheduled-stop' then
    rail=assert(near('train-stop',75)[1])
    local train
    for _,piece in ipairs(sf.find_entities_filtered{name='straight-rail',force=p.force,area={{-120,-120},{120,120}}}) do
      if piece.direction%4==0 then
        local spec={name='locomotive',position=piece.position,direction=piece.direction,force=p.force}
        if sf.can_place_entity(spec) then train=sf.create_entity(spec); if train then break end end
      end
    end
    assert(train, 'Foreign train missing')
    train.train.get_schedule().add_record{station=rail.backer_name}
    assert(#rail.get_train_stop_trains()>0, 'Schedule did not target owned stop')
    storage.negative_train=train
  elseif kind=='foreign-rail-signal' then
    local signal
    for dx=-5,5 do
      for dy=-5,5 do
        for d=0,14,2 do
          local spec={name='rail-signal',position={rail.position.x+dx+.5,rail.position.y+dy+.5},direction=d,force=p.force}
          if sf.can_place_entity(spec) then
            local candidate=sf.create_entity(spec)
            if candidate then
              for _,linked in ipairs(candidate.get_connected_rails()) do
                if linked==rail then signal=candidate;break end
              end
              if not signal then candidate.destroy() end
            end
          end
          if signal then break end
        end
        if signal then break end
      end
      if signal then break end
    end
    assert(signal,'No foreign signal actually connected to exact owned curved rail')
    storage.negative_signal=signal
  elseif kind=='no-sandbox' then
    db.sandbox=nil
  elseif kind=='pin-rail' then
    rail.minable_flag=false
  elseif kind=='foreign-rail' then
    local spec={name=rail.name,position=rail.position,direction=rail.direction,force=rail.force}
    assert(rail.destroy{raise_destroy=true})
    rail=assert(sf.create_entity(spec))
  elseif kind=='stocked-port' then
    rail=assert(near('roboport')[1])
    assert(rail.get_inventory(defines.inventory.roboport_robot).insert{name='construction-robot',count=2}==2)
    rail.energy=0
  elseif kind=='occupied-track' then
    local occupied
    for _,piece in ipairs(near('straight-rail',50)) do
      if piece.direction%4==0 and S.inside(piece.position,c.bounds) then
        local spec={name='locomotive',position=piece.position,direction=piece.direction,force=p.force}
        if sf.can_place_entity(spec) then
          local train=sf.create_entity(spec)
          if train and not piece.can_be_destroyed() then occupied={rail=piece,train=train};break end
          if train then train.destroy() end
        end
      end
    end
    assert(occupied,'No exact occupied rail setup viable')
    rail=occupied.rail
    storage.negative_train=occupied.train
  end
  storage.negative={kind=kind,entity=rail}
end,check=function()
  local row=assert(storage.negative)
  local wired
  if storage.negative_outside then
    local latch=storage.negative_latch
    local a=latch and latch.valid and latch.get_wire_connector(defines.wire_connector_id.combinator_input_red,false)
    if not latch and row.entity.valid then a=row.entity.get_wire_connector(defines.wire_connector_id.circuit_red,false) end
    local b=storage.negative_outside.valid and storage.negative_outside.get_wire_connector(defines.wire_connector_id.circuit_red,false)
    wired=a and b and a.is_connected_to(b)
  end
  local signal=storage.negative_signal
  local connected=false
  if signal and signal.valid then
    for _,linked in ipairs(signal.get_connected_rails()) do if linked==row.entity then connected=true end end
  end
  local priority
  if row.kind=='controller-override' and row.entity.valid then
    local err,value=remote.call('things-tags-v1','get_tag',row.entity,'pr')
    assert(not err)
    priority=value
  end
  return {kind=row.kind,valid=row.entity.valid,wired=wired,signal_alive=signal and signal.valid,connected=connected,
    priority=priority,fluid=row.kind=='stocked-tank' and row.entity.valid and row.entity.get_fluid_count() or nil,
    stock=row.entity.valid and row.kind=='stocked-chest' and row.entity.get_inventory(defines.inventory.chest).get_item_count('iron-plate') or nil,
    alive_train=storage.negative_train and storage.negative_train.valid,
    robots=row.entity.valid and row.kind=='stocked-port' and row.entity.get_inventory(defines.inventory.roboport_robot).get_item_count('construction-robot') or nil}
end})

remote.add_interface('fabric-escrow-test', {start=function(kind)
  if not storage.escrow_fault then
    local world=R.store().world_surface
    local chest=assert(world.find_entity('infinity-chest',{1256.5,1238.5}))
    assert(chest.valid and not chest.get_infinity_container_filter(1))
    storage.escrow_fault={target=chest,position=chest.position,kind=kind}
    remote.call('fabric-instant-removal-probe','poll',81)
  end
  local fault=storage.escrow_fault
  local job=storage.fabric_job
  if not (job and job.error) then return end
  assert(fault.hit and job.error:find('TEST_EVIDENCE',1,true),job.error)
  local plan=assert(job.world_transaction.instant_retirement)
  assert(plan.started and plan.stock)
  assert(plan.stock.inventory.get_item_count('copper-cable')==(kind=='mine-false' and 11 or 26))
  assert(fault.target.valid==(kind=='mine-false'))
  if fault.target.valid then
    assert(fault.target.get_inventory(defines.inventory.chest).get_item_count('copper-cable')==26)
  end
  return {escrow=plan.stock.inventory.get_item_count('copper-cable'),seeded=37}
end,finish=function()
  local job=storage.fabric_job
  local fault=assert(storage.escrow_fault)
  local world=R.store().world_surface
  if not fault.retried then
    assert(job and job.error)
    if fault.kind=='late-block' then
      local plan=job.world_transaction.instant_retirement
      local retained=assert(plan.entries[plan.cursor]).entity
      retained.minable_flag=false
      fault.retained=retained
    end
    if fault.restore_filter then
      assert(fault.target.get_inventory(defines.inventory.chest).get_item_count('copper-cable')==26)
      fault.target.remove_unfiltered_items=true
      -- Resume in this tick, before the creative filter removes test stock.
      storage.fabric_job.error=nil
      tick_job()
    else
      retry_active_job()
    end
    fault.retried=true
    return
  end
  if job and not job.error then return end
  if fault.kind=='late-block' then
    assert(job and job.error and fault.retained.valid and not job.world_transaction.instant_retirement.stock)
  else
    assert(not job and not fault.target.valid,job and job.error)
  end
  local recovered=0
  for _,ground in ipairs(world.find_entities_filtered{name='item-on-ground',position=fault.position,radius=5}) do
    if ground.stack.name=='copper-cable' then recovered=recovered+ground.stack.count end
  end
  assert(recovered==37,'Recovery did not deliver exactly 37 stock items: '..recovered)
  return {case=fault.kind,stock=37,delivered=recovered,remaining_block=job and job.error}
end})

remote.add_interface('fabric-instant-roundtrip',{poll=function(fresh)
  local db=R.store()
  assert(db.sandbox and db.build_mode=='instant' and not R.has_robot_work())
  local world=db.world_surface
  local cell=assert(db.cells[2])
  local function by_template()
    for _,r in ipairs(cell.items) do if not r.neighbor and r.template_id==17 then return r end end
  end
  local function curve() return world.find_entity('curved-rail-a',{1207,1302}) end
  local function controller() return world.find_entity('cybersyn2-combinator',{1218.5,1330.5}) end
  local function place(key)
    local status=remote.call('fabric-v1','submit',1,key,{
      action='place_template',cell_id=cell.id,template_id=17,position={x=1280,y=1280}})
    assert(status.status=='queued',status.status)
  end
  local status=storage.scratch_roundtrip
  if not status then
    local protected=world.find_entities_filtered{name='straight-rail',area={{-150,-150},{150,150}},limit=1}[1]
    assert(protected)
    status={protected=protected,protected_unit=protected.unit_number,phase='first'}
    storage.scratch_roundtrip=status
    if fresh then
      assert(not by_template() and not curve() and not controller())
      place('instant-roundtrip-first')
      return
    end
  end
  assert(status.protected.valid and status.protected.unit_number==status.protected_unit)
  if status.phase=='first' then
    if fresh then
      local result=remote.call('fabric-v1','status',1,'instant-roundtrip-first')
      assert(not result.error,result.error)
      if result.status~='settled' then return end
    end
    local ref=assert(by_template())
    status.first_curve=assert(curve())
    status.first_controller=assert(controller())
    status.first_controller_unit=status.first_controller.unit_number
    local err,children=remote.call('things','get_children',status.first_controller)
    assert(not err and children)
    status.children={}
    for _,child in pairs(children) do status.children[#status.children+1]=child.entity end
    assert(#status.children==3)
    status.ref=ref.id
    status.phase='remove'
    remote.call('fabric-instant-removal-probe','poll',ref.id)
    return
  elseif status.phase=='remove' then
    local v=remote.call('fabric-instant-removal-probe','poll',status.ref)
    if not v then return end
    assert(v.removed,'Remove failed after fresh public Add')
    assert(not status.first_curve.valid and not curve())
    assert(not status.first_controller.valid and not controller(), 'The exact original controller survived')
    for _, child in ipairs(status.children) do assert(not child.valid, 'Original private child survived') end
    assert(world.count_entities_filtered{name='storage-tank',position={1219.5,1335.5},radius=.1}==0,
      'Original storage tank survived')
    status.phase='readd'
    place('instant-roundtrip-readd')
    return
  else
    local result=remote.call('fabric-v1','status',1,'instant-roundtrip-readd')
    assert(not result.error,result.error)
    if result.status~='settled' then return end
    return {curve=assert(curve()).unit_number,reference=assert(by_template()).id,
      first_controller=status.first_controller_unit,
      controller=assert(controller()).unit_number,protected=status.protected_unit}
  end

end})
