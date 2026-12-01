-- CLI runner and notification helpers for Ask Computer (`hey-computer`)
local M = {}

local MAX_ATTACHMENT_BYTES = 500 * 1024 -- stay below daemon's 512 KiB file attachment limit
local tmp_seq = 0

---@return boolean
function M.is_available()
  return vim.fn.executable("hey-computer") == 1
end

---@param msg string
---@param level? integer
function M.notify(msg, level)
  level = level or vim.log.levels.INFO
  local ok, fidget = pcall(require, "fidget")
  if ok and type(fidget.notify) == "function" then
    fidget.notify(msg, level, { group = "hey-computer", annote = "Ask Computer" })
  else
    vim.notify(msg, level, { title = "Ask Computer" })
  end
end

---@param title string
---@param message string
---@return { report: fun(msg: string), finish: fun(msg?: string), cancel: fun(msg?: string) }
function M.start_progress(title, message)
  local ok, progress = pcall(require, "fidget.progress")
  if ok and progress and progress.handle and type(progress.handle.create) == "function" then
    local handle = progress.handle.create({
      title = title,
      message = message,
      lsp_client = { name = "Ask Computer" },
    })
    return {
      report = function(msg)
        pcall(function()
          handle:report({ message = msg })
        end)
      end,
      finish = function(msg)
        pcall(function()
          if msg and msg ~= "" then
            handle.message = msg
          end
          handle:finish()
        end)
      end,
      cancel = function(msg)
        pcall(function()
          if msg and msg ~= "" then
            handle.message = msg
          end
          handle:cancel()
        end)
      end,
    }
  end

  return {
    report = function(_) end,
    finish = function(msg)
      if msg and msg ~= "" then
        M.notify(msg, vim.log.levels.INFO)
      end
    end,
    cancel = function(msg)
      if msg and msg ~= "" then
        M.notify(msg, vim.log.levels.WARN)
      end
    end,
  }
end

--- Wake `waybar-hey-computer watch` if running (best-effort, never errors).
function M.signal_waybar()
  if vim.fn.executable("pkill") ~= 1 then
    return
  end
  pcall(vim.system, { "pkill", "-USR1", "-f", "waybar-hey-computer watch" }, { detach = true })
end

---@param content string
---@param label? string
---@return string? path
---@return string? err
local function write_temp_attachment(content, label)
  if type(content) ~= "string" or not content:match("%S") then
    return nil, nil
  end

  if #content > MAX_ATTACHMENT_BYTES then
    content = content:sub(1, MAX_ATTACHMENT_BYTES - 64) .. "\n\n... [truncated to 500 KiB for attachment limit] ...\n"
  end

  local runtime_dir = vim.env.XDG_RUNTIME_DIR
  if not runtime_dir or runtime_dir == "" then
    runtime_dir = "/tmp"
  end
  local snap_dir = runtime_dir .. "/hey-computer-nvim"

  local mode_700 = tonumber("700", 8)
  local mode_600 = tonumber("600", 8)
  vim.uv.fs_mkdir(snap_dir, mode_700)
  pcall(vim.uv.fs_chmod, snap_dir, mode_700)

  tmp_seq = tmp_seq + 1
  local safe_label = (label or "context"):gsub("[^%w%-%._]", "_")
  local path = string.format("%s/%s-%d-%d-%d.txt", snap_dir, safe_label, vim.uv.os_getpid(), vim.uv.hrtime(), tmp_seq)

  local fd, open_err = vim.uv.fs_open(path, "w", mode_600)
  if not fd then
    return nil, "failed to create context temp file: " .. tostring(open_err)
  end

  local _, write_err = vim.uv.fs_write(fd, content, 0)
  vim.uv.fs_close(fd)
  if write_err then
    pcall(vim.uv.fs_unlink, path)
    return nil, "failed to write context temp file: " .. tostring(write_err)
  end

  return path, nil
end

---@class HeyComputerAskOpts
---@field prompt string
---@field context? string
---@field context_label? string
---@field print? boolean
---@field new? boolean
---@field reply_to? integer|string
---@field background? boolean
---@field profile? string
---@field source? string
---@field signal_waybar? boolean

