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
if env.DuyDuyPSXCamp and env.DuyDuyPSXCamp.Stop then env.DuyDuyPSXCamp.Stop()end
local launchConfig = env.DuyDuyPSXConfig
env.DuyDuyPSXConfig = nil
if type(launchConfig)~="table" then launchConfig = {} end
-- Private relay credentials stay in memory/queued launcher, outside UI config files.
if type(launchConfig.relay)=="table"then env.DuyDuyPSXRelayPrivate=launchConfig.relay
elseif type(env.DuyDuyPSXRelayPrivate)=="table"then launchConfig.relay=env.DuyDuyPSXRelayPrivate end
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
if previous and previous.Stop then
    local ok,problem=pcall(previous.Stop)
    if not ok then
        -- Old third-party UI cleanup can fail after its own game workers stopped.
        if previous.features and previous.features.Stop then pcall(previous.features.Stop)end
        local window=previous.window
        if window then
            for _,connection in ipairs(window.connections or{})do pcall(function()connection:Disconnect()end)end
            pcall(function()if window.screenGui then window.screenGui:Destroy()end end)
        end
        warn("[PSX UI] Previous interface cleanup failed: "..tostring(problem))
    end
end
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
-- A saved toggle alone cannot recreate a private password after a fresh join.
if not(launchConfig.relay and type(launchConfig.relay.key)=="string"and #launchConfig.relay.key>0)then
    savedControls.PSXAutoHop=false
end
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
end
controller.Stop = stop
controller.features=features
env.DuyDuyPSXController = controller
env.DuyDuyPSXUI = registry
if state and state.onCleanup then state.onCleanup(stop) end
connections[#connections+1] = gui.Destroying:Connect(stop)

-- ============================================================================
-- [UI-05] NATIVE TEMPLATES — chờ giao diện game tải xong, lỗi có cleanup
local function buildUI()
local pg = player:WaitForChild("PlayerGui")
-- [UI-STYLE-PS99] Frozen PS99 style from the event/rank reference.
-- Assets/colors were recorded from HatchSettings and Message on PS99.
-- This UI never reads the PSX panel or button templates.
local templateStorage=Instance.new("Folder")
templateStorage.Name="StyleTemplates"
templateStorage.Parent=gui
local panelTemplate=Instance.new("Frame")
panelTemplate.Name="PS99Panel"
panelTemplate.BackgroundColor3=Color3.new(1,1,1)
panelTemplate.Visible=false
panelTemplate.Parent=templateStorage
local corner=Instance.new("UICorner")
corner.CornerRadius=UDim.new(0.035,0)
corner.Parent=panelTemplate
local outline=Instance.new("UIStroke")
outline.Color=Color3.fromRGB(42,43,49)
outline.Thickness=4
outline.Parent=panelTemplate
local pattern=Instance.new("ImageLabel")
pattern.Name="background"
pattern.BackgroundTransparency=1
pattern.Size=UDim2.fromScale(1,1)
pattern.Image="rbxassetid://13581793331"
pattern.ImageColor3=Color3.fromRGB(20,58,67)
pattern.ImageTransparency=0.95
pattern.ScaleType=Enum.ScaleType.Tile
pattern.TileSize=UDim2.fromOffset(256,256)
pattern.Parent=panelTemplate
corner:Clone().Parent=pattern
local panelShadow=Instance.new("ImageLabel")
panelShadow.Name="shadow"
panelShadow.BackgroundTransparency=1
panelShadow.Image="rbxassetid://14001321443"
panelShadow.ImageColor3=Color3.new(0,0,0)
panelShadow.ImageTransparency=0.75
panelShadow.ScaleType=Enum.ScaleType.Slice
panelShadow.SliceCenter=Rect.new(50,50,150,150)
panelShadow.Parent=panelTemplate
local titleTemplate=Instance.new("TextLabel")
titleTemplate.Name="Title"
titleTemplate.BackgroundTransparency=1
titleTemplate.Font=Enum.Font.FredokaOne
titleTemplate.TextColor3=Color3.new(1,1,1)
titleTemplate.TextScaled=true
titleTemplate.Parent=panelTemplate
local titleOutline=Instance.new("UIStroke")
titleOutline.Color=Color3.fromRGB(42,43,49)
titleOutline.Thickness=2.5
titleOutline.Parent=titleTemplate
local function referenceButton(name,bottom,top)
    local source=Instance.new("ImageButton")
    source.Name=name
    source.Visible=false
    source.BackgroundTransparency=1
    source.Image="rbxassetid://14423621163"
    source.ScaleType=Enum.ScaleType.Slice
    source.SliceCenter=Rect.new(20,20,80,80)
    source.SliceScale=0.65
    source.AutoButtonColor=true
    source.Parent=templateStorage
    local gradient=Instance.new("UIGradient")
    gradient.Color=ColorSequence.new(bottom,top)
    gradient.Rotation=-90
    gradient.Parent=source
    local label=titleTemplate:Clone()
    label.Name="TextLabel"
    label.Size=UDim2.fromScale(1,1)
    label.Parent=source
    return source
end
local redTemplate=referenceButton("PS99Red",Color3.fromRGB(255,2,61),Color3.fromRGB(255,39,125))
local greenTemplate=referenceButton("PS99Green",Color3.fromRGB(92,239,0),Color3.fromRGB(163,253,28))
local blueTemplate=referenceButton("PS99Blue",Color3.fromRGB(0,139,255),Color3.fromRGB(69,211,255))
local dividerTemplate=nil

-- 3. STYLE / KHUNG NATIVE — giữ bố cục đã chốt.
-- [UI-06] STYLE HELPERS — clone hình thức, font, viền, gradient, header, button
local surface = Instance.new("Frame")
surface.Name = "Viewport"
surface.Size = UDim2.fromScale(1,1)
surface.BackgroundTransparency = 1
surface.BackgroundColor3 = Color3.new(1,1,1)
surface.Parent = gui

-- Chỉ sao chép các lớp hình thức, không mang mã game hay hành động gốc theo.
local function visualClone(source)
    local copy = source:Clone()
    for _, object in ipairs(copy:GetDescendants()) do
        if object:IsA("LuaSourceContainer") then object:Destroy() end
    end
    return copy
end
local function decorate(frame, patterned, thickness)
    for _, child in ipairs(panelTemplate:GetChildren()) do
        if child:IsA("UICorner") or child:IsA("UIStroke")
            or (patterned and (child.Name == "background" or child.Name == "shadow" or child.Name == "pattern")) then
            local copy = visualClone(child)
            if copy:IsA("UIStroke") then copy.Thickness = thickness end
            copy.Parent = frame
        end
    end
end
local function frame(parent, name, x, y, w, h, patterned, thickness)
    local box = Instance.new("Frame")
    box.Name = name
    box.BackgroundColor3 = panelTemplate.BackgroundColor3
    box.BorderSizePixel = 0
    box.Position = UDim2.fromOffset(x,y)
    box.Size = UDim2.fromOffset(w,h)
    box.ClipsDescendants = false
    box.Parent = parent
    decorate(box, patterned, thickness or 2)
    return box
end
local function text(parent, value, x, y, w, h, dark)
    local label = visualClone(titleTemplate)
    for _, child in ipairs(label:GetChildren()) do
        if not child:IsA("UIStroke") then child:Destroy() end
    end
    label.Name = "Label"
    label.AnchorPoint = Vector2.zero
    label.Position = UDim2.fromOffset(x,y)
    label.Size = UDim2.fromOffset(w,h)
    label.Text = value
    label.TextScaled = true
    label.Visible = true
    label.BackgroundTransparency = 1
    label.ZIndex = 5
    if dark then
        label.TextColor3 = Color3.fromRGB(69,70,76)
        local outline = label:FindFirstChildOfClass("UIStroke")
        if outline then outline:Destroy() end
    else
        local outline = label:FindFirstChildOfClass("UIStroke")
        if outline then outline.Thickness = 2.5 end
    end
    label.Parent = parent
    return label
end
local function gradientFrom(source, destination)
    if source:IsA("ImageButton") and destination:IsA("ImageButton") then
        destination.Image=source.Image
        destination.ImageColor3=source.ImageColor3
    end
    for _, child in ipairs(destination:GetChildren()) do
        if child:IsA("UIGradient") then child:Destroy() end
    end
    local gradient = source:FindFirstChildOfClass("UIGradient")
    if gradient then gradient:Clone().Parent = destination end
end
local function header(parent, value, width)
    local strip = Instance.new("Frame")
    strip.Name = "Heading"
    strip.BackgroundTransparency = 1
    strip.Size = UDim2.fromOffset(width,32)
    strip.ZIndex = 3
    strip.Parent = parent
    local titleWidth = math.min(width-72, math.max(150, (utf8.len(value) or #value)*13+12))
    local label = text(strip,value,(width-titleWidth)/2,4,titleWidth,24,true)
    label.TextXAlignment = Enum.TextXAlignment.Center
    local lineWidth = (width-titleWidth)/2-20
    for side=1,2 do
        local line = dividerTemplate and visualClone(dividerTemplate) or Instance.new("Frame")
        line.Name = "Divider"..side
        line.AnchorPoint = Vector2.new(0,0.5)
        line.Position = UDim2.fromOffset(side==1 and 8 or (width+titleWidth)/2+12,16)
        line.Size = UDim2.fromOffset(lineWidth,2)
        line.BorderSizePixel = 0
        line.ZIndex = 3
        if not dividerTemplate then
            line.BackgroundColor3 = Color3.new(0,0,0)
            line.BackgroundTransparency = 0.9
        end
        line.Parent = strip
    end
end
local function group(parent, name, x, y, w, h)
    local box = Instance.new("Frame")
    box.Name = name
    box.BackgroundTransparency = 1
    box.Position = UDim2.fromOffset(x,y)
    box.Size = UDim2.fromOffset(w,h)
    box.Parent = parent
    return box
end
local function button(parent, source, name, caption, x, y, w, h)
    local copy = visualClone(source)
    for _, child in ipairs(copy:GetChildren()) do
        if not child:IsA("UIGradient") and not child:IsA("UICorner") and not child:IsA("UIStroke") and child.Name ~= "TextLabel" then child:Destroy() end
    end
    copy.Name = name
    copy.AnchorPoint = Vector2.zero
    copy.Position = UDim2.fromOffset(x,y)
    copy.Size = UDim2.fromOffset(w,h)
    copy.Visible = true
    copy.Active = true
    copy.Selectable = true
    copy.ZIndex = 10
    copy.SliceScale = 0.65
    local label = copy:FindFirstChild("TextLabel")
    assert(label and label:IsA("TextLabel"), "Native button template is missing its label")
    label.Text = caption
    copy.Parent = parent
    return copy, label
end

-- [UI-07] MAIN PANEL — kích thước, căn tâm, bóng và co giãn màn hình
local panel = frame(surface,"Panel",0,0,740,460,true,4)
panel.AnchorPoint = Vector2.new(0.5,0.5)
panel.Position = UDim2.fromScale(0.5,0.5)
local scale = Instance.new("UIScale")
scale.Parent = panel
-- Bóng là sibling phía sau, tránh phủ xám lên nền trắng của panel.
local shadow = panel:FindFirstChild("shadow")
local shadowScale
if shadow and shadow:IsA("ImageLabel") then
    shadow.Name = "PanelShadow"
    shadow.AnchorPoint = panel.AnchorPoint
    shadow.Position = panel.Position
    shadow.Size = UDim2.fromOffset(775,495)
    shadow.ZIndex = 0
    shadow.Parent = surface
    shadowScale = Instance.new("UIScale")
    shadowScale.Parent = shadow
end
local function resize()
    local size = surface.AbsoluteSize
    scale.Scale = math.min(0.9,(size.X-40)/740,(size.Y-100)/460)
    scale.Scale = math.max(0.1,scale.Scale)
    if shadowScale then shadowScale.Scale = scale.Scale end
end
connections[#connections+1] = surface:GetPropertyChangedSignal("AbsoluteSize"):Connect(resize)

-- [UI-VISIBILITY] Both modes can hide/reopen the panel.
do
    local hideButton=button(panel,blueTemplate,"HideUI","−",622,8,48,38)
    local closeButton=button(panel,redTemplate,"CloseUI","X",674,8,48,38)
    local showButton=button(surface,greenTemplate,"ShowUI","PSX",0,0,64,38)
    local showLabel=showButton:FindFirstChild("TextLabel")
    if showLabel then showLabel.TextScaled=false;showLabel.TextSize=20 end
    showButton.AnchorPoint=Vector2.new(0.5,1)
    showButton.Position=UDim2.new(0.5,0,1,-112)
    showButton.Visible=false
    local function setVisible(visible)
        panel.Visible=visible
        if shadow then shadow.Visible=visible end
        showButton.Visible=not visible
    end
    for id,callback in pairs({
        HideUI=function()setVisible(false)end,
        ShowUI=function()setVisible(true)end,
    }) do
        registry:Register(id,"button",{},callback,{name=id,tab="Window"})
        registered[#registered+1]=id
    end
    connections[#connections+1]=hideButton.Activated:Connect(function()registry:Press("HideUI")end)
    connections[#connections+1]=showButton.Activated:Connect(function()registry:Press("ShowUI")end)
    connections[#connections+1]=closeButton.Activated:Connect(stop)
end

-- Tiêu đề và SideIcon giống Inventory: nổi trực tiếp trên mép, không có nền badge.
-- [UI-08] BRAND — ảnh pet, khoảng cách và chữ Admin Command
local badge = group(panel,"Brand",8,-31,350,64)
badge.ZIndex = 20
local logoImage="rbxassetid://14968191202"
local logo = Instance.new("ImageLabel")
logo.Name = "PetLogo"
logo.Image = logoImage
logo.BackgroundTransparency = 1
logo.AnchorPoint = Vector2.zero
logo.Position = UDim2.fromOffset(-17,-13)
logo.Size = UDim2.fromOffset(83,83)
logo.ScaleType = Enum.ScaleType.Fit
logo.ZIndex = 22
logo.Parent = badge
local name = text(badge,"Duy Duy PSX",73,11,263,42)
name.ZIndex = 22
name.TextXAlignment = Enum.TextXAlignment.Left

-- Một vùng cuộn chung cho toàn bộ nội dung; logo/tên/nút đóng giữ cố định.
-- [UI-09] SCROLL — chỉ một vùng cuộn chung, không tạo cuộn lồng
local scroll = Instance.new("ScrollingFrame")
scroll.Name = "Content"
scroll.BackgroundTransparency = 1
scroll.BorderSizePixel = 0
scroll.Position = UDim2.fromOffset(20,52)
scroll.Size = UDim2.new(1,-40,1,-72)
scroll.CanvasSize = UDim2.fromOffset(0,0)
scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
scroll.ScrollingDirection = Enum.ScrollingDirection.Y
scroll.ElasticBehavior = Enum.ElasticBehavior.WhenScrollable
scroll.VerticalScrollBarInset = Enum.ScrollBarInset.Always
scroll.ScrollBarThickness = 5
scroll.ScrollBarImageColor3 = Color3.fromRGB(100,102,110)
scroll.ScrollBarImageTransparency = 0.45
scroll.Active = true
scroll.ClipsDescendants = true
scroll.Parent = panel

-- Information 1 reads currency data; Information 2 remains available.
-- [UI-10] INFORMATION — chỉ dựng nhãn; dữ liệu/tính toán nằm ở ST-INFO1/2.
local informationLabels={}
local informationBoxes={}
local rowCounts={2,1}
for index=1,2 do
    local box = group(scroll,"Information"..index,(index-1)*352,0,336,0)
    box.AutomaticSize=Enum.AutomaticSize.Y
    informationBoxes[index]=box
    header(box,"INFORMATION "..index,336)
    informationLabels[index]={}
    local rows=group(box,"Rows",8,36,320,0)
    rows.AutomaticSize=Enum.AutomaticSize.Y
    local layout=Instance.new("UIListLayout")
    layout.Padding=UDim.new(0,6)
    layout.SortOrder=Enum.SortOrder.LayoutOrder
    layout.Parent=rows
    for row=1,rowCounts[index] do
        local label=text(rows,"",0,0,320,24,true)
        label.Name="Row"..row
        label.LayoutOrder=row
        label.AutomaticSize=Enum.AutomaticSize.Y
        label.TextScaled=false
        label.TextSize=20
        if index==2 and row==8 then label.TextSize=15 end
        label.TextWrapped=true
        label.RichText=true
        label.TextXAlignment=Enum.TextXAlignment.Left
        label.TextYAlignment=Enum.TextYAlignment.Top
        informationLabels[index][row]=label
    end
end

-- Read-only display of the pets currently equipped by the player.
-- [UI-11] INVENTORY — sprite native, số lượng góc phải, tên đầy đủ xuống dòng.
local inventory = group(scroll,"Inventory",0,266,688,0)
inventory.AutomaticSize=Enum.AutomaticSize.Y
header(inventory,"CHECK INVENTORY",688)
local hint = text(inventory,"Waiting for equipped pets...",20,36,648,24,true)
hint.TextScaled=false
hint.TextSize=17
hint.TextXAlignment = Enum.TextXAlignment.Center
hint.TextColor3 = Color3.fromRGB(135,137,144)
local petList=group(inventory,"Pets",0,66,688,0)
petList.AutomaticSize=Enum.AutomaticSize.Y
local petGrid=Instance.new("UIGridLayout")
petGrid.CellSize=UDim2.new(0.25,-12,0,122)
petGrid.CellPadding=UDim2.fromOffset(16,12)
petGrid.FillDirectionMaxCells=4
petGrid.SortOrder=Enum.SortOrder.LayoutOrder
petGrid.Parent=petList

-- [UI-11-DATA] One snapshot per second while visible; reuse cards by UID.
-- All game reads stay in psx.lua, with no per-pet network requests.
local petCards={}
local function formatAmount(value)
    if type(value)~="number" or value~=value or math.abs(value)==math.huge then return "Wait..." end
    return tostring(math.floor(value)):reverse():gsub("(%d%d%d)","%1,"):reverse():gsub("^,","")
end
local function refreshStats()
    if type(features.StatsSnapshot)~="function" then
        informationLabels[1][1].Text="Diamonds: waiting for data"
        informationLabels[1][2].Text="Coins: waiting for data"
        hint.Text="Stats reader missing in this run. Reload the latest launcher."
        controller.statsError="psx.lua in this run has no StatsSnapshot"
        return
    end
    local snapshot=features.StatsSnapshot()
    if controller.stopped or not snapshot then return end
    informationLabels[1][1].Text="Diamonds: "..formatAmount(snapshot.diamonds)
    informationLabels[1][2].Text=(snapshot.coinName or "Coins")..": "..formatAmount(snapshot.coins)
    local seen={}
    for index,pet in ipairs(snapshot.pets or {}) do
        seen[pet.uid]=true
        local card=petCards[pet.uid]
        if not card then
            local slot=group(petList,"Pet_"..pet.uid,0,0,160,122)
            local icon=Instance.new("ImageLabel")
            icon.Name="PetIcon";icon.BackgroundTransparency=1
            icon.Size=UDim2.fromOffset(64,64);icon.Position=UDim2.new(0.5,-32,0,6)
            icon.ScaleType=Enum.ScaleType.Fit;icon.Parent=slot
            local label=text(slot,"",4,76,152,42,true)
            label.Size=UDim2.new(1,-8,0,42)
            label.TextScaled=false;label.TextSize=15;label.TextWrapped=true
            card={slot=slot,icon=icon,label=label}
            petCards[pet.uid]=card
        end
        card.slot.LayoutOrder=index
        card.label.Text=pet.name
        card.icon.Image=pet.icon or ""
        local gradient=card.icon:FindFirstChildOfClass("UIGradient")
        if pet.rainbow and not gradient then
            gradient=Instance.new("UIGradient")
            gradient.Color=ColorSequence.new({ColorSequenceKeypoint.new(0,Color3.fromRGB(255,100,110)),
                ColorSequenceKeypoint.new(0.5,Color3.fromRGB(120,255,150)),ColorSequenceKeypoint.new(1,Color3.fromRGB(110,160,255))})
            gradient.Parent=card.icon
        elseif not pet.rainbow and gradient then gradient:Destroy() end
    end
    for uid,card in pairs(petCards) do
        if not seen[uid] then card.slot:Destroy();petCards[uid]=nil end
    end
    hint.Text="Equipped pets: "..tostring(#(snapshot.pets or {}))
end
local statsElapsed=1
local statsBusy=false
connections[#connections+1]=game:GetService("RunService").Heartbeat:Connect(function(dt)
    if controller.stopped or not panel.Visible or statsBusy then return end
    statsElapsed+=dt
    if statsElapsed<1 then return end
    statsElapsed=0;statsBusy=true
    local ok,problem=pcall(refreshStats)
    statsBusy=false
    if not ok and not controller.stopped then
        hint.Text="Waiting for PSX data..."
        if controller.statsError~=tostring(problem) then warn("[PSX stats] "..tostring(problem)) end
        controller.statsError=tostring(problem)
    elseif ok and type(features.StatsSnapshot)=="function" then controller.statsError=nil end
end)

-- Vùng chức năng; logic thực tế nằm trong psx.lua (GitHub: psx.lua).
-- [UI-12] FUNCTIONS LAYOUT — grid và tự tăng chiều dài nội dung
local functions = group(scroll,"Functions",0,354,688,0)
functions.AutomaticSize = Enum.AutomaticSize.Y
header(functions,"FUNCTIONS",688)
local list = group(functions,"List",0,36,688,0)
list.AutomaticSize = Enum.AutomaticSize.Y
local padding = Instance.new("UIPadding")
padding.PaddingLeft = UDim.new(0,8)
padding.PaddingRight = UDim.new(0,8)
padding.PaddingBottom = UDim.new(0,6)
padding.Parent = list
local sectionsLayout=Instance.new("UIListLayout")
sectionsLayout.SortOrder=Enum.SortOrder.LayoutOrder
sectionsLayout.Padding=UDim.new(0,18)
sectionsLayout.Parent=list
local currentSection
local function nativeSection(caption)
    local section=group(list,caption,0,0,672,0)
    section.Size=UDim2.new(1,-16,0,0)
    section.AutomaticSize=Enum.AutomaticSize.Y
    section.LayoutOrder=#list:GetChildren()
    header(section,caption,656)
    currentSection=group(section,"Controls",0,40,656,0)
    currentSection.AutomaticSize=Enum.AutomaticSize.Y
    local layout=Instance.new("UIGridLayout")
    layout.SortOrder=Enum.SortOrder.LayoutOrder
    layout.CellSize=UDim2.new(0.5,-8,0,56)
    layout.CellPadding=UDim2.fromOffset(16,8)
    layout.FillDirectionMaxCells=2
    layout.Parent=currentSection
    return currentSection,section
end
local function repositionFunctions()
    local logicalHeight=inventory.AbsoluteSize.Y/math.max(0.1,scale.Scale)
    local y=inventory.Position.Y.Offset+logicalHeight+16
    if math.abs(functions.Position.Y.Offset-y)>0.5 then
        functions.Position=UDim2.fromOffset(0,y)
    end
end
connections[#connections+1]=inventory:GetPropertyChangedSignal("AbsoluteSize"):Connect(repositionFunctions)
connections[#connections+1]=inventory:GetPropertyChangedSignal("Position"):Connect(repositionFunctions)
local function repositionInventory()
    local height=math.max(informationBoxes[1].AbsoluteSize.Y,informationBoxes[2].AbsoluteSize.Y)
        /math.max(0.1,scale.Scale)
    local y=height+16
    if math.abs(inventory.Position.Y.Offset-y)>0.5 then inventory.Position=UDim2.fromOffset(0,y) end
end
for _,box in ipairs(informationBoxes) do
    connections[#connections+1]=box:GetPropertyChangedSignal("AbsoluteSize"):Connect(repositionInventory)
end

-- ============================================================================
-- 4. HÀM TẠO CONTROL — UI và script ngoài cùng đi qua registry.
-- Local control renderer for the original PSX panel; registry owns callbacks/state.
local customWindow={}
controller.tabs={}
controller.widgets={}
local openMenu
local function closeMenu()
    if openMenu then openMenu.Visible=false;openMenu=nil end
end
local function slotFor(section,name)
    local slot=group(section,name,0,0,320,56)
    slot.LayoutOrder=#section:GetChildren()
    return slot
end
local function captionFor(slot,value)
    local label=text(slot,value,4,4,176,48,true)
    label.TextScaled=false;label.TextSize=17;label.TextWrapped=true
    label.TextXAlignment=Enum.TextXAlignment.Left
    return label
end
local function toggleWidget(section,props)
    local slot=slotFor(section,props.flag or props.name)
    local caption=captionFor(slot,props.name)
    caption.Size=UDim2.new(1,-124,0,48)
    local toggle,label=button(slot,redTemplate,"Toggle","Off",206,8,108,40)
    toggle.AnchorPoint=Vector2.new(1,0);toggle.Position=UDim2.new(1,-6,0,8)
    label.TextScaled=false;label.TextSize=24
    local widget={value=false,instance=toggle}
    function widget:Set(value,silent)
        self.value=value==true;label.Text=self.value and "ON"or "Off"
        gradientFrom(self.value and greenTemplate or redTemplate,toggle)
        if not silent then props.callback(self.value)end
    end
    connections[#connections+1]=toggle.Activated:Connect(function()widget:Set(not widget.value)end)
    return widget
end
local function inputWidget(section,props)
    local slot=slotFor(section,props.flag or props.name)
    captionFor(slot,props.name)
    local box=Instance.new("TextBox")
    box.Name="Input";box.Size=UDim2.fromOffset(128,36);box.Position=UDim2.new(1,-134,0,10)
    box.BackgroundColor3=Color3.fromRGB(238,240,244);box.TextColor3=Color3.fromRGB(50,52,58)
    box.Font=Enum.Font.FredokaOne;box.TextSize=20;box.ClearTextOnFocus=false;box.Parent=slot
    local corner=Instance.new("UICorner");corner.CornerRadius=UDim.new(0,8);corner.Parent=box
    local widget={value=tostring(props.value),instance=box}
    function widget:Set(value,silent)
        self.value=tostring(value);box.Text=self.value
        if not silent then props.callback(self.value)end
    end
    widget:Set(props.value,true)
    connections[#connections+1]=box.FocusLost:Connect(function()
        local ok=pcall(props.callback,box.Text)
        if not ok then box.Text=widget.value end
    end)
    return widget
end
local function dropdownWidget(section,props)
    local slot=slotFor(section,props.flag or props.name)
    local caption=captionFor(slot,props.name)
    caption.Size=UDim2.new(1,-160,0,48)
    local select,label=button(slot,blueTemplate,"Select","",0,10,152,36)
    select.Position=UDim2.new(1,-158,0,10)
    label.TextScaled=false;label.TextSize=15;label.TextTruncate=Enum.TextTruncate.AtEnd
    local menu=frame(panel,"Options_"..(props.flag or props.name),0,0,600,math.min(346,70+#props.options*46),false,2)
    menu.AnchorPoint=Vector2.new(.5,.5);menu.Position=UDim2.fromScale(.5,.5);menu.Visible=false;menu.ZIndex=60
    local title=text(menu,props.name,14,8,516,32,true);title.TextScaled=false;title.TextSize=20;title.ZIndex=62
    local exit,exitLabel=button(menu,redTemplate,"Close","X",548,6,40,34)
    exit.ZIndex=62;exitLabel.ZIndex=63
    local list=Instance.new("ScrollingFrame")
    list.Name="Options";list.BackgroundTransparency=1;list.BorderSizePixel=0
    list.Position=UDim2.fromOffset(10,48);list.Size=UDim2.new(1,-20,1,-58)
    list.CanvasSize=UDim2.new();list.AutomaticCanvasSize=Enum.AutomaticSize.Y
    list.ScrollingDirection=Enum.ScrollingDirection.Y;list.ScrollBarThickness=5
    list.ZIndex=61;list.Parent=menu
    local layout=Instance.new("UIListLayout");layout.Padding=UDim.new(0,6)
    layout.SortOrder=Enum.SortOrder.LayoutOrder;layout.Parent=list
    local widget={value=props.value,instance=select,menu=menu,options=props.options}
    function widget:Set(value,silent)
        self.value=type(value)=="table"and table.clone(value)or value
        label.Text=props.multiSelect and tostring(#self.value).." selected"or tostring(self.value)
        if not silent then props.callback(self.value)end
    end
    widget:Set(props.value,true)
    connections[#connections+1]=exit.Activated:Connect(closeMenu)
    connections[#connections+1]=select.Activated:Connect(function()
        local show=not menu.Visible;closeMenu();menu.Visible=show;if show then openMenu=menu end
    end)
    for index,value in ipairs(props.options)do
        local option,optionLabel=button(list,blueTemplate,"Option"..index,value,0,0,564,40)
        option.Size=UDim2.new(1,-8,0,40);option.LayoutOrder=index;option.ZIndex=62
        optionLabel.ZIndex=63;optionLabel.TextScaled=false;optionLabel.TextSize=17;optionLabel.TextWrapped=true
        connections[#connections+1]=option.Activated:Connect(function()
            if props.multiSelect then
                local chosen=table.clone(widget.value)
                local at=table.find(chosen,value)
                if at then table.remove(chosen,at)else chosen[#chosen+1]=value end
                widget:Set(chosen)
            else widget:Set(value)end
            closeMenu()
        end)
    end
    return widget
end
function customWindow:CreateTab(props)
    local section,heading=nativeSection(props.name)
    local tab={section=section,heading=heading}
    function tab:Select()
        closeMenu()
        scroll.CanvasPosition=Vector2.new(0,math.max(0,scroll.CanvasPosition.Y+self.heading.AbsolutePosition.Y-scroll.AbsolutePosition.Y-8))
    end
    function tab:CreateSection(subProps)
        self.section=nativeSection(subProps.name)
    end
    function tab:CreateToggle(p)return toggleWidget(self.section,p)end
    function tab:CreateInput(p)return inputWidget(self.section,p)end
    function tab:CreateDropdown(p)return dropdownWidget(self.section,p)end
    function tab:CreateButton(p)
        local slot=slotFor(self.section,p.name)
        local action=button(slot,blueTemplate,"Action",p.name,4,8,308,40)
        connections[#connections+1]=action.Activated:Connect(p.callback)
        return {instance=action}
    end
    function tab:CreateCustom(p)
        local slot=slotFor(self.section,p.name)
        p.render(slot)
        local widget={value=p.value,instance=slot}
        function widget:Set(value)self.value=value;p.update(slot,value)end
        return widget
    end
    self.tabs=self.tabs or{};self.tabs[props.name]=tab
    return tab
end
function customWindow:Show()registry:Press("ShowUI")end
function customWindow:Hide()closeMenu();registry:Press("HideUI")end
function customWindow:Unload()stop()end
local currentTab,currentTabName
local function createSection(caption)
    currentTabName=caption;currentTab=customWindow:CreateTab({name=caption})
    controller.tabs[caption]=currentTab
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
    local callback=function()
        -- An explicit manual hop takes precedence over the relay worker.
        -- Use the registry so the checkbox and external Snapshot stay in sync.
        if (id=="PSXHopLow"or id=="PSXHopHigh")and registry:Get("PSXAutoHop")==true then
            registry:Set("PSXAutoHop",false)
        end
        return features[id].duy()
    end
    local widget=currentTab:CreateButton({name=caption,callback=callback})
    registry:Register(id,"button",widget,callback,{name=caption,tab=currentTabName})
    registered[#registered+1]=id;controller.widgets[id]=widget
end
features.SetHopConfigReader(function()return registry:Snapshot()end)
controller.window=customWindow
controller.uiLibrary="Custom PSX"

-- [UI-14] STARTUP CONFIG — gộp saved/launcher trước khi kích hoạt nút
applyMode=function(mode)
    if mode==playMode then return end
    assert(mode=="normal" or mode=="kaitun","Invalid mode")
    saveNow()
    -- Pause before changing the profile so no old task keeps running midway.
    for id in pairs(workerFlags) do registry:Set(id,false) end
    registry:Set("PSXAutoFarmChest",false)
    registry:Set("PSXAutoGingerbreadChest",false)
    registry:Set("PSXAutoHop",false)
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
        local modeWorker=workerFlags[entry.id]or entry.id=="PSXAutoHop"or entry.id=="PSXAutoFarmChest"or entry.id=="PSXAutoIndex"or entry.id=="PSXAutoGingerbreadChest"or entry.id=="PSXAutoHatchSelected"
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
createToggle("PSXAutoHop","Auto Hop Chest")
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
                glyph.Font=Enum.Font.GothamBold;glyph.TextSize=24;glyph.TextColor3=Color3.fromRGB(55,90,125)
                glyph.Parent=frame
            end
            local title=Instance.new("TextLabel")
            title.Size=UDim2.new(1,-74,0,22);title.Position=UDim2.fromOffset(66,9)
            title.BackgroundTransparency=1;title.TextXAlignment=Enum.TextXAlignment.Left
            title.Font=Enum.Font.GothamBold;title.TextSize=14;title.Text=data.name
            title.TextColor3=Color3.fromRGB(50,52,58);title.Parent=frame
            textLabel=Instance.new("TextLabel")
            textLabel.Size=UDim2.new(1,-74,0,22);textLabel.Position=UDim2.fromOffset(66,32)
            textLabel.BackgroundTransparency=1;textLabel.TextXAlignment=Enum.TextXAlignment.Left
            textLabel.Font=Enum.Font.Gotham;textLabel.TextSize=14;textLabel.Text=data.value
            textLabel.TextColor3=Color3.fromRGB(55,90,125);textLabel.Parent=frame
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
