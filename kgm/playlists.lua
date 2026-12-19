local models = require("kgm.models")
local transport = require("kgm.transport")
local auth = require("kgm.session")
local covers = require("kgm.playlist_covers")
local sync = require("kgm.playlist_sync")
local trackPages = require("kgm.track_pages")

local playlists = {}
local pageSize = 100
local snapshot, justCreated, createdHistory

local function failure(code)
  return { error = { code = tonumber(code) or 502 } }
end

local function signedIn()
  local s = transport.getSession()
  if s.userId and s.userId ~= "0" and s.token and s.token ~= "" then return s end
end

local validId = models.positiveId

local function newId(before, id)
  return validId(id) and (id ~= "2" or before.likeId) and not before.byId[id]
end

local function rememberCreation(session, id, gid)
  justCreated = { session = session, uid = session.userId, id = id, gid = gid, at = host.now() }
end

-- 只有本次会话刚刚创建、创建前不存在的数字 ID 才能暂时补足同步中的字段。
local function recentCreation(session, id)
  if justCreated and justCreated.session == session and justCreated.uid == session.userId
    and justCreated.id == id then
    local age = host.now() - justCreated.at
    if age >= 0 and age < 30000 then return justCreated end
    justCreated = nil
  end
end

local function appendAll(target, source)
  for _, value in ipairs(source) do
    table.insert(target, value)
  end
end

