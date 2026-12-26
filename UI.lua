-- duyvip453/psx: local UI3.lua -> GitHub UI.lua.
-- Launcher: getgenv().DuyDuyPSXConfig = {}
-- Sau khi nạp: getgenv().DuyDuyPSXUI:Set("FlagName",true/false)
-- Config độc lập: duy duy psx/<UserId>/duy duy psx.json.
-- MỤC LỤC (Ctrl+F theo mã):
-- UI-00 Khởi chạy | UI-01 Registry | UI-02 Đọc/ghi config | UI-03 Tải PSX
-- UI-04 Runtime/auto-save/cleanup | UI-05 Mẫu native | UI-06 Hàm style
-- UI-07 Khung/resize | UI-08 Logo | UI-09 Cuộn chung | UI-10 Thông tin
-- UI-11 Pet đang equip | UI-12 Bố cục chức năng | UI-13 Hàm tạo nút
-- UI-14 Áp config lúc mở | UI-15 KHAI BÁO NÚT | UI-16 Khởi tạo có cleanup
-- INFORMATION 1: diamond/coin theo world; INFORMATION 2 chờ thiết kế.
-- Tìm lỗi: không lưu -> UI-02/UI-04; sai bố cục -> UI-06..UI-12;
-- bấm không chạy -> UI-13 rồi logic AF-* trong psx.lua.
-- ============================================================================
-- [UI-00] KHỞI CHẠY / NHẬN CẤU HÌNH NGOÀI
local state = ...
-- Launcher: mode = "normal" hoặc "kaitun".
local DEFAULT_MODE = "kaitun"
local scriptStartedAt = os.clock()
local env = getgenv()
local launchConfig = env.DuyDuyPSXConfig
env.DuyDuyPSXConfig = nil
if type(launchConfig)~="table" then launchConfig = {} end
local requestedMode=launchConfig.mode or (launchConfig.controls and launchConfig.controls.PSXMode) or DEFAULT_MODE
if type(requestedMode)=="table"then requestedMode=requestedMode[1]end
local playMode=tostring(requestedMode):lower()
assert(playMode=="normal" or playMode=="kaitun","mode must be normal or kaitun")
launchConfig.mode=playMode
local RAW_BASE = "https://raw.githubusercontent.com/duyvip453/psx/main/"
local moduleReload = "?reload="..tostring(os.time()).."-"..game:GetService("HttpService"):GenerateGUID(false)
-- Clear public names; old launcher/API names continue to resolve here.
local controlNames={
    PSXAutoFarm="PSXFarm", PSXUseTeleport="PSXFarmTeleport",
    PSXBreakerPriority="PSXFarmTarget", PSXAutoOpenZone="PSXAutoOpenZone",
    PSXAutoHatch="PSXAutoHatch", PSXEggSelection="PSXEggType",
    PSXHatchPetsPerZone="PSXEggQuota", PSXDeletePetWhenFull="PSXAutoDelete",
    PSXFastPetMovement="PSXInfinityPetSpeed", PSXAutoCollectOrbs="PSXAutoCollectOrb",
}
local legacyNames={}
for public,old in pairs(controlNames) do legacyNames[old]=public end
local workerFlags={PSXAutoFarm=true,PSXAutoOpenZone=true,PSXAutoHatch=true,PSXDeletePetWhenFull=true}
local function migrateHatchControls(values,hasSelected)
    local egg=values.PSXHatchEgg
    if type(egg)=="table"then egg=egg[1]end
    if not hasSelected and values.PSXAutoHatch==true and egg and egg~="Per-zone egg"then
        values.PSXAutoHatch=false;values.PSXAutoHatchSelected=true
    end
    return values
end
local function normalizeControls(values)
    local result={}
    for id,value in pairs(values or {}) do
        if not legacyNames[id] or legacyNames[id]==id then result[id]=value end
    end
    for id,value in pairs(values or {}) do
        local public=legacyNames[id]
        if public and result[public]==nil then result[public]=value end
    end
    return result
