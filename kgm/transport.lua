local config = require("kgm.config")
local crypto = require("kgm.crypto")

local transport = {}

-- 缓存的凭据信息
local currentSession = nil

function transport.getSession()
  if currentSession then return currentSession end
  local stored = host.storage_get("kg_session")
  if stored and stored ~= "" then
    local ok, res = pcall(function() return host.json_decode(stored) end)
    if ok and type(res) == "table" then
      currentSession = res
      local needSave = false
      if not currentSession.installGuid or currentSession.installGuid == "" then
        currentSession.installGuid = crypto.random_hex(32):lower()
        needSave = true
      end
      if not currentSession.installMac or currentSession.installMac == "" or currentSession.installMac == currentSession.installGuid then
        currentSession.installMac = crypto.random_hex(32):lower()
        needSave = true
      end
      if not currentSession.installDev or currentSession.installDev == "" then
        currentSession.installDev = crypto.random_dev(16)
        needSave = true
      end
      if needSave then
        transport.setSession(currentSession)
      end
      return currentSession
    end
  end
  currentSession = {
    userId = "0",
    token = "",
    dfid = config.defaultDfid,
    mid = config.defaultMid,
    userName = "",
    avatar = "",
    vipType = 0,
    installGuid = crypto.random_hex(32):lower(),
    installMac = crypto.random_hex(32):lower(),
    installDev = crypto.random_dev(16)
  }
  transport.setSession(currentSession)
  return currentSession
end

function transport.setSession(data)
  if data then
    host.storage_set("kg_session", host.json_encode(data))
  else
    host.storage_set("kg_session", "")
  end
  currentSession = data
end

function transport.clearSession()
  transport.setSession(nil)
end

function transport.debugLog(msg)
  -- 日志存储故障不能阻止歌单错误返回宿主。滚动时丢弃旧版的敏感日志。
  pcall(function()
    local logs = host.storage_get("debug_logs") or "[]"
    local ok, arr = pcall(function() return host.json_decode(logs) end)
    local safe = {}
    if ok and type(arr) == "table" then
      for i = math.max(1, #arr - 48), #arr do
        local line = arr[i]
        local value = type(line) == "table" and tostring(line.msg or "") or ""
        if value ~= "" and not string.find(value, "://", 1, true)
          and not string.find(value, "accesskey=", 1, true)
          and not string.find(value, "loginCaptcha", 1, true)
          and not string.find(value, "Invalid JSON payload:", 1, true) then
          table.insert(safe, line)
        end
      end
    end
    table.insert(safe, { time = host.now(), msg = tostring(msg) })
    host.storage_set("debug_logs", host.json_encode(safe))
  end)
end

-- 组装 URL 查询字符串
local function buildQueryString(params)
  local queryParts = {}
  for k, v in pairs(params) do
    table.insert(queryParts, host.url_encode(tostring(k)) .. "=" .. host.url_encode(tostring(v)))
  end
  return table.concat(queryParts, "&")
end

-- 核心统一 HTTP 请求方法
function transport.request(options)
  local session = transport.getSession()
  local method = (options.method or "GET"):upper()
  local hostName = options.host or config.gatewayHost
  local path = options.path or "/"
  local queryParams = options.params or {}
  local body = options.body
  local jsonBody = nil
  local customHeaders = options.headers or {}

  -- 处理 Body
  if type(body) == "table" then
    jsonBody = host.json_encode(body)
  elseif type(body) == "string" then
    jsonBody = body
  end

  local mergedParams = {}
  for k, v in pairs(queryParams) do
    mergedParams[k] = tostring(v)
  end

  local clientTimeSec = math.floor(host.now() / 1000)

  -- 默认自动补齐客户端公共参数
  if not options.clearDefaultParams then
    if not mergedParams["appid"] then mergedParams["appid"] = options.official and config.officialAppId or config.appId end
    if not mergedParams["clientver"] then mergedParams["clientver"] = options.official and config.officialClientVer or config.clientVer end
    if not mergedParams["dfid"] then mergedParams["dfid"] = session.dfid or config.defaultDfid end
    if not mergedParams["mid"] then mergedParams["mid"] = session.mid or config.defaultMid end
    if not mergedParams["uuid"] then
      mergedParams["uuid"] = session.uuid or crypto.md5((session.dfid or config.defaultDfid) .. (session.mid or config.defaultMid))
    end
    if not mergedParams["clienttime"] then mergedParams["clienttime"] = tostring(clientTimeSec) end
    if not mergedParams["userid"] then
      mergedParams["userid"] = options.noAuthToken and "0" or (session.userId or "0")
    end
    if not options.noAuthToken and session.token and session.token ~= "" and not mergedParams["token"] then
      mergedParams["token"] = session.token
    end
  end

  -- 计算签名
  if not options.notSign then
    local sig = ""
    if options.signType == "web" then
      sig = crypto.calc_web_signature(mergedParams)
    else
      local salt = options.official and config.officialSalt or config.liteSalt
      sig = crypto.calc_signature(mergedParams, jsonBody, salt)
    end
    mergedParams["signature"] = sig
  end

  local query = buildQueryString(mergedParams)
  local fullUrl = "https://" .. hostName .. path
  if query ~= "" then
    fullUrl = fullUrl .. "?" .. query
  end

  local headers = {
    ["User-Agent"] = config.userAgent,
    ["dfid"] = session.dfid or config.defaultDfid,
    ["mid"] = session.mid or config.defaultMid,
    ["clienttime"] = tostring(clientTimeSec),
    ["kg-rc"] = "1",
    ["kg-rf"] = config.kgRf,
    ["kg-thash"] = config.kgThash,
    ["kg-rec"] = "1"
  }
  if options.router then
    headers["x-router"] = options.router
  end
  for k, v in pairs(customHeaders) do
    headers[k] = v
  end

  local reqSpec = {
    url = fullUrl,
    method = method,
    headers = headers
  }
  if jsonBody and (method == "POST" or method == "PUT") then
    reqSpec.body = jsonBody
    if not headers["Content-Type"] then
      headers["Content-Type"] = "application/json"
    end
  end

  local okHttp, resp = pcall(function() return host.http(reqSpec) end)
  -- 只记录路径和数值状态，异常文本、签名 URL 和响应体都可能携带凭证。
  local status = okHttp and type(resp) == "table" and tonumber(resp.status) or nil
  if not status or status < 200 or status >= 300 or not resp.body then
    transport.debugLog(path .. " http=" .. tostring(status or 0))
    return nil, (status and status >= 400) and status or 503
  end
  if options.raw then return resp.body end

  local ok, parsed = pcall(function() return host.json_decode(resp.body) end)
  if ok and type(parsed) == "table" then return parsed end
  transport.debugLog(path .. " invalid JSON")
  return nil, 502
end

-- 评论和云端写入均可从 hash 查询专辑、歌名及 album_audio_id。
function transport.songResources(resource)
  local res = transport.request({
    method = "POST", path = "/v2/get_res_privilege/lite",
    official = true, router = "media.store.kugou.com",
    body = {
      appid = tonumber(config.officialAppId), clientver = tonumber(config.officialClientVer),
      area_code = 1, behavior = "play", need_hash_offset = 1,
      relate = 1, resource = resource, vip = 1
    }
  })
  if res and type(res.data) == "table" then return res.data end
  return {}
end

return transport
