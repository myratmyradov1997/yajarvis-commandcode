-- Command Code для YaJarvis: текстовая модель для режима «Свой пайплайн».
-- Ядро и Command Code говорят на одном языке (OpenAI chat/completions), поэтому сообщения и
-- инструменты передаются как есть. Плагин добавляет ключ, отключает размышления и страхует от пустых ответов.

local URL = "https://api.commandcode.ai/provider/v1/chat/completions"
local DEFAULT_MODEL = "deepseek/deepseek-v4.1-flash-fast"
local DEFAULT_SPARE = "deepseek/deepseek-v4.1-flash"

-- Ядро ждёт плагин 20 секунд: столько помещается в две попытки.
local TIMEOUT_MS = 9000
local MAX_TOKENS = 900

local SPEECH_RULES = "\n\nОтвет сразу прочитают вслух. Пиши обычным текстом: без разметки, списков, ссылок и эмодзи. "
  .. "Обычно хватает одного-двух предложений. Не извиняйся без причины и не повторяй уже сказанное."

local REASONS = {
  [400] = "сервис не принял запрос",
  [401] = "ключ API не подходит или истёк, проверьте его в настройках плагина",
  [402] = "закончился лимит подписки Command Code",
  [403] = "доступ закрыт: модель не входит в подписку или сервис недоступен из вашей сети",
  [404] = "такой модели нет",
  [429] = "достигнут лимит запросов, повторите позже",
}

local function api_key()
  return (tostring(jarvis.settings.api_key or ""):gsub("%s+", ""))
end

-- В профиле может остаться модель от прежнего движка, например Gemini. У Command Code в имени есть «/».
local function pick_model(requested)
  for _, id in ipairs({ requested or "", jarvis.settings.model or "" }) do
    if id:find("^[%w%-]+/[%w%-%.]+$") then return id end
  end
  return DEFAULT_MODEL
end

local function spare_model(main)
  local spare = jarvis.settings.spare_model or DEFAULT_SPARE
  if spare == main then spare = main == DEFAULT_SPARE and DEFAULT_MODEL or DEFAULT_SPARE end
  return spare
end

local function clip(text, chars)
  local stop = utf8.offset(text, chars + 1)
  return stop and text:sub(1, stop - 1) or text
end

-- Звёздочки, решётки и чёрточки списков колонка прочитала бы вслух.
local function plain(text)
  text = ("\n" .. text):gsub("%*%*", ""):gsub("`", "")
  text = text:gsub("\n%s*#+%s+", "\n"):gsub("\n%s*[%-%*]%s+", "\n"):gsub("\n%s*•%s*", "\n")
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Копия сообщений с правилами речи в первой системной подсказке. Исходную таблицу не меняем.
local function with_speech_rules(source)
  local messages, added = {}, false
  for i, msg in ipairs(source) do
    if not added and msg.role == "system" and type(msg.content) == "string" then
      messages[i] = { role = "system", content = msg.content .. SPEECH_RULES }
      added = true
    else
      messages[i] = msg
    end
  end
  if not added then table.insert(messages, 1, { role = "system", content = SPEECH_RULES:gsub("^%s+", "") .. "" }) end
  return messages
end

