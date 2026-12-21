local ffi = require("ffi")
local loop = require("libuv")

local libcurl = ffi.load("curl")
ffi.cdef([[
    typedef void* curl;
    typedef void* curlm;

    typedef struct {
        enum {
            CURLMSG_NONE,
            CURLMSG_DONE,
            CURLMSG_LAST
        } msg;
        curl handle;
        int result;
    } curl_msg;

    typedef enum {
        CURL_GLOBAL_ALL = 3,
    } curl_global_option;

    typedef enum {
        CURLMOPT_SOCKETDATA     = 10002,
        CURLMOPT_SOCKETFUNCTION = 20001,
        CURLMOPT_TIMERFUNCTION  = 20004
    } curl_multi_option;

    typedef enum {
        CURL_SOCKET_TIMEOUT = -1
    } curl_socket_option;

    typedef enum {
        CURL_POLL_NONE   = 0,
        CURL_POLL_IN     = 1,
        CURL_POLL_OUT    = 2,
        CURL_POLL_INOUT  = 3,
        CURL_POLL_REMOVE = 4
    } curl_poll_option;

    typedef enum {
        CURLOPT_FAILONERROR    = 45,
        CURLOPT_FOLLOWLOCATION = 52,
        CURLOPT_POSTFIELDSIZE  = 60,
        CURLOPT_MAXREDIRS      = 68,
        CURLOPT_TIMEOUT_MS     = 155,
        CURLOPT_WRITEDATA      = 10001,
        CURLOPT_URL            = 10002,
        CURLOPT_ERRORBUFFER    = 10010,
        CURLOPT_HTTPHEADER     = 10023,
        CURLOPT_COPYPOSTFIELDS = 10165,
        CURLOPT_WRITEFUNCTION  = 20011
    } curl_option;

    struct curl_slist {
        char *data;
        struct curl_slist *next;
    };

    typedef enum {
        CURL_CSELECT_IN  = 1,
        CURL_CSELECT_OUT = 2,
        CURL_CSELECT_ERR = 4
    } curl_cselect_option;

    int curl_global_init(long flags);

    curl        curl_easy_init();
    int         curl_easy_setopt(curl handle, curl_option option, ...);
    void        curl_easy_cleanup(curl handle);
    const char* curl_easy_strerror(int code);

    struct curl_slist *curl_slist_append(struct curl_slist *list, const char *string);
    void               curl_slist_free_all(struct curl_slist *list);

    curlm       curl_multi_init();
    int         curl_multi_setopt(curlm multi, curl_multi_option option, ...);
    int         curl_multi_add_handle(curlm multi, curl handle);
    int         curl_multi_socket_action(curlm multi, int fd, int event, int *handles);
    int         curl_multi_remove_handle(curlm multi, curl handle);
    curl_msg*   curl_multi_info_read(curlm multi, int* msgs);
    const char* curl_multi_strerror(int code);

    typedef int    (*socket_callback)(curl handle, int fd, int what, void* clientp, void* socketp);
    typedef int    (*timer_callback)(curlm multi, long ms, void* clientp);
    typedef size_t (*write_callback)(char* ptr, size_t size, size_t nmemb, void* userdata);
]])

---@alias curl ffi.cdata*
---@alias curlm ffi.cdata*
---@alias CurlCallback fun(data: string|nil, err: string|nil)

---@class CurlRequest
---@field handle curl the easy handle
---@field data string[] chunks of the response body
---@field callback CurlCallback
---@field error string? Lua error raised while receiving data
---@field headers ffi.cdata*? curl_slist of request headers, freed with the request
---@field errors ffi.cdata* error buffer curl writes failure details to

---@class CurlSocket
---@field poll Poll
---@field events integer libuv events the poll is started with, 0 when stopped
---@field perform fun(events: integer?, err: string?) poll callback

---@class CurlFinished
---@field request CurlRequest
---@field err string?

---@class curl_msg
---@field msg number
---@field handle curl
---@field result number

