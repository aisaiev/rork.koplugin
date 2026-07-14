---@diagnostic disable: undefined-field -- busted replaces assert with a table of matchers
local helper = require("spec_helper")
local dkjson = require("dkjson")

describe("Sync module", function()
  local sync

  before_each(function()
    package.loaded["sync"] = nil
    sync = require("sync")
  end)

  describe("create()", function()
    it("creates a sync instance with http_client and settings", function()
      local http = helper.make_mock_http()
      local settings = helper.make_mock_settings()
      local instance = sync.create(http, settings)
      assert.are_not_nil(instance)
      assert.are_equal(instance.http_client, http)
      assert.are_equal(instance.settings, settings)
    end)
  end)

  describe("create_change()", function()
    it("creates a change record for a new progress entry", function()
      local change = sync.create_change("create", "progress", {
        marafon_uid = "marafon-1",
        page_start = "1",
        page_end = "50",
        completed = "1",
      }, "progress-new-uid")
      assert.are_equal(change.action, "create")
      assert.are_equal(change.table, "progress")
      assert.are_equal(change.pointerUid, "progress-new-uid")
      assert.are_not_nil(change.uid)
      assert.are_not_nil(change.data)
      assert.are_equal(change.sync, false)
    end)

    it("creates an update change record for marafon", function()
      local change = sync.create_change("update", "marafon", {
        uid = "marafon-1",
        progress = "180",
        status = "3",
      }, "marafon-1")
      assert.are_equal(change.action, "update")
      assert.are_equal(change.table, "marafon")
      assert.are_equal(change.pointerUid, "marafon-1")
    end)

    it("serializes data to JSON string", function()
      local change = sync.create_change("create", "progress", {
        marafon_uid = "marafon-1",
        page_start = "1",
      }, "p-1")
      local parsed = dkjson.decode(change.data)
      assert.are_equal(parsed.marafon_uid, "marafon-1")
      assert.are_equal(parsed.page_start, "1")
    end)
  end)

  describe("pull_snapshot()", function()
    it("sends GET request to snapshot endpoint", function()
      local fixture = helper.parse_fixture_json("snapshot_response.json")
      local http = helper.make_mock_http({
        {
          match = function(m, url) return m == "GET" and url:match("/rork/sync/snapshot") end,
          status = 200,
          body = dkjson.encode(fixture),
        }
      })
      local settings = helper.make_mock_settings()
      local instance = sync.create(http, settings)

      local _, result = instance:pull_snapshot("test-token", "14.0")
      assert.are_equal(result.status, "success")
      assert.are_equal(#result.data.books, 2)
      assert.are_equal(#result.data.marafon, 2)
      assert.are_equal(#result.data.progress, 1)

      assert.are_equal(http.history[1].method, "GET")
      assert.are_equal(http.history[1].url, "https://api.researcher.cloud/rork/sync/snapshot?uiVersion=14.0")
      assert.are_equal(http.history[1].headers["Authorization"], "Bearer test-token")
    end)

    it("returns error on snapshot failure", function()
      local http = helper.make_mock_http({
        {
          match = function(m, url) return true end,
          status = 403,
          body = '{"status":"error","errorCode":"1"}',
        }
      })
      local settings = helper.make_mock_settings()
      local instance = sync.create(http, settings)

      local ok, err = instance:pull_snapshot("bad-token", "14.0")
      assert.is_nil(ok)
      assert.are_not_nil(err)
    end)
  end)

  describe("push_tick()", function()
    it("sends POST to tick endpoint with changes", function()
      local fixture = helper.parse_fixture_json("tick_response.json")
      local http = helper.make_mock_http({
        {
          match = function(m, url) return m == "POST" and url:match("/rork/sync/tick") end,
          status = 200,
          body = dkjson.encode(fixture),
        }
      })
      local settings = helper.make_mock_settings()
      local instance = sync.create(http, settings)

      local changes = {
        sync.create_change("create", "progress", {
          marafon_uid = "marafon-1",
          page_start = "46",
          page_end = "90",
          completed = "1",
        }, "p-2"),
      }

      local _, result = instance:push_tick("test-token", changes, 1705480000, "14.0", "android")

      assert.are_equal(result.status, "success")
      assert.are_equal(#result.applyChanges, 1)
      assert.are_equal(#result.cleanupChanges, 2)

      assert.are_equal(http.history[1].method, "POST")
      assert.matches("uiVersion=14%.0", http.history[1].url)
      assert.matches("platform=android", http.history[1].url)
      assert.matches("cb=", http.history[1].url)
      assert.are_equal(http.history[1].headers["Authorization"], "Bearer test-token")

      local sent_body = dkjson.decode(http.history[1].body)
      assert.are_equal(#sent_body.localChanges, 1)
      assert.are_equal(sent_body.lastSyncSuccessTimestamp, 1705480000)
    end)

    it("handles empty changes list", function()
      local fixture = helper.parse_fixture_json("tick_response.json")
      local http = helper.make_mock_http({
        {
          match = function(m, url) return m == "POST" and url:match("/rork/sync/tick") end,
          status = 200,
          body = dkjson.encode(fixture),
        }
      })
      local settings = helper.make_mock_settings()
      local instance = sync.create(http, settings)

      local _, result = instance:push_tick("test-token", {}, nil, "14.0", "android")
      assert.are_equal(result.status, "success")
    end)
  end)

  describe("apply_changes()", function()
    it("creates records from applyChanges create actions", function()
      local local_state = { books = {}, marafon = {}, progress = {} }
      local apply_changes = {
        {
          action = "create",
          table = "marafon",
          pointer_uid = "marafon-new",
          data = dkjson.encode({ uid = "marafon-new", book_uid = "book-3", status = "0" }),
        }
      }

      sync.apply_changes(local_state, apply_changes)
      assert.are_equal(#local_state.marafon, 1)
      assert.are_equal(local_state.marafon[1].uid, "marafon-new")
      assert.are_equal(local_state.marafon[1].status, "0")
    end)

    it("updates records from applyChanges update actions", function()
      local local_state = {
        marafon = {
          { uid = "marafon-1", status = "2", progress = "45" },
        }
      }
      local apply_changes = {
        {
          action = "update",
          table = "marafon",
          pointer_uid = "marafon-1",
          data = dkjson.encode({ uid = "marafon-1", status = "3", progress = "180" }),
        }
      }

      sync.apply_changes(local_state, apply_changes)
      assert.are_equal(#local_state.marafon, 1)
      assert.are_equal(local_state.marafon[1].status, "3")
      assert.are_equal(local_state.marafon[1].progress, "180")
    end)

    it("removes records from applyChanges remove actions", function()
      local local_state = {
        progress = {
          { uid = "progress-1", marafon_uid = "marafon-1" },
          { uid = "progress-2", marafon_uid = "marafon-1" },
        }
      }
      local apply_changes = {
        {
          action = "remove",
          table = "progress",
          pointer_uid = "progress-1",
        }
      }

      sync.apply_changes(local_state, apply_changes)
      assert.are_equal(#local_state.progress, 1)
      assert.are_equal(local_state.progress[1].uid, "progress-2")
    end)

    it("ignores unknown tables gracefully", function()
      local local_state = { books = {} }
      local apply_changes = {
        {
          action = "create",
          table = "nonexistent",
          pointer_uid = "nope",
          data = "{}",
        }
      }

      sync.apply_changes(local_state, apply_changes)
    end)
  end)

  describe("process_cleanup()", function()
    it("removes acknowledged changes from pending queue", function()
      local pending = {
        { uid = "change-1", action = "create", table = "progress" },
        { uid = "change-2", action = "update", table = "marafon" },
        { uid = "change-3", action = "create", table = "progress" },
      }
      local cleanup = { "change-1", "change-3" }

      local remaining = sync.process_cleanup(pending, cleanup)
      assert.are_equal(#remaining, 1)
      assert.are_equal(remaining[1].uid, "change-2")
    end)

    it("returns all pending when cleanup list is empty", function()
      local pending = {
        { uid = "change-1" },
        { uid = "change-2" },
      }
      local remaining = sync.process_cleanup(pending, {})
      assert.are_equal(#remaining, 2)
    end)
  end)

  describe("queue_change()", function()
    it("adds a change to the pending queue", function()
      local pending = {}
      local change = sync.create_change("create", "progress", {
        marafon_uid = "marafon-1",
        page_start = "1",
      }, "progress-1")

      sync.queue_change(pending, change)
      assert.are_equal(#pending, 1)
      assert.are_equal(pending[1].uid, change.uid)
    end)

    it("appends to existing pending queue", function()
      local pending = { { uid = "existing-1" } }
      local change = sync.create_change("update", "marafon", {}, "marafon-1")

      sync.queue_change(pending, change)
      assert.are_equal(#pending, 2)
    end)
  end)

  describe("build_marafon_lookup()", function()
    it("builds a book_uid to marafon map from snapshot data", function()
      local marafon_data = {
        { uid = "marafon-1", book_uid = "book-1", status = "2" },
        { uid = "marafon-2", book_uid = "book-2", status = "1" },
      }

      local lookup = sync.build_marafon_lookup(marafon_data)
      assert.are_equal(lookup["book-1"].uid, "marafon-1")
      assert.are_equal(lookup["book-2"].uid, "marafon-2")
      assert.is_nil(lookup["nonexistent"])
    end)
  end)

  describe("find_marafon_for_book()", function()
    it("matches by exact title", function()
      local snapshot = { data = {
        books = { { uid = "b1", title = "The Great Gatsby", isbn_u = "9780743273565" } },
        marafon = { { uid = "m1", book_uid = "b1", status = "2" } },
      }}
      local marafon = sync.find_marafon_for_book("The Great Gatsby", nil, snapshot)
      assert.are_equal(marafon.uid, "m1")
    end)

    it("matches by case-insensitive title", function()
      local snapshot = { data = {
        books = { { uid = "b1", title = "The Great Gatsby" } },
        marafon = { { uid = "m1", book_uid = "b1" } },
      }}
      local marafon = sync.find_marafon_for_book("the great gatsby", nil, snapshot)
      assert.are_equal(marafon.uid, "m1")
    end)

    it("matches by substring (author-prefixed title)", function()
      local snapshot = { data = {
        books = { { uid = "b1", title = "Моссад. Найвидатніші операції" } },
        marafon = { { uid = "m1", book_uid = "b1" } },
      }}
      local marafon = sync.find_marafon_for_book("Nissim Mishal - Моссад. Найвидатніші операції", nil, snapshot)
      assert.are_equal(marafon.uid, "m1")
    end)

    it("matches by ISBN", function()
      local snapshot = { data = {
        books = { { uid = "b1", title = "Some Book", isbn_u = "978-0-7475-3274-3" } },
        marafon = { { uid = "m1", book_uid = "b1" } },
      }}
      local marafon = sync.find_marafon_for_book("Some Book", "9780747532743", snapshot)
      assert.are_equal(marafon.uid, "m1")
    end)

    it("prefers ISBN over title when available", function()
      local snapshot = { data = {
        books = {
          { uid = "b1", title = "Wrong Book", isbn_u = "9780451524935" },
          { uid = "b2", title = "The Great Gatsby", isbn_u = "9780743273565" },
        },
        marafon = { { uid = "m1", book_uid = "b1" }, { uid = "m2", book_uid = "b2" } },
      }}
      local marafon = sync.find_marafon_for_book("The Great Gatsby", "9780451524935", snapshot)
      assert.are_equal(marafon.uid, "m1")
    end)

    it("returns nil when no match found", function()
      local snapshot = { data = {
        books = { { uid = "b1", title = "The Great Gatsby" } },
        marafon = { { uid = "m1", book_uid = "b1" } },
      }}
      local marafon = sync.find_marafon_for_book("Unknown Book", nil, snapshot)
      assert.is_nil(marafon)
    end)

    it("returns nil for nil snapshot", function()
      assert.is_nil(sync.find_marafon_for_book("title", nil))
    end)
  end)

  describe("create_progress_record()", function()
    it("creates a progress record from KOReader reading data", function()
      local record = sync.create_progress_record(
        "marafon-1",
        "book-1",
        "koreader",
        1, 50,
        1705392000, 1705399200
      )

      assert.are_equal(record.marafon_uid, "marafon-1")
      assert.are_equal(record.book_id, "book-1")
      assert.are_equal(record.platform, "koreader")
      assert.are_equal(record.page_start, "1")
      assert.are_equal(record.page_end, "50")
      assert.are_equal(record.completed, 1)
      assert.are_not_nil(record.uid)
    end)

    it("generates a UUID for the record", function()
      local r1 = sync.create_progress_record("m-1", "b-1", "koreader", 1, 10, 100, 200)
      local r2 = sync.create_progress_record("m-1", "b-1", "koreader", 1, 10, 100, 200)

      assert.are_not_equal(r1.uid, r2.uid)
    end)
  end)

  describe("generate_uuid()", function()
    it("generates a UUID v4-like string", function()
      local uuid = sync.generate_uuid()
      assert.are_equal(#uuid, 36)
      assert.matches("^[%x]+%-[%x]+%-4[%x]+%-[89ab][%x]+%-[%x]+$", uuid)
    end)

    it("generates unique values on each call", function()
      local u1 = sync.generate_uuid()
      local u2 = sync.generate_uuid()
      assert.are_not_equal(u1, u2)
    end)
  end)
end)
