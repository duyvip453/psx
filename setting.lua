-- duyvip453/psx: local setting3.lua -> GitHub setting.lua.
-- Background only. UI / configuration / saving remain in UI3.lua.
return function(context)
    context=context or {}
    local env=getgenv()
    -- [SET-00] ENTER PSX — run before any PSX-only Library or farm setup.
    local PSX_PLACE_ID=85920622393590
    if game.PlaceId~=PSX_PLACE_ID then
        local previousEntry=env.DuyDuyPSXEntry
        if previousEntry and previousEntry.Stop then previousEntry.Stop() end
        local service=game:GetService("TeleportService")
        local player=game.Players.LocalPlayer
        local active=true
        local connections={}
        local nextAttempt=0
        local attempts=0
        local redirect={Redirecting=true,Defaults={},errors={}}
        env.DuyDuyPSXEntry=redirect
        function redirect.Stop()
            active=false
            for _,connection in ipairs(connections) do connection:Disconnect() end
            table.clear(connections)
        end
        -- Keep the latest launcher through teleport; queued duplicate loaders
        -- share a destination guard, rather than starting multiple UIs.
        local queue=queue_on_teleport or queue_on_tp or queueonteleport or queueontp
        if type(queue)=="function" then
            local ok,problem=pcall(function()
                local json=game:GetService("HttpService"):JSONEncode(context.launchConfig or {})
                service:SetTeleportSetting("DuyDuyPSXLauncher",json)
                local url=(context.rawBase or "https://raw.githubusercontent.com/duyvip453/psx/main/").."UI.lua"
                queue(([[
if game.PlaceId==%s and not getgenv().__DuyDuyPSXEntryLoaded then
    getgenv().__DuyDuyPSXEntryLoaded=true
    local ok,problem=pcall(function()
        local json=game:GetService("TeleportService"):GetTeleportSetting("DuyDuyPSXLauncher")
        getgenv().DuyDuyPSXConfig=json and game:GetService("HttpService"):JSONDecode(json) or {}
        assert(loadstring(game:HttpGet(%q)))()
    end)
    if not ok then getgenv().__DuyDuyPSXEntryLoaded=nil;warn("[PSX entry] "..tostring(problem)) end
end
]]):format(tostring(PSX_PLACE_ID),url))
            end)
            if not ok then redirect.errors.queue=tostring(problem);warn("[PSX entry] Cannot queue launcher: "..tostring(problem)) end
        else
            warn("[PSX entry] Executor cannot queue scripts; run the launcher again after arriving in PSX.")
        end
        connections[#connections+1]=service.TeleportInitFailed:Connect(function(who,_,message,placeId)
            if active and who==player and placeId==PSX_PLACE_ID then
                redirect.errors.teleport=tostring(message)
                nextAttempt=os.clock()+10
            end
        end)
        connections[#connections+1]=game:GetService("RunService").Heartbeat:Connect(function()
            if not active or game.PlaceId==PSX_PLACE_ID or os.clock()<nextAttempt or attempts>=3 then return end
            attempts+=1
            nextAttempt=os.clock()+30
            local ok,problem=pcall(service.Teleport,service,PSX_PLACE_ID,player)
            if not ok then
                redirect.errors.teleport=tostring(problem)
                nextAttempt=os.clock()+10
                warn("[PSX entry] "..tostring(problem))
            end
        end)
        return redirect
    end
    local previousEntry=env.DuyDuyPSXEntry
    if previousEntry and previousEntry.Stop then previousEntry.Stop() end
    local previous=env.DuyDuyPSXSettings
    if previous and previous.Stop then previous.Stop() end
    local player=game.Players.LocalPlayer
    local runService=game:GetService("RunService")
    local active=true
    local flags={PSXInfinityPetSpeed=false,PSXAutoCollectOrb=false}
    local features={Defaults={PSXInfinityPetSpeed=true,PSXAutoCollectOrb=true}}
    local runtime={flags=flags,errors={},snaps=0,orbGroups=0,lootbagAttempts=0}
    env.DuyDuyPSXSettings=runtime
    local library,states,orbScript,collect,orbData
    local lootbagScript,collectLootbag
    local nextLootbagDiscovery=0
    local nextDiscovery=0
    local connections={}
    -- [SET-AFK] Cùng cơ chế Event/Rank; namespace riêng, dọn khi Stop/reload.
    -- ANTI-AFK: luôn bật, không có control/launcher flag để tắt.
    local antiAfkStop
    local function startAntiAfk()
     local env=getgenv()
     if type(env.DuyDuyPSXAntiAfk)=="function" then env.DuyDuyPSXAntiAfk() end
     local input=game:GetService("UserInputService")
     local player=game:GetService("Players").LocalPlayer
     local active=true
     local connections={}
     local pulse,release
     local methods={}
     local status={attempts=0,confirmed=0,lastInputAt=os.clock(),lastEngineIdle=0}
     env.DuyDuyPSXAntiAfkStatus=status
     local function add(name,prepare)
      methods[#methods+1]={name=name,prepare=prepare}
     end
     -- Ưu tiên input bên trong client, kể cả mobile/cửa sổ nền.
     local ok,virtual=pcall(function()return input:CreateVirtualInput()end)
     if ok and virtual then
      add("VirtualInput",function()
       if input:GetFocusedTextBox() then return end
       return function(down)virtual:SendKey(down,Enum.KeyCode.Space,false)end
      end)
     end
     local managerOk,manager=pcall(function()return game:GetService("VirtualInputManager")end)
     if managerOk and manager then
      add("VirtualInputManager",function()
       if input:GetFocusedTextBox() then return end
       return function(down)manager:SendKeyEvent(down,Enum.KeyCode.Space,false,game)end
      end)
     end
     local userOk,user=pcall(function()return game:GetService("VirtualUser")end)
     if userOk and user then
      add("VirtualUser",function()
       local camera=workspace.CurrentCamera
       if not camera then return end
       user:CaptureController()
       return function(down)
        if down then user:Button2Down(Vector2.new(0,0),camera.CFrame)
        else user:Button2Up(Vector2.new(0,0),camera.CFrame) end
       end
      end)
     end
     if type(keypress)=="function" and type(keyrelease)=="function" then
      add("Native",function()
       if input:GetFocusedTextBox() or (type(isrbxactive)=="function" and not isrbxactive()) then return end
       return function(down)if down then keypress(0x20) else keyrelease(0x20) end end
      end)
     end
     local function observed(event)
      -- Idle Tracking của PSX bỏ MouseMovement; chỉ xác nhận input nút/phím thật.
      local kind=event.UserInputType
      if kind==Enum.UserInputType.Keyboard or kind==Enum.UserInputType.Touch
       or kind==Enum.UserInputType.MouseButton1 or kind==Enum.UserInputType.MouseButton2
       or kind==Enum.UserInputType.MouseButton3 then
       status.lastInputAt=os.clock()
       status.confirmed+=1
      end
     end
     connections[#connections+1]=input.InputBegan:Connect(observed)
     local nextInput=os.clock()+30
     local function cleanup()
      active=false
      for _,connection in ipairs(connections)do connection:Disconnect()end
      table.clear(connections)
      if pulse then pcall(task.cancel,pulse);pulse=nil end
      if release then pcall(release,false);release=nil end
      status.stopped=true
      if env.DuyDuyPSXAntiAfk==cleanup then env.DuyDuyPSXAntiAfk=nil end
     end
     antiAfkStop=cleanup;env.DuyDuyPSXAntiAfk=cleanup
     connections[#connections+1]=player.Idled:Connect(function(seconds)
      status.lastEngineIdle=seconds
      nextInput=0 -- Cần thử lại dù API lần trước không ném lỗi.
     end)
     local preferred=1
     local warned=false
     connections[#connections+1]=game:GetService("RunService").Heartbeat:Connect(function()
      if not active or pulse or os.clock()<nextInput then return end
      nextInput=os.clock()+30
      pulse=task.defer(function()
       if release then
        local released=pcall(release,false)
        if not released then nextInput=os.clock()+10;pulse=nil;return end
        release=nil
       end
       local confirmed=false
       for offset=0,#methods-1 do
        if not active then break end
        local index=(preferred+offset-1)%#methods+1
        local method=methods[index]
        local ready,send=pcall(method.prepare)
        if ready and send then
         local before=status.confirmed
         status.attempts+=1;status.method=method.name
         release=send
         local down=pcall(send,true)
         if down then task.wait(0.08)end
         local up=pcall(send,false)
         if up or not down then release=nil end
         if down and up then
          task.wait(0.25)
          if status.confirmed>before then
           preferred=index;confirmed=true;warned=false;break
          end
         end
         if down and not up then break end -- Không chồng phương thức khi chưa nhả được phím.
        end
       end
       status.inputConfirmed=confirmed
       if not confirmed then
        nextInput=os.clock()+10
        if not warned then
         warned=true
         warn("[Duy Duy / Anti-AFK] Chưa xác nhận input được Roblox ghi nhận; executor có thể không hỗ trợ. Sẽ thử lại.")
        end
       end
       pulse=nil
      end)
     end)
    end

    -- [SET-HATCH] Use native Skip only when the account owns the pass.
    -- Keep native OpeningEgg/Done bookkeeping and rarity-specific skip rules.
    local hatchSignalConnection
    local hatchSkipWorkers={}
    local function nativeSkipHandler(native,source)
        local candidates={}
        for _,connection in ipairs(getconnections(library.UserInputService.InputEnded))do
            if connection.Enabled and type(connection.Function)=="function"then
                candidates[#candidates+1]=connection.Function
            end
        end
        -- Real exposes some native connections as foreign (Function=nil).
        -- The v24 Skip callback has constant 7.5, two arguments and its live
        -- InputEnded connection as an upvalue. Match those, never an offset.
        if type(filtergc)=="function"then
            for _,fn in ipairs(filtergc("function",{Environment=native,Constants={7.5}},false))do
                candidates[#candidates+1]=fn
            end
        end
        for _,fn in ipairs(candidates)do
            local params=debug.info(fn,"a")
            if fn~=native.OpenEgg and params==2 and debug.info(fn,"s")==source then
                for _,value in pairs(debug.getupvalues(fn))do
                    if typeof(value)=="RBXScriptConnection"and value.Connected then return fn end
                end
            end
        end
    end
    local function installFastHatch()
        if hatchSignalConnection or not library then return end
        local scripts=player.PlayerScripts:FindFirstChild("Scripts")
        local gameScripts=scripts and scripts:FindFirstChild("Game")
        local script=gameScripts and gameScripts:FindFirstChild("Open Eggs")
        if not script or type(getsenv)~="function"or type(getconnections)~="function"then return end
        local native=getsenv(script)
        local original=native and native.OpenEgg
        if type(original)~="function"then return end
        local source=debug.info(original,"s")
        hatchSignalConnection=library.Signal.Fired("Opening Egg"):Connect(function()
            local pass=library.Directory.Gamepasses["Skip Egg Open"]
            if not active or not pass or not library.Gamepasses.Owns(pass.ID)then return end
            local worker
            worker=task.defer(function()
                local untilAt=os.clock()+.6
                repeat
                    if not active then break end
                    local fn=nativeSkipHandler(native,source)
                    if fn then
                        -- The native handler still checks pass + rarity rules.
                        local ok=pcall(fn,{UserInputType=Enum.UserInputType.MouseButton1,KeyCode=Enum.KeyCode.Unknown},false)
                        if ok then runtime.nativeSkipAttempts=(runtime.nativeSkipAttempts or 0)+1 end
                        hatchSkipWorkers[coroutine.running()]=nil
                        return
                    end
                    task.wait(.03)
                until os.clock()>=untilAt
                hatchSkipWorkers[coroutine.running()]=nil
            end)
            hatchSkipWorkers[worker]=true
        end)
    end
    local renderName="DuyDuyPSXPetSpeed"

    -- [SET-01] NATIVE REFERENCES — retry loading, never scan all closures.
    local function discover()
        if os.clock()<nextDiscovery then return end
        nextDiscovery=os.clock()+2
        library=context.library or require(game.ReplicatedStorage:WaitForChild("Library",2))
        assert(library and library.Loaded,"PSX Library is not ready")
        if flags.PSXInfinityPetSpeed and not states then
            assert(getconnections and debug.getupvalues,"Pet speed needs getconnections/debug.getupvalues")
            for _,connection in ipairs(getconnections(library.Signal.Fired("Select Coin"))) do
                if type(connection.Function)=="function" then
                    for _,fn in ipairs(debug.getupvalues(connection.Function)) do
                        if type(fn)=="function" and debug.info(fn,"n")=="SelectCoin" then
                            local value=debug.getupvalue(fn,4)
                            if type(value)=="table" then states=value;break end
                        end
                    end
                end
                if states then break end
            end
            assert(states,"Native pet states are not ready")
        end
        if flags.PSXAutoCollectOrb and not collect then
            local scripts=player.PlayerScripts:FindFirstChild("Scripts")
            local gameScripts=scripts and scripts:FindFirstChild("Game")
            orbScript=gameScripts and gameScripts:FindFirstChild("Orbs")
            assert(orbScript and getsenv,"Native orb script is not ready")
            local native=getsenv(orbScript)
            local fn=native and native.Collect
            assert(type(fn)=="function","Native orb Collect is not ready")
            local data=debug.getupvalue(fn,1)
            assert(type(data)=="table","Native orb data is unavailable")
            collect,orbData=fn,data
        end
    end
    local function checked(kind,fn)
        local ok,problem=pcall(fn)
        if ok then runtime.errors[kind]=nil
        elseif runtime.errors[kind]~=tostring(problem) then
            runtime.errors[kind]=tostring(problem)
            warn("[PSX settings / "..kind.."] "..tostring(problem))
        end
    end

    -- [SET-02] PET SPEED — same attack ring as native Pets.Tick.
    -- Move its interpolation position, then let native code calculate arrival
    -- and call onArrive. Never forge arrived or send a second Farm Coin here.
    local widths={2.6,7.4,22.3}
    local function speedStep()
        if not states or not library.WorldCmds.HasLoaded() then return end
        for _,state in pairs(states) do
            local spawned=state.spawned
            local target=state.target
            if spawned and spawned.owner==player and state.farming and not state.arrived
                and typeof(target)=="Instance" and target:IsA("BasePart") and target.Parent
                and type(state.randomRotation)=="number" then
                local coin=target.Parent:FindFirstChild("Coin")
                local dir=state.petData and library.Directory.Pets[state.petData.id]
                if coin and coin:IsA("BasePart") and dir then
                    local sizeClass=dir.titanic and 3 or dir.huge and 2 or 1
                    local radius=2.5+widths[sizeClass]/2
                    if spawned.meshes and #spawned.meshes>0 then
                        radius=radius-spawned.meshes[1].Offset.Z
                    end
                    for index=1,sizeClass do radius=radius+widths[index]*0.333 end
                    radius=radius+math.max(4.5,math.max(coin.Size.X,coin.Size.Z)/2*1.1)
                    local goal=coin:GetPivot()*CFrame.Angles(0,math.rad(state.randomRotation),0)*CFrame.new(0,0,radius)
                    state.lastPositionLerp=CFrame.new(goal.X,0,goal.Z)
                    runtime.snaps+=1
                end
            end
        end
    end

    -- [SET-03] ORBS — native data contains merged IDs, not just Part.Name.
    -- Collect queues these IDs; the game's own heartbeat sends Claim Orbs.
    local function collectStep()
        if not collect or not orbScript.Parent or not library.WorldCmds.HasLoaded() then return end
        local character=player.Character
        if not character or not character:FindFirstChild("HumanoidRootPart") then return end
        local parts={}
        for part,data in pairs(orbData) do
            if typeof(part)=="Instance" and part:IsA("BasePart") and part.Parent
                and type(data)=="table" and type(data.ids)=="table" then
                parts[#parts+1]=part
                if #parts>=64 then break end
            end
        end
        for _,part in ipairs(parts) do
            if not active or not flags.PSXAutoCollectOrb then break end
            if orbData[part] and part.Parent then
                collect(part)
                runtime.orbGroups+=1
            end
        end
    end

    -- [SET-LOOTBAGS] Native Collect giữ ID/vị trí/tín hiệu thưởng; không tự tạo reward.
    local function collectLootbagStep()
        if not library or not library.WorldCmds.HasLoaded()then return end
        local character=player.Character
        if not character or not character:FindFirstChild("HumanoidRootPart")then return end
        if not lootbagScript or not lootbagScript.Parent then
            collectLootbag=nil
            if os.clock()<nextLootbagDiscovery then return end
            nextLootbagDiscovery=os.clock()+2
            local scripts=player.PlayerScripts:FindFirstChild("Scripts")
            local gameScripts=scripts and scripts:FindFirstChild("Game")
            local nativeScript=gameScripts and gameScripts:FindFirstChild("Lootbags")
            if not nativeScript or type(getsenv)~="function"then return end
            local native=getsenv(nativeScript)
            if not native or type(native.Collect)~="function"then return end
            lootbagScript,collectLootbag=nativeScript,native.Collect
        end
        local folder=library.Things and library.Things:FindFirstChild("Lootbags")
        if not folder then return end
        local count=0
        for _,bag in ipairs(folder:GetChildren())do
            if not active or not flags.PSXAutoCollectOrb then break end
            if bag:IsA("BasePart")and bag.Parent==folder and bag:GetAttribute("ID")
                and bag:GetAttribute("ReadyForCollection")and not bag:GetAttribute("Collected")then
                collectLootbag(bag)
                runtime.lootbagAttempts+=1
                count+=1
                if count>=8 then break end
            end
        end
    end

    -- [SET-04] LIFECYCLE — one render callback; collection only every 0.5s.
    runService:BindToRenderStep(renderName,Enum.RenderPriority.Last.Value-1,function()
        if active and flags.PSXInfinityPetSpeed and states then checked("Speed",speedStep) end
    end)
    local elapsed=0
    connections[#connections+1]=runService.Heartbeat:Connect(function(dt)
        if not active then return end
        elapsed+=dt
        if elapsed<0.5 then return end
        elapsed=0
        checked("Discovery",discover)
        checked("Hatch animation",installFastHatch)
        if flags.PSXAutoCollectOrb then
            checked("Orbs",collectStep)
            checked("Lootbags",collectLootbagStep)
        end
    end)
    function features.Stop()
        if not active then return end
        active=false
        if antiAfkStop then antiAfkStop();antiAfkStop=nil end
        if hatchSignalConnection then hatchSignalConnection:Disconnect()end
        for worker in pairs(hatchSkipWorkers)do pcall(task.cancel,worker)end
        table.clear(hatchSkipWorkers)
        for id in pairs(flags) do flags[id]=false end
        runService:UnbindFromRenderStep(renderName)
        for _,connection in ipairs(connections) do connection:Disconnect() end
        table.clear(connections)
    end
    startAntiAfk()
    runtime.antiAfk=env.DuyDuyPSXAntiAfkStatus
    runtime.Stop=features.Stop
    for id in pairs(flags) do
        features[id]={duy=function(on)
            flags[id]=active and on==true
            if flags[id] then nextDiscovery=0 end
        end}
    end
    return features
end
