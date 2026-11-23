script.on_event(defines.events.on_tick,function()
  local player=game.get_player(1)
  if not player or game.tick<6 then return end
  if not player.character then assert(player.create_character()) end
  local world=player.physical_surface
  local position=player.physical_position
  local character=assert(player.character)
  local force=player.force
  local old_cheats=player.cheat_mode
  local old_research=force.technologies.automation.researched
  world.set_tiles{{name='stone-path',position=position}}
  local site=world.create_entity{name='steel-chest',position={x=position.x+5.5,y=position.y+.5},force=force}
  assert(site,'Attach test needs a free site')
  site.get_inventory(defines.inventory.chest).insert{name='iron-plate',count=31}

  local drafts=remote.call('fabric-ui-test','prepare_attached_workspace',player.index,64)
  local workspace=remote.call('fabric-v1','catalog')
  assert(workspace.build_mode=='robots' and not workspace.sandbox)
  assert(#workspace.templates==1 and #workspace.instances==0)
  assert(player.character==character and player.controller_type==defines.controllers.character)
  assert(player.physical_surface==world and player.physical_position.x==position.x and player.physical_position.y==position.y)
  assert(player.cheat_mode==old_cheats and force.technologies.automation.researched==old_research)
  assert(world.get_tile(position).name=='stone-path' and site.valid)
  assert(site.get_inventory(defines.inventory.chest).get_item_count('iron-plate')==31)

  remote.call('fabric-ui-test','focus_attached_template',player.index)
  assert(player.controller_type==defines.controllers.remote and player.surface.index==drafts)
  assert(player.character==character and player.physical_surface==world)
  assert(player.physical_position.x==position.x and player.physical_position.y==position.y)
  log('ROBOT_ATTACH_PASS')
  script.finish_test(true)
end)
