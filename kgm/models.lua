local models = {}

-- Lazer 加歌只传 hash。缓存最近解析的少量元数据，不持久化曲库。
local writeMetadata, recent, cursor = {}, {}, 1

function models.songMetadata(hash)
  return writeMetadata[string.lower(hash)]
end

function models.clearSongMetadata()
  writeMetadata, recent, cursor = {}, {}, 1
end

local function rememberSong(hash, name, albumId, audioId, coverUrl)
  local key = string.lower(hash)
  if not writeMetadata[key] then
    if recent[cursor] then writeMetadata[recent[cursor]] = nil end
    recent[cursor] = key
    cursor = cursor % 512 + 1
  end
  local old = writeMetadata[key] or {}
  writeMetadata[key] = {
    name = name ~= "" and name or old.name,
    albumId = tonumber(albumId) or old.albumId,
    audioId = tonumber(audioId) or old.audioId,
    coverUrl = coverUrl or old.coverUrl
  }
end

-- 内存缓存 hash -> album_audio_id
models.songIdCache = {}

function models.cacheAudioId(hash, audioId)
  if hash and hash ~= "" and audioId and tostring(audioId) ~= "" and tostring(audioId) ~= "0" then
    models.songIdCache[string.lower(tostring(hash))] = tostring(audioId)
  end
end

function models.getAudioId(hash)
  if not hash or hash == "" then return nil end
  return models.songIdCache[string.lower(tostring(hash))]
end

-- Lua 的空字符串为真，逐个校验后再选取封面，避免空字段遮住后面的有效 URL。
local function coverUrl(value)
  if type(value) ~= "string" or value == "" then return nil end
  local url = value:gsub("^[ \t\r\n]+", ""):gsub("[ \t\r\n]+$", "")
  if url:sub(1, 2) == "//" then url = "https:" .. url end
  url = url:gsub("^http://", "https://")
  if not url:find("^https://[^/ \t\r\n@?#]+/") or url:find("[ \t\r\n]") then return nil end
  return (url:gsub("{size}", "400"))
end

function models.songCover(raw)
  local trans = type(raw.trans_param) == "table" and raw.trans_param or {}
  return coverUrl(raw.Image) or coverUrl(raw.AlbumImg) or coverUrl(raw.Img)
    or coverUrl(raw.cover) or coverUrl(raw.sizable_cover) or coverUrl(trans.union_cover)
end

local hashFields = {
  "FileHash", "hash", "AudioHash", "HQFileHash", "SQFileHash", "hash_128", "hash_320", "hash_flac"
}

-- 部分接口会把无此音质的字段填成空串。歌曲和封面按同一优先级选取可用标识。
function models.songHash(raw)
  for _, field in ipairs(hashFields) do
    local value = raw[field]
    if type(value) == "string" and value ~= "" and not value:find("[ \t\r\n]") then return value end
  end
  return nil
end

