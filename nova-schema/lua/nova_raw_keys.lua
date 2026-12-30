-- 全拼、别家双拼下按非字母键时，别让 Rime 把内部编码当原文上屏。两种情况：
--
-- 1. 打成邮箱或网址时（abc@、www.、http:），把输入换回打的字母（#4）。
--
-- 全拼的输入在 Rime 里是内部编码（abc 是 aabVcV，见 nova_quanpin.lua）。方案的 recognizer
-- 会把「输入 + 这个键」整段当邮箱、网址原样上屏，不换的话上屏的就是内部编码。
-- 这个处理器排在 recognizer 前面：换成 nova_qp_raw 加上这个键，直接收下这个键。
-- 输入里有了非字母，nova_quanpin 进入 passthrough，后面的键都由 recognizer 接着收。
--
-- 2. 没有候选时按标点（，。！、= 等），Rime 会把输入原样连同标点上屏，小鹤 will 上屏成 widl，
--    （nova-windows#9）。这里先上屏 nova_qp_raw、清空输入，再把这个键交给 punctuator 出标点。
--    回车、空格在 nova_tree_keys 处理；数字、' 没有候选时不上屏，不管。
--
-- 自然码不生效：nova_qp_raw 为空，输入本来就是打的字母。

local quanpin = require("nova_quanpin")

-- 3. 打邮箱、网址的用户名部分（nova-windows#40）：@ 之前的数字和 . _ 也要原样留下。
--    - 数字：词块面板没有这个编号的备选时（原来吞掉、什么都不做），由 nova_tree_keys 换成原样字母；
--      有编号时照常选备选（nihao2 选第 2 个）。
--    - . 和 _：首选就是打的这个英文词时（test、john），接在后面；首选是中文时照常出中文标点（a. 是「啊。」）。
--    换过之后输入是原样的字母串，nova_raw_str 记下换的那一刻的输入：输入还以它开头时，字母、数字和 - _ .
--    都接在后面，整段由下面的 seg 标成一段原样上屏（回车、空格），打 @ 以后归 recognizer 的 email。
local RAW_STR = "^[A-Za-z][-_.+0-9A-Za-z]*$"
local BACKSPACE = 0xff08

