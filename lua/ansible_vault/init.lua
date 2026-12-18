-- Ansible Vault helpers for inline `!vault |` values:
--   encrypt: the visual selection, or the `key: value` on the cursor line
--   decrypt: the block under the cursor, in place (plaintext ends up in the buffer!)
--   copy:    the block under the cursor, decrypted to the system clipboard only
-- Plaintext only travels over stdin: not in argv, not in a temp file.
-- ansible-vault runs from the nearest dir holding ansible.cfg, so it uses that vault password config.

local M = {}

local YAML_RESERVED = {
  ["true"] = true,
  ["false"] = true,
  yes = true,
  no = true,
  on = true,
  off = true,
  y = true,
  n = true,
  null = true,
}

local config = {
  clipboard_timeout = 0, -- seconds before `copy` clears the clipboard; 0 = never
  command_timeout_ms = 10000 -- max duration of an ansible-vault command
}

local function notify(message, level)
  level = level or vim.log.levels.INFO
  vim.notify("ansible-vault: " .. message, level)
end
local function notify_warn(message)
  notify(message, vim.log.levels.WARN)
end
local function notify_error(message)
  notify(message, vim.log.levels.ERROR)
end

function M.setup(options)
  options = options or {}

  local function non_negative_number(num)
    return type(num) == "number" and num >= 0
  end

  vim.validate('clipboard_timeout', options.clipboard_timeout, non_negative_number, true, "a number >= 0")
  vim.validate('command_timeout_ms', options.command_timeout_ms, non_negative_number, true, "a number >= 0")

  for key in pairs(options) do
    if config[key] == nil then
      notify_warn("unknown option: " .. key)
    end
  end


  config = vim.tbl_extend("force", config, options)
end


-- Run the actual ansible-vault command
local function vault(args, input)
  local cwd = vim.fs.root(0, "ansible.cfg") or vim.fn.getcwd()
  local cmd = vim.list_extend({ "ansible-vault" }, args)

  local res = vim.system(cmd, { cwd = cwd, stdin = input, text = true }):wait(config.command_timeout_ms)

  if res.code == 124 then
    return nil, "timed out: no vault password configured in " .. cwd .. "?"
  end
  if res.code ~= 0 then
    return nil, vim.trim(res.stderr or "")
  end
  return res.stdout
end

-- Leading whitespace plus an optional list dash: the column the line's mapping key starts at.
local function key_lead(line)
  return line:match("^%s*%-%s+") or line:match("^%s*")
end

