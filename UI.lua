-- duyvip453/psx: local UI3.lua -> GitHub UI.lua.
-- Launcher: getgenv().DuyDuyPSXConfig = {}
-- Sau khi nạp: getgenv().DuyDuyPSXUI:Set("FlagName",true/false)
-- Config độc lập: duy duy psx/<UserId>/duy duy psx.json.
-- MỤC LỤC (Ctrl+F theo mã):
-- UI-00 Khởi chạy | UI-01 Registry | UI-02 Đọc/ghi config | UI-03 Tải PSX
-- UI-04 Runtime/auto-save/cleanup | UI-05 Mẫu native | UI-06 Hàm style
-- UI-07 Khung/resize | UI-08 Logo | UI-09 Cuộn chung | UI-10 Thông tin
-- UI-11 Inventory (trống) | UI-12 Bố cục chức năng | UI-13 Hàm tạo nút
-- UI-14 Áp config lúc mở | UI-15 KHAI BÁO NÚT | UI-16 Khởi tạo có cleanup
-- Hai vùng INFORMATION và CHECK INVENTORY chờ thiết kế dữ liệu PSX.
-- Tìm lỗi: không lưu -> UI-02/UI-04; sai bố cục -> UI-06..UI-12;
-- bấm không chạy -> UI-13 rồi logic AF-* trong psx.lua.
-- ============================================================================
-- [UI-00] KHỞI CHẠY / NHẬN CẤU HÌNH NGOÀI
local state = ...
-- Launcher: mode = "normal" hoặc "kaitun".
local DEFAULT_MODE = "normal"
local scriptStartedAt = os.clock()
local env = getgenv()
local launchConfig = env.DuyDuyPSXConfig
env.DuyDuyPSXConfig = nil
if type(launchConfig)~="table" then launchConfig = {} end
local playMode=tostring(launchConfig.mode or DEFAULT_MODE):lower()
assert(playMode=="normal" or playMode=="kaitun","mode must be normal or kaitun")
launchConfig.mode=playMode
local RAW_BASE = "https://raw.githubusercontent.com/duyvip453/psx/main/"
local moduleReload = "?reload="..tostring(os.time())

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
local function loadConfig()
    if type(disk.read)~="function" or type(disk.exists)~="function" then return {} end
    local ok, result = pcall(function()
        if not disk.exists(configPath) then return {} end
        local data = http:JSONDecode(disk.read(configPath))
        assert(type(data)=="table" and data.version==1 and type(data.controls)=="table")
        return data.controls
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
        disk.write(configPath,http:JSONEncode({version=1,controls=values}))
    end)
    if not ok then warn("[Duy Duy] Cannot write config file.") end
    return ok
end
-- [UI-03] LOAD MODULES — chỉ tải/biên dịch file, không kiểm marker/phiên bản.
-- Tải cả hai module trước khi dừng phiên cũ hoặc khởi tạo chức năng mới.
local function loadModule(name,providedSource)
    local source=providedSource
    if source==nil then
        local ok,value=pcall(game.HttpGet,game,RAW_BASE..name..moduleReload)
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
local featureFactory=featureChunk()
assert(type(featureFactory)=="function","psx.lua must return a feature factory")
local features=featureFactory(psxContext)
assert(type(features)=="table" and type(features.Stop)=="function",
    "psx.lua must return features and Stop")
local settingsFactory=settingsChunk()
assert(type(settingsFactory)=="function","setting.lua must return a feature factory")
local settings=settingsFactory(psxContext)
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
-- [UI-04] RUNTIME — thay bản cũ, auto-save, API và dọn UI/worker khi đóng
local savedControls = loadConfig()
local registry = createRegistry(nil)
-- Hidden background controls still use the same registry / external API.
for id,value in pairs(settings.Defaults) do
    local control={value=value}
    function control:Set(on) self.value=on end
    registry:Register(id,"toggle",control,function(on) settings[id].duy(on) end,{name=id,tab="Settings"})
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
function registry:Set(id,value)
    assert(not controller.stopped,"Duy Duy UI has stopped")
    local result = originalSet(self,id,value)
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
local dividerTemplate=nil

