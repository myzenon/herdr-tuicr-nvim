-- herdr-tuicr-nvim: Neovim side of a tuicr review.
--
-- tuicr shows only the change; Neovim comments freely. A review here has two parts:
--   diff  tuicr's own session (uncommitted / commits / PR): comments on changed files,
--         shown in tuicr and Neovim
--   free  the repo's all-files tuicr session (`tuicr -A`): Neovim's comments on any other
--         file, shown in Neovim only. Neovim runs its tuicr in a background herdr tab
--         when it needs to write to it.
-- Each comment goes to one fixed place by file; send sends both and clears both.
--   * nvim opened from tuicr (`e`) attaches to that review automatically
--   * :ReviewSession attaches to an existing review or starts a new one
-- Without an attached review, commenting does nothing but tell you so.
-- Background tuicr panes this nvim started are closed when it exits; unsent comments stay
-- in the tuicr session and come back when the same review is started again.
local M = {}

M.config = {
  sign = "󰆉", -- gutter marker on the first commented line
  max_width = 80, -- widest the comment box gets
  hl = { border = "DiagnosticInfo", text = "Normal", sign = "DiagnosticInfo" },
}

-- the attached review: { root, diff = part?, free = part?, starting_free? }
-- part = { session (json path), slug, label, pane?, agent? }
M.review = nil

local ns = vim.api.nvim_create_namespace("herdr_tuicr")
local state_dir = (vim.env.XDG_STATE_HOME or (vim.env.HOME .. "/.local/state")) .. "/herdr-tuicr-nvim"
-- plugin repo root (this file is <root>/lua/herdr_tuicr/init.lua), where scripts/ lives
local plugin_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
-- background tuicr panes started by this nvim, closed when it exits: { [pane_id] = true }
local owned_panes = {}
-- token of a "New: …" diff review still starting; a newer choice replaces it
local pending

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "Review" })
end

-- run a command; returns stdout on success, or nil and the error text
local function run(cmd)
  local ok, r = pcall(function()
    return vim.system(cmd, { text = true }):wait()
  end)
  if not ok then
    return nil, tostring(r)
  end
  if r.code ~= 0 then
    return nil, vim.trim(r.stderr or "")
  end
  return r.stdout
end

local function decode(s)
  local ok, v = pcall(vim.json.decode, s or "")
  return ok and type(v) == "table" and v or nil
end

local function exists(path)
  return path ~= nil and vim.uv.fs_stat(path) ~= nil
end

local function realpath(path)
  return path and (vim.uv.fs_realpath(path) or vim.fs.normalize(path))
end

