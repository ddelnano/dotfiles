-- Rex config (https://www.superlogical.com/rex), made to behave like
-- .tmux.conf + vim-tmux-navigator. Linked to ~/.config/rex/init.lua by the
-- Makefile. Rex doesn't watch this file: run `rex config reload` (or
-- ctrl+b r) after editing.

-- Smart pane switching with awareness of Vim splits, a la vim-tmux-navigator.
-- When the focused terminal is running Vim, ctrl+hjkl falls through to it
-- (vim moves between its own splits and calls `rex focus` at the edge, see
-- vim/rex.vim). Otherwise Rex moves focus to the neighboring pane.

local terminal = "com.superlogical.terminal"

-- Same set as tmux's is_vim regex: g?(view|n?vim?x?)(diff)?
local function is_vim_name(name)
  name = (name or ""):match("[^/]*$"):gsub("^g", ""):gsub("diff$", "")
  return name == "view" or name:match("^n?vim?x?$") ~= nil
end

local function is_vim(block_id)
  local p = rex.block.call(terminal, "process", { block_id = block_id })
  local fg = p and p.foreground
  if not fg then return false end
  return is_vim_name(fg.argv0) or is_vim_name(fg.name)
end

local function navigate(direction)
  return function(ctx)
    if is_vim(ctx.block_id) then return false end -- send the key to Vim
    rex.session.focus_direction{ direction = direction }
    return true
  end
end

rex.bind("ctrl+h", navigate("left"))
rex.bind("ctrl+j", navigate("down"))
rex.bind("ctrl+k", navigate("up"))
rex.bind("ctrl+l", navigate("right"))

-- Leader key sequences, mirroring tmux's default C-b prefix and its default
-- bindings. % and " are shift+5 and shift+' on a US layout.
local leader = "ctrl+b>"
rex.bind(leader .. "shift+5", "pane.split", { direction = "right" })
rex.bind(leader .. "shift+'", "pane.split", { direction = "down" })
rex.bind(leader .. "z", "pane.zoom")
rex.bind(leader .. "x", "pane.close")
rex.bind(leader .. "o", "pane.focus_next")
rex.bind(leader .. "c", "client.tab.new")
rex.bind(leader .. "t", "client.tab.new")
rex.bind(leader .. "n", "client.tab.next")
rex.bind(leader .. "p", "client.tab.previous")
rex.bind(leader .. ",", "client.tab.rename")
rex.bind(leader .. "shift+7", "client.tab.close") -- &
-- Last session, like tmux's prefix L (switch-client -l).
--
-- How Rex runs these actions:
-- * Rex for Mac runs every action from the Mac's own init.lua, even for a
--   session on another host. Then ctx.server is that host's label (such as
--   "10.145.13.230"), and ctx.client_id is the app's ID on the Mac's server.
-- * Rex for iOS has no bundled server, so its actions run in the init.lua of
--   the server that owns the session, and ctx.server is absent.
-- * rex.call goes to the server that owns the current session, not the one
--   running this Lua. So from a remote session, the Mac's own server can't be
--   reached with rex.call.
-- * session.select only finds sessions on the server the request comes
--   through, so the switch has to go through the server that owns the target.
-- * The app has a different client ID on each server it's connected to.
--
-- So we record {server, session}, with "" meaning the server running this Lua,
-- and switch by asking the app, through the owning server, to show it.
--
-- Only switches made through these bindings are seen: Rex sends no event when
-- the app changes session, so sidebar clicks are missed.
--
-- WORKAROUNDS FOR THE MAC'S OLDER REX (clean up once it's upgraded)
-- Written against Rex for Mac 1.0.1-preview.1, whose bundled server and CLI
-- are 0.1.0-preview.20 (API revision 16). The Linux server is 1.0.1 (API 31).
-- Check with `rex version` on the Mac. The older server's Lua only has
-- rex.client.queue: rex.client.perform and rex.client.inspect, which the 1.0
-- docs say always go to the server running the Lua, are missing. Without them,
-- the only way to reach the Mac's own server from a remote session is the
-- rex CLI on this machine, run with rex.exec. That's what these are for:
-- 1. rex_bin: actions run with the Rex server's PATH, which doesn't include
--    the CLI, so it's looked up by full path (app bundle on the Mac,
--    /usr/bin/rex on Linux).
-- 2. list_on(""): `rex ls` / `rex client ls` through the CLI. With 1.0, use
--    rex.client.inspect() for our label, and drop the session check for ""
--    (let session.select fail instead).
-- 3. select_on(""): `rex -C <client> do session.select` through
--    rex.exec.start, detached so the app isn't asked to switch while it's
--    still waiting on this action. With 1.0, try
--    rex.client.perform{ action = "session.select", args = { session_id = ... } }.
-- 4. The CLI fallback for other servers (rex -S HOST) when rex.server(HOST)
--    isn't available: an action run from the CLI, not from the app, gets no
--    server list. It's slow (a new ssh connection per call) but only used
--    then. It isn't specific to the old version, so it can probably stay.
-- After upgrading, test from a remote session and a local one before deleting
-- anything: none of the 1.0 replacements have been tried here.
local last_file = os.getenv("HOME") .. "/.cache/rex-last-session"