-- 3. STYLE / KHUNG NATIVE — giữ bố cục đã chốt.
-- [UI-06] STYLE HELPERS — clone hình thức, font, viền, gradient, header, button
local surface = Instance.new("Frame")
surface.Name = "Viewport"
surface.Size = UDim2.fromScale(1,1)
surface.BackgroundTransparency = playMode=="normal" and 1 or 0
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

-- [UI-VISIBILITY] Normal: ẩn bảng và mở lại bằng nút nhỏ trên hotbar.
if playMode=="normal" then
    local hideButton=button(panel,redTemplate,"HideUI","−",674,8,48,38)
    local showButton=button(surface,greenTemplate,"ShowUI","PSX",0,0,64,38)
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
local name = text(badge,"Admin Command",73,11,263,42)
name.ZIndex = 22
name.TextXAlignment = Enum.TextXAlignment.Left

-- Một vùng cuộn chung cho toàn bộ nội dung; logo/tên/nút đóng giữ cố định.
-- [UI-09] SCROLL — chỉ một vùng cuộn chung, không tạo cuộn lồng
local scroll = Instance.new("ScrollingFrame")
scroll.Name = "Content"
scroll.BackgroundTransparency = 1
scroll.BorderSizePixel = 0
scroll.Position = UDim2.fromOffset(20,34)
scroll.Size = UDim2.new(1,-40,1,-54)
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

-- Hai vùng thông tin để thiết kế nội dung sau.
-- [UI-10] INFORMATION — chỉ dựng nhãn; dữ liệu/tính toán nằm ở ST-INFO1/2.
local informationLabels={}
local informationBoxes={}
local rowCounts={1,1}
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