local int = ffi.typeof("int[1]")
local CURL_CSELECT_IN = tonumber(libcurl.CURL_CSELECT_IN) --[[@as integer]]
local CURL_CSELECT_OUT = tonumber(libcurl.CURL_CSELECT_OUT) --[[@as integer]]
local CURL_CSELECT_ERR = tonumber(libcurl.CURL_CSELECT_ERR) --[[@as integer]]
local CURL_POLL_NONE = tonumber(libcurl.CURL_POLL_NONE) --[[@as integer]]
local CURL_POLL_IN = tonumber(libcurl.CURL_POLL_IN) --[[@as integer]]
local CURL_POLL_OUT = tonumber(libcurl.CURL_POLL_OUT) --[[@as integer]]
local CURL_POLL_INOUT = tonumber(libcurl.CURL_POLL_INOUT) --[[@as integer]]
local CURL_POLL_REMOVE = tonumber(libcurl.CURL_POLL_REMOVE) --[[@as integer]]
local CURLMSG_DONE = tonumber(libcurl.CURLMSG_DONE) --[[@as integer]]
local CURLOPT_URL = tonumber(libcurl.CURLOPT_URL) --[[@as integer]]
local CURLOPT_WRITEFUNCTION = tonumber(libcurl.CURLOPT_WRITEFUNCTION) --[[@as integer]]
local CURLOPT_WRITEDATA = tonumber(libcurl.CURLOPT_WRITEDATA) --[[@as integer]]
local CURLOPT_POSTFIELDSIZE = tonumber(libcurl.CURLOPT_POSTFIELDSIZE) --[[@as integer]]
local CURLOPT_COPYPOSTFIELDS = tonumber(libcurl.CURLOPT_COPYPOSTFIELDS) --[[@as integer]]
local CURLOPT_FOLLOWLOCATION = tonumber(libcurl.CURLOPT_FOLLOWLOCATION) --[[@as integer]]
local CURLOPT_MAXREDIRS = tonumber(libcurl.CURLOPT_MAXREDIRS) --[[@as integer]]
local CURLOPT_TIMEOUT_MS = tonumber(libcurl.CURLOPT_TIMEOUT_MS) --[[@as integer]]
local CURLOPT_HTTPHEADER = tonumber(libcurl.CURLOPT_HTTPHEADER) --[[@as integer]]
local CURLOPT_FAILONERROR = tonumber(libcurl.CURLOPT_FAILONERROR) --[[@as integer]]
local CURLOPT_ERRORBUFFER = tonumber(libcurl.CURLOPT_ERRORBUFFER) --[[@as integer]]

---size of the buffer curl writes error details to (CURL_ERROR_SIZE)
local CURL_ERROR_SIZE = 256
local error_buffer = ffi.typeof("char[?]")

---default time limit for a whole request, including redirects
local DEFAULT_TIMEOUT_MS = 30000

---default maximum number of redirects followed by a request
local DEFAULT_MAX_REDIRECTS = 10

---maximum number of redirects for requests started from now on, -1 for no limit
local max_redirects = DEFAULT_MAX_REDIRECTS

---time limit in milliseconds for requests started from now on, 0 for none
local timeout_ms = DEFAULT_TIMEOUT_MS

assert(libcurl.curl_global_init(libcurl.CURL_GLOBAL_ALL) == 0, "curl_global_init failed")

local cast = setmetatable({}, {
    ---cast an object to C type using cached type
    ---@param self table
    ---@param typedef string C type definition
    ---@param object any object to cast
    ---@return ffi.cdata*
    __call = function(self, typedef, object)
        local typeobj = self[typedef] ---@type ffi.ctype*
        if not typeobj then
            typeobj = ffi.typeof(typedef)
            self[typedef] = typeobj ---@type ffi.cdata*
        end
        return ffi.cast(typeobj, object)
    end
})

--- Converts a cdata object to its memory address.
---@param cdata ffi.cdata*
---@return number
local function address(cdata)
    return assert(tonumber(cast("intptr_t", cdata)))
end

local curl = {
    multi = assert(libcurl.curl_multi_init()), ---@type curlm
    sockets = {}, ---@type { [integer]: CurlSocket }
    timer = nil, ---@type Timer? created on first use, and again after the loop is shut down
    handles = {} ---@type { [number]: CurlRequest }
}

---First Lua error raised inside a socket or timer callback. Those callbacks run
---inside libcurl, so the error is held here and raised once libcurl returns.
local callback_error = nil ---@type string?

---Take the error held from a socket or timer callback, if any
---@return string?
local function take_callback_error()
    local err = callback_error
    callback_error = nil
    return err
end

---Wrap a callback that libcurl calls, so a Lua error never unwinds through libcurl
---@param fn function
---@param failure integer value returned to libcurl when fn raises an error
---@return function
local function protect(fn, failure)
    return function(...)
        local ok, result = xpcall(fn, debug.traceback, ...)
        if ok then return result end
        callback_error = callback_error or result
        return failure
    end
