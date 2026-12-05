-- duyvip453/psx. Normal workers; UI/launcher controls are registered in UI3.lua.
return function(context)
    context = context or {}
    local features = {}
    local active = true
    local flags = {PSXFarm=false, PSXAutoOpenZone=false, PSXAutoHatch=false, PSXAutoDelete=false,PSXAutoUpgrades=false}
    local upgradeIDs={"Pet Strength","Pet Walkspeed","Player Walkspeed","More Diamonds","Pet Storage","Orb Pickup Distance"}
    local options = {PSXFarmTeleport=true, PSXFarmTarget="Nearest", PSXEggType="Egg 2", PSXEggQuota=15, PSXDeleteCount=1}
    features.Defaults = {
        PSXAutoUpgrades=false,PSXUpgradeList=table.clone(upgradeIDs),
        PSXFarm=false, PSXAutoOpenZone=false, PSXAutoHatch=false, PSXAutoDelete=false,
        PSXFarmTeleport=true, PSXFarmTarget="Nearest", PSXEggType="Egg 2",
        PSXEggQuota=15, PSXDeleteCount=1,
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
    -- Stand outside the thin side of the gate, on the player's current side.
    -- Do not use its bounding radius: gates are very wide walls.
    approachGate=function(area,name,token)
        if not ensureMap(area) or epoch~=token then return false end
        local map=workspace:FindFirstChild("__MAP")
        local gates=map and map:FindFirstChild("Gates")
        local model=gates and gates:FindFirstChild(name)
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
        for _,obstacle in ipairs(workspace:GetPartBoundsInBox(CFrame.new(ground.Position+Vector3.new(0,3,0)),Vector3.new(5,5,5),overlap)) do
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
        -- Recheck the WHOLE outstanding quota every time. An old cycle must not
        -- bypass this when quota changes or coins were spent elsewhere.
        session.hatchCycle=nil
        local required=dir.cost*remaining
        if (data[dir.currency] or 0)<required then
            report("Hatch",("%d/%d pets in %s. Farming until %s %s is available."):format(completed,options.PSXEggQuota,area,tostring(required),dir.currency))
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
        local capacity=tonumber(data.MaxSlots)
        if not flags.PSXAutoDelete or not capacity or capacity<1 or #data.Pets<capacity then return false end
        if #data.Pets<=1 then return false end
        local rows=L.Shared.SortPets(data,table.clone(data.Pets))
        local ids={}
        for index=#rows,1,-1 do
            local pet=rows[index]
            local dir=L.Directory.Pets[pet.id]
            if not pet.l and not equipped(data)[pet.uid] and not (data.HardcorePetsEquipped or {})[pet.uid]
                and not dir.isGift and not L.Shared.IsInTransaction(game.Players.LocalPlayer) then
                table.insert(ids,pet.uid)
                break -- Exactly one eligible pet, regardless of legacy config.
            end
        end
        if #ids==0 then report("Delete","No removable pets at the end of inventory.");return false end
        pendingDelete={ids={}}
        session.pendingDelete=pendingDelete
        local request=pendingDelete
        for _,uid in ipairs(ids) do pendingDelete.ids[uid]=true end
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
    local function upgradeStep()
        if not flags.PSXAutoUpgrades or os.clock()<nextUpgrade then return end
        nextUpgrade=os.clock()+3
        local L=api()
        local data=save()
        if upgradePending then
            if (data.Upgrades[upgradePending.id]or 0)>upgradePending.level then upgradePending=nil
            elseif os.clock()<upgradePending.untilAt then return else upgradePending=nil end
        end
        for _,id in ipairs(selectedUpgrades)do
            local dir=L.Directory.Upgrades[id]
            local level=data.Upgrades[id]or 0
            local price=dir and dir.prices[level+1]
            if price and (data[dir.currency]or 0)>=price then
                upgradePending={id=id,level=level,untilAt=os.clock()+10}
                local accepted,message=invoke("Buy Upgrade",id)
                if accepted~=true then
                    upgradePending=nil;nextUpgrade=os.clock()+10
                    report("Upgrades",tostring(message or "Upgrade purchase was not accepted."))
                else report("Upgrades",nil)end
                return
            end
        end
    end
    features.PSXUpgradeList={duy=function(values)
        assert(type(values)=="table","PSXUpgradeList must be a list")
        local chosen={}
        for _,id in ipairs(values)do
            assert(table.find(upgradeIDs,id),"Unknown upgrade ID: "..tostring(id))
            if not table.find(chosen,id)then chosen[#chosen+1]=id end
        end
        selectedUpgrades=chosen;nextUpgrade=0
    end}
    local function step()
        local L=api()
        if not save() or not L.WorldCmds.CanDoAction() then return end
        if pendingHatch and verifyHatch() then return end
        upgradeStep()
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
            -- Independent of walking/farm requests: watch the live account
            -- capacity, while retaining native action and hatch safeguards.
            deleteWorker=task.spawn(function()
                while active do
                    if flags.PSXAutoDelete or pendingDelete then
                        local ok,problem=pcall(function()
                            if api().WorldCmds.CanDoAction() and not pendingHatch then deleteStep() end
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
        return {target=target and target.id,area=runtime.area,errors=runtime.errors,flags=flags,options=options,hatches=session.hatches,quota=options.PSXEggQuota,completed=runtime.area and (session.hatches[runtime.area] or 0) or 0,pendingHatch=pendingHatch~=nil,pendingDelete=pendingDelete~=nil,pendingArea=pendingArea and pendingArea.name}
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
        features[id]={duy=function(value)options[id]=id=="PSXDeleteCount" and 1 or value;epoch+=1 end}
    end
    return features
end