-- 0-based, end-exclusive range of the charwise visual selection; leaves visual mode.
local function selection_range()
  local region = vim.fn.getregionpos(vim.fn.getpos("v"), vim.fn.getpos("."), { type = "v" })
  local first, last = region[1][1], region[#region][2]
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
  return first[2] - 1, first[3] - 1, last[2] - 1, last[3]
end

-- Leading quoted scalar of `rest` ('' is the only escape allowed), or nil.
local function quoted_token(rest)
  local q = rest:sub(1, 1)
  local i = 2
  while true do
    local j = rest:find(q, i, true)
    if not j then return nil end
    if q == "'" and rest:sub(j + 1, j + 1) == "'" then
      i = j + 2
    else
      return rest:sub(1, j)
    end
  end
end

-- 0-based, end-exclusive range of the plain or quoted scalar in `key: value` on the cursor line.
-- Quotes are left out of the plaintext but replaced along with it.
local function cursor_value_range()
  local row = vim.api.nvim_win_get_cursor(0)[1] - 1
  local line = vim.api.nvim_buf_get_lines(0, row, row + 1, true)[1]
  local prefix = line:match("^%s*[^#:]-:%s+")
  if not prefix then return nil, "no `key: value` on this line" end
  local rest = line:sub(#prefix + 1)
  if rest:match("^!vault") then return nil, "value is already vaulted" end
  if rest:match("^[|>]") then return nil, "block scalar: select the value in visual mode" end

  local token, plain
  if rest:match("^[\"']") then
    token = quoted_token(rest)
    local after = token and rest:sub(#token + 1)
    if not token or token:find("\\", 1, true) or not (after:match("^%s*$") or after:match("^%s+#")) then
      return nil, "quoted value with escapes: select it in visual mode"
    end
    plain = token:sub(2, -2)
    if token:sub(1, 1) == "'" then plain = plain:gsub("''", "'") end
  else
    token = rest:gsub("%s+#.*$", ""):gsub("%s+$", "")
    plain = token
  end
  if plain == "" then return nil, "empty value" end
  return { row, #prefix, row, #prefix + #token, plain = plain }
end

local function replace_with_vault(srow, scol, erow, ecol, plain)
  local out, err = vault({ "encrypt_string" }, plain)
  if not out then return nil, err end
  local line = vim.api.nvim_buf_get_lines(0, srow, srow + 1, true)[1]
  local indent = string.rep(" ", #key_lead(line) + 2)
  local block = { "!vault |" }
  for l in out:gmatch("[^\n]+") do
    local cipher = vim.trim(l)
    if cipher ~= "!vault |" then table.insert(block, indent .. cipher) end
  end
  local tail = vim.api.nvim_buf_get_text(0, erow, ecol, erow, -1, {})[1]
  if tail:match("%S") then
    -- keep a trailing comment on the header line, after `!vault |`
    block[1] = block[1] .. tail
    ecol = -1
  end
  vim.api.nvim_buf_set_text(0, srow, scol, erow, ecol, block)
  return true
end

function M.encrypt()
  local mode = vim.fn.mode()
  local ok, err
  if mode == "v" then
    local srow, scol, erow, ecol = selection_range()
    local plain = table.concat(vim.api.nvim_buf_get_text(0, srow, scol, erow, ecol, {}), "\n")
    ok, err = replace_with_vault(srow, scol, erow, ecol, plain)
  elseif mode == "n" then
    local r, error = cursor_value_range()
    if not r then return notify_error(error) end
    ok, err = replace_with_vault(r[1], r[2], r[3], r[4], r.plain)
  else
    return notify_error("use normal mode or a characterwise (v) selection")
  end
  if not ok then notify_error(err) end
end

local function is_cipher_line(line)
  return line:match("^%s+%$ANSIBLE_VAULT;") or line:match("^%s+%x+%s*$")
end

-- The `!vault |` block around the cursor: 0-based header/last rows and the decrypted value.
local function decrypt_block()
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  while row >= 1 and not lines[row]:find("!vault%s*|") do
    if not is_cipher_line(lines[row]) then break end
    row = row - 1
  end
  if row < 1 or not lines[row]:find("!vault%s*|") then
    return nil, "cursor is not on a !vault block"
  end

  local blob, last = {}, row
  for i = row + 1, #lines do
    if not is_cipher_line(lines[i]) then break end
    table.insert(blob, vim.trim(lines[i]))
    last = i
  end
  if #blob == 0 then return nil, "!vault block has no ciphertext" end
  local plain, err = vault({ "decrypt", "--output", "-" }, table.concat(blob, "\n") .. "\n")
  if not plain then return nil, err end
  return { header = row - 1, last = last - 1, lines = lines, plain = plain }
end

-- Single-line value as a YAML string scalar: plain when unambiguous, else single-quoted.
local function yaml_scalar(s)
  if s:match("^[%a_/][%w_%./@=+%-]*$") and not YAML_RESERVED[s:lower()] then return s end
  return "'" .. s:gsub("'", "''") .. "'"
end

function M.decrypt()
  local b, err = decrypt_block()
  if not b then return notify_error(err) end
  local header = b.lines[b.header + 1]
  local s, e = header:find("!vault%s*|")
  local head, tail = header:sub(1, s - 1), header:sub(e + 1)

  local new, cursor -- cursor: (1,0)-indexed first character of the value
  if not b.plain:find("\n") then
    local value = yaml_scalar(b.plain)
    new = { head .. value .. tail }
    cursor = { b.header + 1, #head + (value ~= b.plain and 1 or 0) } -- skip the opening quote
  else
    local indent = b.lines[b.header + 2]:match("^%s*")
    local chomp = b.plain:sub(-2) == "\n\n" and "+" or b.plain:sub(-1) == "\n" and "" or "-"
    local body = chomp == "-" and b.plain or b.plain:sub(1, -2)
    local indicator = body:match("^%s") and tostring(#indent - #key_lead(header)) or ""
    new = { head .. "|" .. indicator .. chomp .. tail }
    for _, l in ipairs(vim.split(body, "\n", { plain = true })) do
      table.insert(new, l == "" and "" or indent .. l)
    end
    cursor = { b.header + 2, #indent }
  end
  vim.api.nvim_buf_set_lines(0, b.header, b.last + 1, true, new)
  vim.api.nvim_win_set_cursor(0, cursor)
end

function M.copy()
  local b, err = decrypt_block()
  if not b then return notify_error(err) end
  vim.fn.setreg("+", b.plain)
  local t = config.clipboard_timeout
  if t == 0 then
    return notify("decrypted to clipboard")
  end
  notify(("decrypted to clipboard, clearing in %ds"):format(t))
  vim.defer_fn(function()
    -- leave it alone if something else was copied meanwhile
    if vim.fn.getreg("+") == b.plain then vim.fn.setreg("+", "") end
  end, t * 1000)
end

return M