local function readfile(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  return ok and lines or nil
end

local function root_of(buf)
  local name = vim.api.nvim_buf_get_name(buf or 0)
  return realpath(vim.fs.root(name ~= "" and name or vim.fn.getcwd(), ".git"))
end

-- buffer's file relative to root, or nil
local function rel_path(root, buf)
  local name = vim.api.nvim_buf_get_name(buf or 0)
  if name == "" or not root then
    return nil
  end
  name = realpath(vim.fn.fnamemodify(name, ":p"))
  local prefix = root .. "/"
  return name:sub(1, #prefix) == prefix and name:sub(#prefix + 1) or nil
end

-- tuicr sessions and review panes ------------------------------------------------
local function is_all_files(slug)
  return slug:match("/pristine$") ~= nil
end

-- "owner/repo@branch/staged-and-unstaged/abc123" -> "branch · uncommitted"
local function label_of(s)
  if s.kind == "pr" then
    return "PR " .. (s.slug:match("[^/]+/[^/]+$") or s.slug)
  end
  if is_all_files(s.slug) then
    return "all files"
  end
  local rest = s.slug:match("@(.+)$") or s.slug
  local branch, scope, range = rest:match("^(.-)/([^/]+)/([^/]+)$")
  if not branch then
    return rest
  end
  return branch .. (scope == "commits" and (" · commits " .. range) or " · uncommitted")
end

-- tuicr sessions of a repo, newest first
local function sessions(root)
  local list = decode(run({ "tuicr", "review", "list", "--repo", root })) or {}
  table.sort(list, function(a, b)
    return (a.updated_at or "") > (b.updated_at or "")
  end)
  return list
end

-- a review pane's state file (scripts/review.sh): agent, errfile, root, all, plus slug
local function read_state(file)
  local lines = readfile(file)
  if not lines then
    return nil
  end
  local vars = {}
  for _, line in ipairs(lines) do
    local k, v = line:match("^(%w+)=(.*)$")
    if k then
      vars[k] = v
    end
  end
  for _, line in ipairs(vars.errfile and readfile(vars.errfile) or {}) do
    vars.slug = line:match("^tuicr%-session: (.+)$") or vars.slug
  end
  vars.root = realpath(vars.root)
  return vars
end

-- open review panes by slug: { [slug] = { pane, agent } }
local function review_panes()
  local out = {}
  for _, f in ipairs(vim.fn.glob(state_dir .. "/*:*", false, true)) do
    local vars = read_state(f)
    if vars and vars.slug then
      out[vars.slug] = { pane = vim.fs.basename(f), agent = vars.agent ~= "" and vars.agent or nil }
    end
  end
  return out
end

local function part_of(s)
  local pane = review_panes()[s.slug] or {}
  return { session = s.path, slug = s.slug, label = label_of(s), pane = pane.pane, agent = pane.agent }
end

-- the repo's all-files session (nvim's free comments), if tuicr has one
local function free_session(root)
  for _, s in ipairs(sessions(root)) do
    if is_all_files(s.slug) then
      return part_of(s)
    end
  end
end

-- attach / detach -----------------------------------------------------------------
local function parts(r)
  r = r or M.review
  return vim.tbl_filter(function(p)
    return p ~= nil
  end, r and { r.diff, r.free } or {})
end

function M.label()
  local r = M.review
  if not r then
    return nil
  end
  if r.diff then
    return r.diff.label .. (r.free and " + free comments" or "")
  end
  return r.free and "all files" or "starting…"
end

-- comments of the attached review: { path, start_line, end_line, content, id, part }
local function fetch_comments()
  local out = {}
  for _, p in ipairs(parts()) do
    for _, c in ipairs(decode(run({ "tuicr", "review", "comments", "--session", p.session })) or {}) do
      if c.start_line and c.side ~= "old" then
        c.part = p
        table.insert(out, c)
      end
    end
  end
  return out
end

local draw -- display, below

-- redraw every window (one tuicr read for all of them)
local function refresh_all()
  local comments = M.review and fetch_comments() or {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    draw(vim.api.nvim_win_get_buf(win), comments)
  end
end

local function attach(root, diff, free)
  M.review = { root = root, diff = diff, free = free or free_session(root) }
  notify("Attached: " .. M.label())
  refresh_all()
end

function M.detach(msg)
  M.review = nil
  refresh_all()
  if msg then
    notify(msg)
  end
end

-- drop parts whose session file is gone (tuicr removes empty reviews); false = detached
local function alive()
  local r = M.review
  if not r then
    return false
  end
  if r.diff and not exists(r.diff.session) then
    r.diff = nil
  end
  if r.free and not exists(r.free.session) then
    r.free = nil
  end
  if not r.diff and not r.free and not r.starting_free then
    M.detach("Review ended")
    return false
  end
  return true
end

function M.comments()
  return alive() and fetch_comments() or {}
end

-- wait for the tuicr in a review pane to start, then cb(session entry, vars), or cb(nil)
-- when the pane went away (tuicr quit) or never showed up
local function wait_pane(state_file, cb)
  local seen, tries = false, 0
  local function poll()
    tries = tries + 1
    local vars = read_state(state_file)
    if vars and vars.slug then
      for _, s in ipairs(sessions(vars.root)) do
        if s.slug == vars.slug then
          return cb(s, vars)
        end
      end
    end
    seen = seen or vars ~= nil
    -- 5s for the pane to register, then up to 60s for tuicr (big repos, PR fetch)
    if (seen and not vars) or (not seen and tries > 25) or tries > 300 then
      return cb(nil)
    end
    vim.defer_fn(poll, 200)
  end
  poll()
end

local function sh_quote(s)
  return "'" .. s:gsub("'", [['\'']]) .. "'"
end

local function close_pane(pane)
  owned_panes[pane] = nil
  run({ "herdr", "pane", "close", pane })
end

-- start tuicr for root in a background herdr tab; cb(part) once it runs, or cb(nil)
local function start_tuicr(root, args, tab_label, cb)
  if not vim.env.HERDR_PANE_ID then
    notify("Starting a review needs nvim running inside herdr", vim.log.levels.WARN)
    return cb(nil)
  end
  local tab = decode(run({ "herdr", "tab", "create", "--no-focus", "--label", tab_label, "--cwd", root }))
  local pane = vim.tbl_get(tab or {}, "result", "root_pane", "pane_id")
  if not pane then
    notify("Could not open a herdr tab for tuicr", vim.log.levels.ERROR)
    return cb(nil)
  end
  owned_panes[pane] = true
  local cmd = { "bash", plugin_root .. "/scripts/review.sh", "-" } -- agent: picked on first send
  vim.list_extend(cmd, args)
  local _, err = run({ "herdr", "pane", "run", pane, table.concat(vim.tbl_map(sh_quote, cmd), " ") })
  if err then
    close_pane(pane)
    notify("Could not start tuicr: " .. err, vim.log.levels.ERROR)
    return cb(nil)
  end
  wait_pane(state_dir .. "/" .. pane, function(s)
    if not s then
      close_pane(pane)
      notify("tuicr did not start a review (nothing to review?)", vim.log.levels.WARN)
      return cb(nil)
    end
    cb(part_of(s))
  end)
end

-- start the all-files tuicr for review r; then_(part or nil). Dropped if r was replaced.
local function start_free(r, then_)
  r.starting_free = true
  start_tuicr(r.root, { "-A" }, "review: all files", function(part)
    r.starting_free = nil
    if M.review ~= r then
      return part and close_pane(part.pane)
    end
    r.free = part or r.free
    then_(part)
  end)
end

-- display -------------------------------------------------------------------------
-- draw the comments of buf's file: a gutter sign and a box under each commented range
function draw(buf, comments)
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local rel = M.review and root_of(buf) == M.review.root and rel_path(M.review.root, buf)
  if not rel then
    return
  end
  local last = vim.api.nvim_buf_line_count(buf)
  -- text area of the window showing this buffer (window width minus number/sign columns)
  local win = vim.fn.bufwinid(buf)
  local info = vim.fn.getwininfo(win ~= -1 and win or vim.api.nvim_get_current_win())[1]
  local text_width = info.width - info.textoff
  local cfg = M.config
  local border, text = cfg.hl.border, cfg.hl.text
  for _, c in ipairs(comments) do
    if c.path == rel and c.start_line <= last then
      local l1, l2 = c.start_line - 1, math.min(c.end_line or c.start_line, last) - 1
      vim.api.nvim_buf_set_extmark(buf, ns, l1, 0, { sign_text = cfg.sign, sign_hl_group = cfg.hl.sign })
      for l = l1 + 1, l2 do
        vim.api.nvim_buf_set_extmark(buf, ns, l, 0, { sign_text = "│", sign_hl_group = cfg.hl.sign })
      end
      -- box indented like the code; w = width between the borders, fits the window
      local indent_n = math.min(vim.fn.indent(l1 + 1), math.max(0, text_width - 32))
      local indent = string.rep(" ", indent_n)
      local w = math.max(20, math.min(cfg.max_width, text_width - indent_n - 3))
      local title = " " .. cfg.sign .. " review "
      local lines = {
        { { indent .. "╭─" .. title .. string.rep("─", w - 1 - vim.fn.strdisplaywidth(title)) .. "╮", border } },
      }
      for _, para in ipairs(vim.split(c.content, "\n")) do
        local rest = para
        repeat -- wrap to the box width, breaking at the last space so words stay whole
          local piece = vim.fn.strcharpart(rest, 0, w - 2)
          if vim.fn.strchars(rest) > w - 2 then
            local cut = piece:match("^.*()%s")
            if cut and cut > 1 then
              piece = piece:sub(1, cut - 1)
            end
          end
          rest = rest:sub(#piece + 1):gsub("^%s+", "")
          local pad = string.rep(" ", w - 2 - vim.fn.strdisplaywidth(piece))
          table.insert(lines, { { indent .. "│ ", border }, { piece .. pad, text }, { " │", border } })
        until rest == ""
      end
      table.insert(lines, { { indent .. "╰" .. string.rep("─", w) .. "╯", border } })
      vim.api.nvim_buf_set_extmark(buf, ns, l2, 0, { virt_lines = lines })
    end
  end
end

function M.refresh(buf)
  draw(buf or vim.api.nvim_get_current_buf(), M.comments())
end

-- actions -------------------------------------------------------------------------
local function range()
  local mode = vim.fn.mode()
  if mode:match("^[vV\22]") then
    local a, b = vim.fn.line("v"), vim.fn.line(".")
    vim.cmd("normal! \27") -- leave visual mode
    return math.min(a, b), math.max(a, b)
  end
  local l = vim.fn.line(".")
  return l, l
end

local function warn_detached()
  notify("No review attached — :ReviewSession", vim.log.levels.WARN)
end

-- the buffer's file relative to the attached review's repo, or nil (after a warning)
local function review_file(buf)
  if not alive() then
    return warn_detached()
  end
  local rel = root_of(buf) == M.review.root and rel_path(M.review.root, buf)
  if not rel then
    return notify("This file is not in the review's repo", vim.log.levels.WARN)
  end
  return rel
end

local function add_to(part, c)
  local cmd = { "tuicr", "review", "add", "--session", part.session, "--target-file", c.path, "--line", tostring(c.l1) }
  if c.l2 > c.l1 then
    vim.list_extend(cmd, { "--end-line", tostring(c.l2) })
  end
  table.insert(cmd, c.text)
  return run(cmd)
end

-- changed file -> tuicr's review (diff); any other file -> the all-files review (free),
-- whose tuicr is started in the background the first time it is needed
local function add_comment(r, c)
  if r.diff then
    local ok, err = add_to(r.diff, c)
    if ok then
      return refresh_all()
    elseif not (err or ""):match("does not contain file") then
      return notify("Could not add the comment: " .. (err or "?"), vim.log.levels.ERROR)
    end
  end
  if r.free then
    local ok, err = add_to(r.free, c)
    if not ok then
      notify("Could not add the comment: " .. (err or "?"), vim.log.levels.ERROR)
    end
    return refresh_all()
  end
  if r.starting_free then
    return notify("Still starting the all-files review, try again in a moment", vim.log.levels.WARN)
  end
  notify("Starting an all-files review for comments outside the change…")
  start_free(r, function(part)
    if not part then
      return notify("Comment not saved: could not start the all-files review", vim.log.levels.ERROR)
    end
    add_comment(r, c)
  end)
end

function M.add()
  local buf = vim.api.nvim_get_current_buf()
  local rel = review_file(buf)
  if not rel then
    return
  end
  local r = M.review
  local l1, l2 = range()
  local where = l1 == l2 and (rel .. ":" .. l1) or (rel .. ":" .. l1 .. "-" .. l2)
  vim.ui.input({ prompt = "Comment " .. where .. ": " }, function(text)
    if not text or vim.trim(text) == "" then
      return
    end
    if M.review ~= r or not alive() then
      return notify("Comment not saved: the review changed", vim.log.levels.WARN)
    end
    add_comment(r, { path = rel, l1 = l1, l2 = l2, text = text })
  end)
end

local function delete_comment(c)
  run({ "tuicr", "review", "delete", "--session", c.part.session, "--comment-id", c.id })
end

function M.delete()
  local rel = review_file(0)
  if not rel then
    return
  end
  local l = vim.fn.line(".")
  local found = vim.tbl_filter(function(c)
    return c.path == rel and c.start_line <= l and l <= (c.end_line or c.start_line)
  end, M.comments())
  local function del(c)
    delete_comment(c)
    refresh_all()
  end
  if #found == 0 then
    return notify("No review comment on this line")
  elseif #found == 1 then
    return del(found[1])
  end
  vim.ui.select(found, {
    prompt = "Delete comment",
    format_item = function(c)
      return c.content
    end,
  }, function(c)
    if c then
      del(c)
    end
  end)
end

-- list the review's comments: fzf-lua picker (Enter = jump, ctrl-s/v/t = split/vsplit/tab,
-- ctrl-x = delete, works on several selected), else the quickfix list
function M.list()
  if not alive() then
    return warn_detached()
  end
  local root, label = M.review.root, M.label()
  local comments = fetch_comments()
  if #comments == 0 then
    return notify("No comments in " .. label)
  end
  local ok, fzf = pcall(require, "fzf-lua")
  if not ok then
    local items = {}
    for _, c in ipairs(comments) do
      table.insert(items, { filename = root .. "/" .. c.path, lnum = c.start_line, text = c.content })
    end
    vim.fn.setqflist({}, " ", { title = "Review: " .. label, items = items })
    return vim.cmd("copen")
  end
  local by_entry = {} -- picker line -> comments with that line (same file, line and text)
  local function contents(cb)
    by_entry = {}
    for _, c in ipairs(comments or fetch_comments()) do
      local entry = ("%s:%d:1: %s"):format(c.path, c.start_line, (c.content:gsub("\n", " ⏎ ")))
      by_entry[entry] = by_entry[entry] or {}
      table.insert(by_entry[entry], c)
      cb(entry)
    end
    comments = nil -- reloads (after ctrl-x) read tuicr again
    cb(nil)
  end
  fzf.fzf_exec(contents, {
    prompt = "Review> ",
    cwd = root,
    previewer = "builtin",
    file_icons = false,
    git_icons = false,
    winopts = { title = " Review: " .. label .. " " },
    fzf_opts = { ["--multi"] = true },
    actions = {
      ["default"] = fzf.actions.file_edit_or_qf,
      ["ctrl-s"] = fzf.actions.file_split,
      ["ctrl-v"] = fzf.actions.file_vsplit,
      ["ctrl-t"] = fzf.actions.file_tabedit,
      ["ctrl-x"] = {
        fn = function(selected)
          for _, entry in ipairs(selected) do
            local c = table.remove(by_entry[entry] or {})
            if c then
              delete_comment(c)
            end
          end
          vim.schedule(refresh_all)
        end,
        reload = true,
      },
    },
  })
end

-- send the review's comments (both parts) via scripts/send.sh. It picks the agent (the
-- review's own, the remembered one, the only one in the workspace, or a picker popup),
-- clears the comments, remembers the agent and focuses it.
function M.send()
  if not alive() then
    return warn_detached()
  end
  if not vim.env.HERDR_PANE_ID then
    return notify("Sending needs nvim running inside herdr", vim.log.levels.WARN)
  end
  local r = M.review
  local cmd = { "bash", plugin_root .. "/scripts/send.sh", "--root", r.root }
  for _, p in ipairs(parts(r)) do
    vim.list_extend(cmd, { "--session", p.session })
  end
  if r.diff and r.diff.agent then
    vim.list_extend(cmd, { "--agent", r.diff.agent })
  end
  vim.system(cmd, { text = true }, function()
    vim.schedule(refresh_all)
  end)
end

-- review sessions -----------------------------------------------------------------
local function new_diff(root, args)
  notify("Starting tuicr in the background…")
  local token = {}
  pending = token
  start_tuicr(root, args, "review", function(part)
    if pending ~= token then
      return part and close_pane(part.pane)
    end
    pending = nil
    if part then
      attach(root, part)
    end
  end)
end

local function new_free(root)
  notify("Starting an all-files review in the background…")
  M.review = { root = root }
  refresh_all()
  start_free(M.review, function(part)
    if not part then
      return M.detach()
    end
    notify("Attached: " .. M.label())
    refresh_all()
  end)
end

local function pick_commit(root)
  local log = run({ "git", "-C", root, "log", "--format=%h %s", "-n", "50" }) or ""
  local commits = vim.split(vim.trim(log), "\n", { trimempty = true })
  vim.ui.select(commits, { prompt = "Review from this commit up to HEAD" }, function(choice)
    local sha = choice and choice:match("^(%x+)")
    if not sha then
      return
    end
    local has_parent = run({ "git", "-C", root, "rev-parse", "--verify", "-q", sha .. "~1" })
    new_diff(root, { "-r", has_parent and (sha .. "~1..HEAD") or sha })
  end)
end

local function pick_pr(root)
  vim.ui.input({ prompt = "PR number (empty = this branch's PR): " }, function(n)
    if n == nil then
      return
    end
    n = vim.trim(n)
    new_diff(root, n == "" and { "pr" } or { "pr", n })
  end)
end

-- close the background tuicr panes this nvim started for the attached review
local function close_review_panes()
  for _, p in ipairs(parts()) do
    if p.pane and owned_panes[p.pane] then
      close_pane(p.pane)
    end
  end
end

-- :ReviewSession — attach to an existing tuicr review, or start a new one
function M.session()
  local root = root_of(0)
  if not root then
    return notify("Not in a git repo", vim.log.levels.WARN)
  end
  alive()
  pending = nil -- a new choice wins over a review still starting
  local r = M.review
  local items = {}
  local function item(text, fn)
    table.insert(items, { text = text, run = fn })
  end
  if r then
    if r.diff and r.diff.pane then
      item("Show tuicr  (" .. r.diff.label .. ")", function()
        local p = decode(run({ "herdr", "pane", "get", r.diff.pane }))
        local tab = vim.tbl_get(p or {}, "result", "pane", "tab_id")
        if tab then
          run({ "herdr", "tab", "focus", tab })
        end
      end)
    end
    item("End review  (close the tuicr nvim started)", function()
      close_review_panes()
      M.detach("Review ended")
    end)
    item("Detach  (" .. M.label() .. ")", function()
      M.detach("Detached")
    end)
  end
  item("New: comment anywhere  (all files)", function()
    new_free(root)
  end)
  item("New: uncommitted changes", function()
    new_diff(root, {})
  end)
  item("New: commits…", function()
    pick_commit(root)
  end)
  item("New: pull request…", function()
    pick_pr(root)
  end)
  local open = review_panes()
  for _, s in ipairs(sessions(root)) do
    local current = r and ((r.diff and r.diff.slug == s.slug) or (r.free and r.free.slug == s.slug))
    if not current then
      local mark = open[s.slug] and "  ● open in tuicr" or ""
      item(("Open: %s  (%d comments)%s"):format(label_of(s), s.comment_count or 0, mark), function()
        if is_all_files(s.slug) then
          attach(root, nil, part_of(s))
        else
          attach(root, part_of(s))
        end
      end)
    end
  end
  vim.ui.select(items, {
    prompt = "Review session",
    format_item = function(i)
      return i.text
    end,
  }, function(i)
    if i then
      i.run()
    end
  end)
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  vim.api.nvim_create_user_command("ReviewSession", M.session, { desc = "Attach to or start a tuicr review" })
  local group = vim.api.nvim_create_augroup("herdr_tuicr", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "FocusGained", "CursorHold" }, {
    group = group,
    callback = function(ev)
      if not M.review then
        return
      end
      -- CursorHold fires often: refresh a buffer at most every 2s from it
      local now = vim.uv.now()
      if ev.event == "CursorHold" and now - (vim.b[ev.buf].herdr_tuicr_at or 0) < 2000 then
        return
      end
      vim.b[ev.buf].herdr_tuicr_at = now
      M.refresh(ev.buf)
    end,
  })
  -- box widths follow the windows
  vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
    group = group,
    callback = function()
      if M.review then
        refresh_all()
      end
    end,
  })
  -- close the background tuicr this nvim started (a Ctrl+T r tuicr stays open)
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      for pane in pairs(owned_panes) do
        close_pane(pane)
      end
    end,
  })
  -- opened from tuicr (`e`): attach to that review
  local state_file = vim.env.HERDR_TUICR_REVIEW
  if state_file then
    wait_pane(state_file, function(s, vars)
      if s then
        attach(vars.root, part_of(s))
      end
    end)
  end
end

return M
