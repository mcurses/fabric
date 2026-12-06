-- The construction robots of a surface and the ghost each is about to build, read once per tick for every reader
-- (the robot builder's order map, the identity tracker's robot jobs).
--
-- A search of the whole surface for robots walks every chunk of the map: 3 ms a tick in Max's save with 174 robots,
-- most of the lag. Every robot that carries an order belongs to a logistic network, so the robots are taken from the
-- networks of every force and from the personal networks of the players' characters and vehicles (0.05 ms). Every
-- 300 ticks the whole surface is searched as well; a robot with a construction order found outside all of them (a
-- spidertron no player sits in) switches that surface to the full search for the next 3600 ticks. The switch is
-- kept in the save, so every peer reads the same robots.
local M={}

local cache={tick=-1,surfaces={}}
local CHECK_EVERY,FULL_FOR=300,3600

-- Every ghost the robot has an order to build, not only its first order: a robot that fetches the item from a
-- chest beside the ghost picks it up and builds within the same tick, so its first order read at the start of that
-- tick was the pickup. Proved by the first order only, 25 parts of 5 instances in Max's save stood built while their
-- plans waited for good ("cancelled or could not be proved").
local function construct_targets(robot)
  local targets
  for _,order in ipairs(robot.robot_order_queue) do
    local target=order.type==defines.robot_order_type.construct and order.target
    if target and target.valid and target.type=='entity-ghost' then
      targets=targets or {};targets[#targets+1]=target
    end
  end
  return targets
end

local function from_networks(surface)
  local robots,seen={}, {}
  local function add(network)
    if not (network and network.valid) then return end
    for _,robot in pairs(network.construction_robots) do
      if robot.valid and robot.surface==surface and not seen[robot.unit_number] then
        seen[robot.unit_number]=true;robots[#robots+1]=robot
      end
    end
  end
  for _,force in pairs(game.forces) do
    for _,network in pairs(force.logistic_networks[surface.name] or {}) do add(network) end
  end
  for _,player in pairs(game.players) do
    for _,owner in pairs{player.character,player.vehicle} do
      if owner.valid and owner.surface==surface then
        local ok,network=pcall(function() return owner.logistic_network end)
        if ok then add(network) end
      end
    end
  end
  return robots,seen
end

local function read(surface)
  storage.fabric_robot_full_scan=storage.fabric_robot_full_scan or {}
  local robots,seen
  local full=storage.fabric_robot_full_scan[surface.index]
  if full and game.tick<full then
    robots=surface.find_entities_filtered{type='construction-robot'}
  else
    robots,seen=from_networks(surface)
    if game.tick%CHECK_EVERY==0 then
      for _,robot in ipairs(surface.find_entities_filtered{type='construction-robot'}) do
        if not seen[robot.unit_number] and construct_targets(robot) then
          storage.fabric_robot_full_scan[surface.index]=game.tick+FULL_FOR
          log('[Fabric] A construction robot outside every known logistic network has a construction order on '
            ..surface.name..'; robot orders are read by a full search there for '..FULL_FOR..' ticks.')
          robots=surface.find_entities_filtered{type='construction-robot'}
          break
        end
      end
    end
  end
  local list={}
  for _,robot in ipairs(robots) do
    for _,target in ipairs(construct_targets(robot) or {}) do
      list[#list+1]={robot=robot,unit=robot.unit_number,force=robot.force.index,target=target,
        target_unit=target.unit_number}
    end
  end
  return list
end

-- The construction orders of the robots on SURFACE, one row per ghost a robot is to build, as {robot, unit, force,
-- target, target_unit}; a robot with several orders has several rows. Read once per tick. A target may be built later in the same tick: read its unit from target_unit, test target.valid.
function M.orders(surface)
  if cache.tick~=game.tick then cache={tick=game.tick,surfaces={}} end
  local list=cache.surfaces[surface.index]
  if not list then list=read(surface);cache.surfaces[surface.index]=list end
  return list
end

return M
