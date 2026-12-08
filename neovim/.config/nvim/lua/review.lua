-- Inline code-review comments on the diff you're looking at (e.g. <leader>gv Diffview),
-- exported as the same Markdown that clankview's `y` copies.
--
-- A comment is anchored to one or more lines of one side of the diff: the right-hand
-- (working tree) side, or the left-hand (merge-base) side. Line kinds and numbers follow
-- clankview: added lines are `+` with their new line number, removed lines are `-` with
-- their old line number, unchanged lines are ` ` with their new line number.
--
-- Comments are saved per repo + branch under stdpath('state')/review, so they survive
-- restarts. See setup() for the keymaps.
local M = {}

local ns = vim.api.nvim_create_namespace('review')

-- ── Git helpers ───────────────────────────────────────────────────────────────

local function git(root, args)
  local cmd = { 'git' }
  if root then vim.list_extend(cmd, { '-C', root }) end
  vim.list_extend(cmd, args)
  local out = vim.fn.systemlist(cmd)
  if vim.v.shell_error ~= 0 then return nil end
  return out
end

-- Merge-base of HEAD with main (or master), the same base <leader>gv diffs against.
function M.merge_base(root)
  for _, base in ipairs({ 'main', 'master' }) do
    local out = git(root, { 'merge-base', base, 'HEAD' })
    if out and out[1] and out[1] ~= '' then return out[1] end
  end
end

local branch_cache = {}
local function branch_of(root)
  local hit = branch_cache[root]
  local now = vim.uv.now()
  if hit and now - hit.at < 2000 then return hit.name end
  local out = git(root, { 'rev-parse', '--abbrev-ref', 'HEAD' })
  local name = out and out[1] or 'HEAD'
  branch_cache[root] = { name = name, at = now }
  return name
end

local function realpath(p) return vim.uv.fs_realpath(p) or p end

-- What a buffer is in terms of the review: repo root, repo-relative path, and which side of
-- the diff it shows. Returns nil for buffers that aren't files in a git repo.
local ctx_cache = {}

