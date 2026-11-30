---@diagnostic disable

package.preload["mocks"] = function() return dofile("spec/mocks.lua") end
package.preload["tiling"] = function() return dofile("tiling.lua") end
package.preload["windows"] = function() return dofile("windows.lua") end
package.preload["state"] = function() return dofile("state.lua") end
package.preload["floating"] = function() return dofile("floating.lua") end

describe("PaperWM.tiling", function()
    local Mocks = require("mocks")
    Mocks.init_mocks()

    local Tiling = require("tiling")
    local Windows = require("windows")
    local State = require("state")
    local Floating = require("floating")

    local mock_paperwm = Mocks.get_mock_paperwm({ Tiling = Tiling, Windows = Windows, State = State, Floating = Floating })
    local mock_window = Mocks.mock_window

    local focused_window

    before_each(function()
        -- Reset state before each test
        State.init(mock_paperwm)
        Windows.init(mock_paperwm)
        Floating.init(mock_paperwm)
        Tiling.init(mock_paperwm)
        hs.window.focusedWindow = function() return focused_window end
    end)

    describe("tileSpace", function()
        it("should tile a single window to fit in the screen with external_bar", function()
            mock_paperwm.external_bar = { top = 40 }
            local win = mock_window(101, "Test Window", { x = 0, y = 0, w = 100, h = 100 })
            Windows.addWindow(win)
            focused_window = win

            Tiling.tileSpace(1)

            local frame = win:frame()
            assert.are.equal(8, frame.x)
            assert.are.equal(48, frame.y)
            assert.are.equal(100, frame.w)
            assert.are.equal(644, frame.h)
        end)
        it("should tile two windows side-by-side with external_bar", function()
            mock_paperwm.external_bar = { top = 40 }
            local win1 = mock_window(101, "Window 1", { x = 0, y = 0, w = 100, h = 100 })
            local win2 = mock_window(102, "Window 2", { x = 200, y = 0, w = 100, h = 100 })
            Windows.addWindow(win1)
            Windows.addWindow(win2)
            focused_window = win1

            Tiling.tileSpace(1)

            local frame1 = win1:frame()
            assert.are.equal(8, frame1.x)
            assert.are.equal(48, frame1.y)
            assert.are.equal(100, frame1.w)
            assert.are.equal(644, frame1.h)

            local frame2 = win2:frame()
            assert.are.equal(108, frame2.x)
            assert.are.equal(48, frame2.y)
            assert.are.equal(100, frame2.w)
            assert.are.equal(692, frame2.y2) -- tileColumn sets y2
        end)
        it("should tile a single window to fit in the screen", function()
            mock_paperwm.external_bar = nil
            local win = mock_window(101, "Test Window", { x = 0, y = 0, w = 100, h = 100 })
            Windows.addWindow(win)
            focused_window = win

            Tiling.tileSpace(1)

            local frame = win:frame()
            assert.are.equal(8, frame.x)
            assert.are.equal(40, frame.y)
            assert.are.equal(100, frame.w)
            assert.are.equal(652, frame.h)
        end)

        it("should tile two windows side-by-side", function()
            mock_paperwm.external_bar = nil
            local win1 = mock_window(101, "Window 1", { x = 0, y = 0, w = 100, h = 100 })
            local win2 = mock_window(102, "Window 2", { x = 200, y = 0, w = 100, h = 100 })
            Windows.addWindow(win1)
            Windows.addWindow(win2)
            focused_window = win1

            Tiling.tileSpace(1)

            local frame1 = win1:frame()
            assert.are.equal(8, frame1.x)
            assert.are.equal(40, frame1.y)
            assert.are.equal(100, frame1.w)
            assert.are.equal(652, frame1.h)

            local frame2 = win2:frame()
            assert.are.equal(108, frame2.x)
            assert.are.equal(40, frame2.y)
            assert.are.equal(100, frame2.w)
            assert.are.equal(692, frame2.y2) -- tileColumn sets y2
        end)
    end)

    describe("tileSpace with several windows in the anchor column", function()
        it("should leave the other windows a usable height", function()
            mock_paperwm.external_bar = nil
            -- the canvas is 652 high; the focused window asks for all of it
            local win1 = mock_window(101, "Window 1", { x = 8, y = 40, w = 400, h = 652 })
            local win2 = mock_window(102, "Window 2", { x = 8, y = 40, w = 400, h = 100 })
            State.windowList(1)[1] = { win1, win2 }
            focused_window = win1

            Tiling.tileSpace(1)

            assert.are.equal(150, win2:frame().h) -- stack_min_height
            assert.are.equal(494, win1:frame().h) -- the rest, less the gap of 8
        end)

        it("should not take height from an anchor that leaves enough", function()
            mock_paperwm.external_bar = nil
            local win1 = mock_window(101, "Window 1", { x = 8, y = 40, w = 400, h = 300 })
            local win2 = mock_window(102, "Window 2", { x = 8, y = 40, w = 400, h = 100 })
            State.windowList(1)[1] = { win1, win2 }
            focused_window = win1

            Tiling.tileSpace(1)

            assert.are.equal(300, win1:frame().h)
            assert.are.equal(344, win2:frame().h)
        end)
    end)

    -- the mock screen is 1000 wide with a gap of 8: the canvas spans x = 8 to 992
    describe("tileSpace with a limit at the first and last window", function()
        before_each(function()
            mock_paperwm.external_bar = nil
            mock_paperwm.overscroll = "spring"
        end)

        after_each(function()
            mock_paperwm.overscroll = nil
        end)

        it("should pull the first window back to the left edge", function()
            local win1 = mock_window(101, "Window 1", { x = 300, y = 0, w = 400, h = 100 })
            local win2 = mock_window(102, "Window 2", { x = 900, y = 0, w = 700, h = 100 })
            Windows.addWindow(win1)
            Windows.addWindow(win2)
            focused_window = win1

            Tiling.tileSpace(1)

            assert.are.equal(8, win1:frame().x)
        end)

        it("should pull the last window back to the right edge", function()
            local win1 = mock_window(101, "Window 1", { x = -600, y = 0, w = 700, h = 100 })
            local win2 = mock_window(102, "Window 2", { x = 300, y = 0, w = 400, h = 100 })
            Windows.addWindow(win1)
            Windows.addWindow(win2)
            focused_window = win2

            Tiling.tileSpace(1)

            assert.are.equal(592, win2:frame().x)  -- right edge at 992
            assert.are.equal(-116, win1:frame().x) -- a gap of 8 to the left of it
        end)

        it("should pack windows that all fit on screen to the left", function()
            local win1 = mock_window(101, "Window 1", { x = 100, y = 0, w = 300, h = 100 })
            local win2 = mock_window(102, "Window 2", { x = 500, y = 0, w = 300, h = 100 })
            Windows.addWindow(win1)
            Windows.addWindow(win2)
            focused_window = win2

            Tiling.tileSpace(1)

            assert.are.equal(8, win1:frame().x)
            assert.are.equal(316, win2:frame().x)
        end)

        it("should not move an anchor that leaves no empty space", function()
            local win1 = mock_window(101, "Window 1", { x = -500, y = 0, w = 500, h = 100 })
            local win2 = mock_window(102, "Window 2", { x = 100, y = 0, w = 500, h = 100 })
            local win3 = mock_window(103, "Window 3", { x = 700, y = 0, w = 500, h = 100 })
            Windows.addWindow(win1)
            Windows.addWindow(win2)
            Windows.addWindow(win3)
            focused_window = win2

            Tiling.tileSpace(1)

            assert.are.equal(-408, win1:frame().x)
            assert.are.equal(100, win2:frame().x)
            assert.are.equal(608, win3:frame().x)
        end)

        it("should leave a window where it is while it is dragged", function()
            local win1 = mock_window(101, "Window 1", { x = 100, y = 0, w = 300, h = 100 })
            local win2 = mock_window(102, "Window 2", { x = 500, y = 0, w = 300, h = 100 })
            Windows.addWindow(win1)
            Windows.addWindow(win2)
            focused_window = win2

            Tiling.tileSpace(1, nil, true)

            assert.are.equal(192, win1:frame().x)
            assert.are.equal(500, win2:frame().x)
        end)

        it("should apply the limit for stop as well", function()
            mock_paperwm.overscroll = "stop"
            local win1 = mock_window(101, "Window 1", { x = 300, y = 0, w = 400, h = 100 })
            local win2 = mock_window(102, "Window 2", { x = 900, y = 0, w = 700, h = 100 })
            Windows.addWindow(win1)
            Windows.addWindow(win2)
            focused_window = win1

            Tiling.tileSpace(1)

            assert.are.equal(8, win1:frame().x)
        end)

        it("should not apply the limit for free", function()
            mock_paperwm.overscroll = "free"
            local win1 = mock_window(101, "Window 1", { x = 300, y = 0, w = 400, h = 100 })
            local win2 = mock_window(102, "Window 2", { x = 900, y = 0, w = 700, h = 100 })
            Windows.addWindow(win1)
            Windows.addWindow(win2)
            focused_window = win1

            Tiling.tileSpace(1)

            assert.are.equal(300, win1:frame().x)
        end)
    end)

    describe("tileColumn", function()
        it("should tile a single window to fit in the bounds", function()
            local win = mock_window(101, "Test Window", { x = 0, y = 0, w = 100, h = 100 })
            local bounds = { x = 10, y = 20, w = 100, h = 760, x2 = 110, y2 = 780 }

            Tiling.tileColumn({ win }, bounds)

            local frame = win:frame()
            assert.are.equal(10, frame.x)
            assert.are.equal(20, frame.y)
            assert.are.equal(100, frame.w)
            assert.are.equal(780, frame.y2)
        end)

        it("should tile two windows top to bottom in bounds", function()
            local win1 = mock_window(101, "Test Window", { x = 0, y = 0, w = 100, h = 100 })
            local win2 = mock_window(102, "Test Window", { x = 200, y = 0, w = 100, h = 100 })
            local bounds = { x = 10, y = 20, w = 100, h = 760, x2 = 110, y2 = 780 }

            Tiling.tileColumn({ win1, win2 }, bounds)

            local frame1 = win1:frame()
            assert.are.equal(10, frame1.x)
            assert.are.equal(20, frame1.y)
            assert.are.equal(100, frame1.w)
            assert.are.equal(100, frame1.y2)

            local frame2 = win2:frame()
            assert.are.equal(10, frame2.x)
            assert.are.equal(108, frame2.y)
            assert.are.equal(100, frame2.w)
            assert.are.equal(780, frame2.y2)
        end)
    end)
end)
