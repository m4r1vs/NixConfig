-- TODO: Move this plugin into a standalone repository: nvim-hey-computer
local M = {}

local cli = require("hey-computer.cli")
local context = require("hey-computer.context")
local rewrite = require("hey-computer.rewrite")
local telescope_recall = require("hey-computer.telescope")

local state = {
  last_turn_id = nil,
  active_rewrite = nil,
  setup_done = false,
}

---@param turn_id? integer|string
function M.set_last_turn_id(turn_id)
  state.last_turn_id = turn_id
end

---@return integer|string|nil
function M.get_last_turn_id()
  return state.last_turn_id
end

---@param opts HeyComputerAskOpts
---@param sent_label string
local function dispatch_desktop(opts, sent_label)
  cli.ask(opts, function(res)
    if res.code == 0 then
      cli.notify(sent_label, vim.log.levels.INFO)
    else
      local err = vim.trim(res.stderr)
      cli.notify("Ask Computer failed" .. (err ~= "" and (": " .. err) or ""), vim.log.levels.ERROR)
    end
  end)
end

--- `<leader>aa` (`n`, `x`): Ask Computer with prompt + selection/cursor + file/LSP diagnostics.
function M.ask()
  local snap = context.capture()
  vim.ui.input({ prompt = "Ask Computer: " }, function(input)
    if not input or not input:match("%S") then
      return
    end
    state.last_turn_id = nil
    local prompt = string.format("%s %s", context.location_tag(snap), vim.trim(input))
    local attachment = context.format_attachment(snap, { include_surrounding = true })
    dispatch_desktop({
      prompt = prompt,
      context = attachment,
      context_label = "ask",
      new = true,
      print = false,
      source = "typed",
      signal_waybar = true,
    }, "Sent to Computer…")
  end)
end

--- `<leader>ah` (`n`, `x`): Zero-prompt explanation of selection or symbol/treesitter context + diagnostics.
function M.explain()
  local snap = context.capture({ exit_visual = true })
  state.last_turn_id = nil
  local prompt
  if snap.is_visual then
    prompt = context.location_tag(snap)
      .. " Explain the selected code concisely: what it does, non-obvious edge cases, and any active diagnostics."
  else
    local subject = (snap.cword and snap.cword ~= "") and ("`" .. snap.cword .. "`") or "the code at the cursor"
    prompt = string.format(
      "%s Explain %s concisely in its surrounding context, including any active diagnostics.",
      context.location_tag(snap),
      subject
    )
  end
  local attachment = context.format_attachment(snap, { include_surrounding = true })
  dispatch_desktop({
    prompt = prompt,
    context = attachment,
    context_label = "explain",
    new = true,
    print = false,
    source = "typed",
    signal_waybar = true,
  }, "Sent to Computer (Explain)…")
end

--- `<leader>ad` (`n`, `x`): Diagnose & Fix LSP Error (line/selection diagnostics, falling back to buffer).
function M.diagnose()
  local snap = context.capture({ fallback_buffer_diagnostics = true, exit_visual = true })
  if not snap.diagnostics or #snap.diagnostics == 0 then
    cli.notify("No LSP diagnostics found in this buffer", vim.log.levels.WARN)
    return
  end
  state.last_turn_id = nil
  local scope_hint = snap.diagnostics_scope == "buffer" and "buffer" or "active"
  local prompt = string.format(
    "%s Diagnose the %s LSP diagnostic(s), explain the root cause, and provide a concrete fix.",
    context.location_tag(snap),
    scope_hint
  )
  local attachment = context.format_attachment(snap, { include_surrounding = true })
  dispatch_desktop({
    prompt = prompt,
    context = attachment,
    context_label = "diagnose",
    new = true,
    print = false,
    source = "typed",
    signal_waybar = true,
  }, "Sent to Computer (Diagnose)…")
end

