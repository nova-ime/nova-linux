-- 已暂存的子句是只读前文，当前子句沿用原有的选词、改词和光标操作。
-- 在输入框形态（nova_input_box == "1"）下内置启用标点与数字留框暂存、聚焦选词放行与邮箱 @ 还原；
-- 默认形态下仅由 keymap 插件的 pending_punctuation: true 启用标点暂存，行为逐键不变。
local hotkeys = require("nova_hotkeys")
local quanpin = require("nova_quanpin")

local BACKSPACE, ESCAPE, RETURN, SPACE = 0xff08, 0xff1b, 0xff0d, 0x20
local PROPERTY = "nova_pending_prefix"
local BOX_PROPERTY = "nova_input_box"
local MARKS = { [","] = true, ["."] = true, ["?"] = true, ["!"] = true,
                [":"] = true, [";"] = true, ["\\"] = true }
local EN_PROSE_MARKS = { [","] = true, ["."] = true, [":"] = true, [";"] = true,
                         ["!"] = true, ["?"] = true, ['"'] = true, ["'"] = true,
                         ["("] = true, [")"] = true, ["-"] = true, ["\\"] = true }
local PS_INTERNAL_KEYS = { [0x2f] = true, [0x3b] = true, [0x5b] = true, [0x60] = true, [0x27] = true }
local RAW_STR_CHARS = "[-_.+0-9A-Za-z]"

local function is_box_mode(ctx)
    return ctx:get_property(BOX_PROPERTY) == "1"
end

local function is_block_focused(ctx)
    if (ctx:get_property("nova_cursor") or "") ~= "" then return true end
    if (tonumber(ctx:get_property("nova_ps_focus") or "") or 0) > 0 then return true end
    if (tonumber(ctx:get_property("nova_table_focus") or "") or 0) > 0 then return true end
    if ctx.input ~= "" and ctx:get_property("nova_list") == ctx.input then return true end
    return false
end

local function raw_of(ctx)
    local raw = ctx:get_property("nova_qp_raw") or ""
    if raw == "" then raw = ctx.input end
    return raw
end

local function is_link_raw(raw)
    return raw:match("^%a[%w_+.-]*@") ~= nil
        or raw:match("^www%.") ~= nil
        or raw:match("^%a+:[/%.]") ~= nil
end

