return {
  {
    'NeogitOrg/neogit',
    dependencies = { 'nvim-lua/plenary.nvim', 'sindrets/diffview.nvim' },
    keys = { { '<leader>gg', function() require('neogit').open() end, desc = 'Neogit' } },
  },
  {
    'lewis6991/gitsigns.nvim',
    event = 'BufWinEnter',
    opts = { current_line_blame = true },  -- who last touched this line
    keys = {
      {
        '<leader>gp',
        function()
          local file = vim.fn.expand('%')
          local line = vim.fn.line('.')
          local blame = vim.fn.systemlist({ 'git', 'blame', '-L', line .. ',' .. line, '--porcelain', file })
          if vim.v.shell_error ~= 0 then
            vim.notify('Not a git-tracked file', vim.log.levels.ERROR)
            return
          end
          local sha = blame[1]:match('^(%x+)')
          if sha:match('^0+$') then
            vim.notify('Line has no commit yet', vim.log.levels.WARN)
            return
          end
          -- {owner}/{repo} are resolved by gh from the current repo's remote
          local url = vim.fn.system({ 'gh', 'api', 'repos/{owner}/{repo}/commits/' .. sha .. '/pulls', '--jq', '.[0].html_url' })
          url = vim.trim(url)
          if vim.v.shell_error ~= 0 or url == '' then
            vim.notify('No PR found for commit ' .. sha:sub(1, 7), vim.log.levels.WARN)
            return
          end
          vim.fn.setreg('+', url)
          vim.notify('Copied PR URL: ' .. url)
        end,
        desc = 'Copy PR URL for current line',
      },
      {
        '<leader>gb',
        function() require('gitsigns').blame_line({ full = true }) end,
        desc = 'Blame current line (full)',
      },
      {
        '<leader>gB',
        function() require('gitsigns').blame() end,
        desc = 'Blame buffer',
      },
    },
  },
  {
    'sindrets/diffview.nvim',
    cmd = { 'DiffviewOpen', 'DiffviewClose', 'DiffviewFileHistory' },
    config = function(_, opts)
      require('diffview').setup(opts)
      require('review_history').setup() -- commit header + folder tree in the <leader>gl panel
    end,
    opts = {
      -- commit list for <leader>gl: left side like the <leader>gv file panel (default is a
      -- short bottom strip), wide enough to read commit subjects
      file_history_panel = { win_config = { position = 'left', width = 50 } },
      keymaps = {
        -- Enter comments on the line / selection, like clankview. `view` maps only the
        -- diff panes, so the file panel keeps Enter = open file and normal buffers keep
        -- Enter = move down.
        view = {
          { 'n', '<cr>', function() require('review').comment() end, { desc = 'Review: add/edit comment' } },
          { 'x', '<cr>', function() require('review').comment() end, { desc = 'Review: comment on selection' } },
        },
      },
    },
    keys = {
      {
        '<leader>gv',
        function()
          -- A...B rev-ranges pin both sides to read-only git blobs, so diff against
          -- the merge-base as a single rev instead - that keeps the working tree side editable.
          -- Always compare against main (like the `gd` zsh function), falling back to
          -- master for repos that still use it. Doesn't depend on a tracking branch.
          local merge_base = require('review').merge_base()
          if not merge_base then
            vim.notify('Neither main nor master found to compare against', vim.log.levels.ERROR)
            return
          end
          -- -uno: skip the untracked-files scan, which takes minutes in the monorepo.
          vim.cmd('DiffviewOpen ' .. merge_base .. ' --untracked-files=no')
        end,
        desc = 'Diffview vs main',
      },
      {
        '<leader>gl',
        function()
          -- One entry per commit since main (or master); open a commit to review just its diff.
          local merge_base = require('review').merge_base()
          if not merge_base then
            vim.notify('Neither main nor master found to compare against', vim.log.levels.ERROR)
            return
          end
          vim.cmd('DiffviewFileHistory --range=' .. merge_base .. '..HEAD')
        end,
        desc = 'Review commit by commit (since main)',
      },
      {
        '<leader>gh',
        ':DiffviewFileHistory<CR>',
        mode = 'v',
        desc = 'Git history for selected lines',
      },
    },
  },
}
