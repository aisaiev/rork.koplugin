local Auth = require("auth")
local Sync = require("sync")
local UI = require("ui")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")

local reader_menu_order = require("ui/elements/reader_menu_order")
local tools = reader_menu_order.tools
if tools then
  local found
  for _, v in ipairs(tools) do
    if v == "rork" then found = true; break end
  end
  if not found then
    table.insert(tools, #tools - 1, "rork")
  end
end

local RorkPlugin = WidgetContainer:extend{
    name = "rork",
    is_doc_only = true,
    rork_auth = nil,
    rork_sync = nil,
    rork_ui = nil,
}

function RorkPlugin:init()
  self.http_client = self:http_client()
  self.settings = self:settings()
  self.rork_auth = Auth.create(self.http_client, self.settings)
  self.rork_sync = Sync.create(self.http_client, self.settings)
  self.rork_ui = UI.create(self.rork_auth, self.rork_sync, self.settings)

  self.rork_ui:set_on_start_session(function() self:start_session() end)
  self.rork_ui:set_on_end_session(function() self:end_session() end)
  self.rork_ui:set_on_get_session_state(function() return self:get_session_state() end)

  self.ui.menu:registerToMainMenu(self)
  self:_register_dispatcher_actions()
  self:_register_zen_ui_quick_button()
  self:_register_reader_indicator()
end

function RorkPlugin:_register_dispatcher_actions()
  local ok, Dispatcher = pcall(require, "dispatcher")
  if not ok then return end
  Dispatcher:registerAction("rork_toggle_reading", {
    category = "none",
    event = "RorkToggleReading",
    title = "Rork - Toggle Reading",
    reader = true,
  })
end

function RorkPlugin:_register_zen_ui_quick_button()
  local zen_plugin = rawget(_G, "__ZEN_UI_PLUGIN")
  if not zen_plugin then return end

  local qs = zen_plugin.config and zen_plugin.config.quick_settings
  if not qs then return end
  if type(qs.custom_buttons) ~= "table" then qs.custom_buttons = {} end

  local found
  for _, cb in ipairs(qs.custom_buttons) do
    if cb.id == "rork_toggle" then found = true; break end
  end
  if found then return end

  table.insert(qs.custom_buttons, {
    id = "rork_toggle",
    type = "action",
    label = "Rork",
    icon = "quick_sync",
    action = { rork_toggle_reading = true },
  })
  qs.show_buttons["rork_toggle"] = true
  if not qs.button_order then qs.button_order = {} end
  table.insert(qs.button_order, 1, "rork_toggle")
  if zen_plugin.saveConfig then zen_plugin:saveConfig() end
end

function RorkPlugin:_register_reader_indicator()
  local ok, err = pcall(function()
    if not self.ui or not self.ui.view then return end
    local Screen = require("device").screen
    local Blitbuffer = require("ffi/blitbuffer")

    local r = 8
    local margin = 18

    local indicator = {
      paintTo = function(_, bb, x, y)
        local session = self:get_session_state()
        if not session.active then return end
        if self.settings:readSetting("rork_show_recording_dot") == false then return end

        local screen_w = Screen:getWidth()
        local cx = math.floor(x + screen_w - margin - r)
        local cy = math.floor(y + margin + r)
        local color = Blitbuffer.COLOR_BLACK

        for dy = -r, r do
          local dx = math.floor(math.sqrt(r * r - dy * dy))
          bb:paintRect(cx - dx, cy + dy, dx * 2 + 1, 1, color)
        end
      end,
    }

    self.ui.view:registerViewModule("rork_recording_dot", indicator)
  end)
  if not ok then
    print("Rork: failed to register reader indicator - " .. tostring(err))
  end
end

function RorkPlugin:_refresh_indicator()
  UIManager:nextTick(function()
    UIManager:setDirty("all", "full")
  end)
end

function RorkPlugin:onRorkToggleReading()
  self:toggle_reading()
  return true
end

function RorkPlugin:toggle_reading()
  local session = self:get_session_state()
  if session.active then
    self:end_session()
  else
    self:start_session()
  end
end

function RorkPlugin:get_current_book_title()
  if not self.ui then return nil, "no ui" end

  local ok, title = pcall(function()
    if self.ui.doc_props then
      return self.ui.doc_props.display_title or self.ui.doc_props.title
    end
    return nil
  end)
  if ok and title and title ~= "" then return title end

  if self.ui.document then
    local ok2, doc_title = pcall(self.ui.document.getTitle, self.ui.document)
    if ok2 and doc_title and doc_title ~= "" then return doc_title end
  end

  return nil, "no title found"
end

function RorkPlugin:get_current_page()
  if self.ui and self.ui.view then
    local ok, page = pcall(self.ui.getCurrentPage, self.ui)
    if ok then return page end
  end
  return nil
end

function RorkPlugin:get_total_pages()
  if self.ui and self.ui.document then
    if self.ui.document.info and self.ui.document.info.has_pages then
      local ok, count = pcall(self.ui.paging.getLastPage, self.ui.paging)
      if ok then return count end
    else
      local ok, count = pcall(self.ui.document.getPageCount, self.ui.document)
      if ok then return count end
    end
  end
  return nil
end

function RorkPlugin:http_client()
  return {
    request = function(_, method, url, headers, body)
      local http = require("socket.http")
      local ltn12 = require("ltn12")
      http.TIMEOUT = 30
      headers = headers or {}
      headers["Connection"] = "close"
      local response_body = {}
      local result, response_code, response_headers = http.request{
        url = url,
        method = method,
        headers = headers,
        source = body and ltn12.source.string(body) or nil,
        sink = ltn12.sink.table(response_body),
      }
      if result == 1 then
        return response_code or 200, table.concat(response_body), response_headers
      else
        return 0, response_code or "connection failed"
      end
    end,
  }
end

function RorkPlugin:settings()
  local dkjson = require("dkjson")
  local settings = {}

  local function load()
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok then return end
    local path = DataStorage:getDataDir() .. "/rork_settings.json"
    local f = io.open(path, "r")
    if f then
      local content = f:read("*all")
      f:close()
      if content and #content > 0 then
        local ok, parsed = pcall(dkjson.decode, content)
        if ok and parsed then settings = parsed end
      end
    end
  end

  local function save()
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok then return end
    local path = DataStorage:getDataDir() .. "/rork_settings.json"
    local f, err = io.open(path, "w")
    if f then
      f:write(dkjson.encode(settings, { indent = false }))
      f:close()
    end
  end

  load()

  return {
    data = settings,
    readSetting = function(_, key) return settings[key] end,
    saveSetting = function(_, key, value)
      settings[key] = value
      save()
    end,
    clearSetting = function(_, key)
      settings[key] = nil
      save()
    end,
    flush = function()
      save()
    end,
  }
end

function RorkPlugin:addToMainMenu(menu_items)
  menu_items.rork = {
    text = "Rork",
    sub_item_table_func = function()
      return self.rork_ui:build_menu()
    end,
  }
end

function RorkPlugin:get_session_state()
  local title = self.settings:readSetting("rork_session_book_title")
  local start_page = self.settings:readSetting("rork_session_start_page")
  local start_time = self.settings:readSetting("rork_session_start_time")
  return {
    active = title ~= nil and start_page ~= nil and start_time ~= nil,
    book_title = title or "",
  }
end

function RorkPlugin:start_session()
  if NetworkMgr:willRerunWhenOnline(function() self:start_session() end) then
    return
  end

  local token = self:ensure_authenticated()
  if not token then
    self.rork_ui:show_notification("Rork: Login required")
    return
  end

  local book_title, err = self:get_current_book_title()
  if err then
    self.rork_ui:show_notification("Rork: " .. err)
    return
  end
  if not book_title then
    self.rork_ui:show_notification("Rork: No book open")
    return
  end

  local book_isbn = nil
  if self.ui and self.ui.doc_props then
    if self.ui.doc_props.isbn and self.ui.doc_props.isbn ~= "" then
      book_isbn = self.ui.doc_props.isbn
    elseif self.ui.doc_props.identifier and self.ui.doc_props.identifier ~= "" then
      local id_lower = self.ui.doc_props.identifier:lower()
      local _, _, extracted = id_lower:find("isbn:(.+)")
      book_isbn = extracted or self.ui.doc_props.identifier
    end
  end

  local page = self:get_current_page()
  if not page then
    self.rork_ui:show_notification("Rork: Can't get current page")
    return
  end

  local ok, snapshot = self.rork_sync:pull_snapshot(token, "14.0")
  if not ok then
    self.rork_ui:show_notification("Rork: Sync failed - " .. (snapshot or "no network"))
    return
  end

  local marafon = Sync.find_marafon_for_book(book_title, book_isbn, snapshot)
  if not marafon then
    self.rork_ui:show_notification("Rork: Book not in library")
    return
  end

  self:save_session_state(marafon, book_title, page, snapshot)
end

function RorkPlugin:save_session_state(marafon, book_title, page, snapshot)
  self.settings:saveSetting("rork_session_book_title", book_title)
  self.settings:saveSetting("rork_session_start_page", page)
  self.settings:saveSetting("rork_session_start_time", os.time())
  self.settings:saveSetting("rork_session_marafon_uid", marafon.uid)
  self.settings:saveSetting("rork_session_book_uid", marafon.book_uid)
  self.settings:saveSetting("rork_session_marafon_data", marafon)
  self.settings:saveSetting("rork_session_track", marafon.track)
  self.settings:saveSetting("rork_session_pages_total_rork", tonumber(marafon.pages_total) or 0)
  self.settings:saveSetting("rork_last_sync_timestamp", snapshot.serverTime)

  local koreader_total = self:get_total_pages()
  self.settings:saveSetting("rork_session_total_pages", koreader_total)

  self.rork_ui:show_notification("Rork: Reading started")
  self:_refresh_indicator()
end

function RorkPlugin:ensure_authenticated()
  local token = self.rork_auth:get_token()
  if token then return token end

  local ok, result = self.rork_auth:reauthenticate()
  if ok then
    return result.token
  end
  return nil
end

function RorkPlugin:end_session()
  if NetworkMgr:willRerunWhenOnline(function() self:end_session() end) then
    return
  end

  local token = self:ensure_authenticated()
  if not token then
    self.rork_ui:show_notification("Rork: Login required")
    return
  end

  local start_page = self.settings:readSetting("rork_session_start_page")
  local start_time = self.settings:readSetting("rork_session_start_time")
  local marafon_uid = self.settings:readSetting("rork_session_marafon_uid")
  local book_uid = self.settings:readSetting("rork_session_book_uid")
  local marafon = self.settings:readSetting("rork_session_marafon_data")
  start_page = tonumber(start_page)
  start_time = tonumber(start_time)
  if not start_page or not start_time or not marafon_uid then
    self.rork_ui:show_notification("Rork: No active session")
    return
  end

  local current_page = self:get_current_page()
  if not current_page then
    self.rork_ui:show_notification("Rork: Can't get current page")
    return
  end

  local track = self.settings:readSetting("rork_session_track") or "0"
  local total_pages = self.settings:readSetting("rork_session_total_pages")
  local pages_total_rork = self.settings:readSetting("rork_session_pages_total_rork") or 0
  local function to_rork_value(val)
    if track == "1" and total_pages and total_pages > 0 then
      return math.max(1, math.floor((val / total_pages) * 100))
    end
    if track == "0" and total_pages and total_pages > 0 and pages_total_rork > 0 then
      return math.max(1, math.floor((val / total_pages) * pages_total_rork))
    end
    return val
  end

  local rork_start = to_rork_value(tonumber(start_page))
  local rork_end = to_rork_value(current_page)

  local progress = Sync.create_progress_record(
    marafon_uid, book_uid, "koreader",
    rork_start, rork_end,
    tonumber(start_time), os.time()
  )

  local pending = {}
  local change = Sync.create_change("create", "progress", progress, progress.uid)
  Sync.queue_change(pending, change)

  if marafon and marafon.status ~= "3" and start_time and type(start_time) == "number" then
    local elapsed_ms = (os.time() - start_time) * 1000
    if not elapsed_ms or elapsed_ms < 0 then elapsed_ms = 0 end
    local marafon_time_spent = tonumber(marafon.time_spent) or 0
    local marafon_update = {
      uid = marafon_uid,
      progress = rork_end,
      status = "2",
      time_spent = elapsed_ms + marafon_time_spent,
    }
    local marafon_change = Sync.create_change("update", "marafon", marafon_update, marafon_uid)
    Sync.queue_change(pending, marafon_change)
  end

  local last_sync = self.settings:readSetting("rork_last_sync_timestamp") or 0
  local ok, resp = self.rork_sync:push_tick(token, pending, last_sync, "14.0", "android")
  if ok then
    self.settings:saveSetting("rork_last_sync_timestamp", resp.serverTime)
  end

  self.settings:clearSetting("rork_session_start_page")
  self.settings:clearSetting("rork_session_start_time")
  self.settings:clearSetting("rork_session_book_title")
  self.settings:clearSetting("rork_session_marafon_uid")
  self.settings:clearSetting("rork_session_book_uid")
  self.settings:clearSetting("rork_session_marafon_data")
  self.settings:clearSetting("rork_session_track")
  self.settings:clearSetting("rork_session_total_pages")
  self.settings:clearSetting("rork_session_pages_total_rork")

  if ok then
    self.rork_ui:show_notification("Rork: Reading synced")
  else
    self.settings:saveSetting("rork_pending_changes", pending)
    self.rork_ui:show_notification("Rork: Sync failed, will retry")
  end
  self:_refresh_indicator()
end

return RorkPlugin