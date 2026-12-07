-- herdr-tuicr-nvim: review comments shared between nvim and tuicr, sent to the agent
-- through the herdr plugin in the same repo.
--
-- Comments live in the tuicr session of the repo, so they show in tuicr and here.
-- Before tuicr has a session (it creates one on the first comment) they wait in a
-- pending file; the send script sends both and clears both.
local M = {}

M.config = {
  sign = "󰆉", -- gutter marker on the first commented line
  max_width = 80, -- widest the comment box gets
  hl = { border = "DiagnosticInfo", text = "Normal", sign = "DiagnosticInfo" },
}

local ns = vim.api.nvim_create_namespace("herdr_tuicr")
local state_dir = (vim.env.XDG_STATE_HOME or (vim.env.HOME .. "/.local/state")) .. "/herdr-tuicr-nvim"
-- repo root of this plugin (lua/herdr_tuicr/init.lua -> ../..), where scripts/ lives
local plugin_root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))))

local function run(cmd)
  local ok, r = pcall(function()
    return vim.system(cmd, { text = true }):wait()
  end)
  if not ok or r.code ~= 0 then
    return nil
  end
  return r.stdout
end

local function decode(s)
  local ok, v = pcall(vim.json.decode, s or "")
  return ok and type(v) == "table" and v or nil
end

local function root_of(buf)
  local name = vim.api.nvim_buf_get_name(buf or 0)
  return vim.fs.root(name ~= "" and name or vim.fn.getcwd(), ".git")
end

local function rel_path(root, buf)
  local name = vim.api.nvim_buf_get_name(buf or 0)
  if name == "" or not root then
    return nil
  end
  name = vim.fs.normalize(vim.fn.fnamemodify(name, ":p"))
  local prefix = vim.fs.normalize(root) .. "/"
  return name:sub(1, #prefix) == prefix and name:sub(#prefix + 1) or nil
end

-- pending (nvim-only) comments -------------------------------------------------
local function pending_file(root)
  return state_dir .. "/pending/" .. vim.fn.sha256(root):sub(1, 16) .. ".json"
end

local function read_pending(root)
  local f = io.open(pending_file(root))
  if not f then
    return {}
  end
  local s = f:read("a")
  f:close()
  return decode(s) or {}
end

local function write_pending(root, list)
  local path = pending_file(root)
  if #list == 0 then
    os.remove(path)
    return
  end
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "w"))
  f:write(vim.json.encode(list))
  f:close()
end

-- tuicr session ------------------------------------------------------------------
-- The session a review pane (Ctrl+T r) opened for this repo, else the newest one.
local function session_file(root)
  local slug
  for _, f in ipairs(vim.fn.glob(state_dir .. "/*:*", false, true)) do
    local vars = {}
    for line in io.lines(f) do
      local k, v = line:match("^(%w+)=(.*)$")
      if k then
        vars[k] = v:gsub("\\(.)", "%1") -- undo bash %q escaping
      end
    end
    if vars.root == root and vars.errfile and vim.fn.filereadable(vars.errfile) == 1 then
      for line in io.lines(vars.errfile) do
        slug = line:match("^tuicr%-session: (.+)$") or slug
      end
    end
  end
  local list = decode(run({ "tuicr", "review", "list", "--repo", root })) or {}
  local newest
  for _, s in ipairs(list) do
    if s.slug == slug then
      return s.path
    end
    if not newest or s.updated_at > newest.updated_at then
      newest = s
    end
  end
  return newest and newest.path
end

-- All comments for the repo: { path, start_line, end_line, content, id, source, session }
function M.comments(root)
  local out = {}
  local file = session_file(root)
  if file then
    for _, c in ipairs(decode(run({ "tuicr", "review", "comments", "--session", file })) or {}) do
      if c.start_line and c.side ~= "old" then
        c.source, c.session = "tuicr", file
        table.insert(out, c)
      end
    end
  end
  for _, c in ipairs(read_pending(root)) do
    c.source = "nvim"
    table.insert(out, c)
  end
  return out
end

