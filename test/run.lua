-- Стенд: LuaJIT + заглушка jarvis.*. Запуск из корня проекта: luajit test/run.lua [live]
utf8 = { offset = function(s, n) local c = 0
  for i = 1, #s + 1 do local b = s:byte(i); if not b or b < 128 or b >= 192 then c = c + 1; if c == n then return i end end end end }
local J = {}
local function enc(v)
  local t = type(v)
  if t == "table" then
    if #v > 0 then local o = {}; for i, x in ipairs(v) do o[i] = enc(x) end; return "[" .. table.concat(o, ",") .. "]" end
    local o = {}; for k, x in pairs(v) do o[#o + 1] = enc(tostring(k)) .. ":" .. enc(x) end; return "{" .. table.concat(o, ",") .. "}"
  elseif t == "string" then return '"' .. v:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
  else return tostring(v) end
end
local function u8(c) if c < 128 then return string.char(c) elseif c < 2048 then return string.char(192 + math.floor(c / 64), 128 + c % 64)
  else return string.char(224 + math.floor(c / 4096), 128 + math.floor(c / 64) % 64, 128 + c % 64) end end
local function dec(s)
  local i, val = 1
  local function ws() i = s:find("%S", i) or #s + 1 end
  local E = { n = "\n", t = "\t", r = "\r", b = "\b", f = "\f" }
  local function str() local o = {}; i = i + 1
    while true do local c = s:sub(i, i); if c == "" then error("json") elseif c == '"' then i = i + 1; return table.concat(o)
      elseif c == "\\" then local e = s:sub(i + 1, i + 1)
        if e == "u" then o[#o + 1] = u8(tonumber(s:sub(i + 2, i + 5), 16)); i = i + 6 else o[#o + 1] = E[e] or e; i = i + 2 end
      else o[#o + 1] = c; i = i + 1 end end end
  function val() ws(); local c = s:sub(i, i)
    if c == '"' then return str()
    elseif c == "{" or c == "[" then local o, close = {}, c == "{" and "}" or "]"; i = i + 1; ws()
      if s:sub(i, i) == close then i = i + 1; return o end
      while true do ws(); if c == "{" then local k = str(); ws(); i = i + 1; o[k] = val() else o[#o + 1] = val() end
        ws(); local d = s:sub(i, i); i = i + 1; if d == close then return o elseif d ~= "," then error("json") end end
    end
    local w = s:match("^[%w%.%+%-]+", i) or error("json"); i = i + #w
    if w == "null" then return nil elseif w == "true" then return true elseif w == "false" then return false end
    return tonumber(w) or error("json") end
  return val()
end
J.encode, J.decode = enc, dec
local logs, fetch = {}, nil
jarvis = { settings = {}, json = J, log = function(t) logs[#logs + 1] = t end, status = function(t) jarvis.last_status = t end,
  fetch = function(u, o) return fetch(u, o) end }
local plugin = dofile("plugin/main.lua")
local bad = 0
local function check(name, ok, info) if not ok then bad = bad + 1 end; print((ok and "ok    " or "СБОЙ  ") .. name .. (info and "  | " .. info or "")) end
local function reply(text, extra) local m = { content = text }; for k, v in pairs(extra or {}) do m[k] = v end
  return { ok = true, status = 200, body = enc({ choices = { { message = m, finish_reason = extra and extra.finish or "stop" } } }) } end
local TOOL = { { type = "function", ["function"] = { name = "set_timer", description = "Поставить таймер", parameters = { type = "object",
  properties = { minutes = { type = "integer", description = "Минуты" } }, required = { "minutes" } } } } }
local SYS = { role = "system", content = "Ты Джарвис, голосовой помощник в колонке. Отвечай по-русски." }
local function talk(q) return { messages = { SYS, { role = "user", content = q } }, tools = TOOL, model = "gemini-4-live" } end

plugin.init(); check("статус без ключа", jarvis.last_status == "Впишите ключ Command Code")
local ok, e = pcall(plugin.chat, talk("привет")); check("ошибка без ключа", not ok, tostring(e))
jarvis.settings = { api_key = " user_test " }
local seen = {}
fetch = function(_, o) seen[#seen + 1] = dec(o.body); seen.auth = o.headers.Authorization; return reply("**Привет!**\n- раз\n- два") end
local r = plugin.chat(talk("привет"))
check("разметка убрана", r == "Привет!\nраз\nдва", r)
check("чужая модель из профиля заменена", seen[1].model == "deepseek/deepseek-v4.1-flash-fast", seen[1].model)
check("ключ очищен от пробелов", seen.auth == "Bearer user_test")
check("размышления выключены", seen[1].thinking.type == "disabled")
check("правила речи добавлены, исходник цел", seen[1].messages[1].content:find("вслух", 1, true) and not SYS.content:find("вслух", 1, true))
r = plugin.chat({ messages = { SYS, { role = "user", content = "json" } } }); check("служебный ответ не тронут", r == "**Привет!**\n- раз\n- два")
local n = 0; fetch = function(_, o) n = n + 1; return reply(n == 1 and "" or "Есть!") end
r = plugin.chat(talk("?")); check("пустой ответ → запасная", r == "Есть!" and n == 2)
n = 0; fetch = function() n = n + 1; if n == 1 then error("timeout") end; return reply("Есть!") end
r = plugin.chat(talk("?")); check("таймаут → запасная", r == "Есть!" and n == 2)
n = 0; fetch = function() n = n + 1; return { ok = false, status = 401, body = '{"error":{"message":"bad"}}' } end
ok, e = pcall(plugin.chat, talk("?")); check("401 без повтора", not ok and n == 1, tostring(e))
fetch = function() return { ok = false, status = 502, body = "<html>" } end
ok, e = pcall(plugin.chat, talk("?")); check("не-JSON ошибка", not ok, tostring(e))
fetch = function() return reply("Первое предложение. Второе обор", { finish = "length" }) end
r = plugin.chat(talk("?")); check("обрезанный ответ", r == "Первое предложение. Продолжить?", r)

if arg[1] == "live" then
  local f = io.open(os.getenv("HOME") .. "/.commandcode/auth.json"); local key = dec(f:read("*a")).apiKey; f:close()
  fetch = function(u, o)
    local base = os.tmpname(); local b = io.open(base, "w"); b:write(o.body); b:close()
    local c = io.popen("curl -sS -K - -o " .. base .. ".out -w '%{http_code}' > " .. base .. ".code", "w")
    c:write('url = "' .. u .. '"\nmax-time = ' .. o.timeout_ms / 1000 .. '\ndata-binary = "@' .. base .. '"\n')
    for k, v in pairs(o.headers) do c:write('header = "' .. k .. ": " .. v .. '"\n') end; c:close()
    local function rd(p) local h = io.open(p); local t = h and h:read("*a") or ""; if h then h:close() end; os.remove(p); return t end
    local body, code = rd(base .. ".out"), tonumber(rd(base .. ".code")) or 0; os.remove(base)
    if code == 0 then error("сеть") end
    return { ok = code < 300, status = code, body = body }
  end
  for _, m in ipairs({ "deepseek/deepseek-v4.1-flash", "deepseek/deepseek-v4.1-flash-fast" }) do
    jarvis.settings = { api_key = key, model = m }
    local a = plugin.chat(talk("Что ты умеешь?")); check(m .. " ответ", type(a) == "string" and #a > 10, tostring(type(a) == "string" and a))
    local req = talk("Поставь таймер на пять минут")
    local t = plugin.chat(req); local call = type(t) == "table" and t.tool_calls and t.tool_calls[1]
    check(m .. " вызвал таймер", call and call.name == "set_timer" and dec(call.arguments).minutes == 5, call and call.arguments or tostring(t))
    if call then
      req.messages[#req.messages + 1] = { role = "assistant", content = t.text, tool_calls = { { id = call.id, type = "function", ["function"] = { name = call.name, arguments = call.arguments } } } }
      req.messages[#req.messages + 1] = { role = "tool", tool_call_id = call.id, content = "Таймер на 5 минут поставлен" }
      local z = plugin.chat(req); check(m .. " ответ после таймера", type(z) == "string", tostring(z))
    end
  end
  jarvis.settings = { api_key = key }
  print("проверка связи: " .. plugin.panel_action().message)
  jarvis.settings = { api_key = "user_wrong" }
  ok, e = pcall(plugin.chat, talk("?")); check("живой 401", not ok, tostring(e))
end
for _, l in ipairs(logs) do print("лог: " .. l) end
print(bad == 0 and "ИТОГ: всё прошло" or "ИТОГ: сбоев " .. bad)