end

---Set an option on an easy handle
---@param handle curl
---@param option integer a curl_option value
---@param value any
---@return string? error
local function setopt(handle, option, value)
    local code = libcurl.curl_easy_setopt(handle, option, value) ---@type integer
    if code ~= 0 then return ffi.string(libcurl.curl_easy_strerror(code)) end
end

--- This is the callback function for curl's CURLOPT_WRITEFUNCTION option.
---@param ptr ffi.cdata*
---@param size number
---@param nmemb number
---@param handle curl
---@return number
---@type ffi.cb*
local write_callback = cast("write_callback", function(ptr, size, nmemb, handle)
    local request = curl.handles[address(handle)]
    if not request then return 0 end -- unknown request: abort it
    local len = size * nmemb
    local ok, chunk = pcall(ffi.string, ptr, len)
    if not ok then
        request.error = chunk -- reported instead of CURLE_WRITE_ERROR
        return 0
    end
    table.insert(request.data, chunk)
    return len
end)

---Remove a request from the multi handle and free its easy handle. libcurl may
---call the socket and timer callbacks from here.
---@param addr number
---@return CurlRequest
local function release(addr)
    local request = assert(curl.handles[addr])
    curl.handles[addr] = nil
    libcurl.curl_multi_remove_handle(curl.multi, request.handle)
    libcurl.curl_easy_cleanup(request.handle)
    if request.headers then libcurl.curl_slist_free_all(request.headers) end
    return request
end
jit.off(release)

---Call the callbacks of finished requests. Every callback runs even if one raises.
---@param finished CurlFinished[]
---@return string? error the first error raised by a callback
local function deliver(finished)
    local first_err = nil ---@type string?
    for _, item in ipairs(finished) do
        local request = item.request
        local ok, err ---@type boolean, string?
        if item.err then
            ok, err = xpcall(request.callback, debug.traceback, nil, item.err)
        else
            ok, err = xpcall(request.callback, debug.traceback, table.concat(request.data))
        end
        if not ok and not first_err then first_err = err end
    end
    return first_err
end

---Collect the requests that libcurl reports as done and call their callbacks
---@return string? error the first error raised by a callback
local function check_multi_info()
    local finished = {} ---@type CurlFinished[]
    while true do
        local msg = libcurl.curl_multi_info_read(curl.multi, int()) ---@type curl_msg?
        if msg == nil then break end
        if msg.msg == CURLMSG_DONE then
            local result = tonumber(msg.result) --[[@as integer]]
            local addr = address(msg.handle) -- read now: msg is invalid after release
            local request = release(addr)
            local err = nil ---@type string?
            if result ~= 0 then
                err = request.error or ffi.string(libcurl.curl_easy_strerror(result))
                local detail = ffi.string(request.errors) -- e.g. "The requested URL returned error: 404"
                if not request.error and detail ~= "" then err = err .. ": " .. detail end
            end
            table.insert(finished, { request = request, err = err })
        end
    end
    return deliver(finished)
end

---Deliver finished requests, then raise the first error from libcurl's callbacks,
---the request callbacks or libcurl itself
---@param code integer CURLMcode returned by libcurl
local function settle(code)
    local delivered_err = check_multi_info()
    local err = take_callback_error() or delivered_err
    if not err and code ~= 0 then
        err = ffi.string(libcurl.curl_multi_strerror(code))
    end
    if err then error(err, 0) end
end

---Tell libcurl that a socket is ready, or failed
---@param fd integer
---@param events integer? libuv events, nil on error
---@param err string? libuv poll error
local function perform(fd, events, err)
    local flags = 0
    if err or not events then
        flags = CURL_CSELECT_ERR -- curl fails the transfers using this socket
    else
        if bit.band(events, loop.UV_READABLE) ~= 0 then
            flags = bit.bor(flags, CURL_CSELECT_IN)
        end
        if bit.band(events, loop.UV_WRITABLE) ~= 0 then
            flags = bit.bor(flags, CURL_CSELECT_OUT)
        end
    end
    settle(libcurl.curl_multi_socket_action(curl.multi, fd, flags, int()))
end
jit.off(perform)