-- 歌曲实体转换
function models.song(raw)
  if not raw or type(raw) ~= "table" then return nil end

  local hash = models.songHash(raw)
  if not hash then return nil end

  -- 记录 album_audio_id 映射 (仅记录真实的 album_audio_id / mixsongid，避免旧 audio_id 污染导致评论区 0 条评论)
  local audioId = raw.album_audio_id or raw.AlbumAudioId or raw.mixsongid or raw.MixSongID
  if audioId and tostring(audioId) ~= "0" and tostring(audioId) ~= "" then
    local candidateHashes = {
      raw.FileHash, raw.hash, raw.AudioHash, raw.HQFileHash, raw.SQFileHash,
      raw.hash_128, raw.hash_320, raw.hash_flac, raw.hash_high, raw.hash_super,
      raw.ResFileHash, raw.res_file_hash
    }
    for _, h in pairs(candidateHashes) do
      if h and type(h) == "string" and h ~= "" then
        models.cacheAudioId(h, audioId)
      end
    end
  end

  local songName = raw.SongName or raw.songname or raw.OriSongName or raw.audio_name or ""
  local suffix = raw.Suffix or raw.suffix or raw.SongNameSuffix or raw.songNameSuffix or raw.Remark or raw.remark or ""
  if suffix ~= "" and type(suffix) == "string" and not string.find(songName, suffix, 1, true) then
    if string.sub(suffix, 1, 1) == "(" or string.sub(suffix, 1, 1) == "（" then
      songName = songName .. " " .. suffix
    else
      songName = songName .. " (" .. suffix .. ")"
    end
  end
  local singerName = raw.SingerName or raw.singername or raw.author_name or ""

  -- 如果没有提取出 songName，但有 FileName 或 name (如 "歌手 - 歌名")
  local fallbackName = raw.FileName or raw.filename or raw.name or ""
  if songName == "" and fallbackName ~= "" then
    local dashStart, dashEnd = string.find(fallbackName, " - ", 1, true)
    if dashStart then
      if singerName == "" then
        singerName = string.sub(fallbackName, 1, dashStart - 1)
      end
      songName = string.sub(fallbackName, dashEnd + 1)
    else
      songName = fallbackName
    end
    -- 去掉末尾的音频扩展名
    local sLen = string.len(songName)
    if sLen > 4 then
      local ext = string.lower(string.sub(songName, -4))
      if ext == ".mp3" or ext == ".m4a" then
        songName = string.sub(songName, 1, -5)
      elseif sLen > 5 and string.lower(string.sub(songName, -5)) == ".flac" then
        songName = string.sub(songName, 1, -6)
      end
    end
  end

  -- 提取歌手列表，优先使用结构化的 Singers / authors / singerinfo 数组
  local artists = {}
  local singerArr = raw.Singers or raw.authors or raw.singers or raw.singerinfo
  if singerArr and type(singerArr) == "table" and #singerArr > 0 then
    for _, s in ipairs(singerArr) do
      local name = s.name or s.author_name or s.singername
      if name and name ~= "" then
        table.insert(artists, {
          id = tostring(s.id or s.author_id or s.singerid or name),
          name = tostring(name)
        })
      end
    end
  end

  if #artists == 0 and singerName ~= "" then
    table.insert(artists, {
      id = tostring(raw.SingerID or raw.singer_id or raw.author_id or singerName),
      name = tostring(singerName)
    })
  end

  -- 提取封面
  local cover = models.songCover(raw)

  -- 提取时长 (毫秒)
  local rawDuration = tonumber(raw.Duration or raw.duration or raw.timelength or raw.timelength_128 or raw.timelen or 0)
  local durationMs = rawDuration
  if rawDuration and rawDuration > 0 and rawDuration < 10000 then
    durationMs = rawDuration * 1000
  end

  -- 提取专辑 ID 和名称
  local rawAlbumId = raw.AlbumID or raw.album_id or raw.AlbumId or (raw.albuminfo and raw.albuminfo.id)
  local albumId = nil
  if rawAlbumId and tostring(rawAlbumId) ~= "0" and tostring(rawAlbumId) ~= "" then
    albumId = tostring(rawAlbumId)
  end

  local albumName = raw.AlbumName or raw.album_name or (raw.albuminfo and raw.albuminfo.name) or ""
  local displayName = songName
  if #artists > 0 and songName ~= "" then displayName = artists[1].name .. " - " .. songName end
  rememberSong(tostring(hash), displayName, albumId, audioId, cover)

  return {
    id = tostring(hash),
    title = songName ~= "" and songName or "未知歌曲",
    artists = artists,
    albumId = albumId,
    albumName = albumName,
    coverUrl = cover,
    durationMs = math.floor(durationMs or 0),
    starred = raw.starred == true
  }
end

