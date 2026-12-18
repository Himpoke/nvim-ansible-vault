-- ansible-vault never runs: vim.system is stubbed per test.

---@diagnostic disable: duplicate-set-field

local clipboard = {}
vim.g.clipboard = {
  name = "spec",
  copy = { ["+"] = function(l) clipboard = l end, ["*"] = function(l) clipboard = l end },
  paste = { ["+"] = function() return clipboard end, ["*"] = function() return clipboard end },
}

local CIPHER = { "$ANSIBLE_VAULT;1.1;AES256", "6162", "6364" }

local vault, calls, result, notes

local function set_buf(lines, row)
  vim.cmd("enew!")
  vim.api.nvim_buf_set_lines(0, 0, -1, true, lines)
  vim.api.nvim_win_set_cursor(0, { row or 1, 0 })
  vim.o.undolevels = vim.o.undolevels -- break the undo sequence: setup isn't part of the next change
end

local function buf()
  return vim.api.nvim_buf_get_lines(0, 0, -1, true)
end

-- `pw: !vault |` block with ciphertext indented by `indent`
local function vaulted(header, indent)
  local lines = { header }
  for _, c in ipairs(CIPHER) do table.insert(lines, indent .. c) end
  return lines
end

before_each(function()
  package.loaded["ansible_vault"] = nil
  vault = require("ansible_vault")
  calls, notes, clipboard = {}, {}, {}
  result = { code = 0, stdout = "", stderr = "" }
  vim.system = function(cmd, opts)
    table.insert(calls, { cmd = cmd, opts = opts })
    return { wait = function() return result end }
  end
  vim.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end
end)

