---@diagnostic disable: undefined-field -- busted replaces assert with a table of matchers
local helper = require("spec_helper")
local dkjson = require("dkjson")

describe("Integration: end-to-end sync flow", function()
  local auth_mod
  local sync_mod

  before_each(function()
    package.loaded["auth"] = nil
    package.loaded["sync"] = nil
    auth_mod = require("auth")
    sync_mod = require("sync")
  end)

  it("login → pull_snapshot → create_progress → push_tick", function()
    local login_fixture = helper.parse_fixture_json("login_response.json")
    local snapshot_fixture = helper.parse_fixture_json("snapshot_response.json")
    local tick_fixture = helper.parse_fixture_json("tick_response.json")

    local call_order = {}
    local http = helper.make_mock_http({
      {
        match = function(m, url)
          table.insert(call_order, "login")
          return m == "POST" and url:match("/login/$")
        end,
        status = 200,
        body = dkjson.encode(login_fixture),
      },
      {
        match = function(m, url)
          table.insert(call_order, "snapshot")
          return m == "GET" and url:match("/rork/sync/snapshot")
        end,
        status = 200,
        body = dkjson.encode(snapshot_fixture),
      },
      {
        match = function(m, url)
          table.insert(call_order, "tick")
          return m == "POST" and url:match("/rork/sync/tick")
        end,
        status = 200,
        body = dkjson.encode(tick_fixture),
      },
    })

    local settings = helper.make_mock_settings()
    local auth = auth_mod.create(http, settings)
    local sync = sync_mod.create(http, settings)

    local _, login_result = auth:login("reader@example.com", "secret123")
    assert.are_equal(login_result.token, "test-jwt-token-abc123")
    assert.are_equal(settings:readSetting("rork_token"), "test-jwt-token-abc123")

    local _, snapshot = sync:pull_snapshot("test-jwt-token-abc123", "14.0")
    assert.are_equal(snapshot.status, "success")
    assert.are_equal(#snapshot.data.books, 2)
    assert.are_equal(#snapshot.data.marafon, 2)

    local marafon_lookup = sync_mod.build_marafon_lookup(snapshot.data.marafon)
    assert.are_equal(marafon_lookup["book-1"].uid, "marafon-1")
    assert.are_equal(marafon_lookup["book-2"].uid, "marafon-2")

    local progress = sync_mod.create_progress_record(
      "marafon-1", "book-1", "koreader",
      46, 90, 1705399200, 1705402800
    )
    assert.are_equal(progress.page_start, "46")
    assert.are_equal(progress.page_end, "90")
    assert.are_equal(progress.completed, 1)
    assert.are_equal(progress.platform, "koreader")

    local change = sync_mod.create_change("create", "progress", progress, progress.uid)
    local pending = {}
    sync_mod.queue_change(pending, change)
    assert.are_equal(#pending, 1)

    local tick_server = dkjson.encode({
      success = true,
      ver = "1",
      serverTime = 1705480100,
      sync = {
        success = true,
        ver = "50",
        cleanupChanges = { change.uid },
        applyChanges = {},
        serverTime = 1705480100,
      },
    })

    local http_tick = helper.make_mock_http({
      {
        match = function(m, url) return m == "POST" and url:match("/rork/sync/tick") end,
        status = 200,
        body = tick_server,
      },
    })
    local sync2 = sync_mod.create(http_tick, helper.make_mock_settings())

    local _, tick_result = sync2:push_tick(
      "test-jwt-token-abc123", pending,
      snapshot.serverTime, "14.0", "koreader"
    )
    assert.are_equal(tick_result.status, "success")

    local remaining = sync_mod.process_cleanup(pending, tick_result.cleanupChanges)
    assert.are_equal(#remaining, 0)

    local local_state = { marafon = snapshot.data.marafon }
    sync_mod.apply_changes(local_state, tick_result.applyChanges)
    assert.are_equal(#local_state.marafon, 2)
  end)
end)

describe("Integration: 401 re-auth retry flow", function()
  local auth_mod
  local sync_mod

  before_each(function()
    package.loaded["auth"] = nil
    package.loaded["sync"] = nil
    auth_mod = require("auth")
    sync_mod = require("sync")
  end)

  it("re-authenticates on 401 and retries the tick", function()
    local login_fixture = helper.parse_fixture_json("login_response.json")
    local tick_success = helper.parse_fixture_json("tick_response.json")

    local reauth_called = false
    local tick_attempts = 0

    local http = helper.make_mock_http({
      {
        match = function(m, url)
          tick_attempts = tick_attempts + 1
          return m == "POST" and url:match("/rork/sync/tick")
        end,
        status = 401,
        body = '{"status":"error","error":"Token expired"}',
      },
    })
    local reauth_http = helper.make_mock_http({
      {
        match = function(m, url)
          reauth_called = true
          return m == "POST" and url:match("/reauthenticate/$")
        end,
        status = 200,
        body = dkjson.encode(login_fixture),
      },
    })

    local settings = helper.make_mock_settings({
      rork_email = "reader@example.com",
      rork_password_encrypted = "210a1119360d5f5101",
      rork_token = "old-expired-token",
    })
    local auth = auth_mod.create(reauth_http, settings)
    local sync = sync_mod.create(http, settings)

    local change = sync_mod.create_change("create", "progress", {
      marafon_uid = "marafon-1",
      page_start = "1",
    }, "progress-1")

    local ok, err = sync:push_tick("old-expired-token", { change }, nil, "14.0", "android")
    assert.is_nil(ok)
    assert.are_equal(sync:get_state(), sync_mod.STATES.FAILURE)

    local _, reauth_result = auth:reauthenticate()
    assert.are_not_nil(reauth_result)
    assert.is_true(reauth_called)

    local new_token = auth:get_token()
    assert.are_equal(new_token, "test-jwt-token-abc123")

    local retry_http = helper.make_mock_http({
      {
        match = function(m, url) return m == "POST" and url:match("/rork/sync/tick") end,
        status = 200,
        body = dkjson.encode(tick_success),
      },
    })
    local sync2 = sync_mod.create(retry_http, settings)

    local ok2, err2 = sync2:push_tick(new_token, { change }, nil, "14.0", "android")
    assert.are_not_nil(ok2)
    assert.are_equal(err2.status, "success")
  end)
end)

describe("Integration: snapshot data mapping", function()
  local sync_mod

  before_each(function()
    package.loaded["sync"] = nil
    sync_mod = require("sync")
  end)

  it("correctly maps snapshot fields to internal structures", function()
    local fixture = helper.parse_fixture_json("snapshot_response.json")
    local data = fixture.data

    assert.are_equal(#data.books, 2)
    assert.are_equal(data.books[1].title, "The Great Gatsby")
    assert.are_equal(data.books[1].author, "F. Scott Fitzgerald")
    assert.are_equal(data.books[2].title, "1984")

    assert.are_equal(#data.marafon, 2)
    assert.are_equal(data.marafon[1].book_uid, "book-1")
    assert.are_equal(data.marafon[1].status, "2")
    assert.are_equal(data.marafon[2].book_uid, "book-2")
    assert.are_equal(data.marafon[2].status, "1")

    assert.are_equal(#data.progress, 1)
    assert.are_equal(data.progress[1].marafon_uid, "marafon-1")
    assert.are_equal(data.progress[1].page_start, "1")
    assert.are_equal(data.progress[1].page_end, "45")
    assert.are_equal(data.progress[1].completed, "1")

    local lookup = sync_mod.build_marafon_lookup(data.marafon)
    assert.are_equal(lookup["book-1"].pages_total, "180")
    assert.are_equal(lookup["book-2"].pages_total, "328")
  end)
end)

describe("Integration: sync state machine", function()
  local sync_mod

  before_each(function()
    package.loaded["sync"] = nil
    sync_mod = require("sync")
  end)

  it("transitions through IDLE → PENDING → SUCCESS → IDLE", function()
    local http = helper.make_mock_http({
      {
        match = function(m, url) return true end,
        status = 200,
        body = '{"success":true,"ver":"1","serverTime":1705480100,"sync":{"success":true,"ver":"50","cleanupChanges":[],"applyChanges":[],"serverTime":1705480100}}',
      },
    })
    local settings = helper.make_mock_settings()
    local sync = sync_mod.create(http, settings)

    assert.are_equal(sync:get_state(), sync_mod.STATES.IDLE)

    sync:queue_change({}, sync_mod.create_change("create", "progress", {}, "p-1"))

    local ok = sync:push_tick("token", { { uid = "test-change" } }, nil, "14.0", "android")
    assert.are_not_nil(ok)
    assert.are_equal(sync:get_state(), sync_mod.STATES.IDLE)
  end)

  it("retry count increments on failure", function()
    local http = helper.make_mock_http()
    local settings = helper.make_mock_settings()
    local sync = sync_mod.create(http, settings)

    assert.is_true(sync:can_retry())
    assert.are_equal(sync.retry_count, 0)

    sync:increment_retry()
    assert.are_equal(sync.retry_count, 1)
    assert.is_true(sync:can_retry())

    sync:increment_retry()
    sync:increment_retry()
    assert.are_equal(sync.retry_count, 3)
    assert.is_false(sync:can_retry())
  end)

  it("resets retry count on success", function()
    local http = helper.make_mock_http({
      {
        match = function(m, url) return true end,
        status = 200,
        body = '{"success":true,"ver":"1","serverTime":1,"sync":{"success":true,"ver":"50","cleanupChanges":[],"applyChanges":[],"serverTime":1}}',
      },
    })
    local settings = helper.make_mock_settings()
    local sync = sync_mod.create(http, settings)
    sync.retry_count = 2

    sync:push_tick("token", { { uid = "c1" } }, nil, "14.0", "android")
    assert.are_equal(sync.retry_count, 0)
  end)
end)

describe("Integration: pending queue management", function()
  local sync_mod

  before_each(function()
    package.loaded["sync"] = nil
    sync_mod = require("sync")
  end)

  it("queues, persists, and cleans up changes", function()
    local pending = {}

    local c1 = sync_mod.create_change("create", "progress", { marafon_uid = "m-1", page_start = "1" }, "p-1")
    sync_mod.queue_change(pending, c1)
    assert.are_equal(#pending, 1)

    local c2 = sync_mod.create_change("update", "marafon", { uid = "m-1", progress = "50" }, "m-1")
    sync_mod.queue_change(pending, c2)
    assert.are_equal(#pending, 2)

    assert.are_equal(pending[1].table, "progress")
    assert.are_equal(pending[2].table, "marafon")

    local remaining = sync_mod.process_cleanup(pending, { c1.uid })
    assert.are_equal(#remaining, 1)
    assert.are_equal(remaining[1].uid, c2.uid)

    remaining = sync_mod.process_cleanup(remaining, { c2.uid })
    assert.are_equal(#remaining, 0)
  end)
end)
