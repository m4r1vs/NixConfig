-- Synchronous editor context capture (selection, cursor/treesitter, diagnostics, git)
local M = {}

local SEVERITY_LABEL = {
  [vim.diagnostic.severity.ERROR] = "ERROR",
  [vim.diagnostic.severity.WARN] = "WARN",
  [vim.diagnostic.severity.INFO] = "INFO",
  [vim.diagnostic.severity.HINT] = "HINT",
}

local TS_CONTAINER_PATTERNS = {
  "function",
  "method",
  "class",
  "struct",
  "impl",
  "module",
  "interface",
  "trait",
  "enum",
  "definition",
  "declaration",
  "binding",
  "attrset",
  "table_constructor",
  "section",
  "block",
}

local function is_ts_container(node_type)
  if not node_type then
    return false
  end
  for _, pat in ipairs(TS_CONTAINER_PATTERNS) do
    if node_type:find(pat, 1, true) then
      return true
    end
  end
  return false
end

---@param bufnr integer
---@param row integer 0-based
---@param col integer 0-based
---@return integer start_row 0-based
---@return integer end_row 0-based
---@return string[] lines
local function extract_normal_context(bufnr, row, col)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local best_s, best_e = nil, nil

  local ok, node = pcall(vim.treesitter.get_node, { bufnr = bufnr, pos = { row, col } })
  if ok and node then
    local cur = node
    while cur do
      local sr, _, er, _ = cur:range()
      local span = er - sr + 1
      if span >= 3 and span <= 80 and is_ts_container(cur:type()) then
        best_s, best_e = sr, er
      elseif span > 80 then
        break
      end
      cur = cur:parent()
    end
  end

  if not best_s or not best_e then
    best_s = math.max(0, row - 20)
    best_e = math.min(math.max(0, line_count - 1), row + 20)
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, best_s, best_e + 1, false)
  return best_s, best_e, lines
end

---@param bufnr integer
---@param start_row integer 0-based
---@param end_row integer 0-based
---@param fallback_buffer boolean
---@return vim.Diagnostic[] diagnostics
---@return "range"|"buffer" scope
local function collect_diagnostics(bufnr, start_row, end_row, fallback_buffer)
  local all = vim.diagnostic.get(bufnr)
  local in_range = {}
  for _, d in ipairs(all) do
    local dl = d.lnum or 0
    local de = d.end_lnum or dl
    if dl <= end_row and de >= start_row then
      table.insert(in_range, d)
    end
  end

  if #in_range > 0 then
    table.sort(in_range, function(a, b)
      if a.severity ~= b.severity then
        return (a.severity or 99) < (b.severity or 99)
      end
      return (a.lnum or 0) < (b.lnum or 0)
    end)
    return in_range, "range"
  end

  if fallback_buffer and #all > 0 then
    local sorted = vim.list_slice(all)
    table.sort(sorted, function(a, b)
      local da = math.abs((a.lnum or 0) - start_row)
      local db = math.abs((b.lnum or 0) - start_row)
      if da ~= db then
        return da < db
      end
      return (a.severity or 99) < (b.severity or 99)
    end)
    if #sorted > 25 then
      sorted = vim.list_slice(sorted, 1, 25)
    end
    return sorted, "buffer"
  end

  return {}, "range"
end

---@param diags vim.Diagnostic[]
---@return string[]
function M.format_diagnostics(diags)
  local out = {}
  for _, d in ipairs(diags) do
    local sev = SEVERITY_LABEL[d.severity] or "DIAG"
    local line = (d.lnum or 0) + 1
    local col = (d.col or 0) + 1
    local src = d.source and d.source ~= "" and d.source or nil
    local code = d.code ~= nil and tostring(d.code) or nil
    local origin = ""
    if src and code then
      origin = string.format(" (%s %s)", src, code)
    elseif src then
      origin = string.format(" (%s)", src)
    elseif code then
      origin = string.format(" (%s)", code)
    end
    local msg = (d.message or ""):gsub("\r?\n", " | ")
    table.insert(out, string.format("- L%d:%d [%s]%s: %s", line, col, sev, origin, msg))
  end
  return out
end

