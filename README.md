# squarejump.nvim

flash.nvim but for `]` jumps.

## Install

```lua
{ 'theBestPatate/squarejump.nvim' }
```

Neovim 0.10 or newer; mini.diff is needed for the hunks only. There is nothing
to `setup()`: the plugin installs no keymap, see [Wiring](#wiring).

## Demos

![the overlay](demo/01-overlay.gif)

`]` labels every target in the buffer on a line just above it, and
highlights the range. Here the same overlay shows three hunks, then, after
`:vimgrep /M.reset/ %`, the quickfix matches as well.

![walking the hunks](demo/02-walk.gif)

`]h` walks the hunks through the overlay and wraps at the end; a key that is not a
label just leaves.

![every kind](demo/03-kinds.gif)

Every source at once. Hunks (`h`), diagnostics (`d`, shown by their `E`/`W` signs),
quickfix matches (`q`) and location-list matches (`l`) all get labels; the kind
letter always jumps to the next target of that kind from wherever you stand.

## Sources

Nothing is searched. Each `]` motion is backed by a table that is already in
memory, so every source here is a table read, not a scan:

| kind | storage                     | replaces              |
|------|-----------------------------|-----------------------|
| hunk | mini.diff's buffer cache    | `]h` `]H` `[h` `[H`   |
| diag | `vim.diagnostic` namespaces | `]d` `]D` `[d` `[D`   |
| qf   | the quickfix list           | `]q` `]Q` `[q` `[Q`   |
| loc  | the window's location list  | `]l` `]L` `[l` `[L`   |

The nearest target of each kind in the direction you opened the overlay takes
that kind's letter (`h`, `d`, `q`, `l`), so `]`+`h` walks the hunks one press at a
time and `[`+`h` walks them back; every other target takes a letter from the pool.
`<CR>` takes the nearest target in that direction, `<Esc>` cancels, and any key
that is not a label also cancels. At the ends of a file the kind letters wrap:
`]h` on the last hunk goes to the first, `[h` on the first goes to the last.

The label sits on its own virtual line above the target, never on top of it, so
nothing is covered. Two targets on one line (a diagnostic inside a changed hunk)
stack two labels above that line.

Each source on its own, with nothing else in the buffer. The kind letter is the
first target of that kind, which is where the motion in the table above goes:

![only the hunks](demo/04-hunk.gif)

Three hunks and nothing else.

![only the diagnostics](demo/05-diag.gif)

Two diagnostics from `vim.diagnostic.set`, the table any language server fills in.

![only the quickfix list](demo/06-quickfix.gif)

Six matches from `:vimgrep /M.setting_/ %`.

![only the location list](demo/07-loclist.gif)

Six matches from `:lvimgrep /M.helper_/ %`, owned by the window.

## Wiring

The plugin installs no keymap, and it wants both `]` and `[` to itself. Two
things are required for it to feel instant:

```lua
-- 1. the two triggers
vim.keymap.set('n', ']', function() require('squarejump').open() end, { desc = 'Label jump targets' })
vim.keymap.set('n', '[', function() require('squarejump').open { dir = 'prev' } end, { desc = 'Label jump targets, backwards' })

-- 2. nothing else may map a `]`- or `[`-prefixed lhs, or Vim waits `timeoutlen`
--    for it before running the bare key. Disable them at the source where the
--    plugin allows it:
--    mini.diff        mappings = { goto_first = '', goto_last = '', goto_next = '', goto_prev = '' }
--    mini.indentscope mappings = { goto_bottom = '' }
--    and sweep whatever is left (Neovim's own ]d ]q ]l ]t ]a ]b ]n [d [q [l,
--    matchit's ]% [%).
```

Mapping both prefixes costs `timeoutlen` on both. Mapping `]` alone is enough
to make the overlay instant: only `]`-prefixed lhs make Vim wait before running
the bare `]`, and the `[` side is unaffected. mini.clue must not own `]`/`[`
either: drop those `triggers`, the overlay already says what follows each
prefix.

Hunks need mini.diff; the other three sources are core Neovim. Targets in buffers
other than the current one are counted as absent: a label has to be on screen to
be readable. Ties are broken by kind (hunk, diagnostic, quickfix, loclist) so a
target keeps the same letter from one invocation to the next.

## API

- `M.open(opts)` - label, read one key, jump. `opts.dir` is `'next'` (default)
  or `'prev'`. Returns the target taken.
- `M.collect(opts)` - every target in the buffer, in position order.
- `M.label(targets, cursor, dir)` - the `{ label, target }` assignment.
- `M.jump(target)`, `M.draw(labelled)`, `M.clear()`.
- `M.sources` - a table of `function(buf): Target[]`. Add your own: marks
  (`getmarklist`), jumplist (`getjumplist`) and changelist (`getchangelist`) are
  one call each, and a target is just `{ buf, kind, pos, end_pos }` with
  `pos = { line, col }`, line 1-indexed, col 0-indexed like the cursor.

## Test

```sh
nvim --headless -u NONE -S tests/run.lua
```

`make test` runs that same command; `make check` also runs `stylua --check` on
`lua` and `tests` when stylua is on PATH.

Builds a scratch git repo with 3 hunks, sets diagnostics, a quickfix list and a
location list, then asserts the collected targets, the label assignment (including
"next from the cursor" and the wrap), the virtual-line shape, every jump position
and the cancel-on-wrong-key behaviour. Skips the hunk checks if mini.nvim is not
installed.
