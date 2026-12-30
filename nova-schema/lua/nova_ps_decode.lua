-- 音形专用只读词典。按首两个音节分页；所有会话共用一份有界缓存。
local M = {}
local keymaps = {}
local learned = require("nova_learned")
local dicts = require("nova_dicts")
local index, lex, pages, order, tables = nil, nil, {}, {}, {}
local names, name_prefix, syllables = {}, {}, {}
local plugin_gen_seen = nil
local function init()
    if index then return true end
    local dir = rime_api.get_shared_data_dir()
    local root = dir .. "/nova_aux/phonoshape."
    local f = io.open(root .. "idx", "rb")
    if not f then return false end
    local data = f:read("a")
    f:close()
    if not data or data=="" then return false end
    -- Only the s rows are needed. Do not initialize ordinary-session
    -- bigrams, spelling correction, fuzzy tables or plugin state here.
    f = io.open(dir .. "/nova_quanpin.txt", "r")
    if not f then return false end
    for line in f:lines() do
        if line:sub(1,2)=="b\t" then break end
        local py,z=line:match("^s\t(%l+)\t(%l%l)\t")
        if py then syllables[py]=z end
    end
    f:close()
    lex = io.open(root .. "lex", "rb")
    if not lex then return false end
    index = data
    f=io.open(root.."names","r")
    if f then
        for line in f:lines() do
            local z,text=line:match("^(%l+)\t([^\t]+)$")
            if z and #z>=6 and #z<=16 and utf8.len(text)==#z/2 then
                local set=names[z] or {}
                set[#set+1]=text
                names[z]=set
                for j=4,#z-2,2 do name_prefix[z:sub(1,j)]=true end
            end
        end
        f:close()
    end
    return true
end

-- The on-disk index is sorted by ASCII key. Search byte offsets in the
-- original string instead of allocating a table per row on the first key.
local function position(key)
    local lo,hi=1,#index+1
    while lo<hi do
        local mid=(lo+hi)//2
        local at=(index:find("\n",mid,true) or #index)+1
        if at>=hi then at=lo end
        local k,off,size,next_at=index:match("^(%l+)\t(%d+)\t(%d+)\r?\n?()",at)
        if not k then return end
        if k==key then return tonumber(off),tonumber(size) end
        if k<key then lo=next_at else hi=at end
    end
end

-- Internal test seam: compare every sorted row with its seek position.
M._position=position

local function page(key)
    if pages[key]~=nil then return pages[key] or nil end
    local off,size=position(key)
    if #order>=1024 then pages[table.remove(order,1)]=nil end
    order[#order+1]=key
    if not off then pages[key]=false;return end
    lex:seek("set",off)
    local data=lex:read(size)
    local t = {prefix = {}}
    for code, entries in data:gmatch("(%l+)\t([^\n]+)") do
        t[code] = entries
        for i = 4, #code-2, 2 do t.prefix[code:sub(1,i)] = true end
    end
    pages[key]=t
    return t
end

local function lookup(code)
    local bucket = page(code:sub(1,4))
    local hits = bucket and bucket[code]
    if type(hits) == "string" then
        local words = {}
        for text, freq in hits:gmatch("([^\t]+):(%d+)") do
            words[#words+1] = {text, tonumber(freq)}
        end
        bucket[code], hits = words, words
    end
    return hits, bucket and bucket.prefix[code]
end

local function norm_dir(dir)
    if not dir or dir == "" then return nil end
    return dir:match("[/\\]$") and dir or (dir .. "/")
end

local function safe_id(id)
    return type(id) == "string" and id:match("^[a-z0-9][a-z0-9_-]*$") ~= nil
end

local function plugin_dirs(ctx, id, explicit_dir)
    local out = {}
    local d = norm_dir(explicit_dir)
    if d then out[#out+1] = d end
    if safe_id(id) then
        local udir = norm_dir(rime_api.get_user_data_dir and rime_api.get_user_data_dir())
        if udir then out[#out+1] = udir .. "plugins/" .. id .. "/" end
        local sdir = norm_dir(rime_api.get_shared_data_dir and rime_api.get_shared_data_dir())
        if sdir then out[#out+1] = sdir .. "plugins/" .. id .. "/" end
    end
    return out
end

local function read_aux_table(ctx, aux_id, explicit_dir)
    local dir_key = (explicit_dir or "") .. "|" .. aux_id
    if tables[dir_key] ~= nil then return tables[dir_key] or nil end
    local candidates = { aux_id }
    if not aux_id:match("^aux%-") then candidates[#candidates+1] = "aux-" .. aux_id end
    for _, cid in ipairs(candidates) do
        for _, base in ipairs(plugin_dirs(ctx, cid, explicit_dir)) do
            local f = io.open(base .. "codes.tsv", "r")
            if f then
                local t, first = {}, {}
                for line in f:lines() do
                    local c, codes = line:match("^([^\t]+)\t([a-z,]+)")
                    if c then
                        t[c] = "," .. codes
                        first[c] = codes:match("^([a-z]+)")
                    end
                end
                f:close()
                tables[dir_key] = { map = t, first = first, id = cid }
                return tables[dir_key]
            end
        end
    end
    tables[dir_key] = false
    return nil
end

local function read_sp_table(ctx, sp_id, explicit_dir)
    local dir_key = (explicit_dir or "") .. "|" .. sp_id
    if keymaps[dir_key] ~= nil then return keymaps[dir_key] or nil end
    for _, base in ipairs(plugin_dirs(ctx, sp_id, explicit_dir)) do
        local f = io.open(base .. "keys.tsv", "r")
        if f then
            local map, has_semi, ini_counts, fin_sets = {}, false, {}, {}
            for line in f:lines() do
                local pair, py = line:match("^([a-z;][a-z;])\t([a-z]+)")
                if pair then
                    map[pair] = py
                    if pair:find(";", 1, true) then has_semi = true end
                    local k1, k2 = pair:sub(1, 1), pair:sub(2, 2)
                    local ini = py:match("^[zcs]h") or py:match("^[bpmfdtnlgkhjqxrzcsyw]")
                    if ini then
                        local bucket = ini_counts[k1] or {}
                        ini_counts[k1] = bucket
                        bucket[ini] = (bucket[ini] or 0) + 1
                        local fin = py:sub(#ini + 1)
                        local fset = fin_sets[k2] or {}
                        fin_sets[k2] = fset
                        fset[fin] = true
                    end
                end
            end
            f:close()
            if not has_semi then
                local mf = io.open(base .. "manifest.yaml", "r")
                if mf then
                    local body = mf:read("a") or ""
                    mf:close()
                    if body:match("\nsemicolon:%s*true") or body:match("^semicolon:%s*true") then
                        has_semi = true
                    end
                end
            end
            local initial_map, initial_syl, finals_map = {}, {}, {}
            for k1, bucket in pairs(ini_counts) do
                local best_i, best_n = nil, 0
                for ini, n in pairs(bucket) do
                    if n > best_n or (n == best_n and (not best_i or ini < best_i)) then
                        best_i, best_n = ini, n
                    end
                end
                if best_i then
                    initial_syl[k1] = best_i
                    initial_map[k1] = best_i == "zh" and "v" or best_i == "ch" and "i" or best_i == "sh" and "u" or best_i
                end
            end
            for k2, fset in pairs(fin_sets) do
                local list = {}
                for fin in pairs(fset) do list[#list + 1] = fin end
                table.sort(list)
                finals_map[k2] = list
            end
            keymaps[dir_key] = {
                map = map, has_semi = has_semi,
                initial_map = initial_map, initial_syl = initial_syl, finals_map = finals_map,
            }
            return keymaps[dir_key]
        end
    end
    keymaps[dir_key] = false
    return nil
end

local VALID_LEADS = { [""]=true, [";"]=true, ["["]=true, ["/"]=true }

-- 全拼常见别名（与 nova_quanpin.lua 保持一致）。
local SYLL_ALIAS = { nue = "nve", lue = "lve" }
for _, initial in ipairs({ "j", "q", "x", "y" }) do
    for _, final in ipairs({ "", "e", "an", "n" }) do
        SYLL_ALIAS[initial .. "v" .. final] = initial .. "u" .. final
    end
end

-- 全拼智能音形专用：13 组无歧义 C+o -> C+uo 省介音简化（这些 C+o 均非合法拼音音节）。
local QP_SHORTHAND_UO = {
    ["do"] = "duo", to = "tuo", no = "nuo", go = "guo", ko = "kuo", ho = "huo",
    zo = "zuo", co = "cuo", so = "suo", zho = "zhuo", cho = "chuo", sho = "shuo", ro = "ruo",
}
M.QP_SHORTHAND_UO = QP_SHORTHAND_UO

-- 全拼智能音形专用：高频单编辑合法音节软纠错表（仅在多音节整句、无辅码/无 pin 且原读法非高频常见词时生效）。
-- ou<->uo 换序双向；缺介音/缺元音仅做短->长单向（避免把「开水/淡水/自救/游学」反向删字改错）。
local QP_SOFT_TYPO = {}
local function add_soft_dir(a, b)
    local list = QP_SOFT_TYPO[a]
    if not list then list = {}; QP_SOFT_TYPO[a] = list end
    for _, v in ipairs(list) do if v == b then return end end
    list[#list + 1] = b
end
for _, pair in ipairs({
    { "gou", "guo" }, { "kou", "kuo" }, { "hou", "huo" }, { "zou", "zuo" }, { "cou", "cuo" },
    { "sou", "suo" }, { "dou", "duo" }, { "tou", "tuo" }, { "rou", "ruo" },
    { "zhou", "zhuo" }, { "chou", "chuo" }, { "shou", "shuo" },
}) do
    add_soft_dir(pair[1], pair[2])
    add_soft_dir(pair[2], pair[1])
end
for _, pair in ipairs({
    { "yu", "you" },
    { "su", "suo" }, { "du", "duo" }, { "tu", "tuo" }, { "gu", "guo" }, { "ku", "kuo" },
    { "hu", "huo" }, { "zu", "zuo" }, { "cu", "cuo" }, { "lu", "luo" }, { "ru", "ruo" },
    { "zhu", "zhuo" }, { "chu", "chuo" }, { "shu", "shuo" },
    { "hun", "huan" }, { "gun", "guan" }, { "kun", "kuan" }, { "zhun", "zhuan" },
    { "chun", "chuan" }, { "shun", "shuan" }, { "dun", "duan" }, { "tun", "tuan" },
    { "lun", "luan" }, { "zun", "zuan" }, { "cun", "cuan" }, { "sun", "suan" }, { "run", "ruan" },
    { "shi", "shui" }, { "ji", "jiu" }, { "di", "dui" }, { "ti", "tui" },
    { "li", "liu" }, { "xi", "xue" }, { "qi", "qiu" },
}) do
    add_soft_dir(pair[1], pair[2])
end

-- QWERTY 物理邻键表，用于双拼「大写或其它」模式下的硬错键纠错。
local ADJ = {
    q="wa", w="qase", e="wsdr", r="edft", t="rfgy", y="tghu", u="yhji", i="ujko", o="iklp", p="ol;",
    a="qwsz", s="qwedxza", d="werfcxs", f="ertgvcd", g="rtyhbvf", h="tyujnbg", j="yuikmnh", k="uiolm,j", l="iop;k",
    z="asx", x="zsdc", c="xdfv", v="cfgb", b="vghn", n="bhjm", m="njk",
}

local EN_SHORT_GUARD = {}
for w in ("in on or is it if of at as up by my we be am us ok go " ..
          "the for not and but are was has had out big new now way day may say see try use " ..
          "run fix log bug app api url cli sql css pdf ppt csv dev doc git npm ssh vim mac win ios " ..
          "ddl fyi wfh tbd btw asap"):gmatch("%S+") do
    EN_SHORT_GUARD[w] = true
end

local QP_INIT_2 = { zh = true, ch = true, sh = true }

local function fuzzy_enabled(groups, enabled)
    if not groups or groups == "" then return true end
    if not enabled then return false end
    for g in groups:gmatch("[^,]+") do
        if not enabled[g] then return false end
    end
    return true
end

function M.layout(ctx)
    local sp, aux = ctx:get_property("nova_ps_sp"), ctx:get_property("nova_ps_aux")
    if not safe_id(sp) or not safe_id(aux) or not init() then return end
    local gen = ctx:get_property("nova_plugins_gen") or ""
    if plugin_gen_seen ~= gen then
        tables, keymaps = {}, {}
        plugin_gen_seen = gen
    end
    local aux_entry = read_aux_table(ctx, aux, ctx:get_property("nova_ps_aux_dir"))
    if not aux_entry then return end
    local aux_id = aux_entry.id or (aux:match("^aux%-") and aux or ("aux-" .. aux))
    local aux_short = aux_id:match("^aux%-(.+)$") or aux_id
    local is_quanpin = sp == "quanpin"
    local sp_entry, qp_table, qp_fuzzy
    local has_fuzzy_cfg = (ctx:get_property("nova_fuzzy") or "") ~= ""
        or (ctx:get_property("nova_algebra_dirs") or "") ~= ""
    if is_quanpin then
        local ok_qp, qp = pcall(require, "nova_quanpin")
        if not ok_qp or not qp._load then return end
        qp_table = qp._load()
        if not qp_table then return end
        local g = qp._groups and qp._groups(ctx) or nil
        if g and next(g) then qp_fuzzy = g end
    else
        sp_entry = read_sp_table(ctx, sp, ctx:get_property("nova_ps_sp_dir"))
        if not sp_entry then return end
        if has_fuzzy_cfg then
            local ok_qp, qp = pcall(require, "nova_quanpin")
            if ok_qp and qp._load then
                qp_table = qp._load()
                local g = qp_table and qp._groups and qp._groups(ctx) or nil
                if g and next(g) then qp_fuzzy = g end
            end
        end
    end
    -- 全拼固定「大写或其它」（explicit）；双拼未下发 nova_ps_aux_mode 时保持兼容默认 lower。
    local raw_mode = ctx:get_property("nova_ps_aux_mode") or ""
    local mode = (is_quanpin or raw_mode == "explicit") and "explicit" or "lower"
    local raw_lead = ctx:get_property("nova_ps_lead") or ""
    local has_semi = (not is_quanpin) and sp_entry.has_semi or false
    local lead = (mode == "explicit" and VALID_LEADS[raw_lead]) and raw_lead or ""
    if lead == ";" and has_semi then lead = "" end
    local postfix_slash = not (mode == "explicit" and lead == "/")
    return {name=sp .. ":" .. aux_short, sp_id=sp, aux_id=aux_id, is_quanpin=is_quanpin,
            sp=sp_entry and sp_entry.map or nil, has_semi=has_semi,
            initial_map=sp_entry and sp_entry.initial_map or nil,
            initial_syl=sp_entry and sp_entry.initial_syl or nil,
            finals_map=sp_entry and sp_entry.finals_map or nil,
            qp=qp_table, fuzzy=qp_fuzzy,
            english_on=(ctx.get_option and ctx:get_option("english")) and true or false,
            jianpin_on=(ctx.get_option and ctx:get_option("jianpin")) and true or false,
            typo_on=(ctx.get_option and ctx:get_option("typo_correct")) and true or false,
            aux=aux_entry.map, aux_first=aux_entry.first,
            codes=syllables, mode=mode, lead=lead, postfix_slash=postfix_slash}
end

-- 判断一条路径是否为纯拼音无辅码、无固定字、无纠错边（同时适配双拼和全拼）。
function M.is_pure(path)
    if not path or path.tail ~= "" or not path.blocks or #path.blocks == 0 then return false end
    for _, b in ipairs(path.blocks) do
        local e = b.edge
        if not e or e.aux ~= "" or e.pin or e.typo then return false end
    end
    return true
end

-- 供候选注释插件按当前智能音形码表实时查单字辅助码。
function M.aux_code(ctx, ch)
    local layout = M.layout(ctx)
    return layout and layout.aux_first and layout.aux_first[ch] or nil
end

-- 供中英混输按当前智能音形双拼表校验两两对齐串并转为标准自然码。
function M.sp_pair_to_zrm(ctx, raw)
    if not raw or raw == "" or #raw % 2 ~= 0 then return nil end
    local layout = M.layout(ctx)
    if not layout or layout.is_quanpin or not layout.sp then return nil end
    local out = {}
    for i = 1, #raw, 2 do
        local py = layout.sp[raw:sub(i, i + 1)]
        local z = py and layout.codes[py]
        if not z then return nil end
        out[#out+1] = z
    end
    return table.concat(out)
end

local function matches(layout, edge, ch)
    return (not edge.pin or edge.pin == ch) and
        (edge.aux == "" or (layout.aux[ch] or ""):find("," .. edge.aux, 1, true))
end

local function allow(layout,parts,text)
    if utf8.len(text)~=#parts then return false end
    local i=0
    for _,cp in utf8.codes(text) do
        i=i+1
        if not matches(layout,parts[i],utf8.char(cp)) then return false end
    end
    return true
end

-- 查询某音节串下指定词的词典频次（供主行分词合并词块用）。
function M.word_freq(z, text)
    local hits = lookup(z)
    if not hits then return 0 end
    for _, v in ipairs(hits) do
        if v[1] == text then return v[2] end
    end
    return 0
end

-- 检查音节 z 下是否存在匹配辅码 aux 的合法汉字（供中英混输区分真双辅码与 2 位全大写英文缩写如 zhegePR）。
function M.has_aux_match(layout, z, aux)
    if not layout or not layout.aux or not z or not aux or aux == "" then return true end
    local list = lookup(z)
    if not list then return false end
    local pat = "," .. aux
    for _, v in ipairs(list) do
        if (layout.aux[v[1]] or ""):find(pat, 1, true) then return true end
    end
    return false
end

-- 枚举词块区间 blocks[first..last] 的合法同音词备选（严格满足区间内每字的辅码与 pin 约束；ignore_pin=true 时忽略 pin，仅按辅码过滤）。
function M.word_alts(layout, blocks, first, last, exclude, limit, ignore_pin)
    limit = limit or 8
    local n = last - first + 1
    if n < 1 then return {} end
    local parts, codes = {}, {}
    for i = first, last do
        local e = blocks[i].edge
        parts[#parts + 1] = e
        codes[#codes + 1] = e.z
    end
    local z = table.concat(codes)
    if z:find("[^a-z]") then return {} end
    local out, seen = {}, {}
    if exclude then
        if type(exclude) == "table" then
            for k in pairs(exclude) do seen[k] = true end
        else
            seen[exclude] = true
        end
    end
    local function push(text)
        if not text or seen[text] or #out >= limit then return end
        seen[text] = true
        out[#out + 1] = text
    end
    local function match_edge(edge, ch)
        if ignore_pin then
            return edge.aux == "" or (layout.aux[ch] or ""):find("," .. edge.aux, 1, true)
        end
        return matches(layout, edge, ch)
    end
    local function allow_word(text)
        if not ignore_pin then return allow(layout, parts, text) end
        if utf8.len(text) ~= #parts then return false end
        local i = 0
        for _, cp in utf8.codes(text) do
            i = i + 1
            if not match_edge(parts[i], utf8.char(cp)) then return false end
        end
        return true
    end
    if n == 1 then
        if not ignore_pin then
            for _, v in ipairs(parts[1].chars or {}) do
                push(v[1])
                if #out >= limit then break end
            end
        end
        if #out < limit then
            for _, v in ipairs(lookup(z) or {}) do
                if match_edge(parts[1], v[1]) then push(v[1]) end
                if #out >= limit then break end
            end
        end
        return out
    end
    for _, item in ipairs(learned.lookup(z) or {}) do
        if not item.rejected and allow_word(item.text) then push(item.text) end
        if #out >= limit then return out end
    end
    for _, v in ipairs(lookup(z) or {}) do
        if allow_word(v[1]) then push(v[1]) end
        if #out >= limit then return out end
    end
    for _, name in ipairs(names[z] or {}) do
        if allow_word(name) then push(name) end
        if #out >= limit then return out end
    end
    for _, item in ipairs(dicts.lookup(z) or {}) do
        if allow_word(item[1]) then push(item[1]) end
        if #out >= limit then return out end
    end
    return out
end

-- 把逐字 path.blocks 按词典分词合并成自然的词块列表（供树状面板主行与底部编码分组渲染）。
function M.segment_words(path, raw)
    local blocks = path and path.blocks
    local n = blocks and #blocks or 0
    if n == 0 then return {} end
    -- 用词典做 O(4n) 轻量 DP 分词，合并「暂时」「得到」「一些」「想法」等常见多字词；
    -- 不跨越用户显式隔音符 ' 或带多候选的显式辅助码单字。
    local dp = { [0] = { score = 0 } }
    for j = 1, n do
        local best_sc, best_i = -1e18, j
        local max_l = math.min(4, j)
        for l = 1, max_l do
            local i = j - l + 1
            local ok = true
            local jp_grp = blocks[i].edge.jp_group
            local same_jp = jp_grp ~= nil
            local first_hard = blocks[i].edge.pin ~= nil and not blocks[i].edge.soft_pin
            if l > 1 then
                for k = i, j do
                    local e = blocks[k].edge
                    if e.span_pin then ok = false; break end
                    if (e.pin ~= nil and not e.soft_pin) ~= first_hard then ok = false; break end
                    if e.force and e.aux ~= "" and #(e.chars or {}) > 1 then ok = false; break end
                    if e.jp_group ~= jp_grp then ok = false; break end
                    if k < j and raw and raw:sub(e.to, e.to) == "'" and not same_jp then ok = false; break end
                end
            end
            if ok then
                local sc
                if l == 1 then
                    local e = blocks[j].edge
                    local f = e.span_pin and 1000000 or M.word_freq(e.z, blocks[j].text)
                    sc = dp[i - 1].score - 19.5 + math.log(1 + f)
                elseif same_jp then
                    sc = dp[i - 1].score - 14.0 + math.log(1 + 50000)
                else
                    local z, txt = "", ""
                    for k = i, j do
                        z = z .. blocks[k].edge.z
                        txt = txt .. blocks[k].text
                    end
                    local f = M.word_freq(z, txt)
                    if f == 0 and learned.active(z, txt) then f = 50000 end
                    if f > 0 then
                        sc = dp[i - 1].score - 16.0 + math.log(1 + f)
                    end
                end
                if sc and sc > best_sc then
                    best_sc, best_i = sc, i
                end
            end
        end
        dp[j] = { score = best_sc, prev = best_i - 1 }
    end
    local rev = {}
    local idx = n
    while idx > 0 do
        local first = dp[idx].prev + 1
        rev[#rev + 1] = { first = first, last = idx }
        idx = first - 1
    end
    local out = {}
    for i = #rev, 1, -1 do
        local s = rev[i]
        local parts, zparts = {}, {}
        local pinned = true
        local force_aux = false
        for j = s.first, s.last do
            local b = blocks[j]
            parts[#parts + 1] = b.text
            zparts[#zparts + 1] = b.edge.z
            if not b.edge.pin or b.edge.soft_pin then pinned = false end
            if b.edge.force and b.edge.aux ~= "" then force_aux = true end
        end
        out[#out + 1] = {
            first = s.first, last = s.last,
            from = blocks[s.first].edge.from, to = blocks[s.last].edge.to,
            text = table.concat(parts), z = table.concat(zparts),
            pinned = pinned, force_aux = force_aux,
        }
    end
    return out
end

-- 给定音节起点 pos、音节长度 py_len、目标自然码 z 和基础代价 base_cost，生成带辅助码尾巴的边。
local function emit_aux_edges(layout, raw, pos, py_len, z, base_cost, pins, out, is_typo, is_fuzzy, is_soft)
    local list = lookup(z)
    if not list then return end
    local rest = raw:sub(pos+py_len+1)
    local lead = layout.lead or ""
    local explicit_only = layout.mode == "explicit"
    local postfix_slash = layout.postfix_slash ~= false
    local first_ch = rest:sub(1,1)
    local tick = first_ch == "`" or (lead ~= "" and first_ch == lead)
    if tick then rest = rest:sub(2) end
    local upper = not tick and rest:match("^%u") ~= nil
    local explicit = upper or tick
    if is_soft and explicit then return end
    local max = is_soft and 0 or #(rest:match(upper and "^%u%u?" or "^%l%l?") or "")
    local lo = upper and max or (tick and 1 or 0)
    for n = lo, max do
        local aux = rest:sub(1,n):lower()
        local at = pos+py_len+n+(tick and 1 or 0)
        local mark = raw:sub(at+1,at+1)
        local is_postfix_slash = postfix_slash and mark == "/"
        local stop = at + ((mark=="'" or is_postfix_slash) and 1 or 0)
        local valid = (not is_postfix_slash or n > 0) and not (tick and n == 0)
        if is_soft and is_postfix_slash then valid = false end
        -- 「大写或其它」模式以及模糊音边上，关闭无引导小写自动猜辅码（保留后置 / 强制补码），
        -- 避免 lower 模式下模糊音边吞并悬挂尾键导致精确读音整页消失。
        if (explicit_only or is_fuzzy) and not explicit and n > 0 and not is_postfix_slash then valid = false end
        for p, pin in pairs(pins) do
            if pos < pin.to and stop > p and (p ~= pos or stop ~= pin.to) then valid=false end
        end
        if valid then
            local e = {from=pos,to=stop,py_len=py_len,z=z,aux=aux,force=explicit or is_postfix_slash,
                       slash=is_postfix_slash,typo=is_typo or false,soft=is_soft or false,
                       pin=pins[pos] and pins[pos].text,soft_pin=pins[pos] and pins[pos].soft or false,chars={}}
            for _, word in ipairs(list) do
                if matches(layout,e,word[1]) then
                    e.chars[#e.chars+1] = word
                    if #e.chars == 12 then break end
                end
            end
            if #e.chars > 0 then
                -- A selective shape is stronger evidence than a common radical.
                local discount = n>0 and math.min(0.42,0.10*math.log(#list/#e.chars)) or 0
                e.cost = (e.force and 0 or n*1.65-discount) + base_cost
                out[#out+1]=e
            end
        end
    end
end

-- 全拼变长音节边（含别名、13 组省介音简化、11 对内置模糊音、全拼纠错表与受控合法音节软纠错）。
local function edges_quanpin(layout, raw, pos, pins)
    local out = {}
    local T = layout.qp
    if not T then return out end
    local fuzzy = layout.fuzzy
    local rem = #raw - pos
    local max_len = math.min(rem, math.max(T.maxl or 6, T.maxfix or 6, T.maxfuzzy or 6))
    local allow_soft = layout.typo_on and #raw >= 4 and not (pins and pins[pos])
    local seen = {}
    local function add(py_len, z, base_cost, is_typo, is_fuzzy, is_soft)
        local k = py_len .. ":" .. z
        local prev = seen[k]
        if prev and prev <= base_cost then return end
        seen[k] = base_cost
        emit_aux_edges(layout, raw, pos, py_len, z, base_cost, pins, out, is_typo, is_fuzzy, is_soft)
    end
    for len = 1, max_len do
        local chunk = raw:sub(pos + 1, pos + len)
        if not chunk:match("^[a-z]+$") then break end
        local canon = SYLL_ALIAS[chunk] or chunk
        local z = T.code[canon]
        local standalone_en = layout.english_on and pos == 0 and len == #raw and EN_SHORT_GUARD[chunk]
        if z then
            add(len, z, 0, false, false, false)
            if fuzzy and T.fuzzy and T.fuzzy[canon] then
                for _, alt in ipairs(T.fuzzy[canon]) do
                    if fuzzy_enabled(alt.groups, fuzzy) then
                        local az = T.code[alt.alt]
                        if az then add(len, az, 1.5 * (alt.cost or 1), false, true, false) end
                    end
                end
            end
            if allow_soft and QP_SOFT_TYPO[canon] then
                for _, alt_py in ipairs(QP_SOFT_TYPO[canon]) do
                    local az = T.code[alt_py]
                    if az then add(len, az, 5.2, true, false, true) end
                end
            end
        elseif layout.typo_on and QP_SHORTHAND_UO[chunk] and not standalone_en then
            local sh = QP_SHORTHAND_UO[chunk]
            local sz = T.code[sh]
            if sz then
                add(len, sz, 1.2, false, false, false)
                if fuzzy and T.fuzzy and T.fuzzy[sh] then
                    for _, alt in ipairs(T.fuzzy[sh]) do
                        if fuzzy_enabled(alt.groups, fuzzy) then
                            local az = T.code[alt.alt]
                            if az then add(len, az, 1.2 + 1.5 * (alt.cost or 1), false, true, false) end
                        end
                    end
                end
            end
        elseif not standalone_en then
            if fuzzy and T.fuzzy_typo and T.fuzzy_typo[chunk] then
                for _, item in pairs(T.fuzzy_typo[chunk]) do
                    if fuzzy_enabled(item.groups, fuzzy) then
                        local az = T.code[item.target]
                        if az then add(len, az, 2.0 * (item.cost or 1), false, true, false) end
                    end
                end
            end
            -- 末尾半截合法音节前缀（T.lp[chunk]）当没打完不纠，与 nova_quanpin 原则一致。
            -- 同时禁止单音节纠错表吞并「双声母简拼 + 完整音节」（如 zhge -> zhe 吞掉 ge，漏出「这个」）。
            local is_init_plus_syl = len >= 4 and QP_INIT_2[chunk:sub(1, 2)] and T.code[chunk:sub(3)] ~= nil
            if layout.typo_on and len >= 2 and not is_init_plus_syl and T.fix and T.fix[chunk] and (pos + len < #raw or not (T.lp and T.lp[chunk])) then
                local fixes = T.fix[chunk]
                for i = 1, math.min(6, #fixes) do
                    local syl = fixes[i]
                    local az = T.code[syl]
                    if az then
                        local base_cost = 7.5 - (fixes[syl] or 0) * 0.8
                        add(len, az, base_cost, true, false, false)
                    end
                end
            end
        end
    end
    return out
end

-- 全拼跨音节相邻键颠倒边：在 [pos, pos+span) 上交换两音节边界相邻字符（mid 与 mid+1），
-- 仅在局部无精确单/双音节切分且交换后能组成词典真词时生成；e1/e2 严格连续覆盖 [pos, final_stop)。
local function cross_swap_edges(layout, raw, pos, pins)
    if not layout.typo_on then return nil end
    local T = layout.qp
    if not T then return nil end
    local lower_run = raw:sub(pos + 1):match("^[a-z]+")
    if not lower_run or #lower_run < 3 then return nil end
    local maxl = T.maxl or 6
    local max_mid = math.min(maxl, #lower_run - 1)
    local function has_exact_split(sub)
        local n = #sub
        if T.code[SYLL_ALIAS[sub] or sub] or QP_SHORTHAND_UO[sub] then return true end
        for k = 1, math.min(maxl, n - 1) do
            local a, b = sub:sub(1, k), sub:sub(k + 1)
            if #b <= maxl
                and (T.code[SYLL_ALIAS[a] or a] or QP_SHORTHAND_UO[a])
                and (T.code[SYLL_ALIAS[b] or b] or QP_SHORTHAND_UO[b]) then
                return true
            end
        end
        return false
    end
    local out, seen
    for mid = 1, max_mid do
        local c1 = lower_run:sub(mid, mid)
        local c2 = lower_run:sub(mid + 1, mid + 1)
        if c1 ~= c2 then
            local s1 = lower_run:sub(1, mid - 1) .. c2
            local z1 = T.code[SYLL_ALIAS[s1] or s1]
            if z1 then
                local max_l2 = math.min(maxl, #lower_run - mid)
                for l2 = 1, max_l2 do
                    local span = mid + l2
                    if span >= 3 then
                        local s2 = c1 .. lower_run:sub(mid + 2, span)
                        local z2 = T.code[SYLL_ALIAS[s2] or s2]
                        if z2 then
                            local stop = pos + span
                            local final_stop = raw:sub(stop + 1, stop + 1) == "'" and (stop + 1) or stop
                            local sub = lower_run:sub(1, span)
                            local pin_conflict = false
                            for p, pin in pairs(pins or {}) do
                                if pos < pin.to and final_stop > p then pin_conflict = true; break end
                            end
                            if not pin_conflict and (stop < #raw or not (T.lp and T.lp[sub])) and not has_exact_split(sub) then
                                local z12 = z1 .. z2
                                local hits = lookup(z12)
                                if hits and hits[1] and hits[1][2] >= 200 then
                                    local k = final_stop .. ":" .. z12
                                    if not (seen and seen[k]) then
                                        seen = seen or {}
                                        seen[k] = true
                                        local chars1, chars2 = lookup(z1), lookup(z2)
                                        if chars1 and chars2 then
                                            local c1_list, c2_list = {}, {}
                                            for i = 1, math.min(12, #chars1) do c1_list[i] = chars1[i] end
                                            for i = 1, math.min(12, #chars2) do c2_list[i] = chars2[i] end
                                            local e1 = {
                                                from = pos, to = pos + mid, py_len = mid, z = z1,
                                                aux = "", force = false, slash = false, typo = true, soft = false,
                                                chars = c1_list, cost = 2.75,
                                            }
                                            local e2 = {
                                                from = pos + mid, to = final_stop, py_len = l2, z = z2,
                                                aux = "", force = false, slash = false, typo = true, soft = false,
                                                chars = c2_list, cost = 2.75,
                                            }
                                            out = out or {}
                                            out[#out + 1] = {
                                                from = pos, to = final_stop, z = z12, cost = 5.5,
                                                e1 = e1, e2 = e2, hits = hits,
                                                typo = true, cross_swap = true,
                                            }
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return out
end

local function make_span_pin_edge(pos, pin)
    return {
        from = pos, to = pin.to, py_len = pin.to - pos, z = "--", aux = "",
        force = true, slash = false, typo = false, pin = pin.text, soft_pin = pin.soft or false,
        chars = { { pin.text, 1000000 } }, cost = 0, span_pin = true,
    }
end

-- 边使用 0 基、左闭右开的原始按键坐标。/ 归前一条带辅助码的边（前置 / 引导时除外），' 不得跨越。
local function edges(layout, raw, pos, pins)
    local pin = pins and pins[pos]
    if pin and pin.to > pos and pin.to <= #raw and (utf8.len(pin.text) or 0) > 1 then
        return { make_span_pin_edge(pos, pin) }
    end
    local out
    if layout.is_quanpin then
        out = edges_quanpin(layout, raw, pos, pins)
        local swaps = cross_swap_edges(layout, raw, pos, pins)
        if swaps then
            for _, se in ipairs(swaps) do out[#out + 1] = se end
        end
        if pin and pin.to > pos and pin.to <= #raw and #out == 0 then
            out[1] = make_span_pin_edge(pos, pin)
        end
        return out
    end
    local pair = raw:sub(pos+1,pos+2)
    out = {}
    if #pair < 2 then
        if pin and pin.to > pos and pin.to <= #raw then out[1] = make_span_pin_edge(pos, pin) end
        return out
    end
    local py = layout.sp[pair]
    local z = py and layout.codes[py]
    if z then
        emit_aux_edges(layout, raw, pos, 2, z, 0, pins, out, false)
        -- 双拼 11 对内置模糊音 + 自定义 algebra 规则（explicit 与 lower 双模式均生效，精确读音优先）。
        if layout.fuzzy and layout.qp and layout.qp.fuzzy and layout.qp.fuzzy[py] then
            local best_fuzzy = {}
            for _, alt in ipairs(layout.qp.fuzzy[py]) do
                if fuzzy_enabled(alt.groups, layout.fuzzy) then
                    local az = layout.codes[alt.alt]
                    if az and az ~= z then
                        local c = 1.5 * (alt.cost or 1)
                        if not best_fuzzy[az] or c < best_fuzzy[az] then
                            best_fuzzy[az] = c
                        end
                    end
                end
            end
            local keys = {}
            for az in pairs(best_fuzzy) do keys[#keys + 1] = az end
            table.sort(keys)
            for _, az in ipairs(keys) do
                emit_aux_edges(layout, raw, pos, 2, az, best_fuzzy[az], pins, out, false, true)
            end
        end
        if pin and pin.to > pos and pin.to <= #raw and #out == 0 then
            out[1] = make_span_pin_edge(pos, pin)
        end
        return out
    end
    -- 双拼非法键对的模糊音恢复（如小鹤 db = din -> ding，仅在对应模糊音开关开启时生效）。
    if layout.fuzzy and layout.qp and layout.qp.fuzzy_typo and pair:match("^[a-z;][a-z;]$") then
        local a, b = pair:sub(1, 1), pair:sub(2, 2)
        local ini = layout.initial_syl and layout.initial_syl[a]
        local flist = ini and layout.finals_map and layout.finals_map[b]
        if flist then
            local best_ft = {}
            for _, fin in ipairs(flist) do
                local slot = layout.qp.fuzzy_typo[ini .. fin]
                if slot then
                    for _, item in pairs(slot) do
                        if fuzzy_enabled(item.groups, layout.fuzzy) then
                            local az = layout.codes[item.target]
                            if az then
                                local c = 2.0 * (item.cost or 1)
                                if not best_ft[az] or c < best_ft[az] then best_ft[az] = c end
                            end
                        end
                    end
                end
            end
            local keys = {}
            for az in pairs(best_ft) do keys[#keys + 1] = az end
            table.sort(keys)
            for _, az in ipairs(keys) do
                emit_aux_edges(layout, raw, pos, 2, az, best_ft[az], pins, out, false, true)
            end
            if #out > 0 then return out end
        end
    end
    -- 双拼「大写或其它」模式下的硬错键纠错：只在非法双拼对上触发（合法双拼零打扰）。
    if layout.typo_on and layout.mode == "explicit" and pair:match("^[a-z;][a-z;]$") then
        local a, b = pair:sub(1, 1), pair:sub(2, 2)
        local seen_z = {}
        local function try_pair(cand_pair, cost)
            local cpy = layout.sp[cand_pair]
            local cz = cpy and layout.codes[cpy]
            if cz and not seen_z[cz] then
                seen_z[cz] = true
                emit_aux_edges(layout, raw, pos, 2, cz, cost, pins, out, true)
            end
        end
        -- 相邻两键换序优先于单键邻键替换。
        if a ~= b then try_pair(b .. a, 8.5) end
        local count = 0
        for nb in (ADJ[a] or ""):gmatch(".") do
            if count >= 4 then break end
            local cpy = layout.sp[nb .. b]
            if cpy and layout.codes[cpy] then
                try_pair(nb .. b, 9.5)
                count = count + 1
            end
        end
        for nb in (ADJ[b] or ""):gmatch(".") do
            if count >= 6 then break end
            local cpy = layout.sp[a .. nb]
            if cpy and layout.codes[cpy] then
                try_pair(a .. nb, 9.5)
                count = count + 1
            end
        end
    end
    if pin and pin.to > pos and pin.to <= #raw and #out == 0 then
        out[1] = make_span_pin_edge(pos, pin)
    end
    return out
end

-- Pair statistics only live as long as their dictionary page.
local pairs_by_list=setmetatable({},{__mode="k"})
local function pair_score(z,text)
    local list=lookup(z)
    if not list then return 0 end
    local scores=pairs_by_list[list]
    if not scores then
        scores={}
        for _,v in ipairs(list) do
            if not scores[v[1]] then scores[v[1]]=0.16*math.log(1+v[2]) end
        end
        pairs_by_list[list]=scores
    end
    return scores[text] or 0
end

-- Most expansions are discarded. Build the full strings only for ties
-- and survivors; a head is always settled before its children are created.
local function state_text(p)
    if not p.text then p.text=p.prev.text..p.token.text end
    return p.text
end

local function state_key(p)
    if not p.key then p.key=p.prev.key..":"..p.token.z end
    return p.key
end

local function better(a,b)
    if a.score ~= b.score then return a.score>b.score end
    local x,y=state_text(a),state_text(b)
    if x~=y then return x<y end
    return state_key(a)<state_key(b)
end

-- 每个位置只保留有竞争力的状态；纯双拼不能被较短的音形路径挤掉。
local function prune(paths,limit,pool)
    table.sort(paths,better)
    local seen,out,plain,shape = {},{}
    for _,p in ipairs(paths) do
        if p.plain and not plain then plain=p end
        if not p.plain and not shape then shape=p end
        if #out<limit and not seen[state_text(p)] then
            seen[p.text]=true
            out[#out+1]=p
        end
        if plain and shape and #out==limit then break end
    end
    if plain and not seen[state_text(plain)] then out[limit]=plain end
    if shape and not seen[state_text(shape)] then out[limit]=shape end
    -- Only recycle rejected, not-yet-linked expansions. Never recycle
    -- the 32 retained heads when selecting the eight display paths.
    if pool then
        for _,p in ipairs(out) do
            state_key(p)
            p.kept=true
        end
        for _,p in ipairs(paths) do
            if p.kept then
                p.kept=nil
            elseif #pool<416 then
                p.text,p.key,p.prev,p.token=nil,nil,nil,nil
                pool[#pool+1]=p
            end
        end
    end
    return out
end

-- 把一条词典匹配当作一条跨音节边；只展开仍有前缀的部分。
local function words(layout,graph,start,frozen,emit)
    local parts,budget={},192
    -- 先为其他切分保留前三个音节的搜索额度（每层至多三条边）。
    -- 有个人词库时，即便第一条路径的深搜耗尽额度，也不能挤掉单辅和双辅。
    local function walk(pos,code,penalty,plain,reserved,has_soft)
        local edges=graph[pos]
        if not edges or #parts>=8 or budget<=reserved then return end
        local per_sibling=#parts==0 and 13 or #parts==1 and 4 or #parts==2 and 1 or 0
        for i,e in ipairs(edges) do
            if budget<=reserved then return end
            budget=budget-1
            if e.span_pin then
                if #parts==0 and e.to>frozen then
                    parts[1]=e
                    emit(e.to,e.pin,"",parts,-17.8-penalty,false)
                    parts[1]=nil
                end
            elseif e.cross_swap then
                if #parts==0 and e.to>frozen then
                    parts[1],parts[2]=e.e1,e.e2
                    local count=0
                    for _,v in ipairs(e.hits) do
                        emit(e.to,v[1],e.z,parts,math.log(1+v[2])-17.8-e.cost,false)
                        count=count+1
                        if count>=6 then break end
                    end
                    parts[1],parts[2]=nil,nil
                end
            elseif not (e.soft and has_soft) then
                local z=code..e.z
                local cost=penalty+e.cost
                if #parts>0 and #e.aux==2 and #parts[#parts].aux==2 then cost=cost-3.5 end
                local pure=plain and e.aux=="" and not e.soft and not e.typo
                parts[#parts+1]=e
                local hits,more=lookup(z)
                local count=0
                local function add(text,weight,checked)
                    if checked or allow(layout,parts,text) then
                        emit(e.to,text,z,parts,math.log(1+weight)-17.8-cost,pure)
                        count=count+1
                    end
                end
                if e.to>frozen and #parts>1 then
                    for _,name in ipairs(names[z] or {}) do add(name,70000) end
                    for _,item in ipairs(learned.lookup(z) or {}) do
                        if not item.rejected then add(item.text,50000*math.min(item.picks or 1,5)) end
                    end
                    for _,item in ipairs(dicts.lookup(z) or {}) do
                        add(item[1],item[3] and 70000 or math.max(1,item[2]))
                    end
                end
                for _,v in ipairs(e.to<=frozen and {} or #parts==1 and e.chars or hits or {}) do
                    add(v[1],v[2],#parts==1)
                    if count>=12 then break end
                end
                if #parts==1 or more or name_prefix[z] or (#parts<6 and (learned.has_any() or dicts.has_any())) then
                    walk(e.to,z,cost,pure,reserved+(#edges-i)*per_sibling,has_soft or e.soft)
                end
                parts[#parts]=nil
            end
        end
    end
    walk(start,"",0,true,0,false)
end

local function build_path_obj(state, raw, last)
    local path={text=state.text,score=state.score,token=state.token,prev=state.prev,blocks={}}
    local h=path
    while h.token do
        local i=#h.token.edges
        if i==1 and h.token.edges[1].span_pin then
            path.blocks[#path.blocks+1]={edge=h.token.edges[1],text=h.token.text}
        else
            for j=i,1,-1 do
                local e=h.token.edges[j]
                local text=h.token.text:sub(utf8.offset(h.token.text,j), (utf8.offset(h.token.text,j+1) or #h.token.text+1)-1)
                path.blocks[#path.blocks+1]={edge=e,text=text}
            end
        end
        h=h.prev
    end
    local blocks=path.blocks
    for i=1,#blocks//2 do
        local j=#blocks-i+1
        blocks[i],blocks[j]=blocks[j],blocks[i]
    end
    path.tail=raw:sub(last+1)
    path.text=path.text..path.tail
    return path
end

local function path_has_soft(p)
    for _,b in ipairs(p.blocks or {}) do
        if b.edge and b.edge.soft then return true end
    end
    return false
end

local function path_has_typo(p)
    for _,b in ipairs(p.blocks or {}) do
        if b.edge and b.edge.typo then return true end
    end
    return false
end

function M.decode(layout,raw,pins,preference,cache,locks)
    learned.refresh()
    if cache.generation~=learned.generation() then
        cache.generation=learned.generation()
        cache.raw,cache.beam=nil,nil
    end
    local graph,reachable={}, {[0]=true}
    local exact_reach = layout.is_quanpin and {[0]=true} or nil
    local last,exact_last=0,0
    local key_span = layout.is_quanpin and 12 or 6
    local soft_prefix = (layout.typo_on and "T" or "t") .. (layout.english_on and "E" or "e")
        .. (layout.is_quanpin and (#raw >= 4 and "1|" or "0|") or "|")
    for pos=0,#raw-1 do
        if reachable[pos] then
            local key=soft_prefix..raw:sub(pos+1,pos+key_span)
            local old=cache[pos]
            local es=old and old.key==key and old.edges or edges(layout,raw,pos,pins)
            cache[pos]={key=key,edges=es}
            graph[pos]=es
            for _,e in ipairs(es) do
                reachable[e.to]=true
                last=math.max(last,e.to)
                if exact_reach and exact_reach[pos] and not e.typo then
                    exact_reach[e.to]=true
                    exact_last=math.max(exact_last,e.to)
                end
            end
        end
    end
    -- A slash remembers an interval, never its character. If an edit has
    -- invalidated that interval, prefer the longest remaining legal suffix.
    local chosen={}
    if layout.postfix_slash ~= false then
        local lookback = layout.is_quanpin and 10 or 6
        for i=1,#raw do
            if raw:sub(i,i)=="/" then
                local best
                local preferred=locks and locks[i]
                for p=math.max(0,i-lookback),i-1 do
                    for _,e in ipairs(graph[p] or {}) do
                        if e.to==i and e.slash and (not best or p==preferred or
                            (best.from~=preferred and #e.aux>#best.aux)) then best=e end
                    end
                end
                if best then
                    chosen[i]=best.from
                    for p=math.max(0,i-lookback),i-1 do
                        local keep={}
                        for _,e in ipairs(graph[p] or {}) do
                            if e.to~=i or e==best then keep[#keep+1]=e end
                        end
                        if graph[p] then graph[p]=keep end
                    end
                end
            end
        end
    end
    local beam={[0]={{text="",key="",score=0,plain=true}}}
    -- 新键只改变后缀。保留公共前缀内的 beam；重查跨界词，不复用末尾显式码。
    local old,common=cache.raw or "",0
    while common<math.min(#old,#raw) and raw:byte(common+1)==old:byte(common+1) do
        common=common+1
    end
    local frozen=math.max(0,common-(layout.is_quanpin and 11 or 1))
    -- Lowercase appends create edges ending at the new boundary, but
    -- never consume the preceding edge. Explicit markers can change it.
    if not layout.is_quanpin and common==#old and #raw==common+1 and raw:match("[a-z;]$")
        and not raw:find("[^a-z;]") and layout.lead~=";" and not learned.has_any() and not dicts.has_any() then
        frozen=common
    end
    local pool=cache.pool or {}
    cache.pool=pool
    for i=1,frozen do beam[i]=cache.beam[i] end
    for pos=math.max(0,frozen-47),last-1 do
        if beam[pos] then
            local heads=pos<=frozen and beam[pos] or prune(beam[pos],32,pool)
            beam[pos]=heads
            words(layout,graph,pos,frozen,function(stop,text,z,parts,weight,plain)
                local bucket=beam[stop] or {}
                beam[stop]=bucket
                local rawpart=raw:sub(pos+1,stop)
                local bonus=parts[1].span_pin and 0 or preference(z,rawpart,text)
                local token={text=text,z=z,edges={table.unpack(parts)},raw=rawpart}
                for _,head in ipairs(heads) do
                    local score=head.score+weight+bonus
                    -- 连续使用双辅是切分证据，单处重码仍保留双拼真词优势。
                    if head.token and #parts[1].aux>0 then
                        local prev=head.token.edges
                        local n=#prev[#prev].aux
                        if n==2 and #parts[1].aux==2 then score=score+3.5
                        elseif n>0 then score=score+0.6 end
                    end
                    if head.token and #parts==1 and #head.token.edges==1
                        and not parts[1].span_pin and not head.token.edges[1].span_pin then
                        score=score+pair_score(head.token.z..z,head.token.text..text)
                    end
                    local slot=#pool
                    local state=pool[slot] or {}
                    if slot>0 then pool[slot]=nil end
                    state.score,state.prev,state.token,state.plain=score,head,token,plain and head.plain
                    bucket[#bucket+1]=state
                end
                if #bucket>384 then beam[stop]=prune(bucket,32,pool) end
            end)
        end
    end
    while not beam[last] do last=last-1 end
    if last>frozen then beam[last]=prune(beam[last],32,pool) end
    cache.beam,cache.raw=beam,raw
    -- 全拼未完全覆盖时（如 jiush/qish），若精确非错拼前缀后紧跟合法音节前缀（sh），
    -- 退回精确前缀保住前文，禁止局部错拼边把半截音节吞成「激素h/切h」。
    local reverted_exact=false
    if layout.is_quanpin and last<#raw and exact_last>0 and exact_last<#raw and beam[exact_last] then
        local rem_tail=raw:sub(exact_last+1)
        if layout.qp and layout.qp.lp and layout.qp.lp[rem_tail] then
            last=exact_last
            reverted_exact=true
        end
    end
    local final_bucket=beam[last]
    if reverted_exact then
        local clean={}
        for _,s in ipairs(final_bucket) do if s.plain then clean[#clean+1]=s end end
        if #clean>0 then final_bucket=clean end
    end
    local raw_states=prune(final_bucket,8)
    local paths={}
    for n,state in ipairs(raw_states) do
        paths[n]=build_path_obj(state,raw,last)
    end
    -- 全拼软纠错防误伤守卫：
    -- 1) 若精确读法已胜出 paths[1]，移除败北的软纠错路径，防止下游 GPT-2 反向劫持「及时/嘻嘻/体检」等常见词；
    -- 2) 若软纠错路径胜出 paths[1]，检查最佳精确路径在软纠错区间是否本身就是常见多字真词（freq >= 1500，如「入股/海域」），
    --    是则保护原常见词、撤回软纠错；否则保留软纠错首选并保留原合法读法（如「乳沟/彭宇」）在备选列。
    if layout.is_quanpin and last==#raw and #paths>0 then
        local drop_soft=false
        if not path_has_soft(paths[1]) then
            drop_soft=true
        else
            local exact_p
            for _,p in ipairs(paths) do
                if not path_has_typo(p) then exact_p=p; break end
            end
            if not exact_p then
                for _,s in ipairs(final_bucket) do
                    if s.plain then
                        local cand=build_path_obj(s,raw,last)
                        if not path_has_typo(cand) then exact_p=cand; break end
                    end
                end
            end
            if exact_p then
                local pwords=M.segment_words(paths[1],raw)
                local ewords=M.segment_words(exact_p,raw)
                for _,pw in ipairs(pwords) do
                    local pw_has_soft=false
                    for j=pw.first,pw.last do
                        if paths[1].blocks[j].edge and paths[1].blocks[j].edge.soft then
                            pw_has_soft=true; break
                        end
                    end
                    if pw_has_soft then
                        for _,ew in ipairs(ewords) do
                            if ew.last>ew.first and ew.from==pw.from and ew.to==pw.to
                                and M.word_freq(ew.z,ew.text)>=1500 then
                                drop_soft=true
                                break
                            end
                        end
                        if drop_soft then break end
                    end
                end
            end
        end
        if drop_soft then
            local kept,seen={},{}
            for _,p in ipairs(paths) do
                if not path_has_soft(p) then
                    kept[#kept+1]=p
                    seen[p.text]=true
                end
            end
            if #kept<8 then
                for _,s in ipairs(final_bucket) do
                    if #kept>=8 then break end
                    local txt=state_text(s)
                    if not seen[txt] then
                        local cand=build_path_obj(s,raw,last)
                        if not path_has_soft(cand) then
                            seen[cand.text]=true
                            kept[#kept+1]=cand
                        end
                    end
                end
            end
            if #kept>0 then paths=kept end
        end
    end
    -- 独立单全拼音节（如 nian / jian / dian / xian，无隔音符 '）若单字首选已成立，
    -- 不让低分两字拆音（ni+an 你按/你安）混进前 8 被下游按字均分反超；显式 ni'an / xi'an 仍正常拆两字。
    if layout.is_quanpin and last == #raw and #paths > 0 and layout.qp and layout.qp.code
        and layout.qp.code[SYLL_ALIAS[raw] or raw] and #paths[1].blocks == 1 then
        local single_only = {}
        for _, p in ipairs(paths) do
            if #p.blocks == 1 then single_only[#single_only + 1] = p end
        end
        if #single_only > 0 then paths = single_only end
    end
    return paths,last,chosen
end

-- 终排按快照取标准读音，不能借用最后一次模型查询的切分。
-- 混输的模型提议已经按掩码筛选。多音词表只列部分读法，不能据此
-- 压低整条混输路径。纯音路径中，用户固定的字也不参与校验。
function M.readings(path)
    local codes={}
    for i,b in ipairs(path.blocks) do
        local e=b.edge
        if e.aux~="" then return "" end
        if e.span_pin then
            codes[i]=string.rep("--",utf8.len(b.text) or 1)
        elseif e.pin or e.jp or e.z:find("[^a-z]") then
            codes[i]="--"
        else
            codes[i]=e.z
        end
    end
    return table.concat(codes)
end

-- 双拼 explicit 弱软错键：仅针对多字句中未固定、无辅码、未与左右合成多字词的孤立低频单字，
-- 尝试换序与物理邻键，若能与相邻词块组成高频多字真词（word_freq >= 5000），返回橙块局部备选表。
-- 绝不修改 paths[1] 首选，且仅在显式模式非全拼无尾巴时生效。
function M.soft_typo_alts(layout, raw, p, words)
    if not layout or not layout.typo_on or layout.is_quanpin or layout.mode ~= "explicit"
        or not p or p.tail ~= "" or not p.blocks or #p.blocks < 2
        or not words or #words < 2 then
        return nil
    end
    local out
    local n_words = #words
    local function neighbor_ok(nw)
        if not nw or nw.pinned or nw.last - nw.first > 1 then return false end
        for j = nw.first, nw.last do
            local ne = p.blocks[j].edge
            if not ne or ne.pin or ne.aux ~= "" or ne.span_pin or ne.jp or ne.z:find("[^a-z]") then
                return false
            end
        end
        return true
    end
    for k, w in ipairs(words) do
        if w.first == w.last and not w.pinned then
            local e = p.blocks[w.first].edge
            if e and not e.pin and e.aux == "" and not e.typo and not e.span_pin and not e.jp
                and (e.to - e.from) == 2 and M.word_freq(w.z, w.text) < 600000 then
                local pair = raw:sub(e.from + 1, e.to)
                if pair:match("^[a-z;][a-z;]$") then
                    local a, b = pair:sub(1, 1), pair:sub(2, 2)
                    local alt_zs, seen_z = {}, { [e.z] = true }
                    local function add_pair(cpair, is_swap)
                        local cpy = layout.sp and layout.sp[cpair]
                        local cz = cpy and layout.codes[cpy]
                        if cz and not seen_z[cz] then
                            seen_z[cz] = true
                            alt_zs[#alt_zs + 1] = { z = cz, swap = is_swap }
                        end
                    end
                    if a ~= b then add_pair(b .. a, true) end
                    for nb in (ADJ[a] or ""):gmatch(".") do add_pair(nb .. b, false) end
                    for nb in (ADJ[b] or ""):gmatch(".") do add_pair(a .. nb, false) end

                    local cands, seen_txt = {}, {}
                    local function probe(z_comb, from_pos, to_pos, orig_text, is_swap)
                        local hits = lookup(z_comb)
                        if not hits then return end
                        for _, item in ipairs(hits) do
                            local txt, fq = item[1], item[2]
                            if fq < 5000 then break end
                            if txt ~= orig_text and not seen_txt[txt] then
                                seen_txt[txt] = true
                                cands[#cands + 1] = {
                                    text = txt, from = from_pos, to = to_pos,
                                    freq = fq, swap = is_swap,
                                }
                                break
                            end
                        end
                    end

                    local lw = k > 1 and words[k - 1] or nil
                    local left_ok = neighbor_ok(lw) and raw:sub(lw.to, lw.to) ~= "'"
                    local rw = k < n_words and words[k + 1] or nil
                    local right_ok = neighbor_ok(rw) and raw:sub(w.to, w.to) ~= "'"
                    if left_ok or right_ok then
                        for _, az in ipairs(alt_zs) do
                            if left_ok then
                                probe(lw.z .. az.z, lw.from, w.to, lw.text .. w.text, az.swap)
                            end
                            if right_ok then
                                probe(az.z .. rw.z, w.from, rw.to, w.text .. rw.text, az.swap)
                            end
                        end
                    end
                    if #cands > 0 then
                        table.sort(cands, function(x, y)
                            if x.swap ~= y.swap then return x.swap end
                            if x.freq ~= y.freq then return x.freq > y.freq end
                            return x.text < y.text
                        end)
                        local list = {}
                        for i = 1, math.min(3, #cands) do
                            list[i] = { text = cands[i].text, from = cands[i].from, to = cands[i].to }
                        end
                        out = out or {}
                        out[k] = list
                    end
                end
            end
        end
    end
    return out
end

-- 只复核纯双拼、仅一字不同的整句。左右字对共用词典页缓存，
-- 句中改字必须左右字对都支持；句尾必须有左证。句首允许右侧中性，
-- 由模型保留上文已出现的首字。返回分差和是否允许无上文复核。
function M.pair_delta(anchor,other)
    local a,b=anchor.blocks,other.blocks
    if #a~=#b or #a<3 or #a>16 or anchor.tail~="" or other.tail~="" then return 0 end
    local changed
    for i,x in ipairs(a) do
        local y=b[i]
        if x.edge.z~=y.edge.z or x.edge.aux~="" or y.edge.aux~="" or x.edge.pin or y.edge.pin then return 0 end
        if x.text~=y.text then
            if changed then return 0 end
            changed=i
        end
    end
    if not changed then return 0 end
    local delta,supported=0,true
    for i=math.max(1,changed-1),math.min(#a-1,changed) do
        local z=a[i].edge.z..a[i+1].edge.z
        local diff=pair_score(z,a[i].text..a[i+1].text)-pair_score(z,b[i].text..b[i+1].text)
        if diff<0 or (diff==0 and changed~=1) then supported=false end
        delta=delta+math.max(-0.6,math.min(0.6,diff))
    end
    return delta,supported
end

-- 模型提议会借用纯音路径的分数，但不能照搬其中长词的词频。
-- 仅当提议改掉词内一个字时，对比同一读音下的整词证据。
local function word_cost(base,blocks)
    local cost,at=0,#blocks
    local anchor=base.blocks
    -- 合成候选可能只有整句凭证，没有可定位的词典边。
    while base and base.token and base.token.edges do
        local t=base.token
        local n=#t.edges
        local first=at-n+1
        if n>=3 and blocks[first].text==anchor[first].text then
            local changes=0
            for i=first+1,at do
                if blocks[i].text~=anchor[i].text then
                    changes=changes+1
                    if changes>1 then break end
                end
            end
            if changes==1 then
                local alt=""
                for i=first,at do alt=alt..blocks[i].text end
                local a,b=0,0
                for _,v in ipairs(lookup(t.z) or {}) do
                    if v[1]==t.text then a=v[2] end
                    if v[1]==alt then b=v[2] end
                end
                -- 词尾可能是下一个词的开头。替代词未收录时，只保护
                -- 首尾都对齐、仅内部一字不同的长词，不能惩罚跨词切分。
                local interior=n>=4 and blocks[at].text==anchor[at].text
                if a>b and (b>0 or interior) then
                    local weight=math.log((1+a)/(1+b))
                    -- 未收录的内部改字按相邻字对数放大证据。
                    if b==0 then weight=weight*(n-1) end
                    -- 只扣一次最大差值，不随句长累加。
                    cost=math.max(cost,weight)
                end
            end
        end
        at=at-n
        base=base.prev
    end
    return math.min(24,cost)
end

-- 只用纯音提议空出的两个名额。保留第四项；另一个优先保留词典与模型
-- 都找到的写法。两条次选在同一位置都支持词典时，可只改首选的这一字。
local function supplement(texts,base,existing)
    if #texts<4 then return end
    local extra
    for i=5,#texts do
        if existing[texts[i]] then extra=texts[i];break end
    end
    if not extra then
        local a,b,c=texts[1],texts[2],texts[3]
        local at,replacement
        for i,block in ipairs(base.blocks) do
            local start,stop=utf8.offset(a,i),utf8.offset(a,i+1)
            local ch=block.text
            if a:sub(start,stop-1)~=ch and b:sub(utf8.offset(b,i),utf8.offset(b,i+1)-1)==ch
                and c:sub(utf8.offset(c,i),utf8.offset(c,i+1)-1)==ch then
                if at then replacement=nil;break end
                at,replacement=i,a:sub(1,start-1)..ch..a:sub(stop)
            end
        end
        if replacement then
            extra=replacement
            for i=1,4 do if texts[i]==extra then extra=nil;break end end
        end
    end
    texts[5]=extra or texts[5]
end

-- 只查看上一轮完整纯拼音的候选。稳定度按连续完整音节端点计算，
-- 不把待定声母的重复显示算作一次支持。离光标越近，上限越低。
local function previous_frames(texts,base,raw,history)
    if not history or #texts<3 or #base.blocks<4 or raw:find("[^a-z;']") then return end
    local n=#base.blocks
    local frames={}
    for k=1,math.min(n-1,5) do
        local size=base.blocks[n-k].edge.to
        local frame=history[size]
        if not frame or not frame.options or frame.raw~=raw:sub(1,size) or #frame.path.blocks~=n-k then break end
        frames[k]=frame
    end
    if #frames>=2 then return frames end
end

local function advance(texts,base,frames)
    if not frames then return end
    local n=#base.blocks
    local last=frames[1].path
    local function age(at)
        for k=2,#frames do
            local b=frames[k].path.blocks[at]
            if not b or b.text~=last.blocks[at].text then return k-1 end
        end
        return #frames
    end

    -- 逐字模型可能必须保留词典真词。给它同一尾词、不同前文的
    -- 选择，避免为保尾而整句退回词典。真实尾词与释放阈值不变。
    local tail=base.token and base.token.edges
    local anchor
    if tail and #tail>=2 and #tail<n and #frames>=3 then
        local first=n-#tail+1
        local prefix=texts[1]:sub(1,utf8.offset(texts[1],first)-1)
        if last.text:sub(1,#prefix)==prefix then
            for j=1,first-1 do
                if base.blocks[j].text~=last.blocks[j].text and age(j)>=3 then
                    anchor=prefix..base.token.text
                    break
                end
            end
        end
    end

    if n>16 or #texts<4 then return nil,nil,anchor end
    -- 旧备选必须有本轮右文支持：仅恢复一个词典也支持的稳定字，
    -- 其余位置（含新尾字）全部取自本轮同一提议。
    local function char(text,j)
        return text:sub(utf8.offset(text,j),utf8.offset(text,j+1)-1)
    end
    for i,text in ipairs(texts) do
        local at
        for j=1,n-2 do
            local ch=base.blocks[j].text
            if ch==last.blocks[j].text and char(text,j)~=ch and age(j)>=2 then
                if at then at=nil;break end
                at=j
            end
        end
        if at then
            local b=base.blocks[at]
            local start,stop=utf8.offset(text,at),utf8.offset(text,at+1)
            local alt=text:sub(1,start-1)..b.text..text:sub(stop)
            local prefix=alt:sub(1,utf8.offset(alt,-1)-1)
            if frames[1].options[prefix] and alt~=texts[1] and alt~=texts[2] and alt~=texts[3] then
                -- 召回不等于提权。仅首提议改写远端稳定字、两条次选
                -- 均反对且旧写法连续入围时，给有限的同音字频先验。
                local bonus
                if i==1 and age(at)>=3 and char(texts[2],at)==b.text and char(texts[3],at)==b.text
                    and frames[2].options[prefix:sub(1,utf8.offset(prefix,-1)-1)] then
                    local before,after=0,0
                    local rival=char(text,at)
                    for _,v in ipairs(lookup(b.edge.z) or {}) do
                        if v[1]==b.text then before=v[2] end
                        if v[1]==rival then after=v[2] end
                    end
                    if before>after and after>0 then
                        bonus=math.min(20,(age(at)+2)*math.log((1+before)/(1+after)))
                    end
                end
                return alt,bonus,anchor
            end
        end
    end
    return nil,nil,anchor
end

-- 只占用补充名额。前三条模型提议和原有词典、音形锚点不动。
local function reserve(texts,carry,anchor)
    local slot=5
    for _,extra in ipairs({carry or false,anchor or false}) do
        if extra then
            local found
            for j=1,5 do if texts[j]==extra then found=j;break end end
            if not found then texts[slot]=extra end
            if not found or found==slot then slot=slot-1 end
        end
    end
end

-- 同一右文必须已经有两条纯音路径。只比较远处的孤立改字，
-- 避开正在延长的词；不改变分词、尾词或候选编号。
local function review(paths,frames,texts)
    if not frames or #frames<3 or not texts or #texts<3 then return end
    local last=frames[1].path.blocks
    local n=#last+1
    local function stable(j)
        local ch=last[j].text
        return frames[2].path.blocks[j].text==ch and frames[3].path.blocks[j].text==ch
    end
    local function at(text,j)
        return text:sub(utf8.offset(text,j),utf8.offset(text,j+1)-1)
    end
    local by_text={}
    for _,p in ipairs(paths) do
        if #p.blocks==n then by_text[p.text]=p end
    end
    local leader=by_text[texts[1]]
    if not leader then return end
    local function check(p)
        local a=p.blocks
        if #a~=n then return end
        for j=1,n-3 do
            if a[j].text~=last[j].text and stable(j) then
                local k=a[j+1].text==last[j+1].text and j or j+1
                if k>n-3 or a[k+1].text~=last[k+1].text or a[k+2].text~=last[k+2].text then return end
                local left,right=utf8.offset(p.text,j),utf8.offset(p.text,k+1)
                local prev=last[j].text
                if k>j then prev=prev..last[k].text end
                local peer=by_text[p.text:sub(1,left-1)..prev..p.text:sub(right)]
                if not peer then return end
                if k>j and stable(k) then
                    -- 首提议与次提议在相同右文下都要求改同一个字时，
                    -- 旧字对可能横跨词界。交还模型，不扣分也不强选。
                    if p==leader and texts[2]:sub(utf8.offset(texts[2],k+1))==p.text:sub(right)
                        and (at(texts[2],j)==a[j].text or at(texts[2],k)==a[k].text) then return end
                    -- 连续两字只能保护已收录的词对，不挡真词纠错。
                    local z=a[j].edge.z..a[k].edge.z
                    if pair_score(z,prev)>0 and pair_score(z,a[j].text..a[k].text)==0 then
                        p.score=p.score-4
                    end
                elseif k==j and p==leader then
                    -- 首提议退回首频字，两个次选均不支持该改写。
                    local list=lookup(a[j].edge.z)
                    if list and list[1][1]==a[j].text and at(texts[2],j)~=a[j].text
                        and at(texts[3],j)~=a[j].text then
                        peer.score=peer.score+4
                    end
                end
                return -- 每条路径最多复核第一处稳定字分歧
            end
        end
    end
    for _,p in ipairs(paths) do check(p) end
end

-- 只比较连续完整音节。前一次若重新切分、带待定尾巴或改变读音，
-- 就不能把它当成同一字位的支持票。待定声母和辅助码不重复计票。
local function stable_prefix(base,raw,history)
    local blocks=base.blocks
    local n=#blocks
    if not history or n<4 or base.tail~="" then return end
    local votes={}
    for k=1,math.min(5,n-1) do
        local size=blocks[n-k].edge.to
        local f=history[size]
        if not f or f.raw~=raw:sub(1,size) or f.path.tail~="" or #f.path.blocks~=n-k then break end
        for j,b in ipairs(f.path.blocks) do
            local e=blocks[j].edge
            if b.edge.from~=e.from or b.edge.to~=e.to or b.edge.z~=e.z then return end
        end
        votes[k]=f.path.blocks
    end
    if #votes<3 then return end
    local stable={}
    for j=1,n-3 do
        local ch=votes[1][j].text
        local age=1
        for k=2,math.min(#votes,n-j) do
            if votes[k][j].text~=ch then break end
            age=k
        end
        if age>=3 then stable[j]={text=ch,age=age} end
    end
    return stable
end

-- 保留本轮的右文，只让远端旧写法再竞争一次。词典对新字的支持
-- 强于旧字时放行；多处变化的代价有总上限，不把旧首选锁死。
local function continuity(base,text,stable)
    if not stable or not text then return end
    local chars={}
    for _,cp in utf8.codes(text) do chars[#chars+1]=utf8.char(cp) end
    local blocks=base.blocks
    local cost=0
    for j=1,#chars-3 do
        local old=stable[j]
        if old and old.text~=chars[j] then
            local function evidence(c)
                local z=blocks[j].edge.z
                local right=pair_score(z..blocks[j+1].edge.z,c..chars[j+1])
                if j==1 then return right end
                return right+pair_score(blocks[j-1].edge.z..z,chars[j-1]..c)
            end
            local before,after=evidence(old.text),evidence(chars[j])
            -- 词典只支持孤立的旧字时，不能借另一种分词压住完整的新词。
            local supported=blocks[j].text==old.text and (before>after or blocks[j+1].text==chars[j+1])
            -- 新右文重复了替代字（如同一句中再次出现同一代词），允许模型纠偏。
            if supported and before>=after and not text:find(chars[j],utf8.offset(text,j+1),true) then
                chars[j]=old.text
                cost=cost+old.age+math.min(2,(#chars-j-3)*0.5)
            end
        end
    end
    if cost>0 then return table.concat(chars),math.min(8,cost) end
end

-- 模型可能把长词首字换成同音字，整条提议却继续借用原词的词频。
-- 只给连续三次出现的完整长词保留一次同右文对照，不在这里改分。
local function word_peer(base,frames,lead)
    if not frames or #frames<3 or not lead then return end
    local n=#base.blocks
    local at=n
    while base and base.token and base.token.edges do
        local t=base.token
        local first=at-#t.edges+1
        if #t.edges>=3 and at<=n-3 then
            local a,b=utf8.offset(lead,first),utf8.offset(lead,at+1)
            local replacement=lead:sub(a,b-1)
            local rest=utf8.offset(t.text,2) -- Lua 5.5 还返回字符末字节位置。
            if replacement~=t.text and lead:sub(utf8.offset(lead,first+1),b-1)==t.text:sub(rest) then
                for k=1,3 do
                    local text=frames[k].path.text
                    if text:sub(1,a-1)~=lead:sub(1,a-1) or text:sub(a,a+#t.text-1)~=t.text then return end
                end
                local freq=0
                for _,v in ipairs(lookup(t.z) or {}) do
                    if v[1]==replacement then return end
                    if v[1]==t.text then freq=v[2] end
                end
                if freq>0 then return lead:sub(1,a-1)..t.text..lead:sub(b),math.log(1+freq) end
            end
        end
        at=first-1
        base=base.prev
    end
end

local function split_chars(text)
    local out={}
    for _,cp in utf8.codes(text) do out[#out+1]=utf8.char(cp) end
    return out
end

local function same_readings(a,b)
    if not a or not b or #a~=#b then return false end
    for i=1,#a do
        if a[i].edge.z~=b[i].edge.z then return false end
    end
    return true
end

-- 局部补码时尽量保住未改动字位。句中编辑使用编辑前原句；
-- 句末单处补码则回溯该音节未加辅前的完整历史帧（支持双拼与全拼）。
local function resolve_anchor(base,history,anchor)
    if anchor and anchor.blocks and same_readings(base.blocks,anchor.blocks) then
        return anchor
    end
    local n=#base.blocks
    local last=base.blocks[n]
    if history and last and last.edge.force and last.edge.aux~="" then
        for i=1,n-1 do
            local e=base.blocks[i].edge
            if e.aux~="" or e.force or e.slash or (e.to-e.from)~=(e.py_len or 2) then return nil end
        end
        local f=history[last.edge.from+(last.edge.py_len or 2)]
        if f and f.path and f.path.tail=="" and same_readings(base.blocks,f.path.blocks) then
            return f.path
        end
    end
end

local function matches_code(layout, ch, code)
    return code ~= "" and (layout.aux[ch] or ""):find("," .. code, 1, true) ~= nil
end

-- 句末后置 ` 统一智能定位（免移光标补码 + V17 最小改写）：
-- 末字优先；若处于 explicit 模式或末字无匹配，扫描敲 ` 前完整胜出句的全部字位，
-- 单码定位任意字位，双码同时支持单字双码与跨两字顺序首码，只改命中位、保其余原字。
function M.suffix_locate(layout, raw, paths, covered, history, preference, pins)
    local stem, code = raw:match("^(.-)`([a-z][a-z]?)$")
    if not stem or #stem < 2 or not code then return paths, covered, false end
    local tail_matched = covered == #raw
    -- lower 兼容模式下若末字本身已合法匹配，保持原有严格就近单字筛选行为。
    if tail_matched and layout.mode ~= "explicit" then return paths, covered, false end
    local anchor = history and history[#stem] and history[#stem].path
    if not anchor or anchor.tail ~= "" or #anchor.blocks < 2 then
        local stem_paths, stem_cov = M.decode(layout, stem, pins or {}, preference, {})
        if stem_cov == #stem and stem_paths[1] and stem_paths[1].tail == "" then
            anchor = stem_paths[1]
        end
    end
    if not anchor or anchor.tail ~= "" or #anchor.blocks < 2 then return paths, covered, false end
    local n = #anchor.blocks
    local orig_chars, readings = {}, {}
    for i = 1, n do
        orig_chars[i] = anchor.blocks[i].text
        readings[i] = anchor.blocks[i].edge.z
    end
    local z_all = table.concat(readings)
    local candidates, seen = {}, {}
    if tail_matched then
        for _, p in ipairs(paths) do seen[p.text] = true end
    end
    local function push_cand(chars, weight, priority)
        local text = table.concat(chars)
        if seen[text] then return end
        seen[text] = true
        candidates[#candidates + 1] = { chars = chars, text = text, weight = weight, priority = priority }
    end

    if #code == 1 then
        for j = n, 1, -1 do
            if not anchor.blocks[j].edge.pin then
                local list = lookup(readings[j]) or {}
                local picked = 0
                for _, item in ipairs(list) do
                    local ch, freq = item[1], item[2]
                    if ch ~= orig_chars[j] and matches_code(layout, ch, code) then
                        local chars = { table.unpack(orig_chars) }
                        chars[j] = ch
                        -- 近光标优先 + 字频权重。
                        push_cand(chars, math.log(1 + freq) + 0.15 * j, 2)
                        picked = picked + 1
                        if picked >= 2 then break end
                    end
                end
            end
        end
    else
        -- 路线 1：单字双码精确定位（优先）。
        for j = n, 1, -1 do
            if not anchor.blocks[j].edge.pin then
                local list = lookup(readings[j]) or {}
                local picked = 0
                for _, item in ipairs(list) do
                    local ch, freq = item[1], item[2]
                    if matches_code(layout, ch, code) then
                        local chars = { table.unpack(orig_chars) }
                        chars[j] = ch
                        local bonus = ch ~= orig_chars[j] and 1.0 or 0.0
                        push_cand(chars, math.log(1 + freq) + bonus + 0.15 * j, 3)
                        picked = picked + 1
                        if picked >= 2 then break end
                    end
                end
            end
        end
        -- 路线 2：跨两字顺序首码定位（c1 在第 i 位，c2 在第 j 位，相邻优先）。
        local c1, c2 = code:sub(1, 1), code:sub(2, 2)
        local hits1, hits2 = {}, {}
        for i = 1, n do
            if not anchor.blocks[i].edge.pin then
                local list = lookup(readings[i]) or {}
                local l1, l2 = {}, {}
                for _, item in ipairs(list) do
                    if #l1 < 2 and matches_code(layout, item[1], c1) then l1[#l1 + 1] = item end
                    if #l2 < 2 and matches_code(layout, item[1], c2) then l2[#l2 + 1] = item end
                    if #l1 >= 2 and #l2 >= 2 then break end
                end
                if #l1 > 0 then hits1[i] = l1 end
                if #l2 > 0 then hits2[i] = l2 end
            end
        end
        for j = n, 2, -1 do
            if hits2[j] then
                for i = j - 1, 1, -1 do
                    if hits1[i] then
                        local adj_bonus = (j == i + 1) and 2.5 or 0.0
                        local a1, a2 = hits1[i][1], hits2[j][1]
                        local chars = { table.unpack(orig_chars) }
                        chars[i], chars[j] = a1[1], a2[1]
                        local diff = (a1[1] ~= orig_chars[i] or a2[1] ~= orig_chars[j]) and 0.6 or 0.0
                        push_cand(chars, 0.5 * (math.log(1 + a1[2]) + math.log(1 + a2[2])) + adj_bonus + diff, 1)
                    end
                end
            end
        end
    end

    if #candidates == 0 then return paths, covered, false end
    table.sort(candidates, function(a, b)
        if a.priority ~= b.priority then return a.priority > b.priority end
        if a.weight ~= b.weight then return a.weight > b.weight end
        return a.text < b.text
    end)

    local base_score = (tail_matched and paths[1] and paths[1].score) or anchor.score or 0
    local out = {}
    if tail_matched then
        -- 末字优先：保留前 3 条末字匹配路径。
        for i = 1, math.min(3, #paths) do out[#out + 1] = paths[i] end
    end
    for idx, c in ipairs(candidates) do
        if #out >= 8 then break end
        local blocks = {}
        for i = 1, n do
            local oe = anchor.blocks[i].edge
            local e = i == n
                and { from = oe.from, to = #raw, py_len = oe.py_len, z = oe.z, aux = code, force = true, slash = false, pin = oe.pin, chars = oe.chars }
                or oe
            blocks[i] = { edge = e, text = c.chars[i] }
        end
        local score = tail_matched and (base_score - 0.8 - 0.3 * idx) or (base_score - 0.3 * (idx - 1))
        -- 跨位补码路径不生成逐字学习凭证（no_proof=true），避免把全句尾 `code 错写到末字上。
        out[#out + 1] = {
            text = c.text, blocks = blocks, tail = "", score = score,
            prev = {}, token = { text = c.text, z = z_all, raw = raw },
            no_proof = true, cross_suffix = true,
        }
    end
    return out, #raw, true
end

local function edited_positions(layout,base,anchor)
    local edited,n_edited,n_kept={},0,0
    for i,b in ipairs(base.blocks) do
        local e,ab=b.edge,anchor.blocks[i]
        if e.aux~=ab.edge.aux or (e.force and e.aux~="") or not matches(layout,e,ab.text) then
            edited[i]=true
            n_edited=n_edited+1
        else
            n_kept=n_kept+1
        end
    end
    if n_edited>0 and n_kept>0 then return edited end
end

-- 为逐字 beam 漏掉的高频同音整词补充 1 条定点词级反事实候选，放进富余槽位给整句模型评分。
local function word_counterfactual(base,raw,lead,texts,limit,existing)
    if not lead or #base.blocks<4 or #base.blocks>16 then return nil end
    local lead_chars=split_chars(lead)
    if #lead_chars~=#base.blocks then return nil end
    local in_texts={}
    for i=1,math.min(#texts,limit) do in_texts[texts[i]]=true end
    local lead_blocks={}
    for j,b in ipairs(base.blocks) do lead_blocks[j]={edge=b.edge,text=lead_chars[j]} end
    local span_sets={M.segment_words({blocks=lead_blocks},raw),M.segment_words(base,raw)}
    local seen_span,best_alt,best_gain={},nil,-1e18
    for _,words in ipairs(span_sets) do
        for _,w in ipairs(words) do
            local len=w.last-w.first+1
            local key=w.first..":"..w.last
            if (len==2 or len==3) and not w.pinned and #w.z==2*len and not seen_span[key] then
                seen_span[key]=true
                local list=lookup(w.z)
                if list then
                    local cur_parts={}
                    for k=w.first,w.last do cur_parts[#cur_parts+1]=lead_chars[k] end
                    local cur_txt=table.concat(cur_parts)
                    local cur_freq=M.word_freq(w.z,cur_txt)
                    for idx=1,math.min(4,#list) do
                        local cand_w,cand_f=list[idx][1],list[idx][2] or 0
                        if cand_w~=cur_txt and cand_f>=1000 and (cur_freq==0 or cand_f>=0.15*cur_freq) then
                            local out={}
                            for k=1,w.first-1 do out[#out+1]=lead_chars[k] end
                            out[#out+1]=cand_w
                            for k=w.last+1,#lead_chars do out[#out+1]=lead_chars[k] end
                            local alt=table.concat(out)
                            if not existing[alt] and not in_texts[alt] then
                                local gain=math.log(1+cand_f)-(cur_freq>0 and 0.65*math.log(1+cur_freq) or 0)
                                if gain>best_gain then best_gain,best_alt=gain,alt end
                            end
                        end
                    end
                end
            end
        end
    end
    return best_alt
end

-- 先圈定需要保留的路径，再替换末尾候选。不能边去重边覆盖：
-- 模型首选可能恰好在词典第七位，若让后续提议覆盖该槽位就会丢掉首选。
function M.expand(ctx,paths,raw,preference,layout,history,edit_anchor)
    ctx:set_property("nova_ps_recheck","")
    local plain,shape,pinned_base
    local has_pin=false
    local existing={}
    for _,p in ipairs(paths) do
        existing[p.text]=p
        local pure,any_pin,bad_pin,unpinned=true,false,false,false
        for _,b in ipairs(p.blocks) do
            if b.edge.pin then
                any_pin=true
                has_pin=true
                if b.edge.span_pin or b.edge.jp or b.edge.typo or not b.edge.z or #b.edge.z~=2 then
                    bad_pin=true
                end
            else
                unpinned=true
            end
            if b.edge.aux~="" then pure=false end
        end
        if any_pin then
            if not pinned_base and not bad_pin and unpinned and p.tail=="" then
                pinned_base=p
            end
        elseif pure then
            plain=plain or p
        else
            shape=shape or p
        end
    end
    if has_pin and not layout then return end
    local keep={[paths[1]]=true}
    if plain then keep[plain]=true end
    if shape then keep[shape]=true end
    if pinned_base then keep[pinned_base]=true end
    local added={}
    local frames,proposals
    local function propose(base,masked,limit,spare)
        local min_blocks = layout and 1 or 3
        if not base or #base.blocks<min_blocks or #base.blocks>64 then return end
        local codes,parts,masks={},{},{}
        for i,b in ipairs(base.blocks) do
            local e=b.edge
            codes[i],parts[i],masks[i]=e.z,e,"-"
            if masked and e.pin then
                masks[i]=e.pin
            elseif masked and e.aux~="" then
                -- Filter before model pruning, not only after it. The 12
                -- dictionary display choices are not the legal character set.
                if not e.mask then
                    local chars={}
                    for _,v in ipairs(lookup(e.z)) do
                        if matches(layout,e,v[1]) then chars[#chars+1]=v[1] end
                    end
                    e.mask=table.concat(chars)
                end
                masks[i]=e.mask
            end
        end
        local z=table.concat(codes)
        -- 只在最后一轮查询时附带高位词典前缀。提示不含末字，
        -- 不进入模型提议、掩码和排序；模型不支持时按原顺序评分。
        local hints={}
        if #codes<=16 and (not masked or not plain) then
            local seen={}
            for _,p in ipairs(paths) do
                if #p.blocks>=2 and #p.blocks<=#codes then
                    local prefix=p.text:sub(1,utf8.offset(p.text,-1)-1)
                    if not seen[prefix] then
                        hints[#hints+1]=prefix
                        seen[prefix]=true
                        if #hints==5 then break end
                    end
                end
            end
        end
        ctx:set_property("nova_ps_prefill",table.concat(hints,"\n"))
        ctx:set_property("nova_ps_proposals","")
        ctx:set_property("nova_ps_mask",masked and table.concat(masks,"|") or "")
        ctx:set_property("nova_ps_base",base.text)
        ctx:set_property("nova_ps_char_search","")
        -- BPE 的末字可能和前字合成一个 token。只在最后一次查询提示完整
        -- 词典句，由模型去掉末 token；提示只用于合批，不是候选提议。
        local anchors={}
        if not masked or not plain then
            for i=1,math.min(#paths,8) do
                local p=paths[i]
                if p.tail=="" and p~=base then anchors[#anchors+1]=p.text end
            end
        end
        ctx:set_property("nova_ps_bpe_anchors",table.concat(anchors,"\n"))
        ctx:set_property("nova_ps_query",z)
        local texts={}
        for text in ctx:get_property("nova_ps_proposals"):gmatch("[^\n]+") do
            if utf8.len(text)==#codes and (not masked or allow(layout,parts,text)) then
                texts[#texts+1]=text
                if #texts==((not masked and limit==5) and 10 or limit) then break end
            end
        end
        local carried,bonus,anchor,cf_text
        if spare then
            frames=previous_frames(texts,base,raw,history)
            carried,bonus,anchor=advance(texts,base,frames)
            if limit==5 then
                proposals=texts
                supplement(texts,base,existing)
                if carried or anchor then reserve(texts,carried,anchor) end
            elseif anchor then
                -- 长句只查三条提议。句末真词可能与前一真词相连，
                -- 允许保留这两个词，而不必连前面几十字都换成词典路径。
                local function append(text)
                    for _,v in ipairs(texts) do if v==text then return end end
                    texts[#texts+1]=text
                    limit=#texts
                end
                append(anchor)
                local prev=base.prev and base.prev.token
                if #codes>32 and prev and prev.edges and #prev.edges>=2 then
                    local first=#codes-#base.token.edges-#prev.edges+1
                    if first>1 then
                        append(anchor:sub(1,utf8.offset(anchor,first)-1)..prev.text..base.token.text)
                    end
                end
            end
        end
        if spare and ctx:get_property("nova_ps_char_search")=="1" then
            local peer,evidence=word_peer(base,frames,texts[1])
            if peer then
                local found=false
                for i=1,limit do if texts[i]==peer then found=true;break end end
                if not found and limit<6 then
                    limit=math.min(limit,#texts)+1
                    texts[limit]=peer
                end
                ctx:set_property("nova_ps_recheck",table.concat({texts[1],peer,evidence},"\n"))
            end
        end
        if spare and limit==5 and texts[1] and #base.blocks>=4 and #base.blocks<=16 then
            local cf=word_counterfactual(base,raw,texts[1],texts,limit,existing)
            if cf then
                cf_text=cf
                limit=math.min(limit,#texts)+1
                texts[limit]=cf
            end
        end
        local repair_anchor,edited,anchor_chars
        if masked and not plain and layout then
            repair_anchor=resolve_anchor(base,history,edit_anchor)
            if repair_anchor then
                edited=edited_positions(layout,base,repair_anchor)
                if edited then
                    anchor_chars={}
                    for i,b in ipairs(repair_anchor.blocks) do anchor_chars[i]=b.text end
                end
            end
        end
        -- 局部补码最小改写：对模型提议与词典首路径合成「仅改补码位、
        -- 其余位沿用原句」的合法候选，确保进入终排候选池。
        local minimal_set={}
        if edited then
            local sources={}
            for i=1,math.min(#texts,limit) do sources[#sources+1]=texts[i] end
            sources[#sources+1]=base.text
            local present={}
            for _,text in ipairs(texts) do present[text]=true end
            local synthesized=0
            for _,src in ipairs(sources) do
                local chars=split_chars(src)
                if #chars==#anchor_chars then
                    local out={}
                    for i=1,#chars do out[i]=edited[i] and chars[i] or anchor_chars[i] end
                    local cand=table.concat(out)
                    if allow(layout,parts,cand) then
                        minimal_set[cand]=true
                        if not present[cand] and synthesized<3 then
                            present[cand]=true
                            synthesized=synthesized+1
                            texts[#texts+1]=cand
                        end
                    end
                end
            end
            limit=math.max(limit,#texts)
        end
        -- 纯双拼沿用 advance/review；显式筛字不叠加稳定奖励。
        local restored,weight
        if masked and not plain and texts[1] and not raw:find("/",1,true) then
            local stable=stable_prefix(base,raw,history)
            restored,weight=continuity(base,texts[1],stable)
            if not restored and texts[2] then
                local alt,cost=continuity(base,texts[2],stable)
                if alt==texts[1] then restored,weight=alt,cost end
            end
            if restored and not allow(layout,parts,restored) then restored=nil end
            -- 不把历史证据借给同字异切的路径。
            local match=existing[restored]
            if match then
                if #match.blocks~=#parts or match.tail~="" then restored=nil end
                for j,b in ipairs(match.blocks) do
                    local e=parts[j]
                    if not e or e.from~=b.edge.from or e.to~=b.edge.to or e.z~=b.edge.z then
                        restored=nil
                        break
                    end
                end
            end
            if restored then
                local seen=false
                for _,text in ipairs(texts) do if text==restored then seen=true;break end end
                if not seen then texts[#texts+1]=restored end
                limit=math.max(limit,#texts)
            end
        end
        local minimal_rank=0
        local order={}
        for i=1,math.min(#texts,limit) do
            if minimal_set[texts[i]] then order[#order+1]=i end
        end
        for i=1,math.min(#texts,limit) do
            if not minimal_set[texts[i]] then order[#order+1]=i end
        end
        for _,i in ipairs(order) do
            local text,rank=texts[i],i-1
            if minimal_set[text] then
                rank=minimal_rank
                minimal_rank=minimal_rank+1
            end
            local p=existing[text]
            local prior=base.score+(text==carried and bonus or (text==cf_text and -1.8 or -0.6*rank))
            if text==restored then prior=base.score+weight end
            if p then
                p.score=math.max(p.score,prior)
            else
                local blocks={}
                for j,b in ipairs(base.blocks) do
                    blocks[j]={edge=b.edge,text=text:sub(utf8.offset(text,j),utf8.offset(text,j+1)-1)}
                end
                if layout and not masked and base==paths[1] and M.is_pure(base) then
                    prior=prior-word_cost(base,blocks)
                end
                p={text=text,blocks=blocks,tail="",score=prior+preference(z,raw,text),
                    token={text=text,z=z,raw=raw},prev={}}
                existing[text]=p
                added[#added+1]=p
            end
            keep[p]=true
        end
        if edited then
            local penalized={}
            local function penalize(p)
                if not p or penalized[p] or p.tail~="" or not same_readings(p.blocks,base.blocks) then return end
                penalized[p]=true
                local drifted=0
                for j=1,#anchor_chars do
                    if not edited[j] and p.blocks[j].text~=anchor_chars[j] then
                        drifted=drifted+1
                    end
                end
                if drifted>0 then
                    p.score=p.score-math.min(24,drifted*8.5)
                end
            end
            for _,p in ipairs(paths) do penalize(p) end
            for _,p in ipairs(added) do penalize(p) end
        end
    end
    -- At most three dictionary anchors + five proposals. Plain and mixed
    -- queries have disjoint LM prefix caches; the ordinary beam is never used.
    if pinned_base and layout then
        propose(pinned_base,true,5,false)
    end
    local mixed=layout and shape and (not plain or shape.score>=plain.score-2)
    if mixed then
        propose(shape,true,plain and 2 or 3)
    end
    local spare=layout and not mixed and plain and plain==paths[1] and M.is_pure(plain) and #plain.blocks<=64
    propose(plain,false,spare and #plain.blocks<=16 and 5 or 3,spare)
    local slot=8
    for _,p in ipairs(added) do
        while slot>=1 and paths[slot] and keep[paths[slot]] do slot=slot-1 end
        if slot<1 then break end
        paths[math.min(#paths+1,slot)]=p
    end
    review(paths,frames,proposals)
    if frames then return frames[1] end
end

-- Apply terminology evidence after merging proposals. Giving this bonus to
-- the source beam would also reward every unrelated model homophone.
function M.term_bonus(p)
    local bonus=0
    local sentence=p.text
    while p and p.token do
        local t=p.token
        local terms=names[t.z]
        if terms then
            for _,term in ipairs(terms) do
                if term==t.text then
                    -- A complete shipped label has independent evidence even
                    -- when short. Do not amplify a substring inside a sentence.
                    local exact=sentence==term and p.tail=="" and 12 or 0
                    bonus=bonus+1.6*#t.z+exact
                    break
                end
            end
        end
        local boost=dicts.lookup_boost(t.z)
        if boost then
            for _,entry in ipairs(boost) do
                if entry[1]==t.text then bonus=bonus+math.min(8,#t.z);break end
            end
        end
        p=p.prev
    end
    return bonus
end

return M
