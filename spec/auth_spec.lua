---@diagnostic disable: undefined-field -- busted replaces assert with a table of matchers
local helper = require("spec_helper")
local dkjson = require("dkjson")

describe("Auth module", function()
  local auth

  before_each(function()
    package.loaded["auth"] = nil
    auth = require("auth")
  end)

  describe("create()", function()
    it("creates an auth instance with http_client and settings", function()
      local http = helper.make_mock_http()
      local settings = helper.make_mock_settings()
      local instance = auth.create(http, settings)
      assert.are_not_nil(instance)
      assert.are_equal(instance.http_client, http)
      assert.are_equal(instance.settings, settings)
    end)
  end)

  describe("login()", function()
    it("sends POST to /login/ with email and password", function()
      local fixture = helper.parse_fixture_json("login_response.json")
      local http = helper.make_mock_http({
        {
          match = function(m, url)
            return m == "POST" and url:match("/login/$")
          end,
          status = 200,
          body = dkjson.encode(fixture),
          headers = { ["Content-Type"] = "application/json" },
        }
      })
      local settings = helper.make_mock_settings()
      local instance = auth.create(http, settings)

      local _, result = instance:login("reader@example.com", "secret123")
      assert.are_equal(result.token, "test-jwt-token-abc123")
      assert.are_equal(result.email, "reader@example.com")
      assert.are_equal(result.name, "Test Reader")

      assert.are_equal(#http.history, 1)
      assert.are_equal(http.history[1].method, "POST")
      assert.are_equal(http.history[1].url, "https://api.researcher.cloud/login/")

      local sent_body = dkjson.decode(http.history[1].body)
      assert.are_equal(sent_body.email, "reader@example.com")
      assert.are_equal(sent_body.password, "secret123")
    end)

    it("stores token and email in settings on successful login", function()
      local fixture = helper.parse_fixture_json("login_response.json")
      local http = helper.make_mock_http({
        {
          match = function(m, url) return m == "POST" and url:match("/login/$") end,
          status = 200,
          body = dkjson.encode(fixture),
        }
      })
      local settings = helper.make_mock_settings()
      local instance = auth.create(http, settings)

      instance:login("reader@example.com", "secret123")
      assert.are_equal(settings:readSetting("rork_token"), "test-jwt-token-abc123")
      assert.are_equal(settings:readSetting("rork_email"), "reader@example.com")
    end)

    it("returns nil and error message on failed login", function()
      local fixture = helper.parse_fixture_json("login_response_invalid.json")
      local http = helper.make_mock_http({
        {
          match = function(m, url) return m == "POST" and url:match("/login/$") end,
          status = 403,
          body = dkjson.encode(fixture),
        }
      })
      local settings = helper.make_mock_settings()
      local instance = auth.create(http, settings)

      local ok, err = instance:login("bad@example.com", "wrong")
      assert.is_nil(ok)
      assert.are_not_nil(err)
    end)

    it("returns nil on network error", function()
      local http = helper.make_mock_http({
        {
          match = function(m, url) return m == "POST" and url:match("/login/$") end,
          status = 0,
          body = "connection refused",
        }
      })
      local settings = helper.make_mock_settings()
      local instance = auth.create(http, settings)

      local ok, err = instance:login("reader@example.com", "secret123")
      assert.is_nil(ok)
      assert.are_not_nil(err)
    end)
  end)

  describe("reauthenticate()", function()
    it("sends POST to /reauthenticate/ with stored credentials", function()
      local fixture = helper.parse_fixture_json("login_response.json")
      local http = helper.make_mock_http({
        {
          match = function(m, url) return m == "POST" and url:match("/reauthenticate/$") end,
          status = 200,
          body = dkjson.encode(fixture),
        }
      })
      local settings = helper.make_mock_settings({
        rork_email = "reader@example.com",
        rork_password_encrypted = "010a11195f1f5e4056",
      })
      local instance = auth.create(http, settings)

      local _, result = instance:reauthenticate()
      assert.are_equal(result.token, "test-jwt-token-abc123")

      local sent_body = dkjson.decode(http.history[1].body)
      assert.are_equal(sent_body.email, "reader@example.com")
      assert.are_equal(sent_body.password, "secret123")
    end)

    it("returns nil if no stored credentials", function()
      local http = helper.make_mock_http()
      local settings = helper.make_mock_settings({})
      local instance = auth.create(http, settings)

      local ok, err = instance:reauthenticate()
      assert.is_nil(ok)
      assert.are_not_nil(err)
    end)

    it("updates stored token after successful re-auth", function()
      local fixture = helper.parse_fixture_json("login_response.json")
      local http = helper.make_mock_http({
        {
          match = function(m, url) return m == "POST" and url:match("/reauthenticate/$") end,
          status = 200,
          body = dkjson.encode(fixture),
        }
      })
      local settings = helper.make_mock_settings({
        rork_email = "reader@example.com",
        rork_password_encrypted = "010a11195f1f5e4056",
      })
      local instance = auth.create(http, settings)

      instance:reauthenticate()
      assert.are_equal(settings:readSetting("rork_token"), "test-jwt-token-abc123")
    end)
  end)

  describe("get_token()", function()
    it("returns stored token", function()
      local settings = helper.make_mock_settings({ rork_token = "token-456" })
      local http = helper.make_mock_http()
      local instance = auth.create(http, settings)

      assert.are_equal(instance:get_token(), "token-456")
    end)

    it("returns nil when no token stored", function()
      local settings = helper.make_mock_settings({})
      local http = helper.make_mock_http()
      local instance = auth.create(http, settings)

      assert.is_nil(instance:get_token())
    end)
  end)

  describe("clear()", function()
    it("removes all stored credentials", function()
      local settings = helper.make_mock_settings({
        rork_token = "token-123",
        rork_email = "reader@example.com",
        rork_password_encrypted = "obfuscated123",
      })
      local http = helper.make_mock_http()
      local instance = auth.create(http, settings)

      instance:clear()
      assert.is_nil(settings:readSetting("rork_token"))
      assert.is_nil(settings:readSetting("rork_email"))
      assert.is_nil(settings:readSetting("rork_password_encrypted"))
    end)
  end)

  describe("is_authenticated()", function()
    it("returns true when token exists", function()
      local settings = helper.make_mock_settings({ rork_token = "token-789" })
      local http = helper.make_mock_http()
      local instance = auth.create(http, settings)

      assert.is_true(instance:is_authenticated())
    end)

    it("returns false when no token exists", function()
      local settings = helper.make_mock_settings({})
      local http = helper.make_mock_http()
      local instance = auth.create(http, settings)

      assert.is_false(instance:is_authenticated())
    end)
  end)
end)
