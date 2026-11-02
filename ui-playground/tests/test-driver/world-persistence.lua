local M={}
local function find(el,name)
  if el.tags.action==name then return el end
  for _,child in ipairs(el.children or {}) do local found=find(child,name);if found then return found end end
end
local function action(p,name)
  for _,root in ipairs{p.gui.screen,p.gui.top,p.gui.left} do
    local el=find(root,name)
    if el then remote.call('fabric-ui-test','click',p.index,el);remote.call('fabric-ui-test','drain',p.index);return end
  end
  error('Missing action '..name)
end
function M.tick(e,mode)
  if e.tick%30~=0 or remote.call('fabric-ui-test','busy') then return end
  local p=game.get_player(1);if not p then return end
  if mode=='world-persistence' and not storage.world_seed then
    action(p,'world');p.teleport({6400,0},game.surfaces['Fabric World']);action(p,'edit_current');action(p,'create_instance')
    assert(p.surface.create_entity{name='wooden-chest',position={6420.5,20.5},force=p.force})
    p.surface.set_tiles{{name='stone-path',position={6421,21}}};action(p,'edit_current')
    storage.world_seed=true
    helpers.write_file('handover-catalog.json','{}',false)
    game.server_save('fabric-handover');storage.saved_tick=e.tick;return
  end
  if mode=='world-persistence' and e.tick<storage.saved_tick+60 then return end
  local db=remote.call('fabric-ui-test','inspect',p.index);local cell=db.cells[#db.cells]
  local row=cell.items[#cell.items]
  assert(row.world_snapshot and #row.world_snapshot.entities==1 and #row.world_snapshot.tiles==1,'Saved World snapshot survives load')
  assert(game.surfaces['Fabric World'].find_entity('wooden-chest',{6420.5,20.5}))
  if mode=='world-persistence-check' then
    action(p,'edit_current')
    local ids={};for _,r in ipairs(cell.items) do ids[#ids+1]=r.id end
    remote.call('fabric-ui-test','stage_order',p.index,ids);action(p,'apply_order')
    assert(game.surfaces['Fabric World'].find_entity('wooden-chest',{6420.5,20.5}),'Recorded content survives post-load apply')
    log('WORLD_SAVE_RELOAD_PASS');script.finish_test(true)
  else storage.finished=true;helpers.write_file('handover-ready.txt','ready',false) end
end
return M
