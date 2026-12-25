-- One event-driven queue shared by KOReader's file manager and reader.
local UI = require("ui/uimanager")
local Network = require("ui/network/manager")
local Widget = require("ui/widget/container/widgetcontainer")
local Config = require("inbox_config")
local Inbox = Widget:extend{ name = "inbox", is_doc_only = false }
local started, asleep, queued = false, false, false
local last, last_connection, generation = 0, 0, 0
local marker = "/tmp/kindle-inbox.active"
local session, script, pending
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
    cfg, problem, pending = c, nil, nil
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

-- These are two explicit, cancellable HTTPS calls. No polling while the QR is open.
local function origin(c)
    return "https://" .. c.host .. (c.port == 443 and "" or ":" .. c.port)
end

local function pairingRequest(c, path, callback)
    if asleep or not Network:isWifiOn() or not Network:isConnected() then
        message("Connect to Wi-Fi before pairing.")
        return
    end
    local trap = require("ui/trapper")
    local cmd = "curl -q --silent --fail --proto '=https' --max-time 12 --connect-timeout 6 --max-filesize 512"
    if c.ip ~= "" then
        cmd = cmd .. " --resolve " .. Config.quote(c.host .. ":" .. c.port .. ":" .. c.ip)
    end
    if path == "/pair/start" then cmd = cmd .. " --request POST" end
    cmd = cmd .. " " .. Config.quote(origin(c) .. path) .. " </dev/null 2>/dev/null; echo"
    trap:wrap(function()
        local completed, result = trap:dismissablePopen(cmd, "Contacting inbox…")
        if completed and not asleep then
            callback((result or ""):match("^%s*(.-)%s*$"))
        end
    end)
end

local function finishPairing()
    local request = pending
    if not request then return end
    pairingRequest(request.c, "/pair/status/" .. request.id, function(result)
        if request ~= pending then return end
        if result == "approved" then
            if save(request.c) then
                pending = nil
                message("Paired. Tap Check now when you are ready to download.")
            end
        else
            message("Approval not confirmed. After approving on your phone, tap Finish pairing. If the code expired, start again.")
        end
    end)
end

local function pair()
    local ok, QR = pcall(require, "ui/widget/qrmessage")
    if not ok then message("QR display is unavailable. Use Server and sign-in.") return end
    local dialog
    dialog = require("ui/widget/multiinputdialog"):new{
        title = "Pair with phone",
        fields = {
            { description = "HTTPS server", text = configured() and origin(cfg) or "", hint = "books.example.org" },
            { description = "LAN IPv4 override (optional)", text = cfg.ip, hint = "Use DNS" },
            { description = "Download folder", text = cfg.folder },
        },
        buttons = {{
            { text = "Cancel", id = "close", callback = function() UI:close(dialog) end },
            { text = "Show QR code", callback = function()
                local fields = dialog:getFields()
                local c = Config.copy(cfg)
                c.host, c.port = Config.endpoint(fields[1])
                if not c.host then message("Enter an HTTPS hostname and optional port.") return end
                c.ip, c.folder = fields[2], fields[3]
                c.user, c.password = "paired", "pending"
                local valid, err = Config.validate(c)
                if not valid then message(err) return end
                UI:close(dialog)
                pending = nil
                pairingRequest(c, "/pair/start", function(result)
                    local id, code, secret = result:match("^([a-f0-9]+) (%d+) ([a-f0-9]+)$")
                    if not id or #id ~= 32 or #code ~= 6 or #secret ~= 64 then
                        message("Could not start pairing. Check Wi-Fi, server, LAN address and pairing support.")
                        return
                    end
                    c.password = secret
                    local request = {id = id, c = c}
                    pending = request
                    UI:show(QR:new{
                        title = "Phone code: " .. code,
                        text = origin(c) .. "/pair/" .. id,
                        dismiss_callback = function()
                            UI:nextTick(function()
                                if request == pending and not asleep then finishPairing() end
                            end)
                        end,
                    })
                end)
            end },
        }},
    }
    UI:show(dialog)
    dialog:onShowKeyboard()
end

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
            { text = "Pair with phone", callback = pair },
            { text = "Finish pairing", enabled_func = function() return pending ~= nil end, callback = finishPairing },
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
                        cfg, problem, pending = Config.copy(), nil, nil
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
