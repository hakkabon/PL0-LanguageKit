# PL/0 stdio language server

The `pl0-language-server` product is a thin host for PL0Provider and the shared
LanguageToolingLSP transport. It has no editor dependency and owns no parser,
lexer or semantic rules. Each open buffer gets its own language-tooling session.

```sh
swift build -c release --product pl0-language-server
python3 scripts/lsp-smoke.py .build/release/pl0-language-server
```

Launch the absolute executable path with `--stdio`, using language ID `pl0`.
Normal stdout contains only Content-Length-framed JSON-RPC; `--help` prints help.
The smoke client keeps stdin open, fixes a missing period, navigates a declaration,
finds references, applies a rename and verifies the new binding before shutdown.

## Services

- Incremental/full UTF-16 text synchronization and versioned diagnostics.
- Definitions and references, honoring `context.includeDeclaration`.
- Grammar keywords and visible-symbol completion, symbol hover and full semantic tokens.
- Diagnostic-linked punctuation/deletion quick fixes.
- Prepare Rename and Rename using the same kit semantics available to editors.

Quick fixes require literal code actions and `workspace.workspaceEdit.documentChanges`.
Rename requires versioned document changes too. Edits carry the current client
version; the client must reject a cached edit after more typing. The server does
not mutate buffers or write files on a query. Formatting, completion resolution,
snippets and semantic-token range/delta endpoints are not advertised.

A rename validates the proposed name through the grammar-owned lexer, applies the
proposed edits to a temporary source, then reuses PL/0 parsing and semantics to
verify every resolved reference still binds to the same declaration. Keywords,
duplicates and silent lexical capture are rejected. Complete syntax and valid
bindings are required. The verifier performs a fresh analysis for this explicit
operation; it does not claim incremental rename verification.

## Neovim

Use the same shared stdio setup as the Markdown server, with a PL/0 file type:

```lua
vim.filetype.add({ extension = { pl0 = 'pl0' } })
vim.api.nvim_create_autocmd('FileType', {
  pattern = 'pl0',
  callback = function()
    vim.lsp.start({
      name = 'hakkabon-pl0',
      cmd = { '/absolute/path/pl0-language-server', '--stdio' },
      root_dir = vim.fn.getcwd(),
    })
    vim.keymap.set('n', 'gd', vim.lsp.buf.definition, { buffer = 0 })
    vim.keymap.set('n', 'gr', vim.lsp.buf.references, { buffer = 0 })
    vim.keymap.set('n', '<leader>rn', vim.lsp.buf.rename, { buffer = 0 })
    vim.keymap.set({ 'n', 'v' }, '<leader>ca', vim.lsp.buf.code_action, { buffer = 0 })
  end,
})
```

PL/0 bindings are document-local. The shared driver receives cancellation while
requests are pending: queued queries are skipped and active tasks are cancelled
cooperatively, returning -32800. Synchronous parser work finishes before later
edits execute; no concurrent mutation or forced parser interruption is claimed.
This is LSP stdio, not the compiler VM's execution/debug protocol.
