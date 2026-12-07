#!/bin/bash
# Re-records demo/*.cast by driving nvim in tmux and recording with asciinema.
# `./demo/record.sh 01` records one demo; `make demo` re-records everything and
# rebuilds the GIFs.
#
# Everything the recording can print lives in /tmp: the repo is bound at
# /tmp/squarejump-demo/squarejump.nvim, HOME is empty, and the work tree the demo edits
# is generated from scratch in the sandbox. Nothing of the maintainer's machine
# (paths, project names, dotfiles) reaches the cast.

set -u
cd "$(dirname "$0")/.." || exit 1
REPO=$PWD
OUT=demo
SANDBOX=/tmp/squarejump-demo
MINI=${MINI_NVIM:-$HOME/.local/share/nvim/site/pack/core/opt/mini.nvim}

if [ -z "${SQUAREJUMP_DEMO_SANDBOX:-}" ]; then
	if command -v bwrap >/dev/null 2>&1; then
		if [ ! -d "$MINI" ]; then
			printf 'record.sh: mini.nvim not found at %s (set MINI_NVIM)\n' "$MINI" >&2
			exit 1
		fi
		# a fresh --tmpfs /tmp has no tmux socket directory, and tmux will not
		# create it here; --perms 700 --dir makes it with the mode tmux wants
		exec bwrap --dev-bind / / \
			--tmpfs /tmp \
			--perms 700 --dir "/tmp/tmux-$(id -u)" \
			--bind "$REPO" "$SANDBOX/squarejump.nvim" \
			--bind "$MINI" "$SANDBOX/plugins/mini.nvim" \
			--dir "$SANDBOX/home" \
			--chdir "$SANDBOX/squarejump.nvim" \
			--setenv HOME "$SANDBOX/home" \
			--setenv SQUAREJUMP_DEMO_SANDBOX 1 \
			--setenv PATH "$PATH" \
			--setenv TERM "${TERM:-xterm-256color}" \
			-- bash "$SANDBOX/squarejump.nvim/demo/record.sh" "$@"
	fi
	printf 'record.sh: no bwrap, recording in %s unsandboxed\n' "$REPO" >&2
fi

COLS=100
ROWS=28
SESS=squarejump-demo-$$
WANT=${1:-}

cleanup() { tmux kill-session -t "$SESS" 2>/dev/null; }
trap cleanup EXIT

type_line() { tmux send-keys -t "$SESS" -l "$1"; sleep 0.3; tmux send-keys -t "$SESS" Enter; }
key() { tmux send-keys -t "$SESS" "$@"; }
text() { tmux send-keys -t "$SESS" -l "$1"; }
pause() { sleep "${1:-1}"; }

# The work tree: a throwaway git repo with one file carrying three hunks
# (change, delete, add) and nothing else. Committed once, then edited.
make_work() {
	local dir=$SANDBOX/work
	rm -rf "$dir"
	mkdir -p "$dir"
	{
		echo 'local M = {}'
		echo ''
		for i in $(seq 1 6); do echo "M.helper_$i = function(x) return x + $i end"; done
		echo ''
		echo 'function M.run(job)'
		echo '  local ok, err = pcall(job)'
		echo '  if not ok then return err end'
		echo '  return nil'
		echo 'end'
		echo ''
		for i in $(seq 1 8); do echo "M.setting_$i = $i"; done
		echo ''
		echo 'return M'
	} >"$dir/app.lua"
	git -C "$dir" init -q
	git -C "$dir" add app.lua
	git -C "$dir" -c user.email=demo@localhost -c user.name=demo commit -qm base

	# hunk 1: change two lines, hunk 2: delete two lines, hunk 3: add three
	sed -i 's/return x + 2/return x * 2/; s/return x + 3/return x * 3/' "$dir/app.lua"
	sed -i '/^M.setting_4 = 4$/d; /^M.setting_5 = 5$/d' "$dir/app.lua"
	sed -i 's/^M.setting_8 = 8$/M.setting_8 = 8\n\nfunction M.reset()\n  return M\nend/' "$dir/app.lua"

	# `clean` commits the edits as well, so mini.diff has no hunk to show and
	# only the other three sources have anything to label.
	if [ "${1:-hunks}" = clean ]; then
		git -C "$dir" add app.lua
		git -C "$dir" -c user.email=demo@localhost -c user.name=demo commit -qm edits
	fi
}

# A config with no dotfiles in it: mini.diff for the hunks, the plugin itself,
# and the one keymap.
make_config() {
	local dir=$SANDBOX/home/.config/nvim
	mkdir -p "$dir"
	{
		cat <<-'LUA'
		vim.o.termguicolors = true
		vim.o.signcolumn = 'yes'
		vim.o.laststatus = 0
		vim.o.number = true
		vim.o.cursorline = true
		vim.opt.rtp:append('/tmp/squarejump-demo/plugins/mini.nvim')
		vim.opt.rtp:append('/tmp/squarejump-demo/squarejump.nvim')
		require('mini.diff').setup {
			view = { signs = { add = '▎', change = '▎', delete = '▁' } },
			-- the real config disables these; without it the demo would show
			-- mini.diff's own ]h instead of the overlay
			mappings = { goto_first = '', goto_last = '', goto_next = '', goto_prev = '' },
		}
		vim.keymap.set('n', ']', function() require('squarejump').open() end, { desc = 'Label stored jump targets' })
	LUA
		# `nodiag` leaves the table out, so a focused recording has exactly one
		# source with anything to label
		if [ "${1:-diag}" != nodiag ]; then
			cat <<-'LUA'

		-- Two diagnostics so the overlay has a second kind to show. The plugin
		-- reads vim.diagnostic.get(), which is what any LSP fills in.
		local ns = vim.api.nvim_create_namespace('squarejump-demo')
		vim.api.nvim_create_autocmd('BufReadPost', {
			pattern = '*.lua',
			callback = function(args)
				vim.diagnostic.set(ns, args.buf, {
					{ lnum = 9, col = 0, end_lnum = 9, end_col = 17, severity = vim.diagnostic.severity.ERROR, message = 'expected expression' },
					{ lnum = 15, col = 4, end_lnum = 15, end_col = 11, severity = vim.diagnostic.severity.WARN, message = 'unused variable' },
				}, {})
			end,
		})
		LUA
	fi
	} >"$dir/init.lua"
}

