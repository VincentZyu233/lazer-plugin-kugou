local models = require("kgm.models")
local transport = require("kgm.transport")
local auth = require("kgm.session")
local trackPages = require("kgm.track_pages")

local albums = {}

local function failure(code)
  return { error = { code = tonumber(code) or 502 } }
end

local function request(path, body)
  local res, http = transport.request({
    method = "POST", path = path, body = body,
    router = "openapi.kugou.com", headers = { ["kg-tid"] = "255" }
  })
  if not auth.success(res) then return nil, auth.errorCode(res, http) end
  if type(res.data) ~= "table" then return nil, 502 end
  return res.data
end

function albums.detail(args)
  local id = models.positiveId(args.id)
  if not id then return failure(400) end
  local data, code = request("/kmr/v2/albums", {
    data = { { album_id = id } }, is_buy = 0,
    fields = "album_id,album_name,publish_date,sizable_cover,intro,language,is_publish,heat,type,quality,authors,exclusive,author_name,trans_param"
  })
  if not data then return failure(code) end
  for _, row in ipairs(data) do
    if type(row) == "table" and tostring(row.album_id) == id then return models.album(row) end
  end
  return failure(404)
end

local function track(row, id)
  if type(row) ~= "table" then return nil end
  local base, audio, album = row.base, row.audio_info, row.album_info or {}
  if type(base) ~= "table" or type(audio) ~= "table" or type(album) ~= "table" then return nil end
  local hash = audio.hash
  if not hash or hash == "" then hash = audio.hash_128 end
  if not hash or hash == "" then hash = audio.hash_320 end
  local song = models.song({
    audio_name = base.audio_name, author_name = base.author_name, authors = row.authors,
    album_id = id, album_audio_id = base.album_audio_id, album_name = album.album_name,
    cover = album.cover or album.sizable_cover, hash = hash, hash_128 = audio.hash_128, hash_320 = audio.hash_320
  })
  -- 此接口的 duration 固定为毫秒，包括短于十秒的曲目。
  if song then song.durationMs = math.floor(tonumber(audio.duration) or 0) end
  return song
end

-- Lazer 每次读 100 首，酷狗此接口对 pagesize=100 会返回 20010。按 50 首分页并切片。
function albums.songs(args)
  local id = models.positiveId(args.id)
  if not id then return failure(400) end
  return trackPages.read("album:" .. id, args, 50, function(first, size)
    local data, code = request("/v1/album_audio/lite", {
      album_id = id, is_buy = 0, page = math.floor(first / size) + 1, pagesize = size
    })
    if not data then return nil, nil, code end
    return data.songs, tonumber(data.total)
  end, function(row) return track(row, id) end)
end

return albums
