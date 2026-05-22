local M = {}

-- Use treesitter to get the function we are in, if any
local function get_current_function_name()
  local node = vim.treesitter.get_node()
  if not node then
    return nil
  end

  local function_node_types = {
    function_definition = true,
    function_declaration = true,
    method_definition = true,
    method_declaration = true,
    local_function = true,
    function_item = true,
  }

  while node do
    if function_node_types[node:type()] then
      break
    end
    node = node:parent()
  end

  if not node then
    return nil
  end

  -- Attempt to get the name node using multiple API variations for compatibility
  local name_node = nil

  -- 1. Try node:field("name")[1] (Standard in newer Neovim Lua API)
  if pcall(function()
    local fields = node:field("name")
    if fields and #fields > 0 then
      name_node = fields[1]
    end
  end) and name_node then
    -- Found name node
  -- 2. Try node:child_by_field_name("name") (Available in some versions/C API wrappers)
  elseif pcall(function()
    name_node = node:child_by_field_name("name")
  end) and name_node then
    -- Found name node
  -- 3. Fallback: Iterate children and match the field name manually
  else
    pcall(function()
      for child, field_name in node:iter_children() do
        if field_name == "name" then
          name_node = child
          break
        end
      end
    end)
  end

  if name_node then
    return vim.treesitter.get_node_text(name_node, 0)
  end

  return nil
end

function M.ctrl_g()
  local msg = {}
  local fn = vim.fn
  local isfile = 0 == fn.empty(fn.expand('%:p'))
  -- Show file info.
  local executestr = 'norm! 2'..vim.keycode('<c-g>')
  local oldmsg = vim.trim(vim.api.nvim_exec2(executestr, {output = true}).output)
  local mtime = isfile and fn.strftime('%Y-%m-%d %H:%M',fn.getftime(fn.expand('%:p'))) or ''
  table.insert(msg, { ('%s  %s\n'):format(oldmsg:sub(1), mtime) })

  -- Show git branch
  local gitref = 1 == fn.exists('*FugitiveHead') and fn['FugitiveHead'](7) or nil
  if not gitref or gitref == '' then -- Not in a git buffer, try CWD.
    local ok, rv = pcall(vim.system, { 'git', 'rev-parse', '--abbrev-ref', 'HEAD' })
    gitref = ok and vim.trim(rv:wait().stdout)
  end
  if gitref and gitref ~= '' then
    table.insert(msg, { ('branch: %s\n'):format(gitref) })
  end

  -- Show current directory.
  table.insert(msg, { ('dir: %s\n'):format(fn.fnamemodify(fn.getcwd(), ':~')) })
  -- Show current session.
  table.insert(msg, { ('ses: %s\n'):format(#vim.v.this_session > 0 and fn.fnamemodify(vim.v.this_session, ':~') or '?') })
  -- Show process id.
  table.insert(msg, { ('PID: %s\n'):format(fn.getpid()) })
  -- Show current function if any.
  local in_function = get_current_function_name()
  if in_function ~= nil then
    table.insert(msg, { in_function, 'Identifier' })
  end
  vim.api.nvim_echo(msg, false, {})
end

--- Parses "owner/repo" from a git remote URL (HTTPS or SSH).
--- @param url string
--- @return string?
local function parse_github_repo(url)
  local owner_repo = url:match('[:/]([%w%-%.]+/[%w%-%.]+)$')
  return owner_repo and owner_repo:gsub('%.git$', '')
end

--- Tries to get the GitHub PR URL for the current branch:
--- 1. Get the current branch name.
--- 2. Iterate git remotes, parse each GitHub owner/repo from the URL.
--- 3. For each remote, ask the GitHub API if the repo is a fork.
--- 4. For forks, get the parent repo and search it for a PR whose head
---    matches "{fork_owner}:{branch}".
--- 5. Return the first matching PR URL.
---
--- @return boolean status
--- @return string url or error message
function M.get_pr_url()
  local branch = vim.trim(vim.fn.system({ 'git', 'rev-parse', '--abbrev-ref', 'HEAD' }))
  local remotes_raw = vim.trim(vim.fn.system({ 'git', 'remote' }))
  if remotes_raw == '' then
    return false, 'no git remotes found'
  end

  --- @return string? pr_url
  local function find_pr(repo, head)
    local endpoint = ('repos/%s/pulls?head=%s&state=all&per_page=1'):format(repo, head)
    local pr_url = vim.trim(vim.fn.system({ 'gh', 'api', endpoint, '--jq', '.[0].html_url // empty' }))
    return pr_url ~= '' and pr_url or nil
  end

  -- Search for the branch name in "fork" remotes.
  for remote in vim.gsplit(remotes_raw, '\n') do
    local url = vim.trim(vim.fn.system({ 'git', 'remote', 'get-url', remote }))
    local owner_repo = parse_github_repo(url)
    if owner_repo then
      local owner = owner_repo:match('^([^/]+)/')
      -- Ask GitHub if this repo is a fork and get its parent.
      local parent = vim.trim(vim.fn.system({
        'gh', 'api', ('repos/%s'):format(owner_repo),
        '--jq', 'select(.fork) | .parent.full_name // empty',
      }))
      if parent ~= '' then
        local pr_url = find_pr(parent, ('%s:%s'):format(owner, branch))
        if pr_url then
          return true, pr_url
        end
      end
    end
  end

  -- No fork-based PR found. Search each remote's repo for a same-repo PR.
  for remote in vim.gsplit(remotes_raw, '\n') do
    local url = vim.trim(vim.fn.system({ 'git', 'remote', 'get-url', remote }))
    local owner_repo = parse_github_repo(url)
    if owner_repo then
      local pr_url = find_pr(owner_repo, branch)
      if pr_url then
        return true, pr_url
      end
    end
  end

  return false, ('no PR found for branch "%s"'):format(branch)
end

return M