start_rec() {
	tmux new-session -d -s "$SESS" -x "$COLS" -y "$ROWS"
	tmux set-option -t "$SESS" status off
	tmux send-keys -t "$SESS" \
		"cd $SANDBOX/work && asciinema rec -f asciicast-v2 --overwrite -q $SANDBOX/squarejump.nvim/$OUT/$1 -c 'bash --noprofile --norc -i'" Enter
	pause 1.5
	type_line "PS1='demo \$ '; clear"
	pause 1.0
}

stop_rec() {
	key Escape
	pause 0.3
	key Escape
	type_line ':qa!'
	pause 0.8
	key exit Enter
	pause 1.0
	key exit Enter
	pause 0.8
	cleanup
}

# 01: `]` labels every hunk, a letter jumps, `]` again for a quickfix list
demo_01() {
	start_rec 01-overlay.cast

	type_line 'nvim app.lua'
	pause 2.0
	key ']'                 # labels appear above each hunk
	pause 2.4
	text 'a'                # second hunk
	pause 1.4
	pause 0.6
	type_line ':vimgrep /M.reset/ %'
	pause 0.6
	key ']'                 # now the same overlay shows quickfix matches
	pause 2.4
	text 'q'
	pause 1.6

	stop_rec
}

# 02: `]h` walks the hunks, and a key that is not a label just leaves
demo_02() {
	start_rec 02-walk.cast

	type_line 'nvim app.lua'
	pause 2.0
	text ']h'               # first hunk
	pause 1.6
	text ']h'               # next
	pause 1.6
	text ']h'               # next
	pause 1.6
	text ']h'               # wraps round
	pause 1.6
	key ']'                 # open the overlay, then change your mind
	pause 1.6
	text 'z'
	pause 1.2
	text 'gg'
	pause 0.4
	text ']'
	pause 0.8
	text 'h'
	pause 1.4

	stop_rec
}

# 03: every kind at once - hunks, diagnostics, quickfix, location list.
demo_03() {
	start_rec 03-kinds.cast

	type_line 'nvim app.lua'
	pause 2.6
	key ']'                 # hunks h, diagnostics d
	pause 2.6
	text 'd'                # the kind letter is the jump
	pause 2.2
	type_line ':vimgrep /M.reset/ %'
	pause 1.2
	key ']'                 # hunks + diagnostics + quickfix q
	pause 2.6
	text 'q'
	pause 2.2
	type_line ':lvimgrep /M.setting_3/ %'
	pause 1.2
	key ']'                 # and the location list l on top
	pause 2.6
	text 'l'
	pause 2.2

	stop_rec
}


# 04: only the hunks - no diagnostics, no list. `h` is the first hunk.
demo_04() {
	make_work hunks
	make_config nodiag
	start_rec 04-hunk.cast

	type_line 'nvim app.lua'
	pause 2.0
	key ']'                 # three hunks, nothing else
	pause 2.4
	text 'h'                # the same place ]h would take you
	pause 1.8

	stop_rec
}

# 05: only the diagnostics, the table any language server fills in.
demo_05() {
	make_work clean
	make_config diag
	start_rec 05-diag.cast

	type_line 'nvim app.lua'
	pause 2.0
	key ']'                 # two diagnostics, nothing else
	pause 2.4
	text 'd'                # the same place ]d would take you
	pause 1.8

	stop_rec
}

# 06: only the quickfix list. `q` is the first match, which is `]q`.
demo_06() {
	make_work clean
	make_config nodiag
	start_rec 06-quickfix.cast

	type_line 'nvim app.lua'
	pause 2.0
	type_line ':vimgrep /M.setting_/ %'
	pause 1.2
	text 'gg'
	pause 0.6
	key ']'                 # the six matches, nothing else
	pause 2.6
	text 'q'
	pause 1.8

	stop_rec
}

# 07: only the window's location list. `l` is the first match, which is `]l`.
demo_07() {
	make_work clean
	make_config nodiag
	start_rec 07-loclist.cast

	type_line 'nvim app.lua'
	pause 2.0
	type_line ':lvimgrep /M.helper_/ %'
	pause 1.2
	text 'gg'
	pause 0.6
	key ']'                 # the six matches, nothing else
	pause 2.6
	text 'l'
	pause 1.8

	stop_rec
}

run() { [[ -n $WANT && $WANT != "$1" ]] || "$2"; }

mkdir -p "$OUT"
make_work
make_config
run 01 demo_01
run 02 demo_02
run 03 demo_03
run 04 demo_04
run 05 demo_05
run 06 demo_06
run 07 demo_07

python3 "$(dirname "$0")/trim-cast.py" "$OUT"/*.cast

ls -l "$OUT"/*.cast
