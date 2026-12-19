local catalog = require("kgm.catalog")
local models = require("kgm.models")
local playlists = require("kgm.playlists")
local transport = require("kgm.transport")

-- Lazer 2.1.300 的 favorites 只接收歌曲。歌单和专辑收藏通过插件页显式确认。
local page = {}
local pageId, pageSize = "kugou_collections", 8
local query, generation = "", 0
local results, selection

local function button(id, title)
  return { type = "button", id = id, title = title }
end

local function label(message)
  return { type = "text", text = message }
end

local function controls()
  return {
    { type = "text_field", id = "query", title = "搜索关键词", value = query,
      subtitle = "输入专辑名、歌手名或歌单名，再选择搜索类型。" },
    button("albums", "搜索专辑"), button("playlists", "搜索歌单")
  }
end

function page.spec()
  return {
    id = pageId, title = "酷狗收藏", subtitle = "搜索并收藏专辑或公开歌单",
    elements = controls()
  }
end

local function render(message)
  generation = generation + 1
  local elements = controls()
  if message then table.insert(elements, label(message)) end
  if selection then
    table.insert(elements, label("将以下" .. results.label .. "收藏到当前酷狗账号？\n" .. selection.display))
    table.insert(elements, button("confirm_" .. generation, "确认收藏"))
    table.insert(elements, button("cancel_" .. generation, "返回搜索结果"))
  elseif results then
    table.insert(elements, { type = "section", title = results.label .. " · 第 " .. results.page .. " 页" })
    for i, target in ipairs(results.items) do
      target.key = "pick_" .. generation .. "_" .. i
      table.insert(elements, label(target.display))
      table.insert(elements, button(target.key, "选择此" .. results.label))
    end
    if results.page > 1 then table.insert(elements, button("prev_" .. generation, "上一页")) end
    if results.more then table.insert(elements, button("next_" .. generation, "下一页")) end
  end
  host.set_page_elements({ page = pageId, elements = elements })
end

function page.clear()
  local active = results or query ~= ""
  results, selection, query = nil, nil, ""
  if active then pcall(render) end
end

local function targetFor(kind, raw)
  if type(raw) ~= "table" then return nil end
  local id, name, author, authorId, count
  if kind == "album" then
    local album = models.album(raw)
    id = models.positiveId(album.id)
    name, count = raw.albumname or raw.album_name or raw.AlbumName or raw.name, album.songCount
    local first = album.artists[1]
    author = raw.singer or (first and first.name)
    authorId = models.positiveId(first and first.id) or models.positiveId(raw.singerid)
  else
    local item = models.playlist(raw)
    id = models.collectionGid(raw.gid) or models.collectionGid(raw.global_collection_id)
    name, count, author = raw.specialname or raw.name or raw.title, item.songCount, raw.nickname or raw.list_create_username
  end
  if not id or type(name) ~= "string" or name:gsub("[ \t\r\n]", "") == "" then return nil end
  local display = name
  if type(author) == "string" and author ~= "" then display = display .. " · " .. author end
  if count and count > 0 then display = display .. " · " .. count .. " 首" end
  if string.len(display) > 3900 then return nil end
  return { kind = kind, id = id, name = name, authorId = authorId, display = display }
end

local function search(kind, number)
  results, selection = nil, nil
  if query:gsub("[ \t\r\n]", "") == "" then return render("请先填写搜索关键词。") end
  local session = transport.getSession()
  if session.userId == "0" or not session.token or session.token == "" then
    return render("请先登录酷狗音乐。")
  end
  local rows, total = catalog.searchCollections(kind, query, number, pageSize)
  if not rows then return render("搜索失败，请稍后重试。") end
  local items = {}
  for i = 1, math.min(#rows, pageSize) do
    local target = targetFor(kind, rows[i])
    if target then table.insert(items, target) end
  end
  results = {
    session = session, kind = kind, label = kind == "album" and "专辑" or "歌单",
    items = items, page = number, more = #rows >= pageSize and (not total or number * pageSize < total)
  }
  render(#items == 0 and "没有可收藏的结果，请换个关键词。" or nil)
end

local messages = {
  existing = "已经收藏，无需重复操作。",
  saved = "已收藏。请在音乐库刷新歌单或查看「收藏的专辑」。",
  pending = "酷狗已受理，列表尚未同步。请稍后刷新音乐库，避免重复收藏。"
}

function page.event(args)
  if args.page ~= pageId then return end
  local id = args.id
  if id == "query" and type(args.value) == "string" then
    query, results, selection = args.value, nil, nil
    return render()
  end
  if id == "albums" then return search("album", 1) end
  if id == "playlists" then return search("playlist", 1) end
  if not results then return end
  if results.session ~= transport.getSession() then return page.clear() end
  if selection then
    if id == "cancel_" .. generation then
      selection = nil
      return render()
    end
    if id ~= "confirm_" .. generation then return end
    local target, session = selection, results.session
    selection, results = nil, nil
    local status, code = playlists.collect(target, session)
    if status then return render(messages[status]) end
    if code == 401 then return render("请重新登录酷狗音乐后再试。") end
    return render("未能确认收藏结果，请刷新音乐库核对。错误码 " .. tostring(tonumber(code) or 502))
  end
  if id == "prev_" .. generation and results.page > 1 then return search(results.kind, results.page - 1) end
  if id == "next_" .. generation and results.more then return search(results.kind, results.page + 1) end
  for _, item in ipairs(results.items) do
    if item.key == id then
      selection = item
      return render()
    end
  end
end

return page
