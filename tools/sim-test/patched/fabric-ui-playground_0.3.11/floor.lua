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
local RobotBuilder=require('__fabric-ui-playground__/robot_builder')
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
  for i=1,#list do
    -- Raised, so that other mods (a ghost scanner that passes the network's wants on to the trains) learn of it at once.
    if surface.create_entity{name='tile-ghost',inner_name=tile,position=list[i].position,force=force,raise_built=true} then n=n+1 end
  end
  return n
end

-- Whether the floor of CELL is still to be built: it was never laid there, or its tile ghosts still wait.
function M.waiting(db,cell)
  local grid=db.world_origin and db.templates[db.world_origin]
  local tile=M.tile(grid);if not tile then return false end
  if cell.floor_laid==nil then return true end
  local force=game.forces[db.force_index or 'player']
  -- A search cannot filter tile ghosts by their tile (`ghost_name` takes entity names only).
  for _,g in ipairs(db.world_surface.find_entities_filtered{area=cell.bounds,type='tile-ghost',force=force}) do
    if g.valid and g.ghost_name==tile then return true end
  end
  return false
end

-- Robots get the floor only after the parts, and a floor goes out whole. The network's wants reach the trains through
-- a ghost scanner that lists at most so many ghosts (1000 by default), in no order: tens of thousands of floor ghosts
-- filled that list with concrete, the parts' items were never asked for, and the trains stood still while the
-- instance was far from done. So the floor of an instance is ordered once its robot plan is closed (every part stands
-- or is left out), and only while no robot network that reaches its ground still has parts of an instance to build;
-- a floor already ordered in such a network is taken back (laid tiles stay) and ordered again, whole, once the parts
-- stand. Whole, so the trains bring it in few full deliveries. *"Wenn ich den Ghost Scanner angucke, der die
-- Requests an Cybersyn weiterleitet, dann steht ja immer so 300 Concrete und sonst nichts … Die meiste Zeit stehen
-- die Trains ruhig, obwohl das ganze Ding bei weitem noch nicht fertig ist"*, *"a few hundred floor at once, das
-- legt doch mein Train Network lahm. Ich will doch so wenig wie möglich Trains haben."* (Max, 2026-12-06)
-- Raised when the floor rules for robots change: every floor ghost Fabric ordered by older rules where parts are
-- still to be built is taken back once.
local FLOOR_REV=1
function M.parts_stand(cell)
  local work=RobotBuilder.work()
  return cell.baseline~=nil and not (work and work.scopes and work.scopes[cell.id])
end
-- The robot networks whose construction area reaches a square, read at its centre, corners and edge middles
-- (a scanner counts every ghost in that area, also one deep in the neighbouring square).
local function networks(db,cell,force,into)
  local b=cell.bounds
  local xs={b.left_top.x+1,(b.left_top.x+b.right_bottom.x)/2,b.right_bottom.x-1}
  local ys={b.left_top.y+1,(b.left_top.y+b.right_bottom.y)/2,b.right_bottom.y-1}
  into=into or {}
  for _,x in ipairs(xs) do for _,y in ipairs(ys) do
    for _,net in ipairs(db.world_surface.find_logistic_networks_by_construction_area({x=x,y=y},force)) do
      if net.valid then into[net.network_id]=true end
    end
  end end
  return into
end
-- Takes back the floor ghosts in one square. Returns how many.
local function take_back(db,cell,tile,force)
  local n=0
  for _,g in ipairs(db.world_surface.find_entities_filtered{area=cell.bounds,type='tile-ghost',force=force}) do
    if g.valid and g.ghost_name==tile then g.destroy();n=n+1 end
  end
  if n>0 then cell.floor_laid=nil;cell.floor_block=nil end
  return n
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
  if (db.floor_rev or 0)<FLOOR_REV then
    db.floor_rev=FLOOR_REV
    for _,cell in ipairs(db.cells or {}) do cell.floor_trim=true end
  end
  -- The networks that still have parts to build: those reaching an instance whose robot plan is open and has ghosts.
  local busy
  local function held(cell)
    if not M.parts_stand(cell) then return true end
    if not robots then return false end
    if busy==nil then
      busy=false
      -- A plan that is open but has no ghost left to build holds nothing back (Instance 6 in Max's save).
      for _,other in ipairs(db.cells or {}) do
        if not M.parts_stand(other) and db.world_surface.count_entities_filtered{area=other.bounds,type={'entity-ghost','item-request-proxy'},force=force,limit=1}>0 then
          busy=networks(db,other,force,busy or nil)
        end
      end
    end
    if not busy then return false end
    for id in pairs(networks(db,cell,force)) do if busy[id] then return true end end
    return false
  end
  for _,cell in ipairs(db.cells or {}) do
    local own=cell.baseline and tracked(cell) -- a square still built by robots has no reading yet
    if tile and not own and (cell.floor_trim or cell.floor_open) and held(cell) then
      cell.floor_trim=nil;cell.floor_open=nil
      if take_back(db,cell,tile,force)>0 then return nil end
    end
    cell.floor_trim=nil
    if cell.floor_open and game.tick%600<10 and cell.floor_laid~=nil
      and db.world_surface.count_entities_filtered{area=cell.bounds,type='tile-ghost',force=force,limit=1}==0 then cell.floor_open=nil end
    local done=cell.floor_laid==want or (robots and tile and cell.floor_laid==tile)
    if not done and not held(cell) then
      if not tile or own then cell.floor_laid=want;cell.floor_block=nil
      else
        local b=cell.bounds
        local columns=math.ceil((b.right_bottom.x-b.left_top.x)/BLOCK)
        local rows=math.ceil((b.right_bottom.y-b.left_top.y)/BLOCK)
        local i=cell.floor_block or 0
        local x=b.left_top.x+(i%columns)*BLOCK;local y=b.left_top.y+math.floor(i/columns)*BLOCK
        local n=M.lay(db.world_surface,force,{left_top={x=x,y=y},right_bottom={x=math.min(x+BLOCK,b.right_bottom.x),y=math.min(y+BLOCK,b.right_bottom.y)}},tile,robots)
        local report=db.floor_report or {cells={},tiles=0,ghosts=robots,tile=tile,grid=grid.name}
        db.floor_report=report
        if n>0 then
          if robots then cell.floor_open=true end
          report.tiles=report.tiles+n;if not report.cells[cell.name] then report.cells[cell.name]=true;report.cells[#report.cells+1]=cell.name end
        end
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
    ..' in '..list..': '..report.tiles..' tiles'..(report.ghosts and ', as ghosts the robots build from the network once every part around them stands' or '')
    ..'. Water and floors laid by hand stay as they are.'
end
return M
