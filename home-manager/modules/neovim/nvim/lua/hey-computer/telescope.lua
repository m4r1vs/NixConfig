-- Telescope recall picker for Ask Computer (`<leader>sa`)
local M = {}

local cli = require("hey-computer.cli")

---@param s? string
---@param max_len integer
---@return string
local function single_line(s, max_len)
  local cleaned = (s or ""):gsub("[\r\n]+", " "):gsub("%s+", " ")
  cleaned = vim.trim(cleaned)
  if #cleaned > max_len then
    return cleaned:sub(1, max_len - 1) .. "…"
  end
  return cleaned
end

---@param hit table
---@return string[]
function M.format_preview_lines(hit)
  local lines = {}
  local id = hit.id ~= nil and tostring(hit.id) or "?"
  local created = hit.created_local or ""
  local profile = hit.profile and hit.profile ~= "" and hit.profile or "default"
  local lane = hit.lane and hit.lane ~= "" and hit.lane or "interactive"

  table.insert(lines, string.format("# Turn #%s  ·  %s  ·  %s (%s)", id, created, profile, lane))
  table.insert(lines, "")
  table.insert(lines, "## Request")
  local req = hit.request or hit.req_snippet or ""
  for _, l in ipairs(vim.split(req:gsub("\r\n", "\n"), "\n", { plain = true })) do
    table.insert(lines, l)
  end
  table.insert(lines, "")
  table.insert(lines, "## Answer")
  local ans = hit.answer or hit.ans_snippet or ""
  for _, l in ipairs(vim.split(ans:gsub("\r\n", "\n"), "\n", { plain = true })) do
    table.insert(lines, l)
  end
  return lines
end

---@param hit table
---@return table
function M.make_entry(hit)
  local id = hit.id ~= nil and tostring(hit.id) or "?"
  local created = hit.created_local or ""
  local profile = hit.profile and hit.profile ~= "" and hit.profile or "default"
  local req_preview = single_line(hit.req_snippet or hit.request, 80)
  local display = string.format("#%-4s %s  [%-7s]  %s", id, created, profile, req_preview)

  local ordinal = table.concat({
    "#" .. id,
    created,
    profile,
    hit.lane or "",
    hit.request or hit.req_snippet or "",
    hit.answer or hit.ans_snippet or "",
  }, " ")

  return {
    value = hit,
    display = display,
    ordinal = ordinal,
  }
end