---libuv events for each curl poll action
local poll_events = {
    [CURL_POLL_NONE] = 0,
    [CURL_POLL_IN] = loop.UV_READABLE,
    [CURL_POLL_OUT] = loop.UV_WRITABLE,
    [CURL_POLL_INOUT] = bit.bor(loop.UV_READABLE, loop.UV_WRITABLE),
}

--- This is the callback function for curl's CURLMOPT_SOCKETFUNCTION option.
---@param handle curl
---@param fd integer
---@param action integer
---@return integer
local function on_socket(handle, fd, action) ---@diagnostic disable-line:unused-local
    local socket = curl.sockets[fd] ---@type CurlSocket?

    if action == CURL_POLL_REMOVE then
        if socket then
            curl.sockets[fd] = nil
            socket.poll:close() -- close now: curl may reuse this fd number for a new socket
        end
        return 0
    end

    local events = assert(poll_events[action], "unknown curl poll action")
    if socket and socket.poll:closed() then socket = nil end -- closed by loop:shutdown()
    if not socket then
        socket = {
            poll = assert(loop:poll(fd)),
            events = 0,
            perform = function(ready, err) return perform(fd, ready, err) end,
        }
        curl.sockets[fd] = socket
    end

    if events ~= socket.events then -- skip creating a new libuv callback when nothing changed
        if events == 0 then
            assert(not socket.poll:stop())
        else
            assert(not socket.poll:start(events, socket.perform))
        end
        socket.events = events
    end
    return 0
end

--- This function is called by libuv when the timer expires.
local function timeout()
    settle(libcurl.curl_multi_socket_action(curl.multi, libcurl.CURL_SOCKET_TIMEOUT, 0, int()))
end
jit.off(timeout)

--- This is the callback function for curl's CURLMOPT_TIMERFUNCTION option.
---@param multi curlm
---@param ms number
---@return integer
local function on_timer(multi, ms) ---@diagnostic disable-line:unused-local
    ms = assert(tonumber(ms))
    local timer = curl.timer
    if timer and timer:closed() then timer = nil end -- closed by loop:shutdown()
    if timer then assert(not timer:stop()) end
    if ms >= 0 then
        if not timer then timer = assert(loop:timer()) end
        assert(not timer:start(ms, timeout))
    end
    curl.timer = timer
    return 0
end

libcurl.curl_multi_setopt(curl.multi, libcurl.CURLMOPT_SOCKETFUNCTION,
    cast("socket_callback", protect(on_socket, -1)))
libcurl.curl_multi_setopt(curl.multi, libcurl.CURLMOPT_TIMERFUNCTION,
    cast("timer_callback", protect(on_timer, -1)))

---Free an easy handle and its header list that never became a request
---@param handle curl
---@param headers ffi.cdata*?
local function discard(handle, headers)
    libcurl.curl_easy_cleanup(handle)
    if headers then libcurl.curl_slist_free_all(headers) end
end

---Add a new request to the curl multi instance. Calls callback with an error
---right away if the request cannot be started.
---@param handle curl
---@param url string
---@param callback CurlCallback?
---@param headers ffi.cdata*? curl_slist owned by the request from now on
local function start(handle, url, callback, headers)
    callback = callback or function() end

    local errors = error_buffer(CURL_ERROR_SIZE) -- kept alive by the request until cleanup
    local err = setopt(handle, CURLOPT_URL, url)
        or setopt(handle, CURLOPT_WRITEFUNCTION, write_callback)
        or setopt(handle, CURLOPT_WRITEDATA, handle)
        or setopt(handle, CURLOPT_ERRORBUFFER, errors)
        or setopt(handle, CURLOPT_FAILONERROR, cast("long", 1))
        or setopt(handle, CURLOPT_TIMEOUT_MS, cast("long", timeout_ms))
        or setopt(handle, CURLOPT_FOLLOWLOCATION, cast("long", 1))
        or setopt(handle, CURLOPT_MAXREDIRS, cast("long", max_redirects))
    if err then
        discard(handle, headers)
        return callback(nil, err)
    end

    local addr = address(handle)
    curl.handles[addr] = { handle = handle, data = {}, callback = callback, headers = headers, errors = errors }
    local code = libcurl.curl_multi_add_handle(curl.multi, handle) ---@type integer
    local callback_err = take_callback_error() -- from the timer callback libcurl just called

    if code ~= 0 then
        curl.handles[addr] = nil
        discard(handle, headers)
        callback(nil, ffi.string(libcurl.curl_multi_strerror(code)))
    end
    if callback_err then error(callback_err, 0) end