describe("encrypt (normal mode)", function()
  before_each(function()
    -- ansible-vault's own output: header plus 10-space indented cipher lines
    local lines = vim.tbl_map(function(c) return "          " .. c end, CIPHER)
    result.stdout = "!vault |\n" .. table.concat(lines, "\n") .. "\n"
  end)

  it("replaces a plain value, passing it over stdin only", function()
    set_buf({ "pw: secret" })
    vault.encrypt()
    assert.same(vaulted("pw: !vault |", "  "), buf())
    assert.same({ "ansible-vault", "encrypt_string" }, calls[1].cmd)
    assert.equal("secret", calls[1].opts.stdin)
  end)

  it("unquotes single-quoted values", function()
    set_buf({ "pw: 'it''s'" })
    vault.encrypt()
    assert.equal("it's", calls[1].opts.stdin)
    assert.equal("pw: !vault |", buf()[1])
  end)

  it("unquotes double-quoted values without escapes", function()
    set_buf({ 'pw: "a b"' })
    vault.encrypt()
    assert.equal("a b", calls[1].opts.stdin)
  end)

  it("keeps a trailing comment on the header line", function()
    set_buf({ "pw: secret # note" })
    vault.encrypt()
    assert.equal("secret", calls[1].opts.stdin)
    assert.equal("pw: !vault | # note", buf()[1])
  end)

  it("indents the cipher past the key of a list item", function()
    set_buf({ "  - pw: secret" })
    vault.encrypt()
    assert.same(vaulted("  - pw: !vault |", "      "), buf())
  end)

  it("is one undo step", function()
    set_buf({ "a: 1", "pw: secret" }, 2)
    vault.encrypt()
    vim.cmd("silent undo")
    assert.same({ "a: 1", "pw: secret" }, buf())
  end)

  for _, case in ipairs({
    { "pw: |", "block scalar" },
    { "pw: !vault |", "already vaulted" },
    { 'pw: "a\\nb"', "escapes" },
    { "pw: 'open", "escapes" },
    { "just text", "no `key: value`" },
    { "pw: ''", "empty value" },
  }) do
    it("refuses " .. case[1], function()
      set_buf({ case[1] })
      vault.encrypt()
      assert.same({ case[1] }, buf())
      assert.equal(0, #calls)
      assert.matches(case[2], notes[1].msg, 1, true)
    end)
  end

  it("leaves the buffer alone when ansible-vault fails", function()
    result = { code = 1, stdout = "", stderr = "ERROR! no vault secrets\n" }
    set_buf({ "pw: secret" })
    vault.encrypt()
    assert.same({ "pw: secret" }, buf())
    assert.equal("ansible-vault: ERROR! no vault secrets", notes[1].msg)
    assert.equal(vim.log.levels.ERROR, notes[1].level)
  end)

  it("reports a timeout as a missing password config", function()
    result = { code = 124 }
    set_buf({ "pw: secret" })
    vault.encrypt()
    assert.matches("timed out", notes[1].msg)
  end)

  it("runs ansible-vault from the nearest dir holding ansible.cfg", function()
    local root = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(root .. "/group_vars", "p")
    vim.fn.writefile({}, root .. "/ansible.cfg")
    vim.cmd.edit(root .. "/group_vars/all.yml")
    vim.api.nvim_buf_set_lines(0, 0, -1, true, { "pw: secret" })
    vault.encrypt()
    assert.equal(root, calls[1].opts.cwd)
    vim.cmd("bwipeout!")
    vim.fn.delete(root, "rf")
  end)
end)

describe("encrypt (visual mode)", function()
  it("encrypts exactly the charwise selection", function()
    result.stdout = "!vault |\n          " .. table.concat(CIPHER, "\n          ") .. "\n"
    set_buf({ "pw: one two # c" })
    vim.keymap.set("x", "<F2>", vault.encrypt)
    vim.api.nvim_feedkeys("0fovee" .. vim.keycode("<F2>"), "x", false)
    assert.equal("one two", calls[1].opts.stdin)
    assert.equal("pw: !vault | # c", buf()[1])
    assert.equal("n", vim.fn.mode())
  end)
end)

describe("decrypt", function()
  local function decrypt(plain, lines, row)
    result.stdout = plain
    set_buf(lines or vaulted("pw: !vault |", "  "), row or 2)
    vault.decrypt()
    return buf()
  end

  it("sends the ciphertext, trimmed, over stdin", function()
    decrypt("x")
    assert.same({ "ansible-vault", "decrypt", "--output", "-" }, calls[1].cmd)
    assert.equal(table.concat(CIPHER, "\n") .. "\n", calls[1].opts.stdin)
  end)

  it("finds the block from the header line and from any cipher line", function()
    assert.same({ "pw: x" }, decrypt("x", nil, 1))
    assert.same({ "pw: x" }, decrypt("x", nil, 4))
  end)

  it("keeps surrounding lines and a trailing comment", function()
    local lines = { "a: 1", "pw: !vault | # c", "  " .. CIPHER[1], "  " .. CIPHER[2], "b: 2" }
    assert.same({ "a: 1", "pw: x # c", "b: 2" }, decrypt("x", lines, 3))
  end)

  for plain, want in pairs({
    ["secret"] = "secret",
    ["a/b.c@d"] = "a/b.c@d",
    ["true"] = "'true'",
    ["No"] = "'No'",
    ["0123"] = "'0123'",
    ["a b"] = "'a b'",
    ["it's"] = "'it''s'",
    [""] = "''",
  }) do
    it(("writes %q as %s"):format(plain, want), function()
      assert.same({ "pw: " .. want }, decrypt(plain))
    end)
  end

  it("writes multi-line values as a clipped block scalar", function()
    assert.same({ "pw: |", "  a", "", "  b" }, decrypt("a\n\nb\n"))
  end)

  it("strips with |- when there is no trailing newline", function()
    assert.same({ "pw: |-", "  a", "  b" }, decrypt("a\nb"))
  end)

  it("keeps with |+ when there are trailing blank lines", function()
    assert.same({ "pw: |+", "  a", "" }, decrypt("a\n\n"))
  end)

  it("adds an indentation indicator when the body starts with whitespace", function()
    assert.same({ "pw: |2", "   a", "  b" }, decrypt(" a\nb\n"))
  end)

  it("indents block scalars like the cipher lines of a list item", function()
    local lines = vaulted("  - pw: !vault |", "      ")
    assert.same({ "  - pw: |", "      a", "      b" }, decrypt("a\nb\n", lines))
  end)

  describe("puts the cursor on the value's first character", function()
    local function cursor() return vim.api.nvim_win_get_cursor(0) end

    it("plain", function()
      decrypt("secret", vim.list_extend({ "a: 1" }, vaulted("pw: !vault |", "  ")), 4)
      assert.same({ 2, 4 }, cursor())
    end)

    it("quoted: inside the quote", function()
      decrypt("true")
      assert.same({ 1, 5 }, cursor())
    end)

    it("block scalar: first body line", function()
      decrypt("a\nb\n", vaulted("  - pw: !vault |", "      "))
      assert.same({ 2, 6 }, cursor())
    end)
  end)

  it("is one undo step", function()
    decrypt("a\nb\n")
    vim.cmd("silent undo")
    assert.same(vaulted("pw: !vault |", "  "), buf())
  end)

  it("warns when the cursor is not on a vault block", function()
    local lines = { "a: 1", "pw: !vault |", "  " .. CIPHER[1] }
    assert.same(lines, decrypt("x", lines, 1))
    assert.equal(0, #calls)
    assert.matches("not on a !vault block", notes[1].msg, 1, true)
  end)

  it("warns on a header without ciphertext", function()
    assert.same({ "pw: !vault |", "b: 2" }, decrypt("x", { "pw: !vault |", "b: 2" }, 1))
    assert.matches("no ciphertext", notes[1].msg)
  end)

  it("leaves the buffer alone when ansible-vault fails", function()
    result = { code = 1, stderr = "Decryption failed" }
    set_buf(vaulted("pw: !vault |", "  "), 2)
    vault.decrypt()
    assert.same(vaulted("pw: !vault |", "  "), buf())
  end)
end)

describe("copy", function()
  local deferred

  before_each(function()
    deferred = nil
    vim.defer_fn = function(fn, ms) deferred = { fn = fn, ms = ms } end
    result.stdout = "secret"
    set_buf(vaulted("pw: !vault |", "  "), 2)
  end)

  it("puts the value in the clipboard and leaves the buffer alone", function()
    vault.copy()
    assert.equal("secret", vim.fn.getreg("+"))
    assert.same(vaulted("pw: !vault |", "  "), buf())
  end)

  it("never clears by default", function()
    vault.copy()
    assert.is_nil(deferred)
    assert.equal("ansible-vault: decrypted to clipboard", notes[1].msg)
  end)

  it("clears after clipboard_timeout seconds", function()
    vault.setup({ clipboard_timeout = 45 })
    vault.copy()
    assert.equal(45000, deferred.ms)
    assert.matches("clearing in 45s", notes[1].msg)
    deferred.fn()
    assert.equal("", vim.fn.getreg("+"))
  end)

  it("does not clear something copied in the meantime", function()
    vault.setup({ clipboard_timeout = 45 })
    vault.copy()
    vim.fn.setreg("+", "other")
    deferred.fn()
    assert.equal("other", vim.fn.getreg("+"))
  end)
end)

describe("setup", function()
  it("accepts no opts", function()
    assert.has_no.error(function() vault.setup() end)
  end)

  for _, bad in ipairs({ -1, "45" , "text" }) do
    it("rejects clipboard_timeout = " .. vim.inspect(bad), function()
      local ok, err = pcall(vault.setup, { clipboard_timeout = bad })
      assert.is_false(ok)
      assert.matches("clipboard_timeout: expected a number >= 0", err, 1, true)
    end)
  end

  it("warns about unknown setup keys", function()
    pcall(vault.setup, { unknown_key = "mistake" })
    assert.matches("unknown option: unknown_key",notes[1].msg)
  end)
end)
