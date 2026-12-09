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
-- Last session, like tmux's prefix L (switch-client -l). Rex for Mac runs
-- every action from its own init.lua, even for remote sessions, and sets
-- ctx.server to the remote server. So we record {server, session} pairs and
-- can jump between hosts. iOS runs actions on the session's server, where
-- ctx.server is absent. Only switches made through these bindings are seen:
-- Rex sends no event when the app changes session, so sidebar clicks are missed.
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

-- Whether the remembered session still exists on its server.
local function exists(loc)
  local call = rex.call
  if loc.server ~= "" then
    local ok, srv = pcall(rex.server, loc.server)
    if not ok then return false end
    call = srv.call
  end
  for _, s in ipairs((call("session.list") or {}).sessions or {}) do
    if s.session_id == loc.session then return true end
  end
  return false
end

-- Record the session being left, then run the app's own session action.
local function remembering(client_action)
  return function(ctx)
    write_last(here(ctx))
    rex.client.queue(client_action)
    return true
  end
end

rex.action{
  name = "last_session",
  title = "Go to Last Session",
  keywords = "previous recent toggle tmux",
  run = function(ctx)
    local cur, prev = here(ctx), read_last()
    if not prev or same(prev, cur) or not exists(prev) then return end
    write_last(cur)
    -- If session.select can't reach another host's session on the Mac,
    -- uncomment this to connect to that host first:
    -- if prev.server ~= cur.server and prev.server ~= "" then
    --   rex.client.queue("client.host.connect", { host = prev.server })
    -- end
    rex.client.queue("session.select", { session_id = prev.session })
  end,
}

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
