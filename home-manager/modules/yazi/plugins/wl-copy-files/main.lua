--- @since 26.5.6

local get_targets = ya.sync(function()
	local tab = cx.active
	local paths = {}
	for _, u in pairs(tab.selected) do
		paths[#paths + 1] = tostring(u.path or u)
	end
	table.sort(paths)
	if #paths == 0 and tab.current.hovered then
		local u = tab.current.hovered.url
		paths[1] = tostring(u.path or u)
	end
	return paths
end)

local function entry()
	local paths = get_targets()
	if #paths == 0 then
		ya.notify {
			title = "System Clipboard",
			content = "No file selected",
			level = "warn",
			timeout = 3,
		}
		return
	end

	local args = { "--" }
	for _, p in ipairs(paths) do
		args[#args + 1] = p
	end

	local output, err = Command("@wlCopyFiles@")
		:arg(args)
		:stdout(Command.NULL)
		:stderr(Command.PIPED)
		:output()

	if not output then
		ya.notify {
			title = "System Clipboard",
			content = "Failed to launch wl-copy-files: " .. tostring(err),
			level = "error",
			timeout = 4,
		}
		return
	end

	if not output.status.success then
		local detail = (output.stderr or ""):gsub("%s+$", "")
		if detail == "" then
			detail = "exit code " .. tostring(output.status.code)
		end
		ya.notify {
			title = "System Clipboard",
			content = "Copy failed: " .. detail,
			level = "error",
			timeout = 4,
		}
		return
	end

	local label
	if #paths == 1 then
		label = paths[1]:match("([^/]+)$") or paths[1]
	else
		label = string.format("%d files", #paths)
	end

	ya.notify {
		title = "System Clipboard",
		content = "Copied " .. label,
		level = "info",
		timeout = 2,
	}
end

return { entry = entry }
