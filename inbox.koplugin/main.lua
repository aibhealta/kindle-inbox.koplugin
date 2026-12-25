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

-- One popup follows the current pass from looking to downloading to the result.
-- Polling reads a local file, and only while that pass is running.
local popup, watch

local function closePopup()
    local old = popup
    popup = nil
    if old then UI:close(old) end
end

local function showPopup(text)
    if watch.hidden or watch.text == text then return end
    watch.text = text
    closePopup()
    local box
    box = require("ui/widget/infomessage"):new{
        text = text .. "\n\nTap to hide.",
        -- KOReader also calls this when the plugin closes the popup itself.
        dismiss_callback = function()
            if popup ~= box then return end
            popup = nil
            if watch then watch.hidden = true end
        end,
    }
    popup = box
    UI:show(box)
end

local function downloading(details)
    local n, total, size, name = details:match("^(%d+) (%d+) (%d+) (%S+)$")
    if not n then return end
    -- The server names files Title_words-<16 hex digits>.ext
    local title = name:gsub("%-" .. ("%x"):rep(16) .. "%..*$", ""):gsub("_", " ")
    local text = (total == "1" and "Downloading book…" or "Downloading book " .. n .. " of " .. total .. "…")
        .. "\n" .. title
    -- Coarse steps keep e-ink redraws rare.
    local bytes = require("libs/libkoreader-lfs").attributes(cfg.folder .. "/.inbox.part", "size") or 0
    local percent = math.min(100, math.floor(bytes * 4 / tonumber(size)) * 25)
    if percent > 0 then text = text .. "\n" .. percent .. "%" end
    showPopup(text)
end

local poll
local function endWatch()
    if watch then UI:unschedule(poll) end
    watch = nil
    closePopup()
end

