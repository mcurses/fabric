-- Appended only to the disposable preparation profile.
remote.add_interface('fabric-native-fixture-prep', {
  prepare = function(template_id, with_placement, mode)
    if storage.fabric_desktop_placement then return storage.fabric_desktop_placement end
    local player = assert(game.get_player(1))
    local db = assert(R.store())
    assert(not storage.fabric_job and not R.has_robot_work(), 'Settle the copied report before preparing placements')
    assert(db.world_surface.name == 'nauvis' and db.sandbox, 'Expected the original Nauvis sandbox')
    local template = assert(R.template(template_id))
    local world = db.world_surface
    local center = {x = db.world_width * 8, y = db.world_height * 8}
    local bounds = {left_top = {x = -20, y = -20}, right_bottom = {x = 20, y = 20}}
    -- CS2 Requester extends The Grid's elevated route at (+81, -77).
    -- Its supporting pillar at (+82, -77) belongs to the authored origin.
    local support
    if template.name == 'CS2 Requester' then
      for _, layer in ipairs(R.layers(assert(template.origin_id))) do
        for _, entity in ipairs(layer.snapshot.entities or {}) do
          if entity.name == 'rail-support' and entity.position.x == 82 and entity.position.y == -77
            and (entity.direction or 0) == 4 then support = S.copy(entity) end
        end
      end
      assert(support, 'The saved CS2 Requester origin lost its authored support at (+82, -77)')
      bounds.right_bottom.x = 84
    end
    for _, layer in ipairs(R.layers(template.id)) do
      local extent = S.bounds(layer.snapshot)
      bounds.left_top.x = math.min(bounds.left_top.x, extent.left_top.x)
      bounds.left_top.y = math.min(bounds.left_top.y, extent.left_top.y)
      bounds.right_bottom.x = math.max(bounds.right_bottom.x, extent.right_bottom.x)
      bounds.right_bottom.y = math.max(bounds.right_bottom.y, extent.right_bottom.y)
    end
    local halo = math.max(db.world_width/2 + 17, db.world_height/2 + 17,
      math.abs(bounds.left_top.x) + 9, math.abs(bounds.left_top.y) + 9, bounds.right_bottom.x + 9, bounds.right_bottom.y + 9)
    world.request_to_generate_chunks(center, math.ceil(halo/32) + 1)
    world.force_generate_chunk_requests()
    local area = {{center.x-halo, center.y-halo}, {center.x+halo, center.y+halo}}
    assert(world.count_entities_filtered{area = area, force = player.force} == 0, 'Fixture site overlaps a saved player entity')
    for _, obstacle in ipairs(world.find_entities_filtered{area = area, force = 'neutral'}) do obstacle.destroy() end
    for _, enemy in ipairs(world.find_entities_filtered{area = area, force = 'enemy'}) do enemy.destroy() end
    local tiles = {}
    for x = math.floor(center.x-halo), math.ceil(center.x+halo) do
      for y = math.floor(center.y-halo), math.ceil(center.y+halo) do
        tiles[#tiles+1] = {name = 'refined-concrete', position = {x,y}}
        if #tiles == 8192 then world.set_tiles(tiles, false, false, true, false); tiles = {} end
      end
    end
    world.set_tiles(tiles, false, false, true, false)
    player.force.chart(world, area)

    local old_origin = db.world_origin
    db.build_mode = 'instant'
    local placed_origin = R.create(player, {name = 'Placement QA origin', is_origin = true,
      width = db.world_width, height = db.world_height, padding = 0})
    if support then
      support.entity_number = 1
      placed_origin.snapshot.entities = {support}
    end
    db.world_origin = placed_origin.id
    local fixture_origin = db.world_origin
    local cell = R.create_instance(player, center)
    cell.name = 'Placement QA'
    db.world_origin = old_origin
    local reference
    if with_placement then
      reference = R.add_reference(player, {workspace = 'world', camera_area = cell}, template.id, center)
    end
    db.build_mode = mode
    local position = assert(world.find_non_colliding_position('character', center, 32, .5), 'No free viewpoint in fixture')
    if player.controller_type == defines.controllers.remote then
      -- A disconnected remote player has no LuaEntity for their physical
      -- character. Give the copied sandbox a physical viewpoint at the same
      -- site so its native Edit instance button can enter editor mode there.
      player.set_controller{type = defines.controllers.god}
      assert(player.teleport(position, world), 'Cannot move the sandbox player to the fixture')
      player.set_controller{type = defines.controllers.remote, surface = world, position = position}
    else
      assert(player.teleport(position, world), 'Cannot navigate to fixture')
    end
    player.zoom = .47
    local workspace = storage.players[player.index]
    workspace.workspace = 'world'
    workspace.camera_area = cell
    workspace.parent_template = nil
    workspace.items = cell.items
    workspace.world_camera_mode = true
    workspace.pending_slots = nil
    workspace.placement = nil
    ui.close(player)
    workspace.location = {x = math.floor(player.display_resolution.width * .55),
                          y = math.floor(player.display_resolution.height * .35)}
    for _, window in pairs(player.gui.screen.children) do
      if window.name == 'fabric_remove_confirm' or window.name == 'fabric_template_picker' then window.destroy() end
    end
    ui.build(player, workspace)
    storage.fabric_refresh_requested = true
    local result = {ready = true, template_id = template_id, template_name = template.name, with_placement = with_placement,
      mode = mode, cell = cell.id, reference = reference and reference.id, surface = world.name, origin = fixture_origin,
      center = center, camera = position, physical = player.physical_position, zoom = player.zoom, footprint = bounds}
    storage.fabric_desktop_placement = result
    return result
  end,
  finish = function()
    return assert(storage.fabric_desktop_placement)
  end,
})
