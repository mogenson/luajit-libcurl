---@diagnostic disable:redefined-local

local a = require("async")
local curl = require("libcurl")
local loop = require("libuv")

local host = "127.0.0.1"
local next_port = 18800

---@alias Handler fun(head: string, body: string): string, string, string?

---Start a local HTTP server for one test. Returns its URL and a close function.
---respond is a handler returning status, body and extra header lines for each
---request; nil echoes the request body; false never answers.
---@param respond Handler|false|nil
---@return string url
---@return fun() close
local function serve(respond)
    next_port = next_port + 1
    local port = next_port
    local server = assert(loop:tcp())
    assert(not server:bind(host, port))
    local connections = {} ---@type Tcp[]
    assert(not server:listen(128, function()
        local conn = assert(loop:tcp())
        table.insert(connections, conn)
        server:accept(conn)
        local chunks = {} ---@type string[]
        conn:read_start(function(data)
            if not data then return conn:close() end
            table.insert(chunks, data)
            local head, body = table.concat(chunks):match("^(.-)\r\n\r\n(.*)$") ---@type string?, string?
            if not head or not body or respond == false then return end
            local length = tonumber(head:match("[Cc]ontent%-[Ll]ength: (%d+)")) or 0
            if #body < length then return end
            conn:read_stop()
            local status, content, extra = "200 OK", body, nil ---@type string, string, string?
            if respond then status, content, extra = respond(head, body) end
            conn:write(("HTTP/1.1 %s\r\nContent-Length: %d\r\nConnection: close\r\n%s\r\n%s")
                :format(status, #content, extra or "", content), function() conn:close() end)
        end)
    end))
    local function close()
        server:close()
        for _, conn in ipairs(connections) do conn:close() end
    end
    return ("http://%s:%d/"):format(host, port), close
end

describe("libcurl", function()
    it("multi", function()
        local url = "http://httpbin.org/get"
        local fetch = a.wrap(function(url, cb)
            curl.GET(url, cb)
        end)

        local get = a.sync(function(url)
            return a.wait(fetch(url))
        end)

        local main = a.sync(function()
            return a.wait(a.gather({
                get(url),
                get(url),
                get(url),
                get(url),
                get(url),
                get(url),
            }))
        end)

        local responses ---@type string[]
        a.run(main(), function(...)
            responses = { ... }
        end)
        loop:run()

        local expected = string.format('"url": "%s"\n}\n', url)
        assert.are.same(6, #responses)
        for _, resp in ipairs(responses) do
            assert.are.same("string", type(resp))
            assert.are.same(expected, assert(resp):sub(- #expected))
        end
    end)

    it("post", function()
        local url = "http://httpbin.org/post"
        local post = a.wrap(function(url, data, cb)
            curl.POST(url, data, cb)
        end)

        local content = "Hello World"
        local main = a.sync(function()
            return a.wait(post(url, content))
        end)

        local response ---@type string?
        a.run(main(), function(...)
            response = ... ---@type string?
        end)
        loop:run()

        assert.are.same("string", type(response))
        assert.is_not_nil(assert(response):find(content))
    end)
    it("copies POST bodies, so they may be collected before the request is sent", function()
        local url, close = serve()
        local count, size = 10, 2000
        local received, done = {}, 0 ---@type string[], integer
        for i = 1, count do
            local body = ("%04d"):format(i) .. string.rep(string.char(64 + i), size)
            curl.POST(url, body, function(data, err)
                assert(not err, err)
                received[i] = data
                done = done + 1
                if done == count then close() end
            end)
        end
        -- the bodies are unreferenced now: collect them and reuse their memory
        collectgarbage()
        collectgarbage()
        local filler = {} ---@type string[]
        for i = 1, 5000 do filler[i] = ("%04d"):format(i) .. string.rep("#", size) end
        loop:run()

        assert.are.equal(count, done)
        for i = 1, count do
            assert.are.equal(("%04d"):format(i) .. string.rep(string.char(64 + i), size), received[i])
        end
    end)

    it("shutdown cancels requests in flight", function()
        local url, close = serve(false) -- never answers
        local result = nil ---@type string?
        curl.GET(url, function(data, err) result = data or err end)
        for _ = 1, 10 do loop:run(loop.UV_RUN_NOWAIT) end
        assert.is_nil(result)

        curl.shutdown()
        assert.are.equal("request cancelled", result)
        close()
        loop:run()
    end)

    it("works again after the loop is shut down", function()
        local url = serve(false)
        local first = nil ---@type string?
        curl.GET(url, function(data, err) first = data or err end)
        curl.shutdown()
        loop:shutdown() -- also closes the server
        loop:run()
        assert.are.equal("request cancelled", first)

        local close
        url, close = serve()
        local second = nil ---@type string?
        curl.POST(url, "again", function(data, err)
            second = data or err
            close()
        end)
        loop:run()
        assert.are.equal("again", second)
    end)

    it("calls every callback when one raises, then raises from loop:run", function()
        local url, close = serve()
        local done = 0
        curl.POST(url, "first", function()
            done = done + 1
            if done == 2 then close() end
            error("callback failed")
        end)
        curl.POST(url, "second", function()
            done = done + 1
            if done == 2 then close() end
        end)

        local raised = nil ---@type string?
        while done < 2 do
            local ok, err = pcall(loop.run, loop)
            if not ok then raised = tostring(err) end
        end
        loop:run()

        assert.are.equal(2, done)
        assert.is_truthy(raised and raised:find("callback failed", 1, true))
    end)

    it("reports a request that cannot connect", function()
        local result = nil ---@type string?
        curl.GET(("http://%s:%d/"):format(host, 1), function(data, err) result = err or data end)
        loop:run()
        assert.is_truthy(result and result:find("connect", 1, true)) -- wording varies by curl version
    end)
    describe("timeout", function()
        it("fails a request that takes too long", function()
            local url, close = serve(false) -- never answers
            local previous = curl.set_timeout(100)
            local result = nil ---@type string?
            local started = loop:now()
            curl.GET(url, function(data, err)
                result = err or data
                close()
            end)
            curl.set_timeout(previous) -- only requests started later are affected
            loop:run()

            assert.is_truthy(result and result:find("Timeout", 1, true))
            assert.is_true(loop:now() - started < 2000)
        end)

        it("defaults to 30 seconds and returns the previous value", function()
            assert.are.equal(30000, curl.DEFAULT_TIMEOUT_MS)
            assert.are.equal(curl.DEFAULT_TIMEOUT_MS, curl.set_timeout(0))
            assert.are.equal(0, curl.set_timeout(curl.DEFAULT_TIMEOUT_MS))
        end)

        it("rejects invalid values", function()
            assert.is_false(pcall(curl.set_timeout, -1))
            assert.is_false(pcall(curl.set_timeout, 1.5))
            assert.is_false(pcall(curl.set_timeout, "100"))
        end)
    end)

    it("follows redirects", function()
        local url, close = serve(function(head)
            if head:match("^%u+ /target ") then return "200 OK", "arrived" end
            return "302 Found", "", "Location: /target\r\n"
        end)
        local result = nil ---@type string?
        curl.GET(url, function(data, err)
            result = data or err
            close()
        end)
        loop:run()
        assert.are.equal("arrived", result)
    end)

    describe("POST content type", function()
        ---respond with the Content-Type header the request was sent with
        local function content_type(head)
            return "200 OK", head:match("\r\n[Cc]ontent%-[Tt]ype: ([^\r]*)") or "none"
        end

        it("sends the given content type", function()
            local url, close = serve(content_type)
            local result = nil ---@type string?
            curl.POST(url, '{"a": 1}', function(data, err)
                result = data or err
                close()
            end, "application/json")
            loop:run()
            assert.are.equal("application/json", result)
        end)

        it("defaults to a form body", function()
            local url, close = serve(content_type)
            local result = nil ---@type string?
            curl.POST(url, "a=1", function(data, err)
                result = data or err
                close()
            end)
            loop:run()
            assert.are.equal("application/x-www-form-urlencoded", result)
        end)

        it("rejects line breaks", function()
            local ok, err = pcall(curl.POST, "http://127.0.0.1:1/", "x", function() end, "text/plain\r\nX-Injected: 1")
            assert.is_false(ok)
            assert.is_truthy(tostring(err):find("line breaks", 1, true))
        end)
    end)
    it("fails a request with an HTTP error status, without its body", function()
        local url, close = serve(function() return "404 Not Found", "missing page" end)
        local data, err = "unset", nil ---@type string?, string?
        curl.GET(url, function(d, e)
            data, err = d, e
            close()
        end)
        loop:run()
        assert.is_nil(data)
        assert.is_truthy(err and err:find("404", 1, true))
    end)

    describe("max redirects", function()
        ---redirect /0 -> /1 -> /2, which answers "end"
        local function chain(head)
            local step = tonumber(head:match("^%u+ /(%d+) ")) or 0
            if step >= 2 then return "200 OK", "end" end
            return "302 Found", "", ("Location: /%d\r\n"):format(step + 1)
        end

        ---GET url with a redirect limit and return the callback's arguments
        ---@param limit integer
        ---@return string? data
        ---@return string? err
        local function fetch_with_limit(limit)
            local url, close = serve(chain)
            local previous = curl.set_max_redirects(limit)
            local data, err = nil, nil ---@type string?, string?
            curl.GET(url .. "0", function(d, e)
                data, err = d, e
                close()
            end)
            curl.set_max_redirects(previous)
            loop:run()
            return data, err
        end

        it("follows redirects within the limit", function()
            local data, err = fetch_with_limit(2)
            assert.is_nil(err)
            assert.are.equal("end", data)
        end)

        it("fails a request that needs more redirects", function()
            local data, err = fetch_with_limit(1)
            assert.is_nil(data)
            assert.is_truthy(err and err:find("redirects", 1, true))
        end)

        it("refuses redirects when the limit is 0", function()
            local data, err = fetch_with_limit(0)
            assert.is_nil(data)
            assert.is_truthy(err and err:find("redirects", 1, true))
        end)

        it("defaults to 10, returns the previous value and rejects invalid values", function()
            assert.are.equal(10, curl.DEFAULT_MAX_REDIRECTS)
            assert.are.equal(curl.DEFAULT_MAX_REDIRECTS, curl.set_max_redirects(-1))
            assert.are.equal(-1, curl.set_max_redirects(curl.DEFAULT_MAX_REDIRECTS))
            assert.is_false(pcall(curl.set_max_redirects, -2))
            assert.is_false(pcall(curl.set_max_redirects, 2.5))
        end)
    end)
end)
