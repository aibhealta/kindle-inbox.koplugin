-- Run with Lua 5.1 or LuaJIT from the repository root.
local root = (arg and arg[1]) or "inbox.koplugin"
package.path = root .. "/?.lua;" .. package.path
package.loaded["datastorage"] = { getSettingsDir = function() return "." end }
local Config = require("inbox_config")
local tmp = os.tmpname()
Config.path = tmp .. " reader's.netrc"
local draft = tmp .. ".test"
os.tmpname = function() return draft end
local dialog, info, closed, small
local screen = {getHeight = function() return 1072 end}
local function new(_, item) return item end
package.loaded["device"] = {screen=screen}
package.loaded["ui/geometry"] = {new=new}
package.loaded["ui/widget/widget"] = {new=new}
package.loaded["ffi/blitbuffer"] = {COLOR_WHITE=255}
package.loaded["ui/widget/qrwidget"] = {new = function(_, item)
    assert(item.width == item.height and item.width > 500 and item.scale_factor == 1)
    assert(item.text == "https://reader.invalid:8443/pair/" .. string.rep("b",32))
    return {image={getWidth=function() return math.floor(item.width/33)*33 end}}
end}
package.loaded["ui/widget/buttondialog"] = {new = function(_, item)
    item.movable = {{getSize = function() return {h=230} end}}
    item.getAddedWidgetAvailableWidth = function() return 697 end
    item.addWidget = function(self, canvas) self.canvas = canvas end
    return item
end}
package.loaded["ui/widget/infomessage"] = {new = function(_, item) return item end}
package.loaded["ui/widget/confirmbox"] = {new = function(_, item) return item end}
package.loaded["ui/widget/multiinputdialog"] = {new = function(_, item)
    dialog = item
    if small then
        item[1] = {dimen={h=250}}
        item.dialog_frame = {getSize=function() return {h=80+#item.fields*80} end}
    end
    item.onShowKeyboard = function() end
    item.getFields = function() return item.values end
    return item
end}
local now, runs, callbacks, online = 1000, 0, {}, false
local launched
local check, poll, polling, partial
local ui = {
    scheduleIn = function(_, delay, cb)
        -- The first callback is always a check. The only other one is the popup poll.
        check = check or cb
        if cb ~= check then
            assert(delay == 1 and not polling)
            poll, polling = cb, true
            return
        end
        assert(delay >= 1 and delay <= 120 and next(callbacks) == nil)
        callbacks[cb] = delay
    end,
    unschedule = function(_, cb) callbacks[cb] = nil if cb == poll then polling = false end end,
}
local function fire(deferred)
    local cb, delay = next(callbacks)
    assert(cb)
    callbacks[cb] = nil
    now = now + delay
    cb()
    assert((next(callbacks) ~= nil) == (deferred == true))
end
package.loaded["ui/widget/container/widgetcontainer"] = { extend = function(_, t) return t end }
package.loaded["ui/uimanager"] = ui
package.loaded["ui/network/manager"] = {
    isWifiOn = function() return online end,
    isConnected = function() assert(online) return online end,
}
local files, menu = {}, {}
ui.setDirty = function(_, panel, kind) assert(panel.canvas and kind == "full") end
ui.show = function(_, item) info = item end
ui.close = function(_, item)
    closed = item
    if item and item.dismiss_callback then item.dismiss_callback() end
end
local open, remove, execute = io.open, os.remove, os.execute
io.open = function(path, mode)
    if path:sub(1,#tmp) == tmp then return open(path, mode) end
    if mode == "r" and not files[path] then return nil end
    return {
        write = function(_, value) files[path] = value end,
        read = function() return files[path] end,
        close = function() end,
    }
end
os.remove = function(path)
    if path:sub(1,#tmp) == tmp then return remove(path) end
    files[path] = nil
end
os.time = function() return now end
os.execute = function(command)
    if command:match("^umask") then return execute(command) end
    assert(not command:find("test_token", 1, true))
    assert(command:find(Config.quote(Config.path), 1, true))
    assert(online and command:match("fetch.sh") and command:sub(-1) == "&")
    assert(command:find(files["/tmp/kindle-inbox.active"], 1, true))
    runs, launched = runs + 1, command
end
local marker, progress = "/tmp/kindle-inbox.active", "/tmp/kindle-inbox.progress"
-- Report progress for the newest pass, then let the popup poll once.
local function report(text, at)
    if text then files[progress] = files[marker] .. "-" .. (at or now) .. " " .. text end
    assert(polling)
    polling = false
    poll()
end
local plugin = dofile(root .. "/main.lua")
plugin.path = root
plugin.ui = {menu = {registerToMainMenu = function(_, item) item:addToMainMenu(menu) end}}
assert(plugin.is_doc_only == false)
plugin:init()
plugin:init()
local function button(panel, label)
    for _, row in ipairs(panel.buttons) do
        for _, b in ipairs(row) do if b.text == label then return b.callback end end
    end
end
local function press(name)
    return assert(button(dialog, name), name)()
end
local function selectAction(name)
    return assert(button(info, name), name)()
end
local function entry(items, label)
    for _, item in ipairs(items) do
        local text = item.text_func and item.text_func() or item.text
        if text == label or text:sub(1, #label+1) == label .. ":" then return item, text end
    end
end
local function inbox()
    return menu.kindle_inbox.sub_item_table_func()
end
local function tap(label)
    local rows = inbox()
    local item = entry(rows, label)
    if not item then
        local group = (label == "Download delays" or label == "Limits" or
            label == "Automatic downloads" or label == "Reset timing and limits")
            and "Download settings" or "Account and server"
        item = entry(assert(entry(rows, group)).sub_item_table, label)
    end
    return assert(item, label).callback({}) -- KOReader passes its menu to callbacks.
end
package.loaded["libs/libkoreader-lfs"] = {attributes = function(path, what)
    if what == "size" then
        assert(path == "/My Books/.inbox.part")
        return partial
    end
    assert(what == "mode")
    if path ~= Config.defaults.folder then return "directory" end
end}
package.loaded["ui/widget/pathchooser"] = {
    new = new,
    genItemTableFromPath = function(_, dir)
        return {{path=dir .. "/."}, {path=dir .. "/Books"}}
    end,
    onMenuSelect = function(self, item) self.path = item.path end,
}
local function choose(path)
    tap("Download folder")
    assert(info.select_directory and not info.select_file and not info.show_files)
    info.onConfirm(path)
end
local function edit(label, values, valid)
    tap(label)
    closed = nil
    dialog.values = values
    press(label == "Sign in with phone (QR)" and "Show QR code" or "Save")
    assert((closed == dialog) == valid, label)
end
plugin:onResume()
plugin:onNetworkConnected()
assert(not next(callbacks))
assert(not menu.kindle_inbox.callback)
assert(#inbox() == 3 and entry(inbox(), "Sign in with phone (QR)") and entry(inbox(), "Sign in with password"))
assert(not entry(inbox(), "Download books now"))
tap("Download folder")
assert(info.path == "/mnt/us/documents")
local rows = info:genItemTableFromPath(info.path)
info:onMenuSelect(rows[2])
assert(info.path == "/mnt/us/documents/Books")
rows = info:genItemTableFromPath(info.path)
assert(rows[1].text == "Select this folder")
info.onMenuHold = function(self, row)
    assert(row.path == self.path .. "/.")
    self.onConfirm(self.path)
end
info:onMenuSelect(rows[1])
assert(Config.load().host == "" and not open(Config.path))
for _, host in ipairs({"http://bad", "a.org/path", "a:70000", "a:0", "a b", "user@place", "a;id"}) do
    edit("Sign in with password", {host, "kindle", "test_token"}, false)
end
edit("Sign in with password", {"https://reader.invalid:8443/", "kindle", "test_token"}, true)
assert(dialog.fields[3].text_type == "password")
assert(info.ok_text=="Download now" and info.text:find("Automatic downloads are on"))
edit("Sign in with password", {"other.invalid", "kindle", ""}, false)
assert(not dialog.fields[3].text)
edit("Sign in with password", {"reader.invalid", "kindle", ""}, false)
assert(Config.load().folder == "/mnt/us/documents/Books")
tap("Download folder") -- dismiss without choosing
assert(info.path == Config.load().folder)
choose("/books/../plugins")
assert(Config.load().folder == "/mnt/us/documents/Books")
choose("/My Books")
edit("Server IPs", {"300.0.0.1", ""}, false)
edit("Server IPs", {"192.0.2.8", "192.0.2.8"}, false)
edit("Server IPs", {"", "999.1.1.1"}, false)
edit("Server IPs", {"192.0.2.8", "192.0.2.9"}, true)
local c = Config.load()
assert(c.host=="reader.invalid" and c.port==8443 and c.password=="test_token")
assert(c.ip=="192.0.2.8" and c.folder=="/My Books" and c.fallback=="192.0.2.9")
local settings = entry(inbox(), "Download settings").sub_item_table
local _, delays = entry(settings, "Download delays")
local _, limits = entry(settings, "Limits")
assert(delays:find("6s") and delays:find("2s") and delays:find("1s"))
assert(limits:find("3 books") and limits:find("90s") and limits:find("30s"))
edit("Limits", {"5","60","4"}, false)
edit("Limits", {"30","120","2"}, true)
assert(Config.load().limit == 2)
plugin:onResume()
fire()
assert(runs == 0)
online = true
plugin:onNetworkConnected()
plugin:onResume()
plugin:onNetworkConnected()
fire()
assert(runs == 1)
-- The popup follows a pass from looking, to each download, to the result.
local popup = info
assert(popup.text:find("Looking for new books") and not popup.timeout)
report()
assert(info == popup and polling)
report("book 1 2 1000 A_Good_Book-0123456789abcdef.fb2.zip")
assert(closed == popup and info.text:find("Downloading book 1 of 2…\nA Good Book\nTap to hide.", 1, true))
partial = 600
report()
assert(info.text:find("A Good Book\n50%", 1, true))
popup, partial = info, 700
report()
assert(info == popup)
partial = nil
report("done 2")
assert(closed == popup and info.text == "Received 2 new books." and info.timeout and not polling)
plugin:onCloseDocument()
assert(not next(callbacks))
now = now + 500
plugin:onCloseDocument()
fire()
assert(runs == 2)
-- Nothing waiting, or no route: an automatic check just closes its popup.
popup = info
report("done 0")
assert(closed == popup and info == popup and not polling)
now = now + 60
plugin:onCloseDocument()
plugin:onSuspend()
plugin:onNetworkConnected()
assert(not next(callbacks))
plugin:onResume()
plugin:onNetworkDisconnected()
assert(not next(callbacks))
plugin:onNetworkConnected()
fire()
assert(runs == 3)
-- Hiding lasts for the pass, but new books or a failed download still report.
popup = info
ui:close(popup)
report("book 1 1 1000 Book-0123456789abcdef.epub")
assert(info == popup and polling)
report("failed Low storage")
assert(info.text == "Low storage" and not polling)
now = now + 60
plugin:onCloseDocument()
fire()
popup = info
report("missed Connection failed")
assert(closed == popup and info == popup and not polling)
now = now + 60
plugin:onCloseDocument()
fire()
popup = info
assert(polling)
plugin:onSuspend()
assert(closed == popup and not polling)
plugin:onResume()
fire()
assert(runs == 6)
local old = files[marker]
assert(old)
-- A failed wake launch must not suppress the first actual connection.
now = now + 5
plugin:onNetworkConnected()
plugin:onNetworkConnected()
-- The reconnect waits on the wake pass, whose download stays visible.
report("book 1 1 1000 Book-0123456789abcdef.epub")
popup = info
local wake = now
fire()
assert(runs == 7 and info == popup)
report("book 1 1 1000 Book-0123456789abcdef.epub", wake)
assert(info == popup)
report("done 1", wake)
assert(info == popup and polling)
report("done 1")
assert(info.text == "Received 1 new book.")
plugin:onNetworkConnected()
assert(next(callbacks) == nil)
plugin:onSuspend()
assert(files[marker] == nil)
plugin:onResume()
fire()
assert(runs == 8 and old ~= files[marker])
-- The same delayed connection must do no work if the wake succeeded.
files["/tmp/kindle-inbox.ok"] = files[marker] .. "-" .. now
now = now + 5
plugin:onNetworkConnected()
fire()
assert(runs == 8)
plugin:onNetworkDisconnected()
assert(not files[marker])
files["/tmp/kindle-inbox.status"] = "Authentication failed"
tap("Last download check")
assert(info.text:find("Authentication failed"))
assert(entry(inbox(), "Account and server").text:find("password"))
tap("Reset timing and limits")
assert(info.ok_text=="Reset")
info.ok_callback()
assert(Config.load().limit == 3 and Config.load().budget == 90)
assert(Config.load().ip=="192.0.2.8" and Config.load().folder == "/My Books")
assert(files["/tmp/kindle-inbox.status"]=="Authentication failed")
edit("Download delays", {"0","20","0"}, true)
plugin:onCloseDocument()
plugin:onResume()
assert(not next(callbacks))
plugin:onNetworkConnected()
local _, delay = next(callbacks)
assert(delay == 20)
tap("Automatic downloads")
assert(not entry(settings, "Automatic downloads").checked_func())
assert(not next(callbacks))
plugin:onNetworkConnected()
assert(not next(callbacks) and Config.load().automatic == 0)
assert(not polling)
for state, text in pairs({["done 2"]="Received 2 new books.", ["done 0"]="No new books.",
                          ["missed Authentication failed"]="Authentication failed"}) do
    tap("Download books now")
    assert(info.text:find("Looking for new books") and polling)
    report(state)
    assert(info.text==text and not polling)
end
-- A killed helper cannot leave the popup or its poll behind.
now = now + 1
tap("Download books now")
popup = info
for _ = 1, 2 * 90 + 31 do report() end
assert(not polling and closed==popup and info.text:find("No response"))
tap("Download books now")
popup = info
plugin:onExit()
assert(not polling and closed==popup)
-- An automatic check waits until a manual download has reported.
tap("Automatic downloads")
now = now + 60
tap("Download books now")
now = now + 60
plugin:onNetworkConnected()
fire(true)
assert(runs == 14 and polling)
report("done 1", now - 80)
assert(info.text == "Received 1 new book.")
fire()
assert(runs == 15 and info.text:find("Looking"))
report("done 0")
tap("Automatic downloads")
package.loaded["ui/widget/menu"] = {new = new}
local book = string.rep("c",64)
local before = runs
package.loaded["ui/trapper"] = {wrap = function(_, fn) fn() end}
package.loaded["ui/trapper"].dismissablePopen = function(_, cmd)
    assert(cmd:find("'history'",1,true))
    local f = assert(open(draft))
    assert(f:read("*a"):find("password test_token", 1, true))
    f:close()
    if cmd:find("'40'",1,true) then return true, "empty" end
    return true, book .. " 1 Test_Book-" .. book:sub(1,16) .. ".epub\n" ..
        string.rep("d",64) .. " 0 Another.epub\nmore 40\n"
end
tap("Download history")
local history = info.item_table
assert(history[1].text == "Test Book.epub" and not open(draft))
history[2].callback()
assert(info.text:find("No verified") and runs == before)
history[3].callback()
assert(info.text:find("No previous"))
tap("Download history")
info.item_table[1].callback()
assert(info.text:find("/My Books") and runs == before)
info.ok_callback()
assert(runs == before + 1 and launched:find("'resend' '" .. book .. "'", 1, true))
assert(info.text:find("Requesting book") and polling)
report("book 1 1 1000 Test_Book-0123456789abcdef.epub")
assert(info.text:find("Downloading book…\nTest Book\n", 1, true))
report("resent Book downloaded again.")
assert(info.text == "Book downloaded again." and not polling)
tap("Sign out")
info.ok_callback()
assert(Config.load().host=="" and not files[marker])
assert(not plugin.onPageUpdate and not next(callbacks))
print("Setup, credential handling, triggers, manual delivery and cancellation passed")

-- Pairing requires explicit phone approval. No device password in the URL or shell arguments.
local link, secret = string.rep("b",32), string.rep("a",64)
local calls, approved = 0, false
ui.nextTick = function(_, fn) fn() end
package.loaded["ui/trapper"] = {
    wrap = function(_, fn) fn() end,
    dismissablePopen = function(_, cmd)
        calls = calls + 1
        assert(not cmd:find(secret,1,true))
        assert(not cmd:find("test_token",1,true))
        assert(cmd:find(Config.quote(draft), 1, true))
        local f = assert(open(draft))
        local content = f:read("*a")
        f:close()
        assert(content:find("machine reader.invalid ",1,true))
        assert(content:find("# fallback 192.0.2.9",1,true))
        if cmd:find("'start'",1,true) then
            return true, link .. " 012345 " .. secret .. "\n"
        elseif cmd:find("'probe'",1,true) then
            return true, "Pairing available via primary IP."
        elseif cmd:find("'test'",1,true) then
            if content:find("password bad",1,true) then return true, "Error: Authentication failed" end
            return true, "Sign-in verified via fallback IP."
        end
        assert(cmd:find("'finish'",1,true) and cmd:find(link,1,true))
        return true, approved and "approved\n" or "pending\n"
    end,
}
-- A failed or cancelled test leaves the form, saved settings and queue alone.
choose("/My Books")
tap("Sign in with password")
dialog.values = {"reader.invalid:8443", "kindle", "bad"}
press("Server IPs")
dialog.values = {"192.0.2.8", "192.0.2.9"}
press("Test connection")
assert(info.text=="Authentication failed" and not open(draft) and Config.load().host=="")
press("Password")
assert(dialog.fields[3].text=="bad")
dialog.values = {"reader.invalid:8443", "kindle", "test_token"}
online=false
press("Test connection")
assert(info.text:find("Offline") and calls==1)
online=true
press("Test connection")
assert(info.text:find("fallback") and info.ok_text=="Save" and Config.load().host=="")
assert(not open(draft))
info.ok_callback()
assert(Config.load().folder=="/My Books" and Config.load().fallback=="192.0.2.9")
tap("Server IPs")
dialog.values={"", "192.0.2.9"}
press("Test connection")
assert(info.text:find("verified") and Config.load().folder=="/My Books")
press("Cancel")
files["/tmp/kindle-inbox.status"]="Books received: 2"
tap("Test connection")
assert(info.text:find("verified") and info.text:find("Books received: 2") and runs==before+1)
online=false
tap("Test connection")
assert(info.text:find("Offline") and info.text:find("Books received: 2"))
online=true
tap("Sign out")
info.ok_callback()
calls=0
choose("/Books")
edit("Sign in with phone (QR)", {"http://wrong", "", ""}, false)
assert(calls == 0)
small = true
tap("Sign in with phone (QR)")
assert(#dialog.fields==1)
dialog.values={"reader.invalid:8443"}
press("Next")
dialog.values={"192.0.2.8"}
press("Back")
assert(dialog.fields[1].text=="reader.invalid:8443")
dialog.values={"reader.invalid:8443"}
press("Next")
assert(dialog.fields[1].text=="192.0.2.8")
dialog.values={"192.0.2.8"}
press("Next")
dialog.values={"192.0.2.9"}
small = false
press("Test connection")
assert(info.ok_text=="Show QR code" and info.text:find("Pairing available"))
assert(calls==1 and not open(draft))
info.ok_callback()
local qr = info
assert(qr.canvas and qr.title:find("012345") and not qr.title:find(secret))
assert(not next(callbacks) and calls==2 and Config.load().host=="")
local rect, painted, inverted
local surface = {
    paintRect=function(_, x, y, w, h, color) rect={x,y,w,h,color} end,
    blitFrom=function(_, _, x, y, _, _, w, h)
        assert(w == h and w >= 500 and x >= 4*math.floor(w/33) and y >= 4*math.floor(w/33))
        painted = true
    end,
    invertRect=function() inverted=true end,
}
qr.canvas:paintTo(surface,0,0)
assert(rect[5]==255 and painted and not inverted)
screen.night_mode=true
qr.canvas:paintTo(surface,0,0)
assert(inverted)
assert(button(qr, "I approved"))()
assert(calls==3 and Config.load().host=="" and info.text:find("Waiting for approval") and closed~=qr)
assert(button(qr, "New code"))()
assert(info.canvas and calls==4 and closed==qr)
selectAction("Back")
assert(dialog.fields[2].text=="192.0.2.8" and dialog.fields[3].text=="192.0.2.9")
dialog.values={"reader.invalid:8443","192.0.2.8","192.0.2.9"}
press("Show QR code")
approved=true
selectAction("I approved")
local paired=Config.load()
assert(paired.host=="reader.invalid" and paired.folder=="/Books" and paired.port==8443)
assert(paired.user=="paired" and paired.password==secret and paired.ip=="192.0.2.8")
assert(paired.fallback=="192.0.2.9" and info.ok_text=="Download now")
assert(not next(callbacks) and calls==6 and not open(draft) and runs==before+1)
assert(entry(inbox(), "Account and server").text:find("phone"))
assert(entry(inbox(), "Download folder").text_func():find("/Books"))
tap("Sign in with password")
assert(dialog.fields[2].text=="kindle" and not dialog.fields[3].text)
assert(not button(dialog, "Server IPs"))
tap("Sign out")
info.ok_callback()
assert(Config.load().host=="")
-- Previously released settings have no fallback.
local legacy = assert(open(Config.path,"w"))
legacy:write("machine reader.invalid login kindle password test_token\n# ip 192.0.2.8\n# folder /Books\n")
legacy:close()
local oldConfig=Config.load()
assert(oldConfig.ip=="192.0.2.8" and oldConfig.fallback=="" and oldConfig.folder=="/Books")
remove(Config.path)
remove(tmp)
print("Draft connection tests, fallback, QR approval, manual results and upgrade passed")