local function raw_mode(ctx)
    local prefix = ctx:get_property("nova_raw_str") or ""
    local input = ctx.input
    return prefix ~= "" and input:sub(1, #prefix) == prefix and input:match(RAW_STR) ~= nil
end

-- 用户打的字母：全拼、别家双拼在 nova_qp_raw，自然码与智能音形就是输入。不是纯字母时返回 nil。
local function typed_letters(ctx)
    local raw = (ctx:get_property("nova_qp_raw") or ""):gsub("'", "")
    if raw == "" and (ctx:get_option("zrm") or ctx:get_property("nova_layout_type") == "phonoshape") then
        raw = ctx.input
    end
    return raw:match("^%a+$")
end

local function enter_raw(ctx, text)
    ctx:set_property("nova_raw_str", text)
    ctx.input = text
end

local function typed_link(raw, ch)
    local typed = raw .. ch
    if ch == "@" then return raw:match("^%a[%a']*$") ~= nil end
    return typed:match("^www%.") or typed:match("^https?:") or typed:match("^ftp[.:]")
        or typed:match("^mailto:") or typed:match("^file:")
end

local function func(key, env)
    if key:release() or key:alt() or key:super() or key:ctrl() then return 2 end
    local ctx = env.engine.context
    if ctx.input == "" and (ctx:get_property("nova_raw_str") or "") ~= "" then ctx:set_property("nova_raw_str", "") end
    local code = key.keycode
    local is_ps = ctx:get_property("nova_layout_type") == "phonoshape"
    local ctx_mode = ctx:get_property("nova_ctx_mode") or "zh"
    local box_mode = ctx:get_property("nova_input_box") == "1"
    local has_pending = (ctx:get_property("nova_pending_prefix") or "") ~= ""
    -- 非组词态下记录空格/标点隔断标记与数字后置状态；英文散文/代码语境下输出半角标点而不污染中文句（如「我用 Figma。」）。
    if ctx.input == "" then
        local prev_after_dig = (ctx:get_property("nova_after_digit") or "") == "1"
        local prev_after_en = (ctx:get_property("nova_after_en") or "") == "1"
        local prev_en_spaced = (ctx:get_property("nova_en_spaced") or "") == "1"
        local prev_last_p = ctx:get_property("nova_last_punct") or ""
        if code >= 0x30 and code <= 0x39 then
            ctx:set_property("nova_after_digit", "1")
            ctx:set_property("nova_en_spaced", "1")
        elseif (code == 0x2e or code == 0x3a) and prev_after_dig then
            ctx:set_property("nova_en_spaced", "1")
        elseif code == 0x20 or code == 0x09 or code == 0x28 or code == 0x5b or code == 0x7b
           or code == 0x22 or code == 0x27 or code == 0x2f or code == 0x2d or code == 0x3a
           or code == 0x0d or code == 0xff0d or code == 0x2e or code == 0x3f or code == 0x21 then
            ctx:set_property("nova_en_spaced", "1")
            ctx:set_property("nova_after_digit", "")
        elseif not ((code >= 0x61 and code <= 0x7a) or (code >= 0x41 and code <= 0x5a)) then
            ctx:set_property("nova_after_digit", "")
        end
        if is_ps and not (box_mode and has_pending) and not ctx:get_option("ascii_mode") and not ctx:get_option("ascii_punct")
           and code >= 0x21 and code <= 0x7e
           and not ((code >= 0x61 and code <= 0x7a) or (code >= 0x41 and code <= 0x5a) or (code >= 0x30 and code <= 0x39)) then
            local pch = string.char(code)
            if pch == "/" and (prev_after_dig or prev_after_en or ctx_mode == "code" or prev_last_p == "*") then
                env.engine:commit_text("/")
                ctx:set_property("nova_en_spaced", "1")
                ctx:set_property("nova_last_punct", "/")
                if prev_after_dig then ctx:set_property("nova_after_digit", "1") end
                return 1
            elseif pch == "_" and (ctx_mode ~= "zh" or prev_after_en or prev_last_p == "-") then
                env.engine:commit_text("_")
                ctx:set_property("nova_en_spaced", "1")
                ctx:set_property("nova_last_punct", "_")
                return 1
            elseif pch == "\\" and (ctx_mode == "code" or prev_after_en or prev_last_p == ":") then
                env.engine:commit_text("\\")
                ctx:set_property("nova_ctx_mode", "code")
                ctx:set_property("nova_en_spaced", "1")
                ctx:set_property("nova_last_punct", "\\")
                return 1
            elseif pch == "*" and prev_last_p == "/" then
                env.engine:commit_text("*")
                ctx:set_property("nova_ctx_mode", "code")
                ctx:set_property("nova_en_spaced", "1")
                ctx:set_property("nova_last_punct", "*")
                return 1
            elseif ctx_mode == "code" then
                -- 代码/命令行态：若上一英文词由 Space 刚提交（未敲额外空格），在二元运算符与短参数前恢复被吞的空格。
                local need_sp = (not prev_en_spaced) and pch:match("^[=%-&|~]$") ~= nil
                ctx:set_property("nova_en_spaced", "1")
                ctx:set_property("nova_last_punct", pch)
                env.engine:commit_text(need_sp and (" " .. pch) or pch)
                return 1
            elseif ctx_mode == "en_prose" and pch:match("^[.,:;!?\"'()%-]$") then
                ctx:set_property("nova_last_punct", pch)
                env.engine:commit_text(pch)
                return 1
            else
                ctx:set_property("nova_last_punct", pch)
            end
        end
    end
    -- 退格删掉原样字母串（test1、test@）最后一个非字母、剩下全是字母时：全拼、别家双拼的输入要换回内部编码，
    -- 不然 nova_quanpin 还在 passthrough，test 被当成编码（出「特」），空格也上屏不了。清掉这一句、
    -- 按原样重新打这几个字母，和直接打一样。自然码的输入本来就是打的字母，不用管。
    if code == BACKSPACE and not ctx:get_option("zrm") and ctx:get_property("nova_layout_type") ~= "phonoshape"
       and not ctx:get_option("ascii_mode")
       and (ctx:get_property("nova_cursor") or "") == "" and ctx.input:match("[^%a]") then
        local rest = ctx.input:sub(1, -2)
        if rest:match("^[a-z]+$") then
            require("nova_tree_keys").clear_clause(ctx)
            for c in rest:gmatch(".") do env.engine:process_key(KeyEvent(c)) end
            return 1
        end
    end
    if code < 0x21 or code > 0x7e then return 2 end
    if ctx.input == "" or ctx:get_option("ascii_mode") then return 2 end
    local ch = string.char(code)
    if raw_mode(ctx) then
        if ch:match("[-_.+0-9A-Za-z]") then
            ctx.input = ctx.input .. ch
            return 1
        end
        if not box_mode and is_ps and ctx_mode == "code" and not ctx:get_option("ascii_punct")
           and ch:match("^[%[%]%(%){};,=&|!><*/?:\"'~`^%%\\]$") then
            ctx:commit()
            env.engine:commit_text(ch)
            ctx:set_property("nova_en_spaced", "1")
            return 1
        end
        return 2
    end
    if (code >= 0x61 and code <= 0x7a) or (code >= 0x41 and code <= 0x5a) then return 2 end
    -- 光标在输入中间时不管（输入框形态下聚焦词块也放行）。
    if (ctx:get_property("nova_cursor") or "") ~= ""
       or (box_mode and (tonumber(ctx:get_property("nova_ps_focus") or "") or 0) > 0) then return 2 end
    -- 0 不是选备选的编号（1～9 才是），原来输入中按 0 什么都不做：和没有编号的数字一样原样接上。
    -- 输入框模式下数字由 nova_pending_punctuation 留框暂存，不在这里抢走 0。
    if not box_mode and ch == "0" and ctx.input:match("^%a+$") then
        local typed = typed_letters(ctx)
        if typed then
            enter_raw(ctx, typed .. ch)
            return 1
        end
    end
    if (ch == "." or ch == "_") and ctx.input:match("^%a+$") then
        local typed = typed_letters(ctx)
        local seg = ctx.composition:back()
        local top = typed and seg and seg.start == 0 and seg.menu:prepare(1) > 0 and seg.menu:get_candidate_at(0)
        local top_clean = top and top.text:gsub("^%s+", "") or ""
        local camel_or_code = typed and ((typed:find("%u") and typed:find("%l")) or (is_ps and ctx_mode == "code"))
        if typed and ((top and top._end == #ctx.input and top_clean == typed) or camel_or_code) then
            enter_raw(ctx, typed .. ch)
            return 1
        end
    end
    -- Windows 盘符（C:\Users\...）：单大写字母接 : 转原样输出并切入 code 态，避免冒号与反斜杠变全角。
    if not box_mode and is_ps and not ctx:get_option("ascii_punct") and ch == ":" and ctx.input:match("^[A-Z]$") then
        ctx:commit()
        env.engine:commit_text(":")
        ctx:set_property("nova_last_punct", ":")
        ctx:set_property("nova_en_spaced", "1")
        return 1
    end
    -- 英文散文/代码语境下组词末尾按标点：先提交当前英文词（或带空格英文词），再原样输出半角 ASCII 标点。
    if not box_mode and is_ps and not ctx:get_option("ascii_punct") and ctx.input:match("^[A-Za-z'][A-Za-z0-9'.-]*$")
       and (ctx_mode == "code" or (ctx_mode == "en_prose" and ch:match("^[.,:;!?\"'()%-]$"))
            or (ch == "/" and (ctx:get_property("nova_after_digit") or "") == "1")) then
        -- 保留英文散文撇号缩略词（let's / don't）；code 态单引号作为字符串闭合引号直接提交输出 ASCII。
        if ch ~= "'" or ctx_mode == "code" then
            local seg = ctx.composition:back()
            local top = seg and seg.start == 0 and seg.menu:prepare(1) > 0 and seg.menu:get_candidate_at(0)
            local top_txt = top and top.text or ""
            if top_txt ~= "" and not top_txt:find("[\228-\233]") then
                ctx:commit()
                env.engine:commit_text(ch)
                ctx:set_property("nova_last_punct", ch)
                if ctx_mode == "code" or ch == "/" then ctx:set_property("nova_en_spaced", "1") end
                return 1
            end
        end
    end
    local raw = ctx:get_property("nova_qp_raw") or ""
    if raw == "" or not ctx.input:match("^%a+$") then return 2 end
    if typed_link(raw, ch) then
        ctx.input = raw:gsub("'", "") .. ch
        return 1
    end
    if raw == ctx.input or (code >= 0x30 and code <= 0x39) or ch == "'" then return 2 end
    -- 用 ; 的双拼方案（微软、搜狗的 ing，见插件 manifest 的 semicolon），; 是韵母键，归 nova_quanpin。
    if ch == ";" and quanpin.uses_semicolon(ctx) then return 2 end
    local seg = ctx.composition:back()
    if not seg or seg.menu:prepare(1) > 0 then return 2 end
    env.engine:commit_text(raw)
    ctx:clear()
    return 2
end

-- Segmentor：原样字母串（见上面 3）整段一段，不进拼音；没有候选，回车、空格上屏原样的字母。
-- 由 nova_table.seg 在不是形码时调用（matcher 前面唯一的 Lua segmentor）。
local function seg(segmentation, env)
    local ctx = env.engine.context
    if segmentation:get_current_start_position() ~= 0 or not raw_mode(ctx) then return true end
    local s = Segment(0, #segmentation.input)
    s.tags = Set { "nova_raw_str" }
    segmentation:add_segment(s)
    return false
end

return { func = func, seg = seg, enter_raw = enter_raw, typed_letters = typed_letters }
