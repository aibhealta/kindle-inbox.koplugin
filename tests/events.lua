-- Run with Lua 5.1 or LuaJIT from the repository root.
local root = (arg and arg[1]) or "inbox.koplugin"
package.path = root .. "/?.lua;" .. package.path
package.loaded["datastorage"] = { getSettingsDir = function() return "." end }
local Config = require("inbox_config")
local tmp = os.tmpname()
Config.path = tmp .. " reader's.netrc"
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
local function edit(label, values, valid)
    tap(label)
    closed = nil
    dialog.values = values
    dialog.buttons[1][2].callback()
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
edit("Delivery folder and LAN", {"/books", "300.0.0.1"}, false)
edit("Delivery folder and LAN", {"/books/../plugins", ""}, false)
edit("Delivery folder and LAN", {"/My Books", "192.0.2.8"}, true)
local c = Config.load()
assert(c.host=="reader.invalid" and c.port==8443 and c.password=="test_token")
assert(c.ip=="192.0.2.8" and c.folder=="/My Books")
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
tap("Check now")
assert(runs==7)
tap("Forget server")
info.ok_callback()
assert(Config.load().host=="" and not files[marker])
assert(not plugin.onPageUpdate and not next(callbacks))
remove(tmp)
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
        assert(cmd:find("reader.invalid:8443:192.0.2.8",1,true))
        if cmd:find("/pair/start",1,true) then
            assert(cmd:find("POST",1,true))
            return true, link .. " 012345 " .. secret .. "\n"
        end
        assert(cmd:find("/pair/status/" .. link,1,true))
        return true, approved and "approved\n" or "pending\n"
    end,
}
edit("Pair with phone", {"http://wrong", "", "/Books"}, false)
assert(calls == 0)
edit("Pair with phone", {"reader.invalid:8443","192.0.2.8","/Books"}, true)
assert(info.text == "https://reader.invalid:8443/pair/" .. link and info.title:find("012345"))
assert(not next(callbacks) and calls==1 and Config.load().host=="")
info.dismiss_callback()
assert(calls==2 and Config.load().host=="")
approved=true
tap("Finish pairing")
local paired=Config.load()
assert(paired.host=="reader.invalid" and paired.folder=="/Books" and paired.port==8443)
assert(paired.user=="paired" and paired.password==secret and paired.ip=="192.0.2.8")
assert(not next(callbacks) and calls==3)
tap("Forget server")
info.ok_callback()
assert(Config.load().host=="")
print("Phone approval, QR isolation, manual finish and device credential storage passed")