-- Vùng kiểm tra kho; chưa đọc hoặc sửa inventory.
-- [UI-11] INVENTORY — sprite native, số lượng góc phải, tên đầy đủ xuống dòng.
local inventory = group(scroll,"Inventory",0,266,688,0)
inventory.AutomaticSize=Enum.AutomaticSize.Y
header(inventory,"CHECK INVENTORY",688)
local hint = text(inventory,"",20,42,648,28,true)
hint.TextScaled=false
hint.TextSize=17
hint.TextXAlignment = Enum.TextXAlignment.Center
hint.TextColor3 = Color3.fromRGB(135,137,144)
local petList=group(inventory,"Pets",0,38,688,0)
petList.AutomaticSize=Enum.AutomaticSize.Y
local petGrid=Instance.new("UIGridLayout")
petGrid.CellSize=UDim2.new(0.25,-12,0,122)
petGrid.CellPadding=UDim2.fromOffset(16,12)
petGrid.FillDirectionMaxCells=4
petGrid.SortOrder=Enum.SortOrder.LayoutOrder
petGrid.Parent=petList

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
local function createSection(caption)
    local section=group(list,caption,0,0,672,0)
    section.Size=UDim2.new(1,-16,0,0)
    section.AutomaticSize=Enum.AutomaticSize.Y
    section.LayoutOrder=#list:GetChildren()
    header(section,caption,656)
    currentSection=group(section,"Controls",0,40,656,0)
    currentSection.AutomaticSize=Enum.AutomaticSize.Y
    local layout=Instance.new("UIGridLayout")
    layout.SortOrder=Enum.SortOrder.LayoutOrder
    layout.CellSize=UDim2.new(0.5,-8,0,66)
    layout.CellPadding=UDim2.fromOffset(16,8)
    layout.FillDirectionMaxCells=2
    layout.Parent=currentSection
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
-- [UI-13] CONTROL HELPERS — tạo nút, đăng ký flag, nối callback sang PSX
local function createToggle(id,caption)
    local feature = assert(features[id],"Missing feature: "..id)
    assert(type(feature.duy)=="function","Feature has no duy: "..id)
    local order = #currentSection:GetChildren()
    local slot = group(currentSection,id,0,0,320,66)
    slot.LayoutOrder = order
    local label = text(slot,caption,4,19,178,28,true)
    label.Size = UDim2.new(1,-164,0,28)
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.TextWrapped=true
    local controlButton, controlLabel = button(slot,redTemplate,"Toggle","Off",190,4,140,58)
    controlButton.AnchorPoint = Vector2.new(1,0)
    controlButton.Position = UDim2.new(1,-6,0,4)
    local control = {value=false}
    function control:Set(value,_silent)
        assert(type(value)=="boolean","Toggle value must be true/false")
        self.value = value
        controlLabel.Text = value and "ON" or "Off"
        gradientFrom(value and greenTemplate or redTemplate,controlButton)
    end
    registry:Register(id,"toggle",control,function(on) feature.duy(on,features) end,
        {name=caption,tab=currentSection.Parent.Name})
    registered[#registered+1] = id
    connections[#connections+1] = controlButton.Activated:Connect(function()
        registry:Set(id,not control.value)
    end)
end
-- Fields and dropdowns use registry callbacks for both UI and launcher.
local function createInput(id,caption,minimum,maximum)
    local slot=group(currentSection,id,0,0,320,66)
    slot.LayoutOrder=#currentSection:GetChildren()
    local captionLabel=text(slot,caption,4,8,156,50,true)
    captionLabel.TextScaled=false
    captionLabel.TextSize=18
    captionLabel.TextWrapped=true
    captionLabel.TextXAlignment=Enum.TextXAlignment.Left
    local input=Instance.new("TextBox")
    input.Size=UDim2.fromOffset(140,44)
    input.Position=UDim2.fromOffset(174,11)
    input.BackgroundColor3=Color3.fromRGB(238,240,244)
    input.TextColor3=Color3.fromRGB(50,52,58)
    input.Font=Enum.Font.FredokaOne
    input.TextSize=21
    input.ClearTextOnFocus=false
    input.Parent=slot
    local rounding=Instance.new("UICorner")
    rounding.CornerRadius=UDim.new(0,8)
    rounding.Parent=input
    local border=Instance.new("UIStroke")
    border.Color=Color3.fromRGB(190,193,200)
    border.Thickness=1.5
    border.Parent=input
    local control={value=features.Defaults[id]}
    function control:Set(value)
        local number=tonumber(value)
        assert(number and number==math.floor(number) and number>=minimum and number<=maximum,id.." must be an integer between "..minimum.." and "..maximum)
        self.value=number
        input.Text=tostring(number)
    end
    registry:Register(id,"input",control,function(value)features[id].duy(value)end,{name=caption,tab=currentSection.Parent.Name})
    registered[#registered+1]=id
    connections[#connections+1]=input.FocusLost:Connect(function()
        local ok=pcall(registry.Set,registry,id,input.Text)
        if not ok then input.Text=tostring(control.value) end
    end)
end
local function createDropdown(id,caption,values)
    local slot=group(currentSection,id,0,0,320,66)
    slot.LayoutOrder=#currentSection:GetChildren()
    local captionLabel=text(slot,caption,4,8,156,50,true)
    captionLabel.TextScaled=false
    captionLabel.TextSize=18
    captionLabel.TextWrapped=true
    captionLabel.TextXAlignment=Enum.TextXAlignment.Left
    local selector,label=button(slot,greenTemplate,"Select","",174,11,140,44)
    label.TextScaled=false
    label.TextSize=18
    local menu=frame(panel,"Options",0,0,280,#values*48+16,false,2)
    menu.AnchorPoint=Vector2.new(0.5,0.5)
    menu.Position=UDim2.fromScale(0.5,0.5)
    menu.ZIndex=60
    menu.Visible=false
    local control={value={features.Defaults[id]},options=values,multiSelect=false}
    function control:Set(value)
        local chosen=type(value)=="table" and value[1] or value
        assert(table.find(values,chosen),"Invalid "..id)
        self.value={chosen}
        label.Text=chosen.." ▾"
    end
    registry:Register(id,"dropdown",control,function(value)features[id].duy(value)end,{name=caption,tab=currentSection.Parent.Name})
    registered[#registered+1]=id
    connections[#connections+1]=selector.Activated:Connect(function()
        menu.Visible=not menu.Visible
    end)
    for index,value in ipairs(values) do
        local option=button(menu,greenTemplate,"Option"..index,value,12,8+(index-1)*48,256,42)
        option.ZIndex=61
        local optionLabel=option:FindFirstChild("TextLabel")
        if optionLabel then optionLabel.ZIndex=62 end
        connections[#connections+1]=option.Activated:Connect(function()
            registry:Set(id,value)
            menu.Visible=false
        end)
    end
end

local function createHatchProgress()
    local slot=group(currentSection,"HatchProgress",0,0,320,66)
    slot.LayoutOrder=#currentSection:GetChildren()
    local label=text(slot,"",4,4,308,58,true)
    label.TextScaled=false
    label.TextSize=16
    label.TextWrapped=true
    label.TextXAlignment=Enum.TextXAlignment.Left
    local elapsed=0
    connections[#connections+1]=game:GetService("RunService").Heartbeat:Connect(function(delta)
        elapsed+=delta
        if elapsed<0.5 then return end
        elapsed=0
        local runtime=env.DuyDuyPSXRuntime
        if not runtime or not runtime.Status then return end
        local status=runtime.Status()
        local suffix=not status.flags.PSXAutoHatch and "Off" or status.completed>=status.quota and "Complete - waiting for next zone" or status.pendingHatch and "Hatching..." or status.errors.Hatch and "Waiting for coins / requirements" or "Preparing hatch"
        label.Text=("%s | %d / %d pets\n%s"):format(status.area or "Zone",status.completed,status.quota,suffix)
    end)
end

-- [UI-14] STARTUP CONFIG — gộp saved/launcher trước khi kích hoạt nút
local function finish()
    -- Chỉ áp cấu hình sau khi đã tạo hết control, và đã hợp nhất override.
    local known, merged = {}, table.clone(features.Defaults or {})
    for _,entry in ipairs(registry:List()) do
        known[entry.id] = entry.type
        local value = savedControls[entry.id]
        if entry.type~="button" and value~=nil then
            if entry.type~="toggle" or type(value)=="boolean" then merged[entry.id]=value end
        end
    end
    local ok, problem = pcall(function()
        for _,key in ipairs({"controls","toggles","flags"}) do
            local values = launchConfig[key]
            if values~=nil then
                assert(type(values)=="table",key.." must be a table")
                for id,value in pairs(values) do
                    assert(known[id] and known[id]~="button","Unknown config flag: "..tostring(id))
                    merged[id] = value
                end
            end
        end
        if playMode=="normal" then
            for id,kind in pairs(known) do
                if kind=="toggle" and id~="PSXFarmTeleport" and settings.Defaults[id]==nil then
                    merged[id]=false
                end
            end
        end
        registry:Apply(merged)
        local actions={}
        for _,action in ipairs(launchConfig.actions or {}) do
            local id=type(action)=="table" and action.set
            if playMode=="normal" and id and known[id]=="toggle" and id~="PSXFarmTeleport" and settings.Defaults[id]==nil then continue end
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
createDropdown("PSXFarmTarget","Breaker priority",{"Nearest","Highest HP","Lowest HP"})
createToggle("PSXFarmTeleport","Teleport to breaker")
createToggle("PSXFarm","Auto Farm")

createSection("HATCH")
createDropdown("PSXEggType","Egg group",{"Egg 1","Egg 2","Gold Egg 1","Gold Egg 2"})
createInput("PSXEggQuota","Hatch per zone",1,10000)
createToggle("PSXAutoHatch","Auto Hatch (1 or 3)")
createHatchProgress()

createSection("DELETE PETS")
createInput("PSXDeleteCount","Delete from inventory end",1,1000)
createToggle("PSXAutoDelete","Delete when full")

-- Hoàn tất: đọc config đã lưu, áp launcher, hiện giao diện và tự lưu.
return finish()
end

-- [UI-16] BOOTSTRAP GUARD — lỗi khởi tạo phải dọn bản chưa hoàn tất
local built, result = pcall(buildUI)
if not built then stop(); error(result) end
return result
