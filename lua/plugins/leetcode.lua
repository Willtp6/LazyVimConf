local leetcode_root = vim.fn.expand("~/Developer/playground/leetcode")

-- one folder per language; rust/ is a Cargo project with solutions in rust/src
local lang_dirs = {
  rust = leetcode_root .. "/rust/src",
  c = leetcode_root .. "/c",
}
local cargo_toml = leetcode_root .. "/rust/Cargo.toml"

-- pick per launch with `LEET_LANG=c nvim leetcode.nvim`, or `:LeetLang` inside nvim
local default_lang = lang_dirs[vim.env.LEET_LANG or ""] and vim.env.LEET_LANG or "rust"

-- leetcode.nvim saves everything in one `storage.home`; route each question to
-- its language's folder instead, also when switching languages mid-session.
local function use_lang_dirs()
  local Question = require("leetcode-ui.question")
  if Question._lang_dirs then
    return
  end
  Question._lang_dirs = true

  local Path = require("plenary.path")
  local config = require("leetcode.config")
  local path = Question.path

  function Question:path()
    local dir = lang_dirs[self.lang]
    if not dir then
      return path(self)
    end
    vim.fn.mkdir(dir, "p")
    local home = config.storage.home
    config.storage.home = Path:new(dir)
    local ok, file, existed = pcall(path, self)
    config.storage.home = home
    if not ok then
      error(file, 0)
    end
    return file, existed
  end
end

-- LeetCode ships helper types (TreeNode, ListNode, Node, ...) commented out
-- inside the @leet section: Rust as `// ...` lines, C as a `/** ... */` block.
-- Returns the block starting at line `i` (first, last, uncommented lines), if any.
local function definition_at(lines, i, last)
  if lines[i]:match("^%s*// Definition for") then
    local j = i
    while j < last and lines[j + 1]:match("^%s*//") and not lines[j + 1]:match("^%s*// Definition for") do
      j = j + 1
    end
    local defs = { lines[i] }
    for k = i + 1, j do
      table.insert(defs, (lines[k]:gsub("^(%s*)// ?", "%1")))
    end
    return i, j, defs
  end

  if lines[i]:match("^%s*/%*%*%s*$") and i < last and lines[i + 1]:match("^%s*%*%s*Definition for") then
    local j = i + 2
    while j <= last and not lines[j]:match("%*/") do
      j = j + 1
    end
    if j > last then
      return
    end
    local defs = { (lines[i + 1]:gsub("^%s*%*%s*", "// ")) }
    for k = i + 2, j - 1 do
      table.insert(defs, (lines[k]:gsub("^%s*%* ?", "")))
    end
    return i, j, defs
  end
end

-- line numbers of `// @leet start` and `// @leet end`
local function leet_section(lines)
  local start_i
  for i, line in ipairs(lines) do
    if not start_i and line:match("^%s*// @leet start") then
      start_i = i
    elseif start_i and line:match("^%s*// @leet end") then
      return start_i, i
    end
  end
end

-- Uncomment those definitions and move them above `@leet start` so the file
-- compiles locally, while the submitted section stays untouched.
local function hoist_definitions(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local start_i, end_i = leet_section(lines)
  if not start_i then
    return false
  end

  local blocks, defs = {}, {}
  local i = start_i + 1
  while i < end_i do
    local first, last, block = definition_at(lines, i, end_i - 1)
    if first then
      table.insert(blocks, { first, last })
      vim.list_extend(defs, block)
      i = last + 1
    else
      i = i + 1
    end
  end
  if #blocks == 0 then
    return false
  end
  table.insert(defs, "")

  for b = #blocks, 1, -1 do
    vim.api.nvim_buf_set_lines(bufnr, blocks[b][1] - 1, blocks[b][2], false, {})
  end
  vim.api.nvim_buf_set_lines(bufnr, start_i - 1, start_i - 1, false, defs)
  return true
end

-- Rust design problems end with a `/** Your X object will be instantiated ... */`
-- doc comment. Locally nothing follows it, which is a parse error ("expected
-- item after doc comment"), so turn it into a plain `/*` comment.
local function demote_trailing_doc_comment(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local start_i, end_i = leet_section(lines)
  if not start_i then
    return false
  end

  local i = end_i - 1
  while i > start_i and lines[i]:match("^%s*$") do
    i = i - 1
  end
  if i <= start_i or not lines[i]:match("%*/%s*$") then
    return false
  end
  while i > start_i and not lines[i]:match("^%s*/%*") do
    i = i - 1
  end
  if i <= start_i or not lines[i]:match("^%s*/%*%*") then
    return false
  end

  local line = lines[i]:gsub("^(%s*)/%*%*", "%1/*", 1)
  vim.api.nvim_buf_set_lines(bufnr, i - 1, i, false, { line })
  return true
end

-- image.nvim deletes and re-sends every image whenever any window opens
-- (completion menu, which-key, notifications, popups), so the description
-- images flicker while you type. Only redraw images in windows that resized.
local function steady_images()
  local ok, image = pcall(require, "image")
  local ok_au, autocmds = pcall(vim.api.nvim_get_autocmds, { group = "image.nvim", event = "WinNew" })
  if not (ok and ok_au) then
    return
  end
  for _, au in ipairs(autocmds) do
    if au.pattern == "*" then
      vim.api.nvim_del_autocmd(au.id) -- removes its WinResized twin as well
    end
  end

  local group = vim.api.nvim_create_augroup("leetcode_images", { clear = true })
  vim.api.nvim_create_autocmd("WinResized", {
    group = group,
    callback = function()
      local resized = {}
      for _, win in ipairs(vim.v.event.windows) do
        resized[win] = true
      end
      vim.schedule(function()
        for _, img in ipairs(image.get_images()) do
          if resized[img.window] and vim.api.nvim_win_is_valid(img.window) then
            img:render()
          end
        end
      end)
    end,
  })
  -- bring back images hidden under a float (window_overlap_clear_enabled) as soon
  -- as it closes; closing a float alone does not make image.nvim look again
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function()
      vim.schedule(function()
        for _, img in ipairs(image.get_images()) do
          if not img.is_rendered and img.window and vim.api.nvim_win_is_valid(img.window) then
            img:render()
          end
        end
      end)
    end,
  })
  -- the terminal itself resized: send everything again
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      vim.schedule(function()
        for _, img in ipairs(image.get_images()) do
          if img.window and vim.api.nvim_win_is_valid(img.window) then
            img.global_state.backend.clear(img.id, true)
            img:render()
          end
        end
      end)
    end,
  })
