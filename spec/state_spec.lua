---@diagnostic disable

package.preload["mocks"] = function() return dofile("spec/mocks.lua") end
package.preload["state"] = function() return dofile("state.lua") end

describe("PaperWM.state", function()
    local Mocks = require("mocks")
    Mocks.init_mocks()

    local State = require("state")

    local mock_paperwm = Mocks.get_mock_paperwm({ State = State })

    before_each(function()
        -- Reset state before each test
        State.init(mock_paperwm)
    end)

    describe("isTiled", function()
        it("should return true for a tiled window and false for a floating window", function()
            -- To add a window to index_table, we need to add it to window_list
            local space = 1
            local win = Mocks.mock_window(123, "Tiled Window")
            local window_list = State.windowList(space)
            window_list[1] = { win }

            assert.is_true(State.isTiled(123))
            assert.is_false(State.isTiled(456))
        end)
    end)

    describe("uiWatcher", function()
        local starts, win

        before_each(function()
            starts = 0
            win = Mocks.mock_window(123, "Window")
            win.newWatcher = function()
                return { start = function() starts = starts + 1 end, stop = function() end }
            end
            State.uiWatcherCreate(win)
            starts = 0
        end)

        it("should stay stopped for a slide when the move that also stopped it is over", function()
            State.uiWatcherStop(123)          -- the window is animated
            State.uiWatcherStop(123, "slide") -- a slide begins before the animation is over
            State.uiWatcherStart(123)         -- the animation is over
            assert.are.equal(0, starts)

            State.uiWatcherStart(123, "slide") -- the slide is over
            assert.are.equal(1, starts)
        end)

        it("should stay stopped for a move when the slide that also stopped it is over", function()
            State.uiWatcherStop(123, "slide")
            State.uiWatcherStop(123)
            State.uiWatcherStart(123, "slide")
            assert.are.equal(0, starts)

            State.uiWatcherStart(123)
            assert.are.equal(1, starts)
        end)

        it("should start the watchers that a slide left stopped", function()
            State.uiWatcherStop(123, "slide")
            State.uiWatcherStartAll("slide")
            assert.are.equal(1, starts)
        end)
    end)
end)
