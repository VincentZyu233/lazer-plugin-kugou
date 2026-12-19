local transport = require("kgm.transport")

local pages = {}
local cursor

function pages.clear()
  cursor = nil
end

local function failure(code)
  return { error = { code = tonumber(code) or 502 } }
end

-- 酷狗的 count 包含只有 fileid、shield 的占位行，Lazer 的 offset 只算实际返回的歌。
-- 顺序翻页仅记录上次结束的位置。跳页或换账号时从头计算，不缓存曲目或登录凭证。
function pages.read(key, args, size, fetch, convert)
  local limit = math.max(1, math.floor(tonumber(args.limit) or 100))
  local offset = math.max(0, math.floor(tonumber(args.offset) or 0))
  local uid = transport.getSession().userId
  local index, visible = 0, 0
  if cursor and cursor.uid == uid and cursor.key == key and cursor.size == size and offset == cursor.visible then
    index, visible = cursor.index, cursor.visible
    if cursor.done then return {} end
  else
    cursor = nil
  end
  local started, songs = host.now(), {}
  for _ = 1, 200 do
    if host.now() - started > 20000 then return failure(504) end
    local first = index - index % size
    local rows, total, code = fetch(first, size)
    if type(rows) ~= "table" or #rows > size then return failure(code) end
    local last = first + #rows
    if total and #rows < size and last < total then return failure(502) end
    local done = #rows < size or (total and last >= total)
    for i = index - first + 1, #rows do
      local row = rows[i]
      if type(row) ~= "table" then return failure(502) end
      local song, placeholder = convert(row)
      if song then
        visible = visible + 1
        if visible > offset then table.insert(songs, song) end
        if #songs == limit then
          cursor = { key = key, uid = uid, size = size, index = first + i, visible = visible, done = done and i == #rows }
          return songs
        end
      elseif not row.shield and not placeholder then
        return failure(502)
      end
    end
    if done then return songs end
    index = last
  end
  return failure(502)
end

return pages