--- `<leader>ar` (`n`, `x`): Rewrite / Transform In-Place (`--profile fast --new --print`).
function M.rewrite()
  local snap = context.capture()
  vim.ui.input({ prompt = "Rewrite instruction: " }, function(input)
    if not input or not input:match("%S") then
      return
    end

    local rules = {
      "Rewrite ONLY the target text according to the instruction below.",
      "Output ONLY the raw replacement text — no explanations, no commentary, no surrounding markdown code fences.",
      "Preserve appropriate indentation and style for the file.",
    }
    if snap.mode == "\22" then
      table.insert(
        rules,
        string.format(
          "This is a visual-block column selection with exactly %d line(s); output exactly %d line(s) corresponding 1-to-1 to each row of the block.",
          #snap.region_lines,
          #snap.region_lines
        )
      )
    end

    local prompt = table.concat({
      context.location_tag(snap),
      table.concat(rules, " "),
      "",
      "Instruction: " .. vim.trim(input),
    }, "\n")

    local target_title = snap.is_visual and "Target Selection to Replace" or "Target Line to Replace"
    local attachment = context.format_attachment(snap, {
      include_surrounding = true,
      extra_title = target_title,
      extra_body = snap.text,
      extra_lang = snap.filetype,
    })

    local progress = cli.start_progress("Rewrite", "Transforming in-place…")
    state.active_rewrite = cli.ask({
      prompt = prompt,
      context = attachment,
      context_label = "rewrite",
      profile = "fast",
      new = true,
      print = true,
      source = "typed",
    }, function(res)
      state.active_rewrite = nil
      if res.code ~= 0 then
        progress.cancel("Rewrite failed")
        local err = vim.trim(res.stderr)
        cli.notify("Rewrite failed" .. (err ~= "" and (": " .. err) or ""), vim.log.levels.ERROR)
        return
      end

      local ok, msg = rewrite.apply(snap, res.stdout)
      if ok then
        progress.finish("Applied rewrite")
      else
        progress.cancel("Rewrite skipped")
        cli.notify(msg or "Failed to apply rewrite", vim.log.levels.WARN)
      end
    end)
  end)
end

---@param snap table
---@param input string
---@param reply_to? integer|string
local function send_followup(snap, input, reply_to)
  local prompt = string.format("%s %s", context.location_tag(snap), vim.trim(input))
  local attachment = context.format_attachment(snap, { include_surrounding = true })
  local label = reply_to and string.format("Sent follow-up (#%s) to Computer…", tostring(reply_to))
    or "Sent follow-up to Computer…"
  dispatch_desktop({
    prompt = prompt,
    context = attachment,
    context_label = "followup",
    new = false,
    reply_to = reply_to,
    print = false,
    source = "typed",
    signal_waybar = true,
  }, label)
end

--- Follow up on a specific turn ID (used by Telescope `<C-f>`).
---@param turn_id integer|string
function M.followup_turn(turn_id)
  local snap = context.capture()
  state.last_turn_id = turn_id
  vim.ui.input({ prompt = string.format("Follow-up (#%s): ", tostring(turn_id)) }, function(input)
    if not input or not input:match("%S") then
      return
    end
    send_followup(snap, input, turn_id)
  end)
end

--- `<leader>af` (`n`, `x`): Follow-up on active thread (tracked turn ID, or `last --json` ID, omitting `--new`).
function M.followup()
  local snap = context.capture()
  local prompt_label = state.last_turn_id
      and string.format("Follow-up (#%s): ", tostring(state.last_turn_id))
    or "Follow-up on thread: "
  vim.ui.input({ prompt = prompt_label }, function(input)
    if not input or not input:match("%S") then
      return
    end
    if state.last_turn_id ~= nil then
      send_followup(snap, input, state.last_turn_id)
      return
    end
    cli.last_json(function(data)
      local reply_to = data and data.id or nil
      send_followup(snap, input, reply_to)
    end)
  end)
end

--- `<leader>ab` (`n`, `x`): Ask in Background (`--background --new`), notify task ID, signal Waybar watch.
function M.ask_background()
  local snap = context.capture()
  vim.ui.input({ prompt = "Ask Computer (background): " }, function(input)
    if not input or not input:match("%S") then
      return
    end
    local prompt = string.format("%s %s", context.location_tag(snap), vim.trim(input))
    local attachment = context.format_attachment(snap, { include_surrounding = true })
    cli.ask({
      prompt = prompt,
      context = attachment,
      context_label = "background",
      background = true,
      new = true,
      print = false,
      source = "typed",
      signal_waybar = true,
    }, function(res)
      if res.code == 0 then
        local task_id = vim.trim(res.stdout)
        if task_id ~= "" then
          cli.notify(string.format("Background task #%s started", task_id), vim.log.levels.INFO)
        else
          cli.notify("Background task started", vim.log.levels.INFO)
        end
      else
        local err = vim.trim(res.stderr)
        cli.notify("Background ask failed" .. (err ~= "" and (": " .. err) or ""), vim.log.levels.ERROR)
      end
    end)
  end)
