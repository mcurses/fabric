-- Native ghost artwork on an isolated force: no construction bots and no capture.
local S=require('__fabric-ui-playground__/snapshots')
local M={}
-- Several drawers show previews in the same place: the references under a template, the row a pointer rests on, a
-- slot preview, a placement being chosen. Two ghosts of one object cannot stand on one spot (the game refuses the
-- second rail), so a ghost that is asked for twice is shared: it stands as long as one drawer still wants it.
-- Without this, whichever drawer came second got holes, and clearing the first tore holes into the second.
local function shares() storage.fabric_preview_shares=storage.fabric_preview_shares or {};return storage.fabric_preview_shares end
function M.clear(objects)
  local held=shares()
  for _,e in pairs(objects or {}) do if e.valid then
    local id=e.unit_number;local n=id and held[id]
    if n and n>1 then held[id]=n-1 else if id then held[id]=nil end;e.destroy() end
  end end
end
local function standing(surface,force,e,p)
  for _,g in pairs(surface.find_entities_filtered{type='entity-ghost',ghost_name=e.name,position=p,force=force}) do
    if g.position.x==p.x and g.position.y==p.y and g.direction==(e.direction or 0) and g.unit_number then return g end
  end
end
-- The game removes a ghost the moment the player builds something on its spot. Puts back the ghosts of `snapshot`
-- that no longer stand, so a preview keeps showing what belongs there (and what it collides with). Ghosts that
-- still stand are left alone and not counted again. Returns only the ghosts it made.
function M.restore(surface,snapshot,center)
  local force=game.forces['Fabric Preview'];if not force then return {} end
  return M.show(surface,snapshot,center,function(e,p) return not standing(surface,force,e,p) end)
end
function M.show(surface,snapshot,center,filter)
  local force=game.forces['Fabric Preview'] or game.create_force('Fabric Preview')
  local ghosts={};local held=shares()
  for _,e in ipairs(snapshot.entities or {}) do
    local p={x=center.x+e.position.x,y=center.y+e.position.y}
    if not filter or filter(e,p) then
      local g=standing(surface,force,e,p)
      if g then held[g.unit_number]=(held[g.unit_number] or 1)+1;ghosts[#ghosts+1]=g
      else
        g=surface.create_entity{name='entity-ghost',inner_name=e.name,position=p,direction=e.direction or 0,
          force=force,quality=e.quality,type=e.type,expires=false,raise_built=false,tags={fabric_preview=true}}
        if g then g.destructible=false;g.minable_flag=false;ghosts[#ghosts+1]=g end
      end
    end
  end
  return ghosts
end
return M