-- 宿主按返回数组长度判断是否翻页。先收齐原始页，再过滤红心、排序和切片。
local function loadLists(session, started)
  local pinned, created, subscribed, byId = {}, {}, {}, {}
  local albums, albumIds, gids, subscriptions = {}, {}, {}, {}
  local coverInfo, gidsById = {}, {}
  local likeId
  local count, total = 0, nil
  for page = 1, 200 do
    if host.now() - started > 20000 then return nil, 504 end
    local data, err = auth.read("/v7/get_all_list", {
      total_ver = 979, type = 2, page = page, pagesize = pageSize
    })
    if not data then return nil, err end
    local rows = data.info
    if data.list_count ~= nil then
      local n = tonumber(data.list_count)
      if not n or n < 0 or (total and total ~= n) then return nil, 502 end
      total = n
    end
    local before = count
    for _, raw in ipairs(rows) do
      if not validId(raw.listid) then
        return nil, 502
      end
      local id = tostring(raw.listid)
      if not byId[id] then
        local fresh = recentCreation(session, id)
        local item = models.playlist(raw, session, fresh)
        -- 明确的归属冲突会撤销临时资格，即使下一次响应又漏掉了这份歌单。
        if fresh and not item.writable then justCreated = nil end
        byId[id] = item
        count = count + 1
        local albumId = models.savedAlbumId(raw)
        local gid = models.collectionGid(raw.list_create_gid)
        gidsById[id] = gid or models.collectionGid(raw.global_collection_id)
        if albumId then
          item.writable = false
          if not albumIds[albumId] then
            local album = models.album(raw)
            album.id = albumId
            albumIds[albumId] = true
            table.insert(albums, album)
          end
        elseif item.isFavorites then
          if likeId and likeId ~= id then return nil, 409 end
          likeId = id
        else
          coverInfo[id] = covers.info(raw, item)
          if gid then gids[gid] = true end
          if tonumber(raw.is_def) == 1 then
            table.insert(pinned, item)
          elseif item.writable then
            table.insert(created, item)
          else
            if tonumber(raw.type) == 1 and gid then subscriptions[id] = gid end
            table.insert(subscribed, item)
          end
        end
      end
    end

    if (total and count == total) or (not total and #rows < pageSize) then
      local systemOnly = not total and count > 0 and count == #pinned + (likeId and 1 or 0)
      appendAll(pinned, models.reverseList(created))
      appendAll(pinned, subscribed)
      return {
        userId = session.userId, session = session, items = pinned, byId = byId,
        albums = albums, albumIds = albumIds, gids = gids, subscriptions = subscriptions,
        likeId = likeId, coverInfo = coverInfo, created = created, gidsById = gidsById,
        systemOnly = systemOnly
      }
    end
    -- 避免同一页被重复返回，或将中途截断的列表当作完整结果。
    if count == before or (total and count > total) then return nil, 502 end
  end
  return nil, 502
end

-- 写操作会使快照失效。独立保留曾有普通自建歌单的事实，不持久化歌单内容。
-- 缺总数且突然只剩系统项时只复查一次。30 秒后新的读取仍如此，允许同步真实删除。
local function refreshLists(session, writeId)
  local started = host.now()
  local history = createdHistory
  if history and (history.session ~= session or history.uid ~= session.userId) then history = nil end
  for attempt = 1, 2 do
    local lists, code = loadLists(session, started)
    if not lists then return nil, code end
    if not history or not lists.systemOnly or (history.since and started - history.since >= 30000) then
      createdHistory = #lists.created > 0 and { session = session, uid = session.userId } or nil
      snapshot = lists
      return lists
    end
    if attempt == 2 or (history.since and started >= history.since) then
      -- 只允许已核实的新建 ID 继续加歌，存疑的列表不能用来更新快照。
      if writeId and not lists.byId[writeId] and recentCreation(session, writeId) then return lists end
      return nil, 502
    end
    history.since = started
    transport.debugLog("get_all_list system-only without total, rechecking")
    if host.sleep then host.sleep(350) end
  end
  return nil, 502
end

local function current(session, reload, writeId)
  if reload or not snapshot or snapshot.session ~= session or snapshot.userId ~= session.userId then
    return refreshLists(session, writeId)
  end
  return snapshot
end

local function readSongs(id, page, limit, optional)
  local data, code = auth.read("/v4/get_list_all_file", {
    listid = tonumber(id), type = 0, page = page, pagesize = limit,
    area_code = 1, allplatform = 1, show_cover = 1, show_relate_goods = 0
  }, optional)
  if not data then return nil, code end
  return data.info, nil, tonumber(data.count)
end

local function listPage(args, key)
  local session = signedIn()
  if not session then return failure(401) end
  local offset = math.max(0, math.floor(tonumber(args.offset) or 0))
  local limit = math.max(1, math.floor(tonumber(args.limit) or 50))
  local lists, code = current(session, offset == 0)
  if not lists then return failure(code) end
  if key == "items" and offset == 0 then covers.apply(lists, readSongs) end
  local items = {}
  local source = lists[key]
  for i = offset + 1, math.min(offset + limit, #source) do
    table.insert(items, source[i])
  end
  return items
end

function playlists.list(args)
  return listPage(args, "items")
end

function playlists.savedAlbums(args)
  return listPage(args, "albums")
end

function playlists.subscriptionGid(id)
  local session = signedIn()
  if not session or not validId(id) then return nil end
  local lists = current(session, false)
  return lists and lists.subscriptions[id]
end

function playlists.find(id)
  local session = signedIn()
  if not session then return nil end
  local lists = current(session, false)
  return lists and lists.byId[id]
end

-- 变更操作只提交一次。服务器返回不确定时，仅允许回查。
local function write(session, path, body)
  if transport.getSession() ~= session then return nil, 409 end
  body.userid, body.token = session.userId, session.token
  local res, http = transport.request({
    method = "POST", path = path,
    params = { last_time = tostring(math.floor(host.now() / 1000)), last_area = "gztx" },
    body = body
  })
  snapshot = nil
  trackPages.clear()
  if transport.getSession() ~= session then return nil, 409 end
  if not auth.success(res) then
    local code = auth.errorCode(res, http)
    transport.debugLog(path .. " rejected code=" .. tostring(code))
    return nil, code
  end
  if type(res.data) == "table" and res.data.userid and tostring(res.data.userid) ~= session.userId then
    return nil, 409
  end
  return type(res.data) == "table" and res.data or {}
end

-- 与 PlaylistClient.CollectAlbumAsync / CollectPlaylistAsync 使用同一云端入口。
-- 仅接受从搜索结果选定并确认的目标，先查重；写后只读回查，绝不重复提交。
function playlists.collect(target, expectedSession)
  local session = signedIn()
  if not session or expectedSession ~= session then return nil, 401 end
  local album = target.kind == "album"
  local id = album and validId(target.id) or nil
  local gid = not album and models.collectionGid(target.id) or nil
  if type(target.name) ~= "string" or target.name == ""
    or not (id or (target.kind == "playlist" and gid)) then return nil, 400 end
  local function contains(lists)
    return (album and lists.albumIds[id]) or (not album and lists.gids[gid])
  end
  local before, code = current(session, true)
  if not before then return nil, code end
  if contains(before) then return "existing" end
  local data, err = write(session, "/cloudlist.service/v5/add_list", {
    total_ver = 0, name = target.name, type = 1, source = album and 2 or 1, is_pri = 0,
    list_create_userid = album and (validId(target.authorId) or "0") or session.userId,
    list_create_listid = id or "1", list_create_gid = gid or "", from_shupinmv = 0
  })
  if not data then return nil, err end
  local after = current(session, true)
  if after and contains(after) then return "saved" end
  return "pending"
end

function playlists.create(args)
  local session = signedIn()
  if not session then return failure(401) end
  local name = args.name
  if type(name) ~= "string" or name:gsub("[ \t\r\n]", "") == "" then return failure(400) end
  local before, code = current(session, true)
  if not before then return failure(code) end
  local private = args.isPublic == true and 0 or 1
  local data, err = write(session, "/cloudlist.service/v5/add_list", {
    total_ver = 0, name = name, type = 0, source = 1, is_pri = private,
    list_create_userid = session.userId, list_create_listid = "1",
    list_create_gid = "", from_shupinmv = 0
  })
  if not data then return failure(err) end
  -- KgWebApi.Net.http 的创建响应把新歌单放在 data.info（对象，非加歌的数组）。
  local info = type(data.info) == "table" and data.info or data
  if (info.listid and data.listid and tostring(info.listid) ~= tostring(data.listid))
    or (info.userid and tostring(info.userid) ~= session.userId)
    or (info.list_create_userid and tostring(info.list_create_userid) ~= "0"
      and tostring(info.list_create_userid) ~= session.userId)
    or tonumber(info.source) == 2 or tonumber(info.is_def or 0) ~= 0
    or (info.type and tonumber(info.type) ~= 0)
    or (info.status and tonumber(info.status) ~= 1)
    or (info.is_pri and tonumber(info.is_pri) ~= private) then return failure(409) end
  local id = tostring(info.listid or data.listid or "")
  if newId(before, id) then
    rememberCreation(session, id, models.collectionGid(info.list_create_gid) or models.collectionGid(info.global_collection_id))
    return { id = id, name = name, owner = session.userId, writable = true, isPublic = private == 0, songCount = 0 }
  end
  -- 不把全局 gid 当成用户 listid，也不按名称选中原有的同名歌单。
  for attempt = 1, 3 do
    if attempt > 1 and host.sleep then host.sleep(250 * (attempt - 1)) end
    local after, loadErr = current(session, true)
    if not after then return failure(loadErr) end
    local found
    for _, item in ipairs(after.created) do
      if newId(before, item.id) and item.name == name then
        if found then return failure(409) end
        found = item
      end
    end
    if found then
      rememberCreation(session, found.id, after.gidsById[found.id])
      return found
    end
  end
  return failure(409)
end

-- fileid 只在一个账号的一份歌单内有效，禁止普通歌单覆盖红心映射。
local favoriteSession, favoriteUser, favoriteList, favoriteIds
function playlists.clear()
  snapshot, justCreated, createdHistory = nil, nil, nil
  favoriteSession, favoriteUser, favoriteList, favoriteIds = nil, nil, nil, nil
  models.clearSongMetadata()
  trackPages.clear()
  sync.clear()
  covers.clear()
end

local function favoriteMap(session, id)
  if session ~= favoriteSession or session.userId ~= favoriteUser or id ~= favoriteList then
    favoriteSession, favoriteUser, favoriteList, favoriteIds = session, session.userId, id, {}
  end
  return favoriteIds
end

-- is_def=1 是默认收藏，不能借它代替红心。仅在没有冲突记录时沿用历史 ID 2。
local function favoriteListId(session)
  local lists, code = current(session, false)
  if not lists then return nil, code end
  if lists.likeId then return lists.likeId end
  if lists.byId["2"] then return nil end
  return "2"
end

-- 先按酷狗原始页倒序，再按可见曲目数切片。占位项不消耗宿主的 offset。
local function songPage(session, id, args, ids)
  local size = math.max(1, math.floor(tonumber(args.limit) or pageSize))
  local lists = snapshot and snapshot.session == session and snapshot.userId == session.userId and snapshot
  local entry = not ids and sync.lookup(session, lists, id)
  local known = ids or entry or (lists and lists.byId[id]) or recentCreation(session, id)
  local fallback = false
  local key = (ids and "favorites:" or "private:") .. id
  local songs = trackPages.read(key, args, size, function(first, limit)
    local page = math.floor(first / limit) + 1
    local rows, code = sync.read(entry, id, page, limit, readSongs)
    if not known and first == 0 and (not rows or #rows == 0) then fallback = true end
    if not rows then return nil, nil, code end
    if lists and not ids and page == 1 and limit == pageSize then
      covers.observe(lists, id, rows)
    end
    return models.reverseList(rows)
  end, function(item)
    local song = models.song(item)
    if song and ids then
      song.starred = true
      if item.fileid then ids[string.lower(song.id)] = item.fileid end
    end
    return song, item.fileid ~= nil
  end)
  if fallback then return nil end
  return songs
end

function playlists.privateSongs(id, args)
  return songPage(transport.getSession(), id, args)
end

function playlists.favorites(args)
  local session = signedIn()
  if not session then return failure(401) end
  local id, err = favoriteListId(session)
  -- 2 已由默认收藏等其他歌单占用时，不能误读为红心，也不能使整个音乐库刷新失败。
  if not id and not err then return {} end
  if not id then return failure(err) end
  return songPage(session, id, args, favoriteMap(session, id))
end

local function added(rows, pending, ids, readBack)
  if type(rows) ~= "table" then return end
  for _, entry in ipairs(rows) do
    if type(entry) == "table" then
      local key = string.lower(tostring(entry.hash or ""))
      if readBack and not pending[key] then key = string.lower(models.songHash(entry) or "") end
      if pending[key] and validId(entry.fileid) then
        pending[key] = nil
        ids[key] = entry.fileid
      end
    end
  end
end

local function addSongs(session, id, hashes, favorite, lists)
  if type(hashes) ~= "table" or #hashes == 0 then return failure(400) end
  local pending, data, missing = {}, {}, {}
  for _, hash in ipairs(hashes) do
    if type(hash) ~= "string" or string.len(hash) ~= 32 or string.find(hash, "[^a-fA-F0-9]") then
      return failure(400)
    end
    local key = string.lower(hash)
    if not pending[key] then
      pending[key] = true
      local meta = models.songMetadata(key) or {}
      if not meta.name then
        table.insert(missing, { type = "audio", id = 0, hash = key, album_id = "0" })
      end
      table.insert(data, {
        number = 1, hash = string.upper(key), name = meta.name or "歌曲",
        size = 0, sort = 0, timelen = 0, bitrate = 0, album_id = meta.albumId or 0,
        mixsongid = meta.audioId or tonumber(models.getAudioId(key)) or 0
      })
    end
  end
  if #missing > 0 then
    -- 重启后宿主可能只恢复了 hash。按 hash 对齐返回值，不依赖服务端顺序。
    local resources = transport.songResources(missing)
    for _, raw in ipairs(resources) do
      if type(raw) == "table" and pending[string.lower(tostring(raw.hash or ""))] then
        models.song(raw)
      end
    end
    for _, item in ipairs(data) do
      local meta = models.songMetadata(item.hash)
      if meta then
        item.name = meta.name or item.name
        item.album_id = meta.albumId or item.album_id
        item.mixsongid = meta.audioId or item.mixsongid
      end
    end
  end
  local result, code = write(session, "/cloudlist.service/v6/add_song", {
    listid = id, list_ver = 0, type = 0, slow_upload = 1, scene = "false;null", data = data
  })
  if not result then return failure(code) end
  if result.listid and tostring(result.listid) ~= id then
    transport.debugLog("add_song mismatched list")
    return failure(409)
  end
  local ids = favorite and favoriteMap(session, id) or {}
  added(result.info, pending, ids)
  local confirmed = not next(pending) and #data == 1 and data[1].hash
  local readBack
  -- 重复歌曲有时不出现在新增明细中。只在能确认所有目标歌曲都存在时返回成功。
  if next(pending) then
    -- 新歌单的曲目可能比写入响应晚一步可见。只补一次读取，不重放加歌。
    local checks = recentCreation(session, id) and 2 or 1
    for attempt = 1, checks do
      if attempt > 1 and host.sleep then host.sleep(350) end
      local rows, err = readSongs(id, 1, 500)
      if not rows then return failure(err) end
      added(rows, pending, ids, true)
      if not next(pending) then
        readBack = rows
        break
      end
    end
    if next(pending) then
      transport.debugLog("add_song unconfirmed after read-back")
      return failure(409)
    end
  end
  if lists then
    local fresh = recentCreation(session, id)
    local gid = lists.gidsById[id] or (fresh and fresh.gid)
    sync.added(lists, id, gid, ids, result.count)
    local info = lists.coverInfo[id]
    if not lists.byId[id] then info = { count = 0, gid = gid } end
    if info then covers.added(session, id, info, confirmed, readBack) end
  end
  return true
end

function playlists.add(args)
  local session = signedIn()
  if not session then return failure(401) end
  local id = tostring(args.playlist or "")
  if not validId(id) then return failure(400) end
  local lists, code = current(session, true, id)
  if not lists then return failure(code) end
  local item = lists.byId[id]
  if item then
    if not item.writable or item.isFavorites then
      transport.debugLog("add_song blocked: read-only list")
      return failure(403)
    end
  elseif not recentCreation(session, id) then
    transport.debugLog("add_song blocked: unknown list")
    return failure(404)
  end
  return addSongs(session, id, args.songs, false, lists)
end

function playlists.setFavorite(args)
  local session = signedIn()
  if not session then return failure(401) end
  local hash = string.lower(tostring(args.id or ""))
  local id, err = favoriteListId(session)
  if not id then return failure(err or 409) end
  if args.favorite == true then return addSongs(session, id, { hash }, true) end
  local ids = favoriteMap(session, id)
  if not ids[hash] then
    local songs = playlists.favorites({ limit = 500 })
    if songs.error then return songs end
  end
  if not validId(ids[hash]) then return failure(404) end
  local res = transport.request({
    method = "POST", path = "/v4/delete_songs", router = "cloudlist.service.kugou.com",
    body = {
      listid = id, userid = session.userId, token = session.token, type = 0,
      list_ver = 0, data = { { fileid = ids[hash] } }
    }
  })
  if not auth.success(res) then return failure(502) end
  ids[hash] = nil
  trackPages.clear()
  return true
end

return playlists
