local actions = require("actions")

local function dismissNotificationBanners()
  local app = hs.application.get("com.apple.notificationcenterui")
  if not app then
    return
  end

  local banners = {}
  local function collect(element)
    -- Notification Center history reuses the same notification subroles.
    if element:attributeValue("AXIdentifier") == "AXNotificationListItems" then
      return
    end
    local subrole = element:attributeValue("AXSubrole")
    if subrole == "AXNotificationCenterBanner" or subrole == "AXNotificationCenterAlert" then
      banners[#banners + 1] = element
      return
    end
    for _, child in ipairs(element:attributeValue("AXChildren") or {}) do
      collect(child)
    end
  end

  local root = hs.axuielement.applicationElement(app)
  for _, window in ipairs(root:attributeValue("AXWindows") or {}) do
    if window:attributeValue("AXSubrole") == "AXSystemDialog" then
      collect(window)
    end
  end
  for _, banner in ipairs(banners) do
    for _, action in ipairs(banner:actionNames() or {}) do
      if action == "AXClose" or action:match("^Name:Close\n") then
        banner:performAction(action)
        break
      end
    end
  end
end

-- Applications and commands carried over from AeroSpace.
actions.bind({
  { modifiers = { "alt" }, key = "g", action = actions.openApp, args = { "Google Chrome" } },
  {
    modifiers = { "alt", "shift" },
    key = "g",
    action = function()
      local chrome = hs.application.get("com.google.Chrome")
      if not chrome then
        actions.run("open", { "-b", "com.google.Chrome", "--args", "--profile-directory=Profile 1" })
      elseif not chrome:selectMenuItem({ "Profiles", "Anatoli" }) then
        hs.alert.show("Chrome profile not found: Anatoli")
      end
    end,
  },
  {
    modifiers = { "alt" },
    key = "t",
    action = actions.run,
    args = { "osascript", { "-e", 'tell application "Ghostty" to activate' } },
  },
  {
    modifiers = { "alt", "shift" },
    key = "t",
    action = actions.run,
    args = {
      "open",
      {
        "-na", "Ghostty.app", "--args", "--window-save-state=never", "--title=tmux-init",
        "-e", "/usr/bin/env", "PATH=" .. actions.homebrewPath, "zsh", "-lc",
        "exec tmux new-session -A -s init",
      },
    },
  },
  {
    modifiers = { "alt", "shift" },
    key = "o",
    action = actions.run,
    args = {
      "open",
      {
        "-na", "Ghostty.app", "--args", "--window-save-state=never", "--title=ssh-tunnel",
        "-e", "/usr/bin/env", "bash", hs.configdir .. "/ssh-tunnel.sh",
      },
    },
  },
  {
    modifiers = { "alt", "shift" },
    key = "escape",
    action = actions.run,
    args = {
      "open",
      {
        "-na", "Ghostty.app", "--args", "--window-save-state=never", "--title=btop",
        "-e", "/opt/homebrew/bin/btop",
      },
    },
  },
  {
    modifiers = { "alt", "shift" },
    key = "c",
    action = actions.run,
    args = { "zsh", { "-ic", "clipssh" } },
  },
  { modifiers = { "alt" }, key = "m", action = actions.openApp, args = { "Spotify" } },
  { modifiers = { "alt" }, key = "v", action = actions.openApp, args = { "WhatsApp" } },
  { modifiers = { "alt" }, key = "s", action = actions.openApp, args = { "Slack" } },
  { modifiers = { "alt" }, key = "y", action = actions.openApp, args = { "YouTube" } },
  { modifiers = { "alt" }, key = "f", action = actions.openApp, args = { "Finder" } },
  {
    modifiers = { "cmd", "alt", "shift" },
    key = "l",
    action = actions.run,
    args = {
      "open",
      { "-a", "Google Chrome", os.getenv("HOME") .. "/.private/redirect1.html" },
    },
  },
  {
    modifiers = { "ctrl", "cmd", "alt", "shift" },
    key = "l",
    action = actions.run,
    args = {
      "open",
      { "-a", "Google Chrome", os.getenv("HOME") .. "/.private/redirect2.html" },
    },
  },
  {
    modifiers = { "alt", "shift" },
    key = "s",
    action = actions.run,
    args = { "screencapture", { "-i", "-c" } },
  },
  { modifiers = { "alt", "shift" }, key = "n", action = dismissNotificationBanners },
  { modifiers = { "alt" }, key = "pageup", action = actions.cycleOutput, args = { -1 }, repeatable = true },
  { modifiers = { "alt" }, key = "pagedown", action = actions.cycleOutput, args = { 1 }, repeatable = true },
})

actions.startWatchers()
