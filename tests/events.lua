-- Run with Lua 5.1 or LuaJIT from the repository root.
local root = (arg and arg[1]) or "inbox.koplugin"
package.path = root .. "/?.lua;" .. package.path
package.loaded["datastorage"] = { getSettingsDir = function() return "." end }
local Config = require("inbox_config")
local tmp = os.tmpname()
Config.path = tmp .. " reader's.netrc"
local draft = tmp .. ".test"
os.tmpname = function() return draft end
local dialog, info, closed
package.loaded["ui/widget/infomessage"] = {new = function(_, item) return item end}
package.loaded["ui/widget/confirmbox"] = {new = function(_, item) return item end}
package.loaded["ui/widget/multiinputdialog"] = {new = function(_, item)
    dialog = item
    item.onShowKeyboard = function() end
    item.getFields = function() return item.values end
    return item
end}
local now, runs, callbacks, online = 1000, 0, {}, false
local ui = {
    scheduleIn = function(_, delay, cb)
        assert(delay >= 1 and delay <= 120 and next(callbacks) == nil)
        callbacks[cb] = delay
    end,
    unschedule = function(_, cb) callbacks[cb] = nil end,
}
local function fire()
    local cb, delay = next(callbacks)
    assert(cb)
    callbacks[cb] = nil
    now = now + delay
    cb()
    assert(next(callbacks) == nil)
end
package.loaded["ui/widget/container/widgetcontainer"] = { extend = function(_, t) return t end }
package.loaded["ui/uimanager"] = ui
package.loaded["ui/network/manager"] = {
    isWifiOn = function() return online end,
    isConnected = function() assert(online) return online end,
}
local files, menu = {}, {}
ui.show = function(_, item) info = item end
ui.close = function(_, item) closed = item end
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
    runs = runs + 1
end
local plugin = dofile(root .. "/main.lua")
plugin.path = root
plugin.ui = {menu = {registerToMainMenu = function(_, item) item:addToMainMenu(menu) end}}
assert(plugin.is_doc_only == false)
plugin:init()
plugin:init()
local function tap(label)
    for _, item in ipairs(menu.kindle_inbox.sub_item_table) do
        if item.text == label then return item.callback() end
    end
    error(label)
end
local function press(name)
    for _, row in ipairs(dialog.buttons) do
        for _, b in ipairs(row) do if b.text == name then return b.callback() end end
    end
    error(name)
end
local function edit(label, values, valid)
    tap(label)
    closed = nil
    dialog.values = values
    press(label == "Pair with phone" and "Show QR code" or "Save")
    assert((closed == dialog) == valid, label)
end
plugin:onResume()
plugin:onNetworkConnected()
assert(not next(callbacks))
for _, host in ipairs({"http://bad", "a.org/path", "a:70000", "a:0", "a b", "user@place", "a;id"}) do
    edit("Server and sign-in", {host, "kindle", "test_token"}, false)
