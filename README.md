# nvim-ansible-vault

[![Tests](https://github.com/Himpoke/nvim-ansible-vault/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/Himpoke/nvim-ansible-vault/actions/workflows/test.yml)
[![Linter](https://github.com/Himpoke/nvim-ansible-vault/actions/workflows/linter.yml/badge.svg?branch=main)](https://github.com/Himpoke/nvim-ansible-vault/actions/workflows/linter.yml)
![Neovim 0.11+](https://img.shields.io/badge/Neovim-0.11%2B-green?logo=neovim)


Encrypt and decrypt inline Ansible Vault (`!vault |`) values from Neovim, using the vault password setup your `ansible.cfg` already has.

- **encrypt**: the `key: value` on the cursor line, or the visual selection, becomes a `!vault |` block
- **decrypt**: the `!vault |` block under the cursor is replaced by its value, in place
- **copy**: the `!vault |` block under the cursor is decrypted to the system clipboard; the buffer is left alone

`ansible-vault` runs from the nearest directory holding `ansible.cfg`, so `vault_password_file`,
`vault_identity_list` and `ANSIBLE_VAULT_PASSWORD_FILE` work as they do on the command line.
Plaintext is passed over stdin only: never as a command-line argument or a temp file.

## AI usage

The initial implementation was done as a quick call to have exactly the features documented. The
initial code is not clean or well-written, but it does the job.
The plan is to make future improvements by hand, while still using AI for code reviews, writing
issues etc.

If you have objections against using AI, I fully respect that, but that will not change this
repository.

## Requirements

- Neovim 0.11+
- `ansible-vault` on `PATH`

## Install

lazy.nvim:

```lua
{ "Himpoke/nvim-ansible-vault" }
```

Options (all optional; lazy.nvim passes `opts` to `setup()`):

```lua
{
  "Himpoke/nvim-ansible-vault",
  opts = {
    clipboard_timeout = 45, -- seconds until `copy` clears the clipboard; 0 (default) = never
    command_timeout_ms = 10000,
  },
}
```

Without lazy.nvim: `require("ansible_vault").setup({ clipboard_timeout = 45 })`.

The plugin sets no keymaps. For example:

```lua
local vault = require("ansible_vault")
vim.keymap.set({ "n", "x" }, "<leader>ve", vault.encrypt, { desc = "Ansible vault [E]ncrypt" })
vim.keymap.set("n", "<leader>vd", vault.decrypt, { desc = "Ansible vault [D]ecrypt in place" })
vim.keymap.set("n", "<leader>vc", vault.copy, { desc = "Ansible vault [C]opy decrypted to clipboard" })
```

## Behaviour

- **encrypt, normal mode**: takes the scalar after `key: ` on the cursor line. Surrounding quotes are dropped
  (`'it''s'` becomes `it's`) and a trailing `# comment` is kept. Block scalars (`|`, `>`) and
  double-quoted values with escapes are refused: select those in visual mode.
- **encrypt, visual mode** (characterwise only): encrypts exactly the selected text.
- **decrypt**: single-line values are written plain when YAML can't misread them, otherwise single-quoted,
  so `true` or `0123` stay strings. Multi-line values become a `|` block scalar.
- Every operation is one undo step.

## Caveats

- After **decrypt**, the plaintext is in the buffer: saving writes it to disk.
- After **encrypt**, the plaintext is still in the undo history (and possibly the swap file) until the buffer is closed.
- **copy** leaves the value in the clipboard unless `clipboard_timeout` is set; clipboard managers may keep a history of it either way.
  The clear is skipped if the clipboard no longer holds the copied value.
- Whole-file vaults (`ansible-vault encrypt file.yml`) are not handled.

## Development

Tests use [busted](https://lunarmodules.github.io/busted/) on Neovim via [nlua](https://github.com/mfussenegger/nlua);
`ansible-vault` is stubbed.

## License

MIT
