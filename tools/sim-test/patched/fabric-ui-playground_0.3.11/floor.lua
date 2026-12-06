-- The floor of a base grid: the tile laid under every instance square on that grid, or none.
--
-- It is a fact of the grid template (`grid.floor`, nil meaning refined concrete, what Instant build always laid), set
-- on the Base grid row of a template on that grid. Changing it is an edit of the template being edited, like its
-- other switches that reach the World: one pending change (`t.floor_draft`), stored for the grid by Stitch, undone by
-- Discard. The World follows by itself, one instance square at a time (`M.follow`): Instant build lays the tiles,
-- robots get tile ghosts and take the tiles from the network. Only natural ground (and landfill) is floored: water,
-- a tile ghost already ordered (landfill under a ghost over water) and a floor the player laid stay as they are.
-- Choosing "None" stops laying floor; what was laid stays, since a laid floor cannot be told from one the player
-- laid on purpose, and taking it away would take ground from under his objects.
-- Tiles are no change in an instance whose tiles Fabric does not read (built by robots, or with no floor): the floor
-- is laid only there; an instance whose tiles are read (built at once on concrete) got its floor when it was made.
-- *"Ich dachte, der Concrete gehört zum Grid dazu. Warum wird der denn da gebaut und da nicht?"*,
-- *"yes build the floor setting on the grid row"* (Max, 2026-12-06)
local M={}

M.CHOICES={
  {key='refined-concrete',caption='Refined concrete'},
  {key='none',caption='None'},
}
local function caption(key)
  for _,c in ipairs(M.CHOICES) do if c.key==key then return c.caption end end
  return key
end
M.caption=caption

-- The stored floor of a grid template: a tile name or 'none'.
function M.stored(grid) return (grid and grid.floor) or 'refined-concrete' end
-- The tile laid under the instances of a grid, nil for none.
function M.tile(grid) local f=M.stored(grid);return f~='none' and f or nil end
-- What the Edit window of T shows for the floor of its grid: the pending choice, else the stored one.
function M.edited(t,grid) return t.floor_draft or M.stored(grid) end
function M.pending(t,grid) return t.floor_draft~=nil and grid~=nil and t.floor_draft~=M.stored(grid) end
function M.discard(t) t.floor_draft=nil end
-- The row's switch: floor laid or none. A choice equal to the stored one is no edit.
function M.toggle(t,grid)
  local now=M.edited(t,grid)
  local next_key=now=='none' and 'refined-concrete' or 'none'
  t.floor_draft=next_key~=M.stored(grid) and next_key or nil
  t.review_cache=nil
end
-- The one change in the template's change list.
function M.changes(t,grid)
  if not M.pending(t,grid) then return {} end
  return {{kind='Floor',floor=true,what='Floor of '..grid.name..': '..caption(M.stored(grid))..' → '..caption(t.floor_draft)}}
end
-- Stitch: the choice is stored for the grid. Returns true when the stored floor changed.
function M.commit(t,grid)
  if not M.pending(t,grid) then t.floor_draft=nil;return false end
  grid.floor=t.floor_draft~='refined-concrete' and t.floor_draft or nil
  t.floor_draft=nil
  return true
end

-- Ground the floor may be laid on: natural ground and landfill. Not water (the tile needs ground), not the void,
-- not a floor anyone laid (stone path, concrete: those can be mined, natural ground cannot).
local natural_cache={}
local function natural(name)
  local hit=natural_cache[name];if hit~=nil then return hit end
  local p=prototypes.tile[name]
  local ok=p~=nil and name~='out-of-map' and not (p.mineable_properties and p.mineable_properties.minable)
    and not (p.collision_mask and p.collision_mask.layers and p.collision_mask.layers.water_tile)
  natural_cache[name]=ok
  return ok
end
M.natural=natural