-- 歌手实体转换
function models.artist(raw)
  if not raw or type(raw) ~= "table" then return nil end

  local avatar = raw.sizable_avatar or raw.avatar or raw.Avatar or raw.pic or raw.img or ""
  if avatar and avatar ~= "" then
    avatar = avatar:gsub("^http://", "https://")
    avatar = avatar:gsub("{size}", "480")
    avatar = avatar:gsub("/240/", "/480/")
    avatar = avatar:gsub("/150/", "/480/")
  end

  local desc = raw.intro or raw.Intro or ""
  if (not desc or desc == "") and raw.long_intro and type(raw.long_intro) == "table" and #raw.long_intro > 0 then
    local p = {}
    for _, item in ipairs(raw.long_intro) do
      if item and item.content then table.insert(p, item.content) end
    end
    desc = table.concat(p, "\n\n")
  end

  return {
    id = tostring(raw.author_id or raw.AuthorId or raw.id or raw.singerid or ""),
    name = tostring(raw.author_name or raw.AuthorName or raw.name or raw.singername or "未知歌手"),
    coverUrl = (avatar and avatar ~= "") and avatar or nil,
    description = tostring(desc),
    albumCount = tonumber(raw.album_count or raw.AlbumCount or 0),
    songCount = tonumber(raw.song_count or raw.AudioCount or 0)
  }
end

-- 专辑实体转换
function models.album(raw)
  if not raw or type(raw) ~= "table" then return nil end

  local cover = coverUrl(raw.sizable_cover) or coverUrl(raw.cover) or coverUrl(raw.pic) or coverUrl(raw.img)
  if cover then cover = cover:gsub("/240/", "/400/"):gsub("/150/", "/400/") end

  local artists = {}
  local authors = raw.authors or raw.Singers or raw.singers
  if authors and type(authors) == "table" and #authors > 0 then
    for _, a in ipairs(authors) do
      local name = a.author_name or a.name or a.AuthorName or a.singername
      if name and name ~= "" then
        table.insert(artists, {
          id = tostring(a.author_id or a.AuthorId or a.id or a.singerid or name),
          name = tostring(name)
        })
      end
    end
  elseif (raw.author_name and raw.author_name ~= "") or (raw.AuthorName and raw.AuthorName ~= "") then
    local aName = raw.author_name or raw.AuthorName
    table.insert(artists, {
      id = tostring(raw.author_id or raw.AuthorId or aName),
      name = tostring(aName)
    })
  elseif raw.singer and raw.singer ~= "" then
    table.insert(artists, {
      id = tostring(raw.singerid or raw.singer),
      name = tostring(raw.singer)
    })
  end

  local pubStr = tostring(raw.publish_date or raw.publish_time or "")
  local year = nil
  if string.len(pubStr) >= 4 then
    local subY = string.sub(pubStr, 1, 4)
    local nY = tonumber(subY)
    if nY and nY > 1900 and nY < 2100 then
      year = nY
    end
  end

  return {
    id = tostring(raw.album_id or raw.AlbumID or raw.albumid or raw.id or ""),
    title = tostring(raw.album_name or raw.AlbumName or raw.albumname or raw.name or "专辑"),
    artists = artists,
    coverUrl = cover,
    year = year,
    songCount = tonumber(raw.song_count or raw.songcount or raw.AudioCount or raw.count or 0),
    description = tostring(raw.intro or raw.short_intro or "")
  }
end

-- 用户歌单的 listid、公共歌单的 gid 和专辑 ID 属于不同命名空间。
function models.positiveId(value)
  local n = tonumber(value)
  if n and n > 0 and math.floor(n) == n and tostring(n) == tostring(value) then
    return tostring(value)
  end
end

function models.collectionGid(value)
  if type(value) == "string" and value ~= "0" and value:gsub("[ \t\r\n]", "") ~= "" then return value end
end

-- 兼容早期响应没有 source 的情况。缺 gid 的普通自建歌单不能仅凭这一点变成专辑。
function models.savedAlbumId(raw)
  if tonumber(raw.is_def or 0) ~= 0 then return nil end
  local source = tonumber(raw.source)
  local musicId = models.positiveId(raw.musiclib_id)
  if source == 2 or (not models.collectionGid(raw.list_create_gid)
      and (musicId or (source == nil and tonumber(raw.type) == 1))) then
    return musicId or models.positiveId(raw.list_create_listid)
  end
end

