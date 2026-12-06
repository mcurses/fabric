-- Read-only, current-tick engine construction job observation. Tags/geometry
-- alone do not prove which overlapping runtime ghost the robot constructed.
local RobotOrders=require('__fabric-ui-playground__/robot_orders')
local J={}
function J.poll()
 local surfaces={}
 for _,refs in ipairs{storage.fabric_history_refs or{},storage.vanilla_cut_refs or{}}do
  for _,g in pairs(refs)do if g.valid and g.type=='entity-ghost'then surfaces[g.surface.index]=true end end
 end
 local frame={tick=game.tick,robots={},surface_count=0}
 for si in pairs(surfaces)do local sf=game.surfaces[si];if sf then frame.surface_count=frame.surface_count+1
  -- A robot may hold orders for several ghosts (RobotOrders): every one of them is its job.
  for _,order in ipairs(RobotOrders.orders(sf))do local key=tostring(order.unit);local job=frame.robots[key]
   if job then job.targets[order.target_unit]=true else frame.robots[key]={target=order.target_unit,targets={[order.target_unit]=true},surface=si}end end
 end end
 storage.fabric_robot_jobs=frame
end
function J.take(robot)
 local s=storage.fabric_robot_jobs;if not(s and robot and robot.valid)then return end
 local key=tostring(robot.unit_number);local job=s.robots[key];s.robots[key]=nil
 s.callbacks=(s.callbacks or 0)+1
 if job then return {tick=s.tick,robot=robot.unit_number,target=job.target,targets=job.targets,surface=job.surface}end
end
function J.matches(proof,ghost)
 if not(proof and proof.tick==game.tick and (proof.target==ghost or (proof.targets and proof.targets[ghost])))then return false,{sample_tick=proof and proof.tick,callback_tick=game.tick,robot=proof and proof.robot,observed_target=proof and proof.target,required_target=ghost}end
 return true
end
function J.snapshot()return storage.fabric_robot_jobs or{}end
return J
