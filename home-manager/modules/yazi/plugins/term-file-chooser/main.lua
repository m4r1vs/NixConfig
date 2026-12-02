--- @since 26.5.6

local get_context = ya.sync(function()
	local tab = cx.active
	local cwd = tostring(tab.current.cwd)
	local h = tab.current.hovered
	if not h then
		return cwd, nil, false
	end
	return cwd, h.name, h.cha.is_dir
end)

local function write_out(out_path, value)
	local f, err = io.open(out_path, "w")
	if not f then
		ya.notify {
			title = "File Chooser Error",
			content = "Failed to write selection: " .. tostring(err),
			level = "error",
			timeout = 4,
		}
		return false
	end
	f:write(value .. "\n")
	f:close()
	return true
end

local function normalize_target(cwd, raw_value)
	local trimmed = (raw_value or ""):match("^%s*(.-)%s*$")
	if trimmed == "" then
		return nil, "Filename cannot be empty."
	end
	if trimmed:sub(-1) == "/" then
		return nil, "Target path cannot end with '/'."
	end
	if trimmed:sub(1, 1) == "/" then
		return trimmed, nil
	end
	if cwd == "/" then
		return "/" .. trimmed, nil
	end
	return cwd .. "/" .. trimmed, nil
end

local function do_save(out_path, initial_name)
	local cwd = get_context()
	local value, event = ya.input {
		title = "Save file in " .. cwd .. ":",
		value = initial_name or "",
		pos = { "top-center", y = 3, w = 64 },
	}
	if event ~= 1 then
		return
	end

	local target, err = normalize_target(cwd, value)
	if not target then
		ya.notify {
			title = "Invalid Filename",
			content = err,
			level = "error",
			timeout = 3,
		}
		return
	end

	local target_url = Url(target)
	local parent = target_url.parent
	if parent then
		local pcha = fs.cha(parent)
		if not (pcha and pcha.is_dir) then
			ya.notify {
				title = "Cannot Save",
				content = "Parent directory does not exist: " .. tostring(parent),
				level = "error",
				timeout = 4,
			}
			return
		end
	end

	local cha = fs.cha(target_url)
	if cha then
		if cha.is_dir then
			ya.notify {
				title = "Cannot Save",
				content = target .. " is a directory.",
				level = "error",
				timeout = 3,
			}
			return
		end

		local confirmed = ya.confirm {
			pos = { "center", w = 60, h = 8 },
			title = "Overwrite existing file?",
			body = ui.Text(target):wrap(ui.Wrap.YES),
		}
		if not confirmed then
			return
		end
	end

	if write_out(out_path, target) then
		ya.emit("quit", { no_cwd_file = true })
	end
end

local function setup()
	local mode = os.getenv("TERM_FILE_CHOOSER_MODE")
	if not mode or mode == "" then
		return
	end

	local suggested_name = os.getenv("TERM_FILE_CHOOSER_NAME") or ""
	local badge, hint, color

	if mode == "save" then
		badge = suggested_name ~= "" and (" [SAVE: " .. suggested_name .. "] ") or " [SAVE] "
		hint = " <C-s> save here · <Enter> enter/save · q cancel "
		color = "green"
	elseif mode == "directory" then
		badge = " [PICK DIR] "
		hint = " <C-s> pick cwd · q cancel "
		color = "yellow"
	elseif mode == "open-multi" then
		badge = " [OPEN FILES] "
		hint = " <Space> mark · <Enter> select · q cancel "
		color = "blue"
	else
		badge = " [OPEN FILE] "
		hint = " <Enter> select · q cancel "
		color = "blue"
	end

	Header:children_add(function()
		return ui.Line {
			ui.Span(badge):style(ui.Style():fg(color):bold()),
			ui.Span(hint):style(ui.Style():dim()),
		}
	end, 500, Header.RIGHT)
end

local function entry(_, job)
	local mode = os.getenv("TERM_FILE_CHOOSER_MODE") or ""
	local out_path = os.getenv("TERM_FILE_CHOOSER_OUT") or ""
	local suggested_name = os.getenv("TERM_FILE_CHOOSER_NAME") or ""
	local action = job.args and job.args[1] or ""

	if action == "save" then
		if mode == "" or out_path == "" then
			return
		end
		if mode == "directory" then
			local cwd = get_context()
			if write_out(out_path, cwd) then
				ya.emit("quit", { no_cwd_file = true })
			end
		elseif mode == "save" then
			local initial = (job.args and job.args[2]) or suggested_name
			do_save(out_path, initial)
		end
		return
	end

	if action == "enter" then
		if mode == "" then
			ya.emit("open", {})
			return
		end
		if mode == "save" then
			local _, hovered_name, hovered_is_dir = get_context()
			if hovered_is_dir then
				ya.emit("enter", {})
			elseif hovered_name then
				do_save(out_path, hovered_name)
			else
				do_save(out_path, suggested_name)
			end
		elseif mode == "directory" then
			local _, _, hovered_is_dir = get_context()
			if hovered_is_dir then
				ya.emit("enter", {})
			end
		else
			ya.emit("open", {})
		end
		return
	end

	if action == "smart-l" then
		if mode == "" then
			ya.emit("plugin", { "smart-enter" })
			return
		end
		local _, _, hovered_is_dir = get_context()
		if hovered_is_dir then
			ya.emit("enter", {})
		elseif mode == "open" or mode == "open-multi" then
			ya.emit("open", { hovered = true })
		end
		return
	end
end

return { setup = setup, entry = entry }
