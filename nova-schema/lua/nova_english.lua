-- nova_english -- 中英混输。排在 nova_lm_filter 后面，这时树（nova_tree）和首选都已经定了。
-- 判断方法和词库来自 nova-windows#11（bayard 的调优包）；词库是 rime-ice 的英文词库，见 en_dicts/。
--
-- 全拼：只看打的字母能不能切成完整的拼音音节（不算简拼、纠错、模糊音），不看中文解得怎样：
-- 全拼会把任何字母串硬凑成中文（because 凑成「个 彩色」），解码结果不可靠。
--   1. 整串是英文词、切不成音节（wifi、because、python）：英文当首选。
--   2. 整串还在打一个英文词（pyth 是 python 的前缀、或者一串根本不是拼音的字母）：原样字母当首选。
--      开头就是完整音节的（zhegeprom）交给第 3 条。
--   3. 一句中文里夹英文词（zhegeprompthenhao）：英文词原样，其余每段中文单独查一次，拼成首选。
--      这条首选不经过 GPT-2 整句模型，只在整串切不成音节时才出。
--   4. 切得成音节、但首选在一个英文词的位置上是拼凑的（今天的 么 额 听 取消了）：首选不动，带英文的写法排第 2。
--   第 2、3 条里只是英文词前缀的那段，如果是完整音节加一个没打完的音节（beij、laidaolepar 的 par），
--   当作还在打中文，不然首选会来回跳。整个英文词（bank、paris）照样出：
--   词库里约 7% 的词（bank、basic、again）就是这个样子，挡掉就打不出来了。代价是打 laidao 的路上
--   打到 laid 时首选会先变成英文。
--      句末那段只是词头（hoo 是 hood 的开头）、又正好能纠成一个常用音节（hao）时，中文排第 1，带英文的写法排第 2
--      （henhoo 出「很好」、「很hoo」）；接着打成整个英文词，英文照旧排第 1。
--   4. 整串是英文词、也切得成音节（make、you）：中文照旧当首选，英文排第 2 位。
--      例外：中文首选里没有一个多字词、全是单字凑的（meeting 是「么额挺」、time 是「提么」），英文当首选。
-- 双拼（自然码、小鹤、微软、搜狗及双拼插件）：
--   1. 整串命中英文词库、且按当前双拼表切不成完整合法双拼（奇数长度或含非法双拼对，如小鹤下的
--      hello / python / docker / github / ok / go）：英文直接当首选，中文留作备选 1。
--      例外：若启用了双拼简拼混输且末尾单键正作为简拼声母参与整句（nova_qp_tail == ctx.input），不抢首位，改挂树备选。
--   2. 整串命中英文词库、且本身也是合法双拼（如 make / time / demo）：中文照旧当首选，
--      英文经 nova_tree_alts 挂进树状面板备选列（无需翻页即可选），同时在普通候选列表排第 2 位。
--
-- 首选是英文时，整串显示成一个块，空格上屏；中文首选留作这一块的备选（数字键选）。
-- 只管从头开始的整串：输入里有用户选过的块时不出英文。大写开头的输入由 recognizer 整串留成英文，走不到这里。
--   句子里夹英文词（woysgithub → 我用github）：只在按两键切到某一对不成音节时才认，见 shuangpin_mixed；
--   末尾只打了一半的英文词满 5 个字母起也认（woyspytho → 我用pytho），改错键的写法留作备选；
--   切得通的首选照旧中文，带英文的写法排第 2（vegenature：这个拿土热、这个nature），见 doubtful_english。
-- 上屏的是用户打的字母，不按词库改大小写。
-- 开关 english（设置里的「中英混输」），默认关。

local quanpin = require("nova_quanpin")
local tree_alts = require("nova_tree_alts")

-- 用户目录里的同名文件优先。en_custom.dict.yaml 不随安装包带，用户自己加词用。
local DICTS = { "en_dicts/en.dict.yaml", "en_dicts/en_ext.dict.yaml", "en_dicts/en_custom.dict.yaml" }

-- 两个字母的只认这些：词库里其余两字母词（my、do、by）大多也是常用的简拼。
local SHORT = {
    ok = true, ai = true, ui = true, ux = true, os = true, io = true, db = true, js = true, ts = true,
    py = true, go = true, ci = true, cd = true, pr = true, mr = true, id = true, ip = true, vm = true,
    ml = true, dl = true, cv = true, qa = true, vs = true, ws = true, uv = true, tv = true, pc = true,
}

local base_words, base_prefixes
local words     -- 小写词 -> true；一个词库都读不到时是 false
local prefixes  -- 三个字母以上的词的前缀（两个字母起）
local lower_seen = {}       -- en.dict.yaml 里存在全小写普通词条的词（避免把 apple/may/python 等普通词误大写）
local base_proper = {}      -- en.dict.yaml 中的混合大小写 / 全大写缩写
local ext_proper = {}       -- en_ext.dict.yaml 中的科技品牌 / 缩写规范大小写
local base_custom_proper = {} -- en_custom.dict.yaml 中的用户自定义专有名词大小写
local custom_proper = {}    -- en_custom.dict.yaml + lang: en 插件 words.tsv 合并后的最高优规范大小写
local max_len = 0
local en_plugin_stamp = nil

-- 常见中英混输品牌（虽在英文词典含普通小写词条，在中文句混输语境中默认按品牌规范大小写；en_prose/code 态不改）。
local BRAND_TITLE_ALLOW = {
    app = "App", android = "Android", obsidian = "Obsidian", notion = "Notion",
    lightning = "Lightning", teams = "Teams", apple = "Apple",
}

local function add_word(w, dst_words, dst_prefixes)
    if #w >= 3 or SHORT[w] then
        dst_words[w] = true
        if #w > max_len then max_len = #w end
        if #w >= 3 then
            for i = 2, #w - 1 do dst_prefixes[w:sub(1, i)] = true end
        end
    end
end