end
edit("Server and sign-in", {"https://reader.invalid:8443/", "kindle", "test_token"}, true)
assert(dialog.fields[3].text_type == "password")
edit("Server and sign-in", {"other.invalid", "kindle", ""}, false)
assert(not dialog.fields[3].text)
edit("Server and sign-in", {"reader.invalid", "kindle", ""}, false)
edit("Folder and IPs", {"/books", "300.0.0.1", ""}, false)
edit("Folder and IPs", {"/books/../plugins", "", ""}, false)
edit("Folder and IPs", {"/My Books", "192.0.2.8", "192.0.2.8"}, false)
edit("Folder and IPs", {"/My Books", "", "999.1.1.1"}, false)
edit("Folder and IPs", {"/My Books", "192.0.2.8", "192.0.2.9"}, true)
local c = Config.load()
assert(c.host=="reader.invalid" and c.port==8443 and c.password=="test_token")
assert(c.ip=="192.0.2.8" and c.folder=="/My Books" and c.fallback=="192.0.2.9")
edit("Transfer limits", {"5","60","4"}, false)
edit("Transfer limits", {"30","120","2"}, true)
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
plugin:onCloseDocument()
assert(not next(callbacks))
now = now + 500
plugin:onCloseDocument()
fire()
assert(runs == 2)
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
plugin:onSuspend()
plugin:onResume()
fire()
assert(runs == 4)
local marker = "/tmp/kindle-inbox.active"
local old = files[marker]
assert(old)
-- A failed wake launch must not suppress the first actual connection.
now = now + 5
plugin:onNetworkConnected()
plugin:onNetworkConnected()
fire()
assert(runs == 5)
plugin:onNetworkConnected()
assert(next(callbacks) == nil)
plugin:onSuspend()
assert(files[marker] == nil)
plugin:onResume()
fire()
assert(runs == 6 and old ~= files[marker])
-- The same delayed connection must do no work if the wake succeeded.
files["/tmp/kindle-inbox.ok"] = files[marker] .. "-" .. now
now = now + 5
plugin:onNetworkConnected()
fire()
assert(runs == 6)
plugin:onNetworkDisconnected()
assert(not files[marker])
files["/tmp/kindle-inbox.status"] = "Authentication failed"
tap("Status")
assert(info.text == "Authentication failed")
edit("Event delays", {"0","20","0"}, true)
plugin:onCloseDocument()
plugin:onResume()
assert(not next(callbacks))
plugin:onNetworkConnected()
local _, delay = next(callbacks)
assert(delay == 20)
tap("Automatic checks")
assert(not next(callbacks))
plugin:onNetworkConnected()
assert(not next(callbacks) and Config.load().automatic == 0)
package.loaded["ui/trapper"] = {
    wrap = function(_, fn) fn() end,
    dismissablePopen = function(_, cmd)
        assert(cmd:find("'manual'", 1, true))
        assert(not cmd:find("test_token",1,true))
        runs = runs + 1
        return true, "Books received: 2\n"
    end,
}
tap("Check now")
assert(runs==7 and info.text=="Books received: 2")
tap("Forget server")
info.ok_callback()
assert(Config.load().host=="" and not files[marker])
assert(not plugin.onPageUpdate and not next(callbacks))
print("Setup, credential handling, triggers, manual delivery and cancellation passed")

-- Pairing requires explicit phone approval. No device password in the URL or shell arguments.
local link, secret = string.rep("b",32), string.rep("a",64)
local calls, approved = 0, false
package.loaded["ui/widget/qrmessage"] = {new = function(_, item) return item end}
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
tap("Server and sign-in")
dialog.values = {"reader.invalid:8443", "kindle", "bad"}
press("Folder and IPs")
dialog.values = {"/My Books", "192.0.2.8", "192.0.2.9"}
press("Test connection")
assert(info.text=="Authentication failed" and not open(draft) and Config.load().host=="")
press("Sign-in")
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
tap("Folder and IPs")
dialog.values={"/Something else", "", "192.0.2.9"}
press("Test connection")
assert(info.text:find("verified") and Config.load().folder=="/My Books")
press("Cancel")
tap("Test connection")
assert(info.text:find("verified") and runs==7)
tap("Forget server")
info.ok_callback()
calls=0
edit("Pair with phone", {"http://wrong", "/Books", "", ""}, false)
assert(calls == 0)
tap("Pair with phone")
dialog.values={"reader.invalid:8443","/Books","192.0.2.8","192.0.2.9"}
press("Test connection")
assert(info.ok_text=="Show QR code" and info.text:find("Pairing available"))
assert(calls==1 and not open(draft))
info.ok_callback()
assert(info.text == "https://reader.invalid:8443/pair/" .. link and info.title:find("012345"))
assert(not next(callbacks) and calls==2 and Config.load().host=="")
info.dismiss_callback()
assert(calls==3 and Config.load().host=="" and info.ok_text=="Try again")
approved=true
tap("Finish pairing")
local paired=Config.load()
assert(paired.host=="reader.invalid" and paired.folder=="/Books" and paired.port==8443)
assert(paired.user=="paired" and paired.password==secret and paired.ip=="192.0.2.8")
assert(paired.fallback=="192.0.2.9" and info.ok_text=="Download now")
assert(not next(callbacks) and calls==4 and not open(draft) and runs==7)
tap("Forget server")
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
