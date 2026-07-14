local InfoMessage = require("ui/widget/infomessage")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local ok_confirm, ConfirmBox = pcall(require, "ui/widget/confirmbox")

local UI = {}
UI.__index = UI

function UI.create(auth_module, sync_module, settings)
  local self = setmetatable({
    auth = auth_module,
    sync = sync_module,
    settings = settings,
  }, UI)
  return self
end

function UI:build_menu()
  local items = {}

  local email = self.auth:get_email() or "Not logged in"
  table.insert(items, {
    text = "Account: " .. email,
    enabled = false,
  })

  local is_auth = self.auth:is_authenticated()

  if is_auth and self.on_get_session_state then
    local session = self.on_get_session_state()
    if session.active then
      table.insert(items, {
        text = "End Reading",
        enabled = true,
        callback = function()
          if self.on_end_session then
            self.on_end_session()
          end
        end,
      })
    else
      table.insert(items, {
        text = "Start Reading",
        enabled = true,
        callback = function()
          if self.on_start_session then
            self.on_start_session()
          end
        end,
      })
    end
  end

  table.insert(items, {
    text = is_auth and "Logout" or "Login",
    callback = function()
      if is_auth then
        self:confirm_disconnect()
      else
        self:show_login()
      end
    end,
  })

  table.insert(items, {
    text = "Settings",
    sub_item_table = {
      {
        text = "Show recording dot",
        checked_func = function()
          return self.settings:readSetting("rork_show_recording_dot") ~= false
        end,
        callback = function()
          local current = self.settings:readSetting("rork_show_recording_dot")
          self.settings:saveSetting("rork_show_recording_dot", current == false)
        end,
      },
    },
  })

  return items
end

function UI:show_notification(message)
  UIManager:show(InfoMessage:new{ text = message, timeout = 2 })
end

function UI:show_login()
  if NetworkMgr:willRerunWhenOnline(function() self:show_login() end) then
    return
  end

  local dialog
  dialog = MultiInputDialog:new{
    title = "Rork Login",
    fields = {
      {
        description = "Email",
        text = "",
        hint = "email@example.com",
      },
      {
        description = "Password",
        text = "",
        text_type = "password",
      },
    },
    buttons = {
      {
        {
          text = "Cancel",
          id = "close",
          callback = function()
            UIManager:close(dialog)
          end,
        },
        {
          text = "Login",
          callback = function()
            local fields = dialog:getFields()
            local email = fields[1]
            local password = fields[2]
            local ok, err = self.auth:login(email, password)
            if ok then
              UIManager:close(dialog)
              self:show_notification("Rork: Logged in")
            else
              self:show_notification("Rork: Login failed")
            end
          end,
        },
      },
    },
  }
  UIManager:show(dialog)
  dialog:onShowKeyboard()
end

function UI:confirm_disconnect()
  if ok_confirm and ConfirmBox then
    UIManager:show(ConfirmBox:new{
      text = "You will need to log in again to sync.",
      ok_text = "Logout",
      ok_callback = function()
        self:clear_session()
        if self.on_menu_refresh then self.on_menu_refresh() end
      end,
    })
  else
    self:clear_session()
    self:show_notification("Rork: Logged out")
  end
end

function UI:clear_session()
  self.auth:clear()
  self.settings:clearSetting("rork_session_start_page")
  self.settings:clearSetting("rork_session_start_time")
  self.settings:clearSetting("rork_session_book_title")
  self.settings:clearSetting("rork_session_marafon_uid")
  self.settings:clearSetting("rork_session_book_uid")
  self.settings:clearSetting("rork_session_marafon_data")
  self.settings:clearSetting("rork_session_track")
  self.settings:clearSetting("rork_session_total_pages")
  self.settings:clearSetting("rork_session_pages_total_rork")
end

function UI:set_on_start_session(callback)
  self.on_start_session = callback
end

function UI:set_on_end_session(callback)
  self.on_end_session = callback
end

function UI:set_on_get_session_state(callback)
  self.on_get_session_state = callback
end

function UI:set_on_menu_refresh(callback)
  self.on_menu_refresh = callback
end

return UI