end

-- leetcode.nvim prints images as `[img](url)` lines and draws the picture
-- below. Hide that link line, and redraw the image after every description
-- redraw: a redraw wipes image.nvim's spacer lines, and leetcode.nvim only
-- clears the image then, so it vanished or ended up on top of the text.
local image_links = vim.api.nvim_create_namespace("leetcode_image_links")

local function inline_description_images()
  local Description = require("leetcode-ui.split.description")
  if Description._inline_images then
    return
  end
  Description._inline_images = true

  local config = require("leetcode.config")
  local ok, image_api = pcall(require, "image")

  function Description:draw_imgs()
    local bufnr, winid = self.bufnr, self.winid
    if not (ok and config.user.image_support and bufnr and vim.api.nvim_buf_is_valid(bufnr)) then
      return
    end
    if not (winid and vim.api.nvim_win_is_valid(winid)) then
      return
    end
    vim.wo[winid].conceallevel = 3
    vim.wo[winid].concealcursor = "nvic"
    vim.api.nvim_buf_clear_namespace(bufnr, image_links, 0, -1)

    self.image_rows = self.image_rows or {}
    for row, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
      -- an <img> tag always gets a line of its own
      local indent, link = line:match("^(%s*)%[[^%]]*%]%((https?://[^%s)]+)%)%s*$")
      if link then
        vim.api.nvim_buf_set_extmark(bufnr, image_links, row - 1, #indent, { end_col = #line, conceal = "" })
        self.image_rows[link] = row - 1

        local img = self.images[link]
        if not img then
          self.images[link] = {} -- downloading
          image_api.from_url(link, { buffer = bufnr, window = winid, with_virtual_padding = true }, function(image)
            if image then
              self.images[link] = image
              image:render({ y = self.image_rows[link] })
            end
          end)
        elseif img.render then
          img:clear(true) -- drops its stale spacer lines
          img.window = winid
          img:render({ y = row - 1 })
        end
      end
    end
  end

  -- `:Leet desc` hides the panel; showing it again opens a new window
  local show = Description.show
  function Description:show()
    local reopened = self._.mounted and not self.visible
    show(self)
    if reopened then
      self:draw_imgs()
    end
  end
end

-- leetcode.nvim's progress notifications ("updating problemlist cache…") never
-- expire on their own; they wait for the request to report back. When curl
-- fails, hangs or returns something that is not JSON it never does, and every
-- later attempt adds another stuck notification. Give up on a spinner that
-- made no progress for a while.
local spinner_patience = 30 * 1000

local function watch_spinners()
  local Spinner = require("leetcode.logger.spinner")
  local start, soft_update = Spinner.start, Spinner.soft_update

  local function watch(spinner)
    spinner._beat = (spinner._beat or 0) + 1
    local beat = spinner._beat
    vim.defer_fn(function()
      if not spinner._closed and spinner._beat == beat then
        spinner:error(("%s: no response"):format(spinner.msg))
      end
    end, spinner_patience)
  end

  function Spinner:start(...)
    local spinner = start(self, ...)
    watch(spinner)
    return spinner
  end

  function Spinner:soft_update(...)
    soft_update(self, ...)
    watch(self)
  end
end

return {
  {
    "kawre/leetcode.nvim",
    build = ":TSUpdate html",

    dependencies = {
      "nvim-lua/plenary.nvim",
      "MunifTanjim/nui.nvim",
      -- renders problem images in the description panel (Ghostty speaks the kitty protocol)
      -- requires ImageMagick: `brew install imagemagick`
      {
        "3rd/image.nvim",
        build = false,
        opts = {
          backend = "kitty",
          processor = "magick_cli",
          -- hide images while a float (hints, console, pickers) covers their window,
          -- otherwise the terminal draws them on top of it
          window_overlap_clear_enabled = true,
          -- only used by leetcode.nvim; markdown rendering is left to markview
          integrations = {
            markdown = { enabled = false },
            asciidoc = { enabled = false },
            neorg = { enabled = false },
            rst = { enabled = false },
            typst = { enabled = false },
          },
        },
      },
    },

    opts = {
      lang = default_lang,
      image_support = true,
      storage = {
        home = lang_dirs[default_lang],
        cache = vim.fn.stdpath("cache") .. "/leetcode",
      },
      plugins = {
        non_standalone = false,
      },
      description = {
        position = "left",
        width = "35%",
        show_status = true,
      },
      editor = {
        reset_previous_code = false,
      },
      injector = {
        rust = {
          before = {
            "#![allow(dead_code)]",
            "pub struct Solution;",
          },
        },
        -- LeetCode's C judge includes these implicitly; add them so clangd agrees
        c = {
          before = {
            "#include <limits.h>",
            "#include <math.h>",
            "#include <stdbool.h>",
            "#include <stdint.h>",
            "#include <stdio.h>",
            "#include <stdlib.h>",
            "#include <string.h>",
          },
        },
      },
      hooks = {
        ["enter"] = { use_lang_dirs, inline_description_images },
        ["question_enter"] = {
          function(question)
            if question.lang ~= "rust" and question.lang ~= "c" then
              return
            end

            local changed = hoist_definitions(question.bufnr)
            if question.lang == "rust" then
              changed = demote_trailing_doc_comment(question.bufnr) or changed
            end
            if changed then
              vim.api.nvim_buf_call(question.bufnr, function()
                vim.cmd("silent! write")
              end)
            end

            if question.lang ~= "rust" then
              return
            end

            local content = [[
[package]
name = "leetcode"
version = "0.1.0"
edition = "2024"

[lib]
name = "leetcode_%s"
path = "%s"

[dependencies]
]]

            local file = io.open(cargo_toml, "w")

            if file then
              file:write(content:format(question.q.frontend_id, question:path()))
              file:close()
            end
          end,
        },
      },
    },

    config = function(_, opts)
      -- LeetCode's Cloudflare answers curl's HTTP/2 requests to the run/submit
      -- endpoints with 403, which leetcode.nvim reports as an expired cookie
      -- (kawre/leetcode.nvim#167). Use HTTP/1.1 for requests to leetcode.
      local curl = require("plenary.curl")
      for _, method in ipairs({ "get", "post", "put" }) do
        local request = curl[method]
        curl[method] = function(url, params)
          if type(url) == "string" and url:match("^https://leetcode%.") then
            params = vim.tbl_extend("force", params or {}, { http_version = "HTTP/1.1" })
          end
          return request(url, params)
        end
      end

      -- leetcode.nvim only creates the last component of storage.home
      vim.fn.mkdir(opts.storage.home, "p")
      require("leetcode").setup(opts)
      steady_images()
      watch_spinners()

      local langs = vim.tbl_keys(lang_dirs)
      table.sort(langs, function(a, b)
        return a == "rust" or (b ~= "rust" and a < b)
      end)

      -- choose the language, then open (or return to) leetcode
      local function start_with(lang)
        if not lang_dirs[lang] then
          return vim.notify("LeetCode language must be one of: " .. table.concat(langs, ", "), vim.log.levels.ERROR)
        end
        vim.fn.mkdir(lang_dirs[lang], "p")
        local config = require("leetcode.config")
        config.user.lang = lang -- read when :Leet starts
        config.user.storage.home = lang_dirs[lang]
        config.lang = lang -- used by questions opened from now on
        vim.cmd("Leet")
      end

      vim.api.nvim_create_user_command("LeetLang", function(args)
        if args.args ~= "" then
          return start_with(args.args)
        end
        vim.ui.select(langs, { prompt = "LeetCode language" }, function(choice)
          if choice then
            start_with(choice)
          end
        end)
      end, {
        nargs = "?",
        complete = function()
          return langs
        end,
        desc = "Choose LeetCode language and open leetcode.nvim",
      })
    end,
  },
}