poll = function()
    if not watch then return end
    local pass, state, details = (readLine("/tmp/kindle-inbox.progress") or ""):match("^(%S+) (%S+) ?(.*)$")
    local manual = watch.manual
    if pass == watch.pass and state ~= "book" then
        endWatch()
        if state == "done" then
            local count = tonumber(details) or 0
            if count > 0 then
                UI:show(require("ui/widget/infomessage"):new{
                    text = count == 1 and "Received 1 new book." or "Received " .. count .. " new books.",
                    timeout = 4,
                })
            elseif manual then
                message("No new books.")
            end
        elseif state == "failed" or manual then
            message(details)
        end
        return
    end
    -- An earlier pass in this session may still be downloading while this one waits.
    if state == "book" and session and pass:sub(1, #session + 1) == session .. "-" then
        downloading(details)
    end
    watch.ticks = watch.ticks + 1
    -- Allow for waiting on an earlier pass. This only matters if the helper was killed.
    if watch.ticks > 2 * cfg.budget + 30 then
        endWatch()
        if manual then message("No response from the inbox helper. Check installation and Wi-Fi.") end
        return
    end
    UI:scheduleIn(1, poll)
end

local function startWatch(pass, text, manual)
    if manual or not watch then
        endWatch()
        watch = {pass = pass, manual = manual, ticks = 0}
        showPopup(text)
    else
        -- A reconnect takes over the popup, which stays hidden if it was hidden.
        UI:unschedule(poll)
        watch.pass, watch.ticks = pass, 0
    end
    UI:scheduleIn(1, poll)
end

local function check(redownload)
    local kind = queued
    queued = false
    if asleep or cfg.host == "" then return end
    if kind ~= "manual" and watch and watch.manual then
        -- Let a download the user asked for report its own result first.
        queued = kind
        UI:scheduleIn(5, check)
        return
    end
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
    if redownload then args[6], args[7] = "resend", redownload end
    startWatch(session .. "-" .. now, redownload and "Requesting book…" or "Looking for new books…",
        kind == "manual")
    run(args)
end

local function download(digest)
    if queued then UI:unschedule(check) end
    queued = "manual"
    check(digest)
end

local function checkNow()
    download()
end

local function invalidate()
    endWatch()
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
    if mode ~= "test" and mode ~= "history" then draft.password = "unused" end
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

local function chooseFolder()
    local PathChooser = require("ui/widget/pathchooser")
    local lfs = require("libs/libkoreader-lfs")
    -- The default Inbox may not exist before the first successful download.
    local path = cfg.folder
    while path ~= "/" and lfs.attributes(path, "mode") ~= "directory" do
        path = path:match("^(.+)/[^/]*$") or "/"
    end
    UI:show(PathChooser:new{
        title = "Download folder", path = path,
        select_directory = true, select_file = false, show_files = false,
        -- Make the native current-folder row work with a tap as well as a hold.
        genItemTableFromPath = function(self, dir)
            local rows = PathChooser.genItemTableFromPath(self, dir)
            if rows[1] and rows[1].path == dir .. "/." then
                rows[1].text = "Select this folder"
            end
            return rows
        end,
        onMenuSelect = function(self, item)
            if item.path:sub(-2) == "/." then return self:onMenuHold(item) end
            return PathChooser.onMenuSelect(self, item)
        end,
        onConfirm = function(folder)
            local c = Config.copy(cfg)
            c.folder = folder
            if not configured() then
                if not Config.validFolder(folder) then message("Choose a folder below the root.") return end
                cfg = c -- Saved with the first successful sign-in.
            else
                save(c)
            end
        end,
    })
end

local function addressFields(c)
    return {
        { description = "Primary IPv4 (optional)", text = c.ip, hint = "Use DNS" },
        { description = "Fallback IPv4 (optional)", text = c.fallback, hint = "None" },
    }
end

pair = function(draft)
    draft = draft or cfg
    local fields = addressFields(draft)
    table.insert(fields, 1, endpointField(draft.host ~= "" and origin(draft) or ""))
    edit("Sign in with phone", fields, function(v)
        local c = Config.copy(cfg)
        c.host, c.port = Config.endpoint(v[1])
        if not c.host then return nil, "Enter an HTTPS hostname and optional port." end
        c.ip, c.fallback = v[2], v[3]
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
    local function page(addresses)
        local function read(v)
            if addresses then
                draft.ip, draft.fallback = v[1], v[2]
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
        local fields = addresses and addressFields(draft) or {
            endpointField(host),
            { description = "Device username", text = username },
            { description = "Device password", text_type = "password", text = password ~= "" and password or nil,
              hint = configured() and cfg.user ~= "paired" and "Leave blank to keep" or "Required" },
        }
        local actions = {{"Save", submit(saveForm)}, {"Test connection", submit(test)}}
        if not configured() then
            actions[3] = {addresses and "Password" or "Server IPs", function(_, dialog)
                UI:close(dialog)
                page(not addresses)
            end}
        end
        edit(addresses and "Server IPs" or "Sign in with password", fields, read, actions)
    end
    page(false)
end

local function editAddresses()
    edit("Server IPs", addressFields(cfg), function(v)
        local c = Config.copy(cfg)
        c.ip, c.fallback = v[1], v[2]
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

local function settings()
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
            if save(c) then UI:close(dialog) end
        end}})
    end
    local function delay(n) return n == 0 and "off" or n .. "s" end
    return {
        { text = "Automatic downloads", checked_func = function() return cfg.automatic == 1 end,
          callback = function()
              local c = Config.copy(cfg)
              c.automatic = 1 - c.automatic
              save(c)
          end },
        { text_func = function()
              if cfg.wake + cfg.connect + cfg.close == 0 then return "Download delays: all off" end
              return "Download delays: wake " .. delay(cfg.wake) .. ", Wi-Fi " .. delay(cfg.connect)
                  .. ", close " .. delay(cfg.close)
          end, help_text = "Start or wake / Wi-Fi reconnect / book close. Set a delay to zero to disable it.",
          callback = function()
              numbers("Seconds (0 turns a trigger off)", {"wake", "connect", "close"},
                  {"Start or wake", "Wi-Fi reconnect", "Book close"})
          end },
        { text_func = function()
              return "Limits: " .. cfg.limit .. (cfg.limit == 1 and " book" or " books")
                  .. " in " .. cfg.budget .. "s · " .. cfg.cooldown .. "s cooldown"
          end, callback = function()
              numbers("Download limits", {"cooldown", "budget", "limit"},
                  {"Auto cooldown, seconds", "Time per check, seconds", "Books per check, 1–3"})
          end, separator = true },
        { text = "Reset timing and limits", callback = function()
              UI:show(require("ui/widget/confirmbox"):new{
                  text = "Restore the default delays and download limits? Your sign-in, folder and automatic download switch will stay the same.",
                  ok_text = "Reset", ok_callback = function()
                      local c = Config.copy(cfg)
                      for _, k in ipairs({"wake", "connect", "close", "cooldown", "budget", "limit"}) do
                          c[k] = Config.defaults[k]
                      end
                      save(c)
                  end,
              })
          end },
    }
