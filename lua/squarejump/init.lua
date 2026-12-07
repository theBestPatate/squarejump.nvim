---squarejump.nvim : Label every position Neovim already knows how to jump to
---with `]` and `[`, and jump to the one you type.
---
---  kind   storage                     the motion it mirrors
---  hunk   mini.diff's buffer cache    ]h  ]H  [h  [H
---  diag   vim.diagnostic namespaces   ]d  ]D  [d  [D
---  qf     the quickfix list           ]q  ]Q  [q  [Q
---  loc    the window's location list  ]l  ]L  [l  [L
---
---The nearest target of each kind in the direction you opened the overlay takes
---that kind's letter; the rest take a letter from the pool. <CR> takes the
---nearest target in that direction, <Esc> cancels.

local M = {}

local ns = vim.api.nvim_create_namespace 'squarejump'

---Pool letters for targets past the first of their kind. h d q l are excluded:
---those already mean "nearest hunk / diagnostic / quickfix / loclist".
local POOL = 'asfgozxcvbnm'

local ESC = vim.api.nvim_replace_termcodes('<esc>', true, false, true)
local CR = vim.api.nvim_replace_termcodes('<cr>', true, false, true)

vim.api.nvim_set_hl(0, 'SquarejumpLabel', { link = 'Substitute', default = true })
vim.api.nvim_set_hl(0, 'SquarejumpRange', { link = 'Search', default = true })

---@class squarejump.Target
---@field buf integer     buffer the target lives in
---@field kind 'hunk'|'diag'|'qf'|'loc'
---@field pos integer[]   { line, col }: line 1-indexed, col 0-indexed
---@field end_pos integer[]
---@field text string?    hunk type, diagnostic message, quickfix text
---@field index integer?  position in its list, so :cc continues from the jump

---@type table<string, fun(buf: integer): squarejump.Target[]>
M.sources = {}

---mini.diff keeps one cache per buffer; get_buf_data is a deepcopy of it.
---A delete hunk has buf_count 0: anchor it where the deleted text used to be.
---@param buf integer
---@return squarejump.Target[]
function M.sources.hunk(buf)
  local ok, diff = pcall(require, 'mini.diff')
  if not ok then
    return {}
  end
  local data = diff.get_buf_data(buf)
  local out = {}
  for _, h in ipairs(data and data.hunks or {}) do
    out[#out + 1] = {
      buf = buf,
      kind = 'hunk',
      pos = { h.buf_start, 0 },
      end_pos = { h.buf_start + math.max(h.buf_count, 1) - 1, 0 },
      text = h.type,
    }
  end
  return out
end

---Every namespace merged. lnum/col are 0-indexed here, unlike the cursor.
---@param buf integer
---@return squarejump.Target[]
function M.sources.diag(buf)
  local out = {}
  for _, d in ipairs(vim.diagnostic.get(buf)) do
    out[#out + 1] = {
      buf = buf,
      kind = 'diag',
      pos = { d.lnum + 1, d.col },
      end_pos = { (d.end_lnum > 0 and d.end_lnum or d.lnum) + 1, d.end_col },
      text = d.message,
    }
  end
  return out
end

---bufnr 0 means "the current buffer". `index` is what :cnext and setqflist
---take, so the jump leaves the list cursor in the right place.
---@param items any[]
---@param kind 'qf'|'loc'
---@param buf integer
---@return squarejump.Target[]
local function fromlist(items, kind, buf)
  local out = {}
  for i, item in ipairs(items) do
    if item.valid == 1 then
      out[#out + 1] = {
        buf = item.bufnr ~= 0 and item.bufnr or buf,
        kind = kind,
        index = i,
        pos = { item.lnum, math.max(item.col - 1, 0) },
        end_pos = { item.end_lnum > 0 and item.end_lnum or item.lnum, item.end_col > 0 and item.end_col - 1 or 0 },
        text = item.text,
      }
    end
  end
  return out
end

---@param buf integer
---@return squarejump.Target[]
function M.sources.qf(buf)
  return fromlist(vim.fn.getqflist(), 'qf', buf)
end

---@param buf integer
---@return squarejump.Target[]
function M.sources.loc(buf)
  return fromlist(vim.fn.getloclist(0), 'loc', buf)
end

---Lexicographic compare on { line, col } pairs. Every "before/after the cursor"
---question goes through here, so there is one definition of the ordering.
---@param a integer[]
---@param b integer[]
---@return boolean a is strictly before b
local function cmp(a, b)
  if a[1] ~= b[1] then
    return a[1] < b[1]
  end
  return a[2] < b[2]
end

---Ties are broken by kind so the same target always gets the same letter: an
---unsorted tie would swap the labels between two invocations.
local KIND_RANK = { hunk = 1, diag = 2, qf = 3, loc = 4 }

---@param a squarejump.Target
---@param b squarejump.Target
local function by_position(a, b)
  if cmp(a.pos, b.pos) then
    return true
  end
  if cmp(b.pos, a.pos) then
    return false
  end
  return (KIND_RANK[a.kind] or 9) < (KIND_RANK[b.kind] or 9)
end

---Every target in `buf` (default: the current one), in position order.
---Targets in other buffers are dropped: a label has to be on screen to be read.
---@param opts? { buf?: integer }
---@return squarejump.Target[]
function M.collect(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  local out = {}
  for _, source in pairs(M.sources) do
    for _, t in ipairs(source(buf)) do
      if t.buf == buf then
        out[#out + 1] = t
      end
    end
  end
  table.sort(out, by_position)
  return out
end

---The nearest target of each kind in the walk direction takes that kind's letter
---and wraps to the far end at the ends of the list. Every other target takes a
---letter from the pool.
---@param targets squarejump.Target[]
---@param cursor? integer[] { line, col }, defaults to the cursor
---@param dir? 'next'|'prev' direction the overlay was opened in
---@return { label: string, target: squarejump.Target }[]
function M.label(targets, cursor, dir)
  cursor = cursor or vim.api.nvim_win_get_cursor(0)
  local backwards = dir == 'prev'

  local by_kind = {}
  for _, t in ipairs(targets) do
    by_kind[t.kind] = by_kind[t.kind] or {}
    table.insert(by_kind[t.kind], t)
  end
  local chosen = {}
  for kind, list in pairs(by_kind) do
    local pick
    if backwards then
      for _, t in ipairs(list) do
        if cmp(t.pos, cursor) then
          pick = t
        end
      end
      chosen[kind] = pick or list[#list]
    else
      for _, t in ipairs(list) do
        if cmp(cursor, t.pos) then
          pick = t
          break
        end
      end
      chosen[kind] = pick or list[1]
    end
  end

  -- pool letters follow walk order, not position order, so pressing the same
  -- letter again keeps walking back under `prev`
  local walk = {}
  for _, t in ipairs(targets) do
    walk[#walk + 1] = t
  end
  if backwards then
    local flipped = {}
    for i = #walk, 1, -1 do
      flipped[#flipped + 1] = walk[i]
    end
    walk = flipped
  end

  local pool_letter, next_pool = {}, 1
  for _, t in ipairs(walk) do
    if chosen[t.kind] ~= t and next_pool <= #POOL then
      pool_letter[t] = POOL:sub(next_pool, next_pool)
      next_pool = next_pool + 1
    end
  end

  -- stays in position order so the overlay reads top to bottom; a target past
  -- the end of the pool gets no label and therefore no key
  local out = {}
  for _, t in ipairs(targets) do
    local label
    if chosen[t.kind] == t then
      label = t.kind:sub(1, 1)
    else
      label = pool_letter[t]
    end
    if label then
      out[#out + 1] = { label = label, target = t }
    end
  end
  return out
end

---The target <CR> takes. Assumes `targets` is in position order: the first match
---in a forward walk is the nearest one.
---@param targets squarejump.Target[]
---@param cursor integer[]
---@param dir 'next'|'prev'
---@return squarejump.Target
local function nearest_in_dir(targets, cursor, dir)
  local best
  for _, t in ipairs(targets) do
    local after = cmp(cursor, t.pos)
    local before = cmp(t.pos, cursor)
    if dir == 'prev' then
      if before then
        best = t
      end
    elseif after and best == nil then
      best = t
    end
  end
  return best or (dir == 'prev' and targets[#targets] or targets[1])
end

---Highlight each range and put its label on a virtual line just above it, so the
---letter never covers the content it points at.
---@param labelled { label: string, target: squarejump.Target }[]
function M.draw(labelled)
  M.clear()
  for _, item in ipairs(labelled) do
    local t = item.target
    -- a delete hunk has pos == end_pos: highlight one cell, or nothing shows
    local end_col = t.end_pos[2]
    if t.pos[1] == t.end_pos[1] and end_col <= t.pos[2] then
      end_col = t.pos[2] + 1
    end
    vim.api.nvim_buf_set_extmark(t.buf, ns, t.pos[1] - 1, t.pos[2], {
      end_row = t.end_pos[1] - 1,
      end_col = end_col,
      hl_eol = true,
      hl_group = 'SquarejumpRange',
      priority = 120,
      strict = false,
    })
    vim.api.nvim_buf_set_extmark(t.buf, ns, t.pos[1] - 1, 0, {
      virt_lines = { { { item.label, 'SquarejumpLabel' } } },
      virt_lines_above = true,
      priority = 121,
      strict = false,
    })
  end
end

function M.clear()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    end
  end
end

---Unfold just enough to show the target and move the list cursor so :cnext /
---:lnext continue from where you jumped.
---@param t squarejump.Target
function M.jump(t)
  if t.kind == 'qf' then
    vim.fn.setqflist({}, 'r', { idx = t.index })
  end
  if t.kind == 'loc' then
    vim.fn.setloclist(0, {}, 'r', { idx = t.index })
  end
  if vim.api.nvim_get_current_buf() ~= t.buf then
    vim.api.nvim_win_set_buf(0, t.buf)
  end
  -- a list can go stale between the read and the jump: edit the file and an
  -- entry points past the last line, which nvim_win_set_cursor rejects
  local line = math.min(t.pos[1], vim.api.nvim_buf_line_count(t.buf))
  vim.api.nvim_win_set_cursor(0, { line, t.pos[2] })
  vim.cmd 'normal! zv'
end

---Label, read one key, jump. Returns the target taken, if any.
---@param opts? { buf?: integer, dir?: 'next'|'prev' }
---@return squarejump.Target?
function M.open(opts)
  opts = opts or {}
  local dir = opts.dir == 'prev' and 'prev' or 'next'
  local targets = M.collect(opts)
  if #targets == 0 then
    vim.notify('squarejump: nothing to jump to', vim.log.levels.INFO)
    return
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local labelled = M.label(targets, cursor, dir)
  local by_label = {}
  for _, item in ipairs(labelled) do
    by_label[item.label] = item.target
  end
  local ok_draw, key = pcall(function()
    M.draw(labelled)
    vim.cmd 'redraw'
    return vim.fn.getcharstr()
  end)
  M.clear()

  -- one key, one chance: a label jumps, <CR> takes the nearest target, anything
  -- else (esc, a typo, another mapping's key) cancels and leaves the cursor alone
  if not ok_draw or key == ESC then
    return
  end
  local chosen = key == CR and nearest_in_dir(targets, cursor, dir) or by_label[key]
  if chosen then
    M.jump(chosen)
  end
  return chosen
end

return M
