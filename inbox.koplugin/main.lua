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

local function run(args, title, callback, cleanup, failed)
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
            if result == "" then
                (failed or message)("No response from the inbox helper. Check installation and Wi-Fi.")
                return
            end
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
        run(args, "Downloading books… Tap to hide.", function(result)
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
    if cfg.host ~= c.host or cfg.port ~= c.port or cfg.user ~= c.user or cfg.password ~= c.password then
        os.remove("/tmp/kindle-inbox.status")
    end
    cfg, problem = c, nil
    os.remove("/tmp/kindle-inbox.ok")
    return true
end

local function edit(title, fields, read, actions)
    -- Keep the normal single form unless the keyboard would cover controls.
    local values = {}
    for i, field in ipairs(fields) do values[i] = field.text or "" end
    local function page(first, capacity)
        local dialog
        local visible = {}
        local lastField = math.min(#fields, first + capacity - 1)
        for i = first, lastField do
            local field = Config.copy(fields[i])
            field.text = values[i] ~= "" and values[i] or nil
            table.insert(visible, field)
        end
        local function collect()
            for i, value in ipairs(dialog:getFields()) do values[first+i-1] = value end
        end
        local function move(nextField)
            collect()
            UI:close(dialog)
            page(nextField, capacity)
        end
        local function action(item)
            return {text = item[1], callback = function()
                collect()
                local c, err = read(values)
                if not c then message(err) return end
                item[2](c, dialog)
            end}
        end
        local rows = {{
            { text = first == 1 and "Cancel" or "Back", id = "close", callback = function()
                if first == 1 then UI:close(dialog) else move(first - capacity) end
            end },
            action(actions[1]),
        }}
        if lastField < #fields then
            rows[1][2] = {text = "Next", callback = function() move(lastField + 1) end}
        elseif actions[3] then
            table.insert(rows, 1, {action(actions[2]), action(actions[3])})
        elseif actions[2] then
            table.insert(rows[1], 2, action(actions[2]))
        end
        dialog = require("ui/widget/multiinputdialog"):new{
            title = title, fields = visible, buttons = rows,
            description_padding = 0, description_margin = 0, bottom_v_padding = 0,
        }
        UI:show(dialog)
        if first == 1 and capacity > 1 and dialog.dialog_frame and dialog[1] and dialog[1].dimen
            and dialog.dialog_frame:getSize().h > dialog[1].dimen.h then
            UI:close(dialog)
            page(1, math.floor(capacity / 2))
            return
        end
        dialog:onShowKeyboard()
    end
    page(1, #fields)
end

local function saveForm(c, dialog)
    local signIn = cfg.host ~= c.host or cfg.port ~= c.port or cfg.user ~= c.user or cfg.password ~= c.password
    if not save(c) then return end
    UI:close(dialog)
    if signIn then
        local saved = cfg.user == "paired" and "Signed in with your phone." or "Password settings saved."
        local auto = cfg.automatic == 1 and "Automatic downloads are on." or "Automatic downloads are off."
        UI:show(require("ui/widget/confirmbox"):new{
            text = saved .. " " .. auto .. "\n\nDownload waiting books to " .. cfg.folder .. "?",
            ok_text = "Download now", cancel_text = "Later", ok_callback = checkNow,
        })
    end
end

-- Construct each screen from the current settings when it opens.
local function panel(title, rows)
    local dialog
    local buttons = {}
    for i, row in ipairs(rows) do
        buttons[i] = {}
        for j, item in ipairs(row) do
            buttons[i][j] = {text = item[1], callback = function()
                UI:close(dialog)
                if item[2] then item[2]() end
            end}
        end
    end
    dialog = require("ui/widget/buttondialog"):new{
        title = title, title_align = "center", buttons = buttons,
    }
    UI:show(dialog)
end

local function lastDownload()
    return "Last download check\n" .. (problem or readLine("/tmp/kindle-inbox.status")
        or "No check since setup or restart.")
end

local function configured() return cfg.host ~= "" end

local function origin(c)
    return "https://" .. c.host .. (c.port == 443 and "" or ":" .. c.port)
end

-- Use the same HTTPS helper as delivery. An unsaved password never appears in
-- process arguments or the saved configuration. Remove the draft on dismissal.
local function setupRequest(c, mode, callback, id, failed)
    failed = failed or message
    local valid, err = Config.validate(c)
    if not valid then failed(err) return end
    if asleep or not Network:isWifiOn() or not Network:isConnected() then
        failed("Offline. Connect to Wi-Fi and try again.")
        return
    end
    local created, path = pcall(os.tmpname)
    if not created or not path then failed("Cannot create temporary settings.") return end
    local draft = Config.copy(c)
    if mode ~= "test" then draft.password = "unused" end
    local ok, reason = Config.save(draft, path)
    if not ok then os.remove(path) failed(reason) return end
    local title = (mode == "test" or mode == "probe") and "Testing connection…" or "Contacting inbox…"
    run({script, "setup", "0", "-", path, mode, id}, title, function(result)
        if result:sub(1,7) == "Error: " then failed(result:sub(8)) return end
        callback(result)
    end, function() os.remove(path) end, failed)
end

-- Older QRMessage versions draw a single pixel per module without dimensions
-- and ignore the title. Render KOReader's QR bitmap at native integer scale.
local function addCode(dialog, url)
    local screen = require("device").screen
    local BB = require("ffi/blitbuffer")
    local width = dialog:getAddedWidgetAvailableWidth()
    local height = screen:getHeight()
    -- MovableContainer.dimen only exists after the first paint.
    local frame = dialog.movable and dialog.movable[1]
    local controls = frame and frame:getSize().h or math.ceil(height * 0.27)
    local available = height - controls - math.ceil(height * 0.05)
    local space = math.floor(math.min(width, available, height * 0.68))
    local target = math.floor(space * 0.78)
    if target < 128 then return false end
    local image = require("ui/widget/qrwidget"):new{
        text = url, width = target, height = target, scale_factor = 1,
    }.image
    if not image then return false end
    local size = image:getWidth()
    if size < target / 2 or size > target then return false end
    local canvas = require("ui/widget/widget"):new{
        dimen = require("ui/geometry"):new{ w = width, h = space },
        not_focusable = true,
    }
    function canvas:paintTo(bb, x, y)
        -- Include the white quiet zone in the night mode correction.
        bb:paintRect(x, y, width, space, BB.COLOR_WHITE)
        bb:blitFrom(image, x + math.floor((width-size)/2), y + math.floor((space-size)/2),
                    0, 0, size, size)
        if screen.night_mode then bb:invertRect(x, y, width, space) end
    end
    dialog:addWidget(canvas)
    return true
end

local pair
local function showQR(c, previous)
    setupRequest(c, "start", function(result)
        local id, code, secret = result:match("^([a-f0-9]+) (%d+) ([a-f0-9]+)$")
        if not id or #id ~= 32 or #code ~= 6 or #secret ~= 64 then
            message("Could not start phone sign-in. Check that your server supports it.")
            return
        end
        local dialog
        local function confirm()
            setupRequest(c, "finish", function(answer)
                if answer ~= "approved" then
                    message("Waiting for approval. Enter the six digits on your phone, then tap I approved. If the code expired, tap New code.")
                    return
                end
                local signed = Config.copy(c)
                signed.password = secret
                saveForm(signed, dialog)
            end, id)
        end
        dialog = require("ui/widget/buttondialog"):new{
            title = "Scan with your phone and enter\n" .. code .. "\nApprove within 5 minutes.",
            title_align = "center", width_factor = 0.98, dismissable = false,
            buttons = {{
                {text = "Back", callback = function() UI:close(dialog) pair(c) end},
                {text = "New code", callback = function() showQR(c, dialog) end},
                {text = "I approved", callback = confirm},
            }},
        }
        local ok, added = pcall(addCode, dialog, origin(c) .. "/pair/" .. id)
        if not ok or not added then
            message("Cannot display a QR code on this reader. Use Sign in with password.")
            return
        end
        UI:close(previous)
        UI:show(dialog)
        UI:setDirty(dialog, "full")
    end)
end

local function test(c, dialog, pairing)
    local function summary(result)
        if not configured() then return result end
        return result .. "\n\n" .. lastDownload()
    end
    setupRequest(c, pairing and "probe" or "test", function(result)
        if not dialog then message(summary(result)) return end
        UI:show(require("ui/widget/confirmbox"):new{
            text = summary(result), cancel_text = "Edit",
            ok_text = pairing and "Show QR code" or "Save",
            ok_callback = function()
                if pairing then showQR(c, dialog) else saveForm(c, dialog) end
            end,
        })
    end, nil, function(reason) message(summary(reason)) end)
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

pair = function(draft)
    draft = draft or cfg
    local fields = deliveryFields(draft)
    table.insert(fields, 1, endpointField(draft.host ~= "" and origin(draft) or ""))
    edit("Sign in with phone", fields, function(v)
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
local function passwordSetup()
    local draft = Config.copy(cfg)
    local host = draft.host .. (draft.port == 443 and "" or ":" .. draft.port)
    local username, password = draft.user == "paired" and Config.defaults.user or draft.user, ""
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
                if not c.host then message("Enter an HTTPS hostname in the password form.") return end
                c.user = username
                if password ~= "" then
                    c.password = password
                elseif not configured() or c.host ~= cfg.host or c.port ~= cfg.port or c.user ~= cfg.user then
                    message("Enter the password for this server and username.")
                    return
                end
                fn(c, dialog)
            end
        end
        local fields = folder and deliveryFields(draft) or {
            endpointField(host),
            { description = "Device username", text = username },
            { description = "Device password", text_type = "password", text = password ~= "" and password or nil,
              hint = configured() and cfg.user ~= "paired" and "Leave blank to keep" or "Required" },
        }
        local actions = {{"Save", submit(saveForm)}, {"Test connection", submit(test)}}
        if not configured() then
            actions[3] = {folder and "Password" or "Folder and IPs", function(_, dialog)
                UI:close(dialog)
                page(not folder)
            end}
        end
        edit(folder and "Folder and IPs" or "Sign in with password", fields, read, actions)
    end
    page(false)
end

local function delivery()
    edit("Folder and IPs", deliveryFields(cfg), function(v)
        local c = Config.copy(cfg)
        c.folder, c.ip, c.fallback = v[1], v[2], v[3]
        return c
    end, {{"Save", saveForm}, {"Test connection", test}})
end

local function signOut()
    UI:show(require("ui/widget/confirmbox"):new{
        text = "Remove sign-in and settings from this reader? Downloaded books will stay.",
        ok_text = "Sign out",
        ok_callback = function()
            if not os.remove(Config.path) then message("Could not remove settings.") return end
            invalidate()
            cfg, problem = Config.copy(), nil
            os.remove("/tmp/kindle-inbox.route")
            os.remove("/tmp/kindle-inbox.status")
        end,
    })
end

local function signIn()
    local rows = {
        {{"Sign in with phone (QR)", pair}},
        {{"Sign in with password", passwordSetup}},
    }
    if configured() then table.insert(rows, {{"Sign out", signOut}}) end
    table.insert(rows, {{"Cancel"}})
    panel((problem and not configured() and problem .. "\n\n" or "")
        .. "Kindle Inbox\nChoose one sign-in method.", rows)
end

local function settings()
    local function change(c)
        if save(c) then settings() end
    end
    local function numbers(title, keys, labels)
        local fields = {}
        for i, key in ipairs(keys) do
            fields[i] = {description = labels[i] .. " (default " .. Config.defaults[key] .. ")",
                         text = tostring(cfg[key]), input_type = "number"}
        end
        edit(title, fields, function(values)
            local c = Config.copy(cfg)
            for i, key in ipairs(keys) do c[key] = values[i] end
            return c
        end, {{"Save", function(c, dialog)
            if save(c) then UI:close(dialog) settings() end
        end}})
    end
    local automatic = cfg.automatic == 1
    local function delay(n) return n == 0 and "off" or n .. "s" end
    local title = automatic and ("Automatic downloads on\nStart or wake " .. delay(cfg.wake)
        .. " · Reconnect " .. delay(cfg.connect) .. "\nBook close " .. delay(cfg.close)
        .. " · Cooldown " .. cfg.cooldown .. "s") or "Automatic downloads off\nManual downloads only"
    if automatic and cfg.wake + cfg.connect + cfg.close == 0 then
        title = "No automatic triggers active. Set a delay above zero to enable one."
    end
    title = title .. "\nUp to " .. cfg.limit .. (cfg.limit == 1 and " book" or " books")
        .. " in " .. cfg.budget .. "s per check.\nDefaults apply until you change them."
    panel(title, {
        {{automatic and "Turn off automatic downloads" or "Turn on automatic downloads", function()
            local c = Config.copy(cfg)
            c.automatic = 1 - c.automatic
            change(c)
        end}},
        {{"Edit automatic delays", function()
            numbers("Seconds (0 turns a trigger off)", {"wake", "connect", "close"},
                {"Start or wake", "Wi-Fi reconnect", "Book close"})
        end}},
        {{"Edit download limits", function()
            numbers("Download limits", {"cooldown", "budget", "limit"},
                {"Auto cooldown, seconds", "Time per check, seconds", "Books per check, 1–3"})
        end}},
        {{"Reset timing and limits", function()
            UI:show(require("ui/widget/confirmbox"):new{
                text = "Restore the default delays and download limits? Your sign-in, folder and automatic download switch will stay the same.",
                ok_text = "Reset", ok_callback = function()
                    local c = Config.copy(cfg)
                    for _, k in ipairs({"wake", "connect", "close", "cooldown", "budget", "limit"}) do
                        c[k] = Config.defaults[k]
                    end
                    change(c)
                end,
                cancel_callback = settings,
            })
        end}},
        {{"Done"}},
    })
end

local function openInbox()
    if not configured() then signIn() return end
    local method = cfg.user == "paired" and "phone" or "password"
    panel("Signed in with " .. method .. " · " .. cfg.host .. "\n" .. cfg.folder
        .. "\n\n" .. lastDownload(), {
        {{"Download books now", checkNow}},
        {{"Test connection and show status", function() test(Config.copy(cfg)) end}},
        {{"Folder and IPs", delivery}},
        {{"Download settings · Auto " .. (cfg.automatic == 1 and "on" or "off"), settings}},
        {{"Change sign-in or sign out", signIn}},
        {{"Close"}},
    })
end

function Inbox:init()
    self.ui.menu:registerToMainMenu(self)
    if started then return end
    script = self.path .. "/fetch.sh"
    started = true
    schedule(cfg.wake, "start")
end

function Inbox:addToMainMenu(items)
    items.kindle_inbox = {text = "Kindle Inbox", callback = openInbox}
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