-- Lays TILE over the natural ground in BOUNDS: at once, or as tile ghosts for the robots. Returns how many.
function M.lay(surface,force,bounds,tile,ghosts)
  local ordered={}
  for _,g in ipairs(surface.find_entities_filtered{area=bounds,type='tile-ghost'}) do
    if g.valid then
      if not ghosts and g.ghost_name==tile and g.force==force then g.destroy()
      else ordered[g.position.x..','..g.position.y]=true end
    end
  end
  local list={}
  for _,t in ipairs(surface.find_tiles_filtered{area=bounds,name={tile,'out-of-map'},invert=true}) do
    local p=t.position
    if natural(t.name) and not ordered[(p.x+.5)..','..(p.y+.5)] and not ordered[p.x..','..p.y] then list[#list+1]={name=tile,position=p} end
  end
  if not ghosts then
    for i=1,#list,8192 do
      surface.set_tiles({table.unpack(list,i,math.min(#list,i+8191))},false,false,true,false)
    end
    return #list
  end
  local n=0
  for _,entry in ipairs(list) do
    if surface.create_entity{name='tile-ghost',inner_name=tile,position=entry.position,force=force} then n=n+1 end
  end
  return n
end

-- Whether the floor of CELL is still to be built: it was never laid there, or its tile ghosts still wait.
function M.waiting(db,cell)
  local grid=db.world_origin and db.templates[db.world_origin]
  local tile=M.tile(grid);if not tile then return false end
  if cell.floor_laid==nil then return true end
  local force=game.forces[db.force_index or 'player']
  return db.world_surface.count_entities_filtered{area=cell.bounds,type='tile-ghost',ghost_name=tile,force=force,limit=1}>0
end

-- The World follows the floor, one block of one instance square per call (the work does not grow with the save).
-- `tracked(cell)` says whether Fabric reads that square's tiles; such a square got its floor when it was made and
-- every other tile in it is the player's change, so nothing is laid there. Returns a line to say once all is laid.
local BLOCK=32
function M.follow(db,tracked)
  local grid=db.world_origin and db.templates[db.world_origin];if not grid then return nil end
  local tile=M.tile(grid)
  local robots=db.build_mode=='robots'
  local want=tile and (robots and tile..'@ghosts' or tile) or 'none'
  local force=game.forces[db.force_index or 'player']
  for _,cell in ipairs(db.cells or {}) do
    local done=cell.floor_laid==want or (robots and tile and cell.floor_laid==tile)
    -- A square robots are still building has no reading yet; its floor is ordered beside the rest of its ghosts.
    local building=robots and not cell.baseline
    if (cell.baseline or building) and not done then
      if not tile or (not building and tracked(cell)) then cell.floor_laid=want;cell.floor_block=nil
      else
        local b=cell.bounds
        local columns=math.ceil((b.right_bottom.x-b.left_top.x)/BLOCK)
        local rows=math.ceil((b.right_bottom.y-b.left_top.y)/BLOCK)
        local i=cell.floor_block or 0
        local x=b.left_top.x+(i%columns)*BLOCK;local y=b.left_top.y+math.floor(i/columns)*BLOCK
        local n=M.lay(db.world_surface,force,{left_top={x=x,y=y},right_bottom={x=math.min(x+BLOCK,b.right_bottom.x),y=math.min(y+BLOCK,b.right_bottom.y)}},tile,robots)
        local report=db.floor_report or {cells={},tiles=0,ghosts=robots,tile=tile,grid=grid.name}
        db.floor_report=report
        if n>0 then report.tiles=report.tiles+n;if not report.cells[cell.name] then report.cells[cell.name]=true;report.cells[#report.cells+1]=cell.name end end
        if i+1>=columns*rows then cell.floor_laid=want;cell.floor_block=nil else cell.floor_block=i+1 end
      end
      return nil
    end
  end
  local report=db.floor_report;db.floor_report=nil
  if not report or report.tiles==0 then return nil end
  local names=report.cells
  local list=table.concat(names,', ',1,math.min(#names,4))..(#names>4 and (' and '..(#names-4)..' more') or '')
  return 'The floor of '..report.grid..' ('..caption(report.tile):lower()..') is '..(report.ghosts and 'ordered' or 'laid')
    ..' in '..list..': '..report.tiles..' tiles'..(report.ghosts and ', as ghosts the robots build from the network' or '')
    ..'. Water and floors laid by hand stay as they are.'
end
return M
