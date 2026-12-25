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

local function run(args, title, callback, cleanup)
    for i, arg in ipairs(args) do args[i] = Config.quote(arg) end
    local cmd = "sh " .. table.concat(args, " ") .. " </dev/null 2>/dev/null"
    if not title then
        os.execute(cmd .. " >/dev/null &")
        return
    end
    local trap = require("ui/trapper")
    trap:wrap(function()
        local completed, result = trap:dismissablePopen(cmd .. "; echo", title)
        if cleanup then cleanup() end
        if completed and not asleep then
            result = (result or ""):match("^%s*(.-)%s*$")
            if result == "" then message("No response from the inbox helper. Check installation and Wi-Fi.") return end
            callback(result)
        end
    end)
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
        if not f then
            problem = "Cannot write temporary state"
            if kind == "manual" then message(problem) end
            return
        end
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
    if kind == "manual" then
        args[6] = "manual"
        local token = session
        run(args, "Checking inbox… Tap to hide.", function(result)
            if session == token then message(result) end
        end)
    else
        run(args)
    end
end

local function checkNow()
    if queued then UI:unschedule(check) end
    queued = "manual"
    check()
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

local function edit(title, fields, read, actions)
    local dialog
    local function action(item)
        return {text = item[1], callback = function()
            local c, err = read(dialog:getFields())
            if not c then message(err) return end
            item[2](c, dialog)
        end}
    end
    local buttons = {{
        { text = "Cancel", id = "close", callback = function() UI:close(dialog) end },
        action(actions[1]),
    }}
    if actions[3] then
        table.insert(buttons, 1, {action(actions[2]), action(actions[3])})
    elseif actions[2] then
        table.insert(buttons[1], 2, action(actions[2]))
    end
    dialog = require("ui/widget/multiinputdialog"):new{
        title = title, fields = fields, buttons = buttons,
        description_padding = 0, description_margin = 0, bottom_v_padding = 0,
    }
    UI:show(dialog)
    dialog:onShowKeyboard()
end

local function saveForm(c, dialog)
    if save(c) then UI:close(dialog) end
end

local function numbers(title, keys, labels)
    local fields = {}
    for i, key in ipairs(keys) do
        fields[i] = {description = labels[i], text = tostring(cfg[key]), input_type = "number"}
    end
    edit(title, fields, function(values)
        local c = Config.copy(cfg)
        for i, key in ipairs(keys) do c[key] = values[i] end
        return c
    end, {{"Save", saveForm}})
end

local function configured() return cfg.host ~= "" end

local function origin(c)
    return "https://" .. c.host .. (c.port == 443 and "" or ":" .. c.port)
end

-- Use the same HTTPS helper as delivery. An unsaved password never appears in
-- process arguments or the saved configuration. Remove the draft on dismissal.
local function setupRequest(c, mode, callback, id)
    local valid, err = Config.validate(c)
    if not valid then message(err) return end
    if asleep or not Network:isWifiOn() or not Network:isConnected() then
        message("Offline. Connect to Wi-Fi and try again.")
        return
    end
    local created, path = pcall(os.tmpname)
    if not created or not path then message("Cannot create temporary settings.") return end
    local draft = Config.copy(c)
    if mode ~= "test" then draft.password = "unused" end
    local ok, reason = Config.save(draft, path)
    if not ok then os.remove(path) message(reason) return end
    local title = (mode == "test" or mode == "probe") and "Testing connection…" or "Contacting inbox…"
    run({script, "setup", "0", "-", path, mode, id}, title, function(result)
        if result:sub(1,7) == "Error: " then message(result:sub(8)) return end
        callback(result)
    end, function() os.remove(path) end)
end

local function finishPairing()
    local request = pending
    if not request then return end
    setupRequest(request.c, "finish", function(result)
        if request ~= pending then return end
        if result == "approved" then
            if save(request.c) then
                UI:show(require("ui/widget/confirmbox"):new{
                    text = "Paired. Download pending books to " .. cfg.folder .. "?",
                    ok_text = "Download now", cancel_text = "Later", ok_callback = checkNow,
                })
            end
        else
            UI:show(require("ui/widget/confirmbox"):new{
                text = "Still waiting for approval. Enter the code on your phone, then try again.",
                ok_text = "Try again", cancel_text = "Later", ok_callback = finishPairing,
            })
        end
    end, request.id)
