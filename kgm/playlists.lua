local models = require("kgm.models")
local transport = require("kgm.transport")

local playlists = {}
local pageSize = 100
local snapshot

local function appendAll(target, source)
  for _, value in ipairs(source) do
    table.insert(target, value)
  end
end

-- 宿主按返回数组长度判断是否翻页。先收齐原始页，再过滤红心、排序和切片。
local function loadLists(session)
  local pinned, created, subscribed, byId = {}, {}, {}, {}
  local count, total = 0, nil
  local started = host.now()
  for page = 1, 200 do
    if host.now() - started > 20000 then return nil, 504 end
    local res = transport.request({
      method = "POST",
      path = "/v7/get_all_list",
      router = "cloudlist.service.kugou.com",
      params = { plat = "1" },
      body = {
        userid = session.userId, token = session.token, total_ver = 979,
        type = 2, page = page, pagesize = pageSize
      }
    })
    local data = res and res.data
    if not res or tonumber(res.status) ~= 1 or type(data) ~= "table" or type(data.info) ~= "table" then
      return nil, 502
    end
    local rows = data.info
    if data.userid and tostring(data.userid) ~= session.userId then return nil, 409 end
    if data.list_count ~= nil then
      local n = tonumber(data.list_count)
      if not n or n < 0 or (total and total ~= n) then return nil, 502 end
      total = n
    end
    local before = count
    for _, raw in ipairs(rows) do
      if type(raw) ~= "table" or not tonumber(raw.listid) or tonumber(raw.listid) <= 0 then
        return nil, 502
      end
      local id = tostring(raw.listid)
      if not byId[id] then
        local item = models.playlist(raw, session)
        byId[id] = item
        count = count + 1
        if not item.isFavorites then
          if tonumber(raw.is_def) == 1 then
            table.insert(pinned, item)
          elseif item.writable then
            table.insert(created, item)
          else
            table.insert(subscribed, item)
          end
        end
      end
    end

    if (total and count == total) or (not total and #rows < pageSize) then
      appendAll(pinned, models.reverseList(created))
      appendAll(pinned, subscribed)
      return { userId = session.userId, session = session, items = pinned, byId = byId }
    end
    -- 避免同一页被重复返回，或将中途截断的列表当作完整结果。
    if count == before or (total and count > total) then return nil, 502 end
  end
  return nil, 502
end

local function current(session, reload)
  if reload or not snapshot or snapshot.session ~= session or snapshot.userId ~= session.userId then
    local lists, code = loadLists(session)
    if not lists then return nil, code end
    snapshot = lists
  end
  return snapshot
end

function playlists.list(args)
  local session = transport.getSession()
  if session.userId == "0" or not session.token or session.token == "" then
    return { error = { code = 401 } }
  end
  local offset = math.max(0, math.floor(tonumber(args.offset) or 0))
  local limit = math.max(1, math.floor(tonumber(args.limit) or 50))
  local lists, code = current(session, offset == 0)
  if not lists then return { error = { code = code } } end
  local items = {}
  for i = offset + 1, math.min(offset + limit, #lists.items) do
    table.insert(items, lists.items[i])
  end
  return items
end

function playlists.find(id)
  local session = transport.getSession()
  if session.userId == "0" or not session.token or session.token == "" then return nil end
  local lists = current(session, false)
  return lists and lists.byId[id]
end

return playlists
