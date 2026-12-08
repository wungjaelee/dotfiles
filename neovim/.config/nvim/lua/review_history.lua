-- Nicer commit list for Diffview's file-history panel (<leader>gl):
--
--   ▾ 1a2b3c4d Fix autopilot retry              <- hash + subject
--       3 files +120 -8 · alice, 2 days ago     <- misc info
--     src/code.uber.internal/devexp/testopedia/ <- common prefix of the commit's files
--      controller/
--       autopilot/
--        M autopilot.go +10, 2
--      databases.yaml
--
-- Diffview has no option for this (the history panel only lists files flat), so we swap out
-- the panel's `render_entries` function and teach the panel which file sits on which line,
-- since a tree has directory lines that the stock "line N = file N" logic doesn't expect.
local M = {}

local hl = function() return require('diffview.hl') end

-- Builds the tree for one commit and renders it into `comp`.
-- Returns { by_line = { [k] = file }, line_of = { [file] = k } } where k is the 1-based
-- line within the files component.
local function render_tree(comp, files)
  local map = { by_line = {}, line_of = {} }
  local nlines = 0
  local function ln()
    comp:ln()
    nlines = nlines + 1
  end

  -- common directory prefix of every file => one header line instead of a deep chain
  local prefix
  for _, f in ipairs(files) do
    local parts = vim.split(f.parent_path or '', '/', { plain = true, trimempty = true })
    if not prefix then
      prefix = parts
    else
      local n = 0
      while n < #prefix and n < #parts and prefix[n + 1] == parts[n + 1] do n = n + 1 end
      prefix = vim.list_slice(prefix, 1, n)
    end
  end
  prefix = prefix or {}

  -- trie of the remaining path
  local root = { dirs = {}, files = {} }
  for _, f in ipairs(files) do
    local node = root
    local parts = vim.split(f.parent_path or '', '/', { plain = true, trimempty = true })
    for i = #prefix + 1, #parts do
      node.dirs[parts[i]] = node.dirs[parts[i]] or { dirs = {}, files = {} }
      node = node.dirs[parts[i]]
    end
    node.files[#node.files + 1] = f
  end

  if #prefix > 0 then
    comp:add_text('  ' .. table.concat(prefix, '/') .. '/', 'DiffviewFilePanelPath')
    ln()
  end

  local function walk(node, depth)
    local indent = string.rep(' ', depth + 1)
    local names = vim.tbl_keys(node.dirs)
    table.sort(names)
    for _, name in ipairs(names) do
      comp:add_text(indent .. name .. '/', 'DiffviewFolderName')
      ln()
      walk(node.dirs[name], depth + 1)
    end
    table.sort(node.files, function(a, b) return a.basename < b.basename end)
    for _, f in ipairs(node.files) do
      comp:add_text(indent, 'DiffviewNonText')
      if f:is_null_entry() then
        comp:add_text('No diff', f.active and 'DiffviewFilePanelSelected' or 'DiffviewFilePanelFileName')
      else
        comp:add_text((f.status or '-') .. ' ', f.status and hl().get_git_hl(f.status) or 'DiffviewNonText')
        local icon, icon_hl = hl().get_file_icon(f.basename, f.extension)
        comp:add_text(icon, icon_hl)
        comp:add_text(f.basename, f.active and 'DiffviewFilePanelSelected' or 'DiffviewFilePanelFileName')
        if f.stats then
          comp:add_text(' +' .. f.stats.additions, 'DiffviewFilePanelInsertions')
          comp:add_text(' -' .. f.stats.deletions, 'DiffviewFilePanelDeletions')
        end
      end
      ln()
      map.by_line[nlines] = f
      map.line_of[f] = nlines
    end
  end
  walk(root, #prefix > 0 and 1 or 0)
  return map
end

local function render_entries(panel, parent, entries, updating)
  local config = require('diffview.config').get_config()
  local utils = require('diffview.utils')
  panel._tree = {}

  for i, entry in ipairs(entries) do
    if i > #parent or (updating and i > 128) then break end
    local struct = parent[i]
    local comp = struct.commit.comp
    local commit = entry.commit

    -- line 1: fold sign, hash, refs, subject
    if not entry.single_file then
      comp:add_text((entry.folded and config.signs.fold_closed or config.signs.fold_open) .. ' ', 'CursorLineNr')
    end
    comp:add_text(commit.hash and commit.hash:sub(1, 8) or '-', 'DiffviewHash')
    if commit.reflog_selector then comp:add_text(' ' .. commit.reflog_selector, 'DiffviewReflogSelector') end
    if commit.ref_names then comp:add_text((' (%s)'):format(commit.ref_names), 'DiffviewReference') end
    local subject = utils.str_trunc(commit.subject or '', 72)
    if subject == '' then subject = '[empty message]' end
    comp:add_text(' ' .. subject, panel.cur_item[1] == entry and 'DiffviewFilePanelSelected' or 'DiffviewFilePanelFileName')
    comp:ln()

    -- line 2: misc info
    comp:add_text('  ')
    if entry.status then comp:add_text(entry.status .. ' ', hl().get_git_hl(entry.status)) end
    local n = #entry.files
    comp:add_text(entry.nulled and 'empty' or ('%d file%s'):format(n, n == 1 and '' or 's'), 'DiffviewFilePanelCounter')
    if entry.stats and entry.stats.additions then
      comp:add_text(' +' .. entry.stats.additions, 'DiffviewFilePanelInsertions')
      comp:add_text(' -' .. (entry.stats.deletions or 0), 'DiffviewFilePanelDeletions')
    end
    if commit.author then
      local old = os.difftime(os.time(), commit.time) > 60 * 60 * 24 * 30 * 3
      comp:add_text(' · ' .. commit.author .. ', ' .. (old and commit.iso_date or commit.rel_date), 'DiffviewFilePanelPath')
    end
    comp:ln()

    if not entry.single_file and not entry.folded then
      panel._tree[entry] = render_tree(struct.files.comp, entry.files)
    end
  end
end

local function find_upvalue(fn, name)
  for i = 1, 60 do
    local n = debug.getupvalue(fn, i)
    if not n then return end
    if n == name then return i end
  end
end

function M.setup()
  local ok, renderer = pcall(require, 'diffview.scene.views.file_history.render')
  local ok2, Panel = pcall(require, 'diffview.scene.views.file_history.file_history_panel')
  if not (ok and ok2) then return end
  local Panel_cls = Panel.FileHistoryPanel or Panel
  local idx = find_upvalue(renderer.file_history_panel, 'render_entries')
  if not idx then
    vim.notify('review_history: diffview internals changed, keeping the default commit list', vim.log.levels.WARN)
    return
  end
  debug.setupvalue(renderer.file_history_panel, idx, render_entries)

  -- cursor line -> item (directory lines map to nothing)
  local orig_get = Panel_cls.get_item_at_cursor
  function Panel_cls:get_item_at_cursor()
    if not (self:is_open() and self:buf_loaded()) then return end
    local line = vim.api.nvim_win_get_cursor(self.winid)[1]
    local comp = self.components.comp:get_comp_on_line(line)
    if comp and comp.name == 'files' and self._tree then
      local t = self._tree[comp.parent.context]
      return t and t.by_line[line - comp.lstart]
    end
    return orig_get(self)
  end

  -- put the cursor on a file's line
  local orig_hl = Panel_cls.highlight_item
  function Panel_cls:highlight_item(item)
    if not (self:is_open() and self:buf_loaded()) or self.single_file or not self._tree
        or item:instanceof(require('diffview.vcs.log_entry').LogEntry) then
      return orig_hl(self, item)
    end
    for _, s in ipairs(self.components.log.entries) do
      local entry = s.comp.context
      if vim.tbl_contains(entry.files, item) then
        if entry.folded then
          entry.folded = false
          self:render()
          self:redraw()
        end
        local t = self._tree[entry]
        local k = t and t.line_of[item]
        if k then pcall(vim.api.nvim_win_set_cursor, self.winid, { s.files.comp.lstart + k, 0 }) end
        break
      end
    end
    require('diffview.utils').update_win(self.winid)
  end
end

return M