end

--- `<leader>ag` (`n`, `x`): Review visual selection or current `gitsigns` hunk / buffer `git diff`.
function M.review_git()
  local snap = context.capture({ exit_visual = true })
  context.capture_git_context(snap, function(diff_text, label, err)
    if err then
      cli.notify(err, vim.log.levels.WARN)
      return
    end
    state.last_turn_id = nil
    local prompt = context.location_tag(snap)
      .. " Review this git diff / change for bugs, subtle regressions, edge cases, and maintainability improvements."
    local attachment = context.format_attachment(snap, {
      include_surrounding = true,
      extra_title = "Git Diff (" .. (label or "diff") .. ")",
      extra_body = diff_text,
      extra_lang = "diff",
    })
    dispatch_desktop({
      prompt = prompt,
      context = attachment,
      context_label = "git-review",
      new = true,
      print = false,
      source = "typed",
      signal_waybar = true,
    }, "Sent to Computer (Git Review)…")
  end)
end

--- `<leader>ao` (`n`): Open last tracked turn (or last answer) in native viewer.
function M.open_last()
  cli.open_viewer(state.last_turn_id)
end

--- `<leader>sa` (`n`): Telescope recall picker over `hey-computer recall --json --plain`.
---@param query? string
function M.recall(query)
  telescope_recall.open({
    query = query,
    user_only = true,
    on_followup = function(turn_id)
      M.followup_turn(turn_id)
    end,
  })
end

--- Cancel an in-flight in-place rewrite if one is running.
function M.cancel()
  if state.active_rewrite then
    pcall(function()
      state.active_rewrite:kill("sigterm")
    end)
    state.active_rewrite = nil
    cli.notify("Cancelled in-place rewrite", vim.log.levels.INFO)
  else
    cli.notify("No active in-place rewrite to cancel", vim.log.levels.INFO)
  end
end

function M.setup()
  if not cli.is_available() then
    return
  end
  if state.setup_done then
    return
  end
  state.setup_done = true

  vim.keymap.set({ "n", "x" }, "<leader>aa", M.ask, { desc = "Ask Computer" })
  vim.keymap.set({ "n", "x" }, "<leader>ah", M.explain, { desc = "Explain This" })
  vim.keymap.set({ "n", "x" }, "<leader>ad", M.diagnose, { desc = "Diagnose & Fix LSP Error" })
  vim.keymap.set({ "n", "x" }, "<leader>ar", M.rewrite, { desc = "Rewrite In-Place" })
  vim.keymap.set({ "n", "x" }, "<leader>af", M.followup, { desc = "Follow-up on Thread" })
  vim.keymap.set({ "n", "x" }, "<leader>ab", M.ask_background, { desc = "Ask in Background" })
  vim.keymap.set({ "n", "x" }, "<leader>ag", M.review_git, { desc = "Review Git Hunk / Diff" })
  vim.keymap.set("n", "<leader>ao", M.open_last, { desc = "Open Last Answer in Viewer" })
  vim.keymap.set("n", "<leader>sa", function()
    M.recall()
  end, { desc = "Search Ask Computer" })

  vim.api.nvim_create_user_command("HeyComputerAsk", function()
    M.ask()
  end, { desc = "Ask Computer with current buffer context" })

  vim.api.nvim_create_user_command("HeyComputerRecall", function(cmd_opts)
    M.recall(cmd_opts.args)
  end, { nargs = "*", desc = "Search Ask Computer history in Telescope" })

  vim.api.nvim_create_user_command("HeyComputerLast", function()
    M.open_last()
  end, { desc = "Open last Ask Computer answer in viewer" })

  vim.api.nvim_create_user_command("HeyComputerCancel", function()
    M.cancel()
  end, { desc = "Cancel active Ask Computer in-place rewrite" })
end

return M