---@param bufnr integer
---@param winid integer
---@param text string
local function insert_at_cursor(bufnr, winid, text)
  if not vim.api.nvim_buf_is_valid(bufnr) or not vim.bo[bufnr].modifiable then
    vim.fn.setreg('"', text)
    pcall(vim.fn.setreg, "+", text)
    cli.notify("Buffer is not modifiable; copied answer to clipboard", vim.log.levels.WARN)
    return
  end

  local cleaned = (text or ""):gsub("\r\n", "\n"):gsub("\n$", "")
  local lines = vim.split(cleaned, "\n", { plain = true })

  local row0, col0 = 0, 0
  if vim.api.nvim_win_is_valid(winid) and vim.api.nvim_win_get_buf(winid) == bufnr then
    local cur = vim.api.nvim_win_get_cursor(winid)
    row0 = math.max(0, cur[1] - 1)
    col0 = cur[2]
  else
    row0 = math.max(0, vim.api.nvim_buf_line_count(bufnr) - 1)
    col0 = 0
  end

  local cur_line = vim.api.nvim_buf_get_lines(bufnr, row0, row0 + 1, true)[1] or ""
  col0 = math.min(#cur_line, col0)

  if #lines == 1 then
    vim.api.nvim_buf_set_text(bufnr, row0, col0, row0, col0, lines)
  elseif cur_line:match("^%s*$") then
    vim.api.nvim_buf_set_lines(bufnr, row0, row0 + 1, true, lines)
  else
    vim.api.nvim_buf_set_lines(bufnr, row0 + 1, row0 + 1, true, lines)
  end
  cli.notify("Inserted answer into buffer", vim.log.levels.INFO)
end

---@param opts? { query?: string, user_only?: boolean, on_followup?: fun(turn_id: integer|string) }
function M.open(opts)
  opts = opts or {}
  local ok_pickers, pickers = pcall(require, "telescope.pickers")
  if not ok_pickers then
    cli.notify("telescope.nvim is not installed", vim.log.levels.ERROR)
    return
  end
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local previewers = require("telescope.previewers")

  local origin_buf = vim.api.nvim_get_current_buf()
  local origin_win = vim.api.nvim_get_current_win()
  local user_only = opts.user_only ~= false
  local initial_query = opts.query or ""

  local function make_title(query_str, is_user_only)
    local scope = is_user_only and "user" or "all"
    local qpart = (query_str and query_str ~= "") and (" · FTS5: " .. query_str) or ""
    return string.format("Ask Computer Recall [%s%s] (<CR> ins | <C-y> yank | <C-o> view | <C-f> reply | <C-s> FTS5 | <C-a> all)", scope, qpart)
  end

  local function launch_picker(hits, query_str, is_user_only)
    local previewer = previewers.new_buffer_previewer({
      title = "Turn Preview",
      define_preview = function(self, entry)
        local hit = entry and entry.value
        if not hit then
          return
        end
        local lines = M.format_preview_lines(hit)
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
        vim.bo[self.state.bufnr].filetype = "markdown"
        if self.state.winid and vim.api.nvim_win_is_valid(self.state.winid) then
          vim.wo[self.state.winid].wrap = true
          vim.wo[self.state.winid].linebreak = true
        end
      end,
    })

    pickers
      .new({}, {
        prompt_title = make_title(query_str, is_user_only),
        finder = finders.new_table({
          results = hits,
          entry_maker = M.make_entry,
        }),
        sorter = conf.generic_sorter({}),
        previewer = previewer,
        attach_mappings = function(prompt_bufnr, map)
          local function selected_hit()
            local entry = action_state.get_selected_entry()
            return entry and entry.value or nil
          end

          -- <CR> (and <C-l> via select_default): insert full answer at cursor
          actions.select_default:replace(function()
            local hit = selected_hit()
            actions.close(prompt_bufnr)
            if not hit then
              return
            end
            local answer = hit.answer or hit.ans_snippet or ""
            insert_at_cursor(origin_buf, origin_win, answer)
          end)

          -- <C-y>: yank full answer to clipboard & unnamed register
          local function yank_answer()
            local hit = selected_hit()
            if not hit then
              return
            end
            local answer = hit.answer or hit.ans_snippet or ""
            vim.fn.setreg('"', answer)
            pcall(vim.fn.setreg, "+", answer)
            actions.close(prompt_bufnr)
            cli.notify(string.format("Yanked answer from turn #%s", tostring(hit.id or "?")), vim.log.levels.INFO)
          end

          -- <C-o>: open turn in native viewer
          local function open_in_viewer()
            local hit = selected_hit()
            if not hit or not hit.id then
              return
            end
            actions.close(prompt_bufnr)
            cli.open_viewer(hit.id)
          end

          -- <C-f>: follow up on selected turn (`--reply-to <id>`)
          local function followup_turn()
            local hit = selected_hit()
            if not hit or not hit.id then
              return
            end
            actions.close(prompt_bufnr)
            if opts.on_followup then
              local turn_id = hit.id
              vim.schedule(function()
                opts.on_followup(turn_id)
              end)
            end
          end

          -- <C-s>: live SQLite FTS5 re-query with current prompt text
          local function requery_fts5()
            local picker = action_state.get_current_picker(prompt_bufnr)
            local live_query = action_state.get_current_line() or ""
            cli.recall({ query = live_query, user_only = is_user_only }, function(new_hits, err)
              if err then
                cli.notify("Recall FTS5 query failed: " .. err, vim.log.levels.ERROR)
                return
              end
              if not vim.api.nvim_buf_is_valid(prompt_bufnr) then
                return
              end
              query_str = live_query
              picker:refresh(
                finders.new_table({
                  results = new_hits or {},
                  entry_maker = M.make_entry,
                }),
                { reset_prompt = false }
              )
              if picker.prompt_border and picker.prompt_border.change_title then
                pcall(picker.prompt_border.change_title, picker.prompt_border, make_title(query_str, is_user_only))
              end
            end)
          end

          -- <C-a>: toggle `--user-only` vs all turns (including automated/restricted)
          local function toggle_all()
            local picker = action_state.get_current_picker(prompt_bufnr)
            is_user_only = not is_user_only
            cli.recall({ query = query_str, user_only = is_user_only }, function(new_hits, err)
              if err then
                cli.notify("Recall refresh failed: " .. err, vim.log.levels.ERROR)
                return
              end
              if not vim.api.nvim_buf_is_valid(prompt_bufnr) then
                return
              end
              picker:refresh(
                finders.new_table({
                  results = new_hits or {},
                  entry_maker = M.make_entry,
                }),
                { reset_prompt = false }
              )
              if picker.prompt_border and picker.prompt_border.change_title then
                pcall(picker.prompt_border.change_title, picker.prompt_border, make_title(query_str, is_user_only))
              end
            end)
          end

          for _, mode in ipairs({ "i", "n" }) do
            map(mode, "<C-y>", yank_answer)
            map(mode, "<C-o>", open_in_viewer)
            map(mode, "<C-f>", followup_turn)
            map(mode, "<C-s>", requery_fts5)
            map(mode, "<C-a>", toggle_all)
          end

          return true
        end,
      })
      :find()
  end

  cli.recall({ query = initial_query, user_only = user_only }, function(hits, err)
    if err then
      cli.notify("Recall failed: " .. err, vim.log.levels.ERROR)
      return
    end
    launch_picker(hits or {}, initial_query, user_only)
  end)
end

return M
