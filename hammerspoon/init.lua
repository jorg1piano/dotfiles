-- Define hyper
hyper = { "cmd", "alt", "ctrl" }

-- Supress lanugage warning about unknown global variable
hs = hs

-- Cap every Accessibility call at 200 ms. An app that stops answering (a hung VLC once
-- held each hotkey for 1.5 s) then costs at most that per call.
hs.window.timeout(0.2)

-- Reload hotkey
hs.hotkey.bind(hyper, "R", function()
    hs.reload()
end)

-- Print info about the frontmost application
hs.hotkey.bind(hyper, "w", function()
    local app = hs.application.frontmostApplication()
    if app then
        hs.alert.show("App: " .. app:name() .. "\nBundle ID: " .. app:bundleID())
    else
        hs.alert.show("No frontmost application found")
    end
end)

-- Screens ordered left-to-right
local function sortedScreens()
    local screens = hs.screen.allScreens()
    table.sort(screens, function(a, b) return a:frame().x < b:frame().x end)
    return screens
end

-- Every running process of an app. Chrome launched with separate --user-data-dir (one
-- per profile) runs as several processes sharing a bundle ID, and each process only
-- reports its own windows via app:allWindows().
local function appProcesses(app)
    local bundleID = app:bundleID()
    if not bundleID then return { app } end
    return hs.application.applicationsForBundleID(bundleID)
end

local function isSameApp(a, b)
    if a:bundleID() then return a:bundleID() == b:bundleID() end
    return a:pid() == b:pid()
end

-- Standard, visible windows belonging to an app, in a stable order. Only the app's own
-- processes are asked for windows. hs.window.orderedWindows() asks every running app,
-- which costs ~25 ms per app and stalls on any app that has stopped answering.
local function visibleStandardWindows(app)
    local matched = {}
    for _, proc in ipairs(appProcesses(app)) do
        for _, win in ipairs(proc:allWindows()) do
            if win:isStandard() and win:isVisible() then
                table.insert(matched, { win = win, pid = proc:pid() })
            end
        end
    end

    -- Sort by process then window ID so repeated presses land the same windows in the
    -- same slots.
    table.sort(matched, function(a, b)
        if a.pid ~= b.pid then return a.pid < b.pid end
        return a.win:id() < b.win:id()
    end)

    local windows = {}
    for _, entry in ipairs(matched) do
        table.insert(windows, entry.win)
    end
    return windows
end

-- Store window frames for toggle functionality
local windowFramesU = {}
local lastCycledWindowIndex = {}
local distributionRotation = {}

-- Move focused window to center screen and maximize (with toggle)
hs.hotkey.bind(hyper, "u", function()
    local win = hs.window.focusedWindow()
    if not win then
        hs.alert.show("No focused window")
        return
    end

    local allScreens = hs.screen.allScreens()
    if #allScreens < 2 then
        hs.alert.show("Only one screen detected")
        return
    end

    local winId = win:id()

    -- Check if we have a stored frame for this window
    if windowFramesU[winId] then
        -- Restore previous position
        win:setFrame(windowFramesU[winId])
        windowFramesU[winId] = nil
    else
        -- Store current position and move to center screen and maximize
        windowFramesU[winId] = win:frame()
        local centerScreen = hs.screen.primaryScreen()
        win:moveToScreen(centerScreen)
        win:maximize()
    end
end)

