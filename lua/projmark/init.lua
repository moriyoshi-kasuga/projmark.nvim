local M = {}

local default_config = {
  data_file = vim.fn.stdpath("data") .. "/projmark.json",
  project_root_order = { "git", "lsp" },
}

local config = vim.deepcopy(default_config)

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "projmark" })
end

local function format_error(err)
  if err == nil then
    return "unknown error"
  end
  local text = tostring(err):gsub("\n.*", "")
  return text ~= "" and text or "unknown error"
end

local function run_vim_cmd(cmd, context)
  ---@diagnostic disable-next-line: param-type-mismatch
  local ok, err = pcall(vim.cmd, cmd)
  if not ok then
    notify((context or "command failed") .. ": " .. format_error(err), vim.log.levels.ERROR)
    return false
  end
  return true
end

-- Returns {} when the file does not exist yet, and nil plus an error message
-- when it exists but cannot be read or parsed. Callers must not save in the
-- latter case, or every stored mark would be overwritten.
local function read_json_file(path)
  if vim.uv.fs_stat(path) == nil then
    return {}
  end
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return nil, "failed to read " .. path
  end
  local text = table.concat(lines, "\n")
  if text:match("^%s*$") then
    return {}
  end
  local ok_decode, decoded = pcall(vim.json.decode, text)
  if not ok_decode or type(decoded) ~= "table" then
    return nil, "failed to parse " .. path
  end
  return decoded
end

-- Writes to a temporary file first and renames it, so that a crash during
-- the write never leaves a truncated data file behind.
local function write_json_file(path, data)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  local ok, encoded = pcall(vim.json.encode, data)
  if not ok then
    return false
  end
  local tmp = path .. ".tmp"
  local ok_write = pcall(vim.fn.writefile, { encoded }, tmp)
  if not ok_write then
    return false
  end
  local renamed = vim.uv.fs_rename(tmp, path)
  if not renamed then
    pcall(vim.uv.fs_unlink, tmp)
    return false
  end
  return true
end

local function get_lsp_root()
  local buf = vim.api.nvim_get_current_buf()
  local clients = vim.lsp.get_clients({ bufnr = buf })
  for _, client in ipairs(clients) do
    local root = client.config.root_dir
    if type(root) == "string" and root ~= "" then
      return root
    end
  end
  return nil
end

local function get_git_root()
  local git_dir = vim.fs.find(".git", { upward = true })[1]

  if git_dir then
    -- If found, return the directory containing .git
    return vim.fs.dirname(git_dir)
  else
    -- If not found, return nil
    return nil
  end
end

local function get_project_root()
  for _, source in ipairs(config.project_root_order) do
    if source == "git" then
      local git_root = get_git_root()
      if git_root then
        return git_root
      end
    elseif source == "lsp" then
      local lsp_root = get_lsp_root()
      if lsp_root then
        return lsp_root
      end
    end
  end
  return nil
end

local function load_state()
  local state, err = read_json_file(config.data_file)
  if not state then
    notify(err, vim.log.levels.ERROR)
  end
  return state
end

local function save_state(state)
  return write_json_file(config.data_file, state)
end

local function save_state_or_notify(state)
  if not save_state(state) then
    notify("failed to save projmark state", vim.log.levels.ERROR)
  end
end

local function get_project_state(state, root)
  state[root] = state[root] or {}
  return state[root]
end

local function is_lowercase_mark(mark)
  return type(mark) == "string" and mark:match("^[a-z]$") ~= nil
end

local function with_project_root(fn)
  local root = get_project_root()
  if not root then
    notify("project root not found", vim.log.levels.ERROR)
    return nil
  end
  return fn(root)
end

-- Marks other than a-z fall back to default Vim behavior.
local function handle_default_mark(mark, command, is_cmd)
  if is_lowercase_mark(mark) then
    return false
  end
  if is_cmd then
    run_vim_cmd(command .. " " .. mark, "failed to execute command for mark " .. mark)
  else
    run_vim_cmd("normal! " .. command .. mark, "failed to execute motion for mark " .. mark)
  end
  return true
end

