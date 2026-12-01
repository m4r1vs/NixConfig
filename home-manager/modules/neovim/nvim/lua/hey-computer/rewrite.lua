-- In-place rewrite fence-stripping and atomic single-undo splice engine (`<leader>ar`)
local M = {}

--- Strip a single accidental outer markdown code fence (``` or ````) while
--- preserving internal indentation and any inner code blocks.
---@param raw string
---@return string
function M.strip_code_fences(raw)
  local text = (raw or ""):gsub("\r\n", "\n")
  -- Drop a single trailing newline added by CLI `--print`
  text = text:gsub("\n$", "")

  local lines = vim.split(text, "\n", { plain = true })
  -- Trim blank lines before/after a fenced response only when outer fences exist
  local first = 1
  local last = #lines
  while first <= last and lines[first]:match("^%s*$") do
    first = first + 1
  end
  while last >= first and lines[last]:match("^%s*$") do
    last = last - 1
  end

  if first < last then
    local open_fence = lines[first]:match("^%s*(```+)[^`]*$")
    if open_fence then
      local close_pattern = "^%s*" .. open_fence .. "%s*$"
      if lines[last]:match(close_pattern) then
        -- Track nested fenced blocks so an outer fence wrapping markdown with inner
        -- code blocks is stripped, while two separate fenced blocks separated by prose are not.
        local inner_depth = 0
        local has_outer_early_close = false
        local inner_open_pattern = "^%s*" .. open_fence .. "+[^`%s]"
        for i = first + 1, last - 1 do
          if lines[i]:match(close_pattern) then
            if inner_depth > 0 then
              inner_depth = inner_depth - 1
            else
              has_outer_early_close = true
              break
            end
          elseif lines[i]:match(inner_open_pattern) then
            inner_depth = inner_depth + 1
          end
        end
        if not has_outer_early_close and inner_depth == 0 then
          local inner = {}
          for i = first + 1, last - 1 do
            table.insert(inner, lines[i])
          end
          return table.concat(inner, "\n")
        end
      end
    end
  end

  return text
end

---@param text string
---@return string[]
local function to_lines(text)
  if text == "" then
    return { "" }
  end
  return vim.split(text, "\n", { plain = true })
end

--- Apply rewritten text back to the buffer captured in `snap` as a single atomic undoable edit.
--- Validates `b:changedtick` before mutating; if stale, saves cleaned output to `"` and `+`.
---@param snap table
---@param raw_output string
---@return boolean ok
---@return string? message
function M.apply(snap, raw_output)
  local cleaned = M.strip_code_fences(raw_output)

  if not vim.api.nvim_buf_is_valid(snap.bufnr) then
    vim.fn.setreg('"', cleaned)
    pcall(vim.fn.setreg, "+", cleaned)
    return false, "Target buffer no longer exists; rewrite copied to clipboard & unnamed register"
  end

  if vim.b[snap.bufnr].changedtick ~= snap.changedtick then
    vim.fn.setreg('"', cleaned)
    pcall(vim.fn.setreg, "+", cleaned)
    return false, "Buffer changed while Ask Computer was running; rewrite copied to clipboard & unnamed register"
  end

  local new_lines = to_lines(cleaned)
  local bufnr = snap.bufnr

  -- Normal mode: replace the current line
  if not snap.is_visual then
    vim.api.nvim_buf_set_lines(bufnr, snap.start_row, snap.start_row + 1, true, new_lines)
    return true, nil
  end

  -- Linewise visual (`V`)
  if snap.mode == "V" then
    vim.api.nvim_buf_set_lines(bufnr, snap.start_row, snap.end_row + 1, true, new_lines)
    return true, nil
  end

  -- Charwise visual (`v`)
  if snap.mode == "v" then
    local rp = snap.region_pos or {}
    if #rp == 0 then
      vim.api.nvim_buf_set_lines(bufnr, snap.start_row, snap.end_row + 1, true, new_lines)
      return true, nil
    end

    local first_pos = rp[1][1]
    local last_pos = rp[#rp][2]
    local sr = math.max(0, first_pos[2] - 1)
    local sc = math.max(0, first_pos[3] - 1)
    local er = math.max(sr, last_pos[2] - 1)
    local end_line = vim.api.nvim_buf_get_lines(bufnr, er, er + 1, true)[1] or ""
    -- `getregionpos` returns 1-based inclusive end byte (already covering full UTF-8 char),
    -- which equals the 0-based exclusive end byte column for `nvim_buf_set_text`.
    local ec = math.min(#end_line, math.max(0, last_pos[3]))

    vim.api.nvim_buf_set_text(bufnr, sr, sc, er, ec, new_lines)
    return true, nil
  end

  -- Visual-block (`<C-v>` / `"\22"`): column-aware splice applied via ONE `nvim_buf_set_lines`
  -- call over the bounding rows so the entire block edit is a single atomic undo entry.
  if snap.mode == "\22" then
    local rp = snap.region_pos or {}
    if #rp == 0 then
      vim.api.nvim_buf_set_lines(bufnr, snap.start_row, snap.end_row + 1, true, new_lines)
      return true, nil
    end

    local min_row = math.max(0, rp[1][1][2] - 1)
    local max_row = math.max(min_row, rp[#rp][2][2] - 1)
    local orig_lines = vim.api.nvim_buf_get_lines(bufnr, min_row, max_row + 1, true)
    local patched = {}
    local row_span_by_lnum = {}
    for idx, entry in ipairs(rp) do
      local row0 = math.max(0, entry[1][2] - 1)
      row_span_by_lnum[row0] = {
        idx = idx,
        s_col = entry[1][3],
        e_col = entry[2][3],
      }
    end

    for offset = 0, (max_row - min_row) do
      local row0 = min_row + offset
      local orig = orig_lines[offset + 1] or ""
      local span = row_span_by_lnum[row0]
      if not span then
        table.insert(patched, orig)
      else
        local repl
        if span.idx < #rp then
          repl = new_lines[span.idx] or ""
        elseif span.idx == #rp and #new_lines > #rp then
          -- If LLM returned extra lines beyond block height, preserve them without dropping text
          local tail = {}
          for j = span.idx, #new_lines do
            table.insert(tail, new_lines[j])
          end
          repl = table.concat(tail, " ")
        else
          repl = new_lines[span.idx] or ""
        end

        if span.s_col == 0 and span.e_col == 0 then
          -- Empty/short line outside the block's start column
          table.insert(patched, repl ~= "" and (orig .. repl) or orig)
        else
          local sc0 = math.min(#orig, math.max(0, span.s_col - 1))
          local ec0 = math.min(#orig, math.max(sc0, span.e_col))
          local prefix = orig:sub(1, sc0)
          local suffix = orig:sub(ec0 + 1)
          table.insert(patched, prefix .. repl .. suffix)
        end
      end
    end

    vim.api.nvim_buf_set_lines(bufnr, min_row, max_row + 1, true, patched)
    return true, nil
  end

  -- Fallback for any unexpected mode
  vim.api.nvim_buf_set_lines(bufnr, snap.start_row, snap.end_row + 1, true, new_lines)
  return true, nil
end

return M