---@param opts HeyComputerAskOpts
---@param on_done? fun(res: { code: integer, stdout: string, stderr: string })
---@return vim.SystemObj?
function M.ask(opts, on_done)
  if not M.is_available() then
    M.notify("`hey-computer` executable not found in PATH", vim.log.levels.ERROR)
    return nil
  end

  local tmp_path, tmp_err = write_temp_attachment(opts.context or "", opts.context_label)
  if tmp_err then
    M.notify(tmp_err, vim.log.levels.ERROR)
    return nil
  end

  local cmd = { "hey-computer", "ask", "--source", opts.source or "typed" }
  if opts.profile and opts.profile ~= "" then
    table.insert(cmd, "-p")
    table.insert(cmd, opts.profile)
  end
  if opts.background then
    table.insert(cmd, "--background")
  end
  if opts.print then
    table.insert(cmd, "--print")
  end
  if opts.new then
    table.insert(cmd, "--new")
  end
  if opts.reply_to then
    table.insert(cmd, "--reply-to")
    table.insert(cmd, tostring(opts.reply_to))
  end
  if tmp_path then
    table.insert(cmd, "-f")
    table.insert(cmd, tmp_path)
  end

  local stdin_text = opts.prompt or ""
  if not stdin_text:match("%S") then
    stdin_text = "Help with the attached context."
  end

  local ok, obj = pcall(vim.system, cmd, {
    text = true,
    stdin = stdin_text,
  }, function(res)
    if tmp_path then
      pcall(vim.uv.fs_unlink, tmp_path)
    end
    vim.schedule(function()
      if res.code == 0 and opts.signal_waybar then
        M.signal_waybar()
      end
      if on_done then
        on_done({
          code = res.code or 1,
          stdout = res.stdout or "",
          stderr = res.stderr or "",
        })
      end
    end)
  end)

  if not ok then
    if tmp_path then
      pcall(vim.uv.fs_unlink, tmp_path)
    end
    M.notify("Failed to launch hey-computer: " .. tostring(obj), vim.log.levels.ERROR)
    return nil
  end

  return obj
end

---@param cb fun(data?: table, err?: string)
function M.last_json(cb)
  if not M.is_available() then
    cb(nil, "`hey-computer` not found")
    return
  end

  vim.system({ "hey-computer", "last", "--json" }, { text = true }, function(res)
    vim.schedule(function()
      if (res.code or 1) ~= 0 then
        cb(nil, vim.trim(res.stderr or ""))
        return
      end
      local ok, decoded = pcall(vim.json.decode, res.stdout or "")
      if ok and type(decoded) == "table" then
        cb(decoded, nil)
      else
        cb(nil, "invalid JSON from `hey-computer last --json`")
      end
    end)
  end)
end

---@param turn_id? integer|string
function M.open_viewer(turn_id)
  if not M.is_available() then
    M.notify("`hey-computer` executable not found in PATH", vim.log.levels.ERROR)
    return
  end

  local cmd
  if turn_id ~= nil then
    cmd = { "hey-computer", "view", "-d", "--turn-id", tostring(turn_id) }
  else
    cmd = { "hey-computer", "last", "--open" }
  end

  local ok, err = pcall(vim.system, cmd, { detach = true })
  if not ok then
    M.notify("Failed to open viewer: " .. tostring(err), vim.log.levels.ERROR)
  end
end

---@class HeyComputerRecallOpts
---@field query? string
---@field user_only? boolean
---@field limit? integer
---@field max_chars? integer

---@param opts HeyComputerRecallOpts
---@param cb fun(hits?: table[], err?: string)
function M.recall(opts, cb)
  if not M.is_available() then
    cb(nil, "`hey-computer` executable not found in PATH")
    return
  end

  opts = opts or {}
  local cmd = {
    "hey-computer",
    "recall",
    "--json",
    "--plain",
    "-n",
    tostring(opts.limit or 50),
    "--full",
    "--max-chars",
    tostring(opts.max_chars or 4000),
  }
  if opts.user_only ~= false then
    table.insert(cmd, "--user-only")
  end
  local query = vim.trim(opts.query or "")
  if query ~= "" then
    table.insert(cmd, "--")
    table.insert(cmd, query)
  end

  vim.system(cmd, { text = true }, function(res)
    vim.schedule(function()
      if (res.code or 1) ~= 0 then
        cb(nil, vim.trim(res.stderr or "recall failed"))
        return
      end
      local ok, decoded = pcall(vim.json.decode, res.stdout or "[]")
      if ok and type(decoded) == "table" then
        cb(decoded, nil)
      else
        cb(nil, "failed to parse `hey-computer recall --json` output")
      end
    end)
  end)
end

return M