--- MUST be called synchronously inside the keymap callback BEFORE calling `vim.ui.input`
--- or otherwise leaving visual mode.
---@param opts? { fallback_buffer_diagnostics?: boolean, exit_visual?: boolean }
---@return table snapshot
function M.capture(opts)
  opts = opts or {}
  local bufnr = vim.api.nvim_get_current_buf()
  local winid = vim.api.nvim_get_current_win()
  local changedtick = vim.b[bufnr].changedtick
  local bufname = vim.api.nvim_buf_get_name(bufnr)
  local filepath = bufname ~= "" and vim.fn.fnamemodify(bufname, ":.") or "[No Name]"
  local filetype = vim.bo[bufnr].filetype or ""
  local raw_mode = vim.fn.mode()
  local is_visual = (raw_mode == "v" or raw_mode == "V" or raw_mode == "\22")

  local snap = {
    bufnr = bufnr,
    winid = winid,
    changedtick = changedtick,
    bufname = bufname,
    filepath = filepath,
    filetype = filetype,
    mode = raw_mode,
    is_visual = is_visual,
    selection_exclusive = (vim.o.selection == "exclusive"),
  }

  if is_visual then
    local pos_v = vim.fn.getpos("v")
    local pos_dot = vim.fn.getpos(".")
    local region_opts = {
      type = raw_mode,
      exclusive = snap.selection_exclusive,
    }
    local region_lines = vim.fn.getregion(pos_v, pos_dot, region_opts)
    local region_pos = vim.fn.getregionpos(pos_v, pos_dot, region_opts)

    local start_row = 0
    local end_row = 0
    if #region_pos > 0 then
      start_row = math.max(0, region_pos[1][1][2] - 1)
      end_row = math.max(start_row, region_pos[#region_pos][2][2] - 1)
    else
      local r1 = math.max(0, pos_v[2] - 1)
      local r2 = math.max(0, pos_dot[2] - 1)
      start_row = math.min(r1, r2)
      end_row = math.max(r1, r2)
    end

    snap.pos_v = pos_v
    snap.pos_dot = pos_dot
    snap.region_lines = region_lines
    snap.region_pos = region_pos
    snap.start_row = start_row
    snap.end_row = end_row
    snap.cursor_row = start_row + 1
    snap.cursor_col = #region_pos > 0 and math.max(0, region_pos[1][1][3] - 1) or 0
    snap.text = table.concat(region_lines, "\n")

    local line_count = vim.api.nvim_buf_line_count(bufnr)
    local ctx_s = math.max(0, start_row - 10)
    local ctx_e = math.min(math.max(0, line_count - 1), end_row + 10)
    snap.context_start_row = ctx_s
    snap.context_end_row = ctx_e
    snap.context_lines = vim.api.nvim_buf_get_lines(bufnr, ctx_s, ctx_e + 1, false)
    snap.context_text = table.concat(snap.context_lines, "\n")

    if opts.exit_visual ~= false then
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
    end
  else
    local cursor = vim.api.nvim_win_get_cursor(winid)
    local row0 = math.max(0, cursor[1] - 1)
    local col0 = cursor[2]
    local current_line = vim.api.nvim_buf_get_lines(bufnr, row0, row0 + 1, false)[1] or ""
    local ctx_s, ctx_e, ctx_lines = extract_normal_context(bufnr, row0, col0)

    snap.cursor_row = cursor[1]
    snap.cursor_col = col0
    snap.start_row = row0
    snap.end_row = row0
    snap.cword = vim.fn.expand("<cword>")
    snap.current_line = current_line
    snap.region_lines = { current_line }
    snap.text = current_line
    snap.context_start_row = ctx_s
    snap.context_end_row = ctx_e
    snap.context_lines = ctx_lines
    snap.context_text = table.concat(ctx_lines, "\n")
  end

  local diags, scope = collect_diagnostics(bufnr, snap.start_row, snap.end_row, opts.fallback_buffer_diagnostics == true)
  snap.diagnostics = diags
  snap.diagnostics_scope = scope
  snap.formatted_diagnostics = M.format_diagnostics(diags)

  return snap
end

---@param snap table
---@return string
function M.location_tag(snap)
  local ft = snap.filetype ~= "" and (" (" .. snap.filetype .. ")") or ""
  if snap.is_visual and snap.end_row > snap.start_row then
    return string.format("[Neovim: %s:L%d-L%d%s]", snap.filepath, snap.start_row + 1, snap.end_row + 1, ft)
  end
  return string.format("[Neovim: %s:L%d%s]", snap.filepath, snap.start_row + 1, ft)
end

---@param snap table
---@param opts? { include_surrounding?: boolean, extra_title?: string, extra_body?: string, extra_lang?: string }
---@return string
function M.format_attachment(snap, opts)
  opts = opts or {}
  local parts = {}
  local lang = snap.filetype or ""

  table.insert(parts, "# Neovim Buffer Context")
  table.insert(parts, string.format("- File: %s", snap.filepath))
  if snap.bufname ~= "" and snap.bufname ~= snap.filepath then
    table.insert(parts, string.format("- Full Path: %s", snap.bufname))
  end
  if lang ~= "" then
    table.insert(parts, string.format("- Filetype: %s", lang))
  end
  if snap.is_visual then
    local mode_name = snap.mode == "V" and "linewise" or (snap.mode == "\22" and "visual-block" or "charwise")
    table.insert(parts, string.format("- Selection (%s): lines %d-%d", mode_name, snap.start_row + 1, snap.end_row + 1))
  else
    table.insert(parts, string.format("- Cursor: line %d, col %d", snap.cursor_row, snap.cursor_col + 1))
    if snap.cword and snap.cword ~= "" then
      table.insert(parts, string.format("- Symbol under cursor: `%s`", snap.cword))
    end
  end

  if snap.is_visual and snap.text ~= "" then
    table.insert(parts, "")
    table.insert(parts, "## Selected Code")
    table.insert(parts, "```" .. lang)
    table.insert(parts, snap.text)
    table.insert(parts, "```")
    if opts.include_surrounding and snap.context_text and snap.context_text ~= snap.text then
      table.insert(parts, "")
      table.insert(
        parts,
        string.format("## Surrounding Context (lines %d-%d)", snap.context_start_row + 1, snap.context_end_row + 1)
      )
      table.insert(parts, "```" .. lang)
      table.insert(parts, snap.context_text)
      table.insert(parts, "```")
    end
  elseif snap.context_text and snap.context_text ~= "" then
    table.insert(parts, "")
    table.insert(
      parts,
      string.format("## Code Context (lines %d-%d)", snap.context_start_row + 1, snap.context_end_row + 1)
    )
    table.insert(parts, "```" .. lang)
    table.insert(parts, snap.context_text)
    table.insert(parts, "```")
  end

  if snap.formatted_diagnostics and #snap.formatted_diagnostics > 0 then
    table.insert(parts, "")
    local heading = snap.diagnostics_scope == "buffer" and "## Buffer LSP Diagnostics" or "## Active LSP Diagnostics"
    table.insert(parts, heading)
    for _, line in ipairs(snap.formatted_diagnostics) do
      table.insert(parts, line)
    end
  end

  if opts.extra_body and opts.extra_body ~= "" then
    table.insert(parts, "")
    table.insert(parts, "## " .. (opts.extra_title or "Additional Context"))
    table.insert(parts, "```" .. (opts.extra_lang or ""))
    table.insert(parts, opts.extra_body)
    table.insert(parts, "```")
  end

  return table.concat(parts, "\n") .. "\n"
end

---@param hunk table
---@param start_lnum integer 1-based
---@param end_lnum integer 1-based
---@return boolean
local function hunk_overlaps(hunk, start_lnum, end_lnum)
  local added = hunk.added or {}
  local hs = added.start or 0
  local hc = added.count or 0
  if hc == 0 then
    -- Pure deletion hunk sits between line `hs` and `hs + 1`
    return (hs >= start_lnum - 1 and hs <= end_lnum)
  end
  local he = hs + hc - 1
  return hs <= end_lnum and he >= start_lnum
end

---@param filepath string
---@param hunks table[]
---@return string
local function format_hunks(filepath, hunks)
  local lines = {
    "--- a/" .. filepath,
    "+++ b/" .. filepath,
  }
  for _, h in ipairs(hunks) do
    if h.head and h.head ~= "" then
      table.insert(lines, h.head)
    end
    if type(h.lines) == "table" then
      for _, l in ipairs(h.lines) do
        table.insert(lines, l)
      end
    end
  end
  return table.concat(lines, "\n")
end

--- Collect git diff context for `<leader>ag` asynchronously when falling back to `git diff`.
---@param snap table
---@param cb fun(diff_text?: string, label?: string, err?: string)
function M.capture_git_context(snap, cb)
  local gs = package.loaded.gitsigns
  local hunks = nil
  if gs and type(gs.get_hunks) == "function" then
    local ok, h = pcall(gs.get_hunks, snap.bufnr)
    if ok and type(h) == "table" then
      hunks = h
    end
  end

  if snap.is_visual then
    local overlapping = {}
    if hunks then
      for _, h in ipairs(hunks) do
        if hunk_overlaps(h, snap.start_row + 1, snap.end_row + 1) then
          table.insert(overlapping, h)
        end
      end
    end
    local diff_text = #overlapping > 0 and format_hunks(snap.filepath, overlapping) or nil
    cb(diff_text, "selection", nil)
    return
  end

  -- Normal mode: prefer current gitsigns hunk under cursor
  if hunks and #hunks > 0 then
    local matching = {}
    for _, h in ipairs(hunks) do
      if hunk_overlaps(h, snap.cursor_row, snap.cursor_row) then
        table.insert(matching, h)
      end
    end
    if #matching > 0 then
      cb(format_hunks(snap.filepath, matching), "hunk", nil)
      return
    end
  end

  -- Fallback: run `git diff HEAD -- <file>`, then `git diff --cached -- <file>`
  if not snap.bufname or snap.bufname == "" then
    cb(nil, nil, "Buffer has no file on disk for git diff")
    return
  end

  local dir = vim.fn.fnamemodify(snap.bufname, ":h")
  vim.system({ "git", "-C", dir, "diff", "HEAD", "--", snap.bufname }, { text = true }, function(res)
    vim.schedule(function()
      local out = vim.trim(res.stdout or "")
      if (res.code or 1) == 0 and out ~= "" then
        cb(res.stdout, "git-diff", nil)
        return
      end
      vim.system({ "git", "-C", dir, "diff", "--cached", "--", snap.bufname }, { text = true }, function(res2)
        vim.schedule(function()
          local out2 = vim.trim(res2.stdout or "")
          if (res2.code or 1) == 0 and out2 ~= "" then
            cb(res2.stdout, "git-diff-cached", nil)
            return
          end
          cb(nil, nil, "No uncommitted git changes found for this buffer")
        end)
      end)
    end)
  end)
end

return M
