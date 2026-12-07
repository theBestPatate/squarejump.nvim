-- nvim --headless -u NONE -S tests/run.lua     (from the repo root)
--
-- Builds a scratch git repo with 3 hunks, adds 2 diagnostics, a 2-item quickfix
-- list and a 1-item location list, then checks what collect() returns, which
-- labels it hands out, and where jump() lands. Exits non-zero on failure so it
-- can be wired into CI.
--
-- mini.diff comes from mini.nvim on the runtimepath; without it the hunk checks
-- are skipped and the rest still runs.

vim.opt.rtp:append(vim.fn.getcwd())
local mini = vim.fn.stdpath 'data' .. '/site/pack/core/opt/mini.nvim'
if vim.uv.fs_stat(mini) then
  vim.opt.rtp:append(mini)
end

-- io.write, not print: a message queued behind a pending feedkeys() can
-- flush without its newline and glue two results onto one line
local function say(line)
  io.stdout:write(line .. '\n')
  io.stdout:flush()
end

local fails, checks = {}, 0
local function check(ok, what, got)
  checks = checks + 1
  if not ok then
    fails[#fails + 1] = what .. (got and (' (got: ' .. tostring(got) .. ')') or '')
  end
  say((ok and 'PASS  ' or 'FAIL  ') .. what)
end

-- 1. scratch repo: 40 lines committed, then 3 hunks --------------------------
local dir = '/tmp/squarejump-test'
vim.fn.delete(dir, 'rf')
vim.fn.mkdir(dir, 'p')
local base = {}
for i = 1, 40 do
  base[i] = ('line %02d'):format(i)
end
local function write(lines)
  local f = assert(io.open(dir .. '/x.txt', 'w'))
  f:write(table.concat(lines, '\n') .. '\n')
  f:close()
end
write(base)
local git = { 'git', '-C', dir, '-c', 'user.email=t@t', '-c', 'user.name=t' }
vim.fn.system { 'git', 'init', '-q', dir }
vim.fn.system { 'git', '-C', dir, 'add', 'x.txt' }
vim.fn.system { 'git', '-C', dir, '-c', 'user.email=t@t', '-c', 'user.name=t', 'commit', '-qm', 'base' }

local edited = vim.deepcopy(base)
edited[5] = 'line 05 CHANGED'
edited[6] = 'line 06 CHANGED'
table.remove(edited, 12)
table.remove(edited, 12)
table.insert(edited, 28, 'line 28 ADDED')
table.insert(edited, 29, 'line 29 ADDED')
table.insert(edited, 30, 'line 30 ADDED')
write(edited)

local has_mini = pcall(require, 'mini.diff')
if has_mini then
  pcall(function()
    require('mini.diff').setup()
  end)
end

vim.cmd('edit ' .. dir .. '/x.txt')
local buf = vim.api.nvim_get_current_buf()
if has_mini then
  vim.wait(8000, function()
    local data = require('mini.diff').get_buf_data(buf)
    return data ~= nil and data.hunks ~= nil and #data.hunks > 0
  end, 50)
end

-- 2. the three other sources -------------------------------------------------
local dns = vim.api.nvim_create_namespace 'squarejump-test'
vim.diagnostic.set(dns, buf, {
  { lnum = 4, col = 0, end_lnum = 4, end_col = 10, message = 'first error', severity = 1 },
  { lnum = 19, col = 5, end_lnum = 21, end_col = 3, message = 'multi-line warn', severity = 2 },
})
vim.fn.setqflist({}, ' ', {
  title = 'squarejump-test',
  items = {
    { bufnr = buf, lnum = 3, col = 1, end_lnum = 3, end_col = 5, type = 'W', text = 'qf one' },
    { bufnr = buf, lnum = 30, col = 2, type = 'E', text = 'qf two' },
    { filename = dir .. '/other.txt', lnum = 7, col = 1, text = 'another file' },
  },
})
vim.fn.setloclist(0, {}, ' ', { title = 'squarejump-test', items = { { bufnr = buf, lnum = 8, col = 1, text = 'loc one' } } })

local T = require 'squarejump'
local got = T.collect()

-- 3. checks ------------------------------------------------------------------
local function lines_of(kind)
  local out = {}
  for _, t in ipairs(got) do
    if t.kind == kind then
      out[#out + 1] = t.pos[1]
    end
  end
  return out
end
local function first_label_of(kind)
  local wanted
  for _, t in ipairs(got) do
    if t.kind == kind then
      wanted = t
      break
    end
  end
  for _, item in ipairs(T.label(got)) do
    if item.target == wanted then
      return item.label
    end
  end
end

if has_mini then
  check(vim.deep_equal(lines_of 'hunk', { 5, 11, 28 }), 'hunks: 3, at lines 5 11 28', vim.inspect(lines_of 'hunk'))
  -- the hunk at 11 is a delete: buf_count is 0, so the range must collapse to
  -- one line instead of covering nothing
  for _, t in ipairs(got) do
    if t.kind == 'hunk' and t.pos[1] == 11 then
      check(
        t.end_pos[1] == 11 and t.text == 'delete',
        'delete hunk collapses to a one-line range',
        vim.inspect({ t.end_pos, t.text })
      )
    end
  end
else
  say 'SKIP  hunks: mini.diff not on the runtimepath'
end
check(vim.deep_equal(lines_of 'diag', { 5, 20 }), 'diagnostics: 2, 0-indexed lnum converted', vim.inspect(lines_of 'diag'))
check(vim.deep_equal(lines_of 'qf', { 3, 30 }), 'quickfix: 2 in this buffer, the other file dropped', vim.inspect(lines_of 'qf'))
check(vim.deep_equal(lines_of 'loc', { 8 }), 'loclist: 1', vim.inspect(lines_of 'loc'))

local order = {}
for _, t in ipairs(got) do
  order[#order + 1] = t.pos[1]
end
local sorted = vim.deepcopy(order)
table.sort(sorted)
check(vim.deep_equal(order, sorted), 'targets are in position order', vim.inspect(order))

local labelled = T.label(got)
local seen, dup = {}, false
for _, item in ipairs(labelled) do
  if seen[item.label] then
    dup = true
  end
  seen[item.label] = true
end
check(not dup, 'labels are unique')
check(first_label_of 'hunk' == 'h', 'first hunk is labelled h', first_label_of 'hunk')
check(first_label_of 'diag' == 'd', 'first diagnostic is labelled d', first_label_of 'diag')
check(first_label_of 'qf' == 'q', 'first quickfix item is labelled q', first_label_of 'qf')
check(first_label_of 'loc' == 'l', 'first loclist item is labelled l', first_label_of 'loc')
check(#labelled == math.min(#got, 4 + 12), 'one label per target while the pool lasts', #labelled)

-- the kind letter must mean "next one from here", so ]h walks the hunks
local function kind_label(labelled, kind)
  local initial = kind:sub(1, 1)
  for _, item in ipairs(labelled) do
    if item.label == initial then
      return initial .. '@' .. item.target.pos[1]
    end
  end
end
local ahead = T.label(got, { 5, 0 })
check(kind_label(ahead, 'hunk') == 'h@11', 'cursor on line 5: h is the next hunk, 11', kind_label(ahead, 'hunk'))
check(kind_label(ahead, 'diag') == 'd@20', 'cursor on line 5: d is the next diagnostic, 20', kind_label(ahead, 'diag'))
local wrapped = T.label(got, { 40, 0 })
check(kind_label(wrapped, 'hunk') == 'h@5', 'past the last hunk: h wraps to 5', kind_label(wrapped, 'hunk'))

-- and `[` is the same overlay walking backwards: the kind letter is the one before
local back = T.label(got, { 20, 0 }, 'prev')
check(kind_label(back, 'hunk') == 'h@11', 'cursor on line 20, backwards: h is the previous hunk, 11', kind_label(back, 'hunk'))
check(kind_label(back, 'diag') == 'd@5', 'cursor on line 20, backwards: d is the previous diagnostic, 5', kind_label(back, 'diag'))
local back_wrapped = T.label(got, { 1, 0 }, 'prev')
check(kind_label(back_wrapped, 'hunk') == 'h@28', 'before the first hunk, backwards: h wraps to 28', kind_label(back_wrapped, 'hunk'))
check(#back == #labelled, 'backwards labels every target the forward pass does', #back)
local seen_back = {}
local dup_back = false
for _, item in ipairs(back) do
  if seen_back[item.label] then
    dup_back = true
  end
  seen_back[item.label] = true
end
check(not dup_back, 'backwards labels are unique too')

T.draw(labelled)
local tns = vim.api.nvim_create_namespace 'squarejump'
check(#vim.api.nvim_buf_get_extmarks(buf, tns, 0, -1, {}) == 2 * #labelled, 'draw: 2 extmarks per label (range + label)')
local virt = {}
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, tns, 0, -1, { details = true })) do
  local vl = m[4] and m[4].virt_lines
  if vl then
    virt[#virt + 1] = ('%d=%s'):format(m[2] + 1, vl[1][1][1])
    if not m[4].virt_lines_above then
      virt[#virt] = virt[#virt] .. '!NOT-ABOVE'
    end
  end
end
check(vim.tbl_contains(virt, '5=h') and vim.tbl_contains(virt, '5=d'), 'a diagnostic inside a hunk stacks its label above the hunk label', vim.inspect(virt))
check(vim.tbl_contains(virt, '11=a') and vim.tbl_contains(virt, '8=l'), 'labels are virtual lines above the target line', vim.inspect(virt))
T.clear()
check(#vim.api.nvim_buf_get_extmarks(buf, tns, 0, -1, {}) == 0, 'clear: namespace emptied')

for _, t in ipairs(got) do
  T.jump(t)
  local cursor = vim.api.nvim_win_get_cursor(0)
  check(cursor[1] == t.pos[1] and cursor[2] == t.pos[2], ('jump %s line %d'):format(t.kind, t.pos[1]), vim.inspect(cursor))
end
local qf = got[1]
T.jump(qf)
check(vim.fn.getqflist({ idx = 1 }).idx == qf.index, 'quickfix cursor moved with the jump', qf.index)

-- open(): one key, one chance. A label jumps; anything else cancels and leaves
-- the cursor and the namespace alone.
local function open_with(keys, opts)
  vim.cmd 'normal! gg'
  vim.api.nvim_feedkeys(keys, 't', false)
  local before = vim.api.nvim_win_get_cursor(0)
  local taken = T.open(opts)
  return taken, before, vim.api.nvim_win_get_cursor(0)
end

local taken, before, after = open_with 'h'
check(taken ~= nil and taken.kind == 'hunk' and after[1] == taken.pos[1], 'open: h jumps to the first hunk')
taken, before, after = open_with 'z'
check(taken == nil and vim.deep_equal(before, after), 'open: a key that is not a label cancels, cursor untouched')
check(#vim.api.nvim_buf_get_extmarks(buf, tns, 0, -1, {}) == 0, 'open: cancelling leaves no extmarks behind')
taken = open_with(vim.api.nvim_replace_termcodes('<esc>', true, false, true))
check(taken == nil, 'open: esc cancels')

-- `[`: the same key walks the other way, and <CR> takes the nearest one behind
vim.cmd 'normal! 40G'
vim.api.nvim_feedkeys('h', 't', false)
taken = T.open { dir = 'prev' }
check(taken ~= nil and taken.kind == 'hunk' and taken.pos[1] == 28, 'open backwards: h jumps to the previous hunk, 28', taken and taken.pos[1])
vim.cmd 'normal! 20G'
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<cr>', true, false, true), 't', false)
taken = T.open { dir = 'prev' }
check(taken ~= nil and taken.pos[1] == 11, 'open backwards: <CR> takes the nearest target behind the cursor, 11', taken and taken.pos[1])

-- a quickfix list is not always tidy. col 0 means "no column" (what :make and
-- :cfile report) and an entry can point past the last line when the file was
-- edited after the list was built: neither may throw on the way to the jump.
local function qf_target()
  for _, t in ipairs(T.collect()) do
    if t.kind == 'qf' then
      return t
    end
  end
end

vim.fn.setqflist({}, ' ', { items = { { bufnr = buf, lnum = 2, col = 0, text = 'no column' } } })
local nocol = qf_target()
check(nocol ~= nil and vim.deep_equal(nocol.pos, { 2, 0 }), 'a quickfix entry with no column clamps to col 0', vim.inspect(nocol and nocol.pos))
local ok_nocol, err_nocol = pcall(T.jump, nocol)
check(ok_nocol and vim.api.nvim_win_get_cursor(0)[1] == 2, 'jumping to a columnless entry does not throw', tostring(err_nocol))

vim.fn.setqflist({}, ' ', { items = { { bufnr = buf, lnum = 400, col = 1, text = 'stale' } } })
local last = vim.api.nvim_buf_line_count(buf)
local ok_stale, err_stale = pcall(T.jump, qf_target())
check(
  ok_stale and vim.deep_equal(vim.api.nvim_win_get_cursor(0), { last, 0 }),
  'a stale entry past the last line lands on that last line',
  tostring(err_stale) .. ' ' .. vim.inspect(vim.api.nvim_win_get_cursor(0))
)

say(('\n%d checks, %d failures'):format(checks, #fails))
if #fails > 0 then
  for _, f in ipairs(fails) do
    say('  ' .. f)
  end
  vim.cmd 'cquit'
end
vim.cmd 'qa!'