local function is_raw_str_active(ctx)
    local prefix = ctx:get_property("nova_raw_str") or ""
    local input = ctx.input or ""
    return prefix ~= "" and input:sub(1, #prefix) == prefix and input:match("^[A-Za-z][-_.+0-9A-Za-z]*$") ~= nil
end

local function is_table_literal(ctx)
    if ctx:get_property("nova_layout_type") ~= "table" then return false end
    local _, n = (ctx.input or ""):gsub("`", "")
    return n % 2 == 1
end

local function digit_char(key)
    local code = key.keycode
    if code >= 0x30 and code <= 0x39 and not key:shift() then
        return string.char(code)
    end
    if code >= 0xffb0 and code <= 0xffb9 then
        return string.char(0x30 + (code - 0xffb0))
    end
    return nil
end

local function pending_mark(key, env, ctx, box_mode)
    if key.keycode < 0x21 or key.keycode > 0x7e then return end
    local char = string.char(key.keycode)
    local is_ps = ctx:get_property("nova_layout_type") == "phonoshape"
    local cmode = is_ps and (ctx:get_property("nova_ctx_mode") or "zh") or "zh"
    local en_code = (cmode == "en_prose" or cmode == "code")

    if en_code then
        -- 英文散文/代码语境下：默认形态交由 nova_raw_keys 直接输出半角 ASCII 标点，
        -- 输入框形态留框暂存为半角 ASCII 标点（排除字母、数字与邮箱 @）。
        if not box_mode then return end
        if cmode == "en_prose" then
            if not EN_PROSE_MARKS[char] then return end
        else
            if char:match("^[%w@]$") then return end
        end
    else
        if not MARKS[char] then return end
    end

    -- A semicolon can be part of a double-pinyin syllable or a shape-code word.
    if char == ";" and (quanpin.uses_semicolon(ctx) or
                       ctx:get_property("nova_layout_type") == "table") then return end
    if box_mode and is_table_literal(ctx) then return end
    local raw = raw_of(ctx)
    if box_mode and is_raw_str_active(ctx) and char:match(RAW_STR_CHARS) then return end
    if char == "." and raw == "www" then return end
    if char == ":" and raw:lower():match("^%a+$") then
        local lower = raw:lower()
        if lower == "http" or lower == "https" or lower == "ftp" or
           lower == "mailto" or lower == "file" then return end
    end
    if is_link_raw(raw) then return end
    local focused = box_mode and is_block_focused(ctx) or (ctx:get_property("nova_cursor") ~= "")
    if ctx.caret_pos ~= #ctx.input or focused then return end
    local act = hotkeys.action(key, ctx)
    if act and not (box_mode and en_code and act == "resize") then return end
    if en_code then return char end
    if box_mode and is_ps and char == ":" and raw:match("^[A-Z]$") then return ":" end
    -- 英文标点沿用实际按键；仍须先排除网址、双拼分号、快捷键和编辑状态。
    if ctx:get_option("ascii_punct") then return char end
    local shape = ctx:get_option("full_shape") and "full_shape" or "half_shape"
    local config = env.engine.schema.config
    local path = "punctuator/" .. shape .. "/" .. char
    return config:get_string(path .. "/commit") or config:get_string(path)
end

-- 输入框形态下打完 ASCII 用户名 + 连续数字后紧接 @（如 zhangsan123@ 或 发给zhangsan123@）：
-- 仅把末尾紧邻的 ASCII+数字段还原进 nova_raw_keys 原样输入，保留更早的中文暂存前文。
local function restore_email_at(ctx, env)
    local previous = env.previous
    local n = #previous
    if n == 0 or previous[n].kind ~= "digit" then return false end
    local digits = {}
    local base_idx = nil
    for i = n, 1, -1 do
        local entry = previous[i]
        if entry.kind ~= "digit" then break end
        digits[#digits + 1] = entry.char or ""
        if (entry.raw or "") ~= "" then
            base_idx = i
            break
        end
    end
    if not base_idx then return false end
    local rev = {}
    for i = #digits, 1, -1 do rev[#rev + 1] = digits[i] end
    local base = previous[base_idx]
    local clean_raw = base.raw:gsub("'", "")
    local recovered = clean_raw .. table.concat(rev)
    if not recovered:match("^[A-Za-z][A-Za-z0-9_.+-]*$") then return false end
    local restored_prefix = base.prefix or ""
    for i = n, base_idx, -1 do previous[i] = nil end
    ctx:set_property(PROPERTY, restored_prefix)
    env.previous = previous
    require("nova_raw_keys").enter_raw(ctx, recovered .. "@")
    return true
end

local function init(env)
    env.previous = {}
    env.update = env.engine.context.update_notifier:connect(function(ctx)
        if ctx.input == "" and ctx:get_property(PROPERTY) == "" then env.previous = {} end
    end)
    env.option = env.engine.context.option_update_notifier:connect(function(ctx, name)
        -- 切到英文：暂存的前文是已经确定的中文，先上屏（engine 的 commit_text 会带上暂存前文并清掉属性），不丢。
        if name == "ascii_mode" and ctx:get_option(name) and ctx:get_property(PROPERTY) ~= "" then
            env.engine:commit_text("")
        end
    end)
end

local function fini(env)
    env.update:disconnect()
    env.option:disconnect()
end

local function func(key, env)
    if key:release() or key:ctrl() or key:alt() or key:super() then return 2 end
    local ctx = env.engine.context
    local code = key.keycode
    -- 智能音形组字时绝不抢夺音形自用符号键（/ ; [ ` '），直接放行给 nova_phonoshape.keys。
    if ctx:get_property("nova_layout_type") == "phonoshape"
        and (ctx.input or "") ~= "" and PS_INTERNAL_KEYS[code] then
        return 2
    end
    local prefix = ctx:get_property(PROPERTY) or ""
    local box_mode = is_box_mode(ctx)
    local punct_enabled = box_mode or hotkeys.pending_punctuation(ctx)
    if not punct_enabled and prefix == "" then return 2 end
    if ctx:get_option("ascii_mode") then return 2 end
    if prefix ~= "" and code == ESCAPE then
        env.previous = {}
        ctx:clear()
        return 1
    end
    if prefix ~= "" and ctx.input == "" then
        if code == BACKSPACE then
            local last = table.remove(env.previous)
            if last then
                ctx:set_property(PROPERTY, last.prefix)
                if last.raw ~= "" then
                    -- Replaying raw pinyin uses the ordinary processor and rebuilds its raw/code map.
                    for byte in last.raw:gmatch(".") do env.engine:process_key(KeyEvent(byte)) end
                end
            else
                ctx:clear()
            end
            return 1
        end
        if code == SPACE or code == RETURN then
            env.previous = {}
            ctx:commit()
            return 1
        end
    end
    -- 输入框形态下邮箱 @ 还原（Case A：刚把 ASCII+数字留框后紧接 @）。
    if box_mode and code == 0x40 and ctx.input == "" and prefix ~= "" then
        if restore_email_at(ctx, env) then return 1 end
        return 2
    end
    -- 输入框形态下数字 0-9（含小键盘）：未聚焦词块时留框暂存，聚焦后放行选词。
    local d = box_mode and digit_char(key) or nil
    if d then
        if prefix == "" and ctx.input == "" then return 2 end
        if is_block_focused(ctx) then return 2 end
        if ctx.input == "" then
            if #prefix >= 3072 then return 2 end
            local previous = env.previous
            previous[#previous + 1] = { prefix = prefix, raw = "", kind = "digit", char = d }
            ctx:set_property(PROPERTY, prefix .. d)
            env.previous = previous
            return 1
        end
        if ctx.caret_pos ~= #ctx.input then return 2 end
        local raw = raw_of(ctx)
        if is_raw_str_active(ctx) or is_link_raw(raw) or is_table_literal(ctx) then return 2 end
        if hotkeys.action(key, ctx) then return 2 end
        if #prefix + #ctx.input >= 3072 then return 2 end
        local pending = ctx:get_commit_text() .. d
        if #pending > 3072 then return 2 end
        local previous = env.previous
        previous[#previous + 1] = { prefix = prefix, raw = raw, kind = "digit", char = d }
        ctx:clear()
        ctx:set_property("nova_raw_str", "")
        ctx:set_property(PROPERTY, pending)
        env.previous = previous
        return 1
    end
    -- With no sentence in progress, let Rime handle standalone punctuation.
    if not punct_enabled or (prefix == "" and ctx.input == "") then return 2 end
    local mark = pending_mark(key, env, ctx, box_mode)
    if not mark or mark == "" or #prefix + #ctx.input >= 3072 then return 2 end
    if ctx.input == "" then
        local pending = prefix .. mark
        if #pending > 3072 then return 2 end
        local previous = env.previous
        previous[#previous + 1] = { prefix = prefix, raw = "", kind = "punct", char = mark }
        ctx:set_property(PROPERTY, pending)
        env.previous = previous
        return 1
    end
    local raw = raw_of(ctx)
    local pending = ctx:get_commit_text() .. mark
    if #pending > 3072 then return 2 end
    local previous = env.previous
    previous[#previous + 1] = { prefix = prefix, raw = raw, kind = "punct", char = mark }
    ctx:clear()
    if box_mode then ctx:set_property("nova_raw_str", "") end
    ctx:set_property(PROPERTY, pending)
    env.previous = previous
    return 1
end

return { init = init, fini = fini, func = func, is_block_focused = is_block_focused }
