-- Instance-local, ordered snapshots. Hidden content is retained; only observed
-- edits to the visible composition update a row. No persistent entity identity.
local S=require('snapshots')
local D=require('diff')
local M={}
local R
function M.bind(runtime) R=runtime end
local function key(e,tile) return (tile and 'tile/' or '')..e.name..'@'..D.key(e) end
local function append(cell)
  local row=cell.items[#cell.items]
  if row and row.world_snapshot then return row end
  local db=R.store()
  row={id=db.next_ref,name='World',icon='item/landfill',world_snapshot=S.empty(),x=0,y=0,patches={}}
  db.next_ref=db.next_ref+1;cell.items[#cell.items+1]=row
  return row
end
local function wires(row,current,owners)
  local old=row.world_snapshot;local live={};local local_ids={}
  for _,e in ipairs(current.entities or {}) do live[e.entity_number]=e end
  for _,e in ipairs(old.entities or {}) do local_ids[key(e)]=e.entity_number end
  local visible={}
  for _,e in pairs(live) do local id=local_ids[key(e)];if id and owners[key(e)]==row.id then visible[id]=true end end
  local list={};local seen={}
  local function add(w) local k=table.concat(w,',');if not seen[k] then seen[k]=true;list[#list+1]=w end end
  for _,w in ipairs(old.wires or {}) do if not (visible[w[1]] and visible[w[3]]) then add(w) end end
  for _,w in ipairs(current.wires or {}) do
    local a,b=live[w[1]],live[w[3]]
    if a and b and owners[key(a)]==row.id and owners[key(b)]==row.id then
      local x,y=local_ids[key(a)],local_ids[key(b)];if x and y then add{x,w[2],y,w[4]} end
    end
  end
  old.wires=list
end
function M.scan(cells)
  local db=R.store()
  for _,cell in ipairs(cells or db.cells) do if cell.baseline then
    local current=S.capture(db.world_surface,game.forces.player,cell.bounds,cell.center)
    local changes=D.compare(cell.baseline,current)
    local by_id={};local old={};local footprints={};local owned=cell.owners or {};cell.owners=owned
    local baseline_tiles={}
    for _,t in ipairs(cell.baseline.tiles or {}) do baseline_tiles[key(t,true)]=true end
    for k in pairs(owned) do if k:sub(1,5)=='tile/' then owned[k]=nil end end
    for _,ref in ipairs(cell.items) do
      by_id[ref.id]=ref
      for _,c in ipairs(ref.patches or {}) do old[key(c.before or c.after,c.tile)]=ref.id end
      ref.patches={}
      if not ref.neighbor and not ref.origin and not ref.world_snapshot then footprints[ref.id]=S.bounds(R.reference_snapshot(cell,ref)) end
      -- Reconstruct tile ownership in row order, including template tiles.
      if not ref.neighbor then
        for _,layer in ipairs(R.reference_layers(ref)) do
          local snapshot=S.transform(layer.snapshot,ref)
          for _,t in ipairs(snapshot.tiles or {}) do
            local k=key(t,true);if baseline_tiles[k] then owned[k]=ref.id end
          end
        end
      end
    end
    local recorded={}
    for _,c in ipairs(changes) do
      local e=c.before or c.after
      local owner=owned[key(e,c.tile)] or old[key(e,c.tile)]
      -- Additions within a real template footprint remain template patches.
      -- The Grid is not a catch-all owner for every empty point in a cell.
      if not owner and not c.tile then
        for _,ref in ipairs(cell.items) do local b=footprints[ref.id];if b and S.inside(e.position,b) then owner=ref.id end end
      end
      local ref=owner and by_id[owner]
      if not ref then ref=append(cell);by_id[ref.id]=ref end
      if ref.world_snapshot then
        ref.world_snapshot=D.apply(ref.world_snapshot,{c})
        recorded[#recorded+1]=c
        if c.before then owned[key(c.before,c.tile)]=nil end
        if c.after then owned[key(c.after,c.tile)]=ref.id end
      else ref.patches[#ref.patches+1]=c end
    end
    -- Move recorded edits into the comparison baseline without rebuilding the map.
    if #recorded>0 then cell.baseline=D.apply(cell.baseline,recorded) end
    cell.groups=cell.groups or {}
    for _,ref in ipairs(cell.items) do
      if ref.world_snapshot then
        wires(ref,current,owned)
        local group={name='World',icon=ref.icon,entities={}};cell.groups[ref.id]=group
        for _,e in ipairs(ref.world_snapshot.entities or {}) do
          if owned[key(e)]==ref.id then local real=S.find(db.world_surface,e,cell.center);if real then group.entities[#group.entities+1]=real end end
        end
      end
    end
  end end
end
return M
