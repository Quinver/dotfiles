-- UserConfigs/host.lua
-- Per-machine values, selected by /etc/hostname. Usage: local H = require("UserConfigs/host")
-- then `H.some_key or <default>`. Add new keys to the host tables below.
local f = io.open("/etc/hostname", "r")
local name = f and f:read("*l") or ""
if f then f:close() end
name = name:gsub("%s+", "")

local hosts = {
    shura = { kb_layout = "us" },  -- desktop
    lappy = { kb_layout = "be" },  -- laptop
}

return hosts[name] or {}
