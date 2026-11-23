-- Appended to Fabric only in the disposable headless setup profile.
local function library_layout(player,db,recovery)
  db.build_mode='instant'
  player.set_active_quick_bar_page(1,1)
  player.set_quick_bar_slot(1,1,'small-lamp')
  local main=player.get_main_inventory()
  if main then main.insert{name='small-lamp',count=30} end
  for _,character in pairs(player.get_associated_characters()) do
    local body=character.get_inventory(defines.inventory.character_main)
    if body then body.insert{name='small-lamp',count=30} end
  end
  local rows={}
  for _,template in ipairs(R.catalog()) do
    local area=assert(template.area,'Expected each template to have its authored layout')
    local surface=db.collection_surface
    local relative={}
    local function add(snapshot)
      for _,piece in ipairs(snapshot.entities or {}) do relative[#relative+1]=piece.position end
    end
    if template.origin_id then
      for _,layer in ipairs(R.layers(template.origin_id)) do add(layer.snapshot) end
    end
    for _,ref in ipairs(template.children) do
      if ref.preview_only then
        for _,layer in ipairs(R.layers(ref.template_id,nil,ref.slot_assignments)) do add(S.transform(layer.snapshot,ref)) end
      end
    end
    local preview,best
    for _,position in ipairs(relative) do
      if position.x>=-39 and position.x<=-9 and math.abs(position.y)<=19 then
        local point={x=area.center.x+position.x,y=area.center.y+position.y}
        local distance=math.abs(position.x+24)+math.abs(position.y-6)
        if (not best or distance<best) and #surface.find_entities_filtered{
          position=point,radius=.25,force=player.force,limit=1,
        }==0 then
          best=distance;preview=position
        end
      end
    end
    local lamp
    for _,x in ipairs{-25.5,-21.5,-29.5,-17.5,-33.5} do
      for _,y in ipairs{6.5,10.5,14.5,-5.5,-9.5} do
        local point={x=area.center.x+x,y=area.center.y+y}
        local underlay=false
        for _,piece in ipairs(relative) do
          if math.abs(piece.x-x)<1.6 and math.abs(piece.y-y)<1.6 then underlay=true;break end
        end
        if not underlay and S.inside(point,area.edit_bounds) and surface.can_place_entity{
          name='small-lamp',position=point,force=player.force,
        } then
          lamp={x=x,y=y};break
        end
      end
      if lamp then break end
    end
    rows[#rows+1]={template_id=template.id,name=template.name,original_version=template.version,
      published_versions=R.version_numbers(template),lamp_offset=lamp,underlay_offset=preview,
      underlay_enabled=template.show_underlay~=false,anchor_slots=#(template.slot_definitions or {}),
      slot_eligible=template.slot_eligible,entity_count=#template.snapshot.entities,
      dimensions=template.width..' × '..template.height}
  end
  return {ready=true,surface=db.collection_surface.name,rows=rows,recovery=recovery}
end

local function stock_library_checkpoint(player,db)
  local supplied={}
  if not R.has_robot_work() then return supplied end
  local work=db.robot_work
  local inventory=assert(db.world_surface.find_entity('storage-chest',{11.5,3.5}),
    'Saved demo needs its original logistic storage chest').get_inventory(defines.inventory.chest)
  local missing={}
  for _,entry in pairs(work.robot_build and work.robot_build.builds or {}) do
    if not (entry.body and entry.body.valid) then
      assert(entry.force==player.force.index and entry.surface==db.world_surface.index,
        'A saved request belongs to a different site or force')
      local spec=assert(entry.spec)
      local item=assert((prototypes.entity[spec.name].items_to_place_this or {})[1],
        'No native item for '..spec.name)
      local quality=spec.quality or 'normal'
      local key=item.name..'/'..quality
      missing[key]=missing[key] or {name=item.name,quality=quality,count=0}
      missing[key].count=missing[key].count+item.count
    end
  end
  for key,item in pairs(missing) do
    local count=math.max(0,item.count-inventory.get_item_count{name=item.name,quality=item.quality})
    if count>0 then
      assert(inventory.insert{name=item.name,quality=item.quality,count=count}==count,
        'Not enough storage to resume the saved construction orders')
      supplied[key]=count
    end
  end
  return supplied
end

remote.add_interface('fabric-native-fixture-prep',{
  prepare=function(clear_bay)
    local player=assert(game.get_player(1),'The copied demo must contain player 1')
    local db=assert(R.store(),'The copied demo has no Fabric workspace')
    assert(db.sandbox and not db.attached,'Library fixture preparation needs the disposable demo')
    assert(not storage.fabric_job,'Finish the saved foreground edit before preparing the library fixture')
    local recovery={}
    if R.has_robot_work() then
      local selected,cell
      for _,candidate in ipairs(db.cells) do
        for _,ref in ipairs(candidate.items) do
          if ref.template_id and R.template(ref.template_id).name=='Bay spine' then
            selected,cell=ref,candidate;break
          end
        end
        if selected then break end
      end
      assert(selected and next(selected.slot_assignments or {}),'Saved native work needs a populated Bay spine')
      recovery.original_assignments=S.copy(selected.slot_assignments)
      if clear_bay then
        recovery.request='desktop-library-clear-bay'
        local queued=remote.call('fabric-v1','submit',player.index,recovery.request,{
          action='slot_apply',cell_id=cell.id,ref_id=selected.id,assignments={},expected_assignments=selected.slot_assignments,
        })
        assert(queued.status=='queued',queued.error or 'Could not recalibrate the copied Bay requests')
      else
        recovery.supplied=stock_library_checkpoint(player,db)
      end
    else
      recovery.supplied={}
    end
    storage.fabric_desktop_library={recovery=recovery}
    return {ready=false,recovery=recovery}
  end,
  finish=function()
    local fixture=assert(storage.fabric_desktop_library,'Prepare the fixture first')
    local player=assert(game.get_player(1))
    local db=R.store()
    local recovery=fixture.recovery
    if recovery.request and not recovery.supplied then
      local current=remote.call('fabric-v1','status',player.index,recovery.request)
      assert(current.status~='failed' and current.status~='interrupted',current.error or current.status)
      if current.status~='settled' then return {ready=false,phase=current.status} end
      recovery.supplied=stock_library_checkpoint(player,db)
    end
    if R.has_robot_work() then
      local progress=R.robot_progress(4)
      assert(not progress.error or progress.construction_pending>0 or progress.deconstruction_pending>0,progress.error)
      return {ready=false,by_state=progress.by_state,error=progress.error}
    end
    local result=library_layout(player,db,recovery)
    storage.fabric_desktop_library=nil
    return result
  end,
})
