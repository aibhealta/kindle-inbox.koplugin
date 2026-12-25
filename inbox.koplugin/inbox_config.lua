-- Device settings are data. Never source them as Lua or shell code.
local Config = {}
Config.path = require("datastorage"):getSettingsDir() .. "/kindle-inbox.netrc"
Config.defaults = {
    host = "", port = 443, user = "kindle", password = "", ip = "", fallback = "",
    folder = "/mnt/us/documents/Inbox", automatic = 1,
    wake = 6, connect = 2, close = 1, cooldown = 30, budget = 90, limit = 3,
}
local keys = {"port", "ip", "fallback", "folder", "automatic", "wake", "connect", "close", "cooldown", "budget", "limit"}
local ranges = {
    port = {1, 65535}, automatic = {0, 1}, wake = {0, 120}, connect = {0, 120},
    close = {0, 120}, cooldown = {1, 3600}, budget = {10, 300}, limit = {1, 3},
}

function Config.quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

function Config.copy(t)
    local result = {}
    for k, v in pairs(t or Config.defaults) do result[k] = v end
    return result
end

local function ipv4(s)
    if not s:match("^%d+%.%d+%.%d+%.%d+$") then return false end
    for octet in s:gmatch("%d+") do
        if #octet > 3 or tonumber(octet) > 255 or octet:match("^0%d") then return false end
    end
    return true
end

function Config.endpoint(s)
    s = s:match("^%s*(.-)%s*$"):lower():gsub("^https://", ""):gsub("/$", "")
    local h, p = s:match("^([^:]+):(%d+)$")
    h = h or s
    if #h == 0 or #h > 253 or h:find("[^a-z0-9.%-]") or h:find("%.%.")
        or h:match("^%.") or h:match("%.$") then return end
    for label in h:gmatch("[^.]+") do
        if #label > 63 or label:match("^%-") or label:match("%-$") then return end
    end
    if h:match("^[%d.]+$") and not ipv4(h) then return end
    p = tonumber(p or "443")
    if p >= 1 and p <= 65535 then return h, p end
end

function Config.validFolder(path)
    return path:match("^/.+") and not path:find("%c") and not (path .. "/"):find("/%.%./")
end

function Config.validate(c)
    for k, range in pairs(ranges) do
        local v = tostring(c[k])
        if not v:match("^%d+$") or tonumber(v) < range[1] or tonumber(v) > range[2] then
            return nil, k .. " must be " .. range[1] .. "–" .. range[2] .. "."
        end
        c[k] = tonumber(v)
    end
    if Config.endpoint(c.host) ~= c.host then return nil, "Enter an HTTPS hostname." end
    if not c.user:match("^[%w._~%-]+$") or not c.password:match("^[%w._~%-]+$") then
        return nil, "Use a device username and password containing letters, numbers or . _ ~ -"
    end
    if c.ip ~= "" and not ipv4(c.ip) then return nil, "Enter a LAN IPv4 address or leave it blank." end
    if c.fallback ~= "" then
        if not ipv4(c.fallback) then return nil, "Enter a fallback IPv4 address or leave it blank." end
        if c.fallback == c.ip then return nil, "Use a different IP for fallback." end
    end
    if not Config.validFolder(c.folder) then
        return nil, "Use an absolute download folder without '..' segments."
    end
    return c
end

function Config.load()
    local f = io.open(Config.path, "r")
    if not f then return Config.copy() end
    local c = Config.copy()
    local line = f:read("*l") or ""
    c.host, c.user, c.password = line:match("^machine (%S+) login (%S+) password (%S+)$")
    for l in f:lines() do
        local key, value = l:match("^# (%w+) (.*)$")
        if ranges[key] or key == "ip" or key == "fallback" or key == "folder" then c[key] = value end
    end
    f:close()
    if c.host and Config.validate(c) then return c end
    return Config.copy(), "Invalid settings. Check the server and device password."
end

function Config.save(c, path)
    path = path or Config.path
    local valid, err = Config.validate(c)
    if not valid then return nil, err end
    local tmp = path .. ".new"
    os.remove(tmp)
    local rc = os.execute("umask 077; set -C; : > " .. Config.quote(tmp))
    if rc ~= true and rc ~= 0 then return nil, "Cannot create settings file." end
    local f = io.open(tmp, "w")
    if not f then return nil, "Cannot write settings." end
    local lines = {"machine " .. c.host .. " login " .. c.user .. " password " .. c.password}
    for _, k in ipairs(keys) do lines[#lines + 1] = "# " .. k .. " " .. c[k] end
    local wrote = f:write(table.concat(lines, "\n"), "\n")
    if not f:close() or not wrote or not os.rename(tmp, path) then
        os.remove(tmp)
        return nil, "Settings could not be saved."
    end
    return true
end

return Config