-- Distribute all windows of current app across screens (with rotation)
hs.hotkey.bind(hyper, "n", function()
    local currentWin = hs.window.focusedWindow()
    if not currentWin then
        hs.alert.show("No focused window")
        return
    end

    -- Get all windows of the current application
    local app = currentWin:application()
    local appName = app:name()
    local visibleWindows = visibleStandardWindows(app)

    -- Get all screens
    local allScreens = hs.screen.allScreens()

    -- Get or initialize rotation offset for this app
    local rotationOffset = distributionRotation[appName] or 0

    -- Distribute windows across screens with rotation offset
    for i, win in ipairs(visibleWindows) do
        local screenIndex = ((i - 1 + rotationOffset) % #allScreens) + 1
        win:moveToScreen(allScreens[screenIndex])
        win:maximize()
    end

    -- Increment rotation offset for next time
    distributionRotation[appName] = (rotationOffset + 1) % #allScreens

    hs.alert.show("Distributed " .. #visibleWindows .. " windows across " .. #allScreens .. " screens")
end)

-- Cycle to next window of current app, then move to center screen and maximize
hs.hotkey.bind(hyper, "i", function()
    local currentWin = hs.window.focusedWindow()
    if not currentWin then
        hs.alert.show("No focused window")
        return
    end

    -- Get all windows of the current application
    local app = currentWin:application()
    local appName = app:name()
    local visibleWindows = visibleStandardWindows(app)

    -- If more than one window, cycle to the next one -- Get or initialize the last cycled index for this app
    local lastIndex = lastCycledWindowIndex[appName] or 0
    local nextIndex = (lastIndex % #visibleWindows) + 1

    -- Store the next index
    lastCycledWindowIndex[appName] = nextIndex

    -- Focus the next window
    visibleWindows[nextIndex]:focus()

    -- Move to center screen and maximize
    local win = visibleWindows[nextIndex]
    local allScreens = hs.screen.allScreens()
    if #allScreens >= 2 then
        local centerScreen = hs.screen.primaryScreen()
        win:moveToScreen(centerScreen)
    end
    win:maximize()
end)

-- Hyper+key app switching. When the app isn't frontmost, activate it: one call to the
-- app, no window enumeration, and macOS brings its last-used window forward. When it is
-- frontmost, raise its backmost window, so repeated presses cycle through all of them.
local function focusApp(name, launchName)
    local app = hs.application.get(name)
    if not app then
        hs.application.launchOrFocus(launchName or name)
        return
    end

    local front = hs.application.frontmostApplication()
    if not (front and isSameApp(front, app)) then
        app:activate()
        return
    end

    local byId = {}
    for _, win in ipairs(visibleStandardWindows(app)) do
        byId[win:id()] = win
    end
    -- Front-to-back window IDs straight from the window server, no Accessibility calls.
    local ids = hs.window._orderedwinids()
    for i = #ids, 1, -1 do
        local win = byId[ids[i]]
        if win then
            win:raise():focus()
            return
        end
    end
end

-- { key, running app name, name to launch with when it differs }
local appHotkeys = {
    { ";", "Google Chrome" },
    { "j", "Code", "Visual Studio Code" },
    { "k", "Ghostty" },
    { "f", "Finder" },
    { "l", "Slack" },
    { "h", "Hammerspoon" },
    { "d", "Docker Desktop" },
    { "'", "Docker Desktop" },
    { "g", "ChatGPT" },
    { "x", "ChatGPT" },
    { "m", "Mail" },
    { "e", "qemu-system-aarch64" },
    { "s", "Simulator" },
}

for _, entry in ipairs(appHotkeys) do
    hs.hotkey.bind(hyper, entry[1], function() focusApp(entry[2], entry[3]) end)
end

-- Draw a red border around a captured region for a second so it's obvious what was shot.
-- Called after screencapture exits, so the border never lands in the image.
local function flashRect(rect)
    local c = hs.canvas.new(rect)
    c:level(hs.canvas.windowLevels.overlay)
    c:behavior({ "canJoinAllSpaces", "stationary" })
    c:appendElements({
        type = "rectangle",
        action = "stroke",
        strokeColor = { red = 1, green = 0, blue = 0, alpha = 1 },
        strokeWidth = 8,
    })
    c:show()
    hs.timer.doAfter(1, function()
        c:hide(0.2)
        hs.timer.doAfter(0.25, function() c:delete() end)
    end)
end

-- Screenshot collection: the clipboard holds newline-separated paths of everything
-- collected so far, so a single paste hands over every capture in order.
-- hyper+9 starts a group (clears the collection); hyper+1..6 then save to files and
-- append instead of copying an image. hyper+9 again stops the group. hyper+7 appends
-- the center screen at any time. hyper+0 clears.
local captureDir = os.getenv("HOME") .. "/Desktop/hs-captures"
local capturedPaths = {}
local groupActive = false

local function setClipboardToCaptures()
    hs.pasteboard.setContents(table.concat(capturedPaths, "\n"))
end

local function nextCapturePath()
    hs.fs.mkdir(captureDir)
    return string.format("%s/capture-%s-%d.png", captureDir, os.date("%Y%m%d-%H%M%S"), #capturedPaths + 1)
end

local function captureRectToCollection(frame, label)
    local rect = string.format("%d,%d,%d,%d", frame.x, frame.y, frame.w, frame.h)
    local path = nextCapturePath()
    hs.task.new("/usr/sbin/screencapture", function(exitCode)
        if exitCode ~= 0 then
            hs.alert.show("Capture failed (" .. exitCode .. ")")
            return
        end
        table.insert(capturedPaths, path)
        setClipboardToCaptures()
        flashRect(frame)
        hs.alert.show(string.format("%s (%d in group)", label, #capturedPaths))
    end, { "-x", "-R", rect, path }):start()
end

-- Half-screen screenshots: hyper+1..6 captures the matching half to clipboard, or into
-- the group when hyper+9 has started one.
-- Screens sorted left-to-right; each screen contributes two halves (left then right).
-- 1 = screen 1 left, 2 = screen 1 right, 3 = screen 2 left, 4 = screen 2 right, ...
-- Digits pressed within chordWindow seconds of each other combine: consecutive halves merge into one
-- rect (1,2 = all of screen 1), gaps give separate shots (1,2,5,6 = screens 1 and 3).
-- Non-contiguous halves are shot separately and stitched side by side into one image.
local function halfFrame(index)
    local screens = sortedScreens()
    local screenIdx = math.floor((index - 1) / 2) + 1
    local isRight = (index % 2 == 0)
    local screen = screens[screenIdx]
    if not screen then return nil end
    local f = screen:frame()
    local halfW = math.floor(f.w / 2)
    local x = isRight and (f.x + halfW) or f.x
    return { x = x, y = f.y, w = halfW, h = f.h }
end

local function unionFrame(a, b)
    local x1, y1 = math.min(a.x, b.x), math.min(a.y, b.y)
    local x2, y2 = math.max(a.x + a.w, b.x + b.w), math.max(a.y + a.h, b.y + b.h)
    return { x = x1, y = y1, w = x2 - x1, h = y2 - y1 }
end

-- Turn a set of half indices into one frame per run of consecutive indices.
local function chordFrames(indices)
    table.sort(indices)
    local runs = {}
    local run
    for _, i in ipairs(indices) do
        local f = halfFrame(i)
        if not f then
            hs.alert.show("No screen for half " .. i)
        elseif run and i == run.last then
            -- same digit pressed twice; ignore
        elseif run and i == run.last + 1 then
            run.frame = unionFrame(run.frame, f)
            run.last = i
            run.label = run.label .. "," .. i
        else
            run = { frame = f, last = i, label = tostring(i) }
            table.insert(runs, run)
        end
    end
    return runs
end

-- Stitch several PNGs side by side into one image.
local function stitchImages(paths)
    local images, totalW, maxH = {}, 0, 0
    for _, path in ipairs(paths) do
        local img = hs.image.imageFromPath(path)
        if not img then return nil end
        local sz = img:size()
        table.insert(images, { img = img, w = sz.w, h = sz.h })
        totalW = totalW + sz.w
        maxH = math.max(maxH, sz.h)
    end
    local c = hs.canvas.new({ x = 0, y = 0, w = totalW, h = maxH })
    local xOff = 0
    for _, e in ipairs(images) do
        c:appendElements({
            type = "image",
            image = e.img,
            imageScaling = "none",
            frame = { x = xOff, y = 0, w = e.w, h = e.h },
        })
        xOff = xOff + e.w
    end
    local out = c:imageFromCanvas()
    c:delete()
    return out
end

-- Capture each run to a temp file in order, then hand all paths to done().
local function captureRunsToFiles(runs, done)
    local paths = {}
    local function step(i)
        local r = runs[i]
        if not r then return done(paths) end
        local f = r.frame
        local rect = string.format("%d,%d,%d,%d", f.x, f.y, f.w, f.h)
        local path = string.format("%s/part-%s-%d.png", captureDir, os.date("%Y%m%d-%H%M%S"), i)
        hs.task.new("/usr/sbin/screencapture", function(exitCode)
            if exitCode ~= 0 then
                hs.alert.show("Capture failed (" .. exitCode .. ")")
                return
            end
            flashRect(f)
            table.insert(paths, path)
            step(i + 1)
        end, { "-x", "-R", rect, path }):start()
    end
    hs.fs.mkdir(captureDir)
    step(1)
end

local function captureChord(indices)
    local runs = chordFrames(indices)
    if #runs == 0 then return end
    local labels = {}
    for _, r in ipairs(runs) do table.insert(labels, r.label) end
    local label = "Halves " .. table.concat(labels, "+")

    if #runs == 1 and groupActive then
        captureRectToCollection(runs[1].frame, label)
        return
    end

    if #runs == 1 then
        local f = runs[1].frame
        local rect = string.format("%d,%d,%d,%d", f.x, f.y, f.w, f.h)
        hs.task.new("/usr/sbin/screencapture", function(exitCode)
            if exitCode == 0 then
                flashRect(f)
                hs.alert.show(label .. " → clipboard")
            else
                hs.alert.show("Capture failed (" .. exitCode .. ")")
            end
        end, { "-c", "-x", "-R", rect }):start()
        return
    end

    -- Non-contiguous halves: shoot each run, stitch into one image.
    captureRunsToFiles(runs, function(paths)
        local img = stitchImages(paths)
        for _, p in ipairs(paths) do os.remove(p) end
        if not img then
            hs.alert.show("Stitch failed")
            return
        end
        if groupActive then
            local path = nextCapturePath()
            img:saveToFile(path)
            table.insert(capturedPaths, path)
            setClipboardToCaptures()
            hs.alert.show(string.format("%s (%d in group)", label, #capturedPaths))
        else
            hs.pasteboard.writeObjects(img)
            hs.alert.show(label .. " → clipboard")
        end
    end)
end

local chordWindow = 0.8
local pendingHalves = {}
local chordTimer

local function pressHalf(index)
    table.insert(pendingHalves, index)
    if chordTimer then chordTimer:stop() end
    chordTimer = hs.timer.doAfter(chordWindow, function()
        local indices = pendingHalves
        pendingHalves = {}
        chordTimer = nil
        captureChord(indices)
    end)
end

for i = 1, 6 do
    hs.hotkey.bind(hyper, tostring(i), function() pressHalf(i) end)
end

-- Half-screen recordings: hyper+shift+1..6 toggles a video recording of the
-- matching half, same layout as the hyper+1..6 screenshots. First press starts,
-- second press stops, saves the .mov to its own folder on ~/Desktop and copies its
-- path. Clicks are drawn into the video (-k), and every left-click release also saves
-- a screenshot of the recorded half next to the .mov, so the folder doubles as a
-- step-by-step record of the clip.
local hyperShift = { "cmd", "alt", "ctrl", "shift" }
local recordings = {}
-- Per running recording: the captured rect, its folder and the click screenshot count.
local recordingInfo = {}

local function captureClickShots()
    for _, info in pairs(recordingInfo) do
        info.clicks = info.clicks + 1
        local path = string.format("%s/click-%03d-%s.png", info.dir, info.clicks, os.date("%H%M%S"))
        hs.task.new("/usr/sbin/screencapture", nil, { "-x", "-R", info.rect, path }):start()
    end
end

-- While any half recording runs, shift+drag draws a red rectangle on screen so viewers
-- can see what's being pointed at. The drag is swallowed, so apps don't see shift-clicks
-- until recording stops. Each rectangle fades out a few seconds after release.
local annotation = { start = nil, canvas = nil }

local function annotationFrame(a, b)
    return {
        x = math.min(a.x, b.x), y = math.min(a.y, b.y),
        w = math.max(math.abs(a.x - b.x), 1), h = math.max(math.abs(a.y - b.y), 1),
    }
end

local annotationTap = hs.eventtap.new({
    hs.eventtap.event.types.leftMouseDown,
    hs.eventtap.event.types.leftMouseDragged,
    hs.eventtap.event.types.leftMouseUp,
}, function(event)
    local kind = event:getType()
    local types = hs.eventtap.event.types
    local pos = event:location()

    if kind == types.leftMouseUp then captureClickShots() end

    if kind == types.leftMouseDown then
        if not event:getFlags().shift then return false end
        annotation.start = pos
        local c = hs.canvas.new(annotationFrame(pos, pos))
        c:level(hs.canvas.windowLevels.overlay)
        c:behavior({ "canJoinAllSpaces", "stationary" })
        c:clickActivating(false)
        c:appendElements({
            type = "rectangle",
            action = "stroke",
            strokeColor = { red = 1, green = 0, blue = 0, alpha = 1 },
            strokeWidth = 4,
        })
        c:show()
        annotation.canvas = c
        return true
    end

    if not annotation.start then return false end

    if kind == types.leftMouseDragged then
        annotation.canvas:frame(annotationFrame(annotation.start, pos))
    else
        local c = annotation.canvas
        annotation.start, annotation.canvas = nil, nil
        hs.timer.doAfter(3, function()
            c:hide(0.4)
            hs.timer.doAfter(0.5, function() c:delete() end)
        end)
    end
    return true
end)

-- While any half recording runs, keystrokes show as a caption at the bottom of the
-- recorded half (so they're in the video) and go to keys.txt in its folder, each with
-- its time in the clip. Plain typing groups into one caption until a pause or a
-- shortcut; shortcuts like ⌘⇧T get their own. Password fields never reach the tap:
-- macOS secure input blocks event taps while one has focus.
local keyNames = {
    ["return"] = "⏎", padenter = "⏎", delete = "⌫", forwarddelete = "⌦", escape = "⎋",
    tab = "⇥", space = "␣", left = "←", right = "→", up = "↑", down = "↓",
    home = "↖", ["end"] = "↘", pageup = "⇞", pagedown = "⇟",
}
local keyCaption = { text = nil, typing = false, started = 0, last = 0, hideTimer = nil }
local keyCaptionStyle = {
    font = { name = ".AppleSystemUIFont", size = 28 },
    color = { white = 1, alpha = 1 },
    paragraphStyle = { alignment = "center" },
}

-- One keystroke as caption text, and whether it's plain typing that can be grouped.
local function describeKey(event)
    local flags = event:getFlags()
    local name = hs.keycodes.map[event:getKeyCode()] or "?"
    local special = keyNames[name] or (name:match("^f%d+$") and name:upper())
    local mods = (flags.ctrl and "⌃" or "") .. (flags.alt and "⌥" or "")
        .. (flags.shift and "⇧" or "") .. (flags.cmd and "⌘" or "")
    -- ⌥ alone counts as typing: the Norwegian layout types @, $, { and | with it.
    if not special and not flags.cmd and not flags.ctrl then
        local chars = event:getCharacters()
        if chars and chars ~= "" then return chars, true end
    end
    if special == "␣" and mods == "" then return " ", true end
    return mods .. (special or name:upper()), false
end

local function logKeyCaptionTo(info)
    local t = math.max(keyCaption.started - info.started, 0)
    local f = io.open(info.dir .. "/keys.txt", "a")
    if f then
        f:write(string.format("%02d:%04.1f  %s\n", math.floor(t / 60), t % 60, keyCaption.text))
        f:close()
    end
    info.keys = info.keys + 1
end

local function logKeyCaption()
    if not keyCaption.text then return end
    for _, info in pairs(recordingInfo) do logKeyCaptionTo(info) end
end

local function drawKeyCaption()
    local size = hs.drawing.getTextDrawingSize(keyCaption.text, keyCaptionStyle)
    local w, h = math.ceil(size.w) + 40, math.ceil(size.h) + 20
    for _, info in pairs(recordingInfo) do
        local r = info.frame
        local frame = { x = r.x + math.max((r.w - w) / 2, 0), y = r.y + r.h - h - 60, w = math.min(w, r.w), h = h }
        local c = info.keyCanvas
        if not c then
            c = hs.canvas.new(frame)
            c:level(hs.canvas.windowLevels.overlay)
            c:behavior({ "canJoinAllSpaces", "stationary" })
            c:clickActivating(false)
            c:canvasMouseEvents(false, false, false, false)
            info.keyCanvas = c
        end
        c:frame(frame)
        c:replaceElements(
            { type = "rectangle", action = "fill", roundedRectRadii = { xRadius = 12, yRadius = 12 },
              fillColor = { white = 0, alpha = 0.75 } },
            { type = "text", text = hs.styledtext.new(keyCaption.text, keyCaptionStyle),
              frame = { x = 20, y = 10, w = frame.w - 40, h = h - 20 } }
        )
        c:show()
    end
end

local function hideKeyCaptions()
    logKeyCaption()
    keyCaption.text = nil
    for _, info in pairs(recordingInfo) do
        if info.keyCanvas then info.keyCanvas:hide(0.3) end
    end
end

local keyTap = hs.eventtap.new({ hs.eventtap.event.types.keyDown }, function(event)
    if event:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) ~= 0 then
        return false
    end
    local text, typing = describeKey(event)
    local now = hs.timer.secondsSinceEpoch()
    if typing and keyCaption.typing and keyCaption.text and now - keyCaption.last < 1.5 then
        keyCaption.text = (keyCaption.text .. text):sub(-60)
    else
        logKeyCaption()
        keyCaption.text, keyCaption.typing, keyCaption.started = text, typing, now
    end
    keyCaption.last = now
    drawKeyCaption()
    if keyCaption.hideTimer then keyCaption.hideTimer:stop() end
    keyCaption.hideTimer = hs.timer.doAfter(2, hideKeyCaptions)
    return false
end)

local function updateAnnotationTap()
    if next(recordings) then
        annotationTap:start()
        keyTap:start()
    else
        annotationTap:stop()
        keyTap:stop()
    end
end

local function toggleRecordHalf(index)
    local active = recordings[index]
    if active then
        -- screencapture finalizes the movie on SIGINT; the exit callback reports it.
        active:interrupt()
        return
    end

    local screens = sortedScreens()
    local screenIdx = math.floor((index - 1) / 2) + 1
    local isRight = (index % 2 == 0)
    local screen = screens[screenIdx]
    if not screen then
        hs.alert.show("No screen at index " .. screenIdx)
        return
    end
    local f = screen:frame()
    local halfW = math.floor(f.w / 2)
    local x = isRight and (f.x + halfW) or f.x
    local rect = string.format("%d,%d,%d,%d", x, f.y, halfW, f.h)
    local dir = string.format("%s/Desktop/recording-half%d-%s",
        os.getenv("HOME"), index, os.date("%Y%m%d-%H%M%S"))
    hs.fs.mkdir(dir)
    local path = dir .. "/recording.mov"
    recordingInfo[index] = {
        rect = rect, dir = dir, clicks = 0, keys = 0,
        frame = { x = x, y = f.y, w = halfW, h = f.h }, started = hs.timer.secondsSinceEpoch(),
    }

    recordings[index] = hs.task.new("/usr/sbin/screencapture", function(exitCode)
        local info = recordingInfo[index]
        local clicks = info.clicks
        if keyCaption.text then logKeyCaptionTo(info) end
        if info.keyCanvas then info.keyCanvas:delete() end
        recordings[index], recordingInfo[index] = nil, nil
        if not next(recordingInfo) then keyCaption.text = nil end
        updateAnnotationTap()
        if exitCode == 0 then
            hs.pasteboard.setContents(path)
            hs.alert.show(string.format("Half %d recording saved with %d click shots and %d key entries (path copied)",
                index, clicks, info.keys))
        else
            hs.alert.show("Recording failed (" .. exitCode .. ")")
        end
    end, { "-v", "-k", "-R", rect, path }):start()
    updateAnnotationTap()
    hs.alert.show("Recording half " .. index .. "… shift+drag to highlight, press again to stop")
end

for i = 1, 6 do
    hs.hotkey.bind(hyperShift, tostring(i), function() toggleRecordHalf(i) end)
end

hs.hotkey.bind(hyper, "9", function()
    if groupActive then
        groupActive = false
        setClipboardToCaptures()
        hs.alert.show(string.format("Group done: %d capture%s on clipboard", #capturedPaths, #capturedPaths == 1 and "" or "s"))
    else
        groupActive = true
        capturedPaths = {}
        setClipboardToCaptures()
        hs.alert.show("Group started: hyper+1..6 to capture, hyper+9 to stop")
    end
end)

hs.hotkey.bind(hyper, "7", function()
    local screen = hs.screen.primaryScreen()
    if not screen then
        hs.alert.show("No center screen")
        return
    end
    captureRectToCollection(screen:fullFrame(), "Captured center screen")
end)

hs.hotkey.bind(hyper, "0", function()
    local count = #capturedPaths
    capturedPaths = {}
    groupActive = false
    setClipboardToCaptures()
    hs.alert.show(string.format("Cleared %d capture%s", count, count == 1 and "" or "s"))
end)

-- hyper+c: open the Sectioned overlay to pick a region to screenshot or record; c again
-- inside the overlay repeats the last action on the last region. The URL launches Sectioned
-- first if it isn't running; pressing again closes the overlay or stops a recording.
hs.hotkey.bind(hyper, "c", function()
    hs.urlevent.openURL("sectioned://capture")
end)

-- hyper+§: arrange Chrome windows in a 3-column split on the leftmost screen.
-- Repeated presses rotate which windows occupy the slots (deterministic).
-- § is the ISO section key, bound by keycode (10).
local chromeRotation = 0
hs.hotkey.bind(hyper, 10, function()
    local chrome = hs.application.get("Google Chrome")
    if not chrome then
        hs.alert.show("Chrome not running")
        return
    end

    local windows = visibleStandardWindows(chrome)
    if #windows == 0 then
        hs.alert.show("No Chrome windows")
        return
    end

    local screen = sortedScreens()[1]
    local f = screen:frame()
    local colW = math.floor(f.w / 3)

    local slots = math.min(3, #windows)
    for slot = 1, slots do
        local idx = ((chromeRotation + slot - 1) % #windows) + 1
        local w = windows[idx]
        w:moveToScreen(screen)
        w:setFrame({
            x = f.x + colW * (slot - 1),
            y = f.y,
            w = (slot == 3) and (f.w - colW * 2) or colW,
            h = f.h,
        })
        w:raise()
    end

    chromeRotation = (chromeRotation + 1) % #windows
    hs.alert.show("Chrome split (rotation " .. chromeRotation .. "/" .. #windows .. ")")
end)

-- hyper+t: tile every window of the frontmost app across screen halves.
-- Halves run left-to-right across screens (screen 1 left, screen 1 right,
-- screen 2 left, ...), same ordering as the hyper+number screenshot bindings.
-- More windows than halves wraps around, stacking the extras.
local function screenHalves()
    local halves = {}
    for _, screen in ipairs(sortedScreens()) do
        local f = screen:frame()
        local halfW = math.floor(f.w / 2)
        table.insert(halves, { screen = screen, frame = { x = f.x, y = f.y, w = halfW, h = f.h } })
        table.insert(halves, { screen = screen, frame = { x = f.x + halfW, y = f.y, w = f.w - halfW, h = f.h } })
    end
    return halves
end

hs.hotkey.bind(hyper, "t", function()
    local focused = hs.window.focusedWindow()
    if not focused then
        hs.alert.show("No focused window")
        return
    end

    local app = focused:application()
    local windows = visibleStandardWindows(app)
    if #windows == 0 then
        hs.alert.show("No windows to tile")
        return
    end

    local halves = screenHalves()
    for i, win in ipairs(windows) do
        local half = halves[((i - 1) % #halves) + 1]
        win:moveToScreen(half.screen)
        win:setFrame(half.frame)
        win:raise()
    end

    hs.alert.show(string.format("Tiled %d %s windows across %d halves", #windows, app:name(), #halves))
end)

-- hyper+o: tile every window of the frontmost app on the screen it already lives on.
-- Up to three windows go side by side as columns; four or more fall into the squarest
-- grid that fits them, filled left-to-right then top-to-bottom. Nothing moves between
-- screens, so this is the single-screen counterpart to hyper+t.
local function gridShape(count)
    if count <= 3 then
        return count, 1
    end
    local cols = math.ceil(math.sqrt(count))
    return cols, math.ceil(count / cols)
end

hs.hotkey.bind(hyper, "o", function()
    local focused = hs.window.focusedWindow()
    if not focused then
        hs.alert.show("No focused window")
        return
    end

    local app = focused:application()
    local windows = visibleStandardWindows(app)
    if #windows == 0 then
        hs.alert.show("No windows to tile")
        return
    end

    -- The focused window's screen, not the primary one: tile where the eyes already are.
    local screen = focused:screen()
    local f = screen:frame()
    local cols, rows = gridShape(#windows)
    local cellW = math.floor(f.w / cols)
    local cellH = math.floor(f.h / rows)

    for i, win in ipairs(windows) do
        local col = (i - 1) % cols
        local row = math.floor((i - 1) / cols)
        -- Windows parked on another screen get pulled in first; setFrame alone is
        -- unreliable across a screen boundary.
        win:moveToScreen(screen)
        -- The right column and bottom row absorb the rounding remainder so the
        -- tiling covers the full frame instead of leaving a sliver of desktop.
        win:setFrame({
            x = f.x + cellW * col,
            y = f.y + cellH * row,
            w = (col == cols - 1) and (f.w - cellW * col) or cellW,
            h = (row == rows - 1) and (f.h - cellH * row) or cellH,
        })
        win:raise()
    end

    hs.alert.show(string.format("Tiled %d %s windows in %dx%d", #windows, app:name(), cols, rows))
end)

-- hyper+p: PromptBox, a floating editor for writing prompts to terminal agents.
-- Remembers the window that was focused, opens PromptBox on that window's screen, and gives
-- focus back when PromptBox hides. ⌘↩ in PromptBox puts the prompt on the clipboard and
-- sends promptbox-paste, which pastes it into that window. Press hyper+p again to hide.
local promptBoxBundleID = "no.devda.PromptBox"
local promptBoxTarget = nil

hs.hotkey.bind(hyper, "p", function()
    local front = hs.application.frontmostApplication()
    if front and front:bundleID() == promptBoxBundleID then
        hs.urlevent.openURL("promptbox://hide")
        return
    end
    promptBoxTarget = hs.window.focusedWindow()
    local url = "promptbox://show"
    if promptBoxTarget then
        local f = promptBoxTarget:frame()
        url = string.format("%s?x=%d&y=%d", url, f.x + f.w / 2, f.y + f.h / 2)
    end
    hs.urlevent.openURL(url)
end)

local function refocusPromptBoxTarget()
    if not promptBoxTarget then return false end
    return pcall(function() promptBoxTarget:focus() end)
end

hs.urlevent.bind("promptbox-closed", function()
    refocusPromptBoxTarget()
end)

hs.urlevent.bind("promptbox-paste", function()
    if refocusPromptBoxTarget() then
        hs.timer.doAfter(0.15, function() hs.eventtap.keyStroke({ "cmd" }, "v", 0) end)
    end
end)

-- Replace the selected text with the output of a stdin→stdout script.
-- Copies the selection, runs it through the script, pastes the result over the
-- selection, then puts the original clipboard back.
-- opts: { working = "...", unchanged = "...", done = "...", name = "..." }
local function replaceSelectionVia(script, opts)
    local savedClipboard = hs.pasteboard.getContents()
    local changeCount = hs.pasteboard.changeCount()

    hs.eventtap.keyStroke({ "cmd" }, "c", 0)

    -- Give the app a moment to put the selection on the clipboard.
    hs.timer.doAfter(0.2, function()
        local text = hs.pasteboard.getContents()
        if hs.pasteboard.changeCount() == changeCount or not text or text == "" then
            hs.alert.show("No text selected")
            return
        end

        hs.alert.show(opts.working)
        local stdout = {}
        local task = hs.task.new("/bin/zsh", function(exitCode, _, stderr)
            local result = table.concat(stdout)
            if exitCode ~= 0 or result == "" then
                hs.alert.show(opts.name .. " failed (" .. exitCode .. ")")
                print(opts.name .. " stderr: " .. tostring(stderr))
                hs.pasteboard.setContents(savedClipboard)
                return
            end
            -- Model output ends with a newline the selection didn't have.
            result = result:gsub("\n$", "")
            if result == text then
                hs.alert.show(opts.unchanged)
                hs.pasteboard.setContents(savedClipboard)
                return
            end
            hs.pasteboard.setContents(result)
            hs.eventtap.keyStroke({ "cmd" }, "v", 0)
            hs.alert.show(opts.done)
            hs.timer.doAfter(0.3, function()
                if savedClipboard then hs.pasteboard.setContents(savedClipboard) end
            end)
        end, function(_, out)
            table.insert(stdout, out)
            return true
        end, { "-lc", "exec " .. script })
        task:setInput(text)
        task:start()
        task:closeInput()
    end)
end

-- hyper+y: fix typos in the selected text via scripts/fix-typos
-- (claude -p with a fix-typos-only system prompt).
hs.hotkey.bind(hyper, "y", function()
    replaceSelectionVia(os.getenv("HOME") .. "/dotfiles/scripts/fix-typos", {
        name = "fix-typos",
        working = "Fixing typos…",
        unchanged = "No typos found",
        done = "Typos fixed",
    })
end)

-- hyper+shift+y: translate the selected English text to Norwegian via
-- scripts/translate-no.
hs.hotkey.bind(hyperShift, "y", function()
    replaceSelectionVia(os.getenv("HOME") .. "/dotfiles/scripts/translate-no", {
        name = "translate-no",
        working = "Translating to Norwegian…",
        unchanged = "Already Norwegian",
        done = "Translated",
    })
end)

-- Web apps in their own Chrome app windows, one hotkey each. A press focuses the app's
-- window when one is open (also one Hammerspoon didn't open, found by URL), otherwise
-- opens a new one where the last one was, monitor included. Each app's window id and
-- frame live in hs.settings, so they survive a Hammerspoon reload or restart.
--
-- To add an app, add a line: { mods, key, name, url }. The name keys its saved state.
local webApps = {
    { hyperShift, "t", "tasks", "https://tasks.hex.smartdok.dev/" },
    { hyperShift, "c", "calendar", "https://calendar.google.com/calendar/u/0/r" },
}

local webAppState = {} -- name -> { watcher, poll }, file-level so neither is garbage-collected

local function settingsKey(app, field)
    return "webapp." .. app.name .. "." .. field
end

local function trackedWindow(app)
    local id = hs.settings.get(settingsKey(app, "windowId"))
    return id and hs.window.get(id) or nil
end

-- Save the frame on every move or resize of the app's window. A per-window watcher, so
-- no other window's events reach Hammerspoon.
local function trackWindow(app, win)
    local state = webAppState[app.name]
    hs.settings.set(settingsKey(app, "windowId"), win:id())
    if state.watcher then state.watcher:stop() end
    state.watcher = win:newWatcher(function(w)
        local f = w:frame()
        hs.settings.set(settingsKey(app, "frame"), { x = f.x, y = f.y, w = f.w, h = f.h })
    end)
    state.watcher:start({ hs.uielement.watcher.windowMoved, hs.uielement.watcher.windowResized })
end

-- The saved frame, unless it no longer overlaps any screen (a monitor unplugged).
local function savedFrame(app)
    local saved = hs.settings.get(settingsKey(app, "frame"))
    if not saved then return nil end
    local rect = hs.geometry.rect(saved.x, saved.y, saved.w, saved.h)
    for _, screen in ipairs(hs.screen.allScreens()) do
        local overlap = screen:frame():intersect(rect)
        if overlap.w > 0 and overlap.h > 0 then return rect end
    end
    return nil
end

-- A window Hammerspoon didn't open (or lost track of): ask Chrome which windows show
-- the app's URL, then match one to its Hammerspoon window by bounds. Skipped when
-- Chrome isn't running, since `tell application` would launch it.
local function findOpenWindow(app)
    local chrome = hs.application.get("Google Chrome")
    if not chrome then return nil end
    local prefix = app.url:gsub("/$", "")
    local ok, bounds = hs.osascript.applescript([[
        tell application "Google Chrome"
            set found to {}
            repeat with w in windows
                if URL of active tab of w starts with "]] .. prefix .. [[" then
                    set end of found to bounds of w
                end if
            end repeat
            return found
        end tell]])
    if not ok or type(bounds) ~= "table" then return nil end
    local function near(a, b) return math.abs(a - b) <= 4 end
    for _, b in ipairs(bounds) do
        for _, win in ipairs(chrome:allWindows()) do
            local f = win:frame()
            if near(f.x, b[1]) and near(f.y, b[2]) and near(f.x + f.w, b[3]) and near(f.y + f.h, b[4]) then
                return win
            end
        end
    end
    return nil
end

local function chromeWindowIds()
    local ids = {}
    local chrome = hs.application.get("Google Chrome")
    for _, win in ipairs(chrome and chrome:allWindows() or {}) do
        ids[win:id()] = true
    end
    return ids
end

-- Pick the new window out of Chrome's list once it appears, then move it into place.
local function openWindow(app)
    local state = webAppState[app.name]
    local before = chromeWindowIds()
    hs.task.new("/usr/bin/open", nil,
        { "-na", "Google Chrome", "--args", "--app=" .. app.url }):start()
    local tries = 0
    if state.poll then state.poll:stop() end
    state.poll = hs.timer.doEvery(0.1, function()
        tries = tries + 1
        local chrome = hs.application.get("Google Chrome")
        for _, win in ipairs(chrome and chrome:allWindows() or {}) do
            if not before[win:id()] and win:isStandard() then
                state.poll:stop()
                local frame = savedFrame(app)
                if frame then win:setFrame(frame, 0) end
                trackWindow(app, win)
                win:focus()
                return
            end
        end
        if tries >= 100 then state.poll:stop() end
    end)
end

local function showWebApp(app)
    local win = trackedWindow(app)
    if not win then
        win = findOpenWindow(app)
        if win then trackWindow(app, win) end
    end
    if win then
        win:focus()
    else
        openWindow(app)
    end
end

for _, entry in ipairs(webApps) do
    local app = { mods = entry[1], key = entry[2], name = entry[3], url = entry[4] }
    webAppState[app.name] = {}
    local open = trackedWindow(app)
    if open then trackWindow(app, open) end
    hs.hotkey.bind(app.mods, app.key, function() showWebApp(app) end)
end

hs.alert.show("Config loaded")