end

local function showQR(c, dialog)
    local ok, QR = pcall(require, "ui/widget/qrmessage")
    if not ok then message("QR display is unavailable. Use Server and sign-in.") return end
    setupRequest(c, "start", function(result)
        local id, code, secret = result:match("^([a-f0-9]+) (%d+) ([a-f0-9]+)$")
        if not id or #id ~= 32 or #code ~= 6 or #secret ~= 64 then
            message("Could not start pairing. Check the server and pairing support.")
            return
        end
        UI:close(dialog)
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
end

local function test(c, dialog, pairing)
    setupRequest(c, pairing and "probe" or "test", function(result)
        if not dialog then message(result) return end
        UI:show(require("ui/widget/confirmbox"):new{
            text = result, cancel_text = "Edit",
            ok_text = pairing and "Show QR code" or "Save",
            ok_callback = function()
                if pairing then showQR(c, dialog) else saveForm(c, dialog) end
            end,
        })
    end)
end

local function endpointField(host)
    return { description = "HTTPS server", text = host, hint = "books.example.org" }
end

local function deliveryFields(c)
    return {
        { description = "Download folder", text = c.folder },
        { description = "Primary IPv4 (optional)", text = c.ip, hint = "Use DNS" },
        { description = "Fallback IPv4 (optional)", text = c.fallback, hint = "None" },
    }
end

local function pair()
    local fields = deliveryFields(cfg)
    table.insert(fields, 1, endpointField(configured() and origin(cfg) or ""))
    edit("Pair with phone", fields, function(v)
        local c = Config.copy(cfg)
        c.host, c.port = Config.endpoint(v[1])
        if not c.host then return nil, "Enter an HTTPS hostname and optional port." end
        c.folder, c.ip, c.fallback = v[2], v[3], v[4]
        c.user, c.password = "paired", "pending"
        return c
    end, {{"Show QR code", showQR}, {"Test connection", function(c, dialog) test(c, dialog, true) end}})
end

-- Keep forms small enough for the on-screen keyboard. Both pages edit one
-- draft, and either page can test or save it without a trip back to the menu.
local function setup(network)
    local draft = Config.copy(cfg)
    local host = draft.host .. (draft.port == 443 and "" or ":" .. draft.port)
    local username, password = draft.user, ""
    local function page(folder)
        local function read(v)
            if folder then
                draft.folder, draft.ip, draft.fallback = v[1], v[2], v[3]
            else
                host, username, password = v[1], v[2], v[3]
            end
            return Config.copy(draft)
        end
        local function submit(fn)
            return function(c, dialog)
                c.host, c.port = Config.endpoint(host)
                if not c.host then message("Enter an HTTPS hostname and optional port in Sign-in.") return end
                c.user = username
                if password ~= "" then
                    c.password = password
                elseif not configured() or c.host ~= cfg.host or c.port ~= cfg.port or c.user ~= cfg.user then
                    message("Enter the password for this server and username in Sign-in.")
                    return
                end
                fn(c, dialog)
            end
        end
        local fields = folder and deliveryFields(draft) or {
            endpointField(host),
            { description = "Device username", text = username },
            { description = "Device password", text_type = "password", text = password ~= "" and password or nil,
              hint = configured() and "Leave blank to keep" or "Required" },
        }
        edit(folder and "Folder and IPs" or "Server and sign-in", fields, read, {
            {"Save", submit(saveForm)}, {"Test connection", submit(test)},
            {folder and "Sign-in" or "Folder and IPs", function(_, dialog)
                UI:close(dialog)
                page(not folder)
            end},
        })
    end
    page(network)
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
            { text = "Check now", enabled_func = configured, callback = checkNow },
            { text = "Pair with phone", callback = pair },
            { text = "Finish pairing", enabled_func = function() return pending ~= nil end, callback = finishPairing },
            { text = "Server and sign-in", callback = function() setup(false) end },
            { text = "Folder and IPs", callback = function() setup(true) end },
            { text = "Test connection", enabled_func = configured, callback = function() test(Config.copy(cfg)) end },
            { text = "Status", callback = function()
                message(problem or (not configured() and "Pair with phone or set up Server and sign-in first.")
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
                        os.remove("/tmp/kindle-inbox.route")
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
