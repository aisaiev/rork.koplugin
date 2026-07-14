local dkjson = require("dkjson")

local Sync = {}
Sync.__index = Sync

local API_BASE = "https://api.researcher.cloud"

Sync.STATES = {
  IDLE = "IDLE",
  PENDING = "PENDING",
  SUCCESS = "SUCCESS",
  FAILURE = "FAILURE",
}

function Sync.create(http_client, settings)
  local self = setmetatable({
    http_client = http_client,
    settings = settings,
    state = Sync.STATES.IDLE,
    retry_count = 0,
    max_retries = 3,
  }, Sync)
  return self
end

math.randomseed(os.time())
local uuid_counter = 0

function Sync.generate_uuid()
  uuid_counter = uuid_counter + 1
  math.randomseed(os.time() + uuid_counter * 7919)
  local template = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"
  return string.gsub(template, "[xy]", function(c)
    local v = math.random(0, 15)
    if c == "x" then
      return string.format("%x", v)
    else
      return string.format("%x", 8 + (v % 4))
    end
  end)
end

function Sync.create_change(action, table_name, data, pointer_uid)
  return {
    uid = Sync.generate_uuid(),
    action = action,
    table = table_name,
    data = dkjson.encode(data),
    pointerUid = pointer_uid,
    sync = false,
    trash_id = "",
    created_at = os.time() * 1000,
    updated_at = os.time() * 1000,
  }
end

function Sync:pull_snapshot(token, ui_version)
  local url = API_BASE .. "/rork/sync/snapshot?uiVersion=" .. ui_version
  local headers = {
    ["Authorization"] = "Bearer " .. token,
    ["Content-Type"] = "application/json",
  }

  local status, response_body = self.http_client:request("GET", url, headers, nil)
  if status ~= 200 then
    return nil, "Snapshot pull failed: HTTP " .. tostring(status)
  end

  local ok, parsed = pcall(dkjson.decode, response_body)
  if not ok or not parsed then
    return nil, "Failed to parse snapshot response"
  end

  if parsed.status ~= "success" then
    return nil, parsed.errorCode or "Snapshot pull returned error status"
  end

  return true, parsed
end

function Sync:push_tick(token, local_changes, last_sync_ts, ui_version, platform)
  local url = API_BASE .. "/rork/sync/tick?uiVersion=" .. ui_version
    .. "&platform=" .. platform
    .. "&cb=" .. tostring(os.time())

  local headers = {
    ["Authorization"] = "Bearer " .. token,
    ["Content-Type"] = "application/json",
  }

  local prepared = {}
  for _, change in ipairs(local_changes) do
    local c = {}
    for k, v in pairs(change) do c[k] = v end
    local ok, data_obj = pcall(dkjson.decode, c.data)
    if ok and data_obj then
      c.data = data_obj
    end
    table.insert(prepared, c)
  end

  local body = dkjson.encode({
    localChanges = prepared,
    lastSyncSuccessTimestamp = last_sync_ts,
  })
  local status, response_body = self.http_client:request("POST", url, headers, body)
  if status ~= 200 then
    self.state = Sync.STATES.FAILURE
    self.retry_count = self.retry_count + 1
    return nil, "Tick push failed: HTTP " .. tostring(status)
  end

  local ok, parsed = pcall(dkjson.decode, response_body)
  if not ok or not parsed then
    self.state = Sync.STATES.FAILURE
    self.retry_count = self.retry_count + 1
    return nil, "Failed to parse tick response"
  end

  if not parsed.success then
    self.state = Sync.STATES.FAILURE
    self.retry_count = self.retry_count + 1
    return nil, parsed.error or "Tick push returned error status"
  end

  self.state = Sync.STATES.IDLE
  self.retry_count = 0
  parsed.status = "success"
  parsed.serverTime = parsed.serverTime or parsed.sync and parsed.sync.serverTime
  parsed.applyChanges = parsed.applyChanges or parsed.sync and parsed.sync.applyChanges or {}
  parsed.cleanupChanges = parsed.cleanupChanges or parsed.sync and parsed.sync.cleanupChanges or {}
  return true, parsed
end

function Sync.apply_changes(local_state, apply_changes)
  for _, change in ipairs(apply_changes) do
    local table_data = local_state[change.table]
    if not table_data then
      -- skip unknown tables
    elseif change.action == "create" then
      local ok, record = pcall(dkjson.decode, change.data)
      if ok and record then
        table.insert(table_data, record)
      end
    elseif change.action == "update" then
      local ok, record = pcall(dkjson.decode, change.data)
      if ok and record then
        for i, existing in ipairs(table_data) do
          if existing.uid == change.pointer_uid then
            for k, v in pairs(record) do
              existing[k] = v
            end
            break
          end
        end
      end
    elseif change.action == "remove" then
      for i = #table_data, 1, -1 do
        if table_data[i].uid == change.pointer_uid then
          table.remove(table_data, i)
          break
        end
      end
    end
  end
end

function Sync.process_cleanup(pending_changes, cleanup_uids)
  local uid_set = {}
  for _, uid in ipairs(cleanup_uids) do
    uid_set[uid] = true
  end

  local remaining = {}
  for _, change in ipairs(pending_changes) do
    if not uid_set[change.uid] then
      table.insert(remaining, change)
    end
  end
  return remaining
end

function Sync.queue_change(pending_changes, change)
  table.insert(pending_changes, change)
  return pending_changes
end

function Sync.build_marafon_lookup(marafon_data)
  local lookup = {}
  for _, marafon in ipairs(marafon_data) do
    lookup[marafon.book_uid] = marafon
  end
  return lookup
end

function Sync.create_progress_record(marafon_uid, book_id, platform, page_start, page_end, time_start, time_end)
  local now_ms = os.time() * 1000
  return {
    uid = Sync.generate_uuid(),
    marafon_uid = marafon_uid,
    book_id = book_id,
    platform = platform,
    page_start = tostring(page_start),
    page_end = tostring(page_end),
    pages_total = "",
    time_start = time_start * 1000,
    time_end = time_end * 1000,
    completed = 1,
    trash_id = "",
    created_at = now_ms,
    updated_at = now_ms,
  }
end

function Sync:get_state()
  return self.state
end

function Sync:set_state(new_state)
  self.state = new_state
end

function Sync:can_retry()
  return self.retry_count < self.max_retries
end

function Sync:increment_retry()
  self.retry_count = self.retry_count + 1
end

function Sync:reset_retry()
  self.retry_count = 0
end

function Sync.find_marafon_for_book(book_title, book_isbn, snapshot)
  if not book_title or not snapshot or not snapshot.data then return nil end
  for _, book in ipairs(snapshot.data.books or {}) do
    local matched = false
    if book_isbn and book.isbn_u and book_isbn ~= "" then
      local isbn_clean = book.isbn_u:gsub("[%- ]", "")
      if book_isbn == isbn_clean then matched = true end
    end
    if not matched and book.title and book.title ~= "" then
      local a, b = book.title:lower(), book_title:lower()
      if a == b or a:find(b, 1, true) or (#a > 0 and #b > 0 and b:find(a, 1, true)) then matched = true end
    end
    if matched then
      for _, m in ipairs(snapshot.data.marafon or {}) do
        if m.book_uid == book.uid then return m end
      end
    end
  end
  return nil
end

return Sync