end
jit.off(start)

---Create an easy handle, or report the failure to the callback
---@param callback CurlCallback?
---@return curl?
local function new_handle(callback)
    local handle = libcurl.curl_easy_init() ---@type curl
    if handle == nil then
        if callback then callback(nil, "curl_easy_init failed") end
        return nil
    end
    return handle
end

---Perform an HTTP GET request. Redirects are followed. A response with status
---400 or above fails the request, and the callback gets only the error.
---@param url string
---@param callback CurlCallback
local function get(url, callback)
    local handle = new_handle(callback)
    if handle then start(handle, url, callback) end
end

---Perform an HTTP POST request. The body is copied, so data does not need to
---outlive this call. Redirects are followed; like a browser, curl switches to GET
---after a 301, 302 or 303 response. A response with status 400 or above fails
---the request, and the callback gets only the error.
---@param url string
---@param data string
---@param callback CurlCallback
---@param content_type string? Content-Type header, e.g. "application/json". When
---omitted, curl sends application/x-www-form-urlencoded.
local function post(url, data, callback, content_type)
    if content_type ~= nil and (type(content_type) ~= "string" or content_type:find("[\r\n]")) then
        error("content_type must be a string without line breaks", 2)
    end

    local handle = new_handle(callback)
    if not handle then return end

    local headers = nil ---@type ffi.cdata*?
    if content_type then
        headers = libcurl.curl_slist_append(nil, "Content-Type: " .. content_type) --[[@as ffi.cdata*]]
        if headers == nil then
            discard(handle)
            if callback then callback(nil, "curl_slist_append failed") end
            return
        end
    end

    -- set the size first, so COPYPOSTFIELDS copies exactly #data bytes
    local err = setopt(handle, CURLOPT_POSTFIELDSIZE, cast("long", #data))
        or setopt(handle, CURLOPT_COPYPOSTFIELDS, data)
        or (headers and setopt(handle, CURLOPT_HTTPHEADER, headers))
    if err then
        discard(handle, headers)
        if callback then callback(nil, err) end
        return
    end
    start(handle, url, callback, headers)
end

---Set the time limit for requests started from now on. A request that takes
---longer fails with curl's "Timeout was reached" error. Requests already in
---flight keep the limit they started with.
---@param ms integer milliseconds for the whole request, including redirects; 0 for no limit
---@return integer previous the limit that was in effect, to restore it later
local function set_timeout(ms)
    if type(ms) ~= "number" or ms < 0 or ms ~= math.floor(ms) then
        error("timeout must be a whole number of milliseconds, 0 for no limit", 2)
    end
    local previous = timeout_ms
    timeout_ms = ms
    return previous
end

---Set the maximum number of redirects followed by requests started from now on.
---A request that needs more fails with curl's "Number of redirects hit maximum
---amount" error. Requests already in flight keep the limit they started with.
---@param count integer 0 to refuse redirects, -1 for no limit
---@return integer previous the limit that was in effect, to restore it later
local function set_max_redirects(count)
    if type(count) ~= "number" or count < -1 or count ~= math.floor(count) then
        error("max redirects must be a whole number, 0 to refuse redirects or -1 for no limit", 2)
    end
    local previous = max_redirects
    max_redirects = count
    return previous
end

---Cancel every request in flight and close the libuv handles libcurl uses.
---Each cancelled request's callback is called with the error "request cancelled".
---Call this before loop:shutdown(), so no request is left waiting forever.
local function shutdown()
    local addrs = {} ---@type number[]
    for addr in pairs(curl.handles) do table.insert(addrs, addr) end

    local cancelled = {} ---@type CurlFinished[]
    for _, addr in ipairs(addrs) do
        table.insert(cancelled, { request = release(addr), err = "request cancelled" })
    end

    for _, socket in pairs(curl.sockets) do socket.poll:close() end
    curl.sockets = {}
    if curl.timer then curl.timer:close() end
    curl.timer = nil

    local delivered_err = deliver(cancelled)
    local err = take_callback_error() or delivered_err
    if err then error(err, 0) end
end

return {
    GET = get,
    POST = post,
    set_timeout = set_timeout,
    set_max_redirects = set_max_redirects,
    shutdown = shutdown,
    DEFAULT_TIMEOUT_MS = DEFAULT_TIMEOUT_MS,
    DEFAULT_MAX_REDIRECTS = DEFAULT_MAX_REDIRECTS,
}