local function set_project_mark(mark)
  if handle_default_mark(mark, "m") then
    return
  end

  with_project_root(function(root)
    local state = load_state()
    if not state then
      return
    end
    local project = get_project_state(state, root)

    local file = vim.fn.expand("%:p")
    if file == "" then
      notify("current buffer has no file", vim.log.levels.ERROR)
      return
    end

    local pos = vim.api.nvim_win_get_cursor(0)
    project[mark] = {
      file = file,
      line = pos[1],
      col = pos[2],
    }

    save_state_or_notify(state)
  end)
end

local function delete_project_mark(mark)
  if handle_default_mark(mark, "delmarks", true) then
    return
  end

  with_project_root(function(root)
    local state = load_state()
    if not state then
      return
    end
    local project = state[root]
    if not project or not project[mark] then
      return
    end
    project[mark] = nil
    if next(project) == nil then
      state[root] = nil
    end
    save_state_or_notify(state)
  end)
end

-- `exact` jumps to the stored column like `` `a ``; otherwise jumps to the
-- first non-blank character of the line like `'a`.
local function goto_project_mark(mark, exact)
  if handle_default_mark(mark, exact and "`" or "'") then
    return
  end

  with_project_root(function(root)
    local state = load_state()
    if not state then
      return
    end
    local project = state[root]
    if not project or not project[mark] then
      notify("mark not set", vim.log.levels.ERROR)
      return
    end

    local target = project[mark]
    local file = target.file
    if vim.fn.filereadable(file) ~= 1 then
      notify("file not found: " .. file, vim.log.levels.ERROR)
      return
    end

    -- Record the current position in the jumplist so that <C-o> returns here.
    vim.cmd("normal! m'")

    if vim.fn.expand("%:p") ~= file then
      local bufnr = vim.fn.bufnr(file)
      if bufnr ~= -1 and vim.fn.bufloaded(bufnr) == 1 then
        local ok_buf, err_buf = pcall(vim.api.nvim_win_set_buf, 0, bufnr)
        if not ok_buf then
          notify("failed to switch to mark buffer: " .. format_error(err_buf), vim.log.levels.ERROR)
          return
        end
      elseif not run_vim_cmd("edit " .. vim.fn.fnameescape(file), "failed to open mark file") then
        return
      end
    end

    local line = tonumber(target.line) or 1
    local col = tonumber(target.col) or 0
    local line_count = vim.api.nvim_buf_line_count(0)
    if line < 1 then
      line = 1
    end
    if line > line_count then
      line = line_count
    end
    if col < 0 then
      col = 0
    end
    local line_text = vim.api.nvim_buf_get_lines(0, line - 1, line, true)[1] or ""
    if col > #line_text then
      col = #line_text
    end
    local ok_set, err_set = pcall(vim.api.nvim_win_set_cursor, 0, { line, exact and col or 0 })
    if not ok_set then
      notify("failed to move cursor: " .. format_error(err_set), vim.log.levels.ERROR)
      return
    end
    if not exact then
      vim.cmd("normal! ^")
    end
  end)
end

local function mark_setter()
  local char = vim.fn.getcharstr()
  if char == "" or char == "\27" then
    return
  end
  set_project_mark(char)
end

local function mark_jumper(exact)
  return function()
    local char = vim.fn.getcharstr()
    if char == "" or char == "\27" then
      return
    end
    goto_project_mark(char, exact)
  end
end

local function mark_deleter()
  local char = vim.fn.getcharstr()
  if char == "" or char == "\27" then
    return
  end
  delete_project_mark(char)
end

function M.setup(opts)
  config = vim.tbl_deep_extend("force", vim.deepcopy(default_config), opts or {})

  local map_opts = { noremap = true, silent = true }

  vim.keymap.set({ "n", "x" }, "m", mark_setter, map_opts)
  vim.keymap.set({ "n", "x" }, "'", mark_jumper(false), map_opts)
  vim.keymap.set({ "n", "x" }, "`", mark_jumper(true), map_opts)
  vim.keymap.set("n", "dm", mark_deleter, map_opts)
end

return M