-- In Diffview's per-commit view (:DiffviewFileHistory) both panes are read-only copies of
-- the file at a revision. Ask the view which commit is open: its current file knows the
-- parent (revs.a) and the commit (revs.b), which tells us which pane `rev` belongs to.
local function history_ctx(rev)
  local lib = package.loaded['diffview.lib']
  local view = lib and lib.get_current_view()
  local panel = view and view.panel
  if not (panel and panel.entries and type(panel.cur_file) == 'function') then return nil end
  local f = panel:cur_file()
  local a, b = f and f.revs and f.revs.a and f.revs.a.commit, f and f.revs and f.revs.b and f.revs.b.commit
  if not (a and b) then return nil end
  if b:sub(1, #rev) == rev then return { side = 'new', commit = b, base = a } end
  if a:sub(1, #rev) == rev then return { side = 'old', commit = b, base = a } end
end

local function resolve(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  if name == '' then return nil end
  -- Diffview blob pane: diffview:///<root>/.git/<rev>/<path>
  local root, rev, path = name:match('^diffview://(.-)/%.git/([^/]+)/(.*)$')
  if root then
    local h = history_ctx(rev)
    if h then
      return { root = realpath(root), path = path, side = h.side, commit = h.commit, base = h.base }
    end
    -- whole-branch view: the blob is the merge-base side, i.e. the old side
    return { root = realpath(root), path = path, side = 'old' }
  end
  if name:match('^%a[%w+.-]*://') or vim.bo[buf].buftype ~= '' then return nil end
  local hit = ctx_cache[name]
  if hit then return hit end
  local top = git(vim.fn.fnamemodify(name, ':h'), { 'rev-parse', '--show-toplevel' })
  if not (top and top[1]) then return nil end
  root = realpath(top[1])
  local real = realpath(name)
  if real:sub(1, #root + 1) ~= root .. '/' then return nil end
  hit = { root = root, path = real:sub(#root + 2), side = 'new' }
  ctx_cache[name] = hit
  return hit
end

-- ── Persistence ───────────────────────────────────────────────────────────────

local function state_dir() return vim.fn.stdpath('state') .. '/review' end

local function state_file(root, branch)
  return state_dir() .. '/' .. vim.fn.sha256(root .. '\0' .. branch):sub(1, 16) .. '.json'
end

-- Always re-read from disk so several nvim instances (e.g. herdr panes) stay consistent.
local function load_state(root)
  local branch = branch_of(root)
  local path = state_file(root, branch)
  local st = {}
  local f = io.open(path, 'r')
  if f then
    local ok, data = pcall(vim.json.decode, f:read('*a'), { luanil = { object = true, array = true } })
    f:close()
    if ok and type(data) == 'table' then st = data end
  end
  st.root, st.branch = root, branch
  st.inline = st.inline or {}
  return st, path
end

local function save_state(st, path)
  if st.overall == nil and #st.inline == 0 then
    os.remove(path)
    return
  end
  vim.fn.mkdir(state_dir(), 'p')
  local f = assert(io.open(path, 'w'))
  f:write(vim.json.encode({ root = st.root, branch = st.branch, overall = st.overall, inline = st.inline }))
  f:close()
end

-- ── Markdown (byte-for-byte what clankview's ReviewComments::to_markdown produces) ─

function M.markdown(st)
  local out = '# Code Review\n'
  if st.overall then
    out = out .. '\n## Overall\n' .. st.overall .. '\n'
  end
  if #st.inline > 0 then
    out = out .. '\n## Inline Comments\n'
    for _, c in ipairs(st.inline) do
      local first, last = c.lines[1].n, c.lines[#c.lines].n
      local where = #c.lines == 1 and ('line %d'):format(first) or ('lines %d-%d'):format(first, last)
      -- comments made in a per-commit view say which commit they belong to
      if c.commit then where = where .. ', commit ' .. c.commit:sub(1, 7) end
      out = out .. ('\n### `%s` (%s)\n'):format(c.file, where) .. '```diff\n'
      for _, l in ipairs(c.lines) do
        out = out .. l.kind .. l.text .. '\n'
      end
      out = out .. '```\n' .. c.body .. '\n'
    end
  end
  return out
end

-- ── Line classification ───────────────────────────────────────────────────────

-- Hunks of `path` for the diff being reviewed: parent..commit for a per-commit view,
-- otherwise merge-base..working tree.
local function parse_hunks(root, path, from, to)
  local args = { 'diff', '-U0', '--no-color', '--no-ext-diff', '--no-renames' }
  if from and to then
    vim.list_extend(args, { from, to, '--', path })
  else
    local base = M.merge_base(root)
    if not base then return nil, 'no main/master branch to diff against' end
    vim.list_extend(args, { base, '--', path })
  end
  local out = git(root, args)
  if not out then return nil, 'git diff failed' end
  local hunks = {}
  for _, l in ipairs(out) do
    local a, b, c, d = l:match('^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@')
    if a then
      hunks[#hunks + 1] = {
        a = tonumber(a), b = b == '' and 1 or tonumber(b),
        c = tonumber(c), d = d == '' and 1 or tonumber(d),
      }
    end
  end
  return hunks
end

-- kind and clankview-style line number for buffer line L on the given side.
local function line_info(hunks, side, L)
  if side == 'new' then
    for _, h in ipairs(hunks) do
      if h.d > 0 and L >= h.c and L <= h.c + h.d - 1 then return '+', L end
    end
    return ' ', L
  end
  for _, h in ipairs(hunks) do
    if h.b > 0 and L >= h.a and L <= h.a + h.b - 1 then return '-', L end
  end
  -- unchanged line on the old side: clankview numbers context lines by their new position
  local delta = 0
  for _, h in ipairs(hunks) do
    local old_end = h.b == 0 and h.a or h.a + h.b - 1
    if L > old_end then delta = delta + (h.d - h.b) end
  end
  return ' ', L + delta
end

function M.classify(ctx, buf, s, e)
  local hunks, err = parse_hunks(ctx.root, ctx.path, ctx.base, ctx.commit)
  if not hunks then return nil, err end
  local text = vim.api.nvim_buf_get_lines(buf, s - 1, e, false)
  local lines = {}
  for i, t in ipairs(text) do
    local kind, n = line_info(hunks, ctx.side, s + i - 1)
    lines[i] = { kind = kind, n = n, text = t }
  end
  return lines
end

-- ── Markers ───────────────────────────────────────────────────────────────────

function M.refresh()
  local show = vim.fn.isdirectory(state_dir()) == 1
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    local ctx = show and resolve(buf)
    if ctx then
      local st = load_state(ctx.root)
      for _, c in ipairs(st.inline) do
        if c.file == ctx.path and c.side == ctx.side and c.commit == ctx.commit then
          local preview = (c.body:match('[^\n]*') or ''):sub(1, 70)
          for l = c.s, c.e do
            pcall(vim.api.nvim_buf_set_extmark, buf, ns, l - 1, 0, {
              sign_text = '󰅺',
              sign_hl_group = 'DiagnosticInfo',
              virt_text = l == c.s and { { '  󰆈 ' .. preview, 'DiagnosticVirtualTextInfo' } } or nil,
            })
          end
        end
      end
    end
  end
end

-- ── Comment editor (float) ────────────────────────────────────────────────────

local function trim_trailing(s) return (s:gsub('%s+$', '')) end

local function open_editor(title, initial, on_done)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].filetype = 'markdown'
  vim.bo[buf].bufhidden = 'wipe'
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(initial or '', '\n', { plain = true }))
  local width = math.min(90, vim.o.columns - 6)
  local height = math.min(12, math.max(4, vim.o.lines - 8))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor', style = 'minimal', border = 'rounded',
    width = width, height = height,
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    title = ' ' .. title .. ' ', title_pos = 'left',
    footer = ' <Esc> save · <C-s> save · <C-c> cancel · empty = delete ', footer_pos = 'right',
  })
  vim.wo[win].wrap = true
  local done = false
  local function finish(save)
    if done then return end
    done = true
    local body = trim_trailing(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'))
    vim.cmd('stopinsert')
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
    if save then on_done(body) end
  end
  local opts = { buffer = buf, nowait = true }
  vim.keymap.set('n', '<Esc>', function() finish(true) end, opts)
  vim.keymap.set({ 'n', 'i' }, '<C-s>', function() finish(true) end, opts)
  vim.keymap.set({ 'n', 'i' }, '<C-c>', function() finish(false) end, opts)
  vim.cmd('startinsert!')
end

-- ── Actions ───────────────────────────────────────────────────────────────────

local function current_root()
  local ctx = resolve(vim.api.nvim_get_current_buf())
  if ctx then return ctx.root end
  local top = git(nil, { 'rev-parse', '--show-toplevel' })
  return top and top[1] and realpath(top[1]) or nil
end

local function find(st, ctx, s, e)
  local covering
  for i, c in ipairs(st.inline) do
    if c.file == ctx.path and c.side == ctx.side and c.commit == ctx.commit then
      if c.s == s and c.e == e then return i end
      if s == e and c.s <= s and s <= c.e then covering = covering or i end
    end
  end
  return covering
end

-- Add or edit the comment on the current line, or on the visual selection.
function M.comment()
  local buf = vim.api.nvim_get_current_buf()
  local ctx = resolve(buf)
  if not ctx then
    return vim.notify('Review: not a file in a git repo', vim.log.levels.WARN)
  end
  local s, e
  if vim.fn.mode():find('[vV\22]') then
    s, e = vim.fn.line('v'), vim.fn.line('.')
    if s > e then s, e = e, s end
    vim.api.nvim_feedkeys(vim.keycode('<Esc>'), 'nx', false)
  else
    s = vim.fn.line('.')
    e = s
  end

  local st = load_state(ctx.root)
  local idx = find(st, ctx, s, e)
  local existing = idx and st.inline[idx]
  local lines
  if not existing then
    local err
    lines, err = M.classify(ctx, buf, s, e)
    if not lines then return vim.notify('Review: ' .. err, vim.log.levels.ERROR) end
  else
    s, e = existing.s, existing.e
  end

  local title = ('%s:%s'):format(ctx.path, s == e and s or (s .. '-' .. e))
  if ctx.commit then title = title .. ' @' .. ctx.commit:sub(1, 7) end
  open_editor(title, existing and existing.body or '', function(body)
    local st2, path = load_state(ctx.root)
    local i = find(st2, ctx, s, e)
    if body == '' then
      if i then
        table.remove(st2.inline, i)
        vim.notify('Review: comment removed')
      end
    elseif i then
      st2.inline[i].body = body
      vim.notify('Review: comment updated')
    else
      st2.inline[#st2.inline + 1] = {
        file = ctx.path, side = ctx.side, commit = ctx.commit, s = s, e = e, lines = lines, body = body,
      }
      vim.notify('Review: comment added')
    end
    save_state(st2, path)
    M.refresh()
  end)
end

function M.delete()
  local ctx = resolve(vim.api.nvim_get_current_buf())
  if not ctx then return end
  local st, path = load_state(ctx.root)
  local l = vim.fn.line('.')
  local i = find(st, ctx, l, l)
  if not i then return vim.notify('Review: no comment on this line') end
  table.remove(st.inline, i)
  save_state(st, path)
  M.refresh()
  vim.notify('Review: comment removed')
end

function M.overall()
  local root = current_root()
  if not root then return vim.notify('Review: not in a git repo', vim.log.levels.WARN) end
  local st = load_state(root)
  open_editor('Overall comment', st.overall or '', function(body)
    local st2, path = load_state(root)
    st2.overall = body ~= '' and body or nil
    save_state(st2, path)
    vim.notify(body ~= '' and 'Review: overall comment saved' or 'Review: overall comment removed')
  end)
end

function M.copy()
  local root = current_root()
  if not root then return vim.notify('Review: not in a git repo', vim.log.levels.WARN) end
  local st = load_state(root)
  if st.overall == nil and #st.inline == 0 then
    return vim.notify('Review: no comments to copy')
  end
  pcall(vim.fn.setreg, '+', M.markdown(st))
  vim.notify(('Review: copied %d inline comment(s)%s'):format(#st.inline, st.overall and ' + overall' or ''))
end

function M.clear()
  local root = current_root()
  if not root then return end
  local st, path = load_state(root)
  if st.overall == nil and #st.inline == 0 then return vim.notify('Review: nothing to clear') end
  if vim.fn.confirm(('Delete all review comments for %s?'):format(st.branch), '&Yes\n&No', 2) ~= 1 then return end
  st.overall, st.inline = nil, {}
  save_state(st, path)
  M.refresh()
end

function M.preview()
  local root = current_root()
  if not root then return end
  local md = M.markdown(load_state(root))
  vim.cmd('botright new')
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = 'nofile', 'wipe', false
  vim.bo[buf].filetype = 'markdown'
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(md, '\n', { plain = true }))
  vim.keymap.set('n', 'q', '<cmd>close<cr>', { buffer = buf })
end

function M.setup()
  local map = vim.keymap.set
  map({ 'n', 'x' }, '<leader>c', M.comment, { desc = 'Review: add/edit comment (line or selection)' })
  map({ 'n', 'x' }, '<leader>gc', M.comment, { desc = 'Review: add/edit comment (line or selection)' })
  map('n', '<leader>gx', M.delete, { desc = 'Review: delete comment on this line' })
  map('n', '<leader>gC', M.overall, { desc = 'Review: overall comment' })
  map('n', '<leader>gy', M.copy, { desc = 'Review: copy all comments (clankview format)' })
  map('n', '<leader>gX', M.clear, { desc = 'Review: clear all comments' })
  vim.api.nvim_create_user_command('ReviewPreview', M.preview, { desc = 'Show the review as Markdown' })

  local group = vim.api.nvim_create_augroup('review_markers', { clear = true })
  vim.api.nvim_create_autocmd({ 'BufEnter', 'BufWinEnter', 'WinEnter' }, {
    group = group,
    callback = function() vim.schedule(M.refresh) end,
  })
  vim.api.nvim_create_autocmd('User', {
    group = group,
    pattern = { 'DiffviewDiffBufWinEnter', 'DiffviewViewOpened' },
    callback = function() vim.schedule(M.refresh) end,
  })
end

return M