-- display -------------------------------------------------------------------------
function M.refresh(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local root = root_of(buf)
  local rel = rel_path(root, buf)
  if not rel then
    return
  end
  local last = vim.api.nvim_buf_line_count(buf)
  -- text area of the window showing this buffer (window width minus number/sign columns)
  local win = vim.fn.bufwinid(buf)
  win = win ~= -1 and win or vim.api.nvim_get_current_win()
  local info = vim.fn.getwininfo(win)[1]
  local text_width = info.width - info.textoff
  for _, c in ipairs(M.comments(root)) do
    if c.path == rel and c.start_line <= last then
      local l1, l2 = c.start_line - 1, math.min(c.end_line or c.start_line, last) - 1
      -- gutter: marker on the first line, a bar down the rest of the range
      local cfg = M.config
      vim.api.nvim_buf_set_extmark(buf, ns, l1, 0, { sign_text = cfg.sign, sign_hl_group = cfg.hl.sign })
      for l = l1 + 1, l2 do
        vim.api.nvim_buf_set_extmark(buf, ns, l, 0, { sign_text = "│", sign_hl_group = cfg.hl.sign })
      end
      -- a box under the range, indented like the code
      local indent_n = math.min(vim.fn.indent(l1 + 1), math.max(0, text_width - 32))
      local indent = string.rep(" ", indent_n)
      -- w = space between the left and right border; fits the window, at most max_width
      local w = math.max(20, math.min(cfg.max_width, text_width - indent_n - 3))
      local title = " " .. cfg.sign .. " " .. (c.source == "nvim" and "pending" or "review") .. " "
      local border, text = cfg.hl.border, cfg.hl.text
      local lines = {
        { { indent .. "╭─" .. title .. string.rep("─", w - 1 - vim.fn.strdisplaywidth(title)) .. "╮", border } },
      }
      for _, para in ipairs(vim.split(c.content, "\n")) do
        -- wrap long text to the box width
        local rest = para
        repeat
          local piece = vim.fn.strcharpart(rest, 0, w - 2)
          if vim.fn.strchars(rest) > w - 2 then
            -- break at the last space so words stay whole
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

local function add_to_tuicr(file, c)
  local cmd = { "tuicr", "review", "add", "--session", file, "--target-file", c.path, "--line", tostring(c.start_line) }
  if c.end_line and c.end_line > c.start_line then
    vim.list_extend(cmd, { "--end-line", tostring(c.end_line) })
  end
  table.insert(cmd, c.content)
  return run(cmd) ~= nil
end

function M.add()
  local buf = vim.api.nvim_get_current_buf()
  local root = root_of(buf)
  local rel = rel_path(root, buf)
  if not rel then
    return vim.notify("Not a file in a git repo", vim.log.levels.WARN)
  end
  local l1, l2 = range()
  local where = l1 == l2 and (rel .. ":" .. l1) or (rel .. ":" .. l1 .. "-" .. l2)
  vim.ui.input({ prompt = "Comment " .. where .. ": " }, function(text)
    if not text or vim.trim(text) == "" then
      return
    end
    local c = { path = rel, start_line = l1, end_line = l2, location = where, content = text, comment_type = "none" }
    local file = session_file(root)
    local pending = read_pending(root)
    if file then
      -- move any waiting nvim comments into tuicr too
      local left = {}
      for _, p in ipairs(pending) do
        if not add_to_tuicr(file, p) then
          table.insert(left, p)
        end
      end
      write_pending(root, left)
      if not add_to_tuicr(file, c) then
        table.insert(left, c)
        write_pending(root, left)
      end
    else
      c.id = tostring(vim.uv.hrtime())
      table.insert(pending, c)
      write_pending(root, pending)
    end
    M.refresh(buf)
  end)
end

local function at_cursor(root, rel)
  local l = vim.fn.line(".")
  return vim.tbl_filter(function(c)
    return c.path == rel and c.start_line <= l and l <= (c.end_line or c.start_line)
  end, M.comments(root))
end

local function delete(root, c)
  if c.source == "tuicr" then
    run({ "tuicr", "review", "delete", "--session", c.session, "--comment-id", c.id })
  else
    write_pending(
      root,
      vim.tbl_filter(function(p)
        return p.id ~= c.id
      end, read_pending(root))
    )
  end
  M.refresh()
end

function M.delete()
  local root = root_of(0)
  local found = at_cursor(root, rel_path(root, 0))
  if #found == 0 then
    return vim.notify("No review comment on this line", vim.log.levels.INFO)
  elseif #found == 1 then
    return delete(root, found[1])
  end
  vim.ui.select(found, {
    prompt = "Delete comment",
    format_item = function(c)
      return c.content
    end,
  }, function(c)
    if c then
      delete(root, c)
    end
  end)
end

function M.list()
  local root = root_of(0)
  if not root then
    return
  end
  local items = {}
  for _, c in ipairs(M.comments(root)) do
    table.insert(items, { filename = root .. "/" .. c.path, lnum = c.start_line, text = c.content })
  end
  if #items == 0 then
    return vim.notify("No review comments", vim.log.levels.INFO)
  end
  vim.fn.setqflist({}, " ", { title = "Review comments", items = items })
  local ok, fzf = pcall(require, "fzf-lua")
  if ok then
    fzf.quickfix()
  else
    vim.cmd("copen")
  end
end

-- the herdr plugin's send script: sends tuicr + pending comments, clears, focuses the agent
function M.send()
  local root = root_of(0)
  if not root then
    return
  end
  if not vim.env.HERDR_PANE_ID then
    return vim.notify("herdr-tuicr-nvim: send needs nvim running inside herdr", vim.log.levels.WARN)
  end
  vim.system({ "bash", plugin_root .. "/scripts/send.sh", "--repo", root }, { text = true }, function()
    vim.schedule(M.refresh)
  end)
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "FocusGained", "CursorHold", "VimResized", "WinResized" }, {
    group = vim.api.nvim_create_augroup("herdr_tuicr", { clear = true }),
    callback = function(ev)
      -- CursorHold fires often: refresh a buffer at most every 2s from it
      local now = vim.uv.now()
      if ev.event == "CursorHold" and now - (vim.b[ev.buf].herdr_tuicr_at or 0) < 2000 then
        return
      end
      vim.b[ev.buf].herdr_tuicr_at = now
      M.refresh(ev.buf)
    end,
  })
end

return M
