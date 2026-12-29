-- duyvip453/psx. Normal workers; UI/launcher controls are registered in UI3.lua.
return function(context)
    context = context or {}
    local features = {}
    local active = true
    local flags = {PSXAutoHop=false,PSXFarm=false, PSXAutoFarmChest=false, PSXAutoGingerbreadChest=false, PSXAutoIndex=false, PSXAutoOpenZone=false, PSXAutoHatch=false,PSXAutoHatchSelected=false, PSXAutoDelete=false,PSXAutoUpgrades=false}
    local chestChoices={
        ["Magma Chest"]={area="Volcano",coin="Volcano Magma Chest"},
        ["Enchanted Chest"]={area="Ancient Island",coin="Ancient Island Enchanted Chest"},
        ["Alien Chest"]={area="Alien Chest",coin="Giant Alien Chest"},
        ["Grand Heaven Chest"]={area="Heavens Gate",coin="Heavens Gate Grand Heaven Chest"},
    }
    local ginger:any={queue={},seen={},stage="Off"}
    local gingerConnections={}
    local hopConnections={}
    local relayStep,stopRelay,relayChestFinished,relayChestProgress
    local function farmActive()return flags.PSXFarm or flags.PSXAutoFarmChest
        or(flags.PSXAutoGingerbreadChest or flags.PSXAutoHop)and ginger.current~=nil end
    local function hatchActive()return flags.PSXAutoHatch or flags.PSXAutoHatchSelected end
    local upgradeIDs={"Pet Strength","Pet Walkspeed","Player Walkspeed","More Diamonds","Pet Storage","Orb Pickup Distance"}
    local options = {PSXFarmTeleport=true, PSXFarmTarget="Nearest", PSXEggType="Egg 2", PSXEggQuota=15, PSXDeleteCount=3,PSXChestSelection="Magma Chest",
        PSXFarmZone="Highest unlocked",PSXHatchEgg="Per-zone egg"}
    features.Defaults = {
        PSXAutoHop=false,
        PSXAutoUpgrades=false,PSXUpgradeList=table.clone(upgradeIDs),
        PSXFarm=false, PSXAutoOpenZone=false, PSXAutoHatch=false, PSXAutoDelete=false,
        PSXFarmTeleport=true, PSXFarmTarget="Nearest", PSXEggType="Egg 2",
        PSXEggQuota=15, PSXDeleteCount=3,
        PSXAutoFarmChest=false,PSXChestSelection="Magma Chest",PSXAutoIndex=false,PSXAutoGingerbreadChest=false,
        PSXFarmZone="Highest unlocked",PSXHatchEgg="Per-zone egg",PSXAutoHatchSelected=false,
    }
    local library
    local transport = {}
    local transportResolvers={}
    local restoreWorldRequest
    local target
    local petStates
    local pendingHatch
    local pendingDelete
    local worker
    local deleteWorker
    local rankRewardWorker
    local epoch = 0
    local environment = getgenv()
    local previous = environment.DuyDuyPSXRuntime
    if previous and previous.Stop then previous.Stop() end
    local session = previous and previous.jobId == game.JobId and previous.session or {hatches={}}
    pcall(function()
        session.gingerReadyAt=math.max(session.gingerReadyAt or 0,tonumber(game:GetService("TeleportService"):GetTeleportSetting("DuyDuyPSXChestReadyAt"))or 0)
    end)
    local indexState=session.index or {owned={},keep={},nextAttempt=0}
    session.index=indexState
    pendingHatch=session.pendingHatch
    pendingDelete=session.pendingDelete
    local pendingArea=session.pendingArea
    local nextAreaAttempt=0
    local runtime: any = {jobId=game.JobId, session=session, flags=flags, options=options, errors={}}
    environment.DuyDuyPSXRuntime = runtime
    runtime.gingerbread=ginger

    -- BEGIN SHARED CHEST RELAY CLIENT
    local createChestRelay=(function()
-- Shared client; embedded into psx.lua and PSX-camp.lua by build_chest_clients.py.
return function(config,role,callbacks)
    config=config or {};callbacks=callbacks or {}
    local http=game:GetService("HttpService")
    local players=game:GetService("Players")
    local player=players.LocalPlayer
    local tele=game:GetService("TeleportService")
    local requestFn=request or http_request or getgenv().http and getgenv().http.request or syn and syn.request
    local queue=queue_on_teleport or queue_on_tp or queueonteleport or queueontp
    assert(type(requestFn)=="function","Relay needs executor HTTP request")
    assert(type(queue)=="function","Relay needs queue_on_teleport to resume after hopping")
    assert(type(config.key)=="string"and #config.key>0 and config.key~="YOUR_RELAY_KEY","Set relay.key in the launcher")
    local url=(config.url or "https://duy-chest-relay.duyvip453.workers.dev"):gsub("/+$","")
    assert(url:match("^https://[^/]+$"),"Relay URL must be an HTTPS origin")
    local avoid={}
    for _,name in ipairs(config.avoid or {})do
        assert(type(name)=="string"and #name>=3 and #name<=20 and name:match("^[%w_]+$"),"Invalid username in relay.avoid")
        avoid[name:lower()]=true
    end
    local self={active=true,role=role,username=player.Name,status="Connecting",sent=0,seen={},done={},history={},completions={},dynamicAvoid={},avoidVersion=-1,nextPresence=0,nextPoll=0,nextHop=0}
    self.jobFailures={};self.deadJobs={};self.campReports={}
    self.chestReadyAt=0
    if role=="hop"then pcall(function()self.chestReadyAt=tonumber(tele:GetTeleportSetting("DuyDuyPSXChestReadyAt"))or 0 end)end
    local setting="DuyDuyChestTransit_"..role
    local state
    pcall(function()
        local raw=tele:GetTeleportSetting(setting)
        if type(raw)=="string"then state=http:JSONDecode(raw)end
    end)
    state=getgenv().DuyDuyChestTransit or state
    getgenv().DuyDuyChestTransit=nil
    if type(state)=="table"and state.role==role and state.placeId==game.PlaceId
        and type(state.savedAt)=="number"and os.time()-state.savedAt>=0 and os.time()-state.savedAt<600 then
        self.seen=state.seen or {};self.history=state.history or {}
        self.done=state.done or {}
        self.chestReadyAt=math.max(self.chestReadyAt,tonumber(state.chestReadyAt)or 0)
        self.jobFailures=state.jobFailures or {};self.deadJobs=state.deadJobs or {}
        if state.destination==game.JobId then self.jobFailures[game.JobId]=nil;self.deadJobs[game.JobId]=nil end
        self.ticket=state.ticket
        if role=="camp"and state.campSession==config.campSession then
            self.dynamicAvoid=state.dynamicAvoid or {}
            if state.destination==game.JobId then self.campReports=state.campReports or {};self.keepCamp=state.keepCamp==true end
        end
        self.completions=type(state.completions)=="table"and state.completions or {}
        for _,entry in ipairs(self.completions)do entry.nextAt=0 end
        self.settled=state.destination==game.JobId and state.settled or false
        if state.destination==game.JobId and type(state.goal)=="table"then self.goal=state.goal end
    end
    local function call(path,method,data)
        if not self.active then return nil,"Stopped"end
        local options={Url=url..path,Method=method or "GET",Headers={Authorization="Bearer "..config.key,["Content-Type"]="application/json"}}
        if data then options.Body=http:JSONEncode(data)end
        local ok,res=pcall(requestFn,options)
        if not self.active then return nil,"Stopped"end
        if not ok or type(res)~="table"then return nil,"Relay connection failed"end
        local code=tonumber(res.StatusCode or res.Status)
        local decoded
        pcall(function()decoded=http:JSONDecode(res.Body or res.body or "")end)
        if not code or code<200 or code>=300 then return nil,"Relay HTTP "..tostring(code or "unknown"),code end
        return decoded or {},nil,code
    end
    function self:Call(...)return call(...)end
    local function presence()
        local reports={}
        if role=="camp"then for id in pairs(self.campReports)do reports[#reports+1]=id end end
        return {username=player.Name,role=role,placeId=game.PlaceId,jobId=game.JobId,
            campSession=role=="camp"and config.campSession or nil,reportIds=role=="camp"and reports or nil,
            activeChestSeen=role=="hop"and self.goal and(self.goal.chestSeen==true or self.goal.attackConfirmed==true)or nil,
            avoidVersion=role=="camp"and self.avoidVersion or nil,activeEventId=role=="hop"and self.goal and self.goal.eventId or nil}
    end
    function self:Save()
        pcall(function()
            tele:SetTeleportSetting(setting,http:JSONEncode({role=role,placeId=game.PlaceId,destination=game.JobId,
                savedAt=os.time(),settled=self.settled==true,goal=self.goal,ticket=self.ticket,
                seen=self.seen,done=self.done,history=self.history,completions=self.completions,
                jobFailures=self.jobFailures,deadJobs=self.deadJobs,campSession=config.campSession,
                dynamicAvoid=self.dynamicAvoid,campReports=self.campReports,keepCamp=self.keepCamp,chestReadyAt=self.chestReadyAt}))
        end)
    end
    function self:Heartbeat(clear)
        if os.clock()<self.nextPresence and not clear then return true end
        self.nextPresence=os.clock()+(role=="camp"and 5 or 20)
        local data=presence();data.clearReservation=clear==true
        local result,err=call("/presence","POST",data)
        if not result then self.status=err;self.nextPresence=os.clock()+5 end
        if result and role=="hop"then self:Save()end
        if role=="camp"and result and type(result.reportResults)=="table"then
            local finished,missing=false,false
            for _,row in ipairs(result.reportResults)do
                local at=self.campReports[row.eventId]
                if at and(row.status=="finished"or row.status=="abandoned"or row.status=="expired"
                    or row.status=="missing"or row.status=="unknown"and os.time()-at>90)then
                    self.campReports[row.eventId]=nil;self.settled=true
                    if row.status=="missing"then missing=true end
                    if row.status=="finished"then finished=true end
                end
            end
            if missing then self.keepCamp=false;self.relocate=true
            elseif finished then self.keepCamp=true;self.relocate=false;self.status="Chest cleared; keeping this camp"end
        end
        local directive=result and result.directive
        if role=="camp"and type(directive)=="table"and directive.reason=="chest_missing"
            and directive.jobId==game.JobId and directive.placeId==game.PlaceId
            and directive.campSession==config.campSession
            and not self.keepCamp
            and type(directive.id)=="string"and self.relocateId~=directive.id then
            self.relocateId=directive.id;self.relocate=true;self.status="Chest missing; moving camp"
            for _,name in ipairs(directive.avoidPlayers or {})do
                if type(name)=="string"and name:match("^[%w_]+$")then self.dynamicAvoid[name:lower()]=true end
            end
        end
        if result and role=="camp"then self:Save()end
        return result~=nil
    end
    function self:TrackReport(id,at)
        self.campReports[id]=at or os.time();self.nextPresence=0;self:Save()
    end
    function self:CampWaiting()return next(self.campReports)~=nil end
    function self:CampPopulation()
        local roster=players:GetPlayers()
        local limit=2
        for _,other in ipairs(roster)do
            if other~=player and other.Name:lower()=="chaseeaglefury2015"then limit=3;break end
        end
        return #roster,limit
    end
    function self:Collision()
        for _,other in ipairs(players:GetPlayers())do
            if other~=player and avoid[other.Name:lower()]then return other.Name end
        end
    end
    function self:Competitor()
        for _,other in ipairs(players:GetPlayers())do
            if other~=player and self.dynamicAvoid[other.Name:lower()]then return other.Name end
        end
    end
    local function prune()
        local now=os.time()
        for id,at in pairs(self.seen)do if type(at)~="number"or now-at>600 then self.seen[id]=nil end end
        for id,at in pairs(self.done)do if type(at)~="number"or now-at>3600 then self.done[id]=nil end end
        for id,at in pairs(self.history)do if type(at)~="number"or now-at>600 then self.history[id]=nil end end
        for id,entry in pairs(self.jobFailures)do if type(entry)~="table"or now-(entry.at or 0)>86400 then self.jobFailures[id]=nil end end
        for id,at in pairs(self.deadJobs)do if type(at)~="number"then self.deadJobs[id]=nil end end
    end
    function self:Teleport(jobId,goal,settled)
        if not self.active or self.hopping or os.clock()<self.nextHop then return false end
        if role=="camp"and(self:CampWaiting()or self.keepCamp)then
            local population,limit=self:CampPopulation()
            if population<=limit then self.status=self.keepCamp and "Keeping verified camp"or "Waiting for chest verification";return false end
        end
        if jobId==game.JobId then
            if goal then self.goal=goal end
            self.settled=true;self:Save();return true
        end
        prune()
        if self.deadJobs[jobId]then
            if self.goal and self.goal.jobId==jobId then self:Finish("abandoned")end
            self.status="Skipped server after 2 failed joins";return false
        end
        self.history[jobId]=os.time()
        local ticket=http:GenerateGUID(false)
        local transit={role=role,ticket=ticket,placeId=game.PlaceId,destination=jobId,goal=goal,settled=settled==true,
            savedAt=os.time(),seen=self.seen,done=self.done,history=self.history,completions=self.completions,
            jobFailures=self.jobFailures,deadJobs=self.deadJobs,campSession=config.campSession,
            dynamicAvoid=self.dynamicAvoid,campReports=self.campReports,keepCamp=self.keepCamp,chestReadyAt=self.chestReadyAt}
        -- A successful/awaited chest belongs to the source job, never the next server.
        if role=="camp"then transit.campReports={};transit.keepCamp=nil end
        -- Capture the goal and private config in the queued launcher BEFORE teleport.
        local ok=pcall(function()
            tele:SetTeleportSetting("DuyDuyChestActiveTrip",ticket)
            tele:SetTeleportSetting(setting,http:JSONEncode(transit))
            local loader=callbacks.loader(transit)
            queue(([[do
local tele=game:GetService("TeleportService")
local function current()return game.JobId==%q and tele:GetTeleportSetting("DuyDuyChestActiveTrip")==%q end
if not current()then return end
local deadline=os.clock()+90
local ready=false
repeat
    if not current()then return end
    local storage=game:GetService("ReplicatedStorage")
    local module=storage:FindFirstChild("Library")
    local player=game:GetService("Players").LocalPlayer
    local map=game:GetService("Workspace"):FindFirstChild("__MAP")
    if game:IsLoaded()and module and map and player and player.Character then
        local ok,L=pcall(require,module)
        if ok and L and L.Loaded then
            local saved,data=pcall(function()return L.Save.Get()end)
            ready=saved and type(data)=="table"
        end
    end
    if not ready then task.wait(.2)end
until ready or os.clock()>deadline
if not current()then return end
if not ready then warn("[Chest relay] Game data not ready; rerun launcher");return end
assert(loadstring(%q))()
end]]):format(jobId,ticket,loader))
        end)
        if not ok then self.status="Cannot save/queue launcher; staying here";self.nextHop=os.clock()+10;return false end
        self.ticket=ticket;self.hopping=true;self.status="Joining selected server";self.history[jobId]=os.time()
        self.teleportAttempt=(self.teleportAttempt or 0)+1
        local attempt=self.teleportAttempt
        local failedOnce=false
        if self.failed then self.failed:Disconnect()end
        local function failed()
            if self.teleportAttempt~=attempt or not self.active or failedOnce then return end
            failedOnce=true
            self.hopping=false;self.nextHop=os.clock()+8;self.status="Teleport failed; retrying"
            if self.failed then self.failed:Disconnect();self.failed=nil end
            pcall(function()if tele:GetTeleportSetting("DuyDuyChestActiveTrip")==ticket then tele:SetTeleportSetting("DuyDuyChestActiveTrip","")end end)
            local previous=self.jobFailures[jobId]
            local count=(previous and previous.count or 0)+1
            self.jobFailures[jobId]={count=count,at=os.time()}
            if count>=2 then
                self.deadJobs[jobId]=os.time();self.nextHop=0
                if self.goal and self.goal.jobId==jobId then self:Finish("abandoned")end
                self.status="Skipped server after 2 failed joins"
            end
            self:Save()
            self:Heartbeat(true)
        end
        self.failed=tele.TeleportInitFailed:Connect(function(who,_,_,placeId)
            if self.active and who==player and placeId==game.PlaceId then failed()end
        end)
        if callbacks.beforeTeleport then pcall(callbacks.beforeTeleport)end
        local sent=pcall(tele.TeleportToPlaceInstance,tele,game.PlaceId,jobId,player)
        if not sent then failed();return false end
        task.delay(35,function()if self.active and self.hopping and self.teleportAttempt==attempt then failed()end end)
        return true
    end
    function self:HopLow()
        if not self.active or self.hopping or os.clock()<self.nextHop then return false end
        self.nextHop=os.clock()+8
        local rows,err=call("/presence")
        if not rows then self.status=err;return false end
        local blocked={[game.JobId]=true}
        for _,m in ipairs(rows.members or {})do
            if m.placeId==game.PlaceId and m.username:lower()~=player.Name:lower()
                and(avoid[m.username:lower()]or role=="camp"and self.dynamicAvoid[m.username:lower()])then
                blocked[m.jobId]=true;if m.reservedJobId then blocked[m.reservedJobId]=true end
            end
        end
        prune()
        local candidates={};local cursor
        for _=1,3 do
            local apiUrl=("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100&excludeFullGames=true"):format(game.PlaceId)
            if cursor then apiUrl..="&cursor="..http:UrlEncode(cursor)end
            local ok,data=pcall(function()return http:JSONDecode(game:HttpGet(apiUrl))end)
            if not ok or type(data)~="table"or type(data.data)~="table"then self.status="Public server list unavailable";return false end
            for _,row in ipairs(data.data)do
                if type(row.id)=="string"and type(row.playing)=="number"and type(row.maxPlayers)=="number"
                    and row.playing<row.maxPlayers and not blocked[row.id]and not self.deadJobs[row.id]
                    and(role~="camp"or row.playing<=1)
                    and(not self.history[row.id]or os.time()-self.history[row.id]>120)then candidates[#candidates+1]=row end
            end
            if #candidates>0 or not data.nextPageCursor then break end
            cursor=data.nextPageCursor
        end
        table.sort(candidates,function(a,b)if a.playing==b.playing then return a.id<b.id end;return a.playing<b.playing end)
        for _,row in ipairs(candidates)do
            local data=presence();data.destination=row.id;data.avoid=config.avoid or {}
            if role=="camp"then
                data.avoid=table.clone(data.avoid)
                for name in pairs(self.dynamicAvoid)do if #data.avoid<100 then data.avoid[#data.avoid+1]=name end end
            end
            local reserved,why,code=call("/reserve","POST",data)
            if reserved then self.nextHop=0;return self:Teleport(row.id,nil,true)end
            if code~=409 then self.status=why;return false end
        end
        self.status=role=="camp"and "Waiting for a server with 0-1 other players"or "No free server outside the avoid list";return false
    end
    function self:NextEvent(validate)
        if role=="hop"and os.time()<self.chestReadyAt then self.status="Chest cooldown: "..math.ceil(self.chestReadyAt-os.time()).."s";return end
        if self.goal or #self.completions>0 or self.hopping or os.clock()<self.nextPoll then return end
        self.nextPoll=os.clock()+math.max(1,tonumber(config.poll)or 2)
        local result,err
        if self.claiming then result={events={self.claiming}}else result,err=call("/events?consumer="..http:UrlEncode(player.Name))end
        if not result then self.status=err;self.nextPoll=os.clock()+5;return end
        prune()
        -- Resume our unfinished claim first, then prefer the current job.
        for pass=1,3 do
        for _,event in ipairs(result.events or {})do
            if event.placeId==game.PlaceId and event.chest=="Gingerbread Chest"and type(event.eventId)=="string"
                and(pass==1 and event.claimedBy==player.Name or pass>1 and not event.claimedBy
                    and(pass==2 and event.jobId==game.JobId or pass==3 and event.jobId~=game.JobId))
                and not event.completedAt and not self.done[event.eventId]
                and not self.deadJobs[event.jobId]
                and(not self.seen[event.eventId]or event.claimedBy==player.Name)and validate(event)then
                self.claiming=event
                local claimed,why,code=call("/claim","POST",{eventId=event.eventId,consumer=player.Name})
                if claimed then
                    self.claiming=nil;self.goal=claimed.event;self.seen[event.eventId]=os.time();self:Save();self.status="Chest target saved";return self.goal
                elseif code~=409 and code~=410 then self.status=why;return
                else self.claiming=nil end
            end
        end
        end
        self.status="Waiting for chest reports"
    end
    function self:Publish(event)
        local result,err=call("/publish","POST",event)
        if result and role=="camp"and self.campReports[event.eventId]and type(result.eventId)=="string"and result.eventId~=event.eventId then
            self.campReports[result.eventId]=self.campReports[event.eventId];self.campReports[event.eventId]=nil;self:Save()
        end
        if result then if not result.duplicate then self.sent+=1 end;self.status="Chest reported: "..event.zone
        else self.status=err end
        return result~=nil,result and result.duplicate==true
    end
    function self:ClearGoal()
        self.goal=nil;self.settled=true;self:Save()
    end
    function self:Finish(outcome,avoidPlayers,evidence)
        local goal=self.goal
        if goal then
            evidence=evidence or {}
            local seen=evidence.chestSeen==true or goal.chestSeen==true
            local attacked=evidence.attackConfirmed==true or goal.attackConfirmed==true
            if outcome=="missing"and(seen or attacked)then outcome="finished";avoidPlayers=nil end
            if role=="hop"and outcome=="finished"then
                self.chestReadyAt=os.time()+360
                pcall(function()tele:SetTeleportSetting("DuyDuyPSXChestReadyAt",self.chestReadyAt)end)
            end
            self.seen[goal.eventId]=os.time()
            self.done[goal.eventId]=os.time()
            self.completions[#self.completions+1]={eventId=goal.eventId,consumer=player.Name,outcome=outcome,avoidPlayers=avoidPlayers,
                chestSeen=seen,attackConfirmed=attacked,at=os.time(),nextAt=0}
        end
        self.claiming=nil;self:ClearGoal()
    end
    function self:FlushCompletions()
        local entry=self.completions[1]
        if not entry then return true end
        if os.clock()<(entry.nextAt or 0)then return false end
        if os.time()-(entry.at or 0)>600 then table.remove(self.completions,1);self:Save();return #self.completions==0 end
        local result,err,code=call("/complete","POST",{eventId=entry.eventId,consumer=entry.consumer,outcome=entry.outcome,avoidPlayers=entry.avoidPlayers,
            chestSeen=entry.chestSeen,attackConfirmed=entry.attackConfirmed})
        if result or code==410 or code==409 then
            table.remove(self.completions,1);self:Save();return #self.completions==0
        end
        entry.nextAt=os.clock()+5;self.status=err;return false
    end
    function self:Stop()
        self.active=false
        if self.ticket then pcall(function()
            if tele:GetTeleportSetting("DuyDuyChestActiveTrip")==self.ticket then tele:SetTeleportSetting("DuyDuyChestActiveTrip","")end
        end)end
        if self.failed then self.failed:Disconnect();self.failed=nil end
    end
    return self
end

end)()
    -- END SHARED CHEST RELAY CLIENT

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
        local kind=event and "event"or "function"
        local resolver = transportResolvers[kind]or debug.getupvalue(wrapper,2)
        assert(type(resolver)=="function", "PSX network resolver unavailable")
        transportResolvers[kind]=resolver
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
    local worldRequestBridge
    local function ensureWorldRequestBridge()
        if not active then return false end
        if worldRequestBridge and debug.getupvalue(worldRequestBridge.loader,worldRequestBridge.slot)==worldRequestBridge.proxy then return true end
        if restoreWorldRequest then restoreWorldRequest()end
        local network=api().Network
        local request=remote("Request World",false)
        local original=network.Invoke
        local loader=api().WorldCmds.Load
        local slot
        for index,value in ipairs(debug.getupvalues(loader))do
            if value==network then slot=index;break end
        end
        assert(slot and type(debug.setupvalue)=="function","Native world request binding is unavailable")
        local function scopedInvoke(name,...)
            if active and name=="Request World"then
                local accepted,message=request:InvokeServer(...)
                runtime.worldRequest={world=(...),accepted=accepted,reason=message}
                return accepted,message
            end
            return original(name,...)
        end
        local scopedNetwork=setmetatable({Invoke=scopedInvoke},{__index=network})
        local function restore()
            if debug.getupvalue(loader,slot)==scopedNetwork then debug.setupvalue(loader,slot,network)end
            if restoreWorldRequest==restore then restoreWorldRequest=nil end
            if worldRequestBridge and worldRequestBridge.proxy==scopedNetwork then worldRequestBridge=nil end
        end
        restoreWorldRequest=restore
        debug.setupvalue(loader,slot,scopedNetwork)
        worldRequestBridge={loader=loader,slot=slot,proxy=scopedNetwork}
        return true
    end
    local function withWorldRequest(callback)
        if not ensureWorldRequestBridge()then return false end
        local ok,result,message=pcall(callback)
        if not ok then error(result,0)end
        return result,message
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
            if (not dir.isShop or dir.world=="Christmas Event")and not dir.hidden and dir.mult~=0 and L.RebornLock.AreaOpen(name)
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
    local function selectedFarmArea()
        if options.PSXFarmZone=="Highest unlocked"then return highestArea()end
        local name=options.PSXFarmZone
        local L=api();local dir=L.Directory.Areas[name]
        if dir and L.WorldCmds.HasArea(name)and L.WorldCmds.HasAccess(dir.world)and L.RebornLock.AreaOpen(name)then return name end
        report("Farm","Selected zone is locked: "..tostring(name))
    end
    -- Directory gate areas and physical egg shops are different locations.
    local function eggArea(id,dir)
        local L=api()
        if L.Directory.Areas[dir.area]then return dir.area end
        local world=L.RebornLock.EggWorlds and L.RebornLock.EggWorlds[id]
        world=world or L.RebornLock.EventCurrencies and L.RebornLock.EventCurrencies[dir.currency]
        local best,rank
        for name,area in pairs(L.Directory.Areas)do
            if area.world==world and area.isShop and L.RebornLock.AreaOpen(name)then
                if not best or(area.id or 0)<rank then best=name;rank=area.id or 0 end
            end
        end
        return best
    end
    function features.FarmZones()
        local names={"Highest unlocked"};local L=api()
        for name,dir in pairs(L.Directory.Areas)do
            if dir.mult and dir.mult>0 and(not dir.isShop or dir.world=="Christmas Event")and L.RebornLock.AreaOpen(name)then names[#names+1]=name end
        end
        local function rank(name)
            local area=L.Directory.Areas[name];local world=L.Directory.Worlds[area.world]or{}
            local order=tonumber(world.worldOrder)or 0
            return order>0 and order or tonumber(world.id)or 10000,tonumber(area.id)or 10000
        end
        table.sort(names,function(a,b)
            if a==b then return false end
            if a=="Highest unlocked"then return true elseif b=="Highest unlocked"then return false end
            local aw,aa=rank(a);local bw,ba=rank(b)
            if aw~=bw then return aw<bw end;if aa~=ba then return aa<ba end;return a<b
        end)
        return names
    end
    function features.HatchEggs()
        local names={"Per-zone egg"};local L=api()
        for id,dir in pairs(L.Directory.Eggs)do
            if dir.hatchable and not dir.disabled and dir.currency~="Robux"and eggArea(id,dir)and L.RebornLock.EggBuyable(id)then names[#names+1]=id end
        end
        local function rank(id)
            local dir=L.Directory.Eggs[id];local area=L.Directory.Areas[eggArea(id,dir)]
            local world=L.Directory.Worlds[area.world]or{};local order=tonumber(world.worldOrder)or 0
            local base=dir.isGolden and id:gsub("^Golden ","")or id
            return order>0 and order or tonumber(world.id)or 10000,area.isShop and 10000 or tonumber(area.id)or 10000,
                tonumber((L.Directory.Eggs[base]or dir).cost)or 0,base,dir.isGolden==true
        end
        table.sort(names,function(a,b)
            if a==b then return false end
            if a=="Per-zone egg"then return true elseif b=="Per-zone egg"then return false end
            local aw,aa,ac,ab,ag=rank(a);local bw,ba,bc,bb,bg=rank(b)
            if aw~=bw then return aw<bw end;if aa~=ba then return aa<ba end
            if ac~=bc then return ac<bc end;if ab~=bb then return ab<bb end
            if ag~=bg then return not ag end;return a<b
        end)
        return names
    end
    function features.DropdownLabels(id)
        local labels={};local L=api()
        local function zoneLabel(area)
            local dir=L.Directory.Areas[area];local world=L.Directory.Worlds[dir.world]or{}
            return tostring(world.display or dir.world).." / "..area
        end
        if id=="PSXFarmZone"then
            labels["Highest unlocked"]="Highest unlocked"
            for _,area in ipairs(features.FarmZones())do if area~="Highest unlocked"then labels[area]=zoneLabel(area)end end
        elseif id=="PSXHatchEgg"then
            labels["Per-zone egg"]="Choose an egg"
            for _,egg in ipairs(features.HatchEggs())do
                if egg~="Per-zone egg"then labels[egg]=zoneLabel(eggArea(egg,L.Directory.Eggs[egg])).." / "..egg end
            end
        end
        return labels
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
            if not withWorldRequest(function()return L.WorldCmds.Load(dir.world)end)then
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
        local destination=L.Directory.Areas[area]
        if destination and destination.world=="Christmas Event"and L.WorldCmds.Get()~="Christmas Event"then
            local entered=changeWorld("Christmas Event",epoch,area)
            if entered then travelArea=area end
            return entered
        end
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
            if not changeWorld(world,epoch,area)then return false end
        end
        nextNativeTeleport=os.clock()+2
        local success,message
        if L.WorldCmds.Get()~=world then
            success,message=withWorldRequest(function()return native.Teleport(area)end)
        else
            success,message=native.Teleport(area)
        end
        if not success then report("Movement",message or "Native teleport did not confirm success.") end
        if success==true then travelArea=area;report("Movement",nil)
        else nextNativeTeleport=os.clock()+3 end
        return success==true
    end
    local function ensureMap(area)
        local L = api()
        local dir = L.Directory.Areas[area]
        if dir.world=="Fantasy"then
            if L.WorldCmds.Get()~="Fantasy" and not changeWorld("Fantasy",epoch,area)then return false end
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
            if not changeWorld(dir.world,epoch,area)then return false end
        end
        if L.WorldCmds.Get()~=dir.world or not L.WorldCmds.HasLoaded()
            or (not options.PSXFarmTeleport and travelArea~=area) then
            local landing=area
            if not options.PSXFarmTeleport and farmActive() then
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
            local ground = workspace:Raycast(point+Vector3.new(0,12,0),Vector3.new(0,-math.max(28,radius*3),0),params)
            local maxHeightDifference=radius>20 and radius*2 or 10
            if ground and ground.Normal.Y>0.7 and math.abs(ground.Position.Y-destination.Y)<maxHeightDifference then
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
    -- [PSX-WALK-RECOVERY] Small jitter does not reset the stall timer.
    local function walkStalled(watch,position,now)
        local d=position-watch.anchor
        if Vector2.new(d.X,d.Z).Magnitude>=2 then
            watch.anchor=position;watch.at=now
        end
        return now-watch.at>=5
    end
    local function walkFoot(h,r)
        return r.Position-Vector3.new(0,h.HipHeight+r.Size.Y/2,0)
    end
    local function walkWaypointReached(h,r,position,radius)
        local delta=walkFoot(h,r)-position
        return Vector2.new(delta.X,delta.Z).Magnitude<radius and math.abs(delta.Y)<2.5
    end
    local function safeWalkEscape(c,h,r,goal,attempt,valid)
        local delta=goal-r.Position
        local forward=Vector3.new(delta.X,0,delta.Z)
        forward=forward.Magnitude>.1 and forward.Unit or Vector3.new(1,0,0)
        local side=Vector3.new(-forward.Z,0,forward.X)*(attempt%2==0 and -1 or 1)
        local ray=RaycastParams.new()
        ray.FilterType=Enum.RaycastFilterType.Exclude
        ray.FilterDescendantsInstances={c,workspace.__THINGS.Pets}
        ray.RespectCanCollide=true
        local overlap=OverlapParams.new()
        overlap.FilterType=Enum.RaycastFilterType.Exclude
        overlap.FilterDescendantsInstances=ray.FilterDescendantsInstances
        local foot=walkFoot(h,r)
        for _,direction in ipairs({side,-side,-forward})do
            if not valid()then return false end
            local candidate=foot+direction*(attempt%2==0 and 6 or 4)
            local floor=workspace:Raycast(candidate+Vector3.new(0,5,0),Vector3.new(0,-10,0),ray)
            local safe=floor and floor.Normal.Y>=.8 and math.abs(floor.Position.Y-foot.Y)<=1.5
            if safe then
                for _,part in ipairs(clearanceParts(CFrame.new(floor.Position+Vector3.new(0,3,0)),Vector3.new(3,5,3),overlap))do
                    if part.CanCollide then safe=false;break end
                end
                for offset=-1,1 do
                    local origin=r.Position+side*offset
                    if workspace:Raycast(origin,candidate-foot,ray)then safe=false end
                end
                for sample=1,4 do
                    local p=foot:Lerp(floor.Position,sample/4)
                    local hit=workspace:Raycast(p+Vector3.new(0,4,0),Vector3.new(0,-8,0),ray)
                    if not hit or hit.Normal.Y<.8 or math.abs(hit.Position.Y-foot.Y)>1.5 then safe=false end
                end
            end
            if safe then
                runtime.navigation.status="Local escape"
                local origin=r.Position
                h:MoveTo(floor.Position)
                if h.FloorMaterial~=Enum.Material.Air and h:GetStateEnabled(Enum.HumanoidStateType.Jumping)then h.Jump=true end
                local untilAt=os.clock()+1.5
                repeat game:GetService("RunService").Heartbeat:Wait()
                until not valid()or os.clock()>=untilAt or (r.Position-origin).Magnitude>=2
                h:MoveTo(r.Position)
                if not valid()then return false end
                if Vector2.new(r.Position.X-origin.X,r.Position.Z-origin.Z).Magnitude>=1.5 then
                    runtime.navigation.escapes=(runtime.navigation.escapes or 0)+1
                    return true
                end
            end
        end
        return false
    end
    local walkTrouble,nextWalkRecovery=nil,0
    local function recoverWalk(point,valid)
        if not valid()or os.clock()<nextWalkRecovery then return false end
        local L=api()
        if L.Variables.LoadingWorld or L.Variables.Teleporting then return false end
        local map=workspace:FindFirstChild("__MAP")
        local markers=map and map:FindFirstChild("Teleports")
        local best,distance
        for area,dir in pairs(L.Directory.Areas)do
            local marker=markers and markers:FindFirstChild(area)
            if dir.world==L.WorldCmds.Get()and marker and marker:IsA("BasePart")and L.WorldCmds.HasTeleport(area)then
                local d=(marker.Position-point).Magnitude
                if not distance or d<distance then best,distance=area,d end
            end
        end
        if not best or not valid()then return false end
        nextWalkRecovery=os.clock()+30
        local previousArea=travelArea
        runtime.navigation.status="Native teleport recovery"
        runtime.navigation.recoveryArea=best
        local success=nativeTeleport(best,true)
        if success then
            travelArea=previousArea
            walkTrouble=nil
            runtime.navigation.recoveries=(runtime.navigation.recoveries or 0)+1
        end
        return success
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
        runtime.navigation=runtime.navigation or {}
        runtime.navigation.goal=point;runtime.navigation.status="Walking"
        local watch={anchor=r.Position,at=os.clock()}
        local deadline=os.clock()+math.clamp((r.Position-point).Magnitude/math.max(h.WalkSpeed,1)*2+10,30,120)
        for attempt=1,4 do
            if not valid() then break end
            runtime.navigation.attempt=attempt
            local path=game:GetService("PathfindingService"):CreatePath({AgentRadius=math.max(1.25,r.Size.X/2),AgentHeight=5,AgentCanJump=true,WaypointSpacing=4})
            -- ComputeAsync takes a point on the walking surface. Using the
            -- root center can select the upper navmesh while below a platform.
            local ok=pcall(function()path:ComputeAsync(walkFoot(h,r),point)end)
            if not valid() then path:Destroy();break end
            if not ok or path.Status~=Enum.PathStatus.Success then
                path:Destroy()
                runtime.navigation.reason="NoPath"
                if attempt<4 and valid()then safeWalkEscape(c,h,r,point,attempt,valid)end
                continue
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
                local reachRadius=(waypoint.Action==Enum.PathWaypointAction.Jump
                    or following and following.Action==Enum.PathWaypointAction.Jump)
                    and 1.2 or math.clamp(h.WalkSpeed*.12,2,3.5)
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
                if attempt==1 and following and os.clock()>=walkSwayAt and waypoint.Action~=Enum.PathWaypointAction.Jump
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
                if not walkWaypointReached(h,r,position,reachRadius) then
                    h:MoveTo(position)
                    if waypoint.Action==Enum.PathWaypointAction.Jump and h:GetStateEnabled(Enum.HumanoidStateType.Jumping)then
                        h.Jump=true;h:ChangeState(Enum.HumanoidStateType.Jumping)
                    end
                    local bestDistance=(r.Position-position).Magnitude
                    local progressAt=os.clock()
                    local waypointDeadline=os.clock()+math.max(3,(r.Position-position).Magnitude/math.max(h.WalkSpeed,1)*2+2)
                    repeat
                        game:GetService("RunService").Heartbeat:Wait()
                        if attempt==1 and valid() and os.clock()>=walkJumpAt then
                            if h.FloorMaterial~=Enum.Material.Air and h.MoveDirection.Magnitude>0 then
                                h.Jump=true
                                walkJumpAt=os.clock()+math.random(20,40)
                            end
                        end
                        local remaining=(r.Position-position).Magnitude
                        if remaining<bestDistance-.5 then bestDistance=remaining;progressAt=os.clock()end
                        if os.clock()-progressAt>2.5 or walkStalled(watch,r.Position,os.clock())or os.clock()>waypointDeadline then
                            blocked=true;runtime.navigation.reason="No forward progress"
                        end
                    until not valid() or blocked or os.clock()>=deadline or walkWaypointReached(h,r,position,reachRadius)
                end
                end
            end
            connection:Disconnect();path:Destroy()
            if valid() and (r.Position-desired).Magnitude<5 then
                walkTrouble=nil;runtime.navigation.status="Arrived";runtime.navigation.reason=nil
                report("Movement",nil);return true
            end
            if os.clock()>=deadline then break end
            if valid()and attempt<4 then
                h:MoveTo(r.Position)
                safeWalkEscape(c,h,r,point,attempt,valid)
                watch={anchor=r.Position,at=os.clock()}
            end
        end
        if c.Parent then h:MoveTo(r.Position)end
        if valid()then
            if not walkTrouble or (walkTrouble.goal-point).Magnitude>6 then
                walkTrouble={goal=point,at=watch.at}
            end
            runtime.navigation.status="Blocked; replanning"
            if os.clock()-walkTrouble.at>=5 then recoverWalk(point,valid)end
            report("Movement","Walk blocked; retrying safe route.")
        end
        return false
    end

    local function approachObject(object,token,interactionRange,forceWalk)
        local part=object:IsA("BasePart")and object or object:FindFirstChild("Center")or object.PrimaryPart
        if not part then return false end
        local _,_,root=character()
        if not root then return false end
        interactionRange=interactionRange or(object:IsA("BasePart")and 25 or 18)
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
            if moveTo(choices[i],token,forceWalk) and active and epoch==token
                and (root.Position-part.Position).Magnitude<=interactionRange then return true end
        end
        return false
    end
    -- [PSX-WORLD-MENU] The native menu can load another world directly.
    local function worldMenuLanding(world,preferred)
        local L=api()
        local candidates={}
        for area,dir in pairs(L.Directory.Areas)do
            if dir.world==world and(not dir.hidden or world=="Christmas Event"and dir.isShop)and L.RebornLock.AreaOpen(area)
                and L.WorldCmds.HasArea(area) and L.WorldCmds.HasTeleport(area)then
                candidates[#candidates+1]={area=area,preferred=area==preferred,shop=dir.isShop==true,
                    order=dir.gate and tonumber(dir.gate.cost)or 0}
            end
        end
        table.sort(candidates,function(a,b)
            if a.preferred~=b.preferred then return a.preferred end
            if a.shop~=b.shop then return a.shop end
            if a.order~=b.order then return a.order<b.order end
            return a.area<b.area
        end)
        return candidates[1]and candidates[1].area
    end
    changeWorld=function(world,token,preferred)
        local L=api()
        local origin=L.WorldCmds.Get()
        if origin~=lastTravelWorld then deniedWorldTrips={};lastTravelWorld=origin end
        if L.WorldCmds.Get()==world and L.WorldCmds.HasLoaded()then return true end
        if not active or epoch~=token or L.Variables.LoadingWorld or not L.WorldCmds.HasAccess(world)then return false end
        local christmas=world=="Christmas Event"
        if christmas and(origin~="Spawn"or travelArea~="Town")then
            if not nativeTeleport("Town",true)or not active or epoch~=token
                or L.WorldCmds.Get()~="Spawn"or not L.WorldCmds.HasLoaded()then return false end
            origin="Spawn"
        end
        local landing=not christmas and worldMenuLanding(world,preferred)
        if landing then
            local success=nativeTeleport(landing,true)
            if not active or epoch~=token then return false end
            if success and L.WorldCmds.Get()==world and L.WorldCmds.HasLoaded()then
                runtime.travelMethod="game";runtime.travelDestination=landing
                if runtime.navigation then
                    runtime.navigation.status="Native world teleport"
                    runtime.navigation.reason=nil
                end
                report("Movement",nil)
                return true
            end
            return false
        end
        if world=="Fantasy"then
            report("Movement","Unlock a native Fantasy teleport before travelling there.")
            return false
        end
        if deniedWorldTrips[world]==origin then return false end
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
        fire("Cannon Fire",origin,world)
        withWorldRequest(function()native.Fire(best,game.Players.LocalPlayer);return true end)
        local reached=active and epoch==token and L.WorldCmds.Get()==world and L.WorldCmds.HasLoaded()
        if reached and christmas then runtime.travelMethod="Christmas cannon";runtime.travelDestination="Christmas";report("Movement",nil)end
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
        if runtime.farm then
            runtime.farm.alive=false;runtime.farm.attacking=0;runtime.farm.moving=0;runtime.farm.stage="Idle"
        end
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
        if options.PSXFarmTeleport or not farmActive() or not target or not target.started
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
                    if safe and active and epoch==token and farmActive() then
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
    -- [PSX-FARM-WATCH] A sent command is not a continuing attack.
    runtime.farm={recoveries=0,nudges=0,stage="Idle",alive=false,attacking=0}
    local farmRetry,nextFarmRetryAt=nil,0
    local function liveFarmCoin(model,area,chestName)
        if not model or not model.Parent or not model:FindFirstChild("POS")then return false end
        local hp=model:GetAttribute("Health")
        return type(hp)=="number"and hp>0 and model:GetAttribute("Area")==area
            and(not chestName or model:GetAttribute("Name")==chestName)
            and not model:GetAttribute("IsFalling")and model:GetAttribute("HasLanded")==true
    end
    local function sendAssignedAttack(model,owned,uid)
        if not active or not farmActive()or target~=owned or not liveFarmCoin(model,owned.area,owned.chest)then return false end
        fire("Farm Coin",owned.id,uid)
        owned.lastAttackAt=os.clock()
        owned.attackSent=owned.attackSent or {};owned.attackSent[uid]=true
        if owned.chest=="Gingerbread Chest"then
            ginger.attacks=(ginger.attacks or 0)+1;ginger.lastAttackTarget=owned.id;ginger.lastAttackAt=os.clock()
        end
        return true
    end
    local function watchFarmTarget(model,owned)
        local now=os.clock()
        local hp=model:GetAttribute("Health")
        if owned.health==nil or hp<owned.health then
            owned.healthAt=now;owned.nudged=false
        end
        owned.health=hp;owned.healthAt=owned.healthAt or now
        local states=nativePetStates()
        local wanted=equipped(save())
        local expected,equippedCount,assigned,attacking,moving=0,0,0,{},0
        local equipmentChanged=false
        for uid,on in pairs(wanted)do
            if on then
                equippedCount+=1
                if owned.equippedIds and not owned.equippedIds[uid]then equipmentChanged=true end
            end
        end
        for uid in pairs(owned.equippedIds or{})do if not wanted[uid]then equipmentChanged=true end end
        for _,uid in ipairs(owned.pets)do
            if wanted[uid]then expected+=1 end
            local state=states[uid]
            if wanted[uid]and workspace.__THINGS.Pets:FindFirstChild(uid)
                and state and state.farming==true and state.target==owned.pos then
                assigned+=1
                if state.arrived==true then
                    if not(owned.attackSent and owned.attackSent[uid])then sendAssignedAttack(model,owned,uid)end
                    if owned.attackSent and owned.attackSent[uid]then attacking[#attacking+1]=uid end
                else moving+=1 end
            end
        end
        owned.started=#attacking>0
        runtime.farm.alive=true;runtime.farm.health=hp;runtime.farm.attacking=#attacking
        runtime.farm.expected=expected;runtime.farm.equipped=equippedCount;runtime.farm.moving=moving
        runtime.farm.healthAge=now-owned.healthAt
        runtime.farm.stage=owned.started and "Attacking"or "Pets travelling"
        if equippedCount==0 then return false,"No equipped pets"end
        if equipmentChanged or assigned<expected then
            owned.missingAt=owned.missingAt or now
            if now-owned.missingAt>=2 then return false,equipmentChanged and "Equipped pets changed"or "Pet assignment interrupted"end
        else owned.missingAt=nil end
        if moving>0 and now-(owned.dispatchedAt or now)>=30 then return false,"Pet arrival timed out"end
        if #attacking==0 then
            if moving>0 or owned.missingAt and now-owned.missingAt<2 then return true end
            return false,"No pets attacking"
        end
        if runtime.farm.healthAge>=8 and moving==0 and now-(owned.lastAttackAt or owned.dispatchedAt or now)>=8 then
            if owned.nudged then return false,"Chest HP is not decreasing"end
            -- Only re-send to pets still assigned and arrived at THIS live chest.
            for _,uid in ipairs(attacking)do
                if not active or not farmActive()or target~=owned then return false,"Farm paused"end
                if not liveFarmCoin(model,owned.area,owned.chest)then return false,"Target ended"end
                fire("Farm Coin",owned.id,uid)
            end
            owned.nudged=true;owned.healthAt=now
            runtime.farm.nudges+=1;runtime.farm.stage="Reconfirming attack"
        end
        return true
    end
    local function farmStep(area, token,chestName,sendFirst,modelId)
        local L=api()
        if target and (target.area~=area or target.chest~=chestName)then releaseTarget()end
        local c,_,root=character()
        if not c or not ensureMap(area) or epoch~=token then return end
        local coins=workspace.__THINGS.Coins
        if target then
            local model=coins:FindFirstChild(target.id)
            if liveFarmCoin(model,area,chestName)and target.pos==model.POS then
                local healthy,reason=watchFarmTarget(model,target)
                if healthy then
                    if target.started then usePotions("farm");roamWhileFarming(model,token)end
                    return
                end
                farmRetry={id=model.Name,area=area,chest=chestName}
                nextFarmRetryAt=os.clock()+1.5
                runtime.farm.recoveries+=1;runtime.farm.lastRecovery=reason
                releaseTarget()
                runtime.farm.stage="Recovering: "..reason
                return
            end
            releaseTarget()
            runtime.farm.stage="Target ended"
        end
        if farmRetry and(farmRetry.area~=area or farmRetry.chest~=chestName
            or not liveFarmCoin(coins:FindFirstChild(farmRetry.id),area,chestName))then farmRetry=nil end
        if os.clock()<nextFarmRetryAt then return end
        local preferred=modelId or farmRetry and farmRetry.id
        local best,bestKey
        for _,model in ipairs(coins:GetChildren()) do
            local hp=model:GetAttribute("Health")
            local pos=model:FindFirstChild("POS")
            if model:GetAttribute("Area")==area and type(hp)=="number" and hp>0 and pos
                and (not preferred or model.Name==preferred)
                and (not chestName or model:GetAttribute("Name")==chestName)
                and not model:GetAttribute("IsFalling") and model:GetAttribute("HasLanded") then
                local key=(pos.Position-root.Position).Magnitude
                if options.PSXFarmTarget=="Highest HP" then key=-hp end
                if options.PSXFarmTarget=="Lowest HP" then key=hp end
                if not best or key<bestKey then best,bestKey=model,key end
            end
        end
        if not best then
            runtime.farm.alive=false;runtime.farm.attacking=0;runtime.farm.stage="Waiting for target"
            if chestName then report("Chest","Waiting for chest respawn: "..chestName);return end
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
        if not sendFirst then
            if not point then report("Movement","No clear ground around the target; waiting.");return end
            if not moveTo(point,token) or epoch~=token then return end
        end
        if not liveFarmCoin(best,area,chestName)then return end
        local ids={}
        for uid,on in pairs(equipped(save())) do if on then table.insert(ids,uid) end end
        if #ids==0 then report("Farm","Equip a pet first.");return end
        local states=nativePetStates()
        local id=best:GetAttribute("ID")
        usePotions("farm")
        if not active or epoch~=token or not farmActive()then return end
        if sendFirst and os.clock()<(ginger.retryAt or 0)then return end
        if sendFirst then ginger.retryAt=os.clock()+1.5 end
        local function joinPets()
            if not active or epoch~=token or not farmActive()or not liveFarmCoin(best,area,chestName)then return nil end
            if not sendFirst then return invoke("Join Coin",id,ids)end
            local ok,result=pcall(invoke,"Join Coin",id,ids)
            if ok then return result end
            report("Gingerbread",tostring(result));return nil
        end
        local approachedForSend=false
        local accepted=joinPets()
        local function anyAccepted(result)
            if type(result)=="table"then for _,on in pairs(result)do if on==true then return true end end end
            return false
        end
        if sendFirst and not anyAccepted(accepted)and active and epoch==token then
            ginger.stage="Approaching to send pets"
            approachedForSend=true
            if not point or not moveTo(point,token)or not active or epoch~=token or not farmActive()then return end
            ginger.stage="Retrying pet dispatch nearby"
            accepted=joinPets()
        end
        if not active or epoch~=token or not farmActive()or not liveFarmCoin(best,area,chestName)then
            local left={}
            if type(accepted)=="table" then for uid,on in pairs(accepted) do if on==true then table.insert(left,uid) end end end
            if #left>0 then pcall(invoke,"Leave Coin",id,left) end
            return
        end
        if type(accepted)~="table" then report("Farm","Join Coin returned no acceptance table.");return end
        local joined={}
        for uid,ok in pairs(accepted) do if ok==true then table.insert(joined,uid) end end
        if #joined==0 then report("Farm","The game refused this target.");return end
        if sendFirst then ginger.retryAt=nil;report("Gingerbread",nil)end
        target={id=id,pets=joined,area=area,pos=best.POS,chest=chestName,
            dispatchedAt=os.clock(),health=best:GetAttribute("Health"),healthAt=os.clock(),equippedIds={},attackSent={}}
        for _,uid in ipairs(ids)do target.equippedIds[uid]=true end
        runtime.farm.alive=true;runtime.farm.attacking=0;runtime.farm.stage="Pets travelling"
        farmRetry=nil
        if sendFirst then
            ginger.dispatched=(ginger.dispatched or 0)+1
            ginger.lastDispatch={id=id,area=area,at=os.clock(),distance=(root.Position-best.POS.Position).Magnitude,
                beforeApproach=not approachedForSend,brokenBefore=save().RebornGingerbreadChests or 0}
        end
        if chestName then report("Chest",nil)end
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
        local ownedTarget=target
        local function awaitPets()
        -- Let the pet travel before starting its attack, as the native caller does.
        local untilTime=os.clock()+12
        local arrived={}
        repeat
            if not active or epoch~=token or target~=ownedTarget or not liveFarmCoin(best,area,chestName)then break end
            for _,uid in ipairs(joined) do
                local pet=workspace.__THINGS.Pets:FindFirstChild(uid)
                if pet and not arrived[uid] then
                    if active and epoch==token and target==ownedTarget and liveFarmCoin(best,area,chestName)
                        and states[uid]and states[uid].farming==true and states[uid].target==best.POS
                        and states[uid].arrived==true and equipped(save())[uid]then
                        if not ownedTarget.attackSent[uid]then sendAssignedAttack(best,ownedTarget,uid)end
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
        if target==ownedTarget then
            target.started=next(arrived)~=nil;target.pending=false
            if not active or epoch~=token or not liveFarmCoin(best,area,chestName)then releaseTarget()end
        end
        report("Farm",nil)
        end
        if sendFirst then
            ownedTarget.pending=true
            ginger.stage="Pets dispatched; approaching chest"
            task.spawn(function()
                local ok,err=pcall(awaitPets)
                if not ok and target==ownedTarget then target.pending=false;report("Farm",tostring(err))end
            end)
            if point and active and epoch==token then moveTo(point,token)end
        else awaitPets()end
    end

    -- [PSX-GINGERBREAD] Live notices only; chat history is never a travel order.
    local function gingerWait()
        return math.max(0,math.max(session.gingerReadyAt or 0,runtime.relay and runtime.relay.chestReadyAt or 0)-os.time())
    end
    local function parseGingerNotice(message)
        local text=tostring(message):gsub("<[^>]*>","")
        text=text:gsub("&lt;","<"):gsub("&gt;",">"):gsub("&amp;","&")
        local area,world=text:match("^A Gingerbread Chest has spawned in (.-) %((.-)%)!$")
        if area then return area,world,text end
        return nil
    end
    local function enqueueGinger(area,world,id)
        if not active or not flags.PSXAutoGingerbreadChest then return false end
        local L=api()
        local dir=L.Directory.Areas[area]
        if not dir or not L.RebornLock.AreaOpen(area)or not L.WorldCmds.HasArea(area)
            or not L.WorldCmds.HasAccess(dir.world)then
            ginger.stage="Spawn zone unavailable: "..tostring(area);return false
        end
        if ginger.current and ginger.current.area==area then
            if id and not ginger.current.id then ginger.current.id=id end
            return false
        end
        for _,entry in ipairs(ginger.queue)do
            if entry.area==area then if id then entry.id=id end;return false end
        end
        local now=os.clock()
        if ginger.seen[area]and now-ginger.seen[area]<3 then return false end
        ginger.seen[area]=now
        ginger.queue[#ginger.queue+1]={area=area,world=dir.world,worldLabel=world,id=id,received=now}
        if #ginger.queue>5 then table.remove(ginger.queue,1)end
        ginger.lastNotice=area;ginger.stage="Spawn detected: "..area
        if not ginger.current and #ginger.queue==1 and gingerWait()==0 then
            epoch+=1
            local _,h,r=character()
            if h and r then h:MoveTo(r.Position)end
        end
        return true
    end
    local function disconnectGinger()
        for _,connection in ipairs(gingerConnections)do connection:Disconnect()end
        table.clear(gingerConnections)
    end
    local nativeCoins,nativeCoinsWorld
    local function nativeCoinRows()
        if context.coinRows then return context.coinRows()end
        local world=api().WorldCmds.Get()
        if nativeCoins and nativeCoinsWorld==world then return nativeCoins end
        nativeCoins=nil
        if type(getsenv)~="function"or not debug or type(debug.getupvalues)~="function"then return nil end
        local scripts=game.Players.LocalPlayer.PlayerScripts:FindFirstChild("Scripts")
        local group=scripts and scripts:FindFirstChild("Game")
        local scriptObject=group and group:FindFirstChild("Coins")
        if not scriptObject then return nil end
        local ok,env=pcall(getsenv,scriptObject)
        if not ok or type(env.UpdateCoin)~="function"then return nil end
        local folder=workspace.__THINGS:FindFirstChild("Coins")
        if not folder then return nil end
        local samples=folder:GetChildren()
        for _,value in ipairs(debug.getupvalues(env.UpdateCoin))do
            if type(value)=="table"then
                for i=1,math.min(8,#samples)do
                    local sample=samples[i]
                    local row=value[sample.Name]or value[sample:GetAttribute("ID")]
                    if type(row)=="table"and type(row.h)=="number"and row.n==sample:GetAttribute("Name")and row.a==sample:GetAttribute("Area")then
                        nativeCoins=value;nativeCoinsWorld=world;return value
                    end
                end
            end
        end
    end
    local function markGingerRemoved(id)
        local trip=ginger.current
        if not trip then return end
        local L=api()
        if L.WorldCmds.Get()~=trip.world or L.Variables and(L.Variables.LoadingWorld or L.Variables.Teleporting)then return end
        if trip.id and tostring(id)==tostring(trip.id)or trip.coinId and tostring(id)==tostring(trip.coinId)then trip.serverRemoved=true end
    end
    local function connectGinger()
        if #gingerConnections>0 then return end
        local function notice(message)
            local area,world=parseGingerNotice(message)
            if area then enqueueGinger(area,world)end
        end
        gingerConnections[#gingerConnections+1]=api().Network.Fired("Chat Msg"):Connect(notice)
        gingerConnections[#gingerConnections+1]=game:GetService("TextChatService").MessageReceived:Connect(function(message)
            if not message.TextSource then notice(message.Text)end
        end)
        gingerConnections[#gingerConnections+1]=api().Network.Fired("Add Coin"):Connect(function(id,row)
            if type(row)=="table"and row.n=="Gingerbread Chest"and type(row.a)=="string"then enqueueGinger(row.a,row.w,id)end
        end)
        gingerConnections[#gingerConnections+1]=api().Network.Fired("Remove Coin"):Connect(markGingerRemoved)
        local things=workspace:FindFirstChild("__THINGS")
        local coins=things and things:FindFirstChild("Coins")
        if coins then
            gingerConnections[#gingerConnections+1]=coins.ChildAdded:Connect(function(model)
                task.defer(function()
                    if active and flags.PSXAutoGingerbreadChest and model.Parent==coins
                        and model:GetAttribute("Name")=="Gingerbread Chest"and(model:GetAttribute("Health")or 0)>0 then
                        enqueueGinger(model:GetAttribute("Area"),nil,model.Name)
                    end
                end)
            end)
        end
        for _,model in ipairs(coins and coins:GetChildren()or{})do
            if model:GetAttribute("Name")=="Gingerbread Chest"and (model:GetAttribute("Health")or 0)>0 then
                enqueueGinger(model:GetAttribute("Area"),nil,model.Name)
            end
        end
        if not ginger.current and #ginger.queue==0 then ginger.stage="Waiting for a live spawn"end
    end
    local function finishGinger(reason)
        local finished=ginger.current
        if finished and finished.outcome=="finished"then
            session.gingerReadyAt=os.time()+360
            pcall(function()game:GetService("TeleportService"):SetTeleportSetting("DuyDuyPSXChestReadyAt",session.gingerReadyAt)end)
        end
        if target and target.chest=="Gingerbread Chest"then releaseTarget()end
        ginger.current=nil;ginger.stage=reason
        report("Gingerbread",nil)
        if finished and finished.relay and relayChestFinished then relayChestFinished(reason,finished)end
    end
    local function gingerStep(token)
        if not flags.PSXAutoGingerbreadChest and not(flags.PSXAutoHop and ginger.current and ginger.current.relay)then return false end
        local remaining=gingerWait()
        if remaining>0 and not ginger.current then ginger.stage="Chest cooldown: "..math.ceil(remaining).."s | Queued: "..#ginger.queue;return false end
        if not ginger.current then
            while #ginger.queue>0 do
                local candidate=table.remove(ginger.queue,1)
                if os.clock()-candidate.received<600 then candidate.received=os.clock();ginger.current=candidate;break end
            end
            if not ginger.current then return false end
            releaseTarget()
        end
        local trip=ginger.current
        local L=api()
        if not L.WorldCmds.HasArea(trip.area)then finishGinger("Spawn zone locked");return false end
        runtime.area=trip.area
        if L.WorldCmds.Get()~=trip.world then trip.mapped=false end
        if not trip.mapped then
            if os.clock()-trip.received>90 then finishGinger("Travel expired; waiting for next spawn");return false end
            ginger.stage="Teleporting to "..trip.area
            -- Native zone menu first, even when subsequent movement uses Walk.
            if not nativeTeleport(trip.area,true)or not active or epoch~=token then return true end
            trip.mapped=true;trip.arrivalAt=os.clock()
        end
        if L.WorldCmds.Get()~=trip.world or L.WorldCmds.HasLoaded and not L.WorldCmds.HasLoaded()
            or L.Variables and(L.Variables.LoadingWorld or L.Variables.Teleporting)then
            trip.dataReady=false;ginger.stage="Waiting for destination data";return true
        end
        if not trip.dataReady then trip.dataReady=true;trip.arrivalAt=os.clock()end
        if ginger.lastAttackTarget and tostring(ginger.lastAttackTarget)==tostring(trip.coinId or trip.id)
            and(ginger.lastAttackAt or 0)>=trip.received then trip.attacked=true end
        if trip.attacked and not trip.progressSaved and relayChestProgress then relayChestProgress(trip);trip.progressSaved=true end
        local things=workspace:FindFirstChild("__THINGS")
        local folder=things and things:FindFirstChild("Coins")
        if not folder then ginger.stage="Waiting for breakable data";return true end
        local rows=nativeCoinRows()
        local row=rows and trip.id and(rows[trip.id]or rows[tonumber(trip.id)])
        if rows and not trip.id then
            for id,value in pairs(rows)do
                if type(value)=="table"and value.n=="Gingerbread Chest"and value.a==trip.area and type(value.h)=="number"and value.h>0 then
                    trip.id=tostring(id);row=value;break
                end
            end
        end
        local nativeAlive=type(row)=="table"and row.n=="Gingerbread Chest"and row.a==trip.area and type(row.h)=="number"and row.h>0
        local model=trip.id and folder:FindFirstChild(trip.id)
        local deadModel=model and type(model:GetAttribute("Health"))=="number"and model:GetAttribute("Health")<=0
        if model and(model:GetAttribute("Name")~="Gingerbread Chest"
            or model:GetAttribute("Area")~=trip.area or(model:GetAttribute("Health")or 0)<=0)then model=nil end
        if not trip.id then
            for _,entry in ipairs(folder:GetChildren())do
                if entry:GetAttribute("Name")=="Gingerbread Chest"and entry:GetAttribute("Area")==trip.area
                    and(entry:GetAttribute("Health")or 0)>0 then model=entry;trip.id=entry.Name;break end
            end
        end
        if nativeAlive or model then
            trip.liveSeen=true
            if not trip.seenSaved and relayChestProgress then relayChestProgress(trip);trip.seenSaved=true end
        end
        if not model then
            local confirmed=trip.serverRemoved or not nativeAlive and(deadModel or rows~=nil)
            if confirmed and(trip.found or trip.liveSeen or os.clock()-(trip.arrivalAt or os.clock())>15)then
                trip.outcome=(trip.attacked or trip.found or trip.liveSeen)and "finished"or "missing"
                finishGinger("Chest gone; resuming previous tasks");return false
            end
            ginger.stage=nativeAlive and "Chest alive; waiting for its model"or "Verifying chest data";return true
        end
        trip.found=true;trip.coinId=model:GetAttribute("ID")or model.Name
        if not active or epoch~=token then return true end
        farmStep(trip.area,token,"Gingerbread Chest",true,trip.id)
        if target and target.chest=="Gingerbread Chest"then
            ginger.stage=target.started and "Attacking Gingerbread Chest"or "Pets travelling to chest"
        end
        return true
    end

    -- ==================== PSX EGGS / PER-ZONE QUOTA ====================
    local function eggChoice(area)
        local L=api()
        if flags.PSXAutoHatchSelected then
            local dir=L.Directory.Eggs[options.PSXHatchEgg]
            if dir and L.RebornLock.EggBuyable(options.PSXHatchEgg)then return options.PSXHatchEgg,dir end
            return
        end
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
    -- [PSX-HATCH-TICKET] Native v24 purchase protocol and entitlement-aware batches.
    local hatchClock=session.hatchClock or {nextAt=0}
    session.hatchClock=hatchClock
    runtime.hatch=runtime.hatch or {attempts=0,accepted=0,rejected=0}
    local function hatchAreaFor(area)
        local L=api()
        local world=L.Directory.Areas[area].world
        if world=="Fantasy"then return "Fantasy Shop"end
        if world=="Spawn"and L.Directory.Areas.Shop and L.WorldCmds.HasArea("Shop")then return "Shop"end
        if world=="Tech"and L.Directory.Areas["Tech Shop"]and L.WorldCmds.HasArea("Tech Shop")then return "Tech Shop"end
        return area
    end
    local function hatchCapabilities()
        local L=api()
        local function owns(name)
            local pass=L.Directory.Gamepasses[name]
            return pass~=nil and L.Gamepasses.Owns(pass.ID)==true
        end
        local caps={triple=owns("Triple Egg Open"),skip=owns("Skip Egg Open")}
        runtime.hatch.triple,runtime.hatch.skip=caps.triple,caps.skip
        return caps
    end
    local function hatchReady()
        local L=api()
        return os.clock()>=(hatchClock.nextAt or 0)and (L.Variables.OpeningEgg or 0)<=0
            and not L.Variables.AutoHatchEnabled
    end
    local function hatchBatch(remaining,free,affordable,strictQuota)
        local caps=hatchCapabilities()
        if remaining<=0 then return 0 end
        if caps.triple and(not strictQuota or remaining>=3)and free>=3 and (affordable or math.huge)>=3 then return 3 end
        return 1
    end
    local function submitHatch(egg,batch,kind,token)
        if not active or token~=nil and epoch~=token or not hatchReady()
            or kind=="Index"and not flags.PSXAutoIndex or kind=="Hatch"and not hatchActive()then
            pendingHatch=nil;session.pendingHatch=nil
            return false
        end
        local started=os.clock()
        local caps=hatchCapabilities() -- Recheck immediately before the request.
        if batch==3 and not caps.triple then
            pendingHatch=nil;session.pendingHatch=nil
            report(kind,"Triple Egg Open is no longer available; retrying single hatch.")
            return false
        end
        runtime.hatch.attempts+=1
        runtime.hatch.batch=batch;runtime.hatch.lastTicketAt=started
        hatchClock.nextAt=started+math.max(.75,hatchClock.interval or .75)
        local ok,message=invoke("Egg Ticket",egg,batch==3,false)
        if ok==false then
            pendingHatch=nil;session.pendingHatch=nil
            runtime.hatch.rejected+=1
            hatchClock.backoff=math.min(5,math.max(.75,(hatchClock.backoff or .5)*1.5))
            local reason=tostring(message or ""):lower()
            if reason:find("quick",1,true)or reason:find("fast",1,true)then
                hatchClock.interval=math.min(5,math.max(.75,hatchClock.interval or .75)*1.35)
            end
            hatchClock.nextAt=os.clock()+math.max(hatchClock.backoff,hatchClock.interval or .75)
            report(kind,message or "Egg ticket refused.")
        elseif ok==true then
            runtime.hatch.accepted+=1;hatchClock.backoff=nil
            -- Hiding presentation must not reset a server-learned interval.
            hatchClock.nextAt=math.max(hatchClock.nextAt,started+(hatchClock.interval or .75))
            report(kind,nil)
        end
        -- nil/thrown responses keep the pending inventory snapshot: never duplicate.
        return ok,message
    end
    local function verifyHatch()
        if not pendingHatch then return false end
        local request=pendingHatch
        local data=save()
        local count=0
        for _,pet in ipairs(data.Pets) do
            if not request.before[pet.uid] then
                count+=1
                if request.index then
                    indexState.owned[pet.uid]=true
                    local variant=pet.dm and 4 or pet.r and 3 or pet.g and 2 or 1
                    local key=tostring(pet.id).."-"..variant
                    if request.missing[key] and not indexState.keep[key] then indexState.keep[key]=pet.uid end
                end
            end
        end
        local opened=request.index and ((data.EggsOpened or {})[request.egg] or 0)-(request.opened or 0) or 0
        -- EggsOpened may replicate before Pets. Keep the UID snapshot alive
        -- until the actual inventory arrives, otherwise late pets lose ownership.
        if count>=(request.expected or 1) then
            if (api().Variables.OpeningEgg or 0)>0 then return true end
            if request.index then
                indexState.nextAttempt=os.clock()
            else
                session.hatches[request.key]=(session.hatches[request.key] or 0)+count
            end
            pendingHatch=nil
            session.pendingHatch=nil
            if not request.index and hatchActive()then invoke("Equip Best Pets") end
            report("Hatch",nil)
            return false
        end
        -- Inventory replication is expected between every batch, not a warning.
        -- Keep the pending guard active; only diagnose a genuinely slow result.
        if os.clock()-request.at<10 then return true end
        report("Hatch",opened>0 and "Egg opened; waiting for pet inventory confirmation. Check native Auto Delete if this persists."
            or "Waiting for inventory confirmation; no additional egg request will be sent.")
        return true
    end
    local function hatchStep(area,token)
        local L=api()
        if verifyHatch() then return true end
        if not hatchReady()then return true end
        local data=save()
        local manual=flags.PSXAutoHatchSelected==true
        local key=manual and "egg:"..options.PSXHatchEgg or area
        local completed=session.hatches[key] or 0
        if not manual and completed>=options.PSXEggQuota then
            session.hatchCycle=nil
            report("Hatch",nil)
            return false
        end
        local id,dir=eggChoice(area)
        if not id then report("Hatch","Selected egg group is unavailable in "..area);return false end
        local free=(data.MaxSlots or 0)-#data.Pets
        local batch=hatchBatch(manual and math.huge or options.PSXEggQuota-completed,free,nil,not manual)
        if free<1 then report("Hatch","Pet inventory is full.");return false end
        local remaining=manual and 3 or options.PSXEggQuota-completed
        -- Recheck the WHOLE outstanding quota every time. An old cycle must not
        -- bypass this when quota changes or coins were spent elsewhere.
        session.hatchCycle=nil
        local required=dir.cost*(manual and batch or remaining)
        if (data[dir.currency] or 0)<required then
            report("Hatch",("%d/%d pets in %s. Farming until %s %s is available."):format(completed,options.PSXEggQuota,area,tostring(required),dir.currency))
            return false
        end
        local unlockArea=eggArea(id,dir)or area
        local hatchArea=hatchAreaFor(unlockArea)
        if not ensureMap(hatchArea) or epoch~=token then return true end
        local model
        for _,egg in ipairs(L.WorldCmds.GetAllEggs()) do if egg:GetAttribute("ID")==id then model=egg;break end end
        local center=model and model:FindFirstChild("Center")
        if not center then report("Hatch","Waiting for the egg model to load.");return false end
        releaseTarget()
        local walkToEgg=hatchArea=="Fantasy Shop" and not L.WorldCmds.HasTeleport("Fantasy Shop")
        if not approachObject(model,token,12,walkToEgg)or epoch~=token then return true end
        -- Travel can yield: do not purchase if the full remaining budget was
        -- spent during the trip or a newer area was unlocked in the meantime.
        data=save()
        if not manual and selectedFarmArea()~=area or (data[dir.currency] or 0)<required then return false end
        free=(data.MaxSlots or 0)-#data.Pets
        if free<1 then return false end
        batch=hatchBatch(remaining,free,math.floor((data[dir.currency]or 0)/dir.cost),not manual)
        if not hatchReady()then return true end
        local before={};for _,pet in ipairs(data.Pets) do before[pet.uid]=true end
        pendingHatch={before=before,key=key,egg=id,expected=batch,at=os.clock()}
        session.pendingHatch=pendingHatch
        usePotions("hatch")
        submitHatch(id,batch,"Hatch",token)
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
        -- Index owns its hatch results and reserves Gold ingredients; the old
        -- full-inventory worker must not delete these while a trip is yielding.
        if flags.PSXAutoIndex or indexState.pendingConvert then return false end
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

    -- ==================== PSX AUTO INDEX ====================
    -- One scheduler owns travel, hatch, conversion and result cleanup. Collection
    -- keys are the same id-1/id-2/id-3 used by the native Collection GUI.
    local indexStep,scanIndexInventory
    do
        local catalog
        local minIndexChancePercent=0.15
        local hiddenRarity={Legendary=true,Mythical=true,Secret=true,Event=true,Exclusive=true}
        local function collection(data)
            local result={}
            for _,key in ipairs(data.Collection or {})do result[key]=true end
            for _,pet in ipairs(data.Pets or{})do
                if not pet.dm and(pet.hc==true)==(api().Shared.IsHardcore==true)then
                    local variant=pet.r and 3 or pet.g and 2 or 1
                    result[tostring(pet.id).."-"..variant]=true
                end
            end
            return result
        end
        scanIndexInventory=function(reset)
            local data=save()
            if not data then return false end
            if reset then indexState.owned={};indexState.keep={};indexState.baseline={}end
            indexState.baseline=indexState.baseline or{}
            for _,pet in ipairs(data.Pets or{})do
                if not indexState.owned[pet.uid]then indexState.baseline[pet.uid]=true end
            end
            indexState.scanned=true
            return true
        end
        local function buildCatalog()
            if catalog then return catalog end
            local L=api()
            local collectable={}
            for _,row in ipairs(L.Shared.GetAllCollectablePets())do
                if not row.isDarkMatter then
                    local variant=row.isGolden and 2 or row.isRainbow and 3 or 1
                    collectable[tostring(row.petId).."-"..variant]=true
                end
            end
            catalog={}
            for id,dir in pairs(L.Directory.Eggs)do
                local resolved=eggArea(id,dir)
                local area=resolved and L.Directory.Areas[resolved]
                local gold=L.Directory.Eggs["Golden "..id]
                if not dir.isGolden and dir.hatchable and not dir.disabled and area
                    and type(dir.drops)=="table" and type(dir.cost)=="number" and dir.cost>0
                    and dir.currency~="Robux" and gold and gold.isGolden and gold.hatchable and not gold.disabled then
                    local total=0
                    for _,drop in ipairs(dir.drops)do total+=tonumber(drop[2])or 0 end
                    local pets={}
                    for _,drop in ipairs(dir.drops)do
                        local petId=tostring(drop[1])
                        local pet=L.Directory.Pets[petId]
                        -- Keep native hidden-drop/rarity exclusions and only target
                        -- pets whose egg chance is at least 0.15%, for all variants.
                        if pet and not pet.huge and not pet.titanic and not pet.isGift and not pet.isPremium
                            and not hiddenRarity[pet.rarity] and not drop[3] and total>0
                            and (tonumber(drop[2])or 0)/total*100>=minIndexChancePercent
                            and collectable[petId.."-1"] and collectable[petId.."-2"] and collectable[petId.."-3"] then
                            pets[#pets+1]=petId
                        end
                    end
                    if #pets>0 then
                        table.sort(pets)
                        catalog[#catalog+1]={id=id,gold="Golden "..id,area=resolved,pets=pets,
                            order=(L.Directory.Worlds[area.world]or {}).worldOrder or 0,cost=dir.cost}
                    end
                end
            end
            table.sort(catalog,function(a,b)
                if a.order~=b.order then return a.order<b.order end
                if a.cost~=b.cost then return a.cost<b.cost end
                return a.id<b.id
            end)
            return catalog
        end
        local function available(group)
            local L=api()
            local dir=L.Directory.Eggs[group.id]
            return L.WorldCmds.HasArea(group.area) and L.WorldCmds.HasAccess(L.Directory.Areas[group.area].world)
                and L.RebornLock.EggBuyable(group.id) and L.RebornLock.EggBuyable(group.gold)
                and type(save()[dir.currency])=="number"
        end
        local function plan(data)
            local seen=collection(data)
            local function inspect(group)
                local missing,counts={}, {0,0,0}
                for _,id in ipairs(group.pets)do
                    for variant=1,3 do
                        local key=id.."-"..variant
                        if not seen[key]then missing[key]=true;counts[variant]+=1 end
                    end
                end
                if counts[1]+counts[2]+counts[3]==0 then return end
                local variant=counts[1]>0 and 1 or counts[2]>0 and 2 or 3
                return {group=group,variant=variant,egg=variant==1 and group.id or group.gold,
                    missing=missing,counts=counts,seen=seen}
            end
            -- Finish this whole egg family before considering the next one.
            for _,group in ipairs(buildCatalog())do
                if group.id==indexState.group and available(group)then
                    local current=inspect(group)
                    if current then return current end
                end
            end
            for _,group in ipairs(buildCatalog())do
                if available(group)then
                    local current=inspect(group)
                    if current then return current end
                end
            end
        end
        local function usable(pet,data)
            return not pet.l and not pet.sh and not pet.dm
                and not equipped(data)[pet.uid] and not (data.HardcorePetsEquipped or {})[pet.uid]
                and (pet.hc==true)==(api().Shared.IsHardcore==true)
        end
        local function ingredients(data,current)
            local rows={}
            for _,id in ipairs(current.group.pets)do
                if current.missing[id.."-3"]then rows[id]={}end
            end
            for _,pet in ipairs(data.Pets)do
                local row=rows[tostring(pet.id)]
                if row and(indexState.owned[pet.uid]or indexState.baseline and indexState.baseline[pet.uid])and pet.g and not pet.r and usable(pet,data)then
                    row[#row+1]=pet.uid
                end
            end
            for id,row in pairs(rows)do
                local keep=indexState.keep[id.."-2"]
                local position=keep and table.find(row,keep)
                if position and position>1 then row[1],row[position]=row[position],row[1]end
            end
            return rows
        end
        local function clean(data,current)
            if pendingHatch or pendingDelete or indexState.pendingConvert or deletionTransactionBusy()
                or os.clock()<nextDeleteAttempt then return false end
            local seen=collection(data)
            local gold=ingredients(data,current)
            local reserve={}
            for _,rows in pairs(gold)do
                for i=1,math.min(6,#rows)do reserve[rows[i]]=true end
            end
            local ids={}
            local alive={}
            for _,pet in ipairs(data.Pets)do alive[pet.uid]=true end
            for key,uid in pairs(indexState.keep)do
                if not alive[uid]then indexState.keep[key]=nil end
            end
            for uid in pairs(indexState.owned)do if not alive[uid]then indexState.owned[uid]=nil end end
            for _,pet in ipairs(data.Pets)do
                local variant=pet.dm and 4 or pet.r and 3 or pet.g and 2 or 1
                local key=tostring(pet.id).."-"..variant
                local dir=api().Directory.Pets[pet.id]
                if indexState.owned[pet.uid]and not(indexState.baseline and indexState.baseline[pet.uid])and usable(pet,data) and dir and not dir.huge and not dir.titanic
                    and not dir.isGift and not dir.isPremium and not hiddenRarity[dir.rarity]
                    and seen[key] and not reserve[pet.uid] and indexState.keep[key]~=pet.uid then
                    ids[#ids+1]=pet.uid
                    if #ids>=math.min(30,#data.Pets-1)then break end
                end
            end
            if #ids==0 or #data.Pets<=1 then return false end
            local request={ids={},index=true}
            for _,uid in ipairs(ids)do request.ids[uid]=true end
            pendingDelete=request;session.pendingDelete=request
            nextDeleteAttempt=os.clock()+2
            local ok,message=invoke("Delete Several Pets",ids)
            if ok==false and pendingDelete==request then
                pendingDelete=nil;session.pendingDelete=nil;report("Index",message or "Index cleanup refused.")
            end
            return true
        end
        local function confirmConversion()
            local request=indexState.pendingConvert
            if not request then return false end
            local data=save()
            local remaining=0
            for _,pet in ipairs(data.Pets)do
                if request.ids[pet.uid]then remaining+=1 end
                if not request.before[pet.uid] and tostring(pet.id)==request.pet and pet.r and not pet.dm then
                    indexState.owned[pet.uid]=true
                    indexState.keep[request.pet.."-3"]=indexState.keep[request.pet.."-3"]or pet.uid
                end
            end
            local recorded=collection(data)[request.pet.."-3"]
            if remaining==0 and (recorded or request.rejected and os.clock()-request.at>1)then
                indexState.pendingConvert=nil
                indexState.nextAttempt=os.clock()+1
                runtime.index.stage="Check Rainbow result"
                return false
            end
            if remaining==5 and request.rejected and os.clock()-request.at>3 then
                indexState.pendingConvert=nil;indexState.nextAttempt=os.clock()+10
                report("Index",request.message or "Rainbow conversion refused; ingredients retained.")
                return false
            end
            runtime.index.stage="Waiting for Rainbow inventory confirmation"
            if os.clock()-request.at>30 then report("Index","Rainbow result is not confirmed; no repeat conversion sent.")end
            return true
        end
        local function indexHatchArea(area)
            return hatchAreaFor(area)
        end
        local function moveToEgg(current,token)
            local L=api()
            local area=indexHatchArea(current.group.area)
            releaseTarget()
            if not ensureMap(area)or not active or epoch~=token or not flags.PSXAutoIndex then return false end
            local model
            for _,egg in ipairs(L.WorldCmds.GetAllEggs())do if egg:GetAttribute("ID")==current.egg then model=egg;break end end
            local center=model and model:FindFirstChild("Center")
            if not center or model:GetAttribute("Unlocked")==false then report("Index","Waiting for egg: "..current.egg);return false end
            local _,_,root=character()
            if not root then return false end
            if (root.Position-center.Position).Magnitude<=12 then return true end
            local forceWalk=area=="Fantasy Shop"and not L.WorldCmds.HasTeleport(area)
            return approachObject(model,token,12,forceWalk)and active and epoch==token
                and flags.PSXAutoIndex and (root.Position-center.Position).Magnitude<=15
        end
        local function convert(current,petId,ids,token)
            local L=api()
            local rows=L.RebornBalance.MachineRows(L.Shared.RainbowMachineOdds,L.Shared.IsHardcore==true)
            local cost=rows[5]and rows[5].cost
            if not cost or (save().Diamonds or 0)<cost then
                report("Index","Need "..tostring(cost or "unknown").." Diamonds for Rainbow.");return false
            end
            if not L.WorldCmds.HasArea("Mine")then report("Index","Unlock Mine for Rainbow Machine.");return false end
            releaseTarget()
            if not ensureMap("Mine")or not active or epoch~=token or not flags.PSXAutoIndex then return true end
            local map=workspace:FindFirstChild("__MAP")
            local interactive=map and map:FindFirstChild("Interactive")
            local machine=interactive and interactive:FindFirstChild("Rainbow Machine")
            local pad=machine and machine:FindFirstChild("Pad")
            local _,_,root=character()
            if not pad or not root then report("Index","Waiting for Rainbow Machine.");return true end
            if (root.Position-pad.Position).Magnitude>12 then
                local ray=RaycastParams.new();ray.FilterType=Enum.RaycastFilterType.Exclude
                ray.FilterDescendantsInstances={game.Players.LocalPlayer.Character,machine}
                local point=pad.CFrame:PointToWorldSpace(Vector3.new(0,0,9))
                local ground=workspace:Raycast(point+Vector3.new(0,15,0),Vector3.new(0,-45,0),ray)
                if not ground or not moveTo(ground.Position,token)then return true end
            end
            if not active or epoch~=token or not flags.PSXAutoIndex or (root.Position-pad.Position).Magnitude>15 then return true end
            local data=save()
            local now=plan(data)
            local ready=now and ingredients(data,now)[petId]
            if not now or not now.missing[petId.."-3"]or not ready or #ready<5 or deletionTransactionBusy()
                or (data.Diamonds or 0)<cost then return true end
            -- Rebuild the five UIDs after travel; never reuse a stale snapshot.
            local selected,before,selectedSet={},{},{}
            for i=1,5 do selected[i]=ready[i];selectedSet[ready[i]]=true end
            for _,pet in ipairs(data.Pets)do before[pet.uid]=true end
            indexState.pendingConvert={ids=selectedSet,before=before,pet=petId,at=os.clock()}
            runtime.index.stage="Convert 5 Gold"
            local request=indexState.pendingConvert
            local ok,message=invoke("Use Rainbow Machine",selected)
            request.rejected=ok==false;request.message=message
            return true
        end
        function runtime.IndexPreview()
            local current=plan(save())
            if not current then return {complete=true}end
            return {egg=current.group.id,hatch=current.egg,variant=current.variant,missing=current.counts,
                gold=ingredients(save(),current),destination=indexHatchArea(current.group.area)}
        end
        indexStep=function(token)
            runtime.index=runtime.index or {}
            if confirmConversion()then return true end
            if not flags.PSXAutoIndex then return false end
            if not indexState.scanned and not scanIndexInventory(false)then return true end
            if not hatchReady()then return true end
            if os.clock()<(indexState.nextAttempt or 0)then return runtime.index.complete~=true end
            local data=save()
            local current=plan(data)
            if not current then
                if clean(data,{group={pets={}},missing={}})then return true end
                runtime.index={stage="Complete for unlocked egg groups",complete=true}
                report("Index",nil)
                indexState.nextAttempt=os.clock()+5
                return false
            end
            if indexState.group~=current.group.id then indexState.machineBatch=nil end
            indexState.group=current.group.id
            runtime.index={egg=current.group.id,hatch=current.egg,variant=current.variant,missing=current.counts,
                destination=indexHatchArea(current.group.area),
                stage=current.variant==1 and "Normal"or current.variant==2 and "Gold"or "Collect Gold for Rainbow"}
            if clean(data,current)then return true end
            if pendingDelete or pendingHatch then return true end
            local free=(data.MaxSlots or 0)-#data.Pets
            if current.variant==3 then
                local ready=ingredients(data,current)
                local allReady=true
                local first
                for _,id in ipairs(current.group.pets)do
                    local row=ready[id]
                    if row then
                        if #row<5 then allReady=false elseif not first then first=id end
                    end
                end
                -- Fill the egg family before travelling to the machine. If the
                -- bag fills, convert a ready set first to recover four slots.
                if first and (allReady or free<1 or indexState.machineBatch)then
                    indexState.machineBatch=true
                    return convert(current,first,ready[first],token)
                end
                indexState.machineBatch=nil
            end
            if free<1 then report("Index","Inventory full: keep Index ingredients and unlock/equip protection.");return true end
            local L=api()
            local dir=L.Directory.Eggs[current.egg]
            for _,petId in ipairs(current.group.pets)do
                local rarity=L.Directory.Pets[petId].rarity
                if data.AutoDelete and data.AutoDelete[rarity]then
                    report("Index","Disable native Auto Delete for "..rarity.." before collecting Index pets.")
                    return true
                end
            end
            local gameScripts=game.Players.LocalPlayer.PlayerScripts:FindFirstChild("Scripts")
            local native=gameScripts and gameScripts:FindFirstChild("Game")
            native=native and native:FindFirstChild("Eggs")
            local env=native and getsenv(native)
            local price=env and type(env.GetEggCost)=="function"and env.GetEggCost(dir)or dir.cost
            if type(price)~="number"or price<=0 then report("Index","Egg price unavailable.");return true end
            if (data[dir.currency]or 0)<price then
                runtime.index.stage="Farm currency: "..dir.currency
                report("Index","Need "..tostring(price).." "..dir.currency.." for "..current.egg)
                -- Farm the best unlocked area using this egg's actual currency.
                local best,order
                for name,area in pairs(L.Directory.Areas)do
                    local world=L.Directory.Worlds[area.world]
                    if world and world.mainCurrency==dir.currency and not area.isShop and area.mult~=0
                        and L.WorldCmds.HasArea(name)and L.RebornLock.AreaOpen(name)then
                        local rank=area.id or 0
                        if not best or rank>order then best=name;order=rank end
                    end
                end
                if flags.PSXFarm and best then farmStep(best,token)end
                return true
            end
            if not moveToEgg(current,token)then return true end
            data=save()
            local fresh=plan(data)
            if not fresh or fresh.group.id~=current.group.id or fresh.egg~=current.egg then return true end
            current=fresh
            if not active or epoch~=token or not flags.PSXAutoIndex or pendingDelete or pendingHatch
                or deletionTransactionBusy()or (data[dir.currency]or 0)<price or #data.Pets>=(data.MaxSlots or 0)then return true end
            local needed=math.huge
            if current.variant==3 then
                needed=0
                for _,row in pairs(ingredients(data,current))do needed+=math.max(0,5-#row)end
            end
            local batch=hatchBatch(needed,(data.MaxSlots or 0)-#data.Pets,
                math.floor((data[dir.currency]or 0)/price))
            if batch<1 then report("Index","Gold ingredients ready; waiting for conversion.");return true end
            if not hatchReady()or(data[dir.currency]or 0)<price*batch then return true end
            local before={};for _,pet in ipairs(data.Pets)do before[pet.uid]=true end
            pendingHatch={index=true,before=before,egg=current.egg,expected=batch,at=os.clock(),
                opened=(data.EggsOpened or {})[current.egg]or 0,missing=current.missing}
            session.pendingHatch=pendingHatch
            usePotions("hatch")
            submitHatch(current.egg,batch,"Index",token)
            return true
        end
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
        if pendingDelete then return end
        if flags.PSXAutoHop and relayStep and relayStep(epoch)then return end
        if gingerStep(epoch)then return end
        if flags.PSXAutoIndex or indexState.pendingConvert then
            if indexStep(epoch)then return end
            -- Auto Hatch's per-zone quota is independent of Index; it must not
            -- hatch completed families or change the Index trip's destination.
        end
        if upgradeStep(epoch)then return end
        if flags.PSXAutoFarmChest then
            local choice=chestChoices[options.PSXChestSelection]
            runtime.area=choice.area
            if not L.WorldCmds.HasArea(choice.area)then report("Chest","Unlock area first: "..choice.area);return end
            farmStep(choice.area,epoch,choice.coin)
            return
        end
        local area=selectedFarmArea()
        runtime.area=area
        if not area then return end
        local token=epoch
        if pendingArea then
            openZoneStep(area,token)
            if flags.PSXFarm then farmStep(selectedFarmArea()or area,token)end
            return
        end
        if hatchActive()and not flags.PSXAutoIndex and hatchStep(area,token)then return end
        if flags.PSXAutoOpenZone and openZoneStep(area,token) then
            if flags.PSXFarm then farmStep(area,token) end
            return
        end
        if flags.PSXFarm then farmStep(area,token) end
    end
    -- [PSX-RANK-REWARD] Passive claim only: never owns movement or farm state.
    local rankReward=session.rankReward or {nextAt=0,claims=0}
    session.rankReward=rankReward
    runtime.rankReward=rankReward
    local function rankRewardStep()
        local now=os.clock()
        if not active or now<(rankReward.nextAt or 0)then return end
        rankReward.nextAt=now+5
        local L=api()
        if not L.Loaded or runtime.hopping or not L.WorldCmds.CanDoAction()then
            rankReward.status="Waiting for game readiness";return
        end
        local data=L.Save.Get()
        if not active or not data then return end
        local rank=L.Directory.Ranks[data.Rank]
        if not rank or type(rank.rewards)~="table"or #rank.rewards==0 then
            rankReward.status="No rewards for current rank";rankReward.nextAt=now+30;return
        end
        local timer=data.RankTimer
        local cooldown=rank.rewardCooldown
        if type(timer)~="number"or type(cooldown)~="number"or cooldown<0 then
            rankReward.status="Waiting for rank data";return
        end
        local pending=rankReward.pending
        if pending then
            if timer>pending.timer then
                rankReward.claims=(rankReward.claims or 0)+1
                rankReward.pending=nil;rankReward.status="Rank reward confirmed"
            elseif now-pending.at<10 then
                rankReward.status="Confirming rank reward";return
            else
                rankReward.pending=nil;rankReward.nextAt=now+30
                rankReward.status="Rank reward unconfirmed; retry later";return
            end
        end
        if not rankReward.serverTime or now-(rankReward.syncedAt or 0)>=300 then
            local stamp=invoke("Get OSTime")
            if not active then return end
            assert(type(stamp)=="number"and stamp==stamp,"Rank reward server clock unavailable")
            rankReward.serverTime=stamp;rankReward.syncedAt=os.clock()
        end
        local serverNow=rankReward.serverTime+os.clock()-rankReward.syncedAt
        local remaining=timer+cooldown-serverNow
        if remaining>0 then
            rankReward.remaining=remaining
            rankReward.status="Rank reward cooldown"
            return
        end
        if not active or runtime.hopping or not L.WorldCmds.CanDoAction()then return end
        rankReward.remaining=0
        rankReward.pending={timer=timer,at=os.clock()}
        rankReward.status="Claiming rank reward"
        local accepted,reason=invoke("Redeem Rank Rewards")
        if not active then return end
        if not accepted then
            rankReward.pending=nil;rankReward.nextAt=os.clock()+30
            rankReward.status="Rank reward rejected: "..tostring(reason or "not ready")
        end
    end
    -- [PSX-RANK-REWARD-END]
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
                if flags.PSXAutoHop or farmActive() or flags.PSXAutoGingerbreadChest or flags.PSXAutoIndex or indexState.pendingConvert or flags.PSXAutoOpenZone or hatchActive()or flags.PSXAutoDelete or flags.PSXAutoUpgrades or pendingHatch or pendingDelete or pendingArea then
                    local ok,problem=pcall(step)
                    report("Worker",not ok and tostring(problem) or nil)
                end
                local fastPoll=pendingHatch or runtime.hatch.lastTicketAt
                    and os.clock()-runtime.hatch.lastTicketAt<15 and(flags.PSXAutoIndex or hatchActive())
                task.wait(fastPoll and .05 or target and target.roaming and .15 or .5)
            end
        end)
    end
    function features.Stop()
        active=false
        if rankRewardWorker then pcall(task.cancel,rankRewardWorker);rankRewardWorker=nil end
        epoch+=1
        if stopRelay then stopRelay(true)end
        disconnectGinger();table.clear(ginger.queue);ginger.current=nil;ginger.stage="Off"
        for _,connection in ipairs(hopConnections)do connection:Disconnect()end
        table.clear(hopConnections)
        if restoreWorldRequest then restoreWorldRequest()end
        if clearanceProbe then clearanceProbe:Destroy();clearanceProbe=nil end
        local _,h,r=character()
        if h and r then h:MoveTo(r.Position)end
        for id in pairs(flags) do flags[id]=false end
        task.spawn(releaseTarget)
    end
    runtime.Stop=features.Stop
    -- [PSX-SERVER-HOP] Buttons choose public instances without replaying game actions.
    local hopConfigReader
    function features.SetHopConfigReader(reader)hopConfigReader=reader end
    local function hopServer(order,preview)
        local function reject(message)report("Server",message);return false,message end
        if flags.PSXAutoHop then return reject("Turn off Auto Hop Chest before a manual server hop")end
        if runtime.hopping then return reject("A server hop is already pending")end
        runtime.hopping=true
        local attempt={}
        runtime.hopAttempt=attempt
        local failed
        local function release(message)
            if failed then
                failed:Disconnect()
                local index=table.find(hopConnections,failed)
                if index then table.remove(hopConnections,index)end
                failed=nil
            end
            if runtime.hopAttempt~=attempt then return end
            runtime.hopping=false;runtime.hopAttempt=nil
            if message then report("Server",message)end
        end
        local http=game:GetService("HttpService")
        local ok,data=pcall(function()
            local rows={};local cursor
            for _=1,3 do
                local url=("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=%s&limit=100&excludeFullGames=true"):format(game.PlaceId,order)
                if cursor then url..="&cursor="..http:UrlEncode(cursor)end
                local page=http:JSONDecode(game:HttpGet(url))
                assert(type(page)=="table"and type(page.data)=="table","Public server API returned no data")
                for _,row in ipairs(page.data)do
                    if type(row.id)=="string"and row.id~=game.JobId and type(row.playing)=="number"
                        and type(row.maxPlayers)=="number"and row.playing<row.maxPlayers then rows[#rows+1]=row end
                end
                if #rows>0 or type(page.nextPageCursor)~="string"or page.nextPageCursor==""then break end
                cursor=page.nextPageCursor
            end
            return rows
        end)
        if not ok then
            release("Cannot load public servers: "..tostring(data));return false,runtime.errors.Server
        end
        local candidates=data
        table.sort(candidates,function(a,b)if a.playing==b.playing then return a.id<b.id end
            return order=="Asc"and a.playing<b.playing or order=="Desc"and a.playing>b.playing end)
        local best=candidates[1]
        if not best then release("No other public server has room.");return false,runtime.errors.Server end
        runtime.hopCandidate={id=best.id,players=best.playing,order=order}
        report("Server",nil)
        if context.previewHop or preview then release();return best end
        local prepared,problem=pcall(function()
        local queue=queue_on_teleport or queue_on_tp or queueonteleport or queueontp
        if type(queue)=="function"and hopConfigReader then
            local json=http:JSONEncode({mode=context.launchConfig and context.launchConfig.mode or "normal",controls=hopConfigReader(),relay=context.launchConfig and context.launchConfig.relay})
            local url=(context.rawBase or "https://raw.githubusercontent.com/duyvip453/psx/main/").."UI.lua?t="..tostring(os.time())
            queue(([[if game.PlaceId==%s and not getgenv().__DuyDuyPSXHopLoaded then
getgenv().__DuyDuyPSXHopLoaded=true
getgenv().DuyDuyPSXConfig=game:GetService("HttpService"):JSONDecode(%q)
assert(loadstring(game:HttpGet(%q)))()
end]]):format(tostring(game.PlaceId),json,url))
        end
        end)
        if not prepared then release("Cannot prepare server hop: "..tostring(problem));return false,problem end
        local service=game:GetService("TeleportService")
        local sent,err=pcall(function()
            failed=service.TeleportInitFailed:Connect(function(who,_,reason)
                if who==game.Players.LocalPlayer then release("Teleport failed: "..tostring(reason))end
            end)
            hopConnections[#hopConnections+1]=failed
            service:TeleportToPlaceInstance(game.PlaceId,best.id,game.Players.LocalPlayer)
        end)
        if not sent then release("Teleport failed: "..tostring(err))end
        task.delay(30,function()release("Server hop timed out; press again to retry")end)
        return sent,err
    end
    features.PSXHopLow={duy=function()return hopServer("Asc")end}
    features.PSXHopHigh={duy=function()return hopServer("Desc")end}
    function runtime.PreviewServer(order)
        assert(order=="Asc"or order=="Desc","Server order must be Asc or Desc")
        return hopServer(order,true)
    end
    -- [PSX-RELAY-HOP] One saved target across server changes; idle server avoidance
    -- never blocks the reporting scout's server during an actual chest trip.
    local relayClient,relayWorker,relayRemoval
    local function validRelayGoal(event)
        local L=api();local dir=type(event.zone)=="string"and L.Directory.Areas[event.zone]
        return dir and event.world==dir.world and L.RebornLock.AreaOpen(event.zone)
            and L.WorldCmds.HasArea(event.zone)and L.WorldCmds.HasAccess(dir.world)
            and type(event.jobId)=="string"and event.jobId:match("^[%x%-]+$")and #event.jobId==36
    end
    local function ensureRelay()
        if relayClient then return relayClient end
        local config=context.launchConfig and context.launchConfig.relay or {}
        relayClient=createChestRelay(config,"hop",{loader=function(transit)
            local http=game:GetService("HttpService")
            local launch={mode=context.launchConfig and context.launchConfig.mode or "normal",
                controls=hopConfigReader and hopConfigReader()or {},relay=config}
            launch.controls.PSXAutoHop=true
            if type(context.relayLoader)=="function"then return context.relayLoader(transit,launch)end
            local url=(context.rawBase or "https://raw.githubusercontent.com/duyvip453/psx/main/").."UI.lua?t="..os.time()
            return ([[if game.JobId==%q and not getgenv().__DuyDuyPSXRelayBooted then
getgenv().__DuyDuyPSXRelayBooted=true
local ok=pcall(function()
getgenv().DuyDuyPSXConfig=game:GetService("HttpService"):JSONDecode(%q)
getgenv().DuyDuyChestTransit=game:GetService("HttpService"):JSONDecode(%q)
assert(loadstring(game:HttpGet(%q)))()
end)
if not ok then getgenv().__DuyDuyPSXRelayBooted=nil;warn("[PSX relay] Reload failed; rerun launcher")end
end]]):format(transit.destination,http:JSONEncode(launch),http:JSONEncode(transit),url)
        end})
        local owned=relayClient
        owned.leave=false
        owned.initialPlacement=not owned.goal and not owned.settled
        runtime.relay=owned
        relayRemoval=api().Network.Fired("Remove Coin"):Connect(markGingerRemoved)
        relayWorker=task.spawn(function()
            while active and flags.PSXAutoHop and owned.active do
                local ok=pcall(function()
                    owned:Heartbeat()
                    owned:FlushCompletions()
                    if not owned.goal and not owned.leave then
                        if owned:NextEvent(validRelayGoal)then
                            epoch+=1
                            local _,humanoid,root=character()
                            if humanoid and root then humanoid:MoveTo(root.Position)end
                        end
                        if owned.goal then owned.initialPlacement=false
                        elseif owned.initialPlacement and #owned.completions==0 then
                            owned.initialPlacement=false
                            if owned:Collision()then owned.leave=true
                            else owned.settled=true;owned:Save()end
                        end
                    end
                end)
                if not ok then owned.status="Relay retrying"end
                task.wait(.2)
            end
        end)
        return owned
    end
    stopRelay=function(preserveGoal)
        if relayRemoval then relayRemoval:Disconnect();relayRemoval=nil end
        if relayClient then
            if preserveGoal then relayClient:Save()else relayClient:ClearGoal()end
            relayClient:Stop();relayClient=nil
        end
        if relayWorker then pcall(task.cancel,relayWorker);relayWorker=nil end
        if ginger.current and ginger.current.relay then ginger.current=nil;task.spawn(releaseTarget)end
    end
    relayChestProgress=function(trip)
        if relayClient and relayClient.goal and trip.relay then
            if trip.attacked then relayClient.goal.attackConfirmed=true end
            if trip.liveSeen or trip.found or trip.attacked then relayClient.goal.chestSeen=true end
            relayClient.goal.chestId=trip.id;relayClient:Save()
        end
    end
    relayChestFinished=function(reason,trip)
        if relayClient then
            local outcome=trip and trip.outcome or trip and trip.mapped and reason=="Chest gone; resuming previous tasks"
                and(trip.found and "finished"or "missing")or "abandoned"
            local goal=relayClient.goal
            local evidence={chestSeen=trip and(trip.liveSeen or trip.found)==true or goal and goal.chestSeen==true,
                attackConfirmed=trip and trip.attacked==true or goal and goal.attackConfirmed==true}
            if outcome=="missing"and(evidence.chestSeen or evidence.attackConfirmed)then outcome="finished"end
            local avoidPlayers={}
            if outcome=="missing"then
                local excluded={}
                local config=context.launchConfig and context.launchConfig.relay or {}
                for _,name in ipairs(config.avoid or{})do excluded[name:lower()]=true end
                local goal=relayClient.goal
                if goal and type(goal.reporter)=="string"then excluded[goal.reporter:lower()]=true end
                local players=game:GetService("Players")
                for _,other in ipairs(players:GetPlayers())do
                    if other~=players.LocalPlayer and not excluded[other.Name:lower()]then avoidPlayers[#avoidPlayers+1]=other.Name end
                end
            end
            relayClient:Finish(outcome,avoidPlayers,evidence);relayClient.leave=false;relayClient.initialPlacement=false
            relayClient.status=reason.."; waiting here"
        end
    end
    relayStep=function(token)
        local client=ensureRelay()
        if client.hopping then return true end
        if gingerWait()>0 and not ginger.current then client.status="Chest cooldown: "..math.ceil(gingerWait()).."s";return false end
        if client.leave then
            if target then releaseTarget()end
            client:HopLow();return true
        end
        local goal=client.goal
        if not goal then return false end
        if not validRelayGoal(goal)then relayChestFinished("Target zone unavailable");return true end
        if goal.jobId~=game.JobId then
            if type(goal.expiresAt)=="number"and DateTime.now().UnixTimestampMillis>goal.expiresAt+30000 then
                relayChestFinished("Target report expired");return true
            end
            if target then releaseTarget()end
            client:Teleport(goal.jobId,goal);return true
        end
        if not ginger.current or not ginger.current.relay then
            releaseTarget();table.clear(ginger.queue)
            epoch+=1;token=epoch
            ginger.current={area=goal.zone,world=goal.world,id=goal.chestId,attacked=goal.attackConfirmed==true,
                liveSeen=goal.chestSeen==true,received=os.clock(),relay=true}
        end
        gingerStep(token)
        return true
    end
    features.PSXAutoHop={duy=function(on)
        flags.PSXAutoHop=on==true;epoch+=1
        if not on then stopRelay()
        else
            -- Fail visibly before taking movement ownership if setup is incomplete.
            local ok,err=pcall(ensureRelay)
            if not ok then flags.PSXAutoHop=false;error(err,0)end
            task.spawn(releaseTarget)
        end
        start()
    end}
    function runtime.Status()
        return {target=target and target.id,targetStarted=target and target.started==true,farm=runtime.farm,area=runtime.area,errors=runtime.errors,flags=flags,options=options,hatches=session.hatches,quota=options.PSXEggQuota,completed=runtime.area and (session.hatches[runtime.area] or 0) or 0,pendingHatch=pendingHatch~=nil,pendingDelete=pendingDelete~=nil,pendingArea=pendingArea and pendingArea.name,index=runtime.index,gingerbread=ginger}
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
    local statsCollectable
    function features.StatsRows()
        local L=api();local data=save();if not data then return{}end
        local rows={};local unlocked,total=0,0
        for name,dir in pairs(L.Directory.Areas)do
            if(not dir.hidden or dir.world=="Christmas Event")and(not dir.isShop or dir.world=="Christmas Event")and dir.mult~=0 and L.RebornLock.AreaOpen(name)then
                total+=1;if L.WorldCmds.HasArea(name)then unlocked+=1 end
            end
        end
        rows[#rows+1]={id="zones",name="Zones unlocked",value=tostring(unlocked).." / "..tostring(total),icon="map"}
        for _,name in ipairs({"Diamonds","Coins","Fantasy Coins","Tech Coins","Gingerbread"})do
            local dir=L.Directory.Currency and L.Directory.Currency[name]
            rows[#rows+1]={id=name,name=name,value=L.Functions.Commas(data[name]or 0),icon=dir and dir.Image or ""}
        end
        for _,name in ipairs({"Triple Coins","Triple Damage","Triple Diamonds","Super Lucky","Ultra Lucky"})do
            local dir=L.Shared.BoostsInfo and L.Shared.BoostsInfo[name]
            local remaining=math.max(0,tonumber((data.Boosts or{})[name])or 0)
            rows[#rows+1]={id=name,name=name,value=tostring((data.BoostsInventory or{})[name]or 0).." owned | "..tostring(math.floor(remaining)).."s active",icon=dir and dir.icon or ""}
        end
        local done={}
        if not statsCollectable then
            statsCollectable={}
            for _,row in ipairs(L.Shared.GetAllCollectablePets())do
                local variant=row.isDarkMatter and 4 or row.isRainbow and 3 or row.isGolden and 2 or 1
                statsCollectable[tostring(row.petId).."-"..variant]=true
            end
        end
        local valid=statsCollectable
        local count,max=0,0
        for _,key in ipairs(data.Collection or{})do if valid[key]then done[key]=true end end
        for key in pairs(valid)do max+=1;if done[key]then count+=1 end end
        rows[#rows+1]={id="index",name="Pet Index",value=tostring(count).." / "..tostring(max),icon="book-open"}
        local caps=hatchCapabilities()
        rows[#rows+1]={id="passes",name="Egg hatching",value=(caps.triple and "x3 available"or "x1 only")..(caps.skip and " | Skip owned"or ""),icon="egg"}
        return rows
    end
    -- ==================== PSX CONTROL LOGIC ====================
    for _,id in ipairs({"PSXFarm","PSXAutoFarmChest","PSXAutoGingerbreadChest","PSXAutoIndex","PSXAutoOpenZone","PSXAutoHatch","PSXAutoHatchSelected","PSXAutoDelete","PSXAutoUpgrades"}) do
        features[id]={duy=function(on)
            flags[id]=on==true
            if on and id=="PSXAutoHatch"then flags.PSXAutoHatchSelected=false end
            if on and id=="PSXAutoHatchSelected"then flags.PSXAutoHatch=false end
            epoch+=1
            if id=="PSXAutoGingerbreadChest"then
                if on then connectGinger()
                else disconnectGinger();table.clear(ginger.queue);ginger.current=nil;ginger.stage="Off"
                    if target and target.chest=="Gingerbread Chest"then task.spawn(releaseTarget)end
                end
            end
            if (id=="PSXFarm"or id=="PSXAutoFarmChest"or id=="PSXAutoIndex")then
                if id=="PSXAutoIndex"or not on then task.spawn(releaseTarget)end
            end
            if id=="PSXAutoIndex"then
                indexState.nextAttempt=0
                if on then
                    scanIndexInventory(not indexState.running)
                    indexState.running=true
                else indexState.running=false end
                if not on then runtime.index={stage="Paused"}end
            end
            start()
        end}
    end
    for id in pairs(options) do
        features[id]={duy=function(value)
            if id=="PSXChestSelection"then assert(chestChoices[value],"Unknown chest selection: "..tostring(value))end
            if id=="PSXFarmZone"and value~="Highest unlocked"then assert(api().Directory.Areas[value],"Unknown farm zone: "..tostring(value))end
            if id=="PSXHatchEgg"and value~="Per-zone egg"then assert(api().Directory.Eggs[value],"Unknown egg: "..tostring(value))end
            options[id]=id=="PSXDeleteCount" and 3 or value
            if id=="PSXFarmTeleport"then travelArea=nil end
            epoch+=1
        end}
    end
    rankRewardWorker=task.defer(function()
        while active do
            -- Keep the WorldCmds-only bridge available for native menu/cannon
            -- calls too; manual travel must not depend on an auto-farm toggle.
            local bridged,bridgeError=pcall(ensureWorldRequestBridge)
            if active then report("WorldRequest",not bridged and tostring(bridgeError)or nil)end
            local ok,problem=pcall(rankRewardStep)
            if active then report("RankReward",not ok and tostring(problem)or nil)end
            task.wait(5)
        end
    end)
    return features
end
