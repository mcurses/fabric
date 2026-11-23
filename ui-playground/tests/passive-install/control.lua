script.on_event(defines.events.on_tick, function(event)
  if event.tick < 6 then return end
  local player = game.get_player(1)
  if not player then return end

  assert(not script.active_mods['fabric-ui-test-driver'], 'Run with the ordinary Fabric profile')
  assert(player.controller_type == defines.controllers.character, 'Fabric changed the player controller')
  assert(not player.cheat_mode, 'Fabric enabled cheat mode')
  assert(not player.force.technologies['automation'].researched, 'Fabric researched technologies')
  assert(player.surface == game.surfaces.nauvis, 'Fabric relocated the player')
  assert(not player.gui.screen.fabric_ui_playground and not player.gui.top.fabric_ui_meta,
    'Fabric opened the editor or navigation before opt-in')
  for _, surface in pairs(game.surfaces) do
    assert(not surface.name:match('^Fabric '), 'Fabric created a workspace before opt-in')
  end
  local catalog = remote.call('fabric-v1', 'catalog')
  assert(#catalog.templates == 0 and #catalog.instances == 0, 'Fabric initialized a catalog before opt-in')
  log('FABRIC_PASSIVE_INSTALL_PASS')
  script.finish_test(true)
end)
