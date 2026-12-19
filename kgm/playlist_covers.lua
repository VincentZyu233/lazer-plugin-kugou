local models = require("kgm.models")

local covers = {}
local owner, userId, entries, priority, cursor
local pendingMs = 30000
local pageSize = 100
local maxReads = 2

function covers.clear()
  owner, userId, entries, priority, cursor = nil, nil, {}, nil, 0
end

local function useAccount(session)
  if owner ~= session or userId ~= session.userId then
    covers.clear()
    owner, userId = session, session.userId
  end
end

-- 只给本人可写的普通歌单补图。未标明来源的有效云端图也按自定义封面保护。
function covers.info(raw, item)
  if not item.writable or item.isFavorites then return nil end
  local flag = raw.is_custom_pic
  local automatic = flag == false or tonumber(flag) == 0
  if not automatic and (flag ~= nil or item.coverUrl) then return nil end
  local version = tonumber(raw.list_ver) or 0
  local updated = tonumber(raw.update_time) or 0
  return {
    gid = models.collectionGid(raw.list_create_gid) or models.collectionGid(raw.global_collection_id),
    count = item.songCount or 0, cloud = item.coverUrl,
    revision = (version > 0 or updated > 0) and (tostring(version) .. ":" .. tostring(updated)) or nil
  }
end

-- 与 privateSongs 的过滤、逐页倒序一致。加歌回查可能返回 500 行，只看 Lazer 的第一页。
local function firstCover(rows)
  for i = math.min(#rows, pageSize), 1, -1 do
    local hash = models.songHash(rows[i])
    if hash and hash ~= "" then
      local url = models.songCover(rows[i])
      if url then return url end
    end
  end
end

-- 写后资料库可能还没更新。只有单曲写入明细明确确认时，才临时采用这首歌的图。
-- 详情按每页 100 首倒序显示，超过一页时新歌未必在首页。
function covers.added(session, id, before, hash, readBack)
  useAccount(session)
  local meta = hash and models.songMetadata(hash)
  local candidate = readBack and firstCover(readBack)
    or (meta and before.count < pageSize and meta.coverUrl)
  local old = entries[id]
  entries[id] = {
    gid = before.gid, pending = host.now(), candidate = candidate,
    hash = hash and string.lower(hash) or nil,
    url = old and old.gid == before.gid and old.url or nil,
    oldCount = before.count, oldCloud = before.cloud
  }
  priority = id
end

local function pendingCover(info, entry, now)
  if not entry or not entry.pending then return nil end
  local age = now - entry.pending
  if age < 0 or age >= pendingMs or info.cloud ~= entry.oldCloud
    or info.count < entry.oldCount or info.count > entry.oldCount + 1 then
    entry.pending, entry.candidate, entry.hash = nil, nil, nil
    return nil
  end
  return entry.candidate
end

-- 打开歌单和资料库补图共用一个入口。空响应或过时的短页不能抹掉可用的封面。
function covers.observe(lists, id, rows)
  local info = lists.coverInfo[id]
  if not info or not rows or #rows == 0 or #rows < math.min(info.count, pageSize) then return end
  useAccount(lists.session)
  -- 写入明细有时先于歌曲列表同步。旧首页不能覆盖已确认的新图。
  local entry = entries[id]
  if entry and entry.hash and pendingCover(info, entry, host.now()) then
    local present = false
    for _, row in ipairs(rows) do
      if string.lower(tostring(models.songHash(row))) == entry.hash then
        present = true
        break
      end
    end
    if not present then return end
  end
  local url = firstCover(rows)
  if not url then return end
  entries[id] = {
    gid = info.gid, url = url, count = info.count, revision = info.revision,
    cloud = info.cloud, at = host.now()
  }
  lists.byId[id].coverUrl = url
end

-- 返回给 Dart 前补图。优先处理刚写过的歌单，其次是缺图或版本变化的歌单。
-- 宿主不向插件传 force。无版本号的歌单每次从首页刷新时轮流校验，避免逐单请求。
function covers.apply(lists, readSongs)
  useAccount(lists.session)
  local now, urgent, need, recheck = host.now(), {}, {}, {}
  local lastAdded, total = priority, #lists.items
  priority = nil
  for id, entry in pairs(entries) do
    local info = lists.coverInfo[id]
    if not info or (entry.gid and info.gid and entry.gid ~= info.gid) then
      if lists.byId[id] or not entry.pending or now - entry.pending >= pendingMs then entries[id] = nil end
    end
  end
  for step = 1, total do
    local index = (cursor + step - 1) % total + 1
    local item = lists.items[index]
    local id, info = item.id, lists.coverInfo[item.id]
    if info then
      local entry = entries[id]
      local candidate = pendingCover(info, entry, now)
      if info.count == 0 and not (entry and entry.pending) then
        entries[id] = nil
      elseif candidate and not entry.shown then
        item.coverUrl, entry.shown = candidate, true
        -- 数量已同步时，后续刷新失败也能保留这张图，下一轮仍会校验实际首曲。
        if info.count > entry.oldCount then entry.url, entry.cloud = candidate, info.cloud end
        priority = id
      else
        local sameCloud = entry and entry.cloud == info.cloud
        item.coverUrl = candidate or (sameCloud and entry.url) or info.cloud
        local changed = not sameCloud or entry.count ~= info.count or entry.revision ~= info.revision
        if id == lastAdded then
          table.insert(urgent, index)
        elseif changed or not entry.url then
          table.insert(need, index)
        elseif not info.revision or now - entry.at >= 300000 then
          table.insert(recheck, index)
        end
      end
    end
  end

  -- 每轮最多补两份首页，后续 offset 分页复用本次快照。网络慢时不再追加请求。
  local reads = 0
  for _, queue in ipairs({ urgent, need, recheck }) do
    for _, index in ipairs(queue) do
      if reads >= maxReads or host.now() - now >= 1500 then return end
      local id = lists.items[index].id
      reads, cursor = reads + 1, index
      local ok, rows = pcall(readSongs, id, 1, pageSize, true)
      if ok and rows then covers.observe(lists, id, rows) end
    end
  end
end

return covers
