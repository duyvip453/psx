-- duyvip453/psx. Normal workers; UI/launcher controls are registered in UI3.lua.
return function(context)
    context = context or {}
    local features = {}
    local active = true
    local flags = {PSXFarm=false, PSXAutoOpenZone=false, PSXAutoHatch=false, PSXAutoDelete=false,PSXAutoUpgrades=false}
    local upgradeIDs={"Pet Strength","Pet Walkspeed","Player Walkspeed","More Diamonds","Pet Storage","Orb Pickup Distance"}
    local options = {PSXFarmTeleport=true, PSXFarmTarget="Nearest", PSXEggType="Egg 2", PSXEggQuota=15, PSXDeleteCount=3}
    features.Defaults = {
        PSXAutoUpgrades=false,PSXUpgradeList=table.clone(upgradeIDs),
        PSXFarm=false, PSXAutoOpenZone=false, PSXAutoHatch=false, PSXAutoDelete=false,
        PSXFarmTeleport=true, PSXFarmTarget="Nearest", PSXEggType="Egg 2",
        PSXEggQuota=15, PSXDeleteCount=3,
    }
    local library
    local transport = {}
    local target
    local petStates
    local pendingHatch
    local pendingDelete
    local worker
    local deleteWorker
    local epoch = 0
    local environment = getgenv()
    local previous = environment.DuyDuyPSXRuntime
    if previous and previous.Stop then previous.Stop() end
    local session = previous and previous.jobId == game.JobId and previous.session or {hatches={}}
    pendingHatch=session.pendingHatch
    pendingDelete=session.pendingDelete
    local pendingArea=session.pendingArea
    local nextAreaAttempt=0
    local runtime: any = {jobId=game.JobId, session=session, flags=flags, options=options, errors={}}
    environment.DuyDuyPSXRuntime = runtime

    -- ==================== PSX DATA / REQUESTS ====================
    local function api()
        if not library then
            library = context.library or require(game.ReplicatedStorage:WaitForChild("Library",15))
            assert(library and library.Loaded, "PSX Library is not ready")
        end
        return library
    end
    local function remote(name, event)
        local cacheKey = (event and "event:" or "function:")..name
        if transport[cacheKey] then return transport[cacheKey] end
        local network = api().Network
        local wrapper = event and network.Fire or network.Invoke
        assert(debug and debug.getupvalue, "Executor needs debug.getupvalue for PSX requests")
        -- Native resolver owns the JobId mapping; do not guess a RemoteFunction by name.
        local resolver = debug.getupvalue(wrapper,2)
        assert(type(resolver)=="function", "PSX network resolver unavailable")
        local instance = resolver(name)
        assert(typeof(instance)=="Instance" and instance:IsA(event and "RemoteEvent" or "RemoteFunction"), "PSX remote unavailable: "..name)
        transport[cacheKey] = instance
        return instance
    end
    local function invoke(name, ...)
        if context.invoke then return context.invoke(name, ...) end
        return remote(name,false):InvokeServer(...)
    end
    local function fire(name, ...)
        if context.fire then return context.fire(name, ...) end
        remote(name,true):FireServer(...)
    end
    local function report(kind,message)
        if runtime.errors[kind] == message then return end
        runtime.errors[kind] = message
        if message then warn("[PSX / "..kind.."] "..tostring(message)) end
    end
    local function save() return api().Save.Get() end
    local function character()
        local c = game.Players.LocalPlayer.Character
        local h = c and c:FindFirstChildOfClass("Humanoid")
        local r = c and c:FindFirstChild("HumanoidRootPart")
        if h and r and h.Health>0 then return c,h,r end
    end
    local function equipped(data)
        return api().Shared.IsHardcore and data.HardcorePetsEquipped or data.PetsEquipped or {}
    end
    local function highestArea()
        local L = api()
        local best,worldOrder,areaOrder
        for name,dir in pairs(L.Directory.Areas) do
            if not dir.isShop and not dir.hidden and dir.mult~=0 and L.RebornLock.AreaOpen(name)
                and L.WorldCmds.HasArea(name) and L.WorldCmds.HasAccess(dir.world) then
                local order = L.Directory.Worlds[dir.world].worldOrder or 0
                local position = dir.id or (dir.gate and dir.gate.cost) or 0
                if not best or order>worldOrder or order==worldOrder and position>areaOrder then
                    best,worldOrder,areaOrder = name,order,position
                end
            end
        end
        return best
    end

    -- ==================== PSX AUTO OPEN ZONE ====================
    -- Ordinary gates in the highest owned world's progression only. Special
    -- doors / locked updates / world travel keep their separate game rules.
    local function nextZone(area)
        local L=api()
        local current=L.Directory.Areas[area]
        if not current then return end
        local best,bestDir
        for name,dir in pairs(L.Directory.Areas) do
            if dir.world==current.world and not dir.isShop and not dir.hidden
                and not dir.hideGatePurchase and dir.gate and type(dir.id)=="number"
                and dir.id>(current.id or 0) and L.RebornLock.AreaOpen(name)
                and L.WorldCmds.HasAccess(dir.world) and not L.WorldCmds.HasArea(name)
                and type(dir.gate.cost)=="number" and type(dir.gate.currency)=="string" then
                if not bestDir or dir.id<bestDir.id or dir.id==bestDir.id and name<best then
                    best,bestDir=name,dir
                end
            end
        end
        return best,bestDir
    end
    local approachGate
    local function openZoneStep(area,token)
        local L=api()
        if pendingArea then
            if L.WorldCmds.HasArea(pendingArea.name) then
                pendingArea=nil
                session.pendingArea=nil
                report("Zone",nil)
                return false
            else
                report("Zone","Waiting for zone ownership confirmation; no additional purchase will be sent.")
                return true
            end
        end
        if not flags.PSXAutoOpenZone or os.clock()<nextAreaAttempt then return false end
        local name,dir=nextZone(area)
        if not name then report("Zone",nil);return false end
        local gate=dir.gate
        if (save()[gate.currency] or 0)<gate.cost then return false end
        if not active or epoch~=token or not L.WorldCmds.CanDoAction() then return false end
        if not approachGate(area,name,token) then return true end
        -- Movement yields: recheck permission, ownership and funds at the gate.
        if not active or epoch~=token or not flags.PSXAutoOpenZone then return true end
        if L.WorldCmds.HasArea(name) then return true end
        if not L.WorldCmds.CanDoAction() or (save()[gate.currency] or 0)<gate.cost then return true end
        -- Set pending BEFORE the request can yield; preserve it across re-exec.
        pendingArea={name=name}
        session.pendingArea=pendingArea
        nextAreaAttempt=os.clock()+5
        local accepted,message=invoke("Buy Area",name)
        if accepted==false then
            pendingArea=nil
            session.pendingArea=nil
            report("Zone",message or "Zone purchase was not accepted.")
        end
        -- nil / thrown requests are ambiguous: wait for replicated ownership,
        -- rather than sending the same potentially successful purchase again.
        return true
    end
    local travelArea
    local nextNativeTeleport=0
    local deniedWorldTrips={}
    local lastTravelWorld
    local moveTo,routeFantasy,changeWorld
    local teleportRetry={}
    local walkJumpAt=os.clock()+math.random(20,40)
    local walkSwayAt=os.clock()+math.random(5,10)
    local function chooseTeleportLanding(area)
        local L=api()
        local destination=L.Directory.Areas[area]
        local ceiling=destination.gate and destination.gate.cost or 0
        local candidates={}
        for name,entry in pairs(L.Directory.Areas)do
            local order=entry.gate and entry.gate.cost or -1
            if entry.world==destination.world and not entry.hidden
                and L.RebornLock.AreaOpen(name) and L.WorldCmds.HasArea(name)
                and (name==area or order<=ceiling) then
                candidates[#candidates+1]={name=name,order=order,price=tonumber(entry.teleportPrice)}
            end
        end
        table.sort(candidates,function(a,b)
            if a.name==area then return b.name~=area end
            if b.name==area then return false end
            if a.order~=b.order then return a.order>b.order end
            return a.name<b.name
        end)
        for _,entry in ipairs(candidates)do
            if L.WorldCmds.HasTeleport(entry.name)then return entry.name end
            local data=save()
            if entry.price and entry.price>=0 and (data.Diamonds or 0)>=entry.price
                and os.clock()>=(teleportRetry[entry.name] or 0) then
                teleportRetry[entry.name]=os.clock()+30
                local ok,message=invoke("Buy Teleport Area",entry.name)
                if ok==true then
                    local untilAt=os.clock()+3
                    repeat
                        if L.WorldCmds.HasTeleport(entry.name)then report("TeleportPurchase",nil);return entry.name end
                        task.wait(0.1)
                    until not active or os.clock()>=untilAt
                    -- Wait for ownership before issuing any other purchase.
                    return nil
                end
                if ok~=false then return nil end
                report("TeleportPurchase",tostring(message or "Teleport purchase rejected."))
            end
        end
    end
    local function coordinateTeleport(area)
        local L=api()
        local dir=L.Directory.Areas[area]
        if not dir or L.Variables.LoadingWorld or L.Variables.Teleporting then return false end
        local token=epoch
        if L.WorldCmds.Get()~=dir.world then
            if not L.WorldCmds.Load(dir.world)then
                report("Movement","Could not load world for coordinate travel to "..area)
                return false
            end
        end
        if not active or epoch~=token or not L.WorldCmds.HasLoaded()then return false end
        local map=workspace:FindFirstChild("__MAP")
        local points=map and map:FindFirstChild("Teleports")
        local point=points and points:FindFirstChild(area)
        local c,h,r=character()
        if not c or not point or not point:IsA("BasePart")then
            report("Movement","Waiting for the coordinate marker of "..area)
            return false
        end
        local destination=point.CFrame+point.CFrame.UpVector*(h.HipHeight+r.Size.Y/2)
        c:PivotTo(destination)
        r.AssemblyLinearVelocity=Vector3.zero
        r.AssemblyAngularVelocity=Vector3.zero
        travelArea=area
        runtime.travelMethod="coordinates"
        runtime.travelDestination=area
        report("Movement",nil)
        return (r.Position-destination.Position).Magnitude<5
    end
    local function nativeTeleport(area,useMenuOnly)
        local L = api()
        if L.Variables.LoadingWorld or L.Variables.Teleporting or os.clock()<nextNativeTeleport then return false end
        if not L.WorldCmds.HasTeleport(area) then
            if options.PSXFarmTeleport then return coordinateTeleport(area)end
            report("Movement","Unlock the game's teleport for "..area.." before loading that map.")
            return false
        end
        local scripts = game.Players.LocalPlayer.PlayerScripts:FindFirstChild("Scripts")
        local guiScripts = scripts and scripts:FindFirstChild("GUIs")
        local scriptObject = guiScripts and guiScripts:FindFirstChild("Teleport")
        local native = scriptObject and getsenv and getsenv(scriptObject)
        if not native or type(native.Teleport)~="function" then
            report("Movement","Native PSX Teleport function is unavailable.")
            return false
        end
        local world=L.Directory.Areas[area].world
        if L.WorldCmds.Get()~=world and not useMenuOnly then
            if not changeWorld(world,epoch)then return false end
        end
        nextNativeTeleport=os.clock()+2
        local success,message = native.Teleport(area)
        if not success then report("Movement",message or "Native teleport did not confirm success.") end
        if success==true then travelArea=area;report("Movement",nil)
        else nextNativeTeleport=os.clock()+3 end
        return success==true
    end
    local function ensureMap(area)
        local L = api()
        local dir = L.Directory.Areas[area]
        if dir.world=="Fantasy"then
            if L.WorldCmds.Get()~="Fantasy" and not changeWorld("Fantasy",epoch)then return false end
            return routeFantasy(area,epoch)
        end
        if options.PSXFarmTeleport then
            if L.Variables.LoadingWorld or L.Variables.Teleporting then return false end
            if travelArea==area and L.WorldCmds.Get()==dir.world and L.WorldCmds.HasLoaded()then return true end
            if L.WorldCmds.HasTeleport(area)then
                local success=nativeTeleport(area,true)
                if success then runtime.travelMethod="game";runtime.travelDestination=area end
                return success
            end
            return coordinateTeleport(area)
        end
        if L.WorldCmds.Get()~=dir.world then
            if not changeWorld(dir.world,epoch)then return false end
        end
        if L.WorldCmds.Get()~=dir.world or not L.WorldCmds.HasLoaded()
            or (not options.PSXFarmTeleport and travelArea~=area) then
            local landing=area
            if not options.PSXFarmTeleport and flags.PSXFarm then
                landing=chooseTeleportLanding(area)
                if not landing then return false end
            end
            if not L.WorldCmds.HasTeleport(landing) then
                local map=workspace:FindFirstChild("__MAP")
                local points=map and map:FindFirstChild("Teleports")
                local destination=L.WorldCmds.Get()==dir.world and points and points:FindFirstChild(area)
                local nearest
                for name,entry in pairs(L.Directory.Areas)do
                    if entry.world==dir.world and L.WorldCmds.HasTeleport(name)then
                        local part=points and points:FindFirstChild(name)
                        local distance=destination and part and (part.Position-destination.Position).Magnitude or math.huge
                        if not nearest or distance<nearest then landing=name;nearest=distance end
                    end
                end
            end
            local success=nativeTeleport(landing)
            if success then travelArea=area end
            return success
        end
        return true
    end

    -- ==================== PSX MOVEMENT / CLEAR GROUND ====================
    local clearanceProbe
    local function clearanceParts(box,size,params)
        if not clearanceProbe then
            clearanceProbe=Instance.new("Part")
            clearanceProbe.Name="DuyDuyPSXClearance"
            clearanceProbe.Anchored=true
            clearanceProbe.CanCollide=false
            clearanceProbe.CanTouch=false
            clearanceProbe.CanQuery=false
            clearanceProbe.Transparency=1
            clearanceProbe.CastShadow=false
            clearanceProbe.Parent=workspace
        end
        clearanceProbe.Size=size
        clearanceProbe.CFrame=box
        return workspace:GetPartsInPart(clearanceProbe,params)
    end
    local function targetRadius(model)
        local pos=model:FindFirstChild("POS")
        if not pos then return 4 end
        local radius=2
        for _,part in ipairs(model:GetDescendants()) do
            if part:IsA("BasePart") and part.Name~="POS" then
                radius=math.max(radius,(part.Position-pos.Position).Magnitude+part.Size.Magnitude/2)
            end
        end
        return radius
    end
    local function clearGround(model, destination)
        local c,_,root = character()
        if not c then return end
        local radius = targetRadius(model)+5
        local params = RaycastParams.new()
        local ignored = {c,workspace.__THINGS.Coins,workspace.__THINGS.Pets}
        local debris = workspace:FindFirstChild("__DEBRIS")
        if debris then table.insert(ignored,debris) end
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = ignored
        local overlaps = OverlapParams.new()
        overlaps.FilterType = Enum.RaycastFilterType.Exclude
        overlaps.FilterDescendantsInstances = {c,workspace.__THINGS.Pets}
        local best,bestDistance
        for index=0,15 do
            local angle = index*math.pi/8
            local point = destination+Vector3.new(math.cos(angle)*radius,0,math.sin(angle)*radius)
            local ground = workspace:Raycast(point+Vector3.new(0,12,0),Vector3.new(0,-28,0),params)
            if ground and ground.Normal.Y>0.7 and math.abs(ground.Position.Y-destination.Y)<10 then
                local box = CFrame.new(ground.Position+Vector3.new(0,3,0))
                local blocked = false
                for _,part in ipairs(clearanceParts(box,Vector3.new(5,5,5),overlaps)) do
                    if part.CanCollide then blocked=true;break end
                end
                local sight = workspace:Raycast(ground.Position+Vector3.new(0,3,0),(destination+Vector3.new(0,3,0))-(ground.Position+Vector3.new(0,3,0)),params)
                if not blocked and not sight then
                    local distance = (point-root.Position).Magnitude
                    if not best or distance<bestDistance then best,bestDistance=ground.Position,distance end
                end
            end
        end
        return best
    end
    moveTo=function(point, token,forceWalk)
        local c,h,r = character()
        if not c or not active or epoch~=token then return false end
        if (r.Position-point).Magnitude<5 then return true end
        local desired = point+Vector3.new(0,h.HipHeight+r.Size.Y/2,0)
        if options.PSXFarmTeleport and not forceWalk then
            c:PivotTo(CFrame.new(desired))
            r.AssemblyLinearVelocity=Vector3.zero
            return true
        end
        local function valid()
            return active and epoch==token and c.Parent and h.Health>0
                and game.Players.LocalPlayer.Character==c
        end
        local deadline=os.clock()+math.clamp((r.Position-point).Magnitude/math.max(h.WalkSpeed,1)*2+10,30,120)
        local function waypointReached(position)
            local delta=r.Position-position
            return Vector2.new(delta.X,delta.Z).Magnitude<math.clamp(h.WalkSpeed*.12,2,3.5) and math.abs(delta.Y)<7
        end
        for attempt=1,4 do
            if not valid() then break end
            local path=game:GetService("PathfindingService"):CreatePath({AgentRadius=2,AgentHeight=5,AgentCanJump=true,WaypointSpacing=4})
            local ok=pcall(function()path:ComputeAsync(r.Position,point)end)
            if not valid() then path:Destroy();break end
            if not ok or path.Status~=Enum.PathStatus.Success then
                path:Destroy();report("Movement","No walkable path to the destination.");break
            end
            local blocked=false
            local index=1
            local connection=path.Blocked:Connect(function(i)if i>=index then blocked=true end end)
            local waypoints=path:GetWaypoints()
            for i,waypoint in ipairs(waypoints)do
                index=i
                if not valid() or blocked or os.clock()>=deadline then break end
                local positions={waypoint.Position}
                local following=waypoints[i+1]
                local preceding=waypoints[i-1]
                if preceding and following and preceding.Action~=Enum.PathWaypointAction.Jump
                    and waypoint.Action~=Enum.PathWaypointAction.Jump and following.Action~=Enum.PathWaypointAction.Jump then
                    local incoming=waypoint.Position-preceding.Position
                    local outgoing=following.Position-waypoint.Position
                    incoming=Vector3.new(incoming.X,0,incoming.Z)
                    outgoing=Vector3.new(outgoing.X,0,outgoing.Z)
                    if incoming.Magnitude>.1 and outgoing.Magnitude>.1 and incoming.Unit:Dot(outgoing.Unit)>.999
                        and math.abs(following.Position.Y-preceding.Position.Y)<1
                        and (following.Position-r.Position).Magnitude<28 then
                        continue
                    end
                end
                if following and os.clock()>=walkSwayAt and waypoint.Action~=Enum.PathWaypointAction.Jump
                    and following.Action~=Enum.PathWaypointAction.Jump then
                    walkSwayAt=os.clock()+math.random(5,10)
                    local direction=following.Position-r.Position
                    direction=Vector3.new(direction.X,0,direction.Z)
                    if direction.Magnitude>5 then
                        local sideways=Vector3.new(-direction.Z,0,direction.X).Unit
                        local side=math.random(0,1)==0 and -1 or 1
                        local proposed=waypoint.Position+sideways*side*(.75+math.random()*.75)
                        local ray=RaycastParams.new()
                        ray.FilterType=Enum.RaycastFilterType.Exclude
                        ray.FilterDescendantsInstances={c,workspace.__THINGS.Pets}
                        ray.RespectCanCollide=true
                        local ground=workspace:Raycast(proposed+Vector3.new(0,6,0),Vector3.new(0,-12,0),ray)
                        if ground and ground.Normal.Y>0.85 and math.abs(ground.Position.Y-waypoint.Position.Y)<2 then
                            local candidate=ground.Position
                            local safe=true
                            local overlap=OverlapParams.new()
                            overlap.FilterType=Enum.RaycastFilterType.Exclude
                            overlap.FilterDescendantsInstances=ray.FilterDescendantsInstances
                            for _,part in ipairs(clearanceParts(CFrame.new(candidate+Vector3.new(0,3,0)),Vector3.new(5,5,5),overlap))do
                                if part.CanCollide then safe=false;break end
                            end
                            for _,segment in ipairs({{r.Position-Vector3.new(0,h.HipHeight+r.Size.Y/2,0),candidate},{candidate,following.Position}})do
                                for offset=-2,2,2 do
                                    local start=segment[1]+Vector3.new(0,3,0)+sideways*offset
                                    if workspace:Raycast(start,segment[2]-segment[1],ray)then safe=false end
                                end
                                for sample=1,3 do
                                    local p=segment[1]:Lerp(segment[2],sample/4)
                                    local floor=workspace:Raycast(p+Vector3.new(0,3,0),Vector3.new(0,-6,0),ray)
                                    if not floor or floor.Normal.Y<0.85 then safe=false end
                                end
                            end
                            if safe then
                                positions[1]=candidate
                                runtime.walkDetours=(runtime.walkDetours or 0)+1
                            end
                        end
                    end
                end
                for _,position in ipairs(positions)do
                if not valid() or blocked or os.clock()>=deadline then break end
                if not waypointReached(position) then
                    if waypoint.Action==Enum.PathWaypointAction.Jump then h.Jump=true end
                    h:MoveTo(position)
                    local last=r.Position
                    local progressAt=os.clock()
                    local waypointDeadline=os.clock()+math.max(3,(r.Position-position).Magnitude/math.max(h.WalkSpeed,1)*2+2)
                    repeat
                        game:GetService("RunService").Heartbeat:Wait()
                        if valid() and os.clock()>=walkJumpAt then
                            if h.FloorMaterial~=Enum.Material.Air and h.MoveDirection.Magnitude>0 then
                                h.Jump=true
                                walkJumpAt=os.clock()+math.random(20,40)
                            end
                        end
                        if (r.Position-last).Magnitude>0.6 then last=r.Position;progressAt=os.clock()end
                        if os.clock()-progressAt>1.5 or os.clock()>waypointDeadline then blocked=true end
                    until not valid() or blocked or os.clock()>=deadline or waypointReached(position)
                end
                end
            end
            connection:Disconnect();path:Destroy()
            if valid() and (r.Position-desired).Magnitude<5 then report("Movement",nil);return true end
            if os.clock()>=deadline then break end
        end
        if c.Parent then h:MoveTo(r.Position)end
        return false
    end

    local function approachObject(object,token)
        local part=object:IsA("BasePart")and object or object.PrimaryPart
        if not part then return false end
        local _,_,root=character()
        if not root then return false end
        local interactionRange=object:IsA("BasePart")and 25 or 18
        if (root.Position-part.Position).Magnitude<=interactionRange then return true end
        local c=game.Players.LocalPlayer.Character
        local ray=RaycastParams.new()
        ray.FilterType=Enum.RaycastFilterType.Exclude
        ray.FilterDescendantsInstances={c,object,workspace.__THINGS.Pets}
        ray.RespectCanCollide=true
        local overlap=OverlapParams.new()
        overlap.FilterType=Enum.RaycastFilterType.Exclude
        overlap.FilterDescendantsInstances={c,workspace.__THINGS.Pets}
        local choices={}
        local approachRadius=9
        for i=0,15 do
            local angle=i*math.pi/8
            local p=part.Position+Vector3.new(math.cos(angle)*approachRadius,0,math.sin(angle)*approachRadius)
            local floor=workspace:Raycast(p+Vector3.new(0,18,0),Vector3.new(0,-50,0),ray)
            if floor and floor.Normal.Y>.85 then
                local safe=true
                for _,v in ipairs(clearanceParts(CFrame.new(floor.Position+Vector3.new(0,3,0)),Vector3.new(5,5,5),overlap))do
                    if v.CanCollide then safe=false;break end
                end
                if safe then choices[#choices+1]=floor.Position end
            end
        end
        table.sort(choices,function(a,b)return (a-root.Position).Magnitude<(b-root.Position).Magnitude end)
        for i=1,math.min(2,#choices)do
            if moveTo(choices[i],token) and active and epoch==token
                and (root.Position-part.Position).Magnitude<=interactionRange then return true end
        end
        return false
    end
    changeWorld=function(world,token)
        local L=api()
        local origin=L.WorldCmds.Get()
        if origin~=lastTravelWorld then deniedWorldTrips={};lastTravelWorld=origin end
        if deniedWorldTrips[world]==origin then return false end
        if L.WorldCmds.Get()==world and L.WorldCmds.HasLoaded()then return true end
        if L.Variables.LoadingWorld or not L.WorldCmds.HasAccess(world)then return false end
        local map=workspace:FindFirstChild("__MAP")
        local cannons=map and map:FindFirstChild("Cannons")
        local _,_,root=character()
        local best,distance
        for _,cannon in ipairs(cannons and cannons:GetChildren()or{})do
            if cannon.Name==world and cannon:IsA("BasePart")and root then
                local d=(root.Position-cannon.Position).Magnitude
                if not distance or d<distance then best=cannon;distance=d end
            end
        end
        if not best then report("Movement","No native cannon to "..world.." in this map.");return false end
        if L.WorldCmds.Get()=="Fantasy" and not routeFantasy("Fantasy Shop",token)then return false end
        if not approachObject(best,token)then report("Movement","Cannot reach cannon to "..world);return false end
        local scriptObject=game.Players.LocalPlayer.PlayerScripts.Scripts.Game:FindFirstChild("Cannons")
        local native=scriptObject and getsenv(scriptObject)
        if not native or type(native.Fire)~="function"then return false end
        if not L.FFlags.Get(L.FFlags.Keys.Cannons) and not L.FFlags.CanBypass(game.Players.LocalPlayer)then
            deniedWorldTrips[world]=origin
            report("Movement","Native cannons are disabled by the game.")
            return false
        end
        local accepted,message=invoke("Request Cannon Launch",world)
        if accepted~=true then
            deniedWorldTrips[world]=accepted==false and origin or nil
            report("Movement",tostring(message or "Server denied cannon access to "..world))
            return false
        end
        if not active or epoch~=token then return false end
        native.Fire(best,game.Players.LocalPlayer)
        local reached=active and epoch==token and L.WorldCmds.Get()==world and L.WorldCmds.HasLoaded()
        if not reached then
            deniedWorldTrips[world]=origin
            report("Movement","Native cannon did not load "..world.."; upgrade trip deferred.")
        end
        return reached
    end
    routeFantasy=function(area,token)
        local L=api()
        if L.WorldCmds.Get()~="Fantasy" or not L.WorldCmds.HasLoaded()then return false end
        local map=workspace.__MAP
        local portals=map.Interactive:FindFirstChild("Portals")
        local points=map:FindFirstChild("Teleports")
        local _,_,root=character()
        if not portals or not points or not root then return false end
        local islands={}
        for _,portal in ipairs(portals:GetChildren())do
            local name=portal:GetAttribute("Area")
            if name and name~="Fantasy Portals"then islands[name]=true end
        end
        local desired=area=="Heavens Gate"and "Heaven Island"or area
        local region,nearest
        for _,point in ipairs(points:GetChildren())do
            if point:IsA("BasePart")and L.Directory.Areas[point.Name]then
                local d=(root.Position-point.Position).Magnitude
                if not nearest or d<nearest then region=point.Name;nearest=d end
            end
        end
        if region=="Heavens Gate"then region="Heaven Island"end
        local trace={area=area,mode=options.PSXFarmTeleport and "teleport"or "walk",stage="plan"}
        runtime.fantasyRoute=trace
        if islands[desired]and region==desired then travelArea=area;trace.stage="arrived";return true end
        if not islands[desired] and travelArea==area and not islands[region]then trace.stage="arrived";return true end
        local function paidTeleport(name)
            if L.WorldCmds.HasTeleport(name)then return true end
            local dir=L.Directory.Areas[name]
            local data=save()
            local price=dir and tonumber(dir.teleportPrice)
            if not dir or not L.WorldCmds.HasArea(name)or not price or (data.Diamonds or 0)<price then return false end
            if os.clock()<(teleportRetry[name]or 0)then return nil end
            teleportRetry[name]=os.clock()+30
            local accepted,message=invoke("Buy Teleport Area",name)
            if accepted==false then report("TeleportPurchase",tostring(message or "Teleport purchase rejected"));return false end
            local deadline=os.clock()+3
            repeat
                if L.WorldCmds.HasTeleport(name)then return true end
                task.wait(.1)
            until not active or epoch~=token or os.clock()>deadline
            return nil
        end
        local function takePortal(destination)
            local selected,best
            for _,portal in ipairs(portals:GetChildren())do
                if portal:GetAttribute("Area")==destination and portal.PrimaryPart then
                    local d=(root.Position-portal.PrimaryPart.Position).Magnitude
                    if not best or d<best then selected=portal;best=d end
                end
            end
            if not selected or not L.WorldCmds.HasArea(destination)then return false end
            trace.stage="approach portal";trace.portal=destination
            if not approachObject(selected,token)then return false end
            local native=getsenv(game.Players.LocalPlayer.PlayerScripts.Scripts.Game["Fantasy Portals"])
            if type(native.Teleport)~="function"then return false end
            native.Teleport(selected)
            local landing=points:FindFirstChild(destination)
            local arrived=active and epoch==token and landing and (root.Position-landing.Position).Magnitude<25
            if arrived then runtime.travelMethod="portal";runtime.travelDestination=destination end
            return arrived
        end
        local owned=paidTeleport(area)
        if owned==nil or not active or epoch~=token then return false end
        if owned then
            trace.stage="native teleport"
            if not nativeTeleport(area,true)then return false end
            runtime.travelMethod="game";runtime.travelDestination=area
            trace.stage="arrived"
            return true
        end
        -- Teleport mode reaches an island through its real portal, not its landing marker.
        if options.PSXFarmTeleport and islands[desired]then
            if not takePortal(desired)then return false end
        else
            local forest=paidTeleport("Enchanted Forest")
            if forest==nil then return false end
            if forest and (islands[region]or travelArea~="Enchanted Forest")then
                trace.stage="forest teleport"
                if not nativeTeleport("Enchanted Forest",true)then return false end
            elseif islands[region]then
                if not takePortal("Fantasy Portals")then return false end
            end
            if islands[desired]then
                if not takePortal(desired)then return false end
            end
        end
        travelArea=area
        trace.stage="arrived"
        return true
    end

    function runtime.Navigate(area,point)
        epoch+=1
        local token=epoch
        if not nativeTeleport(area) or not active or epoch~=token then return false end
        return moveTo(point,token)
    end
    function runtime.TravelTo(area)
        epoch+=1
        return ensureMap(area)
    end
    local function nativePetStates()
        if petStates then return petStates end
        assert(getconnections and debug.getupvalues, "Executor needs getconnections/debug.getupvalues")
        for _,connection in ipairs(getconnections(api().Signal.Fired("Select Coin"))) do
            if type(connection.Function)=="function" then
                for _,value in ipairs(debug.getupvalues(connection.Function)) do
                    if type(value)=="function" and debug.info(value,"n")=="SelectCoin" then
                        local states=debug.getupvalue(value,4)
                        assert(type(states)=="table", "Native pet state table unavailable")
                        petStates=states
                        return states
                    end
                end
            end
        end
        error("Native Select Coin handler unavailable")
    end

    -- ==================== PSX FARM ====================
    local function releaseTarget()
        if not target then return end
        if target.roaming then
            local _,h,r=character()
            if h and r then h:MoveTo(r.Position)end
        end
        local old=target
        target=nil
        local ok,result=pcall(invoke,"Leave Coin",old.id,old.pets)
        if ok and type(result)=="table" then
            for uid,accepted in pairs(result) do
                local state=petStates and petStates[uid]
                if accepted and state and state.target==old.pos then
                    state.farming=false
                    state.target=nil
                    state.onArrive=nil
                end
            end
        end
    end
    -- Stand outside the thin side of the gate, on the player's current side.
    -- Do not use its bounding radius: gates are very wide walls.
    approachGate=function(area,name,token)
        if not ensureMap(area) or epoch~=token then return false end
        local map=workspace:FindFirstChild("__MAP")
        local gates=map and map:FindFirstChild("Gates")
        local model=gates and gates:FindFirstChild(name)
        if not model and api().WorldCmds.Get()=="Fantasy"then
            if not routeFantasy("Fantasy Portals",token)then return false end
            local portals=map.Interactive:FindFirstChild("Portals")
            for _,portal in ipairs(portals and portals:GetChildren()or{})do
                if portal:GetAttribute("Area")==name then return approachObject(portal,token)end
            end
        end
        local part=model and model:FindFirstChildWhichIsA("BasePart")
        local c,_,root=character()
        if not part or not c then report("Zone","Waiting for the "..name.." gate to load.");return false end
        local position=part.CFrame:PointToObjectSpace(root.Position)
        local thinX=part.Size.X<=part.Size.Z
        local side=(thinX and position.X or position.Z)>=0 and 1 or -1
        local half=(thinX and part.Size.X or part.Size.Z)/2
        local offset=thinX and Vector3.new(side*(half+7),0,0) or Vector3.new(0,0,side*(half+7))
        local point=part.CFrame:PointToWorldSpace(offset)
        local floorY=part.Position.Y-part.Size.Y/2
        local ray=RaycastParams.new()
        ray.FilterType=Enum.RaycastFilterType.Exclude
        ray.FilterDescendantsInstances={c,gates,workspace.__THINGS.Pets,workspace.__THINGS.Coins}
        local ground=workspace:Raycast(Vector3.new(point.X,floorY+12,point.Z),Vector3.new(0,-32,0),ray)
        if not ground or ground.Normal.Y<0.7 then report("Zone","No safe ground beside the gate.");return false end
        local overlap=OverlapParams.new()
        overlap.FilterType=Enum.RaycastFilterType.Exclude
        overlap.FilterDescendantsInstances={c,workspace.__THINGS.Pets}
        for _,obstacle in ipairs(clearanceParts(CFrame.new(ground.Position+Vector3.new(0,3,0)),Vector3.new(5,5,5),overlap)) do
            if obstacle.CanCollide then report("Zone","Gate approach is obstructed.");return false end
        end
        releaseTarget()
        if not active or epoch~=token or not flags.PSXAutoOpenZone then return false end
        if not moveTo(ground.Position,token) then return false end
        task.wait(0.2)
        local _,_,arrivedRoot=character()
        local interaction=part.Position-Vector3.new(0,part.Size.Y/3,0)
        return active and epoch==token and flags.PSXAutoOpenZone and part.Parent~=nil
            and arrivedRoot~=nil and (arrivedRoot.Position-interaction).Magnitude<=30
    end
    local potionNames={"Triple Coins","Triple Damage","Triple Diamonds","Super Lucky","Ultra Lucky"}
    local potionSelection={}
    local potionRetry={}
    features.Defaults.PSXAutoUsePotion=false
    features.Defaults.PSXPotionList={}
    features.PSXAutoUsePotion={duy=function(on) flags.PSXAutoUsePotion=on==true end}
    features.PSXPotionList={duy=function(values)
        local selected={}
        for _,name in ipairs(values)do
            assert(table.find(potionNames,name),"Unknown potion: "..tostring(name))
            selected[name]=true
        end
        potionSelection=selected
    end}
    local function usePotions(activity)
        if not flags.PSXAutoUsePotion then return end
        local data=save()
        for name in pairs(potionSelection)do
            local luck=name=="Super Lucky" or name=="Ultra Lucky"
            if (luck and activity=="hatch" or not luck and activity=="farm")
                and (tonumber((data.BoostsInventory or {})[name]) or 0)>0
                and (tonumber((data.Boosts or {})[name]) or 0)<=0
                and os.clock()>=(potionRetry[name] or 0) then
                potionRetry[name]=os.clock()+10
                fire("Activate Boost",name)
            end
        end
    end
    local function roamWhileFarming(model,token)
        if options.PSXFarmTeleport or not flags.PSXFarm or not target or not target.started
            or not active or epoch~=token or pendingHatch or pendingDelete then return end
        local c,h,r=character()
        local pos=model:FindFirstChild("POS")
        if not c or not pos then return end
        local now=os.clock()
        if target.roamRestUntil then
            runtime.farmRoamPhase="rest"
            if now<target.roamRestUntil then return end
            target.roamRestUntil=nil
            target.roamRunUntil=nil
        end
        if not target.roamRunUntil then
            target.roamRunUntil=now+5+math.random()*5
            target.orbitCommandAngle=nil
            if not target.orbitSign or math.random()<0.2 then
                target.orbitSign=math.random(0,1)==0 and -1 or 1
            end
            runtime.farmRoamRuns=(runtime.farmRoamRuns or 0)+1
        end
        if now>=target.roamRunUntil then
            h:MoveTo(r.Position)
            target.roamDestination=nil
            target.roamRestUntil=now+3+math.random()*2
            target.roaming=false
            runtime.farmRoamPhase="rest"
            return
        end
        runtime.farmRoamPhase="run"
        if h.FloorMaterial==Enum.Material.Air then return end
        if target.roamDestination then
            local delta=r.Position-target.roamDestination
            local lookAhead=math.clamp(h.WalkSpeed*.2+1,3,5)
            if Vector2.new(delta.X,delta.Z).Magnitude>lookAhead and now<(target.roamMoveUntil or 0)then return end
            target.roamDestination=nil
        end
        local center=pos.Position
        local relative=r.Position-center
        local currentRadius=Vector2.new(relative.X,relative.Z).Magnitude
        target.orbitMinRadius=target.orbitMinRadius or targetRadius(model)+4
        target.orbitRadius=target.orbitRadius or math.max(target.orbitMinRadius+1,currentRadius)
        local currentAngle=math.atan2(relative.Z,relative.X)
        local ray=RaycastParams.new()
        ray.FilterType=Enum.RaycastFilterType.Exclude
        ray.FilterDescendantsInstances={c,workspace.__THINGS.Pets}
        ray.RespectCanCollide=true
        local overlap=OverlapParams.new()
        overlap.FilterType=Enum.RaycastFilterType.Exclude
        overlap.FilterDescendantsInstances=ray.FilterDescendantsInstances
        for attempt=1,8 do
            local length=5+math.random()*2
            local radius=math.max(target.orbitMinRadius,target.orbitRadius+(math.random()-0.5)*.6)
            if attempt>4 then
                radius=math.min(target.orbitMinRadius+8,radius+(attempt-4)*.75)
            end
            local angle=(target.orbitCommandAngle or currentAngle)+target.orbitSign*math.min(0.35,length/math.max(radius,1))
            local candidate=Vector3.new(center.X+math.cos(angle)*radius,r.Position.Y,center.Z+math.sin(angle)*radius)
            if (candidate-r.Position).Magnitude<=12 then
                local ground=workspace:Raycast(candidate+Vector3.new(0,4,0),Vector3.new(0,-12,0),ray)
                if ground and ground.Normal.Y>0.97 and math.abs(ground.Position.Y+h.HipHeight+r.Size.Y/2-r.Position.Y)<0.75 then
                    local destination=ground.Position+Vector3.new(0,h.HipHeight+r.Size.Y/2,0)
                    local direction=destination-r.Position
                    local side=Vector3.new(-direction.Z,0,direction.X).Unit
                    local safe=true
                    for _,part in ipairs(clearanceParts(CFrame.new(ground.Position+Vector3.new(0,3,0)),Vector3.new(5,5,5),overlap))do
                        if part.CanCollide then safe=false;break end
                    end
                    for offset=-2,2,2 do
                        if workspace:Raycast(r.Position+side*offset,direction,ray)then safe=false end
                    end
                    for sample=1,3 do
                        local p=r.Position:Lerp(destination,sample/4)
                        local floor=workspace:Raycast(p+Vector3.new(0,1,0),Vector3.new(0,-7,0),ray)
                        if not floor or floor.Normal.Y<0.97 or math.abs(floor.Position.Y-ground.Position.Y)>0.75 then safe=false end
                    end
                    if safe and active and epoch==token and flags.PSXFarm then
                        h:MoveTo(destination)
                        target.roamDestination=destination
                        target.orbitCommandAngle=angle
                        target.orbitRadius=radius
                        target.roamMoveUntil=now+2
                        if math.random()<0.09 then
                            h.Jump=true
                            h:ChangeState(Enum.HumanoidStateType.Jumping)
                        end
                        target.roaming=true
                        runtime.farmRoams=(runtime.farmRoams or 0)+1
                        runtime.farmOrbitAngle=angle
                        return
                    end
                end
            end
        end
        -- A blocked arc is retried in the other direction, never through the object.
        target.orbitSign=-target.orbitSign
        h:MoveTo(r.Position)
        target.roamRestUntil=now+3+math.random()*2
        target.roamRunUntil=nil
        target.roaming=false
        runtime.farmRoamPhase="rest"
    end
    local function farmStep(area, token)
        local L=api()
        local c,_,root=character()
        if not c or not ensureMap(area) or epoch~=token then return end
        local coins=workspace.__THINGS.Coins
        if target then
            local model=coins:FindFirstChild(target.id)
            if target.area==area and model and (model:GetAttribute("Health") or 0)>0 and target.started then
                usePotions("farm")
                roamWhileFarming(model,token)
                return
            end
            releaseTarget()
        end
        local best,bestKey
        for _,model in ipairs(coins:GetChildren()) do
            local hp=model:GetAttribute("Health")
            local pos=model:FindFirstChild("POS")
            if model:GetAttribute("Area")==area and type(hp)=="number" and hp>0 and pos
                and not model:GetAttribute("IsFalling") and model:GetAttribute("HasLanded") then
                local key=(pos.Position-root.Position).Magnitude
                if options.PSXFarmTarget=="Highest HP" then key=-hp end
                if options.PSXFarmTarget=="Lowest HP" then key=hp end
                if not best or key<bestKey then best,bestKey=model,key end
            end
        end
        if not best then
            if os.clock()>(runtime.nextMapRetry or 0) then
                runtime.nextMapRetry=os.clock()+15
                if L.Directory.Areas[area].world=="Fantasy"then
                    routeFantasy(area,token)
                else
                    nativeTeleport(area)
                end
            end
            report("Farm","Waiting for visible breakables in "..area)
            return
        end
        local point=clearGround(best,best.POS.Position)
        if not point then report("Movement","No clear ground around the target; waiting.");return end
        if not moveTo(point,token) or epoch~=token then return end
        local ids={}
        for uid,on in pairs(equipped(save())) do if on then table.insert(ids,uid) end end
        if #ids==0 then report("Farm","Equip a pet first.");return end
        local states=nativePetStates()
        local id=best:GetAttribute("ID")
        usePotions("farm")
        local accepted=invoke("Join Coin",id,ids)
        if not active or epoch~=token or not flags.PSXFarm then
            local left={}
            if type(accepted)=="table" then for uid,on in pairs(accepted) do if on==true then table.insert(left,uid) end end end
            if #left>0 then pcall(invoke,"Leave Coin",id,left) end
            return
        end
        if type(accepted)~="table" then report("Farm","Join Coin returned no acceptance table.");return end
        local joined={}
        for uid,ok in pairs(accepted) do if ok==true then table.insert(joined,uid) end end
        if #joined==0 then report("Farm","The game refused this target.");return end
        target={id=id,pets=joined,area=area,pos=best.POS}
        for _,uid in ipairs(joined) do
            local state=states[uid]
            if state then
                if state.selectionFx then state.selectionFx();state.selectionFx=nil end
                state.farming=true
                state.target=best.POS
                state.arrived=false
                state.targetuid+=1
                state.randomRotation=math.random()*360
                state.onArrive=nil
            end
        end
        -- Let the pet travel before starting its attack, as the native caller does.
        local untilTime=os.clock()+12
        local arrived={}
        repeat
            if not best.Parent or not best:FindFirstChild("POS") then break end
            for _,uid in ipairs(joined) do
                local pet=workspace.__THINGS.Pets:FindFirstChild(uid)
                if pet and not arrived[uid] then
                    if states[uid] and states[uid].arrived==true then
                        fire("Farm Coin",id,uid)
                        arrived[uid]=true
                    end
                end
            end
            if #joined>0 then
                local count=0;for _ in pairs(arrived) do count+=1 end
                if count==#joined then break end
            end
            task.wait(0.2)
        until not active or epoch~=token or not best.Parent or os.clock()>=untilTime
        if target then target.started=next(arrived)~=nil end
        if not active or epoch~=token then releaseTarget() end
        report("Farm",nil)
    end

    -- ==================== PSX EGGS / PER-ZONE QUOTA ====================
    local function eggChoice(area)
        local L=api()
        local normal,golden={},{}
        for id,dir in pairs(L.Directory.Eggs) do
            if dir.area==area and dir.hatchable and not dir.disabled and L.RebornLock.EggBuyable(id) then
                if dir.isGolden then golden[id]=dir else table.insert(normal,{id=id,dir=dir}) end
            end
        end
        table.sort(normal,function(a,b)return a.dir.cost<b.dir.cost end)
        local index=options.PSXEggType:find("2",1,true) and 2 or 1
        local picked=normal[index]
        if not picked then return end
        if options.PSXEggType:find("Gold",1,true) then
            local id="Golden "..picked.id
            if not golden[id] then return end
            return id,golden[id]
        end
        return picked.id,picked.dir
    end
    local function verifyHatch()
        if not pendingHatch then return false end
        local count=0
        for _,pet in ipairs(save().Pets) do if not pendingHatch.before[pet.uid] then count+=1 end end
        if count>=(pendingHatch.expected or 1) then
            session.hatches[pendingHatch.key]=(session.hatches[pendingHatch.key] or 0)+count
            pendingHatch=nil
            session.pendingHatch=nil
            if flags.PSXAutoHatch then invoke("Equip Best Pets") end
            report("Hatch",nil)
            return false
        end
        report("Hatch","Waiting for inventory confirmation; no additional egg request will be sent.")
        return true
    end
    local function hatchBatch(remaining,free)
        local L=api()
        local pass=L.Directory.Gamepasses["Triple Egg Open"]
        local batch=pass and L.Gamepasses.Owns(pass.ID) and 3 or 1
        if remaining<batch or free<batch then return 1 end
        return batch
    end
    local function hatchStep(area,token)
        local L=api()
        if verifyHatch() then return true end
        local data=save()
        local key=area
        local completed=session.hatches[key] or 0
        if completed>=options.PSXEggQuota then
            session.hatchCycle=nil
            report("Hatch",nil)
            return false
        end
        local id,dir=eggChoice(area)
        if not id then report("Hatch","Selected egg group is unavailable in "..area);return false end
        local free=(data.MaxSlots or 0)-#data.Pets
        local batch=hatchBatch(options.PSXEggQuota-completed,free)
        if free<1 then report("Hatch","Pet inventory is full.");return false end
        local remaining=options.PSXEggQuota-completed
        -- Recheck the WHOLE outstanding quota every time. An old cycle must not
        -- bypass this when quota changes or coins were spent elsewhere.
        session.hatchCycle=nil
        local required=dir.cost*remaining
        if (data[dir.currency] or 0)<required then
            report("Hatch",("%d/%d pets in %s. Farming until %s %s is available."):format(completed,options.PSXEggQuota,area,tostring(required),dir.currency))
            return false
        end
        local hatchArea=L.Directory.Areas[area].world=="Fantasy"and "Fantasy Shop"or area
        if not ensureMap(hatchArea) or epoch~=token then return true end
        local model
        for _,egg in ipairs(L.WorldCmds.GetAllEggs()) do if egg:GetAttribute("ID")==id then model=egg;break end end
        local center=model and model:FindFirstChild("Center")
        if not center then report("Hatch","Waiting for the egg model to load.");return false end
        releaseTarget()
        local point=center.Position+Vector3.new(7,0,0)
        local ray=RaycastParams.new()
        ray.FilterType=Enum.RaycastFilterType.Exclude
        ray.FilterDescendantsInstances={game.Players.LocalPlayer.Character,model,workspace.__THINGS.Pets}
        local ground=workspace:Raycast(point+Vector3.new(0,8,0),Vector3.new(0,-25,0),ray)
        local walkToEgg=hatchArea=="Fantasy Shop" and not L.WorldCmds.HasTeleport("Fantasy Shop")
        if not ground or not moveTo(ground.Position,token,walkToEgg) or epoch~=token then return true end
        -- Travel can yield: do not purchase if the full remaining budget was
        -- spent during the trip or a newer area was unlocked in the meantime.
        data=save()
        if highestArea()~=area or (data[dir.currency] or 0)<required then return false end
        free=(data.MaxSlots or 0)-#data.Pets
        if free<1 then return false end
        batch=hatchBatch(remaining,free)
        local before={};for _,pet in ipairs(data.Pets) do before[pet.uid]=true end
        pendingHatch={before=before,key=key,egg=id,expected=batch,at=os.clock()}
        session.pendingHatch=pendingHatch
        usePotions("hatch")
        local ok,message=invoke("Buy Egg",id,batch==3,false)
        if ok~=true then pendingHatch=nil;session.pendingHatch=nil;report("Hatch",message or "Egg purchase was not accepted.") end
        return true
    end

    -- ==================== PSX DELETE / NATIVE INVENTORY ORDER ====================
    local nextDeleteAttempt=0
    local function deletionTransactionBusy()
        if context.inTransaction then return context.inTransaction() end
        local getter=getcallbackvalue or getcallbackmember
        assert(getter,"Transaction callback inspection is unavailable")
        for _,name in ipairs({"Is In Booth Transaction","Is In Trade","Is In Generic Transaction"})do
            local signal=api().Signal.Invoked(name)
            local callback=getter(signal,"OnInvoke")
            if callback and callback(game.Players.LocalPlayer.UserId)==true then return true end
        end
        return false
    end
    local function deleteStep()
        local L=api()
        local data=save()
        if not data or type(data.Pets)~="table" then return false end
        if pendingDelete then
            local remaining=false
            for _,pet in ipairs(data.Pets) do if pendingDelete.ids[pet.uid] then remaining=true;break end end
            if remaining then return true end
            pendingDelete=nil
            session.pendingDelete=nil
        end
        local capacity=tonumber(data.MaxSlots)
        if not flags.PSXAutoDelete or not capacity or capacity<1 or #data.Pets<capacity then return false end
        if os.clock()<nextDeleteAttempt or deletionTransactionBusy()then return false end
        if #data.Pets<=1 then return false end
        local rows=L.Shared.SortPets(data,table.clone(data.Pets))
        local ids={}
        for index=#rows,1,-1 do
            local pet=rows[index]
            local dir=L.Directory.Pets[pet.id]
            if not pet.l and not equipped(data)[pet.uid] and not (data.HardcorePetsEquipped or {})[pet.uid]
                and (not pendingHatch or pendingHatch.before[pet.uid])
                and dir and not dir.isGift then
                table.insert(ids,pet.uid)
                if #ids>=math.min(3,#data.Pets-1) then break end
            end
        end
        if #ids==0 then report("Delete","No removable pets at the end of inventory.");return false end
        pendingDelete={ids={}}
        session.pendingDelete=pendingDelete
        local request=pendingDelete
        for _,uid in ipairs(ids) do pendingDelete.ids[uid]=true end
        nextDeleteAttempt=os.clock()+2
        local accepted,message=invoke("Delete Several Pets",ids)
        if accepted==false and pendingDelete==request then
            pendingDelete=nil;session.pendingDelete=nil;report("Delete",message or "Deletion was not accepted.")
        end
        return true
    end

    -- ==================== PSX WORKER / CLEANUP ====================
    -- [PSX-UPGRADES] Một request/lượt; dùng giá/cấp thật từ Directory và Save.
    local selectedUpgrades=table.clone(upgradeIDs)
    local nextUpgrade=0
    local upgradePending
    local upgradeTrip=false
    local upgradeTripUntil=0
    local function approachUpgradeMachine(token)
        local L=api()
        if not L.WorldCmds.HasArea("Forest")then
            report("Upgrades","Unlock Forest before using the upgrade machine.");return false
        end
        if not upgradeTrip then
            releaseTarget()
            -- Buy the closest affordable teleport, then use the native travel path.
            local area=options.PSXFarmTeleport and "Beach"or chooseTeleportLanding("Beach")
            if not area or not active or epoch~=token or not flags.PSXAutoUpgrades then return false end
            if not nativeTeleport(area,true)then
                nextUpgrade=os.clock()+30
                report("Upgrades","Upgrade trip deferred; native teleport could not reach "..area)
                return false
            end
            if not active or epoch~=token or not flags.PSXAutoUpgrades then return false end
            upgradeTrip=true
            upgradeTripUntil=os.clock()+150
        end
        if not L.WorldCmds.HasLoaded()or L.WorldCmds.Get()~="Spawn"then return false end
        local map=workspace:FindFirstChild("__MAP")
        local interactive=map and map:FindFirstChild("Interactive")
        local station=interactive and interactive:FindFirstChild("Upgrade Station")
        local pad=station and station:FindFirstChild("Pad")
        if not pad or not pad:IsA("BasePart")then report("Upgrades","Waiting for upgrade machine to load.");return false end
        local c,_,root=character()
        if not c then return false end
        if (root.Position-pad.Position).Magnitude<=12 then upgradeTripUntil=os.clock()+150;return true end
        local point=pad.CFrame:PointToWorldSpace(Vector3.new(0,0,9))
        local ray=RaycastParams.new();ray.FilterType=Enum.RaycastFilterType.Exclude
        ray.FilterDescendantsInstances={c,station}
        local ground=workspace:Raycast(point+Vector3.new(0,15,0),Vector3.new(0,-45,0),ray)
        if not ground or ground.Normal.Y<0.7 then report("Upgrades","No safe ground beside the upgrade machine.");return false end
        if not moveTo(ground.Position,token)then return false end
        return active and epoch==token and flags.PSXAutoUpgrades and (root.Position-pad.Position).Magnitude<=12
    end
    local function upgradeStep(token)
        if not flags.PSXAutoUpgrades then upgradeTrip=false;return false end
        if upgradeTrip and os.clock()>=upgradeTripUntil then
            upgradeTrip=false;nextUpgrade=os.clock()+10
            report("Upgrades","Machine approach timed out; returning to farm.")
            return false
        end
        if os.clock()<nextUpgrade then return upgradeTrip end
        nextUpgrade=os.clock()+3
        local L=api()
        local data=save()
        if upgradePending then
            if (data.Upgrades[upgradePending.id]or 0)>upgradePending.level then upgradePending=nil
            elseif os.clock()<upgradePending.untilAt then return upgradeTrip else upgradePending=nil end
        end
        for _,id in ipairs(selectedUpgrades)do
            local dir=L.Directory.Upgrades[id]
            local level=data.Upgrades[id]or 0
            local price=dir and dir.prices[level+1]
            if price and (data[dir.currency]or 0)>=price then
                if not approachUpgradeMachine(token)then return upgradeTrip end
                -- Teleport/đi bộ có yield: kiểm lại cấp/giá/tiền trước khi gửi.
                if not active or epoch~=token or not flags.PSXAutoUpgrades then return false end
                data=save();level=data.Upgrades[id]or 0;price=dir.prices[level+1]
                if not price or (data[dir.currency]or 0)<price then return true end
                upgradePending={id=id,level=level,untilAt=os.clock()+10}
                local accepted,message=invoke("Buy Upgrade",id)
                if accepted~=true then
                    upgradePending=nil;nextUpgrade=os.clock()+10
                    upgradeTrip=false
                    report("Upgrades",tostring(message or "Upgrade purchase was not accepted."))
                else report("Upgrades",nil)end
                return upgradeTrip
            end
        end
        upgradeTrip=false
        report("Upgrades",nil)
        return false
    end
    features.PSXUpgradeList={duy=function(values)
        assert(type(values)=="table","PSXUpgradeList must be a list")
        local chosen={}
        for _,id in ipairs(values)do
            assert(table.find(upgradeIDs,id),"Unknown upgrade ID: "..tostring(id))
            if not table.find(chosen,id)then chosen[#chosen+1]=id end
        end
        selectedUpgrades=chosen;nextUpgrade=0;upgradeTrip=false;epoch+=1
    end}
    local function step()
        local L=api()
        if not save() or not L.WorldCmds.CanDoAction() then return end
        if pendingHatch and verifyHatch() then return end
        if upgradeStep(epoch)then return end
        if pendingDelete then return end
        local area=highestArea()
        runtime.area=area
        if not area then return end
        local token=epoch
        if pendingArea then
            openZoneStep(area,token)
            if flags.PSXFarm then farmStep(highestArea() or area,token) end
            return
        end
        if flags.PSXAutoHatch and hatchStep(area,token) then return end
        if flags.PSXAutoOpenZone and openZoneStep(area,token) then
            if flags.PSXFarm then farmStep(area,token) end
            return
        end
        if flags.PSXFarm then farmStep(area,token) end
    end
    local function start()
        if not deleteWorker then
            -- Watch capacity independently from movement and hatch scheduling.
            deleteWorker=task.spawn(function()
                while active do
                    if flags.PSXAutoDelete or pendingDelete then
                        local ok,problem=pcall(function()
                            if api().Loaded then
                                if pendingHatch then verifyHatch() end
                                deleteStep()
                            end
                        end)
                        report("DeleteWorker",not ok and tostring(problem) or nil)
                    end
                    task.wait(0.15)
                end
            end)
        end
        if worker then return end
        worker=task.spawn(function()
            while active do
                if flags.PSXFarm or flags.PSXAutoOpenZone or flags.PSXAutoHatch or flags.PSXAutoDelete or flags.PSXAutoUpgrades or pendingHatch or pendingDelete or pendingArea then
                    local ok,problem=pcall(step)
                    report("Worker",not ok and tostring(problem) or nil)
                end
                task.wait(target and target.roaming and 0.15 or 0.5)
            end
        end)
    end
    function features.Stop()
        active=false
        epoch+=1
        if clearanceProbe then clearanceProbe:Destroy();clearanceProbe=nil end
        local _,h,r=character()
        if h and r then h:MoveTo(r.Position)end
        for id in pairs(flags) do flags[id]=false end
        task.spawn(releaseTarget)
    end
    runtime.Stop=features.Stop
    function runtime.Status()
        return {target=target and target.id,targetStarted=target and target.started==true,area=runtime.area,errors=runtime.errors,flags=flags,options=options,hatches=session.hatches,quota=options.PSXEggQuota,completed=runtime.area and (session.hatches[runtime.area] or 0) or 0,pendingHatch=pendingHatch~=nil,pendingDelete=pendingDelete~=nil,pendingArea=pendingArea and pendingArea.name}
    end
    -- ==================== PSX READ-ONLY UI DATA ====================
    function features.StatsSnapshot()
        local L=api()
        local data=save()
        if not data then return end
        local world=L.WorldCmds.Get()
        local worldDir=L.Directory.Worlds[world]
        local currency=worldDir and worldDir.mainCurrency or "Coins"
        local pets={}
        local equippedIds=equipped(data)
        for _,pet in ipairs(data.Pets or {}) do
            if equippedIds[pet.uid] then
                local dir=L.Directory.Pets[pet.id]
                if dir then
                    local prefix=pet.dm and "Dark Matter " or pet.r and "Rainbow " or pet.g and "Golden " or ""
                    pets[#pets+1]={uid=pet.uid,name=prefix..(dir.name or tostring(pet.id)),
                        icon=pet.dm and dir.darkMatterThumbnail or pet.g and dir.goldenThumbnail or dir.thumbnail,
                        strength=pet.s or 0,rainbow=pet.r==true}
                end
            end
        end
        table.sort(pets,function(a,b)
            if a.strength~=b.strength then return a.strength>b.strength end
            return a.uid<b.uid
        end)
        return {diamonds=data.Diamonds,coinName=currency,coins=data[currency],pets=pets,world=world}
    end
    -- ==================== PSX CONTROL LOGIC ====================
    for _,id in ipairs({"PSXFarm","PSXAutoOpenZone","PSXAutoHatch","PSXAutoDelete","PSXAutoUpgrades"}) do
        features[id]={duy=function(on)
            flags[id]=on==true
            epoch+=1
            if id=="PSXFarm" and not on then task.spawn(releaseTarget) end
            start()
        end}
    end
    for id in pairs(options) do
        features[id]={duy=function(value)
            options[id]=id=="PSXDeleteCount" and 3 or value
            if id=="PSXFarmTeleport"then travelArea=nil end
            epoch+=1
        end}
    end
    return features
end