-- 仅用于 /get_all_list。与 C# 的 type=0 + 来源 gid 规则一致，排除明确的归属冲突。
-- is_mine 也会出现在公共接口，不能单独推翻已核实的本人归属。
local function canEdit(raw, session, fresh)
  if not session or tonumber(raw.source) == 2 or models.savedAlbumId(raw)
    or (raw.type ~= nil and tonumber(raw.type) ~= 0) then return false end
  local creator = tostring(raw.list_create_userid or "")
  local mine = creator == tostring(session.userId)
  if not mine and creator ~= "" and creator ~= "0" then return false end
  local gid = models.collectionGid(raw.list_create_gid)
  local global = models.collectionGid(raw.global_collection_id)
  if fresh then
    if tonumber(raw.is_def or 0) ~= 0 or raw.isFavorites == true or tonumber(raw.isFavorites) == 1 then return false end
    if fresh.gid and ((gid and gid ~= fresh.gid) or (global and global ~= fresh.gid)) then
      return false
    end
    return true
  end
  -- C# 的 int 类型在缺字段时为 0。此时额外要求本人或来源一致的证据。
  local confirmed = mine or (gid ~= nil and gid == global) or tonumber(raw.is_mine) == 1 or raw.is_mine == true
  if not confirmed and (raw.type == nil or raw.is_mine == false or tonumber(raw.is_mine) == 0) then
    return false
  end
  return gid ~= nil or (mine and global ~= nil and tonumber(raw.source) == 1)
end

-- 只向本人云端列表传入 currentSession。搜索和推荐返回的 type=0 指原作者自建。
function models.playlist(raw, currentSession, fresh)
  if not raw or type(raw) ~= "table" then return nil end

  local cover = coverUrl(raw.imgurl) or coverUrl(raw.pic) or coverUrl(raw.cover)
    or coverUrl(raw.special_cover) or coverUrl(raw.img)
  if cover then cover = cover:gsub("/150/", "/400/") end

  local id = currentSession and raw.listid or models.collectionGid(raw.gid)
    or models.collectionGid(raw.global_collection_id) or raw.specialid or raw.id or raw.listid
  local owner = models.positiveId(raw.list_create_userid)
  if not currentSession then owner = owner or models.positiveId(raw.suid) end
  local writable = canEdit(raw, currentSession, fresh)
  if writable then owner = tostring(currentSession.userId) end
  local liked = tonumber(raw.is_def) == 2 or (raw.is_def == nil and
    (raw.isFavorites == true or (tostring(id) == "2" and raw.name == "我喜欢")))

  return {
    id = tostring(id or ""),
    name = tostring(raw.specialname or raw.name or raw.title or "歌单"),
    description = tostring(raw.intro or raw.description or ""),
    coverUrl = cover,
    songCount = tonumber(raw.count or raw.m_count or raw.song_count or raw.songcount or raw.total or 0),
    owner = owner,
    writable = writable,
    isPublic = tonumber(raw.is_pri) ~= 1,
    isFavorites = currentSession ~= nil and liked and tonumber(raw.type) ~= 1
      and tonumber(raw.source) ~= 2 and (not owner or owner == tostring(currentSession.userId))
  }
end

-- 解析标准 LRC 文本为带有时间轴的行
function models.parseLrc(lrcText)
  if not lrcText or lrcText == "" then return {} end
  local lines = {}

  for line in string.gmatch(lrcText, "[^\r\n]+") do
    if string.sub(line, 1, 1) == "[" then
      local rightBracket = string.find(line, "]", 2, true)
      if rightBracket then
        local timePart = string.sub(line, 2, rightBracket - 1)
        local colonPos = string.find(timePart, ":", 1, true)
        if colonPos then
          local minStr = string.sub(timePart, 1, colonPos - 1)
          local min = tonumber(minStr)
          if min then
            local rest = string.sub(timePart, colonPos + 1)
            local dotPos = string.find(rest, ".", 1, true) or string.find(rest, ":", 1, true)
            local sec, ms = 0, 0
            if dotPos then
              sec = tonumber(string.sub(rest, 1, dotPos - 1)) or 0
              local msStr = string.sub(rest, dotPos + 1)
              local msVal = tonumber(msStr) or 0
              local msLen = string.len(msStr)
              if msLen == 2 then
                msVal = msVal * 10
              elseif msLen == 1 then
                msVal = msVal * 100
              end
              ms = msVal
            else
              sec = tonumber(rest) or 0
            end
            local startMs = min * 60000 + sec * 1000 + ms
            local text = string.sub(line, rightBracket + 1)
            local firstNonSpace = 1
            local lastNonSpace = string.len(text)
            while firstNonSpace <= lastNonSpace and string.byte(text, firstNonSpace) <= 32 do
              firstNonSpace = firstNonSpace + 1
            end
            while lastNonSpace >= firstNonSpace and string.byte(text, lastNonSpace) <= 32 do
              lastNonSpace = lastNonSpace - 1
            end
            local cleanText = string.sub(text, firstNonSpace, lastNonSpace)
            table.insert(lines, {
              text = cleanText,
              startMs = startMs
            })
          end
        end
      end
    end
  end

  return lines
