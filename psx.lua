-- duyvip453/psx: logic chức năng PSX, UI và cấu hình nằm trong UI3.lua.
-- Mỗi toggle mới là features.FlagName = {duy = function(on, shared) ... end}.
return function(context)
    local features = {}

    -- ==================== PSX LIFECYCLE ====================
    function features.Stop()
        -- Dọn worker và listener khi thêm chức năng sau này.
    end

    -- ==================== PSX FEATURES ====================
    -- Khai báo logic tính năng tại đây, đăng ký nút tương ứng ở cuối UI3.lua.

    return features
end