end

-- 1. REGISTRY: ui_controls.lua đóng gói nguyên nguồn, không tải registry ngoài.
-- [UI-01] BEGIN REGISTRY — dùng chung cho UI và API bên ngoài
local createRegistry = (function()
-- Registry chung cho bố cục UI và điều khiển từ launcher/script bên ngoài.
return function(window)
    local api = { ready = false }
    local records, order = {}, {}
    local function copy(value)
        if type(value) ~= "table" then return value end
        local result = {}
        for key, entry in pairs(value) do result[key] = copy(entry) end
        return result
    end
    local function record(id)
        return assert(records[id], "Không có control: " .. tostring(id))
    end
    -- Native game UI previews can register controls without creating a Rayfield tab.
    function api:Register(id, kind, control, callback, metadata)
        assert(type(id) == "string" and not records[id], "Trùng/sai flag control: " .. tostring(id))
        assert(kind == "toggle" or kind == "input" or kind == "dropdown" or kind == "button", "Loại control chưa hỗ trợ")
        metadata = metadata or {}
        records[id] = {kind=kind, control=control, callback=callback,
            name=metadata.name or id, tab=metadata.tab or "external"}
        order[#order+1] = id
        return control
    end
    function api:Unregister(id)
        if not records[id] then return end
        records[id] = nil
        local index = table.find(order, id)
        if index then table.remove(order, index) end
    end
    function api:Get(id)
        return copy(record(id).control.value)
    end
    function api:Set(id, value)
        local entry = record(id)
        assert(entry.kind ~= "button", "Dùng Press để bấm nút: " .. id)
        if entry.kind == "toggle" then assert(type(value) == "boolean", id .. " cần true/false") end
        if entry.kind == "input" then
            assert(type(value) == "string" or type(value) == "number", id .. " cần chuỗi/số")
        end
        if entry.kind == "dropdown" then
            local requested = type(value) == "table" and value or { value }
            for _, name in ipairs(requested) do
                assert(table.find(entry.control.options, name), id .. " không có lựa chọn: " .. tostring(name))
            end
        end
        -- Cập nhật hình thức im lặng rồi gọi cùng callback, chờ xong trước lệnh tiếp.
        entry.control:Set(copy(value), true)
        local actual = entry.control.value
        if entry.kind == "dropdown" then
            actual = entry.control.multiSelect and actual or actual[1]
        end
        if entry.callback then entry.callback(copy(actual)) end
        return self:Get(id)
    end
    function api:Press(id)
        local entry = record(id)
        assert(entry.kind == "button", "Control không phải nút: " .. id)
        if entry.callback then return entry.callback() end
    end
    function api:List()
        local result = {}
        for _, id in ipairs(order) do
            local entry = records[id]
            result[#result + 1] = { id = id, name = entry.name, type = entry.kind, tab = entry.tab }
        end
        return result
    end
    function api:Snapshot()
        local result = {}
        for _, id in ipairs(order) do
            if records[id].kind ~= "button" then result[id] = self:Get(id) end
        end
        return result
    end
    function api:Apply(values, phase)
        values = values or {}
        -- Báo lỗi flag sai thay vì âm thầm bỏ qua.
        for id in pairs(values) do
            assert(record(id).kind ~= "button", "Đặt nút trong actions: " .. id)
        end
        -- Class được tạo trước Item; cấu hình chạy trước toggle.
        for _, toggles in ipairs({ false, true }) do
            for _, id in ipairs(order) do
                local entry = records[id]
                if (entry.kind == "toggle") == toggles and values[id] ~= nil
                    and (not phase or (phase == "toggles") == toggles) then
                    self:Set(id, values[id])
                end
            end
        end
    end
    function api:Run(actions)
        for _, action in ipairs(actions or {}) do
            assert(type(action) == "table", "Mỗi action cần là bảng {set=..., value=...} hoặc {press=...}")
            if action.set then self:Set(action.set, action.value)
            elseif action.press then self:Press(action.press)
            else error("Action thiếu set hoặc press") end
        end
    end
    function api:WrapTab(tab, tabName)
        -- Dùng chung một luồng dọc trên Tab để giữ đúng thứ tự Create... .
        -- Group của Rayfield thiếu CreateInput; tách control sang nhiều parent
        -- khiến section đứng sai chỗ. Group qua registry là nhóm logic, không
        -- tạo thêm parent/column và không tự gom toggle lên đầu.
        local function wrap(container)
            return setmetatable({}, { __index = function(_, method)
                if method == "CreateGroup" then
                    return function(_, _props) return wrap(container) end
                end
                local kinds = { CreateToggle = "toggle", CreateInput = "input", CreateDropdown = "dropdown", CreateButton = "button" }
                local kind = kinds[method]
                if kind then
                    return function(_, props)
                        local options = {}
                        for key, value in pairs(props) do options[key] = value end
                        local id = props.flag or (tabName .. "/" .. props.name)
                        assert(not records[id], "Trùng flag control: " .. id)
                        local control = container[method](container, options)
                        api:Register(id, kind, control, props.callback, {name=props.name, tab=tabName})
                        return control
                    end
                end
                if type(container[method]) == "function" then
                    return function(_, ...) return container[method](container, ...) end
                end
                return container[method]
            end })
        end
        return wrap(tab)
    end
    return api
end
end)()

-- 2. CONFIG / MODULE / LIFECYCLE — phần ổn định, ít cần sửa.
-- [UI-01] END REGISTRY
-- ============================================================================
-- [UI-02] CONFIG — đường dẫn, đọc JSON và ghi JSON; không chạy tính năng
local http = game:GetService("HttpService")
local players = game:GetService("Players")
local player = players.LocalPlayer
local configFolder = "duy duy psx/"..tostring(player.UserId)
local configPath = configFolder.."/duy duy psx.json"
local disk = state and state.configIO or {
    read=readfile, write=writefile, exists=isfile, mkdir=makefolder,
}
local savedMode
local savedProfiles={}
local function loadConfig()
    if type(disk.read)~="function" or type(disk.exists)~="function" then return {} end
    local ok, result = pcall(function()
        if not disk.exists(configPath) then return {} end
        local data = http:JSONDecode(disk.read(configPath))
        assert(type(data)=="table" and (data.version==1 or data.version==2))
        if data.version==2 then savedProfiles=data.profiles or {}
        elseif type(data.controls)=="table" then savedProfiles[data.mode or "kaitun"]=data.controls end
        savedMode=playMode
        return normalizeControls(savedProfiles[playMode] or {})
    end)
    if not ok then warn("[Duy Duy] Cannot read saved config; using defaults."); return {} end
    return result
end
local function writeConfig(values)
    if type(disk.write)~="function" then
        warn("[Duy Duy] Executor does not support config saving.")
        return false
    end
    local ok = pcall(function()
        if type(disk.mkdir)=="function" then
            pcall(disk.mkdir,"duy duy psx")
            pcall(disk.mkdir,configFolder)
        end
        savedProfiles[playMode]=values
        disk.write(configPath,http:JSONEncode({version=2,mode=playMode,profiles=savedProfiles}))
    end)
    if not ok then warn("[Duy Duy] Cannot write config file.") end
    return ok
end
-- [UI-03] LOAD MODULES — chỉ tải/biên dịch file, không kiểm marker/phiên bản.
-- Tải cả hai module trước khi dừng phiên cũ hoặc khởi tạo chức năng mới.
local function fetchSource(url)
    local fetch=request or http_request or (http and http.request)
    if type(fetch)=="function"then
        local response=fetch({Url=url,Method="GET",Headers={
            ["Cache-Control"]="no-cache, no-store, max-age=0",["Pragma"]="no-cache",
        }})
        assert(type(response)=="table","HTTP request did not return a response")
        local status=response.StatusCode or response.status_code
        assert(status==200,"HTTP status "..tostring(status))
        return response.Body or response.body
    end
    return game:HttpGet(url,false)
end
local function loadModule(name,providedSource)
    local source=providedSource
    if source==nil then
        local ok,value=pcall(fetchSource,RAW_BASE..name..moduleReload)
        if not ok then error("Cannot download "..name.."; previous session was left running",0) end
        source=value
    end
    if type(source)~="string" then error(name.." did not return source text",0) end
    source=source:gsub("^"..string.char(239,187,191),""):gsub("^%s+","")
    if source=="" or source:match("^404") or source:match("^<") then
        error("Cannot load "..name..": empty file or HTTP error page",0)
    end
    local chunk,problem=loadstring(source,"@duyvip453/"..name)
    if not chunk then error(name..": "..tostring(problem),0) end
    return chunk
end
local featureChunk=loadModule("psx.lua",state and state.psxSource)
local settingsChunk=loadModule("setting.lua",state and state.settingSource)
local previous=env.DuyDuyPSXController
if previous and previous.Stop then previous.Stop() end
local psxContext=state and state.psxContext or {}
if type(psxContext)~="table" then psxContext={} end
if psxContext.startedAt==nil then psxContext.startedAt=scriptStartedAt end
psxContext.launchConfig=launchConfig
psxContext.rawBase=RAW_BASE
if state and type(state.override)=="function"then psxContext.override=state.override end
local settingsFactory=settingsChunk()
assert(type(settingsFactory)=="function","setting.lua must return a feature factory")
local settings=settingsFactory(psxContext)
if settings.Redirecting then
    if state and state.onCleanup then state.onCleanup(settings.Stop) end
    return settings
end
local featureFactory=featureChunk()
assert(type(featureFactory)=="function","psx.lua must return a feature factory")
local features=featureFactory(psxContext)
assert(type(features)=="table" and type(features.Stop)=="function",
    "psx.lua must return features and Stop")
assert(type(settings)=="table" and type(settings.Stop)=="function","setting.lua must return features and Stop")
local foregroundStop=features.Stop
for id,value in pairs(settings.Defaults) do
    features.Defaults[id]=value
    features[id]=settings[id]
end
function features.Stop()
    settings.Stop()
    foregroundStop()
end
for public,old in pairs(controlNames) do
    features[public]=features[old]
    features.Defaults[public]=features.Defaults[old]
    if public~=old then features.Defaults[old]=nil end
end
features.Defaults.PSXMode=playMode=="normal" and "Normal" or "Kaitun"
local applyMode
features.PSXMode={duy=function(value)if applyMode then applyMode(value:lower()) end end}
-- [UI-04] RUNTIME — thay bản cũ, auto-save, API và dọn UI/worker khi đóng
local savedControls = loadConfig()
local registry = createRegistry(nil)
-- Mode chỉ điều khiển từ launcher/API; vẫn qua registry để giữ launcher cũ.
do
    local control={value={features.Defaults.PSXMode},options={"Normal","Kaitun"},multiSelect=false}
    function control:Set(value)self.value={type(value)=="table" and value[1] or value}end
    registry:Register("PSXMode","dropdown",control,function(value)features.PSXMode.duy(value)end,
        {name="Play mode",tab="external"})
end
-- Setting controls are now visible at the bottom, using this same registry.
-- Compatibility with saved launchers: the old count flag remains accepted,
-- but is fixed at three and has no visible input anymore.
do
    local control={value=3}
    function control:Set(_value) self.value=3 end
    registry:Register("PSXDeleteCount","input",control,function()features.PSXDeleteCount.duy(3)end,
        {name="Delete 3 pets when full",tab="DELETE PETS"})
end
local connections, registered = {}, {}
local restoring = true
local saveJob
local gui = Instance.new("ScreenGui")
gui.Name = "DuyDuyPSXAdminCommand"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.ScreenInsets = Enum.ScreenInsets.None
gui.DisplayOrder = 1500
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
local controller = {gui=gui,registry=registry,configPath=configPath,stopped=false}


local function cancelSave()
    if saveJob then pcall(task.cancel,saveJob); saveJob=nil end
end
local function saveNow()
    cancelSave()
    return writeConfig(registry:Snapshot())
end
local function scheduleSave()
    if restoring or controller.stopped then return end
    cancelSave()
    saveJob = task.delay(0.35,function()
        saveJob=nil
        if not controller.stopped then writeConfig(registry:Snapshot()) end
    end)
end
local originalSet = registry.Set
local originalGet = registry.Get
local originalApply = registry.Apply
function registry:Apply(values,phase) return originalApply(self,normalizeControls(values),phase) end
function registry:Get(id) return originalGet(self,legacyNames[id] or id) end
function registry:Set(id,value)
    assert(not controller.stopped,"Duy Duy UI has stopped")
    local result = originalSet(self,legacyNames[id] or id,value)
    scheduleSave()
    return result
end
function registry:Save()
    assert(not controller.stopped,"Duy Duy UI has stopped")
    return saveNow()
end
local function stop()
    if controller.stopped then return end
    controller.stopped = true
    registry.ready = false
    local ok = pcall(features.Stop)
    if not ok then warn("[Duy Duy] Feature cleanup failed.") end
    -- Giữ lựa chọn đã lưu; dừng worker không phải là người dùng tắt toggle.
    if not restoring then saveNow() else cancelSave() end
    for _,connection in ipairs(connections) do connection:Disconnect() end
    table.clear(connections)
    for _,id in ipairs(registered) do registry:Unregister(id) end
    table.clear(registered)
    gui:Destroy()
    if controller.window then controller.window:Unload()end
end
controller.Stop = stop
controller.features=features
env.DuyDuyPSXController = controller
env.DuyDuyPSXUI = registry
if state and state.onCleanup then state.onCleanup(stop) end
connections[#connections+1] = gui.Destroying:Connect(stop)

-- ============================================================================
-- [UI-05] NATIVE TEMPLATES — chờ giao diện game tải xong, lỗi có cleanup
local rayWindow
local function buildUI()
local raySource=state and state.rayfieldSource or game:HttpGet("https://sirius.menu/gen2")
assert(not controller.stopped,"PSX UI initialization was replaced")
local Rayfield=assert(loadstring(raySource,"@Rayfield"))()
rayWindow=Rayfield:CreateWindow({name="Duy Duy PSX",subtitle="PSX",sidebarLayout=true,showName="PSX",configuration={autoSave=false,autoLoad=false}})
if controller.stopped then rayWindow:Unload();error("PSX UI initialization was replaced")end
local originalUnload=rayWindow.Unload
local unloading=false
function rayWindow:Unload()
    if unloading then return end
    unloading=true
    stop()
    originalUnload(self)
end
local currentTab,currentTabName
controller.widgets={}
controller.tabs={}
local function resize() end
local pg=player:WaitForChild("PlayerGui")
local function createSection(caption)
    currentTabName=caption
    currentTab=rayWindow:CreateTab({name=caption})
    controller.tabs[caption]=currentTab
    if caption=="FARM" then currentTab:Select() end
end
local function bind(id,kind,caption,values,multiple,minimum,maximum)
    local c={value=features.Defaults[id],options=values,multiSelect=multiple==true}
    local labels=kind=="dropdown"and features.DropdownLabels(id)or{}
    local reverse,displayOptions={},{}
    for _,value in ipairs(values or{})do
        local label=labels[value]or value
        reverse[label]=value;displayOptions[#displayOptions+1]=label
    end
    local function display(value)
        if type(value)=="table"then local t={};for _,v in ipairs(value)do t[#t+1]=labels[v]or v end;return t end
        return labels[value]or value
    end
    local widget,busy
    function c:Set(value)
        if kind=="dropdown" then
            self.value=type(value)=="table" and table.clone(value) or {value}
        elseif kind=="input" then
            local n=assert(tonumber(value),"Expected a number")
            self.value=math.clamp(math.floor(n),minimum,maximum)
        else self.value=value end
        if widget then
            busy=true
            if kind=="input" then widget:Set(tostring(self.value),true)
            elseif kind=="dropdown" then widget:Set(display(multiple and self.value or self.value[1]),true)
            else widget:Set(self.value,true) end
            busy=false
        end
    end
    registry:Register(id,kind,c,function(value)
        features[id].duy(value,features)
        if value==true and id=="PSXAutoHatch"then registry:Set("PSXAutoHatchSelected",false)end
        if value==true and id=="PSXAutoHatchSelected"then registry:Set("PSXAutoHatch",false)end
    end,{name=caption,tab=currentTabName})
    registered[#registered+1]=id
    local function changed(value)
        if busy or restoring then return end
        if kind=="dropdown"and not multiple then value=reverse[value]or value end
        registry:Set(id,value)
    end
    if kind=="toggle" then widget=currentTab:CreateToggle({name=caption,value=false,callback=changed,flag=id,forgetState=true})
    elseif kind=="input" then widget=currentTab:CreateInput({name=caption,value=tostring(c.value or minimum),numeric=true,min=minimum,max=maximum,callback=changed,flag=id,forgetState=true})
    else widget=currentTab:CreateDropdown({name=caption,options=displayOptions,multiSelect=multiple==true,value=multiple and {} or displayOptions[1],callback=changed,flag=id,forgetState=true}) end
    controller.widgets[id]=widget
end
local function createToggle(id,caption)bind(id,"toggle",caption)end
local function createInput(id,caption,min,max)bind(id,"input",caption,nil,false,min,max)end
local function createDropdown(id,caption,values,multiple)bind(id,"dropdown",caption,values,multiple)end
local function createButton(id,caption)
    local callback=function()return features[id].duy()end
    local widget=currentTab:CreateButton({name=caption,callback=callback})
    registry:Register(id,"button",widget,callback,{name=caption,tab=currentTabName})
    registered[#registered+1]=id;controller.widgets[id]=widget
end
features.SetHopConfigReader(function()return registry:Snapshot()end)
controller.window=rayWindow
controller.uiLibrary="Rayfield Gen2"
connections[#connections+1]=gui.Destroying:Connect(function()
    local window=rayWindow
    rayWindow=nil
    if window then window:Unload()end
end)

-- [UI-14] STARTUP CONFIG — gộp saved/launcher trước khi kích hoạt nút
applyMode=function(mode)
    if mode==playMode then return end
    assert(mode=="normal" or mode=="kaitun","Invalid mode")
    saveNow()
    -- Pause before changing the profile so no old task keeps running midway.
    for id in pairs(workerFlags) do registry:Set(id,false) end
    registry:Set("PSXAutoFarmChest",false)
    registry:Set("PSXAutoGingerbreadChest",false)
    registry:Set("PSXAutoIndex",false)
    registry:Set("PSXAutoHatchSelected",false)
    playMode=mode
    launchConfig.mode=mode

    local profile=normalizeControls(savedProfiles[mode] or {})
    for id in pairs(workerFlags)do if profile[id]==nil then profile[id]=mode=="kaitun"end end
    profile.PSXMode=mode=="normal" and "Normal" or "Kaitun"
    migrateHatchControls(profile,profile.PSXAutoHatchSelected~=nil)
    registry:Apply(profile)
    scheduleSave()
end
local function finish()
    -- Chỉ áp cấu hình sau khi đã tạo hết control, và đã hợp nhất override.
    local known, merged = {}, table.clone(features.Defaults or {})
    if playMode=="kaitun" then for id in pairs(workerFlags) do merged[id]=true end end
    for _,entry in ipairs(registry:List()) do
        known[entry.id] = entry.type
        local value = savedControls[entry.id]
        local modeWorker=workerFlags[entry.id]or entry.id=="PSXAutoFarmChest"or entry.id=="PSXAutoIndex"or entry.id=="PSXAutoGingerbreadChest"or entry.id=="PSXAutoHatchSelected"
        if entry.type~="button" and value~=nil and (not modeWorker or savedMode==playMode) then
            if entry.type~="toggle" or type(value)=="boolean" then merged[entry.id]=value end
        end
    end
    local ok, problem = pcall(function()
        local selectedSpecified=savedControls.PSXAutoHatchSelected~=nil
        local newOverride,autoOverride,eggOverride=false,false,false
        for _,key in ipairs({"controls","toggles","flags"}) do
            local values = launchConfig[key]
            if values~=nil then
                assert(type(values)=="table",key.." must be a table")
                for id,value in pairs(normalizeControls(values)) do
                    assert(known[id] and known[id]~="button","Unknown config flag: "..tostring(id))
                    merged[id] = value
                    if id=="PSXAutoHatchSelected"then newOverride=true end
                    if id=="PSXAutoHatch"then autoOverride=true end
                    if id=="PSXHatchEgg"then eggOverride=true end
                end
            end
        end
        if newOverride then selectedSpecified=true elseif autoOverride and eggOverride then selectedSpecified=false end
        migrateHatchControls(merged,selectedSpecified)
        merged.PSXMode=playMode=="normal" and "Normal" or "Kaitun"
        registry:Apply(merged)
        local actions={}
        for _,action in ipairs(launchConfig.actions or {}) do
            local id=type(action)=="table" and action.set
            id=legacyNames[id] or id
            actions[#actions+1]=action
        end
        registry:Run(actions)
    end)
    if not ok then stop(); error(problem) end
    if controller.stopped then return controller end
    restoring = false
    registry.ready = true
    gui.Parent = pg
    resize()
    saveNow()
    return controller
end

-- 5. KHAI BÁO CONTROL — thêm/sửa nút thường xuyên tại cuối file.
-- ============================================================================
-- [UI-15] EDIT HERE: KHAI BÁO NÚT — logic cùng tên đặt trong psx.lua
-- ==================== PSX CONTROLS ====================
createSection("FARM")
createDropdown("PSXBreakerPriority","Choose breaker by",{"Nearest","Highest HP","Lowest HP"})
createToggle("PSXUseTeleport","Teleport (off = Walk)")
createToggle("PSXAutoFarm","Auto Farm")
createDropdown("PSXFarmZone","Farm zone",features.FarmZones())
createToggle("PSXAutoOpenZone","Auto Open Zone")
currentTab:CreateSection({name="Farm Chest"})
createDropdown("PSXChestSelection","Chest",{"Magma Chest","Enchanted Chest","Alien Chest","Grand Heaven Chest"})
createToggle("PSXAutoFarmChest","Auto Farm Chest")
createToggle("PSXAutoGingerbreadChest","Auto Gingerbread Chest")

createSection("HATCH")
currentTab:CreateSection({name="Hatch Per Zone"})
createDropdown("PSXEggSelection","Per-zone egg slot",{"Egg 1","Egg 2","Gold Egg 1","Gold Egg 2"})
createInput("PSXHatchPetsPerZone","Pets to hatch per zone",1,10000)
createToggle("PSXAutoHatch","Auto Hatch Per Zone")
currentTab:CreateSection({name="Hatch Selected Egg"})
createDropdown("PSXHatchEgg","Choose egg",features.HatchEggs())
createToggle("PSXAutoHatchSelected","Auto Hatch Selected Egg")
currentTab:CreateSection({name="Pet Index"})
createToggle("PSXAutoIndex","Auto Index (Normal / Gold / Rainbow)")

createSection("DELETE PETS")
createToggle("PSXDeletePetWhenFull","Delete 3 pets when full")

createSection("SETTINGS")
createDropdown("PSXPotionList","Potions",{"Triple Coins","Triple Damage","Triple Diamonds","Super Lucky","Ultra Lucky"},true)
createToggle("PSXAutoUsePotion","Auto Use Potion")
createDropdown("PSXUpgradeList","Choose upgrades",{"Pet Strength","Pet Walkspeed","Player Walkspeed","More Diamonds","Pet Storage","Orb Pickup Distance"},true)
createToggle("PSXAutoUpgrades","Auto Upgrades")
createToggle("PSXFastPetMovement","Fast pet movement")
createToggle("PSXAutoCollectOrbs","Auto Collect Orbs")
currentTab:CreateSection({name="Servers"})
createButton("PSXHopLow","Hop to lowest population")
createButton("PSXHopHigh","Hop to highest population")

createSection("STATS")
local statsCells={}
for _,row in ipairs(features.StatsRows())do
    local data=row
    local textLabel
    local widget=currentTab:CreateCustom({name=data.name,value=data.value,forgetState=true,height=66,
        render=function(frame)
            local image=Instance.new("ImageLabel")
            image.Size=UDim2.fromOffset(44,44);image.Position=UDim2.new(0,10,0.5,-22)
            image.BackgroundTransparency=1;image.ScaleType=Enum.ScaleType.Fit
            if data.icon:find("rbxassetid://",1,true)then image.Image=data.icon end
            image.Parent=frame
            if image.Image==""then
                local glyph=Instance.new("TextLabel")
                glyph.Size=image.Size;glyph.Position=image.Position;glyph.BackgroundTransparency=1
                glyph.Text=data.id=="zones"and "Z"or data.id=="index"and "I"or "x3"
                glyph.Font=Enum.Font.GothamBold;glyph.TextSize=24;glyph.TextColor3=Color3.fromRGB(154,211,255)
                glyph.Parent=frame
            end
            local title=Instance.new("TextLabel")
            title.Size=UDim2.new(1,-74,0,22);title.Position=UDim2.fromOffset(66,9)
            title.BackgroundTransparency=1;title.TextXAlignment=Enum.TextXAlignment.Left
            title.Font=Enum.Font.GothamBold;title.TextSize=14;title.Text=data.name
            title.TextColor3=Color3.fromRGB(225,229,240);title.Parent=frame
            textLabel=Instance.new("TextLabel")
            textLabel.Size=UDim2.new(1,-74,0,22);textLabel.Position=UDim2.fromOffset(66,32)
            textLabel.BackgroundTransparency=1;textLabel.TextXAlignment=Enum.TextXAlignment.Left
            textLabel.Font=Enum.Font.Gotham;textLabel.TextSize=14;textLabel.Text=data.value
            textLabel.TextColor3=Color3.fromRGB(154,211,255);textLabel.Parent=frame
        end,
        update=function(_,value)if textLabel then textLabel.Text=value end end})
    statsCells[data.id]=widget
end
task.defer(function()
    while not controller.stopped do
        local ok,rows=pcall(features.StatsRows)
        if ok then for _,row in ipairs(rows)do local widget=statsCells[row.id];if widget then widget:Set(row.value,true)end end end
        task.wait(2)
    end
end)

-- Hoàn tất: đọc config đã lưu, áp launcher, hiện giao diện và tự lưu.
return finish()
end

-- [UI-16] BOOTSTRAP GUARD — lỗi khởi tạo phải dọn bản chưa hoàn tất
local built, result = pcall(buildUI)
if not built then stop(); error(result) end
return result
