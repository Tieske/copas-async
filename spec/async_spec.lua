local load = loadstring or load -- load is Lua 5.2+, loadstring is 5.1

local defTimeout = 20
local copastest = require "spec.copas-busted"

describe("copas-async", function()

   local copas, done, settimeout, async, socket

   before_each(function()
      _G._TEST = true
      copas, done, settimeout = copastest(defTimeout)
      async = require "copas.async"
      socket = require "socket"
   end)

   after_each(function()
      _G._TEST = nil
      done()
   end)



   describe("futures:", function()

      it("waiting for future:get()", function()
         settimeout(5)
         local result = {}
         copas(function()
            local future = async.addthread(assert(load([[
               local socket = require "socket"
               socket.sleep(3)
               return "hello", "world"
            ]])))
            local starttime = socket.gettime()
            result.returned = { future:get() }
            result.duration = socket.gettime() - starttime
            done()
         end)
         assert.same({true, "hello", "world"}, result.returned)
         assert.near(3, 0.1, result.duration)
      end)


      it("calling future:get() after it's done", function()
         local result = {}
         copas(function()
            local future = async.addthread(assert(load([[
               return "hello", "world"
            ]])))
            copas.sleep(3)
            result = { future:get() }
            done()
         end)
         assert.same({true, "hello", "world"}, result)
      end)


      it("waiting for future:try()", function()
         local result = {}
         copas(function()
            local future = async.addthread(assert(load([[
               local socket = require "socket"
               socket.sleep(3)
               return "hello", "world"
            ]])))
            copas.sleep(0.5)
            for i = 1, 4 do
               result[#result+1] = { future:try() }
               copas.sleep(1)
            end
            done()
         end)
         assert.same({ {async.PENDING}, {async.PENDING}, {async.PENDING}, {async.SUCCESS, "hello", "world"}}, result)
      end)


      it("calling future:try() after it's done", function()
         local result = {}
         copas(function()
            local future = async.addthread(assert(load([[
               return "hello", "world"
            ]])))
            copas.sleep(3)
            result = { future:try() }
            done()
         end)
         assert.same({async.SUCCESS, "hello", "world"}, result)
      end)


      it("cancel() while pending returns true", function()
         local result = {}
         copas(function()
            local future = async.addthread(assert(load([[
               local socket = require "socket"
               socket.sleep(5)
               return "hello"
            ]])))
            copas.sleep(0.5) -- let the thread start
            result.cancel = future:cancel()
            result.try    = { future:try() }
            result.get    = { future:get() }
            done()
         end)
         assert.is_true(result.cancel)
         assert.same({ async.ERROR, "cancelled" }, result.try)
         assert.same({ false, "cancelled" }, result.get)
      end)


      it("cancel() after done returns false", function()
         local result = {}
         copas(function()
            local future = async.addthread(assert(load([[
               return "hello"
            ]])))
            copas.sleep(1) -- let the thread finish
            result.cancel = future:cancel()
            result.get    = { future:get() }
            done()
         end)
         assert.is_false(result.cancel)
         assert.same({ true, "hello" }, result.get)
      end)


      it("cancel() force-kills the lane after cancel_timeout", function()
         settimeout(5)
         local saved_timeout = async.cancel_timeout
         finally(function()
            async.cancel_timeout = saved_timeout
         end)
         async.cancel_timeout = 1  -- speed up the test

         local lane_status
         copas(function()
            local future = async.addthread(assert(load([[
               local socket = require "socket"
               socket.sleep(10)  -- long C-level block, soft cancel won't stop it
            ]])))
            copas.sleep(0.5)
            future:cancel()
            copas.sleep(1.5)  -- wait past cancel_timeout
            lane_status = future.lane.status
            done()
         end)
         assert.are_equal("cancelled", lane_status)
      end)


      it("cancel() releases a coroutine blocked in get()", function()
         local result = {}
         copas(function()
            local future = async.addthread(assert(load([[
               local socket = require "socket"
               socket.sleep(5)
               return "hello"
            ]])))
            copas.addthread(function()
               result.get = { future:get() }
            end)
            copas.sleep(0.5) -- ensure the get() coroutine is already waiting
            result.cancel = future:cancel()
            copas.sleep(0.5) -- let the woken coroutine run
            done()
         end)
         assert.is_true(result.cancel)
         assert.same({ false, "cancelled" }, result.get)
      end)


      it("concurrent get() is allowed", function()
         local result = {}
         copas(function()
            local future = async.addthread(assert(load([[
               local socket = require "socket"
               socket.sleep(1)
               return "hello", "world"
            ]])))
            copas.addthread(function()
               result[1] = { future:get() }
            end)
            copas.sleep(0.1) -- ensure the first get() is already waiting
            copas.addthread(function()
               result[2] = { future:get() }
            end)
            while not result[1] or not result[2] do
               copas.sleep(0.1)
            end
            done()
         end)
         assert.same({true, "hello", "world"}, result[1])
         assert.same({true, "hello", "world"}, result[2])
      end)

   end) -- futures



   describe("os_execute:", function()

      it("returns the exit code on success", function()
         local ok, r, t, c
         copas(function()
            ok, r, t, c = async.os_execute("sleep 1")
            done()
         end)
         assert.same(true, ok) -- pcall-style ok flag
         if _VERSION == "Lua 5.1" then
            assert(r == 0 or r == true, "expected the result code to be 0 or 'true'")
         else
            assert.same(true, r)
            assert.same("exit", t)
            assert.same(0, c)
         end
      end)


      it("returns the exit code on failure", function()
         local ok, r, t, c
         copas(function()
            ok, r, t, c = async.os_execute("sleep 1; exit 123")
            done()
         end)
         assert.same(true, ok) -- pcall-style ok flag (task ran; os exit code is in r)
         if _VERSION == "Lua 5.1" then
            assert.not_equal(0, r)
         else
            assert.same(nil, r)
            assert.same("exit", t)
            assert.same(123, c)
         end
      end)

   end) -- os_execute



   describe("io_popen", function()

      it("Read all at once", function()
         local result = {}
         copas(function()
            local fd = async.io_popen("for x in 1 2 3 4 ; do echo $x; done")
            copas.sleep(1)
            result.read = { fd:read("*a") }
            result.exit = { fd:close() }
            done()
         end)
         if _VERSION == "Lua 5.1" then
            assert.same({ "1\n2\n3\n4\n" }, result.read)
            assert.is_true(result.exit[1])
         else
            assert.same({
               read = { "1\n2\n3\n4\n" },
               exit = { true, "exit", 0 },
            }, result)
         end
      end)


      it("Read line by line", function()
         local result = {}
         copas(function()
            local fd = async.io_popen("for x in 1 2 3 4 ; do echo $x; done")
            result.read = {}
            for i = 1, 4 do
               result.read[i] = fd:read("*l")
            end
            result.exit = { fd:close() }
            done()
         end)
         if _VERSION == "Lua 5.1" then
            assert.same({ "1", "2", "3", "4" }, result.read)
            assert.is_true(result.exit[1])
         else
            assert.same({
               read = { "1", "2", "3", "4" },
               exit = { true, "exit", 0 },
            }, result)
         end
      end)


      if _VERSION == "Lua 5.1" and not jit then
         pending("Read using fd:lines(): not supported on PuC Rio Lua 5.1", function() end)
      else
         it("Read using fd:lines()", function()
            local result = {}
            copas(function()
               local fd = async.io_popen("for x in 1 2 3 4 ; do echo $x; done")
               result.read = {}
               for line in fd:lines() do
                  result.read[#result.read+1] = line
               end
               result.exit = { fd:close() }
               done()
            end)
            if _VERSION == "Lua 5.1" then
               assert.same({ "1", "2", "3", "4" }, result.read)
               assert.is_true(result.exit[1])
            else
               assert.same({
                  read = { "1", "2", "3", "4" },
                  exit = { true, "exit", 0 },
               }, result)
            end
         end)
      end

      it("closing while incomplete", function()
         local result = {}
         copas(function()
            local fd = async.io_popen("for x in 1 2 3 4 ; do echo $x; sleep 1; done")
            result.read = {}
            result.read[1] = fd:read("*l") -- read only 1 of the 4 lines
            result.exit = { fd:close() }
            -- this will result in a number of "broken pipe" messages
            -- and the close call will take several seconds until the
            -- entire command exited
            done()
         end)
         if _VERSION == "Lua 5.1" then
            assert.same({ "1" }, result.read)
            assert.is_true(result.exit[1])
         else
            assert.same({
               read = { "1" },
               exit = { true, "exit", 0 },
            }, result)
         end
      end)

      it("Read many lines in rapid succession (regression)", function()
         -- The wakeup server identifies a waiting coroutine only by the Linda,
         -- not by which read it's waiting for. A Linda is reused for every read
         -- on a stream, and the async thread pings the wakeup server on every
         -- response, whether or not anyone ends up waiting for it. With fast
         -- enough output, a stale ping from an already-resolved read could wake
         -- a later read before its own data existed, crashing on `unpack(nil)`.
         local result = {}
         copas(function()
            local fd = async.io_popen("yes hello", "r")
            for i = 1, 300 do
               result[i] = fd:read("*l")
            end
            fd:close()
            done()
         end)
         for i = 1, 300 do
            assert.equals("hello", result[i])
         end
      end)

   end) -- io_popen

end)
