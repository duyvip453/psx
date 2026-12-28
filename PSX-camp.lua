local createCampEntryRedirect=(function()
-- Run before PSX-only modules, effects or relay workers are initialized.
return function(config,state)
    local env=getgenv()
    local target=85920622393590
    local previous=env.DuyDuyCampEntry
    if previous and previous.Stop then previous.Stop()end
    local tele=game:GetService("TeleportService")
    local http=game:GetService("HttpService")
    local players=game:GetService("Players")
    local queue=queue_on_teleport or queue_on_tp or queueonteleport or queueontp
    assert(type(queue)=="function","Camp needs queue_on_teleport to enter PSX automatically")
    local ticket=http:GenerateGUID(false)
    local raw=config.scriptUrl or "https://raw.githubusercontent.com/duyvip453/psx/main/PSX-camp.lua"
    local source=([[
do
local env=getgenv()
local tele=game:GetService("TeleportService")
local function current()return game.PlaceId==%s and tele:GetTeleportSetting("DuyDuyChestActiveTrip")==%q end
if not current()or env.__DuyDuyCampEntryBooted==%q then return end
env.__DuyDuyCampEntryBooted=%q
local deadline=os.clock()+90
local ready=false
repeat
    if not current()then return end
    local player=game:GetService("Players").LocalPlayer
    ready=game:IsLoaded()and player and player.Character
        and game:GetService("Workspace"):FindFirstChild("__MAP")~=nil
        and game:GetService("ReplicatedStorage"):FindFirstChild("Library")~=nil
    if not ready then task.wait(.2)end
until ready or os.clock()>deadline
if not current()then return end
if not ready then
    env.__DuyDuyCampEntryBooted=nil
    warn("[Camp] PSX is still loading; rerun launcher")
    return
end
local ok=pcall(function()
    env.DuyDuyCampConfig=game:GetService("HttpService"):JSONDecode(%q)
    assert(loadstring(game:HttpGet(%q)))()
end)
if not ok then
    env.__DuyDuyCampEntryBooted=nil
    warn("[Camp] Cannot resume after entering PSX; rerun launcher")
elseif tele:GetTeleportSetting("DuyDuyChestActiveTrip")==%q then
    tele:SetTeleportSetting("DuyDuyChestActiveTrip","")
end
end
]]):format(tostring(target),ticket,ticket,ticket,http:JSONEncode(config),raw.."?t="..os.time(),ticket)
    tele:SetTeleportSetting("DuyDuyChestActiveTrip",ticket)
    local queued=pcall(queue,source)
    if not queued then
        if tele:GetTeleportSetting("DuyDuyChestActiveTrip")==ticket then tele:SetTeleportSetting("DuyDuyChestActiveTrip","")end
        error("Camp cannot queue its launcher; staying in this server",0)
    end
    local connections={}
    local active=true
    local nextAttempt=0
    local entry={Redirecting=true,attempts=0,status="Entering PSX"}
    function entry.Stop()
        if not active then return end
        active=false
        for _,c in ipairs(connections)do c:Disconnect()end
        table.clear(connections)
        if tele:GetTeleportSetting("DuyDuyChestActiveTrip")==ticket then tele:SetTeleportSetting("DuyDuyChestActiveTrip","")end
    end
    env.DuyDuyCampEntry=entry
    if state and state.onCleanup then state.onCleanup(entry.Stop)end
    connections[#connections+1]=tele.TeleportInitFailed:Connect(function(who,_,_,placeId)
        if active and who==players.LocalPlayer and placeId==target then
            nextAttempt=os.clock()+10;entry.status="PSX teleport failed; retrying"
        end
    end)
    connections[#connections+1]=game:GetService("RunService").Heartbeat:Connect(function()
        if not active or game.PlaceId==target or os.clock()<nextAttempt then return end
        if entry.attempts>=3 then
            entry.status="Cannot enter PSX; rerun launcher";entry.Stop();warn("[Camp] "..entry.status);return
        end
        local player=players.LocalPlayer
        if not player then return end
        entry.attempts+=1;nextAttempt=os.clock()+30
        local ok=pcall(tele.Teleport,tele,target,player)
        if not ok then nextAttempt=os.clock()+10;entry.status="PSX teleport failed; retrying"end
    end)
    return entry
end

end)()
local createCampWebhook=(function()
-- Private URL stays in launcher memory/teleport config, never in diagnostics.
return function(url,http,requestFn,username,memory)
    memory=memory or {};memory.queue=memory.queue or {};memory.seen=memory.seen or {}
    local self={active=true,sent=0,failed=0,status="Off",queue=memory.queue}
    url=type(url)=="string"and url or ""
    local valid=url:match("^https://discord%.com/api/webhooks/%d+/[%w_%-]+$")
        or url:match("^https://discordapp%.com/api/webhooks/%d+/[%w_%-]+$")
    self.enabled=valid~=nil and type(requestFn)=="function"
    if url~=""then self.status=self.enabled and "Ready"or "Invalid config"end
    local seen=memory.seen
    function self:Enqueue(event)
        if not self.active or not self.enabled or seen[event.eventId]then return end
        for id,at in pairs(seen)do if os.time()-at>120 then seen[id]=nil end end
        seen[event.eventId]=os.time()
        if #self.queue>=20 then table.remove(self.queue,1);self.failed+=1 end
        self.queue[#self.queue+1]={event=event,attempts=0,nextAt=0}
    end
    function self:Step()
        if not self.active or not self.enabled then return end
        local item=self.queue[1]
        if not item or os.clock()<item.nextAt then return end
        local event=item.event
        if item.inFlight or os.time()-event.spawnAt>85 then table.remove(self.queue,1);self.failed+=1;return end
        local body={username="PSX Chest Camp",allowed_mentions={parse={}},embeds={{
            title="Gingerbread Chest xuất hiện!",color=15105570,
            fields={{name="Account",value=tostring(username),inline=true},
                {name="World",value=tostring(event.world),inline=true},
                {name="Zone",value=tostring(event.zone),inline=true},
                {name="Job ID",value=tostring(event.jobId)},
                {name="Place ID",value=tostring(event.placeId),inline=true}},
            footer={text="PSX Camp • Phát hiện chest; chưa xác nhận còn sống"},
            timestamp=os.date("!%Y-%m-%dT%H:%M:%SZ",event.spawnAt),
        }}}
        item.attempts+=1
        item.inFlight=true
        local ok,res=pcall(function()
            return requestFn({Url=url.."?wait=true",Method="POST",Headers={["Content-Type"]="application/json"},Body=http:JSONEncode(body)})
        end)
        if not self.active then return end
        local code=ok and type(res)=="table"and tonumber(res.StatusCode or res.Status)or nil
        if code and code>=200 and code<300 then
            table.remove(self.queue,1);self.sent+=1;self.status="Sent";return
        end
        -- Only 429 proves Discord rejected this attempt. Transport/5xx may have
        -- accepted the message already; resending those can create duplicates.
        if code~=429 or item.attempts>=3 then
            table.remove(self.queue,1);self.failed+=1;self.status=code and code>=400 and code<500 and "Failed"or "Unconfirmed";return
        end
        item.inFlight=false;self.status="Retry"
        local delay=2^item.attempts
        if code==429 then
            local decoded
            pcall(function()decoded=http:JSONDecode(res.Body or res.body or "")end)
            delay=type(decoded)=="table"and tonumber(decoded.retry_after)or delay
        end
        item.nextAt=os.clock()+math.max(delay or 2,1)
    end
    function self:Stop()self.active=false end
    return self
end

end)()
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
-- Entry bundled with chest_relay_client.lua; this is not a second PSX UI.
local state=...
local env=getgenv()
local config=env.DuyDuyCampConfig or {}
env.DuyDuyCampConfig=nil
if not game:IsLoaded()then game.Loaded:Wait()end
if game.PlaceId~=85920622393590 then return createCampEntryRedirect(config,state)end
if env.DuyDuyCampEntry and env.DuyDuyCampEntry.Stop then env.DuyDuyCampEntry.Stop()end
if env.DuyDuyPSXCamp and env.DuyDuyPSXCamp.Stop then env.DuyDuyPSXCamp.Stop()end
if env.DuyDuyPSXController and env.DuyDuyPSXController.Stop then env.DuyDuyPSXController.Stop()end
local http=game:GetService("HttpService")
local players=game:GetService("Players")
local player=players.LocalPlayer
while not player do players:GetPropertyChangedSignal("LocalPlayer"):Wait();player=players.LocalPlayer end
-- Automatic hops carry this value; a fresh launcher starts a fresh avoid session.
if type(config.campSession)~="string"then config.campSession=http:GenerateGUID(false)end
-- Data-only receipts survive re-execution in this job; old workers are stopped above.
local memory=env.DuyDuyCampReports
if type(memory)~="table"or memory.jobId~=game.JobId or memory.campSession~=config.campSession then
    memory={jobId=game.JobId,campSession=config.campSession,reported={},outbox={},webhook={}}
    env.DuyDuyCampReports=memory
end
local webhook=createCampWebhook(config.webhook,http,
    request or http_request or env.http and env.http.request or syn and syn.request,player.Name,memory.webhook)
local pg=player:WaitForChild("PlayerGui")
local L=require(game.ReplicatedStorage:WaitForChild("Library",30))
local deadline=os.clock()+45
while L and not L.Loaded and os.clock()<deadline do task.wait(.2)end
assert(L and L.Loaded,"PSX Library not ready")
local raw=config.scriptUrl or "https://raw.githubusercontent.com/duyvip453/psx/main/PSX-camp.lua"
local prepareTravel
local client=createChestRelay(config,"camp",{loader=function(transit)
    return ([[if game.JobId==%q and not getgenv().__DuyDuyCampBooted then
getgenv().__DuyDuyCampBooted=true
local ok=pcall(function()
getgenv().DuyDuyCampConfig=game:GetService("HttpService"):JSONDecode(%q)
getgenv().DuyDuyChestTransit=game:GetService("HttpService"):JSONDecode(%q)
assert(loadstring(game:HttpGet(%q)))()
end)
if not ok then getgenv().__DuyDuyCampBooted=nil;warn("[Camp] Reload failed; rerun launcher")end
end]]):format(transit.destination,http:JSONEncode(config),http:JSONEncode(transit),raw.."?t="..os.time())
end,beforeTeleport=function()if prepareTravel then prepareTravel()end end})
local active=true
local connections,guiStates={},{}
local root=Instance.new("ScreenGui")
root.Name="DuyDuyChestCamp";root.ResetOnSpawn=false;root.IgnoreGuiInset=true;root.DisplayOrder=-1000
local white=Instance.new("Frame")
white.Size=UDim2.fromScale(1,1);white.BackgroundColor3=Color3.new(1,1,1);white.BorderSizePixel=0;white.Parent=root
local label=Instance.new("TextLabel")
label.Size=UDim2.fromOffset(310,100);label.Position=UDim2.new(1,-320,0,60)
label.BackgroundColor3=Color3.fromRGB(240,240,240);label.TextColor3=Color3.fromRGB(35,35,35)
label.TextSize=16;label.Font=Enum.Font.Code;label.TextWrapped=true;label.Parent=white
root.Parent=pg
local run=game:GetService("RunService")
local oldFps=tonumber(config.originalFps)or(type(getfpscap)=="function"and getfpscap()or nil)
if oldFps and oldFps>0 then config.originalFps=oldFps end
local renderOff=pcall(function()run:Set3dRenderingEnabled(false)end)
if type(setfpscap)=="function"then pcall(setfpscap,10)end
prepareTravel=function()
    if renderOff then pcall(function()run:Set3dRenderingEnabled(true)end)end
    if oldFps and oldFps>0 and type(setfpscap)=="function"then pcall(setfpscap,oldFps)end
end
local function hideGui(gui)
    if gui~=root and gui:IsA("ScreenGui")and not gui.Name:lower():find("chat",1,true)then
        guiStates[gui]=gui.Enabled;pcall(function()gui.Enabled=false end)
    end
end
for _,gui in ipairs(pg:GetChildren())do hideGui(gui)end
connections[#connections+1]=pg.ChildAdded:Connect(hideGui)
-- Keep map/data/collision and chat alive. Only presentation objects are removed.
local pending={workspace,game:GetService("Lighting"),game:GetService("SoundService")}
local function effect(obj)
    if obj:IsA("ParticleEmitter")or obj:IsA("Beam")or obj:IsA("Trail")or obj:IsA("Fire")or obj:IsA("Smoke")
        or obj:IsA("Sparkles")or obj:IsA("Sound")or obj:IsA("PostEffect")or obj:IsA("Decal")or obj:IsA("Texture")then
        pcall(function()obj:Destroy()end)
    end
end
for _,branch in ipairs(pending)do connections[#connections+1]=branch.DescendantAdded:Connect(function(obj)
    -- Defer mutation out of native parent/initialization callbacks.
    task.defer(function()if active then pcall(effect,obj)end end)
end)end
task.spawn(function()
    while active and #pending>0 do
        local untilAt=os.clock()+0.001
        for _=1,64 do
            local node=table.remove(pending)
            if not node then break end
            local ok,children=pcall(node.GetChildren,node)
            if ok then for _,child in ipairs(children)do pending[#pending+1]=child end end
            pcall(effect,node)
            if os.clock()>untilAt then break end
        end
        task.wait(.03)
    end
end)
local reported,outbox=memory.reported,memory.outbox
local function notice(area,world,id)
    if not active or type(area)~="string"then return end
    local dir=L.Directory.Areas[area]
    if not dir then return end
    local previous=reported[area]
    if previous then
        if id and previous.id==id then return end
        if (not previous.removedAt and previous.id and not id)
            or os.time()-previous.at<120 and(not id or not previous.id)then
            previous.id=previous.id or id
            previous.event.chestId=previous.id
            return
        end
    end
    local event={eventId=game.JobId..":"..http:GenerateGUID(false),placeId=game.PlaceId,jobId=game.JobId,
        world=dir.world,zone=area,chest="Gingerbread Chest",chestId=id,reporter=player.Name,campSession=config.campSession,spawnAt=os.time()}
    outbox[#outbox+1]=event
    reported[area]={at=os.time(),id=id,event=event}
    client:TrackReport(event.eventId,event.spawnAt)
end
local function chat(message)
    local text=tostring(message):gsub("<[^>]*>",""):gsub("&amp;","&")
    local area,world=text:match("^A Gingerbread Chest has spawned in (.-) %((.-)%)!$")
    if area then notice(area,world)end
end
connections[#connections+1]=L.Network.Fired("Chat Msg"):Connect(chat)
connections[#connections+1]=game:GetService("TextChatService").MessageReceived:Connect(function(message)
    if not message.TextSource then chat(message.Text)end
end)
connections[#connections+1]=L.Network.Fired("Add Coin"):Connect(function(id,row)
    if type(row)=="table"and row.n=="Gingerbread Chest"then notice(row.a,row.w,tostring(id))end
end)
connections[#connections+1]=L.Network.Fired("Remove Coin"):Connect(function(id)
    for _,entry in pairs(reported)do
        if entry.id==tostring(id)then entry.removedAt=os.time()end
    end
end)
local folder
local function watchCoins()
    local things=workspace:FindFirstChild("__THINGS")
    local coins=things and things:FindFirstChild("Coins")
    if not coins or coins==folder then return end
    folder=coins
    local function modelNotice(model)
        if model:GetAttribute("Name")=="Gingerbread Chest"and(model:GetAttribute("Health")or 0)>0 then notice(model:GetAttribute("Area"),nil,model.Name)end
    end
    connections[#connections+1]=coins.ChildAdded:Connect(function(model)task.defer(function()if active then modelNotice(model)end end)end)
    for _,model in ipairs(coins:GetChildren())do modelNotice(model)end
end
local nextInput=os.clock()+30
local arrivalChecked=false
connections[#connections+1]=player.Idled:Connect(function()nextInput=0 end)
local stopped=false
local function stop()
    if stopped then return end;stopped=true;active=false;client:Stop();webhook:Stop()
    for _,c in ipairs(connections)do c:Disconnect()end;table.clear(connections)
    root:Destroy()
    prepareTravel()
    for gui,on in pairs(guiStates)do pcall(function()gui.Enabled=on end)end
    table.clear(guiStates);table.clear(pending)
end
env.DuyDuyPSXCamp={Stop=stop,client=client,webhook=webhook}
if state and state.onCleanup then state.onCleanup(stop)end
connections[#connections+1]=root.Destroying:Connect(stop)
-- Background publishing never waits for a UI animation or moves the character.
task.spawn(function()
    while active do webhook:Step();task.wait(.2)end
end)
task.spawn(function()
    while active do
        if #outbox>0 then
            local event=outbox[1]
            if os.time()-event.spawnAt>85 then table.remove(outbox,1)
            else
                local accepted,duplicate=client:Publish(event)
                if not active then break end
                if accepted then
                    if not duplicate then webhook:Enqueue(event)end
                    table.remove(outbox,1)
                else task.wait(2)end
            end
        else task.wait(.1)end
    end
end)
task.spawn(function()
    while active do
        local population,limit=client:CampPopulation()
        local ok=pcall(function()
            watchCoins();client:Heartbeat()
            population,limit=client:CampPopulation()
            if client.settled and not arrivalChecked then
                arrivalChecked=true
                if client:Collision()then client.relocate=true end
            end
            local competitor=client:Competitor()
            if competitor then client.status="Avoiding reported player: "..competitor end
            if population>limit then client.status="Server crowded; moving camp";client:HopLow()
            elseif client:CampWaiting()then client.status="Waiting for chest verification"
            elseif client.keepCamp then client.status="Chest cleared; keeping this camp"
            elseif not client.settled or client.relocate or competitor then client:HopLow()end
            if os.clock()>=nextInput then
                nextInput=os.clock()+30
                if not game:GetService("UserInputService"):GetFocusedTextBox()then
                    -- Shift input keeps the avatar stationary; never click the real mouse.
                    local vim=game:GetService("VirtualInputManager")
                    pcall(function()vim:SendKeyEvent(true,Enum.KeyCode.LeftShift,false,game)
                        vim:SendKeyEvent(false,Enum.KeyCode.LeftShift,false,game)end)
                end
            end
        end)
        if not ok then client.status="Camp retrying"end
        label.Text=("CAMP | %s\nReports: %d | Queue: %d | Players: %d/%d\nWebhook: %d | %s\n%s"):format(player.Name,client.sent,#outbox,population,limit,webhook.sent,webhook.status,client.status)
        task.wait(1)
    end
end)
return env.DuyDuyPSXCamp