local function read_calls(source)
  local calls = {}
  for i, call in ipairs(type(source) == "table" and source or {}) do
    local fn = call["function"] or {}
    if type(fn.name) == "string" and fn.name ~= "" then
      local args = fn.arguments
      if type(args) == "table" then args = jarvis.json.encode(args) end
      if type(args) ~= "string" or args == "" then args = "{}" end
      calls[#calls + 1] = { id = call.id or ("call_" .. i), name = fn.name, arguments = args }
    end
  end
  return calls
end

-- Одна попытка. Возвращает ответ или nil и причину; третье значение: пробовать ли запасную модель.
local function try(model, messages, tools, key)
  local ok, response = pcall(jarvis.fetch, URL, {
    method = "POST",
    headers = {
      ["Content-Type"] = "application/json",
      ["Authorization"] = "Bearer " .. key,
      ["User-Agent"] = "yajarvis-commandcode/1.0",
    },
    body = jarvis.json.encode({
      model = model,
      messages = messages,
      tools = tools,
      thinking = { type = "disabled" },
      max_tokens = MAX_TOKENS,
      temperature = 0.4,
      stream = false,
    }),
    timeout_ms = TIMEOUT_MS,
  })
  if not ok then
    -- Ядро приклеивает к ошибке трассировку Lua, вслух и в логе нужна только первая строка.
    local why = tostring(response):match("^[^\n]*")
    return nil, clip(why, 160) .. ". Проверьте интернет колонки", true
  end

  local parsed, data = pcall(jarvis.json.decode, response.body or "")
  data = parsed and type(data) == "table" and data or {}
  if not response.ok then
    local details = type(data.error) == "table" and tostring(data.error.message or "") or ""
    jarvis.log(model .. " ответил " .. response.status .. ": " .. clip(details, 200))
    local reason = REASONS[response.status] or "сбой на стороне сервиса"
    return nil, response.status .. ": " .. reason, response.status ~= 401 and response.status ~= 402
  end

  local choice = type(data.choices) == "table" and data.choices[1] or {}
  local message = type(choice.message) == "table" and choice.message or {}
  local text = type(message.content) == "string" and message.content or ""
  local calls = read_calls(message.tool_calls)
  if calls[1] then return { text = text, tool_calls = calls } end
  if not text:find("%S") then return nil, "пустой ответ", true end
  return { text = text, cut = choice.finish_reason == "length" }
end

-- Кто ответил последним: основная модель или запасная.
local answered_by = DEFAULT_MODEL

local function ask(request)
  local key = api_key()
  if key == "" then error("Неверный API-ключ Command Code: впишите его в настройках плагина", 0) end

  local tools = type(request.tools) == "table" and request.tools[1] and request.tools or nil
  -- С инструментами идёт разговор вслух. Без них ядро ждёт служебный ответ, например JSON: его не трогаем.
  local spoken = tools ~= nil
  local messages = request.messages or {}
  if spoken then messages = with_speech_rules(messages) end

  local model = pick_model(request.model)
  local reply, reason, again = try(model, messages, tools, key)
  if not reply and again then
    local spare = spare_model(model)
    jarvis.log(model .. ": " .. reason .. ". Спрашиваю " .. spare)
    model = spare
    reply, reason = try(model, messages, tools, key)
  end
  if not reply then error("Command Code: " .. reason, 0) end
  answered_by = model
  if reply.tool_calls then return { text = reply.text, tool_calls = reply.tool_calls } end
  if not spoken then return reply.text end

  local text = plain(reply.text)
  if reply.cut then
    local whole = text:match("^.*[%.!%?]")
    return whole and whole .. " Продолжить?" or "Не успел договорить, спросите проще."
  end
  return text
end

local function show_status()
  jarvis.status(api_key() == "" and "Впишите ключ Command Code" or "Готов: " .. pick_model())
end

return {
  init = show_status,
  configure = show_status,
  chat = ask,

  -- Проверка идёт той же дорогой, что и разговор: ключ, модель и доступ проверяются по-настоящему.
  -- Короткий запрос может пройти там, где длинный зависнет, поэтому добавлен текст размером с обычный разговор.
  panel_action = function()
    local ok, answer = pcall(ask, {
      messages = {
        { role = "system", content = "Дальше идёт заполнитель, не обращай на него внимания. " .. string.rep("ok ", 12000) },
        { role = "user", content = "Это проверка связи. Ответь одним словом: готов" },
      },
    })
    if not ok then return { message = clip(tostring(answer), 400) } end
    return { message = answered_by .. " на связи. Ответ: " .. clip(answer, 200) }
  end,
}
