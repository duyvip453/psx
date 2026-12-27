-- Clone launcher. Publish PSX-camp.lua before using this URL.
getgenv().DuyDuyCampConfig={
    webhook = "", -- Discord webhook; blank = off
    url="https://duy-chest-relay.duyvip453.workers.dev",
    key="YOUR_RELAY_KEY", -- The same password configured on Cloudflare.
    avoid={
        -- "CloneUsername1", "CloneUsername2", "MainUsername",
    }, -- Roblox usernames, not display names. Self is ignored automatically.
}
assert(loadstring(game:HttpGet(
    "https://raw.githubusercontent.com/duyvip453/psx/main/PSX-camp.lua?t="..os.time()
)))()
