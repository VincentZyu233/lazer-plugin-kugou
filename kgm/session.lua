local config = require("kgm.config")
local crypto = require("kgm.crypto")
local transport = require("kgm.transport")

local session = {}

function session.success(res)
  if type(res) ~= "table" or tonumber(res.status) ~= 1 then return false end
  return (res.error_code == nil or tonumber(res.error_code) == 0)
    and (res.errcode == nil or tonumber(res.errcode) == 0)
end

-- 某些接口同时返回 error_code=0 与非零 errcode。Lua 中 0 为真，不能用 or 直接取第一个。
function session.errorCode(res, http)
  if http then return http end
  if type(res) == "table" then
    local code = tonumber(res.error_code)
    if code and code ~= 0 then return code end
    code = tonumber(res.errcode)
    if code and code ~= 0 then return code end
    if tonumber(res.status) == 401 then return 401 end
  end
  return 502
end

-- 与 KgUtils.CalcNewMid 一样，将 MD5 作为无符号整数转成十进制。
-- 分段处理，避免 Lua number 丢失长设备标识的精度。
local function deviceMid(dfid)
  local hex = crypto.md5(dfid)
  local words = { 0 }
  for i = 1, string.len(hex) do
    local carry = tonumber(string.sub(hex, i, i), 16)
    for j = 1, #words do
      local value = words[j] * 16 + carry
      words[j] = value % 1000000
      carry = math.floor(value / 1000000)
    end
    if carry > 0 then table.insert(words, carry) end
  end
  local result = tostring(words[#words])
  for i = #words - 1, 1, -1 do result = result .. string.format("%06d", words[i]) end
  return result
end

-- 注册接口采用 RSAES-PKCS1-v1_5，和登录 pk 的编码不同。
local function deviceEnvelope(payload)
  local text = crypto.str_to_hex(payload)
  local needed = 128 - 3 - string.len(payload)
  if needed < 8 then return nil end
  local padding = {}
  for _ = 1, 3 do
    local bytes = host.random_hex(needed + 16)
    for i = 1, string.len(bytes), 2 do
      local b = string.sub(bytes, i, i + 1)
      if b ~= "00" then table.insert(padding, b) end
      if #padding == needed then
        return string.upper(host.crypto({
          operation = "rsa_modpow", inputEncoding = "hex", modulus = config.rsaLiteModulus,
          text = "0002" .. table.concat(padding) .. "00" .. text
        }))
      end
    end
  end
end

local function initDevice(s)
  if s.dfid and s.dfid ~= "" and s.dfid ~= "-" then return end
  local key = crypto.random_string(6)
  local digest = crypto.md5(key)
  local function deviceAes(text, decrypt)
    return host.crypto({
      operation = "aes", mode = "cbc", encoding = "base64", decrypt = decrypt,
      key = string.sub(digest, 1, 16), iv = string.sub(digest, 17), text = text
    })
  end
  local p = deviceEnvelope(host.json_encode({ aes = key, uid = s.userId, token = s.token }))
  if not p then return end
  -- 只使用插件的随机安装标识，不采集系统硬件数据。
  local payload = host.json_encode({ imei = s.installGuid, uuid = s.installGuid })
  local raw = transport.request({
    method = "POST", host = "userservice.kugou.com", path = "/risk/v2/r_register_dev",
    params = { part = "1", platid = "1", p = p },
    headers = { ["Content-Type"] = "text/plain" },
    body = deviceAes(payload, false), raw = true
  })
  if not raw then return end
  local ok, res = pcall(function() return host.json_decode(raw) end)
  if not ok then res = raw end
  if type(res) == "table" and type(res.data) == "string" then res = res.data end
  if type(res) == "string" then res = host.json_decode(deviceAes(res, true)) end
  if type(res) ~= "table" or tonumber(res.status) ~= 1 or type(res.data) ~= "table" then return end
  local dfid = res.data.dfid
  if type(dfid) ~= "string" or dfid == "" or dfid == "-" then return end
  local mid = deviceMid(dfid)
  s.dfid, s.mid, s.uuid = dfid, mid, crypto.md5(dfid .. mid)
  transport.setSession(s)
end

-- 短信登录和会话刷新都可能把部分结果放在 secu_params 中。
function session.loginData(res, key)
  if not session.success(res) or type(res.data) ~= "table" then return nil end
  local data = res.data
  if key and data.secu_params and data.secu_params ~= "" then
    local ok, parsed = pcall(function()
      return host.json_decode(crypto.aes_decrypt_dynamic(data.secu_params, key))
    end)
    if ok and type(parsed) == "table" then
      for k, v in pairs(parsed) do data[k] = v end
    end
  end
  local id = tostring(data.userid or data.id or "")
  if not tonumber(id) or tonumber(id) <= 0 or type(data.token) ~= "string" or data.token == "" then
    return nil
  end
  data.userid = id
  return data
end

local function refreshToken(s)
  local ms = host.now()
  local seconds = math.floor(ms / 1000)
  local params, key = crypto.aes_encrypt_dynamic("{}")
  local p3 = host.json_encode({ clienttime = seconds, token = s.token })
  local res = transport.request({
    method = "POST", host = config.loginRetryHost, router = config.loginRouter,
    path = "/v5/login_by_token", params = { clienttime = tostring(seconds) },
    body = {
      dfid = "-", plat = 1, userid = s.userId, clienttime_ms = ms, dev = s.installDev,
      p3 = crypto.aes_cbc_encrypt(p3, config.liteAppKey, config.liteAppIv),
      t1 = crypto.calc_t1(ms, s.t1),
      t2 = crypto.calc_t2(s.installGuid, s.installMac, s.installDev, ms),
      t3 = "MCwwLDAsMCwwLDAsMCwwLDA=",
      pk = crypto.rsa_encrypt_pk(host.json_encode({ clienttime_ms = ms, key = key })),
      params = params
    }
  })
  local data = session.loginData(res, key)
  if not data or data.userid ~= s.userId or transport.getSession() ~= s then return false end
  s.token = data.token
  s.t1 = data.t1 or s.t1
  s.vipType = tonumber(data.is_vip or data.vip_type) or s.vipType
  transport.setSession(s)
  return true
end

local lastAttempt, lastSession
function session.clear()
  lastAttempt, lastSession = nil, nil
end

local function refresh(s)
  local now = host.now()
  if lastSession == s and now - lastAttempt < 60000 then return false end
  lastAttempt, lastSession = now, s
  local ok, updated = pcall(refreshToken, s)
  if ok and updated then return true end
  transport.debugLog("session refresh failed")
  return false
end

function session.adopt(data, qr)
  local previous = transport.getSession()
  local s = {
    installGuid = previous.installGuid, installMac = previous.installMac, installDev = previous.installDev,
    dfid = previous.dfid, mid = previous.mid, uuid = previous.uuid,
    userId = data.userid, token = data.token, t1 = data.t1,
    userName = tostring(data.nickname or data.username or ("酷狗用户" .. data.userid)),
    avatar = tostring(data.pic or ""), vipType = tonumber(data.vip_type or data.is_vip or 0)
  }
  -- 先存扫码凭证。设备服务或刷新暂时不可用时仍能使用初始会话。
  transport.setSession(s)
  session.clear()
  if qr then
    local started = host.now()
    local ok = pcall(initDevice, s)
    if not ok then transport.debugLog("device initialization unavailable") end
    if host.now() - started < 8000 then refresh(s) end
  end
end

local function authRejected(res, code)
  if code == 401 then return true end
  if not res or code == 30227 then return false end
  for _, field in ipairs({ "error_msg", "errmsg", "error", "msg" }) do
    if type(res[field]) == "string" then
      local message = string.lower(res[field]):gsub("[ \t\r\n]", "")
      for _, hint in ipairs({ "token过期", "token已过期", "token失效", "token已失效", "token无效",
        "登录过期", "登录已过期", "登录失效", "登录已失效", "登录态过期", "登录态已过期",
        "登录态失效", "登录态已失效", "重新登录", "invalidtoken", "tokenexpired" }) do
        if string.find(message, hint, 1, true) then return true end
      end
    end
  end
  return false
end

-- 只允许这两个只读接口刷新后重试一次。写入超时或被拒时绝不重放。
function session.read(path, body, optional)
  local s = transport.getSession()
  local lists = path == "/v7/get_all_list"
  if not lists and path ~= "/v4/get_list_all_file" then return nil, 400 end
  for attempt = 1, 2 do
    body.userid, body.token = s.userId, s.token
    local res, http = transport.request({
      method = "POST", path = path, router = "cloudlist.service.kugou.com",
      params = lists and { plat = "1" } or nil, body = body
    })
    if transport.getSession() ~= s then return nil, 409 end
    if session.success(res) then
      local data = res.data
      if type(data) ~= "table" or type(data.info) ~= "table" then return nil, 502 end
      if data.userid and tostring(data.userid) ~= s.userId then return nil, 409 end
      -- 空的歌单首页需要服务端明确给出总数，避免未确认的空响应覆盖宿主缓存。
      if lists and body.page == 1 and #data.info == 0 and data.list_count == nil then
        return nil, 502
      end
      if body.listid and data.listid and tostring(data.listid) ~= tostring(body.listid) then
        return nil, 409
      end
      for k, item in pairs(data.info) do
        if type(k) ~= "number" or k < 1 or k > #data.info or type(item) ~= "table" then
          return nil, 502
        end
      end
      return data
    end
    local code = session.errorCode(res, http)
    transport.debugLog(path .. " page=" .. tostring(body.page) .. " code=" .. tostring(code))
    -- 资料库补图只尝试一次，不消耗正常读取歌单时的登录续期机会。
    if optional or not authRejected(res, code) then return nil, code end
    if attempt == 2 or not refresh(s) then return nil, 401 end
  end
end

return session