end

-- 单条评论模型转换 (兼容 Lazer SongComment 格式)
function models.comment(raw)
  if not raw or type(raw) ~= "table" then return nil end

  local avatar = raw.user_pic
  if avatar and type(avatar) == "string" then
    local pStart, pEnd = string.find(avatar, "{size}", 1, true)
    if pStart and pEnd then
      avatar = string.sub(avatar, 1, pStart - 1) .. "150" .. string.sub(avatar, pEnd + 1)
    end
  end

  local likedCount = 0
  local liked = false
  if raw.like and type(raw.like) == "table" then
    likedCount = tonumber(raw.like.like_num or 0) or 0
    liked = raw.like.is_like == 1
  end

  local replies = {}
  if raw.reply_list and type(raw.reply_list) == "table" then
    for _, r in ipairs(raw.reply_list) do
      if r and r.content and r.content ~= "" then
        table.insert(replies, {
          author = tostring(r.user_name or ""),
          content = tostring(r.content or "")
        })
      end
    end
  end

  local timeMs = 0
  if raw.addtime then
    local tStr = tostring(raw.addtime)
    local num = tonumber(tStr)
    if num then
      timeMs = num > 10000000000 and num or num * 1000
    else
      -- 纯字符串解析 "YYYY-MM-DD HH:MM:SS" (避免 lua_dardo_plus 的正则缺陷)
      if string.len(tStr) >= 19 and string.sub(tStr, 5, 5) == "-" and string.sub(tStr, 8, 8) == "-" then
        local y = tonumber(string.sub(tStr, 1, 4))
        local m = tonumber(string.sub(tStr, 6, 7))
        local d = tonumber(string.sub(tStr, 9, 10))
        local h = tonumber(string.sub(tStr, 12, 13))
        local mi = tonumber(string.sub(tStr, 15, 16))
        local s = tonumber(string.sub(tStr, 18, 19))
        if y and m and d and h and mi and s then
          local days = (y - 1970) * 365 + math.floor((y - 1969) / 4)
          local mDays = { 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 }
          if (y % 4 == 0 and y % 100 ~= 0) or (y % 400 == 0) then
            if m > 2 then days = days + 1 end
          end
          days = days + (mDays[m] or 0) + (d - 1)
          local sec = days * 86400 + h * 3600 + mi * 60 + s - 28800
          timeMs = sec * 1000
        end
      end
      if timeMs == 0 then
        timeMs = (host and host.now and host.now()) or 0
      end
    end
  end

  return {
    id = tostring(raw.id or ""),
    content = tostring(raw.content or ""),
    author = tostring(raw.user_name or "酷狗听众"),
    authorId = tostring(raw.user_id or ""),
    avatarUrl = avatar,
    time = timeMs,
    location = raw.location and tostring(raw.location) or nil,
    liked = liked,
    likedCount = likedCount,
    replies = replies
  }
end

-- 原地反转数组顺序（用于将按添加时间正序返回的歌单调整为最新添加在前）
function models.reverseList(list)
  if type(list) ~= "table" then return list end
  local n = #list
  for i = 1, math.floor(n / 2) do
    list[i], list[n - i + 1] = list[n - i + 1], list[i]
  end
  return list
end

return models
