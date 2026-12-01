-- duyvip453/psx. Normal workers; UI/launcher controls are registered in UI3.lua.
return function(context)
    context = context or {}
    local features = {}
    local active = true
    local flags = {PSXFarm=false, PSXAutoHatch=false, PSXAutoDelete=false}
    local options = {PSXFarmTeleport=true, PSXFarmTarget="Nearest", PSXEggType="Egg 2", PSXEggQuota=15, PSXDeleteCount=5}
    features.Defaults = {
        PSXFarm=false, PSXAutoHatch=false, PSXAutoDelete=false,
        PSXFarmTeleport=true, PSXFarmTarget="Nearest", PSXEggType="Egg 2",
        PSXEggQuota=15, PSXDeleteCount=5,
    }
    local library
    local transport = {}
    local target
    local petStates
    local pendingHatch
    local pendingDelete
    local worker
    local epoch = 0
    local environment = getgenv()
    local previous = environment.DuyDuyPSXRuntime
    if previous and previous.Stop then previous.Stop() end
    local session = previous and previous.jobId == game.JobId and previous.session or {hatches={}}
    pendingHatch=session.pendingHatch
    pendingDelete=session.pendingDelete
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
            if not dir.isShop and not dir.hidden and dir.gate and L.RebornLock.AreaOpen(name)
                and L.WorldCmds.HasArea(name) and L.WorldCmds.HasAccess(dir.world) then
                local order = L.Directory.Worlds[dir.world].worldOrder or 0
                local position = dir.gate.cost or 0
                if not best or order>worldOrder or order==worldOrder and position>areaOrder then
                    best,worldOrder,areaOrder = name,order,position
                end
            end
        end
        return best
    end
    local function nativeTeleport(area)
        local L = api()
        if not L.WorldCmds.HasTeleport(area) then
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
        local success,message = native.Teleport(area)
        if not success then report("Movement",message or "Native teleport did not confirm success.") end
        return success==true
    end
    local function ensureMap(area)
        local L = api()
        local dir = L.Directory.Areas[area]
        if L.WorldCmds.Get()~=dir.world or not L.WorldCmds.HasLoaded() then return nativeTeleport(area) end
        return true
    end

    -- ==================== PSX MOVEMENT / CLEAR GROUND ====================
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
                for _,part in ipairs(workspace:GetPartBoundsInBox(box,Vector3.new(5,5,5),overlaps)) do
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
    local function moveTo(point, token)
        local c,h,r = character()
        if not c or not active or epoch~=token then return false end
        if (r.Position-point).Magnitude<5 then return true end
        local desired = point+Vector3.new(0,h.HipHeight+r.Size.Y/2,0)
        if options.PSXFarmTeleport then
            c:PivotTo(CFrame.new(desired))
            r.AssemblyLinearVelocity=Vector3.zero
            return true
        end
        h:MoveTo(desired)
        local untilTime = os.clock()+10
        repeat
            task.wait(0.15)
            if not active or epoch~=token or not c.Parent then h:MoveTo(r.Position);return false end
        until (r.Position-desired).Magnitude<5 or os.clock()>=untilTime
        return (r.Position-desired).Magnitude<5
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
    local function farmStep(area, token)
        local L=api()
        local c,_,root=character()
        if not c or not ensureMap(area) or epoch~=token then return end
        local coins=workspace.__THINGS.Coins
        if target then
            local model=coins:FindFirstChild(target.id)
            if target.area==area and model and (model:GetAttribute("Health") or 0)>0 and target.started then return end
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
                nativeTeleport(area)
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
        local cycle=session.hatchCycle
        if not cycle or cycle.area~=area or cycle.egg~=id then
            local required=dir.cost*remaining
            if (data[dir.currency] or 0)<required then
                report("Hatch",("%d/%d pets in %s. Farming until %s %s is available."):format(completed,options.PSXEggQuota,area,tostring(required),dir.currency))
                return false
            end
            session.hatchCycle={area=area,egg=id}
        end
        if (data[dir.currency] or 0)<dir.cost*batch then
            session.hatchCycle=nil
            return false
        end
        if not ensureMap(area) or epoch~=token then return true end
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
        if not ground or not moveTo(ground.Position,token) or epoch~=token then return true end
        local before={};for _,pet in ipairs(save().Pets) do before[pet.uid]=true end
        pendingHatch={before=before,key=key,egg=id,expected=batch,at=os.clock()}
        session.pendingHatch=pendingHatch
        local ok,message=invoke("Buy Egg",id,batch==3,false)
        if ok~=true then pendingHatch=nil;session.pendingHatch=nil;report("Hatch",message or "Egg purchase was not accepted.") end
        return true
    end

    -- ==================== PSX DELETE / NATIVE INVENTORY ORDER ====================
    local function deleteStep()
        local L=api()
        local data=save()
        if pendingDelete then
            local remaining=false
            for _,pet in ipairs(data.Pets) do if pendingDelete.ids[pet.uid] then remaining=true;break end end
            if remaining then return true end
            pendingDelete=nil
            session.pendingDelete=nil
        end
        if not flags.PSXAutoDelete or #data.Pets<(data.MaxSlots or math.huge) then return false end
        if #data.Pets<=1 then return false end
        local rows=L.Shared.SortPets(data,table.clone(data.Pets))
        local ids={}
        for index=#rows,1,-1 do
            local pet=rows[index]
            local dir=L.Directory.Pets[pet.id]
            if not pet.l and not equipped(data)[pet.uid] and not (data.HardcorePetsEquipped or {})[pet.uid]
                and not dir.isGift and not L.Shared.IsInTransaction(game.Players.LocalPlayer) then
                table.insert(ids,pet.uid)
                if #ids>=options.PSXDeleteCount or #ids>=#data.Pets-1 then break end
            end
        end
        if #ids==0 then report("Delete","No removable pets at the end of inventory.");return false end
        pendingDelete={ids={}}
        session.pendingDelete=pendingDelete
        for _,uid in ipairs(ids) do pendingDelete.ids[uid]=true end
        local accepted,message=invoke("Delete Several Pets",ids)
        if accepted~=true then pendingDelete=nil;session.pendingDelete=nil;report("Delete",message or "Deletion was not accepted.") end
        return true
    end

    -- ==================== PSX WORKER / CLEANUP ====================
    local function step()
        local L=api()
        if not save() or not L.WorldCmds.CanDoAction() then return end
        if pendingHatch and verifyHatch() then return end
        if deleteStep() then return end
        local area=highestArea()
        runtime.area=area
        if not area then return end
        local token=epoch
        if flags.PSXAutoHatch and hatchStep(area,token) then return end
        if flags.PSXFarm then farmStep(area,token) end
    end
    local function start()
        if worker then return end
        worker=task.spawn(function()
            while active do
                if flags.PSXFarm or flags.PSXAutoHatch or flags.PSXAutoDelete or pendingHatch or pendingDelete then
                    local ok,problem=pcall(step)
                    report("Worker",not ok and tostring(problem) or nil)
                end
                task.wait(0.5)
            end
        end)
    end
    function features.Stop()
        active=false
        epoch+=1
        for id in pairs(flags) do flags[id]=false end
        task.spawn(releaseTarget)
    end
    runtime.Stop=features.Stop
    function runtime.Status()
        return {target=target and target.id,area=runtime.area,errors=runtime.errors,flags=flags,options=options,hatches=session.hatches,quota=options.PSXEggQuota,completed=runtime.area and (session.hatches[runtime.area] or 0) or 0,pendingHatch=pendingHatch~=nil,pendingDelete=pendingDelete~=nil}
    end
    -- ==================== PSX CONTROL LOGIC ====================
    for _,id in ipairs({"PSXFarm","PSXAutoHatch","PSXAutoDelete"}) do
        features[id]={duy=function(on)
            flags[id]=on==true
            epoch+=1
            if id=="PSXFarm" and not on then task.spawn(releaseTarget) end
            start()
        end}
    end
    for id in pairs(options) do
        features[id]={duy=function(value)options[id]=value;epoch+=1 end}
    end
    return features
end