end

local function history(offset)
    local account = cfg
    setupRequest(account, "history", function(result)
        if account ~= cfg then return end
        if result == "empty" then message("No previous downloads.") return end
        local menu
        local rows = {}
        for line in result:gmatch("[^\n]+") do
            local digest, available, name = line:match("^([a-f0-9]+) ([01]) ([%w_.%-]+)$")
            local more = line:match("^more (%d+)$")
            if more then
                table.insert(rows, {text = "Older downloads…", callback = function()
                    UI:close(menu)
                    history(more)
                end})
            elseif digest and #digest == 64 then
                local title = name:gsub("%-" .. digest:sub(1,16) .. "%.", "."):gsub("_", " ")
                table.insert(rows, {text = title, mandatory = available == "0" and "Unavailable" or nil,
                    callback = function()
                        if available == "0" then message("No verified archive copy is available.") return end
                        UI:show(require("ui/widget/confirmbox"):new{
                            text = "Download " .. title .. " again to " .. account.folder
                                .. "?\n\nExisting files will be kept.",
                            ok_text = "Download again", ok_callback = function()
                                UI:close(menu)
                                if account == cfg then download(digest) end
                            end,
                        })
                    end})
            else
                message("Unexpected download history response.")
                return
            end
        end
        menu = require("ui/widget/menu"):new{title = "Download history", item_table = rows}
        UI:show(menu)
    end, offset or "0")
end

local function inboxMenu()
    local account = {
        { text = "Sign in with phone (QR)", callback = function() pair() end },
        { text = "Sign in with password", callback = passwordSetup },
    }
    local folder = { text_func = function() return "Download folder: " .. cfg.folder end,
                     callback = chooseFolder }
    if not configured() then
        table.insert(account, 1, folder)
        if problem then
            table.insert(account, {text = "Settings error", callback = function() message(problem) end})
        end
        return account
    end
    table.insert(account, {text = "Server IPs", callback = editAddresses, separator = true})
    table.insert(account, {text = "Sign out", callback = signOut})
    local method = cfg.user == "paired" and "phone" or "password"
    return {
        { text = "Download books now", callback = checkNow },
        { text = "Download history", callback = function() history() end },
        { text = "Last download check", callback = function() message(lastDownload()) end },
        { text = "Test connection", callback = function() test(Config.copy(cfg)) end, separator = true },
        folder,
        { text = "Download settings", sub_item_table = settings() },
        { text = "Account and server: " .. cfg.host .. " (" .. method .. ")", sub_item_table = account },
    }
end

function Inbox:init()
    self.ui.menu:registerToMainMenu(self)
    if started then return end
    script = self.path .. "/fetch.sh"
    started = true
    schedule(cfg.wake, "start")
end

function Inbox:addToMainMenu(items)
    items.kindle_inbox = {text = "Kindle Inbox", sub_item_table_func = inboxMenu}
end

function Inbox:onResume()
    asleep = false
    schedule(cfg.wake, "wake")
end

function Inbox:onNetworkConnected() schedule(cfg.connect, "connection") end
function Inbox:onCloseDocument() schedule(cfg.close, "close") end
function Inbox:onNetworkDisconnected() invalidate() end

-- KOReader waits for every window to close before it exits.
function Inbox:onExit() endWatch() end
function Inbox:onRestart() endWatch() end

function Inbox:onSuspend()
    asleep = true
    invalidate()
end

return Inbox
