local models = require("kgm.models")

local covers = {}
local owner, userId, entries, priority
local pendingMs = 30000

function covers.clear()
  owner, userId, entries, priority = nil, nil, {}, nil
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
  return {
    gid = models.collectionGid(raw.list_create_gid) or models.collectionGid(raw.global_collection_id),
    count = item.songCount, cloud = item.coverUrl
  }
end

-- 写后资料库可能还没更新。只有单曲写入明细明确确认时，才临时采用这首歌的图。
-- 详情按每页 100 首倒序显示，超过一页时新歌未必在首页。
function covers.added(session, id, before, hash)
  useAccount(session)
  local meta = hash and models.songMetadata(hash)
  local candidate = meta and before.count and before.count < 100 and meta.coverUrl
  entries[id] = {
    gid = before.gid, pending = host.now(), candidate = candidate,
    oldCount = before.count, oldCloud = before.cloud
  }
  priority = id
end

local function pendingCover(info, entry, now)
  if not entry or not entry.pending then return nil end
  local age = now - entry.pending
  if age < 0 or age >= pendingMs or info.cloud ~= entry.oldCloud
    or (info.count and entry.oldCount and (info.count < entry.oldCount or info.count > entry.oldCount + 1)) then
    entry.pending, entry.candidate = nil, nil
    return nil
  end
  return entry.candidate
end

-- 返回给 Dart 前补图，保持云端原值与显示值分开，不更改酷狗歌单。
function covers.apply(lists)
  useAccount(lists.session)
  local now = host.now()
  for id, entry in pairs(entries) do
    local item, info = lists.byId[id], lists.coverInfo[id]
    if not info or (entry.gid and info.gid and entry.gid ~= info.gid) then
      if item or not entry.pending or now - entry.pending >= pendingMs then entries[id] = nil end
    else
      item.coverUrl = pendingCover(info, entry, now) or info.cloud
    end
  end
end

return covers
