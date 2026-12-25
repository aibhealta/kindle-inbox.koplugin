-- One event-driven queue shared by KOReader's file manager and reader.
local UI = require("ui/uimanager")
local Network = require("ui/network/manager")
local Widget = require("ui/widget/container/widgetcontainer")
local Config = require("inbox_config")
local Inbox = Widget:extend{ name = "inbox", is_doc_only = false }
local started, asleep, queued = false, false, false
local last, last_connection, generation = 0, 0, 0
local marker = "/tmp/kindle-inbox.active"
local session, script
local cfg, problem = Config.load()

local function message(text)
    UI:show(require("ui/widget/infomessage"):new{ text = text })
end

local function readLine(path)
    local f = io.open(path, "r")
    if not f then return end
    local line = f:read("*l")
    f:close()
    return line
end

local function check()
    local kind = queued
    queued = false
    if asleep or cfg.host == "" then return end
    if not Network:isWifiOn() or not Network:isConnected() then
        if kind == "manual" then message("Offline. Connect to Wi-Fi and try again.") end
        return
    end
    if not session then
        generation = generation + 1
        local token = os.time() .. "-" .. generation
        local f = io.open(marker, "w")
        if not f then problem = "Cannot write temporary state" return end
        f:write(token, "\n")
        f:close()
        session = token
    end
    problem = nil
    local now, previous = os.time(), "-"
    if kind == "connection" then
        last_connection = now
        if os.difftime(now, last) < cfg.cooldown then
            previous = session .. "-" .. last
            if readLine("/tmp/kindle-inbox.ok") == previous then return end
        end
    end
    last = now
    local args = {script, session, tostring(now), previous, Config.path}
    for i, arg in ipairs(args) do args[i] = Config.quote(arg) end
    os.execute("sh " .. table.concat(args, " ") .. " </dev/null >/dev/null 2>&1 &")
    if kind == "manual" then message("Checking inbox. See Status for the result.") end
end

local function invalidate()
    if queued then UI:unschedule(check) end
    if session then os.remove(marker) end
    session, queued, last, last_connection = nil, false, 0, 0
end

local function schedule(seconds, kind)
    if asleep or cfg.host == "" or cfg.automatic == 0 or seconds == 0 then return end
    -- A wake can get an IP before it has a usable route.
    local previous = kind == "connection" and last_connection or last
    if os.difftime(os.time(), previous) < cfg.cooldown then return end
    if not queued then
        queued = kind
        UI:scheduleIn(seconds, check)
    elseif kind == "connection" then
        queued = kind
    end
end

local function save(c)
    local ok, err = Config.save(c)
    if not ok then message(err) return false end
    invalidate()
    cfg, problem = c, nil
    os.remove("/tmp/kindle-inbox.status")
    os.remove("/tmp/kindle-inbox.ok")
    return true
end

local function edit(title, fields, apply)
    local dialog
    dialog = require("ui/widget/multiinputdialog"):new{
        title = title,
        fields = fields,
        buttons = {{
            { text = "Cancel", id = "close", callback = function() UI:close(dialog) end },
            { text = "Save", callback = function()
                local c = Config.copy(cfg)
                local err = apply(c, dialog:getFields())
                if err then message(err) return end
                if save(c) then
                    UI:close(dialog)
                    message("Saved. Use Check now to test delivery.")
                end
            end },
        }},
    }
    UI:show(dialog)
    dialog:onShowKeyboard()
end

local function server()
    local host = cfg.host .. (cfg.port == 443 and "" or ":" .. cfg.port)
    edit("Inbox server", {
        { description = "HTTPS server", text = host, hint = "books.example.org" },
        { description = "Device username", text = cfg.user },
        { description = "Device password", text_type = "password",
          hint = cfg.host == "" and "Required" or "Leave blank to keep" },
    }, function(c, values)
        c.host, c.port = Config.endpoint(values[1])
        if not c.host then return "Enter a hostname with optional port. HTTPS only, no paths." end
        c.user = values[2]
        if c.host ~= cfg.host or c.port ~= cfg.port or c.user ~= cfg.user then
            if values[3] == "" then return "Enter the password for this server and username." end
            if c.host ~= cfg.host then c.ip = "" end
        end
        if values[3] ~= "" then c.password = values[3] end
    end)
end

local function delivery()
    edit("Delivery", {
        { description = "Download folder", text = cfg.folder },
        { description = "LAN IPv4 override (optional)", text = cfg.ip, hint = "Use DNS" },
    }, function(c, v)
        c.folder, c.ip = v[1], v[2]
    end)
end

local function numbers(title, keys, labels)
    local fields = {}
    for i, key in ipairs(keys) do
        fields[i] = {description = labels[i], text = tostring(cfg[key]), input_type = "number"}
    end
    edit(title, fields, function(c, values)
        for i, key in ipairs(keys) do c[key] = values[i] end
    end)
end

local function configured() return cfg.host ~= "" end

function Inbox:init()
    self.ui.menu:registerToMainMenu(self)
    if started then return end
    script = self.path .. "/fetch.sh"
    started = true
    schedule(cfg.wake, "start")
end

function Inbox:addToMainMenu(items)
    items.kindle_inbox = {
        text = "Kindle Inbox",
        sub_item_table = {
            { text = "Server and sign-in", callback = server },
            { text = "Delivery folder and LAN", enabled_func = configured, callback = delivery },
            { text = "Check now", enabled_func = configured, callback = function()
                if queued then UI:unschedule(check) end
                queued = "manual"
                check()
            end },
            { text = "Status", callback = function()
                message(problem or (not configured() and "Set up Server and sign-in first.")
                    or readLine("/tmp/kindle-inbox.status") or "No check recorded since setup or boot.")
            end },
            { text = "Automatic checks", enabled_func = configured,
              checked_func = function() return cfg.automatic == 1 end,
              callback = function()
                  local c = Config.copy(cfg)
                  c.automatic = 1 - c.automatic
                  save(c)
              end },
            { text = "Event delays", enabled_func = configured, callback = function()
                numbers("Seconds (0 disables event)", {"wake", "connect", "close"},
                    {"Start or wake", "Wi-Fi reconnect", "Close book"})
            end },
            { text = "Transfer limits", enabled_func = configured, callback = function()
                numbers("Transfer limits", {"cooldown", "budget", "limit"},
                    {"Cooldown (1–3600 s)", "Time budget (10–300 s)", "Books per check (1–3)"})
            end },
            { text = "Forget server", enabled_func = configured, callback = function()
                UI:show(require("ui/widget/confirmbox"):new{
                    text = "Remove this device’s inbox settings and password? Downloaded books will stay.",
                    ok_text = "Forget",
                    ok_callback = function()
                        if not os.remove(Config.path) then message("Could not remove settings.") return end
                        invalidate()
                        cfg, problem = Config.copy(), nil
                    end,
                })
            end },
        },
    }
end

function Inbox:onResume()
    asleep = false
    schedule(cfg.wake, "wake")
end

function Inbox:onNetworkConnected() schedule(cfg.connect, "connection") end
function Inbox:onCloseDocument() schedule(cfg.close, "close") end
function Inbox:onNetworkDisconnected() invalidate() end

function Inbox:onSuspend()
    asleep = true
    invalidate()
end

return Inbox