local function record_proper(disp, low, source_kind, dst_custom)
    if not disp or disp == "" or disp:find("%s") then return end
    if disp:lower() ~= low then return end
    if disp == low then
        if source_kind == "base" then lower_seen[low] = true end
        return
    end
    if source_kind == "custom" then
        (dst_custom or base_custom_proper)[low] = disp
        return
    end
    local is_all_caps = disp:match("^[A-Z]+$") ~= nil
    local is_title = disp:match("^[A-Z][a-z]+$") ~= nil
    local is_mixed = (not is_all_caps) and (not is_title) and disp:find("%u") ~= nil
    if source_kind == "ext" then
        if is_mixed or (is_all_caps and #low >= 3) or (is_title and #low >= 4 and not lower_seen[low]) then
            ext_proper[low] = ext_proper[low] or disp
        end
    elseif source_kind == "base" then
        if is_mixed or (is_all_caps and #low >= 3) then
            base_proper[low] = base_proper[low] or disp
        end
    end
end

-- 词库驱动的英文专有名词/缩写规范化（仅智能音形生效，code 态、raw_mode、CLI 关键字与用户主动敲大写时不介入）。
local CODE_KEYWORDS
local function canon_en_word(ctx, w, ctx_mode, in_mixed)
    if not w or w == "" or w ~= w:lower() then return w end
    if ctx and ctx.get_property and ctx:get_property("nova_ps_en_case") == "0" then return w end
    if ctx_mode == "code" or (CODE_KEYWORDS and CODE_KEYWORDS[w]) then return w end
    if custom_proper[w] then return custom_proper[w] end
    local c = ext_proper[w] or (not lower_seen[w] and base_proper[w] or nil)
    if c then
        if ctx_mode == "en_prose" and c:match("^[A-Z][a-z]+$") then return w end
        return c
    end
    if (in_mixed or ctx_mode == "zh") and BRAND_TITLE_ALLOW[w] then
        return BRAND_TITLE_ALLOW[w]
    end
    return w
end

local function is_en_dict_plugin(dir)
    local f = io.open(dir .. "manifest.yaml", "rb")
    if not f then return false end
    local text = f:read("a") or ""
    f:close()
    for line in text:gsub("\r", ""):gmatch("[^\n]+") do
        local v = line:match("^lang:%s*['\"]?([%w_-]+)['\"]?")
        if v then return v == "en" end
    end
    return false
end

local function sync_plugin_en_dicts(ctx)
    if not words or not base_words then return end
    local dirs = ctx and ctx.get_property and (ctx:get_property("nova_dicts") or "") or ""
    local gen = ctx and ctx.get_property and (ctx:get_property("nova_plugins_gen") or "") or ""
    local stamp = gen .. "\n" .. dirs
    if stamp == en_plugin_stamp then return end
    en_plugin_stamp = stamp
    words, prefixes, custom_proper = {}, {}, {}
    for k, v in pairs(base_words) do words[k] = v end
    for k, v in pairs(base_prefixes) do prefixes[k] = v end
    for k, v in pairs(base_custom_proper) do custom_proper[k] = v end
    if dirs == "" then return end
    for dir in dirs:gmatch("[^\r\n]+") do
        if dir ~= "" then
            local path = dir:match("[/\\]$") and dir or (dir .. "/")
            if is_en_dict_plugin(path) then
                local f = io.open(path .. "words.tsv", "rb")
                if f then
                    for raw in (f:read("a") or ""):gsub("\r", ""):gmatch("[^\n]+") do
                        if raw ~= "" and raw:sub(1, 1) ~= "#" then
                            local w = raw:match("^([^\t]+)")
                            if w and w:match("^[A-Za-z][A-Za-z0-9'.-]*$") then
                                local low = w:lower()
                                add_word(low, words, prefixes)
                                record_proper(w, low, "custom", custom_proper)
                            end
                        end
                    end
                    f:close()
                end
            end
        end
    end
end

local function find_file(name)
    for _, dir in ipairs({ rime_api.get_user_data_dir(), rime_api.get_shared_data_dir() }) do
        local path = dir .. "/" .. name
        local f = io.open(path, "r")
        if f then f:close() return path end
    end
end

-- 标准的 Rime 词库：`---` 到 `...` 是文件头，后面每行 `词\t码`，码就是小写的词。
local function load_dict(path, source_kind)
    local body = false
    for line in io.lines(path) do
        if not body then
            body = line:match("^%.%.%.%s*$") ~= nil
        elseif line ~= "" and line:sub(1, 1) ~= "#" then
            local col1, col2 = line:match("^([^\t]+)\t([^\t]+)")
            local disp = (col1 or line):match("^%s*(.-)%s*$")
            local code = (col2 or col1 or line):match("^%s*(.-)%s*$")
            if code and code:match("^%a+$") then
                local w = code:lower()
                if #w >= 3 or SHORT[w] then
                    words[w] = true
                    if #w > max_len then max_len = #w end
                    if #w >= 3 then
                        for i = 2, #w - 1 do prefixes[w:sub(1, i)] = true end
                    end
                end
                record_proper(disp, w, source_kind)
            elseif disp and disp:match("^[A-Za-z][A-Za-z0-9-]*$") and disp:find("-", 1, true) and disp:find("%u") then
                -- 带连字符专有词（如 USB-C）：记入规范大小写表供连字符组合还原。
                local low = disp:lower()
                if source_kind == "custom" then base_custom_proper[low] = disp
                else ext_proper[low] = ext_proper[low] or disp end
            end
        end
    end
end

local function load_words()
    if words ~= nil then return end
    words, prefixes = {}, {}
    lower_seen, base_proper, ext_proper, base_custom_proper, custom_proper = {}, {}, {}, {}, {}
    local loaded = false
    local kinds = { "base", "ext", "custom" }
    for idx, name in ipairs(DICTS) do
        local path = find_file(name)
        if path then
            load_dict(path, kinds[idx] or "ext")
            loaded = true
        end
    end
    if not loaded then
        log.error("nova_english: en_dicts/*.dict.yaml not found")
        words = false
    else
        base_words, base_prefixes = {}, {}
        for k, v in pairs(words) do base_words[k] = v end
        for k, v in pairs(prefixes) do base_prefixes[k] = v end
        for k, v in pairs(base_custom_proper) do custom_proper[k] = v end
    end
end

-- 用户打的字母。全拼和别家双拼在引擎里已经换成了自然码，原样的字母在 nova_qp_raw。
-- 自然码平时没有 nova_qp_raw；打开双拼简拼（sp_abbrev）时也经过 nova_quanpin，有就用它（末尾的 l 在引擎里是 lV）。
local function typed(ctx)
    if ctx:get_property("nova_layout_type") == "phonoshape" then return ctx.input end
    local raw = ctx:get_property("nova_qp_raw") or ""
    if ctx:get_option("zrm") and raw == "" then return ctx.input end
    return raw
end

-- 树里有没有用户选过的块（标记首字符 1）。
local function chosen_in(tree)
    for line in tree:gmatch("[^\n]+") do
        if line:sub(1, 1) == "1" then return true end
    end
    return false
end

local function line_count(tree)
    local n = 0
    for _ in tree:gmatch("[^\n]+") do n = n + 1 end
    return n
end

-- nova_quanpin 切出的单元：kind s 是完整音节（syl 不为空是纠错或模糊音），j 简拼，p 没打完的音节，g 乱码字母。
local function is_clean(u)
    return u.kind == "s" and u.syl == nil
end

local function all_clean(units, from, to)
    if from > to then return false end
    for i = from, to do
        if not is_clean(units[i]) then return false end
    end
    return true
end

-- from 到 to 前面都是完整音节，只有最后一个是没打完的音节或声母：还在打中文（beij、par）。
local function typing_chinese(units, from, to)
    local last = units[to]
    return to > from and (last.kind == "p" or last.kind == "j") and all_clean(units, from, to - 1)
end

-- 一段自然码查一次 script_translator，取第一条候选。
local function translate(env, code)
    local seg = Segment(0, #code)
    seg.tags = Set { "abc" }
    local tr = env.translator:query(code, seg)
    if tr then
        for cand in tr:iter() do
            if cand.text ~= "" and cand._end == #code then return cand.text end
            break
        end
    end
    return nil
end

-- 查询一段自然码的所有候选（用于焦点块展开备选，最多 limit 条）。
local function query_alts(env, code, skip_text, limit)
    local alts, seen = {}, {}
    if skip_text and skip_text ~= "" then seen[skip_text] = true end
    local seg = Segment(0, #code)
    seg.tags = Set { "abc" }
    local tr = env.translator:query(code, seg)
    if not tr then return alts end
    for cand in tr:iter() do
        if cand._end == #code and cand.text ~= "" and not seen[cand.text] then
            seen[cand.text] = true
            alts[#alts + 1] = cand.text
            if #alts >= limit then break end
        end
    end
    return alts
end

-- 解析上游 nova_tree 的词块，供中英混输复用中文段已分好的词块与备选。
local function parse_upstream_tree(tree)
    local blocks = {}
    for line in (tree or ""):gmatch("[^\n]+") do
        local fields = {}
        for value in line:gmatch("[^\t]+") do fields[#fields + 1] = value end
        local from, to = tonumber(fields[2]), tonumber(fields[3])
        if from and to and fields[5] then
            local text = fields[5]:match("^([^\31]*)") or ""
            blocks[#blocks + 1] = { from = from, to = to, text = text, line = line }
        end
    end
    return blocks
end

-- 上游词块恰好完整覆盖 [c0, c1] 时直接复用（保留 GPT-2 选词、概览/焦点备选与词块边界）。
local function upstream_slice(upstream, c0, c1)
    local slice, cur = {}, c0
    for _, b in ipairs(upstream) do
        if b.from >= c0 and b.to <= c1 then
            if b.from ~= cur then return nil end
            slice[#slice + 1] = b
            cur = b.to
        end
    end
    if cur == c1 and #slice > 0 then return slice end
    return nil
end

-- 上游词块跨界无法直接复用时，按词库贪心把中文段切成词块（每块保留准确自然码范围，
-- 支持 Tab 聚焦、数字改字与 [ / ] 伸缩分词）。
local function segment_chinese(env, cn_units)
    local blocks, i, n = {}, 1, #cn_units
    -- 双拼：词库里的整词要和整段翻译对得上（好 我们 不切成 豪沃 门）；字数对不上音节数时不比。全拼照旧。
    local all = {}
    for k = 1, n do all[k] = cn_units[k].code end
    local whole = not env.engine.context:get_option("quanpin") and translate(env, table.concat(all)) or nil
    if whole and utf8.len(whole) ~= n then whole = nil end
    local function same(from, to, text)
        if not whole then return true end
        return whole:sub(utf8.offset(whole, from), utf8.offset(whole, to + 1) - 1) == text
    end
    while i <= n do
        local best_j, best_text
        -- 优先找最长非 sentence 词条（词库整词，最多 4 个音节）。
        for j = math.min(n, i + 3), i, -1 do
            local sub = {}
            for k = i, j do sub[#sub + 1] = cn_units[k].code end
            local sub_code = table.concat(sub)
            local seg = Segment(0, #sub_code)
            seg.tags = Set { "abc" }
            local tr = env.translator:query(sub_code, seg)
            if tr then
                for cand in tr:iter() do
                    if cand._end == #sub_code and cand.text ~= "" then
                        if j == i and whole then
                            best_j, best_text = j, whole:sub(utf8.offset(whole, i), utf8.offset(whole, i + 1) - 1)
                        elseif j == i or (cand.type ~= "sentence" and same(i, j, cand.text)) then
                            best_j, best_text = j, cand.text
                        end
                    end
                    break
                end
            end
            if best_j then break end
        end
        if not best_j then
            -- 兜底：整段剩余一次翻译成一个块
            local sub = {}
            for k = i, n do sub[#sub + 1] = cn_units[k].code end
            local sub_code = table.concat(sub)
            local text = translate(env, sub_code) or (cn_units[i].tail and sub_code)
            if not text then return nil end
            blocks[#blocks + 1] = { c0 = cn_units[i].c0, c1 = cn_units[n].c1, code = sub_code, text = text }
            break
        end
        local sub = {}
        for k = i, best_j do sub[#sub + 1] = cn_units[k].code end
        blocks[#blocks + 1] = { c0 = cn_units[i].c0, c1 = cn_units[best_j].c1,
                                code = table.concat(sub), text = best_text }
        i = best_j + 1
    end
    return blocks
end

-- 同上，用户选过的字照留，其余的在它们之间各自切。
local function segment_pinned(env, cn_units, pins)
    local blocks, run, i = {}, {}, 1
    local function flush()
        if #run == 0 then return true end
        local segs = segment_chinese(env, run)
        if not segs then return false end
        for _, b in ipairs(segs) do blocks[#blocks + 1] = b end
        run = {}
        return true
    end
    while i <= #cn_units do
        local hit, last
        for _, pin in ipairs(pins) do
            if pin.from == cn_units[i].c0 then
                for j = i, #cn_units do
                    if cn_units[j].c1 == pin.to then hit, last = pin, j end
                end
            end
        end
        if hit then
            if not flush() then return nil end
            local sub = {}
            for k = i, last do sub[#sub + 1] = cn_units[k].code end
            blocks[#blocks + 1] = { c0 = hit.from, c1 = hit.to, code = table.concat(sub), text = hit.text, chosen = true }
            i = last + 1
        else
            run[#run + 1] = cn_units[i]
            i = i + 1
        end
    end
    if not flush() then return nil end
    return blocks
end

-- 打错一个键、能纠成常用音节的单元（hoo → hao）。音节在语料里的占比不到千分之一的不算常用。
local COMMON_SYLLABLE = math.log(0.001)
local function common_fix(u)
    if u.kind ~= "s" or not u.syl then return false end
    local freq = quanpin._load().lu[u.syl]
    return freq ~= nil and freq >= COMMON_SYLLABLE
end

-- 中文夹英文：从左到右，每个位置找最长的、切不成音节的英文词（最后一段可以是英文词的前缀），
-- 找不到就把这个单元算作中文。中文和英文都有时返回分段列表，否则返回 nil。
-- prefer_fix：句末只是词头、又能纠成常用音节的那个单元算中文；state.demoted 记下有没有这样的单元。
local function build_mixed(env, raw, units, prefer_fix, state)
    if #units < 2 then return nil end
    local spans, r, c = {}, 0, 0
    for i, u in ipairs(units) do
        spans[i] = { r0 = r, r1 = r + #u.raw, c0 = c, c1 = c + #u.code, code = u.code }
        r = r + #u.raw
        c = c + #u.code
    end

    local function dict_match(from)
        local r0 = spans[from].r0
        for to = #units, from, -1 do
            local r1 = spans[to].r1
            local len = r1 - r0
            if len >= 2 and len <= max_len then
                local sub = raw:sub(r0 + 1, r1)
                local hit = words[sub]
                if not hit and to == #units and len >= 3 and prefixes[sub] and not typing_chinese(units, from, to) then
                    hit = true
                    if prefer_fix and from == to and from > 1 and common_fix(units[from]) then
                        hit, state.demoted = false, true
                    end
                end
                if hit and not all_clean(units, from, to) then return to, sub end
            end
        end
    end

    -- 单元 i 是完整音节，它的前半段也是一个完整音节，剩下的字母连着后面的单元是英文词（至少 4 个字母）。
    -- 返回最长的：前半段的自然码、英文词、英文词止的单元。
    local function split_match(i)
        local u, best = units[i], nil
        for k = 1, #u.raw - 1 do
            local okp, pre = pcall(quanpin._tokenize, u.raw:sub(1, k), "", false, "quanpin")
            if okp and pre and #pre == 1 and is_clean(pre[1]) then
                local r0 = spans[i].r0 + k
                for to = #units, i + 1, -1 do
                    local len = spans[to].r1 - r0
                    if len >= 4 and len <= max_len and (not best or len > #best.word) then
                        local sub = raw:sub(r0 + 1, spans[to].r1)
                        if words[sub] and not all_clean(units, i + 1, to) then
                            best = { code = pre[1].code, word = sub, to = to, r0 = r0 }
                            break
                        end
                    end
                end
            end
        end
        return best
    end

    local function append_cn(parts, sp, override_code, override_r1)
        local last = parts[#parts]
        local cn_unit = { c0 = sp.c0, c1 = sp.c1, code = override_code or sp.code }
        if last and last.cn_units then
            last.cn_units[#last.cn_units + 1] = cn_unit
            last.c1 = sp.c1
            last.r1 = override_r1 or sp.r1
            last.code = last.code .. cn_unit.code
        else
            parts[#parts + 1] = { c0 = sp.c0, c1 = sp.c1, r0 = sp.r0, r1 = override_r1 or sp.r1,
                                  code = cn_unit.code, cn_units = { cn_unit } }
        end
    end

    local parts, has_en, has_cn, i = {}, false, false, 1
    while i <= #units do
        local to, word = dict_match(i)
        local en_from, en_r0 = i, nil
        -- le 和后面的 t 碰巧拼成 let（laidaoletokyo）：下一个单元起有更长的英文词时，这个单元留给中文。
        if to and is_clean(units[i]) and i < #units then
            local _, next_word = dict_match(i + 1)
            if next_word and #next_word > #word then to = nil end
        end
        -- 英文词从一个完整音节的中间开始（wodeiphone 切成 wo dei phone，iphone 的 i 被 dei 吃了）：
        -- 前半段（de）当中文，后面的英文词比从下一个单元起找到的更长时才这样断。
        if is_clean(units[i]) and i < #units then
            local s = split_match(i)
            local _, next_word = dict_match(i + 1)
            if s and (not next_word or #s.word > #next_word) and (not to or #s.word > #word) then
                append_cn(parts, spans[i], s.code, s.r0)
                has_cn, to, word, en_from, en_r0 = true, s.to, s.word, i + 1, s.r0
            end
        end
        -- 词库里没有的英文（变量名、生词）：从切不成音节的单元起，连着的切不成音节的单元算一个英文词，
        -- 中间夹的一两个字母的音节也算进去（qwerty 里的 er）。
        if not to and not is_clean(units[i]) then
            local j, bad, odd, corrected, total = i, 0, 0, 0, 0
            while j <= #units do
                local u = units[j]
                if not is_clean(u) then
                    total = total + 1
                    if u.kind == "s" then corrected = corrected + 1
                    else bad = bad + 1 end
                    if u.kind == "g" or u.kind == "p" then odd = odd + 1 end
                    j = j + 1
                elseif #u.raw <= 2 and j < #units and not is_clean(units[j + 1]) then
                    total = total + 1
                    j = j + 1
                else
                    break
                end
            end
            j = j - 1
            -- 纠错/模糊音已经是中文音节，不能单独作为 OOV 的证据。变量名里也可能有纠错
            -- 单元（vllm 的 vl）；至少还有两个未解出的单元时才把它算进英文。
            local foreign = odd >= 1 or bad >= 4 or (corrected > 0 and bad >= 2)
            if spans[j].r1 - spans[i].r0 >= 4 and foreign and bad * 2 >= total
                and (corrected == 0 or bad >= 2) then
                to, word = j, raw:sub(spans[i].r0 + 1, spans[j].r1)
            end
        end
        -- 英文词后面只剩一个切不成音节的字母（qwert + y、复数的 s）：一起算进英文。
        if to and to + 1 == #units and not is_clean(units[#units]) and #units[#units].raw == 1 then
            to, word = #units, word .. units[#units].raw
        end
        if to then
            parts[#parts + 1] = { en = word, c0 = spans[en_from].c0, c1 = spans[to].c1,
                                  r0 = en_r0 or spans[en_from].r0, r1 = spans[to].r1 }
            has_en, i = true, to + 1
        else
            append_cn(parts, spans[i])
            has_cn, i = true, i + 1
        end
    end
    if not has_en or not has_cn then return nil end

    for _, p in ipairs(parts) do
        if not p.en then
            local text = translate(env, p.code)
            if not text then return nil end
            p.text = text
        end
    end
    return parts
end

-- 这段自然码在词库里有没有一个整词（马克、我们）：script_translator 覆盖整段的第一条候选
-- 不是拼出来的句子（type sentence）就算有。
local function is_lexicon_word(env, code)
    local seg = Segment(0, #code)
    seg.tags = Set { "abc" }
    local tr = env.translator:query(code, seg)
    if not tr then return false end
    for cand in tr:iter() do
        if cand._end == #code then return cand.type ~= "sentence" end
    end
    return false
end

-- 整串切得成音节、句中夹着英文词（mingtiankaimeeting）：连着的几个音节的字母是英文词
-- （至少 2 个音节、5 个字母，me e ting），这几个音节在词库里不是一个整词、里面和跨边的地方
-- 也没有多音节的词时，换成英文，前后的中文各查一次。取最长的一段。
local function codes(units, i, j)
    local t = {}
    for k = i, j do t[#t + 1] = units[k].code end
    return table.concat(t)
end

-- a..b 这段里或者跨着它的边有没有一个多音节的整词：的女儿（de nv er 是 denver）、
-- 客户满意（hu man 是 human）。有就是中文。只看 4 个音节以内的词。
local function overlaps_word(env, units, a, b)
    for i = math.max(1, a - 3), b do
        for j = math.max(i + 1, a), math.min(#units, i + 3) do
            if not (i == a and j == b) and is_lexicon_word(env, codes(units, i, j)) then return true end
        end
    end
    return false
end

local function lexicon_run(env, units)
    local found = {}
    for a = 1, #units - 1 do
        local raw = units[a].raw
        for b = a + 1, #units do
            raw = raw .. units[b].raw
            if #raw > max_len then break end
            if #raw >= 5 and words[raw] and not (a == 1 and b == #units) then
                found[#found + 1] = { a = a, b = b, raw = raw }
            end
        end
    end
    table.sort(found, function(x, y) return #x.raw > #y.raw end)
    local best
    for _, f in ipairs(found) do
        if not is_lexicon_word(env, codes(units, f.a, f.b)) and not overlaps_word(env, units, f.a, f.b) then
            best = f
            break
        end
    end
    if not best then return nil end
    local offsets, offsets_r, c, r = {}, {}, 0, 0
    for i, u in ipairs(units) do
        offsets[i], offsets_r[i] = c, r
        c = c + #u.code
        r = r + #u.raw
    end
    offsets[#units + 1], offsets_r[#units + 1] = c, r

    local parts = {}
    if best.a > 1 then
        local cn_units, sub = {}, {}
        for i = 1, best.a - 1 do
            cn_units[#cn_units + 1] = { c0 = offsets[i], c1 = offsets[i + 1], code = units[i].code }
            sub[#sub + 1] = units[i].code
        end
        local sub_code = table.concat(sub)
        local t = translate(env, sub_code)
        if not t then return nil end
        parts[#parts + 1] = { c0 = offsets[1], c1 = offsets[best.a], r0 = offsets_r[1], r1 = offsets_r[best.a],
                              code = sub_code, cn_units = cn_units, text = t }
    end
    parts[#parts + 1] = { en = best.raw, c0 = offsets[best.a], c1 = offsets[best.b + 1],
                          r0 = offsets_r[best.a], r1 = offsets_r[best.b + 1] }
    if best.b < #units then
        local cn_units, sub = {}, {}
        for i = best.b + 1, #units do
            cn_units[#cn_units + 1] = { c0 = offsets[i], c1 = offsets[i + 1], code = units[i].code }
            sub[#sub + 1] = units[i].code
        end
        local sub_code = table.concat(sub)
        local t = translate(env, sub_code)
        if not t then return nil end
        parts[#parts + 1] = { c0 = offsets[best.b + 1], c1 = offsets[#units + 1],
                              r0 = offsets_r[best.b + 1], r1 = offsets_r[#units + 1],
                              code = sub_code, cn_units = cn_units, text = t }
    end
    return parts
end

local function parts_text(parts)
    local t = {}
    for _, p in ipairs(parts) do t[#t + 1] = p.en or p.text end
    return table.concat(t)
end

local doubtful_english, quanpin_bounds, qp_tokenize_for_ps

local function separated_mixed(env, word, tree, units, sep)
    -- 分隔符只占原始按键，不占编码。先按用户指定的边界切分，再复用原混输判断；
    -- 不能先删分隔符再切，否则 ba'nova 会被切成 ban 开头。
    local code = env.engine.context.input
    if code:gsub("V", ""):find("%u") then return nil end
    local cut
    for i, u in ipairs(units) do
        if u.kind == "d" then cut = i; break end
    end
    if not cut or not all_clean(units, 1, cut - 1) then return nil end
    local boundary = #codes(units, 1, cut - 1)
    -- 逐键全拼会把 nova 的后半段暂存成 t 尾块。仅当尾块完全位于
    -- 分隔符之后，且下方能验证完整英文、中文两端和编码坐标时才替换。
    for line in tree:gmatch("[^\n]+") do
        local flags = line:match("^[^\t]+")
        if flags:find("x") then return nil end
        if flags:find("t") then
            local start, stop = line:match("^[^\t]+\t(%d+)\t(%d+)\t")
            if not start or tonumber(start) < boundary or tonumber(stop) ~= #code then return nil end
        end
    end
    table.remove(units, cut)
    local joined = word:sub(1, sep - 1) .. word:sub(sep + 1)
    local ok, parts = pcall(build_mixed, env, joined, units)
    -- 仅接受从分隔点开始的完整词。普通拼音分隔、半截英文、未知词都维持原样。
    if not ok or not parts or #parts > 3 then return nil end
    local english, right = parts[2], parts[3]
    if not english or english.c0 ~= boundary or not english.en or #english.en < 4
        or not words[english.en] or (right and right.en) then return nil end

    -- 逐键切分会冻结前面的音节。英文内部的编码长度可能和整串重切不同，
    -- 例如 zhege'nova... 中的 nova 占 4 或 6 键。只在两端中文及实际边界
    -- 都一致时对齐显示位置，不把重切的编码写回输入。
    if codes(units, 1, #units) ~= code then
        local stop = #code - (right and #right.code or 0)
        local map = {}
        for pos in (env.engine.context:get_property("nova_qp_map") or ""):gmatch("%d+") do map[#map + 1] = tonumber(pos) end
        if stop <= boundary or #map ~= #code + 1 or map[boundary + 1] ~= sep - 1
            or map[stop + 1] ~= sep + #english.en or code:sub(1, boundary) ~= parts[1].code
            or (right and code:sub(stop + 1) ~= right.code) then return nil end
        english.c1 = stop
        if right then
            local delta = stop - right.c0
            right.c0, right.c1 = stop, #code
            for _, u in ipairs(right.cn_units) do u.c0, u.c1 = u.c0 + delta, u.c1 + delta end
        end
    end
    return parts
end

-- 全拼的首选该不该换成英文：返回 (纯英文字符串, nil) 或 (nil, 中英混输分段列表)。
-- 第三个返回值：排第 2 位的带英文的写法（句末的词头让给了纠错）。
local function quanpin_pick(env, word, tree, ps_layout)
    if ps_layout and word == "go" and words[word] then return word, nil end
    local units
    if ps_layout then
        units = qp_tokenize_for_ps(ps_layout, word)
    else
        local groups = quanpin._groups(env.engine.context)
        -- 英文/中文启发式切分故意不传 jianpin/typo（保持默认 true），避免关掉中文纠错或简拼时误把拼音错拼/简拼当成英文。
        local ok, us = pcall(quanpin._tokenize, word, "", false, "quanpin", next(groups) and groups or nil)
        if ok then units = us end
    end
    if not units or #units == 0 then return nil, nil end
    local sep = word:find("'", 1, true)
    if sep then return nil, separated_mixed(env, word, tree, units, sep) end
    if all_clean(units, 1, #units) then
        -- 整串是英文词、也切得成音节时，看中文是不是一个字一个字凑出来的：树里每块是一个词，
        -- 块数等于音节数就是没有一个多字词（meeting 是「么 额 挺」、time 是「提 么」）。
        -- 马克、那么、我们是一块，照旧中文。
        local ctx = env.engine.context
        local is_ps_qp = ctx:get_property("nova_layout_type") == "phonoshape"
            and ctx:get_property("nova_ps_sp") == "quanpin"
        local single_chars = is_ps_qp
            and ((utf8.len(ctx:get_property("nova_ps_tail_word") or "") or 0) < 2)
            or (not is_ps_qp and line_count(tree) == #units)
        if words[word] and #units >= 2 and single_chars then return word, nil end
        local okr, parts = pcall(lexicon_run, env, units)
        if okr and parts then return nil, parts end
        if words[word] then return nil, nil end
        local okd, text = pcall(doubtful_english, word, quanpin_bounds(units), tree, false)
        return nil, nil, okd and text and { whole = text } or nil
    end
    if words[word] then return word, nil end
    if #word < 3 then return nil, nil end
    local jian, odd = 0, 0
    for _, u in ipairs(units) do
        if u.kind == "j" then jian = jian + 1
        elseif u.kind ~= "s" then odd = odd + 1 end
    end
    -- 还在打一个英文词。只有一个中文词（zgr 是「中国人」）时，三个字母的不换，免得抢了简拼。
    local prefix = prefixes[word] and (odd > 0 or jian >= 2)
    local foreign = odd >= 2 or (jian + odd >= 4 and (jian + odd) * 2 >= #word)
    if (prefix or foreign) and ((#word >= 4 and prefix) or line_count(tree) ~= 1)
        and not is_clean(units[1]) and not typing_chinese(units, 1, #units) then
        return word, nil
    end
    if #word >= 4 then
        local state = {}
        local ok2, parts = pcall(build_mixed, env, word, units, true, state)
        local second
        if ok2 and state.demoted then
            local ok3, english_parts = pcall(build_mixed, env, word, units)
            if ok3 and english_parts and english_parts[#english_parts].en then
                second = { text = parts_text(english_parts), raw = units[#units].raw, count = #units }
            end
        end
        if ok2 and (parts or second) then return nil, parts, second end
    end
    return nil, nil
end

-- 只有一块、覆盖整串的树：`标记\t起\t止\t键\t文字\t备选...`，格式见 nova_sentences 的树状候选一节。
-- 备选覆盖整串（起点 0、止在末尾），选它时 nova_tree_keys 直接在菜单里找这条候选上屏。
local function english_tree(code, text, alts, focused, with_from)
    local flags = focused and "0efa0" or "0ea0"
    local fields = { flags, "0", tostring(#code), code, text .. "\31" }
    for _, alt in ipairs(alts) do
        fields[#fields + 1] = with_from and (alt .. "\31\31" .. #code .. "\31" .. "0") or (alt .. "\31\31" .. #code)
    end
    return table.concat(fields, "\t")
end

-- 中英混输多块树：英文段独立成块（带 e 标记），中文段优先复用上游 nova_sentences/GPT-2 的词块与备选，
-- 上游跨界时再按词库切块；确保 Tab / ←→ / [ / ] / 数字改字都能对中文段单独切分修改（nova-windows#27）。
local function build_mixed_tree(env, ctx, code, parts, upstream_tree, pins)
    local upstream = parse_upstream_tree(upstream_tree)
    local cursor = tonumber(ctx:get_property("nova_cursor") or "")
    local lines, texts = {}, {}

    local function emit_block(c0, c1, key, text, is_en, alts, chosen)
        local focused = cursor ~= nil and cursor > c0 and cursor <= c1
        local flags = is_en and "0e" or chosen and "1" or "0"
        if focused then flags = flags .. "f" end
        flags = flags .. "a0"
        local fields = { flags, tostring(c0), tostring(c1), key, text .. "\31" }
        if focused then
            local saved = {}
            for _, alt in ipairs(alts or {}) do
                local alt_text, alt_to = alt, c1
                if type(alt) == "table" then alt_text, alt_to = alt.text, alt.to end
                fields[#fields + 1] = string.format("%s\31\31%d\31%d", alt_text, alt_to, c0)
                saved[#saved + 1] = string.format("%d:%d:%s\n", c0, alt_to, alt_text)
            end
            ctx:set_property("nova_focus_alts", table.concat(saved))
        end
        lines[#lines + 1] = table.concat(fields, "\t")
        texts[#texts + 1] = text
    end

    for _, p in ipairs(parts) do
        if p.en then
            local seg_code = code:sub(p.c0 + 1, p.c1)
            local alts = {}
            if not p.pending and cursor ~= nil and cursor > p.c0 and cursor <= p.c1 then
                local cn_fb = translate(env, seg_code)
                if cn_fb and cn_fb ~= p.en then alts[1] = cn_fb end
            end
            emit_block(p.c0, p.c1, seg_code, p.en, true, alts)
            if p.fixes and #p.fixes > 0 then
                lines[#lines] = lines[#lines]:gsub("^0e", "0eo") .. "\t" .. table.concat(p.fixes, "\t")
            end
        else
            local slice = p.code == code:sub(p.c0 + 1, p.c1) and upstream_slice(upstream, p.c0, p.c1)
            if slice then
                for _, b in ipairs(slice) do
                    lines[#lines + 1] = b.line
                    texts[#texts + 1] = b.text
                end
            else
                local segs = p.cn_units and segment_pinned(env, p.cn_units, pins or {}) or nil
                if segs and #segs > 0 then
                    for _, sb in ipairs(segs) do
                        local alts = {}
                        if cursor ~= nil and cursor > sb.c0 and cursor <= sb.c1 then
                            alts = query_alts(env, sb.code, sb.text, 5)
                            -- 词块的整词备选常常不够，补上块里第一个字的同音字。
                            if #sb.code > 2 and sb.code:match("^%l+$") then
                                local first = sb.text:sub(1, (utf8.offset(sb.text, 2) or 1) - 1)
                                for _, text in ipairs(query_alts(env, sb.code:sub(1, 2), first, 5)) do
                                    alts[#alts + 1] = { text = text, to = sb.c0 + 2 }
                                end
                            end
                        end
                        emit_block(sb.c0, sb.c1, sb.code, sb.text, false, alts, sb.chosen)
                    end
                else
                    local alts = {}
                    if cursor ~= nil and cursor > p.c0 and cursor <= p.c1 then
                        alts = query_alts(env, p.code, p.text, 5)
                    end
                    emit_block(p.c0, p.c1, p.code, p.text, false, alts)
                end
            end
        end
    end

    return table.concat(texts), table.concat(lines, "\n")
end

-- 双拼下的英文路由：返回 (pure_en, attach_alt)。
-- 非法双拼（奇数长度或含非法双拼对）的英文词直接置顶；合法双拼的英文词不抢首位，挂进树备选。
local function shuangpin_pick(ctx, word, pair_fn)
    if not words[word] then return nil, false end
    local valid_sp
    if pair_fn then
        valid_sp = pair_fn(word) ~= nil
    else
        local lid = quanpin.active_layout and quanpin.active_layout(ctx) or "zrm"
        valid_sp = quanpin.sp_pair_to_zrm and quanpin.sp_pair_to_zrm(word, lid) ~= nil
    end
    if not valid_sp then
        local tail_prop = ctx:get_property("nova_qp_tail") or ""
        if tail_prop ~= "" and tail_prop == ctx.input then
            return nil, true
        end
        return word, false
    end
    return nil, true
end

-- 双拼句子里夹的英文词（小鹤 woysgithub → 我用github、vegeapihfhk → 这个api很好）。
-- 只在按两键对齐切到某一对不成音节、又正好能用英文词跨过这一对、后面还能照双拼切通时才认；
-- 能切成完整双拼的（末尾可以剩一个键）一律不动，所以中文照常打时每一步都不会走到这里。
-- 英文词后面的配对从英文词末尾重新算（api 三个字母，后面错开一位），中文段的自然码按重新配对的键另转。
-- 三个字母的只认常用的：打错键时碰巧撞上的几乎全是三个字母的词（adm、gbc、dee）。用户自己的英文词库插件里的也认。
local THREE = {}
for w in ([[api app bug git css xml sql csv sdk url gpu cpu pdf ppt aws ios mac vip usb wps ssh dns vpn npm pip bot
    ceo cto kpi okr seo vue web tag key map log dev pro max air ipo gdp nba gpt llm rag mcp png jpg gif svg
    zip exe txt ram rom ssd led lcd diy ktv atm faq rss sim nfc gps hdr iot crm erp]]):gmatch("%l+") do THREE[w] = true end
local function sentence_word(w)
    if not words[w] or #w < 3 then return false end
    return #w > 3 or THREE[w] == true or (base_words ~= nil and not base_words[w])
end

local function sp_units(raw, lid, from, to, pair_fn)
    local units, i = {}, from
    while i < to do
        local pair = raw:sub(i + 1, math.min(i + 2, to))
        local z = #pair == 2 and (pair_fn and pair_fn(pair) or quanpin.sp_pair_to_zrm(pair, lid)) or nil
        if #pair == 2 and not z then return nil, i end
        units[#units + 1] = { c0 = i, c1 = i + #pair, code = z or pair, tail = #pair == 1 }
        i = i + 2
    end
    return units
end

-- from 起的切法：{ cost, segs }。cost 先比英文词个数，再比英文总长（长的好），末尾剩单键的抵两个字母（api+sh 好过 apis+h）。
-- 两个英文词之间要隔着中文。
-- pending：末尾满 PENDING_MIN 个字母、只是英文词头的一段也认（woyspytho 的 pytho）。
local PENDING_MIN = 5
-- cuts：能当起点的位置（上游词块的起点），从一个中文词中间切开的（疑惑 yiho + usi 里的 housi）不算。
local function is_pending(w, from, cuts)
    return #w >= PENDING_MIN and prefixes[w] == true and not words[w] and cuts[from] == true
end

local function sp_split(raw, lid, from, memo, cuts, pair_fn)
    if memo[from] ~= nil then return memo[from] or nil end
    memo[from] = false
    local n = #raw
    local units, bad = sp_units(raw, lid, from, n, pair_fn)
    if units then
        memo[from] = { cost = (#units > 0 and units[#units].tail) and 2 or 0, segs = { { units = units } } }
        return memo[from]
    end
    local best
    for s = from, bad, 2 do
        local tail = raw:sub(s + 1)
        if cuts and (s > from or from == 0) and is_pending(tail, s, cuts) then
            local cost = 10000 - #tail
            if not best or cost < best.cost then
                best = { cost = cost, segs = { { units = sp_units(raw, lid, from, s, pair_fn) },
                                               { en = tail, c0 = s, c1 = n, pending = true } } }
            end
        end
        for e = math.min(n, s + max_len), math.max(bad + 1, s + 3), -1 do
            local w = raw:sub(s + 1, e)
            if (s > from or from == 0) and sentence_word(w) then
                local rest = sp_split(raw, lid, e, memo, cuts, pair_fn)
                local cost = rest and rest.cost + 10000 - (e - s)
                if rest and (not best or cost < best.cost) then
                    local segs = { { units = sp_units(raw, lid, from, s, pair_fn) }, { en = w, c0 = s, c1 = e } }
                    for _, seg in ipairs(rest.segs) do segs[#segs + 1] = seg end
                    best = { cost = cost, segs = segs }
                end
            end
        end
    end
    memo[from] = best or false
    return best
end

-- 打错键的那一块（t）的备选，原样取出来：每条自带改好的编码，挂到哪一块上选了都一样生效；第二个返回值是各块的起点，
-- 打错键那块里面不分词，处处可以起。没有这一块时返回 nil。
local function typo_alts(tree)
    local cuts = {}
    for line in tree:gmatch("[^\n]+") do
        local fields = {}
        for value in line:gmatch("[^\t]+") do fields[#fields + 1] = value end
        local from, to = tonumber(fields[2]), tonumber(fields[3])
        if from then cuts[from] = true end
        if (fields[1]:match("^[^a]*") or ""):find("t", 1, true) then
            for i = from or 0, to or -1 do cuts[i] = true end
            return { table.unpack(fields, 6) }, cuts
        end
    end
end

-- 末尾只打了一半的英文词：满 PENDING_MIN 个字母、上游又判成打错键时，原样字母成英文块，改错键的备选留在这一块上。
-- 不满的照旧让给改错键：四个字母的词头（evid、unim）打错键时常常撞上，五个的几乎没有。
local function shuangpin_mixed(env, raw, code, lid, tree, pair_fn)
    if #raw < 5 or #raw ~= #code or (not pair_fn and not quanpin.sp_pair_to_zrm) then return nil end
    local units, bad = sp_units(raw, lid, 0, #raw, pair_fn)
    if units then return nil end
    local fixes, cuts = typo_alts(tree)
    -- 末尾还在打一个更长的英文词（docke 不拆成 doc + 可）。
    for s = 0, bad, 2 do
        local tail = raw:sub(s + 1)
        if #tail >= 4 and prefixes[tail] and not words[tail] and not (fixes and is_pending(tail, s, cuts)) then return nil end
    end
    local split = sp_split(raw, lid, 0, {}, cuts, pair_fn)
    if not split then return nil end
    -- 整串一个英文词加一个键（qwert + y）：多半是词库里没有的词，不拆。
    if #split.segs == 3 and #split.segs[1].units == 0 and #split.segs[3].units == 1 and split.segs[3].units[1].tail then
        return nil
    end
    local parts = {}
    for _, seg in ipairs(split.segs) do
        if seg.en then
            if seg.pending then seg.fixes = fixes end
            parts[#parts + 1] = seg
        elseif #seg.units > 0 then
            local list, sub = seg.units, {}
            for _, u in ipairs(list) do sub[#sub + 1] = u.code end
            local p = { c0 = list[1].c0, c1 = list[#list].c1, code = table.concat(sub), cn_units = list }
            p.text = translate(env, p.code)
            if not p.text then
                -- 末尾剩的单键查不出字时原样留着。
                if not list[#list].tail then return nil end
                p.text = p.code
            end
            parts[#parts + 1] = p
        end
    end
    return parts
end

-- 首选是中文、但中间有一段字母正好是英文词，而且首选里正好有词块从那里起、到那里止（么 额 听 是 meeting，客户 满意 里的 human 不是）：
-- 返回把那一段换成英文的写法，排第 2 位；首选不动。一段都没有时返回 nil。取最长的一个。
-- 只占一块的多半真是中文词（错的 / code、河南 / henan），4 个字母的不给；one_block 为真时 5 个字母起可以只占一块。
-- 三个字母的只在末尾认，还要有一个单字块。
-- bounds：每个音节在 raw 里的起止和在编码里的起止。词要从音节边上起，到音节边上止（双拼末尾的单键也算）。
function doubtful_english(raw, bounds, tree, one_block)
    local blocks = parse_upstream_tree(tree)
    local at = {}
    for i, b in ipairs(blocks) do at[b.from] = i end
    local best
    for a = 1, #bounds do
        for b = a + 1, #bounds do
            local len = bounds[b].r1 - bounds[a].r0
            if len > max_len then break end
            local w = raw:sub(bounds[a].r0 + 1, bounds[b].r1)
            if sentence_word(w) and (len > 3 or b == #bounds) and not (a == 1 and b == #bounds)
                and (not best or len > #best.en) then
                -- 末尾的单键不在树里（还没有字）。
                local c0, c1 = bounds[a].c0, bounds[bounds[b].tail and b - 1 or b].c1
                local i, single = at[c0], false
                local count = 0
                while i and blocks[i] and blocks[i].to <= c1 do
                    count = count + 1
                    single = single or utf8.len(blocks[i].text) == 1
                    if blocks[i].to == c1 then
                        if count > 1 or (one_block and len > 4) or (len == 3 and single) then
                            best = { en = w, c0 = c0, c1 = c1 }
                            -- 我们 的 不 更可能是「我们的bug」，不是「我们debug」。
                            local head = blocks[at[c0]]
                            if count > 1 and head.text == "的" and head.to == bounds[a].c1
                                and sentence_word(w:sub(3)) then
                                best = { en = w, c0 = head.to, c1 = c1, shown = w:sub(3) }
                            end
                        end
                        break
                    end
                    i = i + 1
                end
            end
        end
    end
    if not best then return nil end
    local out, placed = {}, false
    for _, block in ipairs(blocks) do
        if block.from >= best.c0 and block.to <= best.c1 then
            if not placed then out[#out + 1], placed = best.shown or best.en, true end
        else
            out[#out + 1] = block.text
        end
    end
    return table.concat(out)
end

function quanpin_bounds(units)
    local out, r, c = {}, 0, 0
    for i, u in ipairs(units) do
        out[i] = { r0 = r, r1 = r + #u.raw, c0 = c, c1 = c + #u.code }
        r, c = r + #u.raw, c + #u.code
    end
    return out
end

local function shuangpin_bounds(raw, lid, pair_fn)
    local units = sp_units(raw, lid, 0, #raw, pair_fn)
    if not units then return nil end
    for _, u in ipairs(units) do u.r0, u.r1 = u.c0, u.c1 end
    return units
end

-- 用户在树里选过的字（nova_pins 的 h 段，编码和现在的输入对得上的）。
local function user_pins(ctx, code)
    local pins = {}
    for from_s, to_s, key, text in (ctx:get_property("nova_pins") or ""):gmatch("(%d+):(%d+):([^:\n]*):h:([^\n]*)") do
        local from, to = tonumber(from_s), tonumber(to_s)
        if code:sub(from + 1, to) == key then pins[#pins + 1] = { from = from, to = to, text = text } end
    end
    return pins
end

-- 选过的字和分出的英文段合得上：每一段要么就是那个英文词，要么整个落在一段中文里。
-- 合不上（用户把英文那几个键选成了中文）时英文让开。
local function pins_fit(pins, parts)
    for _, pin in ipairs(pins) do
        local fit = false
        for _, p in ipairs(parts) do
            if pin.from >= p.c0 and pin.to <= p.c1 then
                fit = not p.en or (pin.from == p.c0 and pin.to == p.c1 and pin.text == p.en)
            end
        end
        if not fit then return false end
    end
    return true
end

-- 带英文的写法：前面的字和首选一样，只把最后一个字换成打的字母（按词库另拼一遍，前面的字会和首选不同）。
-- 首选不是一个音节一个字（中间还夹着英文词）时，用按词库拼的。
local function second_text(second, top)
    if utf8.len(top) ~= second.count then return second.text end
    return top:sub(1, utf8.offset(top, -1) - 1) .. second.raw
end

-- 把带英文的写法挂成整串的第一个备选；树不能挂时原样返回。
local function with_second(tree, len, text)
    local ok, new_tree = pcall(tree_alts.inject_whole, tree, len, { text }, { mount = "overview", position = "head" })
    if not ok then log.error("nova_english: " .. tostring(new_tree)) end
    return ok and new_tree or tree
end

local PS_STD_ALIAS = { nue = "nve", lue = "lve" }
for _, initial in ipairs({ "j", "q", "x", "y" }) do
    for _, final in ipairs({ "", "e", "an", "n" }) do
        PS_STD_ALIAS[initial .. "v" .. final] = initial .. "u" .. final
    end
end

-- 全拼智能音形 13 组无歧义省介音简化（C+o -> C+uo），仅作用于 is_ps 全拼模式。
local PS_SHORTHAND_O = {
    ["do"] = "duo", ["to"] = "tuo", ["no"] = "nuo", ["go"] = "guo",
    ["ko"] = "kuo", ["ho"] = "huo", ["zo"] = "zuo", ["co"] = "cuo",
    ["so"] = "suo", ["zho"] = "zhuo", ["cho"] = "chuo", ["sho"] = "shuo",
    ["ro"] = "ruo",
}

local PS_SYLL_ALIAS = {}
for k, v in pairs(PS_STD_ALIAS) do PS_SYLL_ALIAS[k] = v end
for k, v in pairs(PS_SHORTHAND_O) do PS_SYLL_ALIAS[k] = v end

local function ps_fuzzy_ok(groups, enabled)
    if not groups or groups == "" then return true end
    if not enabled then return false end
    for g in groups:gmatch("[^,]+") do
        if not enabled[g] then return false end
    end
    return true
end

local function ps_parse_pins(ctx)
    local out = {}
    for a, b, ch in (ctx:get_property("nova_ps_pins") or ""):gmatch("(%d+):(%d+):([^\n]+)") do
        out[#out + 1] = { from = tonumber(a), to = tonumber(b), text = ch }
    end
    return out
end

local function ps_parse_locks(ctx)
    local out = {}
    for pos, start in (ctx:get_property("nova_ps_locks") or ""):gmatch("(%d+):(%d+)") do
        out[tonumber(pos)] = tonumber(start)
    end
    return out
end

local function ps_pins_fit(pins, parts)
    for _, pin in ipairs(pins) do
        local fit = false
        for _, p in ipairs(parts) do
            if pin.from < p.c1 and pin.to > p.c0 then
                if p.en then
                    if pin.from == p.c0 and pin.to == p.c1 and pin.text == p.en then
                        fit = true
                    else
                        return false
                    end
                elseif pin.from >= p.c0 and pin.to <= p.c1 then
                    fit = true
                else
                    return false
                end
            end
        end
        if not fit then return false end
    end
    return true
end

local function ps_decode_cn(ctx, ps_decode, layout, raw, c0, c1, ps_pins, ps_locks)
    local cn_raw = raw:sub(c0 + 1, c1)
    local cn_pins = {}
    for _, pin in ipairs(ps_pins or {}) do
        if pin.from >= c0 and pin.to <= c1 then
            cn_pins[pin.from - c0] = { to = pin.to - c0, text = pin.text }
        end
    end
    local cn_locks = {}
    for pos, start in pairs(ps_locks or {}) do
        if pos > c0 and pos <= c1 and start >= c0 then
            cn_locks[pos - c0] = start - c0
        end
    end
    local paths, cov = ps_decode.decode(layout, cn_raw, cn_pins, function() return 0 end, {}, cn_locks)
    if cov ~= #cn_raw or not paths or not paths[1] or paths[1].tail ~= "" then
        return nil
    end
    -- 对混输切出的多字中文段走隔离式批量 GPT-2 重排（不碰主 beam/缓存），消除「和并到」「买被」「会来」等纯词频失误。
    if ctx and ctx.get_property and ctx.set_property and #paths >= 2
        and #(paths[1].blocks or {}) >= 2 and ctx:get_property("nova_lm_ready") == "1" then
        local base_sc = paths[1].score or 0
        local lines = {}
        local limit = math.min(8, #paths)
        for i = 1, limit do
            local p = paths[i]
            local z = (ps_decode.readings and ps_decode.readings(p)) or ""
            lines[#lines + 1] = table.concat({ p.text, tostring((p.score or 0) - base_sc), z }, "\t")
        end
        ctx:set_property("nova_ps_rerank_best", "")
        ctx:set_property("nova_ps_rerank_cands", table.concat(lines, "\n"))
        local best = tonumber(ctx:get_property("nova_ps_rerank_best")) or 1
        if best > 1 and best <= limit then
            paths[1], paths[best] = paths[best], paths[1]
        end
    end
    return { raw = cn_raw, paths = paths, path = paths[1] }
end

local function ps_qp_segment_run(T, s, groups)
    if not s:find("[dtngkhzcsr]o") then
        -- 仅用于中英判别启发式，保持 _tokenize 默认完整音节/简拼/纠错识别语义。
        local ok, units = pcall(quanpin._tokenize, s, "", false, "quanpin", groups)
        return ok and units or nil
    end
    local n = #s
    local dp = { [0] = { clean = 0, syl = 0, sh = 0, lu = 0 } }
    local function better_dp(a, b)
        if a.clean ~= b.clean then return a.clean > b.clean end
        if a.syl ~= b.syl then return a.syl < b.syl end
        if a.sh ~= b.sh then return a.sh < b.sh end
        return a.lu > b.lu
    end
    for i = 0, n - 1 do
        local cur = dp[i]
        if cur then
            local skip = { clean = cur.clean, syl = cur.syl, sh = cur.sh, lu = cur.lu - 40, prev = i, len = 1 }
            if not dp[i + 1] or better_dp(skip, dp[i + 1]) then dp[i + 1] = skip end
            for len = 1, math.min(6, n - i) do
                local sub = s:sub(i + 1, i + len)
                local sh_target = PS_SHORTHAND_O[sub]
                local std_target = PS_STD_ALIAS[sub]
                local canon = sh_target or std_target or sub
                local z = T.code and T.code[canon]
                if z then
                    local cand = {
                        clean = cur.clean + len,
                        syl = cur.syl + 1,
                        sh = cur.sh + (sh_target and 1 or 0),
                        lu = cur.lu + (T.lu and T.lu[canon] or -20),
                        prev = i, len = len,
                        unit = sh_target and { raw = sub, code = z, kind = "s" } or nil,
                    }
                    if not dp[i + len] or better_dp(cand, dp[i + len]) then dp[i + len] = cand end
                end
            end
        end
    end
    local steps, pos = {}, n
    while pos > 0 do
        local st = dp[pos]
        steps[#steps + 1] = { from = st.prev, to = pos, unit = st.unit }
        pos = st.prev
    end
    local out, gap_from, gap_to = {}, nil, nil
    local function flush_gap()
        if not gap_from then return true end
        local ok, us = pcall(quanpin._tokenize, s:sub(gap_from + 1, gap_to), "", false, "quanpin", groups)
        if not ok or not us then return false end
        for _, u in ipairs(us) do out[#out + 1] = u end
        gap_from, gap_to = nil, nil
        return true
    end
    for idx = #steps, 1, -1 do
        local st = steps[idx]
        if st.unit then
            if not flush_gap() then return nil end
            out[#out + 1] = st.unit
        else
            if not gap_from then gap_from = st.from end
            gap_to = st.to
        end
    end
    if not flush_gap() then return nil end
    return out
end

qp_tokenize_for_ps = function(layout, w)
    local T = layout and layout.qp or quanpin._load()
    local groups = layout and layout.fuzzy and next(layout.fuzzy) and layout.fuzzy or nil
    if not w:find("'", 1, true) then
        local units = ps_qp_segment_run(T, w, groups)
        return units and #units > 0 and units or nil
    end
    local out, pos = {}, 1
    while pos <= #w do
        local run = w:match("^%l+", pos)
        if run then
            local us = ps_qp_segment_run(T, run, groups)
            if not us then return nil end
            for _, u in ipairs(us) do out[#out + 1] = u end
            pos = pos + #run
        else
            local ch = w:sub(pos, pos)
            if ch ~= "'" then return nil end
            out[#out + 1] = { raw = "'", code = "", kind = "d" }
            pos = pos + 1
        end
    end
    return #out > 0 and out or nil
end

local function qp_is_clean_word(layout, w)
    local units = qp_tokenize_for_ps(layout, w)
    return units ~= nil and all_clean(units, 1, #units)
end

local function qp_typing_chinese(layout, w)
    local units = qp_tokenize_for_ps(layout, w)
    return units ~= nil and typing_chinese(units, 1, #units)
end

-- 智能音形粘连混输与连续英文语境常用词表。
local EN_ACRONYMS_2 = {}
for w in ("PR AI UI OK OS IP ID IO QA PM HR VP DB JS TS CI CD ML DL CV VR AR CT B1"):gmatch("%S+") do
    EN_ACRONYMS_2[w] = true
end

local EN_STANDALONE_SHORT = {}
for w in ("in on or is it if of at as up by my we be am us ok go " ..
          "ddl fyi wfh tbd btw asap"):gmatch("%S+") do
    EN_STANDALONE_SHORT[w] = true
end

local EN_STREAK_EXTRA = {}
for w in ("a i an am in on or of is it if at as up by my we be us ok to do go no so " ..
          "he me ai can fan sun ran man die pie you big run pin main gate fire hill now way for not this"):gmatch("%S+") do
    EN_STREAK_EXTRA[w] = true
end

local EN_LOWER_PROSE_LEADERS = {}
for w in ("the a an i he she we you they it this that these those there here " ..
          "what when where why how who please let let's don't can't won't it's i'm you're we're they're " ..
          "is are was were be been have has had do does did can could will would should may might must " ..
          "to of in on for with from by at as or and but if not no so my your our his her their"):gmatch("%S+") do
    EN_LOWER_PROSE_LEADERS[w] = true
end

local EN_PHRASE_LEADERS = {}
for w in ("I He She We You They It Please This That There Here What When Where Why How " ..
          "Do Does Did Can Could Will Would Should Have Has May Might Let Let's Don't"):gmatch("%S+") do
    EN_PHRASE_LEADERS[w] = true
end

local EN_CAMEL_HUMPS = {}
for w in ("mac os pad pro bay mix git hub chat gpt type script flat white we app ios ui ux api sdk sql db"):gmatch("%S+") do
    EN_CAMEL_HUMPS[w] = true
end

local EN_SHORT_UNIT = {
    am = true, pm = true, kg = true, cm = true, km = true, mm = true, mg = true, ml = true,
    px = true, gb = true, mb = true, kb = true, tb = true, ms = true, hz = true, db = true,
    pr = true, ui = true, ux = true,
}

local EN_BRAND_PREFIX = {}
for w in ("ipad iphone ios imac icloud itunes ipod ebay"):gmatch("%S+") do
    EN_BRAND_PREFIX[w] = true
end

-- 高频小写科技/产品/品牌词（补齐词典缺失或避免被贪心全拼吃掉首字母，如 zai+ios / kan+imax / jira / github / pr）。
local EN_TECH_TERMS = {}
for w in ("ios imax ipad iphone imac macos jira figma obsidian discord valorant netflix starbucks brunch " ..
          "github gitlab docker kubernetes python rust golang react vue vite nextjs nodejs npm pnpm yarn git " ..
          "bash zsh curl ssh http https json yaml toml html css sql redis nginx linux ubuntu android wechat " ..
          "slack notion linear vercel openai claude gemini deepseek llama cursor xcode vscode log bug app " ..
          "api sdk cli ide llm rag mcp gpu cpu ram ssd cdn dns vpn tls ssl jwt oauth crud rest grpc ppt pdf csv excel word"):gmatch("%S+") do
    EN_TECH_TERMS[w] = true
end

local EN_LOWER_ACRONYM_2 = {}
for w in ("pr ui ux os db io ip id qa ci cd js ts py ml dl cv vr ar pm am bi"):gmatch("%S+") do
    EN_LOWER_ACRONYM_2[w] = true
end

local EN_CONTRACTIONS = {}
for w in ("let's don't can't won't it's i'm you're we're they're that's what's who's where's " ..
          "didn't doesn't isn't aren't wasn't weren't couldn't wouldn't shouldn't haven't hasn't hadn't there's here's"):gmatch("%S+") do
    EN_CONTRACTIONS[w] = true
end

CODE_KEYWORDS = {}
for w in ("const let var function class import export return async await def select from where insert update delete create limit " ..
          "git npm pnpm yarn docker kubectl curl ssh sudo pip cargo mkdir chmod grep printf struct enum impl pub fn"):gmatch("%S+") do
    CODE_KEYWORDS[w] = true
end

-- 中文句内高频中英撞词左文语境特征（仅在明确左文搭配下提权英文，空上下文或中文搭配保持中文）。
local function collision_prefer_en(word, zh_tail)
    if not zh_tail or zh_tail == "" then return false end
    if word == "ai" then
        if zh_tail:match("[很太真最不喜热恋亲疼可我你他她]$") then return false end
        return zh_tail:match("[用学靠让问接调写做跑装玩训测帮]$") ~= nil
            or zh_tail:find("模型", 1, true) ~= nil or zh_tail:find("工具", 1, true) ~= nil
    elseif word == "run" then
        if zh_tail:match("[想要快]$") or zh_tail:find("准备", 1, true) or zh_tail:find("打算", 1, true) then return false end
        return zh_tail:find("本地", 1, true) ~= nil or zh_tail:find("代码", 1, true) ~= nil
            or zh_tail:find("脚本", 1, true) ~= nil or zh_tail:find("程序", 1, true) ~= nil
            or zh_tail:find("命令", 1, true) ~= nil or zh_tail:find("项目", 1, true) ~= nil
            or zh_tail:find("容器", 1, true) ~= nil or zh_tail:find("后台", 1, true) ~= nil
    elseif word == "pin" then
        if zh_tail:find("一起", 1, true) or zh_tail:find("大家", 1, true) or zh_tail:match("[去想来好]$") then return false end
        return zh_tail:find("公告", 1, true) ~= nil or zh_tail:find("消息", 1, true) ~= nil
            or zh_tail:find("置顶", 1, true) ~= nil or zh_tail:find("群里", 1, true) ~= nil
            or zh_tail:find("频道", 1, true) ~= nil or zh_tail:find("这条", 1, true) ~= nil
    elseif word == "ban" then
        return zh_tail:find("官方", 1, true) ~= nil or zh_tail:find("系统", 1, true) ~= nil
            or zh_tail:find("平台", 1, true) ~= nil or zh_tail:find("账号", 1, true) ~= nil
            or zh_tail:find("永久", 1, true) ~= nil or zh_tail:find("直接被", 1, true) ~= nil
    elseif word == "die" then
        if zh_tail:find("股票", 1, true) or zh_tail:find("股价", 1, true) or zh_tail:find("大盘", 1, true)
            or zh_tail:find("基金", 1, true) or zh_tail:match("[暴大小下]$") then return false end
        return zh_tail:find("进程", 1, true) ~= nil or zh_tail:find("服务", 1, true) ~= nil
            or zh_tail:find("节点", 1, true) ~= nil or zh_tail:find("容器", 1, true) ~= nil
            or zh_tail:find("线程", 1, true) ~= nil or zh_tail:find("后台", 1, true) ~= nil
    elseif word == "gui" then
        return zh_tail:find("命令行", 1, true) ~= nil or zh_tail:find("界面", 1, true) ~= nil
            or zh_tail:find("前端", 1, true) ~= nil or zh_tail:find("桌面", 1, true) ~= nil
            or zh_tail:find("做一个", 1, true) ~= nil or zh_tail:find("写一个", 1, true) ~= nil
            or zh_tail:find("画一个", 1, true) ~= nil or zh_tail:find("工具", 1, true) ~= nil
    elseif word == "bi" then
        return zh_tail:find("报表", 1, true) ~= nil or zh_tail:find("看板", 1, true) ~= nil
            or zh_tail:find("数据", 1, true) ~= nil or zh_tail:find("分析", 1, true) ~= nil
    elseif word == "can" then
        return zh_tail:find("总线", 1, true) ~= nil or zh_tail:find("协议", 1, true) ~= nil
            or zh_tail:find("报文", 1, true) ~= nil or zh_tail:find("车载", 1, true) ~= nil
    elseif word == "fan" then
        return zh_tail:find("资深", 1, true) ~= nil or zh_tail:find("铁杆", 1, true) ~= nil
            or zh_tail:find("忠实", 1, true) ~= nil or zh_tail:find("头号", 1, true) ~= nil
            or zh_tail:find("乐队", 1, true) ~= nil or zh_tail:find("球队", 1, true) ~= nil
    elseif word == "no" then
        return zh_tail:match("别说$") ~= nil or zh_tail:match("不要说$") ~= nil
    end
    return false
end

local COLLISION_CAPS = { ai = "AI", bi = "BI", can = "CAN" }
local function collision_canon(ctx, w, ctx_mode)
    if ctx and ctx.get_property and ctx:get_property("nova_ps_en_case") == "0" then return w end
    if ctx_mode == "code" then return w end
    if COLLISION_CAPS[w] then return COLLISION_CAPS[w] end
    return canon_en_word(ctx, w, ctx_mode, false)
end

-- 整句末尾连打 ai（如双拼 woaiysai / 全拼 woaiyongai）：仅在左侧已解中文命中明确科技左文（用/学/模型等）时
-- 将末位 ai 升格为英文 AI，同时保留原中文整句作为备选 #2；「我很爱」等情感语境保持原中文不动。
local function trailing_ai_mixed(ctx, word, cand_text, ctx_mode)
    if not word or #word < 4 or word:sub(-2) ~= "ai" or not cand_text or cand_text == "" then return nil end
    local ulen = utf8.len(cand_text) or 0
    if ulen < 2 then return nil end
    local last_off = utf8.offset(cand_text, ulen)
    if not last_off or last_off <= 1 then return nil end
    local last_ch = cand_text:sub(last_off)
    if not last_ch:find("[\228-\233]") then return nil end
    local prefix_zh = cand_text:sub(1, last_off - 1)
    if not collision_prefer_en("ai", prefix_zh) then return nil end
    return {
        { c0 = 0, c1 = #word - 2 },
        { en = collision_canon(ctx, "ai", ctx_mode), c0 = #word - 2, c1 = #word },
    }
end

local function is_kbd_mash(w)
    if not w or #w < 6 or not w:match("^[a-z]+$") then return false end
    return ("qwertyuiop"):find(w, 1, true) ~= nil
        or ("asdfghjkl"):find(w, 1, true) ~= nil
        or ("zxcvbnm"):find(w, 1, true) ~= nil
end

-- 1 步相邻换序英文拼写纠错（如 pyhton -> python）：仅作用于无法切成合法拼音的 >=5 字母英文误拼，绝不误伤中文纠错。
local function en_transposition_fix(layout, w)
    if not w or #w < 5 or #w > 20 or not w:match("^[a-z]+$") then return nil end
    if words[w] or EN_TECH_TERMS[w] then return nil end
    if layout and layout.is_quanpin and qp_is_clean_word(layout, w) then return nil end
    for i = 1, #w - 1 do
        local a, b = w:sub(i, i), w:sub(i + 1, i + 1)
        if a ~= b then
            local cand = w:sub(1, i - 1) .. b .. a .. w:sub(i + 2)
            if (words[cand] or EN_TECH_TERMS[cand])
                and not (layout and layout.is_quanpin and qp_is_clean_word(layout, cand)) then
                return cand
            end
        end
    end
    return nil
end

local EN_STREAK_COMMON_PINYIN_ALLOW = {}
for w in ("a i an am in on or of is it if at as up by my we be us ok to do go no so " ..
          "he me ai can fan sun ran man die pie you big run pin main gate fire hill now way for not this " ..
          "she the had has have was are were will would could should may might must " ..
          "all one two ten six men pen pan ban tan van dan jan lan nan san wan " ..
          "get set let met net pet vet wet yet bet bit fit hit kit pit sit " ..
          "cut but nut put out our day say pay lay may bay gay hay jay ray " ..
          "see bee fee free tree three time line fine mine nine wine dine " ..
          "make take cake lake wake bake fake sake gave save wave cave " ..
          "come some home done none bone cone tone zone alone phone stone " ..
          "good food mood wood hood cool tool pool fool look book cook took " ..
          "work word world warm warn wall walk wait want water watch " ..
          "pull push play plan plus please review request pull when where what who why how " ..
          "buy guy try dry fry cry fly sky why my by " ..
          "already always also about after again against before between because"):gmatch("%S+") do
    EN_STREAK_COMMON_PINYIN_ALLOW[w] = true
end

-- 判断是否为合法的驼峰/首字母大写英文词（如 Zoom/Main/GitHub/Python/Excel/Windows/macOS/iPadPro/FlatWhite）。
local function is_mixed_case_english(tok)
    if #tok < 3 or not tok:find("%u") or not tok:find("%l") then return false end
    local low = tok:lower()
    if words[low] or EN_BRAND_PREFIX[low] then return true end
    -- 按大写边界切分驼峰段（如 Git|Hub、Flat|White、i|Pad|Pro、mac|OS、Shenzhen|Bay|Mix|C）
    local humps = {}
    local i, n = 1, #tok
    while i <= n do
        local ch = tok:sub(i, i)
        if ch:match("%u") then
            local j = i + 1
            if j <= n and tok:sub(j, j):match("%u") then
                while j <= n and tok:sub(j, j):match("%u") do j = j + 1 end
                if j <= n and tok:sub(j, j):match("%l") and j - i > 1 then j = j - 1 end
            else
                while j <= n and tok:sub(j, j):match("%l") do j = j + 1 end
            end
            humps[#humps + 1] = tok:sub(i, j - 1)
            i = j
        else
            local j = i + 1
            while j <= n and tok:sub(j, j):match("%l") do j = j + 1 end
            humps[#humps + 1] = tok:sub(i, j - 1)
            i = j
        end
    end
    if #humps < 2 then return false end
    -- 禁止单字母 i/e 任意拼普通大写词（防止 ka+iZoom、za+iWindows 误切），仅认真实品牌如 iPadPro/iPhone/macOS。
    if #humps[1] == 1 then
        local head2 = (humps[1] .. humps[2]):lower()
        if not EN_BRAND_PREFIX[head2] then return false end
    end
    local known_cnt = 0
    for idx, h in ipairs(humps) do
        local hl = h:lower()
        if words[hl] or EN_CAMEL_HUMPS[hl] or (h:match("^[A-Z][A-Z]+$") ~= nil) then
            known_cnt = known_cnt + 1
        elseif idx == 1 and #h == 1 and EN_BRAND_PREFIX[(h .. (humps[2] or "")):lower()] then
            known_cnt = known_cnt + 1
        else
            return false
        end
    end
    return known_cnt == #humps
end

-- 智能音形统一中英联合切分格（覆盖全拼、双拼 explicit 以及双拼 lower 的 L1 零冲突层）：
-- - explicit / quanpin：中文段支持显式辅码，英文段支持大写/驼峰/缩写与纯小写词；
-- - lower（L1 层）：中文段支持 0–2 位小写形码，英文段只放行零冲突的大写/驼峰/缩写与 5+ 字母品牌/科技词，绝不劫持小写形码。
local function ps_explicit_mixed(env, ctx, ps_decode, layout, raw, tree, ps_pins, ps_locks, lower_l1)
    if not layout or #raw < 3 then return nil end
    local is_lower = layout.mode == "lower"
    if is_lower and not lower_l1 then return nil end
    if not is_lower and layout.mode ~= "explicit" then return nil end
    local fixes, cuts = typo_alts(tree or "")
    local n_raw = #raw
    local lead = layout.lead or ""
    local postfix_slash = layout.postfix_slash ~= false

    local function cn_edges_at(pos)
        local edges = {}
        local bases = {}
        if not layout.is_quanpin then
            local pair = raw:sub(pos + 1, pos + 2)
            local py = #pair == 2 and layout.sp and layout.sp[pair]
            if py and layout.codes and layout.codes[py] then bases[1] = { py_len = 2, z = layout.codes[py] } end
        else
            local T = layout.qp
            if T then
                for py_len = 1, math.min(6, n_raw - pos) do
                    local chunk = raw:sub(pos + 1, pos + py_len)
                    if not chunk:match("^[a-z]+$") then break end
                    local canon = PS_SYLL_ALIAS[chunk] or chunk
                    local z = T.code and T.code[canon]
                    if not z and layout.fuzzy and T.fuzzy_typo and T.fuzzy_typo[chunk] then
                        for _, item in pairs(T.fuzzy_typo[chunk]) do
                            if ps_fuzzy_ok(item.groups, layout.fuzzy) and T.code[item.target] then
                                z = T.code[item.target]; break
                            end
                        end
                    end
                    if z then bases[#bases + 1] = { py_len = py_len, z = z } end
                end
            end
        end
        for _, base in ipairs(bases) do
            local py_len = base.py_len
            local rest = raw:sub(pos + py_len + 1)
            local first_ch = rest:sub(1, 1)
            local tick = first_ch == "`" or (lead ~= "" and first_ch == lead)
            if tick then rest = rest:sub(2) end
            local upper = not tick and rest:match("^%u") ~= nil
            local explicit = upper or tick
            local max_n = #(rest:match(upper and "^%u%u?" or "^%l%l?") or "")
            -- 大写后可能紧跟嵌入的大写/驼峰英文（如 fageiwoPPT / zaiGitHub / yongPython），
            -- 同步发射 n=0（纯中文音节边）与 n=max_n（大写辅助码边），让后续英文边可达。
            local n_list
            if upper then
                n_list = { 0, max_n }
            else
                n_list = {}
                for n = (tick and 1 or 0), max_n do n_list[#n_list + 1] = n end
            end
            for _, n in ipairs(n_list) do
                local at = pos + py_len + n + (tick and 1 or 0)
                local mark = raw:sub(at + 1, at + 1)
                local is_postfix_slash = postfix_slash and mark == "/"
                local stop = at + ((mark == "'" or is_postfix_slash) and 1 or 0)
                local valid = (not is_postfix_slash or n > 0) and not (tick and n == 0)
                if not is_lower and not explicit and n > 0 and not is_postfix_slash then valid = false end
                if upper and n == 0 and mark == "'" then valid = false end
                if is_postfix_slash and ps_locks and ps_locks[at + 1] and ps_locks[at + 1] ~= pos then
                    valid = false
                end
                if valid and n > 0 and (upper or is_lower) and ps_decode and ps_decode.has_aux_match then
                    -- 辅助码在该音节下若根本匹配不到合法汉字，绝不误吞后面的英文（如 woaiysAI / wopdysGitHub）。
                    if not ps_decode.has_aux_match(layout, base.z, rest:sub(1, n):lower()) then
                        valid = false
                    end
                end
                if valid then
                    -- lower 模式下无引导小写形码（n>0）成本必须高于拆分出的正常双拼音节（0.65*2=1.30 > 0.98），
                    -- 防止 woaiysAI 把 aiys 吞成 1 个生僻字，同时正常支持无双拼替代的 wopdysGitHub。
                    local aux_adj
                    if is_lower and not explicit and n > 0 then
                        aux_adj = 0.65 * n
                    elseif n > 0 and not upper then
                        aux_adj = -(0.1 * n + 0.05)
                    else
                        aux_adj = n > 0 and 0.05 or 0
                    end
                    local cost = 1.0 - 0.01 * py_len + aux_adj
                    edges[#edges + 1] = {
                        from = pos, to = stop, cost = cost,
                        clean_lower = (n == 0 and not is_postfix_slash and mark ~= "'"),
                    }
                end
            end
        end
        return edges
    end

    local function en_edges_at(pos)
        local edges = {}
        local after_sep = pos > 0 and raw:sub(pos, pos) == "'"
        local tail_all = raw:sub(pos + 1)
        if not tail_all:match("^%a") then return edges end

        -- 1) 嵌入的大写/驼峰英文（Zoom/Main/GitHub/Python/Excel/Windows11/macOS/VSCode/Costco）与全大写缩写（PPT/CSV/PDF/PR）。
        local alpha_run = tail_all:match("^[A-Za-z]+") or ""
        if alpha_run:find("%u") then
            -- 1a) 全大写缩写（3–8 位绝不可能是 1–2 位辅助码；2 位常见缩写仅在无合法中文辅助码时胜出）
            local caps = alpha_run:match("^[A-Z]+")
            if caps then
                local next_ch = alpha_run:sub(#caps + 1, #caps + 1)
                if #caps >= 3 and #caps <= 8 and (next_ch == "" or next_ch:match("%l")) then
                    edges[#edges + 1] = { from = pos, to = pos + #caps, en = caps, upper_en = true, cost = 0.2 - 0.01 * #caps }
                    local digs = tail_all:sub(#caps + 1):match("^[0-9]+")
                    if digs and #digs <= 4 then
                        edges[#edges + 1] = { from = pos, to = pos + #caps + #digs, en = caps .. digs, upper_en = true, cost = -0.15 - 0.01 * (#caps + #digs) }
                    end
                elseif #caps == 2 and EN_ACRONYMS_2[caps] then
                    edges[#edges + 1] = { from = pos, to = pos + 2, en = caps, upper_en = false, cost = 10000 - 2 }
                end
            end
            -- 1b) 首字母大写 / 驼峰英文词（支持尾随版本号数字如 Windows11 / iPhone16；精确词典词优于多驼峰拼接，防止 VSCode 被 VSCodec 抢走）
            local function starts_with_pinyin(s)
                if not layout.is_quanpin or not layout.qp or not layout.qp.code then return true end
                for l = 1, math.min(6, #s) do
                    local ch = s:sub(1, l)
                    if not ch:match("^[a-z]+$") then break end
                    if layout.qp.code[PS_SYLL_ALIAS[ch] or ch] then return true end
                end
                return false
            end
            local max_mc = math.min(pos + #alpha_run, pos + max_len)
            for e = max_mc, pos + 3, -1 do
                local tok = raw:sub(pos + 1, e)
                if tok:find("%u") and tok:find("%l") and is_mixed_case_english(tok) then
                    local low = tok:lower()
                    local exact_known = words[low] or EN_TECH_TERMS[low] or ext_proper[low] or base_proper[low] or custom_proper[low]
                    local base_c = exact_known and -0.10 or 0.20
                    local rest_after = raw:sub(e + 1)
                    local digs = rest_after:match("^[0-9]+")
                    if digs and #digs <= 4 then
                        local after_digs = rest_after:sub(#digs + 1)
                        local ok_d = after_digs == "" or not after_digs:match("^%l") or starts_with_pinyin(after_digs)
                        if ok_d then
                            edges[#edges + 1] = { from = pos, to = e + #digs, en = tok .. digs, upper_en = true, cost = base_c - 0.05 - 0.01 * (#tok + #digs) }
                        end
                    end
                    local ok_boundary = rest_after == "" or not rest_after:match("^%l")
                        or starts_with_pinyin(rest_after)
                    if ok_boundary then
                        edges[#edges + 1] = { from = pos, to = e, en = tok, upper_en = true, cost = base_c - 0.01 * #tok }
                    end
                end
            end
        end

        if not tail_all:match("^%l") then return edges end
        -- 2) 纯小写英文边界：lower 模式 L1 层只放行 5+ 字母明确品牌/科技词且不构成合法双拼对，绝不劫持 3-4 字母小写形码。
        local lower_run = tail_all:match("^[a-z]+") or ""
        local max_e = math.min(pos + #lower_run, pos + max_len)
        local min_len = is_lower and 5 or (after_sep and 4 or (layout.is_quanpin and 2 or 3))
        -- 双拼若末尾正处于合法长英文词头（未达 PENDING_MIN 或未判错键），不拆成更短词。
        local block_short = false
        if not layout.is_quanpin and not is_lower and #lower_run == #tail_all and #tail_all >= 4
            and prefixes[tail_all] and not words[tail_all] and not (fixes and is_pending(tail_all, pos, cuts)) then
            block_short = true
        end
        if not block_short then
            for e = max_e, pos + min_len, -1 do
                local w = raw:sub(pos + 1, e)
                local match_en, edge_cost
                if is_lower then
                    -- lower L1：仅放行 >=5 字母的科技/品牌/扩展专有词（如 github/python/docker/vscode/iphone/obsidian），
                    -- 且不能是合法偶数双拼序列（避免抢占 6/8 键纯中文双拼词）。
                    if (EN_TECH_TERMS[w] or ext_proper[w] or custom_proper[w])
                        and (not ps_decode or not ps_decode.sp_pair_to_zrm or not ps_decode.sp_pair_to_zrm(ctx, w)) then
                        match_en = true
                        edge_cost = 10000 - 2 * #w
                    end
                elseif layout.is_quanpin then
                    local clean_py = qp_is_clean_word(layout, w)
                    if not clean_py then
                        if words[w] or EN_TECH_TERMS[w] then
                            match_en = true
                            -- 较长英文词（如 imax > max、ios > os）享有更高边奖励，防止被贪心音节吞首字母。
                            edge_cost = 10000 - 2 * #w - (EN_TECH_TERMS[w] and 1.5 or 0)
                        elseif #w == 2 and (EN_LOWER_ACRONYM_2[w] or (pos == 0 and EN_SHORT_UNIT[w])) then
                            -- 2 字母非拼音科技缩写仅在句首、句末或后接合法音节边界时放行，避免随机拆碎片。
                            local rest_after = raw:sub(e + 1)
                            local at_edge = (rest_after == "" or not rest_after:match("^%l") or (layout.qp and layout.qp.code and (
                                layout.qp.code[rest_after:sub(1, 2)] or layout.qp.code[rest_after:sub(1, 3)]
                                or layout.qp.code[rest_after:sub(1, 4)] or layout.qp.code[rest_after:sub(1, 1)])))
                            if at_edge then
                                match_en = true
                                edge_cost = 10002 - #w
                            end
                        end
                    end
                else
                    match_en = sentence_word(w) or EN_TECH_TERMS[w]
                    edge_cost = 10000 - #w - (EN_TECH_TERMS[w] and 1.5 or 0)
                end
                if match_en then
                    edges[#edges + 1] = { from = pos, to = e, en = w, cost = edge_cost, l1_brand = is_lower }
                end
            end
        end
        if not is_lower and not after_sep and #lower_run == #tail_all then
            if layout.is_quanpin then
                local u = #lower_run >= 3 and prefixes[lower_run] and not words[lower_run] and not EN_TECH_TERMS[lower_run]
                    and not qp_is_clean_word(layout, lower_run) and not qp_typing_chinese(layout, lower_run)
                    and qp_tokenize_for_ps(layout, lower_run) or nil
                if u and not (pos > 0 and #u == 1 and common_fix(u[1])) then
                    edges[#edges + 1] = { from = pos, to = n_raw, en = lower_run, pending = true, cost = 10005 - #lower_run }
                end
            elseif fixes and is_pending(lower_run, pos, cuts) then
                edges[#edges + 1] = { from = pos, to = n_raw, en = lower_run, pending = true, fixes = fixes, cost = 10005 - #lower_run }
            end
        end
        return edges
    end

    -- 有界联合切分格：每个 (pos, mode) 保留前 K=3 条异构切分假设，并允许连续英文段（mix_en -> mix_en），
    -- 防止 #1 假设因 pin 或中文段解码失败而丢掉合法的 #2/#3 混输路径。
    local MAX_HYPS = 3
    local dp = { [0] = { cn_only = { { cost = 0, segs = {}, sig = "" } } } }
    local function relax(pos, key, cand_state)
        local slot = dp[pos]
        if not slot then slot = {}; dp[pos] = slot end
        local list = slot[key]
        if not list then
            slot[key] = { cand_state }
            return
        end
        for i, old in ipairs(list) do
            if old.sig == cand_state.sig then
                if cand_state.cost < old.cost - 1e-9 then
                    list[i] = cand_state
                    table.sort(list, function(a, b) return a.cost < b.cost end)
                end
                return
            end
        end
        if #list < MAX_HYPS or cand_state.cost < list[#list].cost - 1e-9 then
            list[#list + 1] = cand_state
            table.sort(list, function(a, b) return a.cost < b.cost end)
            if #list > MAX_HYPS then list[MAX_HYPS + 1] = nil end
        end
    end
    local function extend_state(st, edge, extra_cost)
        local segs = { table.unpack(st.segs) }
        segs[#segs + 1] = edge
        local tag = edge.en and ("E" .. edge.from .. ":" .. edge.to) or "C"
        local sig = (edge.en or st.sig == "" or st.sig:sub(-1) ~= "C") and (st.sig .. tag) or st.sig
        return { cost = st.cost + edge.cost + (extra_cost or 0), segs = segs, sig = sig }
    end

    for pos = 0, n_raw - 1 do
        local cur = dp[pos]
        if cur then
            local cn_edges = cn_edges_at(pos)
            local en_edges = (cur.cn_only or cur.mix_cn or cur.mix_en) and en_edges_at(pos) or {}
            if cur.cn_only then
                for _, st in ipairs(cur.cn_only) do
                    for _, ce in ipairs(cn_edges) do
                        relax(ce.to, "cn_only", extend_state(st, ce))
                    end
                    for _, ee in ipairs(en_edges) do
                        relax(ee.to, "mix_en", extend_state(st, ee))
                    end
                end
            end
            if cur.mix_cn then
                for _, st in ipairs(cur.mix_cn) do
                    for _, ce in ipairs(cn_edges) do
                        relax(ce.to, "mix_cn", extend_state(st, ce))
                    end
                    for _, ee in ipairs(en_edges) do
                        relax(ee.to, "mix_en", extend_state(st, ee))
                    end
                end
            end
            if cur.mix_en then
                for _, st in ipairs(cur.mix_en) do
                    for _, ce in ipairs(cn_edges) do
                        relax(ce.to, "mix_cn", extend_state(st, ce))
                    end
                    for _, ee in ipairs(en_edges) do
                        if ee.upper_en then
                            relax(ee.to, "mix_en", extend_state(st, ee, 0.5))
                        end
                    end
                end
            end
        end
    end

    local done = dp[n_raw]
    if not done then return nil end

    local mix_candidates = {}
    if done.mix_cn then for _, st in ipairs(done.mix_cn) do mix_candidates[#mix_candidates + 1] = st end end
    if done.mix_en then for _, st in ipairs(done.mix_en) do mix_candidates[#mix_candidates + 1] = st end end
    table.sort(mix_candidates, function(a, b) return a.cost < b.cost end)

    local win_mix = mix_candidates[1]
    local mix_has_upper_en, mix_has_l1_brand = false, false
    if win_mix then
        for _, s in ipairs(win_mix.segs) do
            if s.upper_en then mix_has_upper_en = true end
            if s.l1_brand then mix_has_l1_brand = true end
        end
    end

    local function realize_parts(parts)
        if not ps_pins_fit(ps_pins, parts) then return nil end
        for _, p in ipairs(parts) do
            if not p.en then
                local decoded = ps_decode_cn(ctx, ps_decode, layout, raw, p.c0, p.c1, ps_pins, ps_locks)
                if not decoded then return nil end
                p.cn_decoded = decoded
            end
        end
        return parts
    end

    local cn_all_clean = true
    if done.cn_only and done.cn_only[1] then
        for _, s in ipairs(done.cn_only[1].segs) do
            if not s.clean_lower then cn_all_clean = false; break end
        end
    end
    if done.cn_only and done.cn_only[1] and not mix_has_upper_en and not (is_lower and mix_has_l1_brand and not cn_all_clean) then
        if not layout.is_quanpin then return nil end
        -- 全拼下整串切得成中文音节时，仅检查纯小写连续音节段是否夹带 lexicon_run 英文词（如 niREhaomeeting）。
        local segs = done.cn_only[1].segs
        local i = 1
        while i <= #segs do
            if segs[i].clean_lower then
                local j = i
                while j < #segs and segs[j + 1].clean_lower do j = j + 1 end
                if j > i then
                    local run_start = segs[i].from
                    local run_raw = raw:sub(run_start + 1, segs[j].to)
                    local units = qp_tokenize_for_ps(layout, run_raw)
                    if units then
                        local ok_lex, lex_parts = pcall(lexicon_run, env, units)
                        if ok_lex and lex_parts then
                            local rebuilt = {}
                            if run_start > 0 then
                                rebuilt[#rebuilt + 1] = { c0 = 0, c1 = run_start }
                            end
                            for _, lp in ipairs(lex_parts) do
                                local c0 = run_start + (lp.r0 or lp.c0)
                                local c1 = run_start + (lp.r1 or lp.c1)
                                if lp.en then
                                    rebuilt[#rebuilt + 1] = { en = lp.en, c0 = c0, c1 = c1 }
                                elseif #rebuilt > 0 and not rebuilt[#rebuilt].en then
                                    rebuilt[#rebuilt].c1 = c1
                                else
                                    rebuilt[#rebuilt + 1] = { c0 = c0, c1 = c1 }
                                end
                            end
                            if segs[j].to < n_raw then
                                if #rebuilt > 0 and not rebuilt[#rebuilt].en then
                                    rebuilt[#rebuilt].c1 = n_raw
                                else
                                    rebuilt[#rebuilt + 1] = { c0 = segs[j].to, c1 = n_raw }
                                end
                            end
                            local ok_parts = realize_parts(rebuilt)
                            if ok_parts then return ok_parts end
                        end
                    end
                end
                i = j + 1
            else
                i = i + 1
            end
        end
        return nil
    end

    for _, win in ipairs(mix_candidates) do
        local parts, has_cn, has_en = {}, false, false
        for _, s in ipairs(win.segs) do
            if s.en then
                parts[#parts + 1] = { en = s.en, c0 = s.from, c1 = s.to, pending = s.pending, fixes = s.fixes }
                has_en = true
            else
                local last = parts[#parts]
                if last and not last.en then
                    last.c1 = s.to
                else
                    parts[#parts + 1] = { c0 = s.from, c1 = s.to }
                end
                has_cn = true
            end
        end
        if has_cn and has_en then
            local ok_parts = realize_parts(parts)
            if ok_parts then return ok_parts end
        end
    end
    return nil
end

-- 智能音形中英混输树构建：
--   - 中文段用 nova_ps_decode.decode() + segment_words() 解码（落入段内的 pins 偏移 -c0 保留 1a0 绿块），
--     第 4 列按词块内音节加空格对齐 nova-ui 变长字母行；
--   - 英文段保留 0ea0（聚焦时 0efa0），绝不退化成中文乱码；
--   - nova_ps_focus > 0 时给对应块标 f 并填入最多 8 条局部备选（全串坐标 from/to）。
local function ps_build_mixed_tree(ctx, ps_decode, layout, code, parts, upstream_tree, ps_pins, ps_locks, ps_focus)
    local upstream = parse_upstream_tree(upstream_tree)
    local has_fixes = false
    for _, p in ipairs(parts) do
        if p.fixes and #p.fixes > 0 then has_fixes = true; break end
    end
    local blocks = {}
    for _, p in ipairs(parts) do
        if p.en then
            blocks[#blocks + 1] = {
                is_en = true, from = p.c0, to = p.c1,
                code_col = code:sub(p.c0 + 1, p.c1), text = p.en,
                fixes = p.fixes, pending = p.pending,
            }
        else
            local slice = (ps_focus == 0 and #ps_pins == 0 and not has_fixes and not (layout.mode == "lower" and p.cn_decoded))
                and upstream_slice(upstream, p.c0, p.c1) or nil
            if slice then
                for _, b in ipairs(slice) do
                    blocks[#blocks + 1] = { is_raw_line = true, line = b.line, text = b.text, from = b.from, to = b.to }
                end
            else
                local decoded = p.cn_decoded or ps_decode_cn(ctx, ps_decode, layout, code, p.c0, p.c1, ps_pins, ps_locks)
                if not decoded then
                    local cn_raw = code:sub(p.c0 + 1, p.c1)
                    if p.c1 == #code and #cn_raw == 1 and not layout.is_quanpin then
                        blocks[#blocks + 1] = {
                            is_en = false, from = p.c0, to = p.c1,
                            code_col = cn_raw .. " ", text = cn_raw,
                        }
                    else
                        return nil
                    end
                else
                    local seg_words = ps_decode.segment_words(decoded.path, decoded.raw)
                    for _, w in ipairs(seg_words) do
                        local code_parts = {}
                        for j = w.first, w.last do
                            local e = decoded.path.blocks[j].edge
                            code_parts[#code_parts + 1] = decoded.raw:sub(e.from + 1, e.to)
                        end
                        local code_col = #code_parts > 1 and table.concat(code_parts, " ")
                            or (#code_parts[1] ~= 2 and (code_parts[1] .. " ") or code_parts[1])
                        blocks[#blocks + 1] = {
                            is_en = false, from = p.c0 + w.from, to = p.c0 + w.to,
                            code_col = code_col, text = w.text, pinned = w.pinned,
                            word = w, path = decoded.path, paths = decoded.paths,
                        }
                    end
                end
            end
        end
    end
    if ps_focus > #blocks then
        ps_focus = 0
        ctx:set_property("nova_ps_focus", "")
    end
    local lines, texts = {}, {}
    for k, b in ipairs(blocks) do
        if b.is_raw_line then
            lines[#lines + 1] = b.line
            texts[#texts + 1] = b.text
        else
            local selected = (k == ps_focus)
            if b.is_en then
                local flags = "0e" .. (selected and "f" or "")
                    .. ((b.fixes and #b.fixes > 0 and not selected) and "o" or "") .. "a0"
                local row = { flags, tostring(b.from), tostring(b.to), b.code_col, b.text .. "\31" }
                if selected and not b.pending then
                    local fb = ps_decode_cn(ctx, ps_decode, layout, b.code_col, 0, #b.code_col, nil, nil)
                    if fb and fb.path.text ~= "" and fb.path.text ~= b.text then
                        row[#row + 1] = fb.path.text .. "\31\31" .. tostring(b.to) .. "\31" .. tostring(b.from)
                    end
                elseif not selected and b.fixes and #b.fixes > 0 then
                    for _, fx in ipairs(b.fixes) do row[#row + 1] = fx end
                end
                lines[#lines + 1] = table.concat(row, "\t")
                texts[#texts + 1] = b.text
            else
                local flags = (b.pinned and "1" or "0") .. (selected and "f" or "") .. "a0"
                local row = { flags, tostring(b.from), tostring(b.to), b.code_col, b.text .. "\31" }
                if selected and b.word then
                    local w = b.word
                    local seen = { [w.text] = true }
                    local alts = {}
                    for idx = 2, math.min(8, #(b.paths or {})) do
                        local other = b.paths[idx]
                        if #other.blocks == #b.path.blocks and other.tail == "" then
                            if other.blocks[w.first].edge.from == w.from and other.blocks[w.last].edge.to == w.to then
                                local sub_t = {}
                                for j = w.first, w.last do sub_t[#sub_t + 1] = other.blocks[j].text end
                                local sub = table.concat(sub_t)
                                if not seen[sub] and #alts < 8 then
                                    seen[sub] = true
                                    alts[#alts + 1] = sub
                                end
                            end
                        end
                    end
                    if #alts < 8 then
                        for _, sub in ipairs(ps_decode.word_alts(layout, b.path.blocks, w.first, w.last, seen, 8 - #alts)) do
                            alts[#alts + 1] = sub
                        end
                    end
                    for _, sub in ipairs(alts) do
                        row[#row + 1] = sub .. "\31\31" .. tostring(b.to) .. "\31" .. tostring(b.from)
                    end
                end
                lines[#lines + 1] = table.concat(row, "\t")
                texts[#texts + 1] = b.text
            end
        end
    end
    return table.concat(texts), table.concat(lines, "\n")
end

local function ps_tree_covers_chinese(tree, len)
    if not tree or tree == "" or len <= 0 then return false end
    local cur = 0
    for line in tree:gmatch("[^\n]+") do
        local flags, a, b, _, body = line:match("^([^\t]+)\t(%d+)\t(%d+)\t([^\t]+)\t(.+)$")
        local from, to = tonumber(a), tonumber(b)
        if not flags or not from or not to or from ~= cur or to <= from then return false end
        local head = flags:match("^[^a]*") or ""
        if head:find("t", 1, true) then return false end
        local text = body:match("^([^\31]*)") or ""
        if text == "" or text:match("^[%a;'/`%[]+$") then return false end
        cur = to
    end
    return cur == len
end

local function tree_has_multi_han_word(tree)
    if not tree or tree == "" then return false end
    for line in tree:gmatch("[^\n]+") do
        local flags, _, _, _, body = line:match("^([^\t]+)\t(%d+)\t(%d+)\t([^\t]+)\t(.+)$")
        if flags and body and not (flags:match("^[^a]*") or ""):find("t", 1, true) then
            local text = body:match("^([^\31]*)") or ""
            if text:find("[\228-\233]") and (utf8.len(text) or 0) >= 2 then
                return true
            end
        end
    end
    return false
end

local function tail_han_window(str, max_chars)
    if not str or str == "" or not str:find("[\228-\233]") then return "" end
    local len = utf8.len(str) or 0
    if len <= max_chars then return str end
    local off = utf8.offset(str, len - max_chars + 1)
    return off and str:sub(off) or str
end

local function effective_zh_tail(env, ctx)
    if env and env.ctx_zh_tail and env.ctx_zh_tail ~= "" then return env.ctx_zh_tail end
    if env and env.surrounding_zh and env.surrounding_zh ~= "" then return env.surrounding_zh end
    local sur = ctx and ctx.get_property and (ctx:get_property("nova_lm_surrounding") or "") or ""
    if sur == "-" then sur = "" end
    return tail_han_window(sur, 24)
end

local function is_en_streak(env, ctx)
    if not env then return false end
    if ctx and ctx.get_property then
        local reset_hit = false
        local rseq = ctx:get_property("nova_lm_reset_seq") or ""
        if rseq ~= (env.last_reset_seq or "") then
            env.last_reset_seq = rseq
            env.en_streak, env.last_en_word, env.ctx_zh_tail = 0, "", ""
            if ctx.set_property then
                ctx:set_property("nova_en_spaced", "")
                ctx:set_property("nova_after_en", "")
                ctx:set_property("nova_ctx_mode", "zh")
            end
            reset_hit = true
        end
        if (ctx:get_property("nova_lm_reset") or "") ~= "" then
            env.en_streak, env.last_en_word, env.ctx_zh_tail = 0, "", ""
            if ctx.set_property then
                ctx:set_property("nova_after_en", "")
                ctx:set_property("nova_ctx_mode", "zh")
            end
            reset_hit = true
        end
        local sur = ctx:get_property("nova_lm_surrounding") or ""
        if sur ~= "" and sur ~= (env.last_surrounding or "") then
            env.last_surrounding = sur
            env.en_streak, env.last_en_word = 0, ""
            local zh_w = sur == "-" and "" or tail_han_window(sur, 24)
            env.ctx_zh_tail = zh_w
            env.surrounding_zh = zh_w
            if ctx.set_property then
                ctx:set_property("nova_en_spaced", "")
                ctx:set_property("nova_after_en", "")
                ctx:set_property("nova_ctx_mode", "zh")
            end
            return false
        end
        if reset_hit then return false end
    end
    if (env.en_streak or 0) <= 0 then return false end
    if os.time() - (env.en_time or 0) > 15 then return false end
    local cmode = ctx and ctx.get_property and (ctx:get_property("nova_ctx_mode") or "zh") or "zh"
    if cmode == "code" then return true end
    local last = env.last_en_word or ""
    local cap_leader = last:match("^[A-Z][a-z']+$") ~= nil
        and words and words[last:lower()] == true
        and not base_proper[last:lower()] and not ext_proper[last:lower()] and not custom_proper[last:lower()]
    return env.en_streak >= 2 or EN_PHRASE_LEADERS[last] == true or EN_LOWER_PROSE_LEADERS[last] == true or cap_leader
end

local function streak_word_ok(layout, word, known)
    if EN_STREAK_EXTRA[word] or EN_STREAK_COMMON_PINYIN_ALLOW[word] then return true end
    if not known then return false end
    -- 若该词也是合法拼音音节（如 chi/wan），仅放行高频英文常用词，避免生僻英文词抢中文。
    if layout and layout.is_quanpin and qp_is_clean_word(layout, word) then return false end
    return true
end

local function init(env)
    load_words()
    env.translator = Component.Translator(env.engine, "", "script_translator@translator")
    env.en_streak = 0
    env.last_en_word = ""
    env.en_time = 0
    env.ctx_zh_tail = ""
    env.surrounding_zh = ""
    local ctx = env.engine and env.engine.context
    if ctx and ctx.property_update_notifier then
        -- nova_lm_filter 会先于 nova_english 消费并清空 nova_lm_surrounding，需在属性写入瞬间缓存中文左文窗口。
        env.en_prop_conn = ctx.property_update_notifier:connect(function(c, key)
            if key == "nova_lm_surrounding" then
                local val = c:get_property(key) or ""
                if val == "-" then
                    env.surrounding_zh = ""
                    env.ctx_zh_tail = ""
                    env.en_streak, env.last_en_word = 0, ""
                elseif val ~= "" then
                    local zh_w = tail_han_window(val, 24)
                    env.surrounding_zh = zh_w
                    env.ctx_zh_tail = zh_w
                    env.en_streak, env.last_en_word = 0, ""
                end
            elseif key == "nova_lm_reset" and (c:get_property(key) or "") ~= "" then
                env.surrounding_zh = ""
                env.ctx_zh_tail = ""
                env.en_streak, env.last_en_word = 0, ""
                if c.set_property then
                    c:set_property("nova_ctx_mode", "zh")
                    c:set_property("nova_en_spaced", "")
                    c:set_property("nova_after_en", "")
                end
            end
        end)
    end
    if ctx and ctx.commit_notifier then
        env.en_commit_conn = ctx.commit_notifier:connect(function(c)
            if c.get_property then
                env.last_reset_seq = c:get_property("nova_lm_reset_seq") or ""
                env.last_surrounding = c:get_property("nova_lm_surrounding") or ""
            end
            if c.get_option and not c:get_option("english") then
                env.en_streak, env.last_en_word = 0, ""
                if c.set_property then
                    c:set_property("nova_ctx_mode", "zh")
                    c:set_property("nova_en_spaced", "")
                    c:set_property("nova_after_en", "")
                    c:set_property("nova_after_digit", "")
                    c:set_property("nova_last_punct", "")
                end
                return
            end
            local text = c:get_commit_text() or ""
            local trimmed = text:gsub("%s+$", "")
            if c.set_property then
                c:set_property("nova_en_spaced", "")
                c:set_property("nova_after_digit", trimmed:match("%d$") and "1" or "")
                c:set_property("nova_after_en", (not trimmed:find("[\228-\233]") and trimmed:match("[A-Za-z0-9]$")) and "1" or "")
                c:set_property("nova_last_punct", "")
            end
            if trimmed == "" then return end
            local cur_mode = c.get_property and (c:get_property("nova_ctx_mode") or "zh") or "zh"
            if trimmed:match("[\n]$") or (cur_mode ~= "code" and trimmed:match("[.?!。？！]$")) then
                env.en_streak, env.last_en_word, env.ctx_zh_tail = 0, "", ""
                if c.set_property then c:set_property("nova_ctx_mode", "zh") end
                return
            end
            local has_han = trimmed:find("[\228-\233]") ~= nil
            local tail_word = trimmed:match("([A-Za-z][A-Za-z']*)$")
            -- 代码态防误触：中文句里提到 docker/git/select/class/return 不锁进 code 态；
            -- 仅在出现真实代码符号，或无中文前文（行首/纯代码句）输入代码关键字时进入 code 态。
            local has_code_sym = trimmed:find("[_=>{}%(%)%[%]<>|&;:!]") ~= nil or trimmed:find("://", 1, true) ~= nil
            local kw_at_code_start = (tail_word and CODE_KEYWORDS[tail_word:lower()])
                and ((env.ctx_zh_tail or "") == "" or cur_mode == "code")
            if not has_han and (has_code_sym or kw_at_code_start) then
                env.en_streak = math.max(1, (env.en_streak or 0) + 1)
                env.last_en_word = tail_word or trimmed
                env.en_time = os.time()
                if c.set_property then c:set_property("nova_ctx_mode", "code") end
                return
            end
            if not has_han and not tail_word and trimmed:match("^[%p%s]+$") then
                if cur_mode == "code" or cur_mode == "en_prose" then
                    env.en_time = os.time()
                    return
                end
            end
            if tail_word and not has_han then
                env.en_streak = (env.en_streak or 0) + 1
                env.last_en_word = tail_word
                env.en_time = os.time()
                if c.set_property then
                    if cur_mode == "code" then
                        c:set_property("nova_ctx_mode", "code")
                    elseif env.en_streak >= 2 or EN_PHRASE_LEADERS[tail_word] then
                        c:set_property("nova_ctx_mode", "en_prose")
                    else
                        c:set_property("nova_ctx_mode", "zh")
                    end
                end
            else
                env.en_streak, env.last_en_word = 0, ""
                if c.set_property then c:set_property("nova_ctx_mode", "zh") end
                if has_han then
                    local joined = (env.ctx_zh_tail or "") .. trimmed
                    local len = utf8.len(joined) or 0
                    if len > 12 then
                        local off = utf8.offset(joined, len - 11)
                        if off then joined = joined:sub(off) end
                    end
                    env.ctx_zh_tail = joined
                elseif trimmed:match("[，,；;]$") then
                    -- 逗号后保持近期中文窗口，避免跨小句丢失科技语境。
                end
            end
        end)
    end
end

local function fini(env)
    if env.en_prop_conn then
        env.en_prop_conn:disconnect()
        env.en_prop_conn = nil
    end
    if env.en_commit_conn then
        env.en_commit_conn:disconnect()
        env.en_commit_conn = nil
    end
end

local function func(input, env)
    local ctx = env.engine.context
    sync_plugin_en_dicts(ctx)
    local seg = not ctx.composition:empty() and ctx.composition:back() or nil
    local is_ps = seg and seg:has_tag("nova_ps") or false
    local ps_active = ctx:get_property("nova_layout_type") == "phonoshape"
    local ps_qp = ps_active and ctx:get_property("nova_ps_sp") == "quanpin"
    local ps_explicit = ps_active and (ps_qp or ctx:get_property("nova_ps_aux_mode") == "explicit")
    local ps_lower = ps_active and not ps_explicit
    local is_ps_upper = (not is_ps) and seg and seg:has_tag("uppercase") and ps_active
    local word = typed(ctx)
    if not words or not ctx:get_option("english") or not seg or seg._start ~= 0 or seg._end ~= #ctx.input
        or (not seg:has_tag("abc") and not is_ps and not is_ps_upper) or seg:has_tag("date") then
        for cand in input:iter() do yield(cand) end
        return
    end
    local en_streak_now = (is_ps or is_ps_upper) and ps_explicit and is_en_streak(env, ctx)
    local auto_space_en = en_streak_now and (ctx:get_property("nova_en_spaced") or "") == ""
    local ctx_mode_pre = (is_ps or is_ps_upper) and (ctx:get_property("nova_ctx_mode") or "zh") or "zh"
    -- 智能音形下大写起头段（L1 通用：全拼 / 双拼 explicit / 双拼 lower）：
    -- 1) 英文起头粘连小写中文（Windows11shangcainengfuxian / Costcotunhuoba）切分为混输；
    -- 2) 英文连打中的大写词（The GUI / username FROM / Iced Americano）补足被 Space 吞掉的前导空格。
    if is_ps_upper then
        local first_u
        for cand in input:iter() do
            if not first_u then
                first_u = cand
                local mixed_u
                if #word >= 6 and word:match("^[A-Z][A-Za-z0-9]*[a-z][a-z][a-z]$")
                    and not word:find("[-_.@:/]") and not words[word:lower()] and not is_mixed_case_english(word) then
                    local ok_ps, ps_decode = pcall(require, "nova_ps_decode")
                    local ps_layout = ok_ps and ps_decode and ps_decode.layout and ps_decode.layout(ctx) or nil
                    if ps_layout then
                        local mp = ps_explicit_mixed(env, ctx, ps_decode, ps_layout, word, "", {}, {}, ps_lower)
                        if mp and #mp >= 2 then
                            local cn_chars = 0
                            for _, p in ipairs(mp) do
                                if not p.en then cn_chars = cn_chars + (p.c1 - p.c0) end
                            end
                            -- 至少 4 字母中文尾段（避免把 Americano / Nintendo 等外来词末 2 字母拆成挪/多）。
                            if cn_chars >= 4 then
                                local top_u, tree_u = ps_build_mixed_tree(ctx, ps_decode, ps_layout, word, mp, "", {}, {}, 0)
                                if top_u then mixed_u = { top = top_u, tree = tree_u } end
                            end
                        end
                    end
                end
                if mixed_u then
                    ctx:set_property("nova_ps_pick", "")
                    ctx:set_property("nova_ps_orange_spans", "")
                    ctx:set_property("nova_tree", mixed_u.tree)
                    ctx:set_property("nova_tree_input", ctx.input)
                    yield(Candidate("english", seg._start, seg._end, mixed_u.top, ""))
                    if cand.text ~= mixed_u.top then yield(cand) end
                elseif auto_space_en and cand.text:match("^[A-Z][A-Za-z0-9_'-]*$") then
                    local spaced = " " .. cand.text
                    ctx:set_property("nova_tree", english_tree(word, spaced, {}, false, true))
                    ctx:set_property("nova_tree_input", ctx.input)
                    yield(Candidate("english", seg._start, seg._end, spaced, ""))
                else
                    yield(cand)
                end
            else
                yield(cand)
            end
        end
        return
    end
    if is_ps then
        local single_en_ok = en_streak_now and (word == "a" or word == "i" or (ctx_mode_pre == "code" and word:match("^[a-z]$") ~= nil))
        if not single_en_ok and not word:match("^[a-z][%a;'/`%[]+$") then
            for cand in input:iter() do yield(cand) end
            return
        end
    elseif not (word:match("^%l%l+$") or (ctx:get_option("quanpin") and word:match("^%l+'%l%l%l%l+$"))) then
        for cand in input:iter() do yield(cand) end
        return
    end
    local is_quanpin = ps_qp or (not is_ps and ctx:get_option("quanpin"))
    local ps_decode, ps_layout, ps_pair_fn
    if is_ps then
        local ok_ps, mod = pcall(require, "nova_ps_decode")
        if ok_ps and mod then
            ps_decode = mod
            ps_layout = mod.layout and mod.layout(ctx) or nil
            if not ps_qp and mod.sp_pair_to_zrm then
                ps_pair_fn = function(s) return mod.sp_pair_to_zrm(ctx, s) end
            end
        end
        if not ps_layout then
            for cand in input:iter() do yield(cand) end
            return
        end
    end
    local known = words[word] == true
    local code = ctx.input:sub(seg._start + 1, seg._end)
    local first, after = nil, 0
    for cand in input:iter() do
        if not first then
            first = cand
            local tree = ctx:get_property("nova_tree") or ""
            local chosen = chosen_in(tree)
            if cand.type == "date" or cand.type == "nova_phrase" then
                -- 首选是日期/符号/自定义短语，不插英文抢首位。
                yield(cand)
                for rest in input:iter() do yield(rest) end
                return
            end
            local pure_en, mixed_parts, attach_alt, second
            local ps_pins = is_ps and ps_parse_pins(ctx) or nil
            local ps_locks = is_ps and ps_parse_locks(ctx) or nil
            local ps_focus = is_ps and (tonumber(ctx:get_property("nova_ps_focus")) or 0) or 0
            local plain_word = word:match("^%l+$") ~= nil
            local ctx_mode = ctx:get_property("nova_ctx_mode") or "zh"
            if is_ps and not plain_word then
                if word:find("'", 1, true) and EN_CONTRACTIONS[word:lower()] then
                    pure_en = auto_space_en and (" " .. word) or word
                elseif word:match("^[a-z][A-Za-z0-9]*$") and word:find("%u")
                    and (ps_qp or not word:match("^[a-z][a-z][A-Z][A-Z]?$"))
                    and (is_mixed_case_english(word) or (ps_qp and ctx_mode == "code")) then
                    -- 纯小写开头驼峰标识符（如 activeUsers / isActive / macOS / iPadPro / iOS）：L1 通用直出英文。
                    pure_en = auto_space_en and (" " .. word) or word
                else
                    mixed_parts = ps_explicit_mixed(env, ctx, ps_decode, ps_layout, word, tree, ps_pins, ps_locks, ps_lower)
                    if not mixed_parts and ps_qp and word:match("^%l+'%l%l%l%l+$") then
                        pure_en, mixed_parts, second = quanpin_pick(env, word, tree, ps_layout)
                    end
                end
            elseif is_quanpin then
                local after_digit = is_ps and ps_qp and (ctx:get_property("nova_after_digit") or "") == "1"
                local zh_tail_now = is_ps and ps_qp and effective_zh_tail(env, ctx) or ""
                if after_digit and EN_SHORT_UNIT[word] then
                    pure_en, mixed_parts = word, nil
                elseif is_ps and ps_qp and is_kbd_mash(word) then
                    pure_en, mixed_parts = auto_space_en and (" " .. word) or word, nil
                elseif is_ps and ps_qp and (EN_STANDALONE_SHORT[word]
                    or (ctx_mode == "code" and (known or word:match("^[a-z]$") ~= nil))
                    or (en_streak_now and streak_word_ok(ps_layout, word, known))
                    or (not en_streak_now and collision_prefer_en(word, zh_tail_now))) then
                    local hit_coll = (not en_streak_now) and collision_prefer_en(word, zh_tail_now)
                    local en_txt = (word == "i" and en_streak_now and ctx_mode ~= "code") and "I"
                        or (hit_coll and collision_canon(ctx, word, ctx_mode) or canon_en_word(ctx, word, ctx_mode, false))
                    -- 英文短语连打且用户未手动敲空格时自动补前导空格，避免 Pleasereview / bigfan 粘连，也不产生双空格。
                    if auto_space_en then en_txt = " " .. en_txt end
                    pure_en, mixed_parts = en_txt, nil
                else
                    -- 全拼纯小写非完整拼音长串（如 zhegeappzaiiosshangshantui / kanimax / jirahegithubshangdepr）：
                    -- 先走统一有界中英联合切分格，避免贪心全拼吃掉英文词首字母。
                    local joint_parts
                    if is_ps and ps_qp and #word >= 4 and not known and not EN_TECH_TERMS[word]
                        and not qp_is_clean_word(ps_layout, word) then
                        joint_parts = ps_explicit_mixed(env, ctx, ps_decode, ps_layout, word, tree, ps_pins, ps_locks)
                        if joint_parts and ps_tree_covers_chinese(tree, #code) then
                            local all_verified_en = true
                            for _, p in ipairs(joint_parts) do
                                if p.en and not (words[p.en] or EN_TECH_TERMS[p.en] or EN_LOWER_ACRONYM_2[p.en]) then
                                    all_verified_en = false; break
                                end
                            end
                            if not all_verified_en then joint_parts = nil end
                        end
                    end
                    if joint_parts then
                        mixed_parts = joint_parts
                    else
                        local typo_en = is_ps and ps_qp and en_transposition_fix(ps_layout, word) or nil
                        if typo_en then
                            local norm_en = canon_en_word(ctx, typo_en, ctx_mode, false)
                            pure_en = auto_space_en and (" " .. norm_en) or norm_en
                        else
                            pure_en, mixed_parts, second = quanpin_pick(env, word, tree, ps_qp and ps_layout or nil)
                            if is_ps and ps_qp then
                                if word == "go" and known then
                                    pure_en, mixed_parts = auto_space_en and (" " .. word) or word, nil
                                elseif ps_tree_covers_chinese(tree, #code) then
                                    if pure_en and not known then
                                        if prefixes[word] then attach_alt = true end
                                        pure_en = nil
                                    end
                                    if mixed_parts then
                                        local has_dict_en = false
                                        for _, p in ipairs(mixed_parts) do
                                            if p.en and (words[p.en] or EN_TECH_TERMS[p.en]) then has_dict_en = true; break end
                                        end
                                        if not has_dict_en then mixed_parts = nil end
                                    end
                                end
                                if pure_en then
                                    local lead_sp = pure_en:sub(1, 1) == " " and " " or (auto_space_en and pure_en:match("^[A-Za-z]+$") and " " or "")
                                    local core = pure_en:gsub("^%s+", "")
                                    pure_en = lead_sp .. canon_en_word(ctx, core, ctx_mode, false)
                                elseif not mixed_parts then
                                    mixed_parts = trailing_ai_mixed(ctx, word, cand.text, ctx_mode)
                                end
                            end
                        end
                    end
                end
            elseif is_ps and ps_lower then
                -- 双拼「小写直输（lower）」L1 零冲突层：
                -- 1) 数字单位（30cm / 2.5kg / 3:30pm）、键盘乱敲（asdfghjkl）、强左文 2 键撞词（我爱用+ai / 报表+bi）；
                -- 2) 音形未能解出合法中文（tree 含 0ta0 尾串）的已知英文词（file / test / good / python / github / obsidian）；
                -- 3) 5+ 字母已知英文词且不构成合法双拼对、且音形仅凑出零散单字（如 docker->䒳樖 / python->坪姡 / linkedin->里聍嫡），
                --    以及 5+ 字母明确品牌/科技专有词（iPhone / VSCode / GitHub / macOS）；
                -- 4) 句末强左文连打 woaiysai -> 我爱用AI、含 5+ 字母品牌词混输 woysgithub -> 我用GitHub；
                -- 5) 3–4 字母能解出合法中文/小写形码的词（wopd / nire / make / code / time）严守汉字优先，英文只挂备选 #2。
                local after_digit = (ctx:get_property("nova_after_digit") or "") == "1"
                local zh_tail_now = effective_zh_tail(env, ctx)
                local covered = ps_tree_covers_chinese(tree, #code)
                if after_digit and EN_SHORT_UNIT[word] then
                    pure_en = word
                elseif is_kbd_mash(word) then
                    pure_en = word
                elseif #word == 2 and collision_prefer_en(word, zh_tail_now) then
                    pure_en = collision_canon(ctx, word, ctx_mode)
                elseif (not covered or ctx:get_property("nova_ps_is_jp") == "1") and (known or EN_TECH_TERMS[word]) then
                    pure_en = canon_en_word(ctx, word, ctx_mode, false)
                elseif #word >= 5 and (known or EN_TECH_TERMS[word]) then
                    local is_brand = EN_TECH_TERMS[word] or ext_proper[word] or custom_proper[word]
                    local valid_sp = ps_pair_fn and ps_pair_fn(word) ~= nil
                    if is_brand or (not valid_sp and not tree_has_multi_han_word(tree)) then
                        pure_en = canon_en_word(ctx, word, ctx_mode, false)
                    else
                        attach_alt = true
                    end
                else
                    if not known and #word >= 5 then
                        local l1_parts = ps_explicit_mixed(env, ctx, ps_decode, ps_layout, word, tree, ps_pins, ps_locks, true)
                        if l1_parts then
                            mixed_parts = l1_parts
                        end
                    end
                    if not mixed_parts and not covered and #word >= 5 then
                        local typo_en = en_transposition_fix(ps_layout, word)
                        if typo_en then pure_en = canon_en_word(ctx, typo_en, ctx_mode, false) end
                    end
                    if not pure_en and not mixed_parts then
                        mixed_parts = trailing_ai_mixed(ctx, word, cand.text, ctx_mode)
                    end
                    if not pure_en and not mixed_parts and known and #word >= 3 then
                        attach_alt = true
                    end
                end
            else
                local after_digit = is_ps and (ctx:get_property("nova_after_digit") or "") == "1"
                local zh_tail_now = is_ps and effective_zh_tail(env, ctx) or ""
                if after_digit and EN_SHORT_UNIT[word] then
                    pure_en = word
                elseif is_ps and is_kbd_mash(word) then
                    pure_en = auto_space_en and (" " .. word) or word
                elseif is_ps and ((ctx_mode == "code" and (known or word:match("^[a-z]$") ~= nil))
                    or (en_streak_now and streak_word_ok(ps_layout, word, known))
                    or (not en_streak_now and collision_prefer_en(word, zh_tail_now))) then
                    local hit_coll = (not en_streak_now) and collision_prefer_en(word, zh_tail_now)
                    local en_txt = (word == "i" and en_streak_now and ctx_mode ~= "code") and "I"
                        or (hit_coll and collision_canon(ctx, word, ctx_mode) or canon_en_word(ctx, word, ctx_mode, false))
                    if auto_space_en then en_txt = " " .. en_txt end
                    pure_en = en_txt
                else
                    pure_en, attach_alt = shuangpin_pick(ctx, word, ps_pair_fn)
                    if is_ps and pure_en then
                        local norm_en = canon_en_word(ctx, pure_en, ctx_mode, false)
                        pure_en = auto_space_en and (" " .. norm_en) or norm_en
                    end
                    if not known then
                        -- 双拼 explicit 优先走统一 ps_explicit_mixed（共享 ps_decode 与 EN_TECH_TERMS），失败再退回旧 shuangpin_mixed。
                        if is_ps and #word >= 4 and not (ps_pair_fn and ps_pair_fn(word)) then
                            mixed_parts = ps_explicit_mixed(env, ctx, ps_decode, ps_layout, word, tree, ps_pins, ps_locks, false)
                        end
                        local lid = quanpin.active_layout and quanpin.active_layout(ctx) or "zrm"
                        if not mixed_parts then
                            local ok, parts = pcall(shuangpin_mixed, env, word, code, lid, tree, ps_pair_fn)
                            if not ok then log.error("nova_english: " .. tostring(parts)) end
                            mixed_parts = ok and parts or nil
                        end
                        if is_ps and not pure_en and not mixed_parts and not (ps_pair_fn and ps_pair_fn(word)) then
                            local typo_en = en_transposition_fix(ps_layout, word)
                            if typo_en then
                                local norm_en = canon_en_word(ctx, typo_en, ctx_mode, false)
                                pure_en = auto_space_en and (" " .. norm_en) or norm_en
                            end
                        end
                        local bounds = not mixed_parts and not pure_en and #word == #code and shuangpin_bounds(word, lid, ps_pair_fn)
                        local text = bounds and doubtful_english(word, bounds, tree, true)
                        if text then second = { whole = text } end
                    end
                    if is_ps and not pure_en and not mixed_parts then
                        mixed_parts = trailing_ai_mixed(ctx, word, cand.text, ctx_mode)
                    end
                end
            end
            local pins
            if is_ps then
                if mixed_parts then
                    if ps_qp and mixed_parts[1] and mixed_parts[1].r0 ~= nil then
                        for _, p in ipairs(mixed_parts) do
                            p.c0, p.c1 = p.r0, p.r1
                        end
                    end
                    if not ps_pins_fit(ps_pins, mixed_parts) then
                        yield(cand)
                        for rest in input:iter() do yield(rest) end
                        return
                    end
                elseif pure_en then
                    if not ps_pins_fit(ps_pins, { { en = pure_en, c0 = 0, c1 = #code } }) then
                        yield(cand)
                        for rest in input:iter() do yield(rest) end
                        return
                    end
                elseif chosen then
                    yield(cand)
                    for rest in input:iter() do yield(rest) end
                    return
                end
                if #ps_pins > 0 then second = nil end
            else
                -- 用户在树里选过字：只留和选过的字合得上的英文段，不再另给写法。英文词后面错开一位的中文，
                -- 上游对不上选过的字、树里不标，所以看选词记录。
                if mixed_parts then
                    pins = user_pins(ctx, code)
                    if #pins == 0 or not pins_fit(pins, mixed_parts) then pins = nil end
                end
                if chosen and not pins then
                    yield(cand)
                    for rest in input:iter() do yield(rest) end
                    return
                end
                if pins then second = nil end
            end
            if second and second.whole then second = second.whole
            elseif second and not mixed_parts then second = second_text(second, cand.text)
            elseif second then second = second.text end
            if mixed_parts then
                local top, new_tree
                if is_ps then
                    for _, p in ipairs(mixed_parts) do
                        if p.en and not p.pending then
                            p.en = canon_en_word(ctx, p.en, ctx_mode, true)
                        end
                    end
                    top, new_tree = ps_build_mixed_tree(ctx, ps_decode, ps_layout, code, mixed_parts, tree, ps_pins, ps_locks, ps_focus)
                    if not top then
                        yield(cand)
                        for rest in input:iter() do yield(rest) end
                        return
                    end
                    ctx:set_property("nova_ps_pick", "")
                    ctx:set_property("nova_ps_orange_spans", "")
                else
                    -- 半截英文词只给这一步看：下一键接着用上游这一步的树（nova_sentences 的 nova_tree_base），中文不跟着它变。
                    -- 选字不改输入串，所以每次都重存；末尾单键简拼（nova_qp_tail）存的是猜字之前的树，不覆盖。
                    if mixed_parts[#mixed_parts].pending and ctx:get_property("nova_qp_tail") ~= ctx.input then
                        ctx:set_property("nova_tree_base", tree)
                        ctx:set_property("nova_tree_base_for", ctx.input)
                    end
                    top, new_tree = build_mixed_tree(env, ctx, code, mixed_parts, tree, pins)
                end
                if second then new_tree = with_second(new_tree, #code, second) end
                ctx:set_property("nova_tree", new_tree)
                ctx:set_property("nova_tree_input", ctx.input)
                yield(Candidate("english", seg._start, seg._end, top, ""))
                if second then yield(Candidate("english", seg._start, seg._end, second, "")) end
                if cand.text ~= top and cand.text ~= second then yield(cand) end
                for rest in input:iter() do
                    if rest.text ~= top and rest.text ~= second then yield(rest) end
                end
                if known and top ~= word then yield(Candidate("english", seg._start, seg._end, word, "")) end
                return
            end
            if pure_en then
                local alts = {}
                if cand.text ~= pure_en then alts[1] = cand.text end
                if is_ps then
                    local core_en = pure_en:gsub("^%s+", "")
                    if core_en ~= word and cand.text ~= word then
                        alts[#alts + 1] = word
                    end
                end
                local en_focused = false
                if is_ps then
                    if ps_focus == 1 then
                        en_focused = true
                    elseif ps_focus > 1 then
                        ctx:set_property("nova_ps_focus", "")
                    end
                    ctx:set_property("nova_ps_pick", "")
                    ctx:set_property("nova_ps_orange_spans", "")
                end
                ctx:set_property("nova_tree", english_tree(code, pure_en, alts, en_focused, is_ps))
                ctx:set_property("nova_tree_input", ctx.input)
                yield(Candidate("english", seg._start, seg._end, pure_en, ""))
                if cand.text ~= pure_en then yield(cand) end
                for rest in input:iter() do
                    if rest.text ~= pure_en then yield(rest) end
                end
                return
            end
            if second and second ~= cand.text then
                ctx:set_property("nova_tree", with_second(tree, #code, second))
                yield(cand)
                yield(Candidate("english", seg._start, seg._end, second, ""))
                for rest in input:iter() do
                    if rest.text ~= second then yield(rest) end
                end
                return
            end
            if attach_alt then
                local ok, new_tree = pcall(tree_alts.inject_whole, tree, #code, { word }, {
                    mount = "overview",
                    position = "tail",
                })
                if ok and new_tree then
                    ctx:set_property("nova_tree", new_tree)
                elseif not ok then
                    log.error("nova_english: " .. tostring(new_tree))
                end
            end
            yield(cand)
        else
            if known and after == 0 then yield(Candidate("english", seg._start, seg._end, word, "")) end
            after = after + 1
            if not known or cand.text ~= word then yield(cand) end
        end
    end
    if not known then return end
    -- 没有候选：英文是唯一的候选。只有一条中文候选时英文补在它后面。
    if not first then
        ctx:set_property("nova_tree", english_tree(code, word, {}))
        ctx:set_property("nova_tree_input", ctx.input)
        yield(Candidate("english", seg._start, seg._end, word, ""))
    elseif after == 0 then
        yield(Candidate("english", seg._start, seg._end, word, ""))
    end
end

-- nova_english_tr、nova_phrases 共用：整串是不是英文词。
local function has(word)
    load_words()
    return words and words[word] == true or false
end

-- 音形段只要开启中英混输就放行：explicit/quanpin 走完整 L1+L2，lower 走 L1 零冲突层，严守小写形码优先。
local function tags_match(seg, env)
    if not seg:has_tag("nova_ps") then return true end
    local ctx = env.engine.context
    sync_plugin_en_dicts(ctx)
    return ctx.get_option ~= nil and ctx:get_option("english")
end

-- 供 nova_phonoshape 简拼入口判断：避免把已知英文词（file/test/python/docker/github/iphone）劫持为纯简拼。
local function is_known_en(ctx, raw)
    if type(raw) ~= "string" or #raw < 3 or raw:find("[^A-Za-z]") then return false end
    load_words()
    if ctx then sync_plugin_en_dicts(ctx) end
    local w = raw:lower()
    return (words and words[w] == true)
        or EN_TECH_TERMS[w] == true
        or ext_proper[w] ~= nil
        or custom_proper[w] ~= nil
end

return { init = init, fini = fini, func = func, typed = typed, has = has, is_known_en = is_known_en, tags_match = tags_match }