local function here(ctx)
  return { server = ctx.server or "", session = ctx.session_id }
end

local function read_last()
  local f = io.open(last_file, "r")
  if not f then return nil end
  local server, session = (f:read("*l") or ""):match("^(%S*)\t(session:%S+)$")
  f:close()
  if session then return { server = server, session = session } end
end

local function write_last(loc)
  if not loc.session then return end
  local f = io.open(last_file, "w")
  if not f then return end
  f:write(loc.server, "\t", loc.session, "\n")
  f:close()
end

local function same(a, b)
  return a.server == b.server and a.session == b.session
end

-- Workaround 1: the rex CLI by full path.
local rex_bin = (function()
  local home = os.getenv("HOME")
  for _, path in ipairs({
    home .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
    "/usr/bin/rex", "/usr/local/bin/rex", "/opt/homebrew/bin/rex", home .. "/.local/bin/rex",
  }) do
    local f = io.open(path, "r")
    if f then f:close(); return path end
  end
  return "rex"
end)()

local function rex_argv(server, ...)
  local argv = { rex_bin }
  if server ~= "" then argv[#argv + 1] = "-S"; argv[#argv + 1] = server end
  for _, a in ipairs({ ... }) do argv[#argv + 1] = a end
  return argv
end

-- Sessions or clients ("sessions" or "clients") on a server. Other servers
-- answer through rex.server, over the app's existing connection.
local function list_on(server, what)
  local ok, srv = true, nil
  if server ~= "" then ok, srv = pcall(rex.server, server) end
  if server == "" or not ok then
    -- Workarounds 2 and 4: the CLI.
    local args = what == "sessions" and { "ls", "--json" } or { "client", "ls", "--json" }
    local r = rex.exec(rex_argv(server, unpack(args)))
    if not (r and r.ok) then return {} end
    return (rex.json.decode(r.stdout) or {})[what] or {}
  end
  local r = srv.call(what == "sessions" and "session.list" or "client.list")
  return (r or {})[what] or {}
end

-- The app's client ID on a server: find its label from its ID here, then the
-- connected app with that label there.
local function app_on(server, client_id)
  if server == "" then return client_id end
  local label
  for _, c in ipairs(list_on("", "clients")) do
    if c.client_id == client_id then label = c.info and c.info.label end
  end
  if not label then return end
  for _, c in ipairs(list_on(server, "clients")) do
    local info = c.info or {}
    if info.kind == "app" and info.label == label and c.connection_state ~= "lost" then
      return c.client_id
    end
  end
end

-- Whether the remembered session still exists on its server.
local function exists(loc)
  for _, s in ipairs(list_on(loc.server, "sessions")) do
    if s.session_id == loc.session then return true end
  end
  return false
end

-- Ask the app, through the server that owns the session, to show it.
local function select_on(server, client, session)
  local ok, srv = true, nil
  if server ~= "" then ok, srv = pcall(rex.server, server) end
  if server == "" or not ok then
    -- Workarounds 3 and 4: the CLI, detached.
    local _, err = rex.exec.start(rex_argv(server, "-C", client, "do", "session.select",
      "session_id=" .. session), { detach = true })
    return err
  end
  local _, err = srv.call("client.perform", {
    client_id = client, action = "session.select", args = { session_id = session },
  })
  return err
end

-- Record the session being left, then run the app's own session action.
-- This has to be an action: rex.client.queue doesn't work in a bound function.
rex.action{
  name = "remember_session",
  title = "Remember Session, Then",
  args = { then_action = "string" },
  run = function(ctx, args)
    write_last(here(ctx))
    rex.client.queue(args.then_action)
  end,
}

rex.action{
  name = "last_session",
  title = "Go to Last Session",
  keywords = "previous recent toggle tmux",
  run = function(ctx)
    local cur, prev = here(ctx), read_last()
    if not prev or same(prev, cur) or not exists(prev) then return end
    local client = app_on(prev.server, ctx.client_id)
    if not client then error("no Rex app found on " .. prev.server, 0) end
    local err = select_on(prev.server, client, prev.session)
    if err then error(err, 0) end
    write_last(cur)
  end,
}

local function remembering(client_action)
  return "remember_session", { then_action = client_action }
end
rex.bind(leader .. "s", remembering("session.switch"))
rex.bind(leader .. "f", remembering("session.switch")) -- closest thing to tmux-sessionizer
rex.bind(leader .. "shift+9", remembering("session.next"))     -- tmux prefix )
rex.bind(leader .. "shift+0", remembering("session.previous")) -- tmux prefix (
rex.bind(leader .. "shift+s", remembering("session.new"))
rex.bind(leader .. "shift+l", "last_session")
-- Mac only: back through pane history across sessions and hosts (sees sidebar clicks).
rex.bind(leader .. "-", "client.navigate.back")
rex.bind(leader .. "shift+4", "session.rename") -- $
rex.bind(leader .. "shift+x", "session.close")
rex.bind(leader .. "r", "client.config.reload")
for i = 1, 9 do
  rex.bind(leader .. i, "client.tab.goto", { index = i })
end

-- Poor man's copy mode (tmux's prefix [): open the focused pane's screen
-- read-only in vim, zoomed to fill the window, and yank with vim motions.
-- Visual-mode y also copies to the system clipboard via OSC 52 (like the
-- copy-pipe to ~/.bin/pbcopy in .tmux.conf). Quitting vim closes the pane.
-- Rex only exposes the visible screen, not scrollback.
local osc52_yank =
  [[+vnoremap y y:call echoraw("\e]52;c;" . system("base64 -w0", @") . "\x07")<CR>]]

rex.action{
  name = "copy_mode",
  title = "Open Screen in Vim",
  run = function(ctx)
    local screen, err = rex.block.call(terminal, "format", {
      block_id = ctx.block_id,
      format = "text",
      trim = true,
      unwrap = true,
    })
    if screen == nil then error(err, 0) end

    local path = os.tmpname()
    local f = assert(io.open(path, "w"))
    f:write(screen.content)
    f:close()

    local split, split_err = rex.session.new_split{
      anchor_block_id = ctx.block_id,
      direction = "horizontal",
      side = "after",
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = {
          -- vim directly (not via sh) so the vim check above sees it.
          command = {
            "vim", "-R", "-n", "+normal G",
            "+autocmd VimLeave * call delete('" .. path .. "')",
            osc52_yank,
            path,
          },
        },
      },
    }
    if split == nil then error(split_err, 0) end
    rex.session.zoom_block{ block_id = split.block_ids[1], zoom = true }
  end,
}
rex.bind(leader .. "[", "copy_mode")
-- Press ctrl+b twice to send one to the terminal (tmux's send-prefix).
rex.bind("ctrl+b>ctrl+b", "pane.send_key", { key = "ctrl+b" })
