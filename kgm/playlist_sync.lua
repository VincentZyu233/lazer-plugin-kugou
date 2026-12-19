local models = require("kgm.models")
local transport = require("kgm.transport")

local sync = {}
local pending = {}
local ttl = 30000
local delays = { 350, 800 }

function sync.clear()
  pending = {}
end

local function expired(entry, now)
  return now < entry.at or now - entry.at >= ttl
end

-- 只跟踪本次登录中已确认写入的歌单。封面是否由用户设置与曲目同步无关。
function sync.lookup(session, lists, id)
  local entry = pending[id]
  if not entry then return nil end
  local item = lists and lists.byId[id]
  local gid = lists and lists.gidsById[id]
  if entry.session ~= session or entry.uid ~= session.userId or expired(entry, host.now())
    or (entry.gid and gid and entry.gid ~= gid) or (item and (not item.writable or item.isFavorites)) then
    pending[id] = nil
    return nil
  end
  if item then entry.count = math.max(entry.count, item.songCount or 0) end
  return entry
end

function sync.added(lists, id, gid, ids, count)
  local now = host.now()
  for key, entry in pairs(pending) do
    if expired(entry, now) then pending[key] = nil end
  end
  local old = sync.lookup(lists.session, lists, id)
  local targets = old and old.targets or {}
  for hash, target in pairs(targets) do
    if expired(target, now) then targets[hash] = nil end
  end
  for hash, fileId in pairs(ids) do
    targets[hash] = { at = now, fileId = tostring(fileId) }
  end
  -- 重复加歌可能不改变总数，不能在旧数量上直接加一。
  local item = lists.byId[id]
  pending[id] = {
    session = lists.session, uid = lists.userId, gid = gid or (old and old.gid),
    at = now, checks = 0, targets = targets,
    count = math.max(tonumber(count) or 0, item and item.songCount or 0, old and old.count or 0)
  }
end

local function stale(entry, rows, page, size, total)
  -- 满页时新歌可能位于下一页。只在尾页核对原始数量，不把屏蔽项当作漏歌。
  if #rows >= size then return nil end
  if (page - 1) * size + #rows < math.max(entry.count, total or 0) then return "short" end
  if page ~= 1 then return nil end
  local seen, hidden = {}, {}
  for _, row in ipairs(rows) do
    local hash = models.songHash(row)
    if hash then seen[string.lower(hash)] = true
    elseif row.fileid then hidden[tostring(row.fileid)] = true end
  end
  local now = host.now()
  for hash, target in pairs(entry.targets) do
    if not expired(target, now) and not seen[hash] and not hidden[target.fileId] then return "missing" end
  end
end

-- 复核预算由同一次加歌后的所有详情请求共享。持续滞后时让宿主保留原缓存。
function sync.read(entry, id, page, size, fetch)
  if not entry then return fetch(id, page, size) end
  local started = host.now()
  for _ = 1, #delays + 1 do
    local rows, code, total = fetch(id, page, size)
    if not rows then return nil, code end
    if expired(entry, host.now()) then return rows end
    local reason = stale(entry, rows, page, size, total)
    if not reason then
      if #rows < size then pending[id] = nil end
      return rows
    end
    local delay = delays[entry.checks + 1]
    if not delay or host.now() - started >= 5000 then return nil, 503 end
    entry.checks = entry.checks + 1
    transport.debugLog("playlist sync " .. reason .. " page=" .. tostring(page)
      .. " rows=" .. tostring(#rows) .. " retry=" .. tostring(entry.checks))
    if host.sleep then host.sleep(delay) end
  end
  return nil, 503
end

return sync
