-- 智能音形。只在独立方案下加载；普通拼音和形码不读本模块的数据。
local decode = require("nova_ps_decode")
local undo = require("nova_undo")
local dicts = require("nova_dicts")
local learned = require("nova_learned")
local hotkeys = require("nova_hotkeys")
local phrases_ok, phrases = pcall(require, "nova_phrases")
if not phrases_ok then phrases = nil end
local english_ok, english_mod = pcall(require, "nova_english")
if not english_ok then english_mod = nil end
local M = {}
local SEP = string.char(31)
local REC_SEP = string.char(30)
local DEFAULT_PAGE_SIZE = 8
local MAX_SAME_LEN_ALTS = 64
local MAX_FUSED_ALTS = 96

local function effective_page_size(ctx)
    local raw = ctx and ctx:get_property("nova_candidate_count") or ""
    local n = math.floor(tonumber(raw) or DEFAULT_PAGE_SIZE)
    if n < 3 then n = 3 elseif n > 9 then n = 9 end
    local label_start = ctx and ctx:get_property("nova_alt_label_start") or ""
    if (label_start == "2" or (ctx and hotkeys.number_one_commits and hotkeys.number_one_commits(ctx))) and n > 8 then
        n = 8
    end
    return n
end
local FILE = "nova_phonoshape_choices.tsv"
local store = require("nova_store").new({
    name=FILE, check_seconds=3, max_entries=5000,
    parse=function(line)
        local key,n=line:match("^([a-z:]+\t[a-z]+\t[%a;'/`]+\t[^\t]+)\t(%d+)$")
        if key then return {key=key,n=math.min(1000,tonumber(n))} end
    end,
    format=function(v) return v.key.."\t"..v.n end,
    key=function(v) return v.key end,
})
local freq,cuts,habits,revision={},{},{},0
local function reindex()
    freq,cuts,habits={},{},{}
    revision=revision+1
    for _,v in ipairs(store.entries) do
        -- 用户主动消歧时的选择也用于下次不带 / 的同一串小写编码。
        local key=v.key:gsub("/","")
        local weight=v.n*(v.key:find("[/A-Z`]") and 2 or 1)
        freq[key]=(freq[key] or 0)+weight
        local name,z,raw=key:match("^([^\t]+)\t([^\t]+)\t([^\t]+)")
        if name then
            local cut=table.concat({name,z,raw},"\t")
            cuts[cut]=(cuts[cut] or 0)+weight
            local h=habits[name] or {0,0,0}
            habits[name]=h
            if #z==2 and raw:match("^[a-z;]+$") and #raw>=2 and #raw<=4 then
                h[#raw-1]=h[#raw-1]+math.min(8,weight)
            end
        end
    end
end

local function proof(layout,p)
    local rows={}
    while p.token do
        local t=p.token
        if t.z and t.z~="" and not t.z:find("[^a-z]") then
            rows[#rows+1]=table.concat({layout.name,t.z,t.raw,t.text},"\t")
        end
        p=p.prev
    end
    return table.concat(rows,"\n")
end

local function is_pure_han(text)
    if type(text) ~= "string" or text == "" then return false end
    local ok = pcall(function()
        for _, cp in utf8.codes(text) do
            local han = (cp >= 0x3400 and cp <= 0x4DBF)
                or (cp >= 0x4E00 and cp <= 0x9FFF)
                or (cp >= 0xF900 and cp <= 0xFAFF)
                or (cp >= 0x20000 and cp <= 0x3FFFF)
            if not han then error("non-han") end
        end
    end)
    return ok
end

local function valid_learn_pair(z, text)
    return type(z) == "string" and type(text) == "string"
        and z:match("^[a-z]+$") ~= nil and #z >= 4 and #z <= 12 and #z % 2 == 0
        and utf8.len(text) == #z / 2 and is_pure_han(text)
end

local function encode_block_meta(p, raw)
    local words = decode.segment_words(p, raw)
    local lines = {}
    for _, w in ipairs(words) do
        local cparts, zparts = {}, {}
        local valid_z = true
        for j = w.first, w.last do
            local b = p.blocks[j]
            local e = b and b.edge
            if not e or e.span_pin or e.jp or not (e.z and e.z:match("^[a-z][a-z]$")) then
                valid_z = false
            else
                local craw = raw:sub(e.from + 1, e.to)
                cparts[#cparts + 1] = table.concat({ e.z, craw, b.text }, SEP)
                zparts[#zparts + 1] = e.z
            end
        end
        local wz = valid_z and table.concat(zparts) or ""
        lines[#lines + 1] = table.concat({
            tostring(w.from), tostring(w.to), wz, w.text,
            w.pinned and "1" or "0", table.concat(cparts, REC_SEP),
        }, "\t")
    end
    return table.concat(lines, "\n")
end

local function parse_block_meta(str)
    local out = {}
    for line in (str or ""):gmatch("[^\n]+") do
        local parts = {}
        for field in (line .. "\t"):gmatch("(.-)\t") do parts[#parts + 1] = field end
        if #parts >= 5 then
            local chars = {}
            local cspec = parts[6] or ""
            if cspec ~= "" then
                for item in (cspec .. REC_SEP):gmatch("(.-)" .. REC_SEP) do
                    local cz, craw, ctext = item:match("^([^\31]+)\31([^\31]*)\31(.+)$")
                    if cz then chars[#chars + 1] = { z = cz, raw = craw, text = ctext } end
                end
            end
            out[#out + 1] = {
                from = tonumber(parts[1]) or 0,
                to = tonumber(parts[2]) or 0,
                z = parts[3] or "",
                text = parts[4] or "",
                picked = parts[5] == "1",
                chars = chars,
            }
        end
    end
    return out
end

local function extract_learned_words(bmeta, has_targeted_picks)
    local blks = parse_block_meta(bmeta)
    if #blks == 0 then return {} end
    local out, seen = {}, {}
    local function push(z, text)
        if not valid_learn_pair(z, text) then return end
        local k = z .. "\t" .. text
        if not seen[k] then
            seen[k] = true
            out[#out + 1] = { z = z, text = text }
        end
    end
    if has_targeted_picks then
        -- 整段 2–4 个单字块且至少 1 块被手动选过：合并整段学习（如 OOV 双字词仅固定其一）。
        if #blks >= 2 and #blks <= 4 then
            local all_single, any_picked = true, false
            local zs, ts = {}, {}
            for _, b in ipairs(blks) do
                if #b.z ~= 2 or utf8.len(b.text) ~= 1 then all_single = false; break end
                if b.picked then any_picked = true end
                zs[#zs + 1] = b.z
                ts[#ts + 1] = b.text
            end
            if all_single and any_picked then
                push(table.concat(zs), table.concat(ts))
                return out
            end
        end
        local i = 1
        while i <= #blks do
            if blks[i].picked then
                local j = i
                local has_single = (#blks[i].z == 2)
                while j < #blks and blks[j + 1].picked do
                    j = j + 1
                    if #blks[j].z == 2 then has_single = true end
                end
                if has_single then
                    if j > i then
                        local zs, ts = {}, {}
                        local ok_run = true
                        for k = i, j do
                            if blks[k].z == "" then ok_run = false; break end
                            zs[#zs + 1] = blks[k].z
                            ts[#ts + 1] = blks[k].text
                        end
                        if ok_run then push(table.concat(zs), table.concat(ts)) end
                    end
                else
                    for k = i, j do push(blks[k].z, blks[k].text) end
                end
                i = j + 1
            else
                i = i + 1
            end
        end
        return out
    end
    -- 整句手动选词（pick / 候选列表选词）：单块 2–6 字或全单字 OOV 词合并学习，多块分别学习 2–6 字词块。
    if #blks == 1 then
        push(blks[1].z, blks[1].text)
        return out
    end
    if #blks >= 2 and #blks <= 6 then
        local all_single = true
        local zs, ts = {}, {}
        for _, b in ipairs(blks) do
            if #b.z ~= 2 or utf8.len(b.text) ~= 1 then all_single = false; break end
            zs[#zs + 1] = b.z
            ts[#ts + 1] = b.text
        end
        if all_single then
            push(table.concat(zs), table.concat(ts))
            return out
        end
    end
    local i = 1
    while i <= #blks do
        local b = blks[i]
        if #b.z >= 4 then
            push(b.z, b.text)
            i = i + 1
        elseif #b.z == 2 then
            local j = i
            while j < #blks and #blks[j + 1].z == 2 do j = j + 1 end
            if j > i and (j - i + 1) <= 4 then
                local zs, ts = {}, {}
                for k = i, j do zs[#zs + 1] = blks[k].z; ts[#ts + 1] = blks[k].text end
                push(table.concat(zs), table.concat(ts))
            end
            i = j + 1
        else
            i = i + 1
        end
    end
    return out
end

function M.commit(ctx)
    if ctx:get_property("nova_learn_off")=="1" or ctx.input~=ctx:get_property("nova_tree_input") then return end
    local cur_tree=ctx:get_property("nova_tree") or ""
    if ("\n"..cur_tree):find("\n[01]e") then return end
    local committed=ctx:get_commit_text()
    local pending_prefix=ctx:get_property("nova_pending_prefix") or ""
    if pending_prefix~="" and committed:sub(1,#pending_prefix)==pending_prefix then
        committed=committed:sub(#pending_prefix+1)
    end
    if committed=="" or committed:find("%a") then return end
    local id=ctx:get_property("nova_ps_pick")
    if id=="" or committed~=ctx:get_property("nova_ps_text_"..id) then return end
    local has_pins=ctx:get_property("nova_ps_pins")~=""
    local manual_whole=ctx:get_property("nova_ps_manual")=="1"
    local manual=manual_whole or has_pins
    local has_orange=(ctx:get_property("nova_ps_orange_spans") or "")~=""
    local bmeta=ctx:get_property("nova_ps_blocks_"..id) or ""
    local blks=parse_block_meta(bmeta)
    local is_qp=(ctx:get_property("nova_ps_sp") or "")=="quanpin"
    local picked_tokens={}
    for _,b in ipairs(blks) do
        if b.picked and b.z~="" and b.text~="" then
            picked_tokens[b.z.."\t"..b.text]=true
        end
    end
    local records=(not manual and has_orange) and "" or ctx:get_property("nova_ps_proof_"..id)
    if records~="" then
        local keys,caps={},{}
        local has_any=false
        for key in records:gmatch("[^\n]+") do
            local _,tz,traw,ttext=key:match("^([^\t]+)\t([^\t]+)\t([^\t]+)\t(.+)$")
            if tz and traw and ttext then
                local clean_raw=traw:gsub("['/]","")
                local has_aux=(traw:find("[/A-Z`]")~=nil)
                    or (is_qp and traw:find("[;[]")~=nil)
                    or (not is_qp and #clean_raw>#tz)
                local token_manual=has_pins and (picked_tokens[tz.."\t"..ttext]==true or has_aux)
                    or (not has_pins and manual_whole)
                -- 多字句绝不写入无辅码普通单字（防止 bu/vi/wz/he/de/le 累积单字偏好反杀多字词）；
                -- 仅单块手动选单字或带辅助码消歧的单字才记入 choices.tsv。
                local skip=(#tz==2 and not has_aux) and not (token_manual and #blks<=1)
                if not skip then
                    keys[key]=token_manual and 3 or 1
                    caps[key]=token_manual and 1000 or 8
                    has_any=true
                end
            end
        end
        if has_any then
            store:load(true)
            undo.touch(FILE,store,reindex)
            for i=#store.entries,1,-1 do
                local v=store.entries[i]
                if keys[v.key] then
                    local cap=caps[v.key] or 8
                    keys[v.key]=math.max(v.n,math.min(v.n+keys[v.key],cap))
                    table.remove(store.entries,i)
                end
            end
            for key in records:gmatch("[^\n]+") do
                if keys[key] then
                    store.entries[#store.entries+1]={key=key,n=keys[key]}
                    keys[key]=nil
                end
            end
            store:save()
            reindex()
        end
    end
    if manual then
        local words_to_learn=extract_learned_words(bmeta, has_pins)
        for _,w in ipairs(words_to_learn) do
            learned.put(w.z, w.text)
        end
    end
end

local function clear(ctx)
    for i=1,9 do
        for _,part in ipairs({"proof","text","score","tree","readings","pairs","blocks"}) do
            ctx:set_property("nova_ps_"..part.."_"..i,"")
        end
    end
    for _,part in ipairs({"proof","text","tree","blocks"}) do
        ctx:set_property("nova_ps_"..part.."_mem","")
    end
    for _,k in ipairs({"nova_ps_focus","nova_ps_focus_next","nova_ps_pins","nova_ps_soft_pins","nova_ps_pick",
            "nova_cursor","nova_jump_before","nova_qp_click","nova_tree_input","nova_raw_str",
            "nova_tree","nova_ps_mode","nova_ps_focus_text","nova_ps_proposals","nova_ps_count",
            "nova_ps_query","nova_ps_mask","nova_ps_prefill","nova_ps_manual","nova_ps_locks",
            "nova_ps_tail_word","nova_ps_is_jp","nova_alt_label_start","nova_ps_page","nova_list",
            "nova_ps_mem_settled","nova_ps_mem_bytes","nova_ps_mem_prefix","nova_ps_mem_readings",
            "nova_ps_mem_tree","nova_ps_mem_blocks","nova_ps_mem_shadow","nova_ps_mem_aligned",
            "nova_ps_orange_spans"}) do
        ctx:set_property(k,"")
    end
end
M.clear=clear

local function parse_pins_prop(ctx,prop,is_soft)
    local out={}
    for a,b,ch in (ctx:get_property(prop) or ""):gmatch("(%d+):(%d+):([^\n]+)") do
        out[tonumber(a)]={to=tonumber(b),text=ch,soft=is_soft or false}
    end
    return out
end

local function save_pins_prop(ctx,prop,selected)
    local lines={}
    for a,v in pairs(selected) do lines[#lines+1]=a..":"..v.to..":"..v.text end
    table.sort(lines)
    ctx:set_property(prop,table.concat(lines,"\n"))
end

local function pins(ctx)
    return parse_pins_prop(ctx,"nova_ps_pins",false)
end

local function soft_pins(ctx, raw)
    if (ctx:get_property("nova_ps_pins") or "") == "" then return {} end
    local out = {}
    for a, b, keys, ch in (ctx:get_property("nova_ps_soft_pins") or ""):gmatch("(%d+):(%d+):([^:\n]*):([^\n]+)") do
        local ia, ib = tonumber(a), tonumber(b)
        if not raw or raw:sub(ia + 1, ib) == keys then
            out[ia] = { to = ib, keys = keys, text = ch, soft = true }
        end
    end
    return out
end

local function save(ctx,selected)
    save_pins_prop(ctx,"nova_ps_pins",selected)
end

local function save_soft(ctx,selected,raw)
    local lines={}
    for a,v in pairs(selected) do
        local keys = v.keys or (raw and raw:sub(a + 1, v.to)) or ""
        lines[#lines+1] = a..":"..v.to..":"..keys..":"..v.text
    end
    table.sort(lines)
    ctx:set_property("nova_ps_soft_pins",table.concat(lines,"\n"))
end

local function merged_pins(ctx, raw)
    local hard=pins(ctx)
    if next(hard) == nil then return hard end
    local soft=soft_pins(ctx, raw)
    local out={}
    for a,v in pairs(soft) do
        local overlap=false
        for ha,hv in pairs(hard) do
            if a<hv.to and v.to>ha then overlap=true;break end
        end
        if not overlap then out[a]=v end
    end
    for a,v in pairs(hard) do out[a]=v end
    return out
end

local function span_z(path, first, last)
    local parts = {}
    for j = first, last do
        local b = path.blocks[j]
        parts[#parts + 1] = b and b.edge and b.edge.z or ""
    end
    return table.concat(parts)
end

-- 三段融合候选列（去重排成一条连续列表，供未聚焦展开列与焦点列共用）：
--   1. 第一段：模型上下文竞争词（软错键 / 强竞争词 / 异长竞争 / 竞争词）；
--   2. 第二段：个人学词与词典同长真词（严格遵守辅码约束）；
--   3. 第三段：多字词块的前缀短词（len-1..2）与首字单字（严格遵守前缀辅码约束，带精确局部坐标 from..to）。
local function collect_focus_alts(layout, p, w, k, soft_alts, real_rivals, rivals, cross_len, no_prefix)
    local seen_same = { [w.text] = true }
    local seen_span = { [w.text .. "\0" .. w.from .. "\0" .. w.to] = true }
    local alt_items = {}
    local function push_item(text, from_pos, to_pos)
        local key = text .. "\0" .. from_pos .. "\0" .. to_pos
        if seen_span[key] then return false end
        seen_span[key] = true
        if from_pos == w.from and to_pos == w.to then seen_same[text] = true end
        alt_items[#alt_items + 1] = { text = text, from = from_pos, to = to_pos }
        return true
    end
    -- 第一段：模型上下文竞争词（含软错键与单块异长竞争）
    if soft_alts and soft_alts[k] then
        for _, item in ipairs(soft_alts[k]) do
            if #alt_items >= MAX_SAME_LEN_ALTS then break end
            push_item(item.text, item.from, item.to)
        end
    end
    for _, sub in ipairs(real_rivals[k] or {}) do
        if #alt_items >= MAX_SAME_LEN_ALTS then break end
        push_item(sub, w.from, w.to)
    end
    local jp_cross
    if cross_len and #cross_len > 0 and p.tail == "" then
        for _, other in ipairs(cross_len) do
            if other.tail == "" and other.text ~= w.text then
                if other.is_jp then
                    jp_cross = jp_cross or {}
                    jp_cross[#jp_cross + 1] = other
                elseif #alt_items < MAX_SAME_LEN_ALTS then
                    push_item(other.text, w.from, w.to)
                end
            end
        end
    end
    for _, sub in ipairs(rivals[k] or {}) do
        if #alt_items >= MAX_SAME_LEN_ALTS then break end
        push_item(sub, w.from, w.to)
    end
    -- 第二段：个人学词、主词典、人名与扩展词库同长真词（忽略 pin，严格保留辅码）；
    -- 若存在与辅码共存的真实简拼整词（如 bjs->北京市、gwy->公务员），排在前 3 条精确辅码字之后，确保首屏可见且不抢精确辅码。
    if #alt_items < MAX_SAME_LEN_ALTS then
        local w_alts = decode.word_alts(layout, p.blocks, w.first, w.last, seen_same, MAX_SAME_LEN_ALTS - #alt_items, true)
        local emitted_jp = false
        for idx_wa, sub in ipairs(w_alts) do
            if #alt_items >= MAX_SAME_LEN_ALTS then break end
            push_item(sub, w.from, w.to)
            if jp_cross and not emitted_jp and idx_wa >= 3 then
                emitted_jp = true
                for _, other in ipairs(jp_cross) do
                    if #alt_items >= MAX_SAME_LEN_ALTS then break end
                    push_item(other.text, w.from, w.to)
                end
            end
        end
        if jp_cross and not emitted_jp then
            for _, other in ipairs(jp_cross) do
                if #alt_items >= MAX_SAME_LEN_ALTS then break end
                push_item(other.text, w.from, w.to)
            end
        end
    end
    -- 第三段：多字词块无缝衔接前缀短词（len-1..2）与首字单字（强制辅码块 force_aux 严守等长辅码约束，不拼单字前缀）
    if w.last > w.first and not no_prefix then
        for sub_len = (w.last - w.first), 1, -1 do
            if #alt_items >= MAX_FUSED_ALTS then break end
            local sub_last = w.first + sub_len - 1
            local sub_edge = p.blocks[sub_last] and p.blocks[sub_last].edge
            if sub_edge then
                local sub_to = sub_edge.to
                local per_cap = (sub_len == 1) and 24 or 16
                local rem = math.min(per_cap, MAX_FUSED_ALTS - #alt_items)
                if rem > 0 then
                    for _, sub in ipairs(decode.word_alts(layout, p.blocks, w.first, sub_last, nil, rem, true)) do
                        push_item(sub, w.from, sub_to)
                    end
                end
            end
        end
    end
    return alt_items
end

local function analyze_path(layout, raw, p, paths)
    local words = decode.segment_words(p, raw)
    local n_words = #words
    local rivals, real_rivals, cross_len = {}, {}, {}
    local n_chars = #p.blocks
    local own_freqs = {}
    for k, w in ipairs(words) do
        own_freqs[k] = decode.word_freq(w.z, w.text)
    end
    local max_scan = math.min(8, #paths)
    for idx = 1, max_scan do
        local other = paths[idx]
        if other ~= p then
            local gap = (p.score or 0) - (other.score or 0)
            if #other.blocks ~= n_chars or other.tail ~= p.tail then
                if n_words == 1 and gap <= 6.0 then
                    cross_len[#cross_len + 1] = other
                elseif n_words >= 2 and other.tail == p.tail and gap <= 3.5 then
                    for k, w in ipairs(words) do
                        local a, b
                        for j, ob in ipairs(other.blocks) do
                            if ob.edge.from == w.from then a = j end
                            if ob.edge.to == w.to then b = j; break end
                        end
                        if a and b and a <= b then
                            local parts = {}
                            for j = a, b do parts[#parts + 1] = other.blocks[j].text end
                            local sub = table.concat(parts)
                            if sub ~= w.text then
                                local list = rivals[k] or {}
                                rivals[k] = list
                                local dup = false
                                for _, x in ipairs(list) do if x == sub then dup = true; break end end
                                if not dup then
                                    list[#list + 1] = sub
                                    local rlist = real_rivals[k] or {}
                                    real_rivals[k] = rlist
                                    rlist[#rlist + 1] = sub
                                end
                            end
                        end
                    end
                end
            else
                for k, w in ipairs(words) do
                    if other.blocks[w.first].edge.from == w.from and other.blocks[w.last].edge.to == w.to then
                        local parts = {}
                        for j = w.first, w.last do parts[#parts + 1] = other.blocks[j].text end
                        local sub = table.concat(parts)
                        if sub ~= w.text then
                            local list = rivals[k] or {}
                            rivals[k] = list
                            local dup = false
                            for _, x in ipairs(list) do if x == sub then dup = true; break end end
                            if not dup then
                                list[#list + 1] = sub
                                local other_z = span_z(other, w.first, w.last)
                                local sub_freq = decode.word_freq(other_z, sub)
                                local own_f = own_freqs[k]
                                local is_multi = w.last > w.first
                                local is_exact_orig = other_z ~= w.z and decode.is_pure(other)
                                    and (sub_freq > 0 or gap <= 5.5)
                                local competitive
                                if is_exact_orig then
                                    competitive = true
                                elseif is_multi then
                                    if own_f > 0 then
                                        competitive = sub_freq > 0 and (sub_freq >= own_f * 0.08 or gap < 0 or (gap <= 1.2 and sub_freq >= own_f * 0.01))
                                    else
                                        competitive = sub_freq > 0 or gap <= 2.0
                                    end
                                else
                                    competitive = sub_freq >= math.max(500, own_f * 0.25) and gap <= 2.0
                                end
                                if competitive then
                                    local rlist = real_rivals[k] or {}
                                    real_rivals[k] = rlist
                                    rlist[#rlist + 1] = sub
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    local soft_alts = decode.soft_typo_alts(layout, raw, p, words)
    return words, rivals, real_rivals, cross_len, soft_alts
end

local function tree(ctx,layout,raw,p,paths,focus)
    local words, rivals, real_rivals, cross_len, soft_alts = analyze_path(layout, raw, p, paths)
    local n_words = #words
    local overview_mode = ctx and (ctx:get_property("nova_overview_mode") or "") or ""
    local overview_allowed = overview_mode ~= "off" and overview_mode ~= "focus_only"
    local n_chars = #p.blocks
    local has_sep = raw:find("'", 1, true) ~= nil
    local max_scan = math.min(8, #paths)

    -- 仅对多词长句中存在真实竞争词或弱软错键备选的未固定块标橙（u）；单块短词（如 你/你好/我更/其中）保持平静蓝块。
    local last_pinned = 0
    local aux_idx = 0
    for k, w in ipairs(words) do
        if w.pinned then last_pinned = k end
        if n_words >= 2 and not w.pinned
            and ((real_rivals[k] and #real_rivals[k] > 0) or (soft_alts and soft_alts[k] and #soft_alts[k] > 0)) then
            w.uncertain = true
        end
        if w.force_aux then
            local cands = decode.word_alts(layout, p.blocks, w.first, w.last, w.text, 2)
            if #cands > 0 then aux_idx = k end
        end
    end

    local page_size = effective_page_size(ctx)
    local whole_overview = n_chars == 1 or n_words == 1 or (n_chars == 2 and has_sep)
    -- 预计算未聚焦自动展开列的统一融合候选（与焦点列共用 collect_focus_alts），无实质备选时不标 o。
    local overview_idx, overview_all = 0, nil
    if focus == 0 then
        if aux_idx > 0 and #cross_len == 0 then
            local aw = words[aux_idx]
            local slash_locked = p.blocks[aw.last] and p.blocks[aw.last].edge and p.blocks[aw.last].edge.slash == true
            local alts = {}
            if slash_locked and n_chars <= 2 then
                local seen = { [p.text] = true }
                for idx = 1, max_scan do
                    local other = paths[idx]
                    if other ~= p and other.tail == "" and #other.blocks == n_chars and not seen[other.text] then
                        seen[other.text] = true
                        alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                    end
                end
            else
                alts = collect_focus_alts(layout, p, aw, aux_idx, soft_alts, real_rivals, rivals, nil, slash_locked)
            end
            if #alts > 0 then overview_idx, overview_all = aux_idx, alts end
        elseif overview_allowed then
            if whole_overview then
                if n_chars == 1 and p.tail ~= "" then
                    -- 正在敲下一音节声母（如 wog / wom / nih）：绝不挂带尾字母的项（我g），
                    -- 且仅保留真正高频的常用单字（如 uiy -> 式/诗/试/识），屏蔽 㦱/𢦴/𣂽 等生僻字。
                    local seen = { [p.text] = true }
                    local alts = {}
                    for idx = 1, max_scan do
                        local other = paths[idx]
                        if other ~= p and not seen[other.text] and #alts < page_size then
                            local keep = true
                            if other.tail ~= "" then
                                keep = false
                            elseif #other.blocks == 1 then
                                local f = decode.word_freq(other.blocks[1].edge.z, other.blocks[1].text)
                                keep = f >= 500
                            end
                            if keep then
                                seen[other.text] = true
                                alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                            end
                        end
                    end
                    if #alts > 0 then overview_idx, overview_all = 1, alts end
                elseif n_chars == 2 and has_sep then
                    -- 带显式隔音符的 2 字输入（如 so'yi / ye'ui）：仅列相近 2 字整串备选，绝不跨越分隔符拆成首字单字列表。
                    local seen = { [p.text] = true }
                    local alts = {}
                    for idx = 1, max_scan do
                        local other = paths[idx]
                        if other ~= p and other.tail == "" and #other.blocks == n_chars and not seen[other.text] then
                            local gap = (p.score or 0) - (other.score or 0)
                            if gap <= 2.5 then
                                seen[other.text] = true
                                alts[#alts + 1] = { text = other.text, from = 0, to = #raw }
                            end
                        end
                    end
                    if #alts > 0 then overview_idx, overview_all = 1, alts end
                elseif words[1] and not words[1].pinned then
                    local slash_locked = p.blocks[words[1].last] and p.blocks[words[1].last].edge and p.blocks[words[1].last].edge.slash == true
                    local alts = collect_focus_alts(
                        layout, p, words[1], 1, soft_alts, real_rivals, rivals,
                        (n_words == 1) and cross_len or nil,
                        slash_locked
                    )
                    if #alts > 0 then overview_idx, overview_all = 1, alts end
                end
            else
                -- 多词长句：优先从最后一个已选词块右边起挑最左 1 个橙块挂统一融合列；若右侧均已固定而左侧仍有橙块，回退扫描左侧。
                local function pick_overview(first_k, last_k)
                    for k = first_k, last_k do
                        local has_rivals = real_rivals[k] and #real_rivals[k] > 0
                        local has_soft = soft_alts and soft_alts[k] and #soft_alts[k] > 0
                        if words[k].uncertain and (has_rivals or has_soft) then
                            local alts = collect_focus_alts(layout, p, words[k], k, soft_alts, real_rivals, rivals)
                            if #alts > 0 then overview_idx, overview_all = k, alts; return true end
                        end
                    end
                    return false
                end
                if not pick_overview(last_pinned + 1, n_words) and last_pinned > 1 then
                    pick_overview(1, last_pinned - 1)
                end
            end
        end
    end

    local lines = {}
    for k, w in ipairs(words) do
        local selected = k == focus
        local is_aux_show = focus == 0 and aux_idx == k and overview_idx == k
        local overview = focus == 0 and overview_idx == k
        local flag = (w.pinned and "1" or "0")
            .. (selected and "f" or overview and "o" or "")
            .. (is_aux_show and "x" or "")
            .. ((w.uncertain and not selected and not is_aux_show) and "u" or "")
            .. "a0"
        -- 第 4 列用空格标出块内真实音节边界（供 nova-ui 正确切分变长小写辅码/全拼字母行，避免 wopheni 错切为 wo ph en i）。
        local code_parts = {}
        for j = w.first, w.last do
            local e = p.blocks[j].edge
            code_parts[#code_parts + 1] = raw:sub(e.from + 1, e.to)
        end
        local code_col = #code_parts > 1 and table.concat(code_parts, " ")
            or (#code_parts[1] ~= 2 and (code_parts[1] .. " ") or code_parts[1])
        local row = { flag, w.from, w.to, code_col, w.text .. SEP }
        if selected then
            -- 焦点词块：三段融合候选列，每页 page_size 条并标 p<页>/<总页>。
            local all_alts = collect_focus_alts(
                layout, p, w, k, soft_alts, real_rivals, rivals,
                (n_words == 1) and cross_len or nil
            )
            local total_pages = math.max(1, math.ceil(#all_alts / page_size))
            local p_idx, p_focus, p_raw = (ctx and ctx:get_property("nova_ps_page") or ""):match("^(%d+):(%d+):(.*)$")
            local page = (tonumber(p_focus) == focus and p_raw == raw)
                and math.min(tonumber(p_idx) or 0, total_pages - 1) or 0
            if total_pages > 1 then
                row[1] = row[1] .. "p" .. (page + 1) .. "/" .. total_pages
            end
            local start_i = page * page_size + 1
            local end_i = math.min(#all_alts, (page + 1) * page_size)
            for j = start_i, end_i do
                local item = all_alts[j]
                row[#row + 1] = table.concat({ item.text, "", item.to, item.from }, SEP)
            end
        elseif overview and overview_all then
            local total_pages = math.max(1, math.ceil(#overview_all / page_size))
            if total_pages > 1 then
                row[1] = row[1] .. "p1/" .. total_pages
            end
            local end_i = math.min(#overview_all, page_size)
            for j = 1, end_i do
                local item = overview_all[j]
                row[#row + 1] = table.concat({ item.text, "", item.to, item.from }, SEP)
            end
        end
        lines[#lines + 1] = table.concat(row, "\t")
    end
    if p.tail ~= "" and (#words == 0 or #p.tail > 1) then
        local flags = #p.tail == 1 and "0a0" or "0ta0"
        lines[#lines + 1] = table.concat({ flags, #raw - #p.tail, #raw, p.tail, p.tail .. SEP }, "\t")
    end
    return table.concat(lines, "\n")
end

-- Slash positions are one-based, edge starts zero-based. These are session
-- intervals only: they are never stored in the user's preference file.
local function locks(ctx)
    local result={}
    for pos,start in ctx:get_property("nova_ps_locks"):gmatch("(%d+):(%d+)") do
        result[tonumber(pos)]=tonumber(start)
    end
    return result
end

local function save_locks(ctx,map)
    local rows={}
    for pos,start in pairs(map) do rows[#rows+1]=pos..":"..start end
    table.sort(rows)
    ctx:set_property("nova_ps_locks",table.concat(rows,","))
end

-- A pending initial is a separate display hypothesis, never a decoded word.
-- Use the previous *winning* snapshot, not the dictionary leader. It has no
-- learning proof, cannot feed the beam, and lives for just one extra key.
local function pending(raw,previous,paths,preference,prior,layout,history)
    local lead = layout and layout.lead or ""
    local best = paths[1]
    -- 全拼未完成半截音节（1–5 键，如 zhongg 里的 g）：从历史帧保住已完成前文，避免闪烁。
    if layout and layout.is_quanpin and best and best.tail ~= "" and best.tail:match("^[a-z]+$") then
        local done_len = #raw - #best.tail
        local frame = history and done_len > 0 and history[done_len]
        local prev_path = frame and frame.raw == raw:sub(1, done_len) and frame.path
        if prev_path and prev_path.tail == "" and #prev_path.blocks > 0 then
            local path = { blocks = prev_path.blocks, text = prev_path.text, tail = best.tail, score = best.score }
            table.insert(paths, 1, path)
            paths[9] = nil
            return true
        end
    end
    if not previous or previous.tail~="" then return false end
    local last_ch=raw:sub(-1)
    local is_lead_tail=last_ch=="`" or (lead~="" and last_ch==lead)
    if not is_lead_tail and not last_ch:match("%l") then return false end
    local n=#previous.blocks
    local last=previous.blocks[n]
    if not last then return false end
    if is_lead_tail then
        if #best.tail==1 and last.edge.to==#raw-1 then
            local path={blocks=previous.blocks,text=previous.text,tail=last_ch,score=best.score}
            table.insert(paths,1,path)
            paths[9]=nil
            return true
        end
        return false
    end
    if layout and layout.is_quanpin then return false end
    local tail=best.blocks[#best.blocks]
    if tail and tail.edge.to==#raw and tail.edge.force then return false end
    -- A lone initial cannot by itself add a complete syllable. If a
    -- different cut borrows a letter from a well-supported shape prefix,
    -- let the previous snapshot compete for this key only. Do not replace
    -- a complete pure reading or a real dictionary tail with this guess.
    if n>=3 and #raw-1>2*n+1 and not raw:find("[^a-z;]")
        and #best.blocks>n and #raw>2*#best.blocks
        and best.token and #best.token.edges==1
        and tail and tail.edge.to==#raw and tail.edge.from~=last.edge.from
        and prior and prior.text==previous.text and prior.score-best.score>=math.log(100)
        and best.text:sub(1,#previous.text)~=previous.text then
        return "mixed"
    end
    -- Even-length mixed input can still end in a new initial. When
    -- splitting it would rewrite earlier syllables, let the LM compare a
    -- one-key continuation. Do not compete with a shape which extends the
    -- very same last syllable or with a longer complete reading.
    -- A complete dictionary tail outranks a speculative pending initial;
    -- do not let a previously longer mis-segmentation hide a real word.
    -- A new complete pair normally wins. Allow the previous path to
    -- compete only on comparable shape evidence, or when the new cut
    -- destroys a dictionary-backed prefix with a large log-score drop.
    if n>=3 and #raw-1>2*n and not raw:find("[^a-z;]")
        and best.token and #best.token.edges==1
        and tail and tail.edge.to==#raw and #best.blocks==n
        and tail.edge.from~=last.edge.from and best.text~=previous.text then
        if #raw%2==0 and #last.edge.aux>0 and #tail.edge.aux==#last.edge.aux then
            return "mixed"
        end
        if prior and prior.text==previous.text and prior.token and #prior.token.edges>=2
            and prior.score-best.score>=math.log(100) then
            return "mixed"
        end
    end
    -- If there is no complete path at all, the previous LM selection
    -- is stronger evidence than the partial graph's dictionary leader.
    if #best.tail==1 and last.edge.to==#raw-1 and not raw:find("[^a-z;]") then
        local path={blocks=previous.blocks,text=previous.text,tail=raw:sub(-1),score=best.score}
        table.insert(paths,1,path)
        paths[9]=nil
        return true
    end
    if #last.edge.aux==1 and not last.edge.force then return false end
    if tail and tail.edge.to==#raw and #tail.edge.aux==2 then return false end
    if tail and #tail.edge.aux==1 and tail.edge.from==last.edge.from then
        local e=tail.edge
        if best.text==previous.text then return false end
        local count=e.chars[1][2]
        local base=last.edge.chars[1][2]
        local bonus=preference(e.z,raw:sub(e.from+1),tail.text)
        if bonus>=1 or (n==1 and count>=5000 and count>=base*0.075) then return false end
    end
    -- Don't hold back a complete mixed path after a prior ambiguous single
    -- shape. A clean pair boundary or a completed double shape is stable.
    if tail and tail.edge.aux=="" and #best.blocks>n then return false end
    local suffix=raw:match("[a-z;]+$") or ""
    if #suffix%2==0 and not last.edge.force then return false end
    -- A full *new* syllable after a different cut may be stronger than
    -- an accidental ordinary pair. Let the LM compare it with the prefix.
    if tail and tail.edge.to==#raw and tail.edge.aux=="" and not last.edge.force
        and #best.blocks>=n and #last.edge.aux==0 then return "compete" end
    for j,p in ipairs(paths) do
        if p.text==previous.text then
            table.remove(paths,j)
            table.insert(paths,1,p)
            return true
        end
    end
    local path={blocks=previous.blocks,text=previous.text,tail=raw:sub(-1),score=best.score}
    table.insert(paths,1,path)
    paths[9]=nil
    return true
end

-- 第九项只供手选。先找模型对上轮首选的另一种续写；若整个前缀消失，
-- 可接本轮首提议的末字。其他前缀必须两轮都有证据。绝不回流评分或历史。
local function continuation(ctx,raw,paths,frame)
    if #paths~=8 or not frame then return end
    local base,last=paths[1],frame.path.text
    local n=#base.blocks
    local prev_to=n>=2 and base.blocks[n-1] and base.blocks[n-1].edge.to
    if not prev_to or frame.raw~=raw:sub(1,prev_to) or #last==0 then return end
    local present,prefixes={},{}
    for _,p in ipairs(paths) do
        present[p.text]=true
        if #p.blocks==n then prefixes[p.text:sub(1,utf8.offset(p.text,-1)-1)]=true end
    end
    local best,fallback,tail
    for text in ctx:get_property("nova_ps_proposals"):gmatch("[^\n]+") do
        if utf8.len(text)==n then
            local pos=utf8.offset(text,-1)
            local prefix=text:sub(1,pos-1)
            tail=tail or text:sub(pos)
            if not present[text] then
                if prefix==last then best=text;break end
                if not fallback and frame.options[prefix] and not prefixes[prefix] then fallback=text end
            end
        end
    end
    if not prefixes[last] and tail then best=best or last..tail end
    local text=best or fallback
    if not text or present[text] then return end
    local blocks={}
    for i,b in ipairs(base.blocks) do
        blocks[i]={edge=b.edge,text=text:sub(utf8.offset(text,i),utf8.offset(text,i+1)-1)}
    end
    paths[9]={text=text,blocks=blocks,tail="",score=base.score,prev={},
              token={text=text,z=decode.readings(base),raw=raw}}
end

local QP_INITIAL_KEY = {
    b="b", p="p", m="m", f="f", d="d", t="t", n="n", l="l",
    g="g", k="k", h="h", j="j", q="q", x="x", r="r", z="z",
    c="c", s="s", y="y", w="w", zh="v", ch="i", sh="u",
}

local QP_SYLL_ALIAS = { nue = "nve", lue = "lve" }
for _, initial in ipairs({ "j", "q", "x", "y" }) do
    for _, final in ipairs({ "", "e", "an", "n" }) do
        QP_SYLL_ALIAS[initial .. "v" .. final] = initial .. "u" .. final
    end
end
local QP_SHORTHAND_UO = decode.QP_SHORTHAND_UO or {}

-- 全拼简拼确定性切分（精确全拼音节优先，开启 typo_correct 时含 13 组省介音简化，不让纠错表吞并后继声母；单独尾声母留给半截音节）。
local function qp_jianpin_units(qp_code_map, raw, typo_on)
    if typo_on == nil then typo_on = true end
    local n = #raw
    local dp = { [0] = { cost = 0, abbr = 0, count = 0 } }
    for i = 0, n - 1 do
        local cur = dp[i]
        if cur then
            if raw:sub(i + 1, i + 1) == "'" then
                local nxt = dp[i + 1]
                if not nxt or cur.cost < nxt.cost then
                    dp[i + 1] = { cost = cur.cost, abbr = cur.abbr, count = cur.count, prev = i, skip = true }
                end
            else
                local max_l = math.min(6, n - i)
                for len = 1, max_l do
                    local chunk = raw:sub(i + 1, i + len)
                    if chunk:find("'", 1, true) then break end
                    local canon = QP_SYLL_ALIAS[chunk] or chunk
                    local z = qp_code_map[canon]
                    local sh = (not z and typo_on) and QP_SHORTHAND_UO[chunk] or nil
                    local sz = sh and qp_code_map[sh] or nil
                    local cand_cost, cand_abbr, cand_code
                    if z then
                        cand_cost, cand_abbr, cand_code = cur.cost - 0.01 * len, cur.abbr, z
                    elseif sz then
                        cand_cost, cand_abbr, cand_code = cur.cost + 0.05 - 0.01 * len, cur.abbr, sz
                    elseif len <= 2 and QP_INITIAL_KEY[chunk] then
                        cand_cost, cand_abbr, cand_code = cur.cost + 1.0 - 0.01 * len, cur.abbr + 1, QP_INITIAL_KEY[chunk] .. "V"
                    end
                    if cand_code then
                        local j = i + len
                        local nxt = dp[j]
                        if not nxt or cand_cost < nxt.cost - 1e-9 then
                            dp[j] = {
                                cost = cand_cost, abbr = cand_abbr, count = cur.count + 1,
                                prev = i, from = i, to = j, z = cand_code, is_abbr = (z == nil and sz == nil),
                            }
                        end
                    end
                end
            end
        end
    end
    local tail = dp[n]
    if not tail or tail.abbr == 0 or tail.count < 2 then return nil end
    -- 仅末尾有一个未打完声母且前面全是完整音节（如 nihaosh / zhongg）时不当简拼，留给半截音节保前缀。
    if tail.abbr == 1 and tail.is_abbr then return nil end
    local rev = {}
    local idx = n
    local pending_to = nil
    while idx > 0 do
        local node = dp[idx]
        if not node then return nil end
        if node.skip then
            pending_to = pending_to or idx
        else
            rev[#rev + 1] = { from = node.from, to = pending_to or node.to, z = node.z, is_abbr = node.is_abbr }
            pending_to = nil
        end
        idx = node.prev
    end
    local out = {}
    for i = #rev, 1, -1 do out[#out + 1] = rev[i] end
    return out
end

-- 单键声母（含零声母键 a/e/o，如小鹤/自然码 avwm -> aVvVwVmV 按照我们）转自然码简拼声母。
local function sp_initial_code(layout, ch)
    local zi = layout.initial_map and layout.initial_map[ch]
    if zi then return zi end
    if (ch == "a" or ch == "e" or ch == "o") and layout.sp and layout.sp[ch .. ch] then
        return ch
    end
    return nil
end

-- 双拼（explicit 与 lower）含隔音符 ' 的简拼切分（如 wo'm -> wo + mV，ye'ui 全完整对返回 nil 零打扰）。
local function sp_sep_units(layout, raw)
    if not raw:find("'", 1, true) then return nil end
    if not layout.initial_map or not layout.sp then return nil end
    local units, abbr_count = {}, 0
    local pos, n = 0, #raw
    while pos < n do
        local sep = raw:find("'", pos + 1, true)
        local seg_end = sep and (sep - 1) or n
        local seg_str = raw:sub(pos + 1, seg_end)
        if #seg_str == 0 then
            if #units > 0 and sep then units[#units].to = sep end
            pos = sep or n
        elseif #seg_str == 1 then
            local zi = sp_initial_code(layout, seg_str)
            if not zi then return nil end
            units[#units + 1] = { from = pos, to = sep or seg_end, z = zi .. "V", is_abbr = true }
            abbr_count = abbr_count + 1
            pos = sep or n
        else
            local all_full = (#seg_str % 2 == 0)
            local full_list
            if all_full then
                full_list = {}
                for j = 0, #seg_str - 2, 2 do
                    local pair = seg_str:sub(j + 1, j + 2)
                    local py = layout.sp[pair]
                    local z = py and layout.codes[py]
                    if not z then all_full = false; break end
                    full_list[#full_list + 1] = { from = pos + j, to = pos + j + 2, z = z, is_abbr = false }
                end
            end
            if all_full then
                for _, u in ipairs(full_list) do units[#units + 1] = u end
                if sep and #units > 0 then units[#units].to = sep end
            else
                for j = 0, #seg_str - 1 do
                    local ch = seg_str:sub(j + 1, j + 1)
                    local zi = sp_initial_code(layout, ch)
                    if not zi then return nil end
                    units[#units + 1] = { from = pos + j, to = pos + j + 1, z = zi .. "V", is_abbr = true }
                    abbr_count = abbr_count + 1
                end
                if sep and #units > 0 then units[#units].to = sep end
            end
            pos = sep or n
        end
    end
    if abbr_count == 0 or #units < 2 then return nil end
    return units
end

local function jp_query(tr, jp_code, want_len, max_hits, no_sentence)
    if not tr or not Segment or not Set or not jp_code or jp_code == "" then return {} end
    local jp_seg = Segment(0, #jp_code)
    jp_seg.tags = Set { "abc" }
    local ok_q, xlation = pcall(function() return tr:query(jp_code, jp_seg) end)
    if not ok_q or not xlation then return {} end
    local out, seen, checked = {}, {}, 0
    for cand in xlation:iter() do
        checked = checked + 1
        if checked > 32 then break end
        if cand._end == #jp_code and utf8.len(cand.text) == want_len
            and (not no_sentence or cand.type ~= "sentence")
            and not seen[cand.text] then
            seen[cand.text] = true
            out[#out + 1] = { text = cand.text, is_word = cand.type ~= "sentence" }
            if #out >= max_hits then break end
        end
    end
    return out
end

local function assign_jp_groups(tr, run_units, text, gid_state)
    local m = #run_units
    local gids = {}
    if m <= 4 then
        gid_state.next = gid_state.next + 1
        for i = 1, m do gids[i] = gid_state.next end
        return gids
    end
    local chars = {}
    for _, cp in utf8.codes(text) do chars[#chars + 1] = utf8.char(cp) end
    local i = 1
    while i <= m do
        local matched = 1
        for len = math.min(4, m - i + 1), 2, -1 do
            local sub_parts, sub_txt = {}, {}
            for k = i, i + len - 1 do
                sub_parts[#sub_parts + 1] = run_units[k].z
                sub_txt[#sub_txt + 1] = chars[k]
            end
            local want = table.concat(sub_txt)
            local hits = jp_query(tr, table.concat(sub_parts), len, 6, true)
            local found = false
            for _, h in ipairs(hits) do
                if h.text == want then found = true; break end
            end
            if found then matched = len; break end
        end
        gid_state.next = gid_state.next + 1
        for k = i, i + matched - 1 do gids[k] = gid_state.next end
        i = i + matched
    end
    return gids
end

local function make_jp_blocks(run_units, text, gids, pinned)
    local blocks, idx = {}, 0
    for _, cp in utf8.codes(text) do
        idx = idx + 1
        local r = run_units[idx]
        local ch = utf8.char(cp)
        blocks[idx] = {
            edge = {
                from = r.from, to = r.to, py_len = r.to - r.from, z = r.z,
                aux = "", force = false, slash = false,
                jp = true, jp_group = gids and gids[idx] or nil,
                pin = pinned and ch or nil,
                chars = { { ch, 1 } },
            },
            text = ch,
        }
    end
    return blocks
end

-- 将简拼切分拆为完整音节段与简拼段，分段解码（支持 pins 与邻字整词吸收）后确定性合成为完整路径。
local function compose_jp_segments(tr, layout, raw, unit_ranges, cur_pins, preference)
    local runs, raw_runs = {}, {}
    for _, u in ipairs(unit_ranges) do
        local last = runs[#runs]
        if last and last.is_abbr == u.is_abbr then
            last.units[#last.units + 1] = u
            raw_runs[#raw_runs].units[#raw_runs[#raw_runs].units + 1] = u
        else
            runs[#runs + 1] = { is_abbr = u.is_abbr, units = { u } }
            raw_runs[#raw_runs + 1] = { is_abbr = u.is_abbr, units = { u } }
        end
    end
    -- 简拼段向左右吸收相邻完整音节以组成词典整词：
    -- 1) 优先三向整词（如 wei + sh + me -> 为什么）；
    -- 2) 其次右向整词（如 zai + sh + me -> 在 + 什么，优于 在世/再说 + 么）；
    -- 3) 最后左向整词（如 zhong + gr -> 中国人）。
    -- 若发生吸收，同时保留未吸收版本参与候选合并，避免生僻跨界词拆坏完整双字词（如 ztfengding -> 主体封顶）。
    local did_absorb = false
    local i = 1
    while i <= #runs do
        local r = runs[i]
        if r.is_abbr and #r.units <= 6 then
            local prev = i > 1 and (not runs[i - 1].is_abbr) and runs[i - 1] or nil
            local nxt = i < #runs and (not runs[i + 1].is_abbr) and runs[i + 1] or nil
            local left_u = prev and prev.units[#prev.units] or nil
            local right_u = nxt and nxt.units[1] or nil
            local can_left = left_u and raw:sub(left_u.to, left_u.to) ~= "'" and not (cur_pins and cur_pins[left_u.from])
            local can_right = right_u and raw:sub(r.units[#r.units].to, r.units[#r.units].to) ~= "'" and not (cur_pins and cur_pins[right_u.from])
            local r_parts = {}
            for _, u in ipairs(r.units) do r_parts[#r_parts + 1] = u.z end
            local r_code = table.concat(r_parts)
            local absorbed_left, absorbed_right = false, false
            if can_left and can_right and #r.units <= 4 then
                local hits = jp_query(tr, left_u.z .. r_code .. right_u.z, #r.units + 2, 1, true)
                if #hits > 0 then absorbed_left, absorbed_right = true, true end
            end
            if not absorbed_left and not absorbed_right and can_right and #r.units <= 5 then
                local hits = jp_query(tr, r_code .. right_u.z, #r.units + 1, 1, true)
                if #hits > 0 then absorbed_right = true end
            end
            if not absorbed_left and not absorbed_right and can_left then
                local hits = jp_query(tr, left_u.z .. r_code, #r.units + 1, 1, true)
                if #hits > 0 then absorbed_left = true end
            end
            if absorbed_right then
                did_absorb = true
                r.units[#r.units + 1] = right_u
                table.remove(nxt.units, 1)
                if #nxt.units == 0 then table.remove(runs, i + 1) end
            end
            if absorbed_left then
                did_absorb = true
                table.insert(r.units, 1, left_u)
                prev.units[#prev.units] = nil
                if #prev.units == 0 then
                    table.remove(runs, i - 1)
                    i = i - 1
                end
            end
        end
        i = i + 1
    end

    local function eval_runs(run_list)
        -- 简拼段若内部有用户 pin，先按 pin 拆成固定子段与未固定子段。
        local expanded_runs = {}
        local function split_abbr_by_pins(run_units)
            local seg_from = run_units[1].from
            local seg_to = run_units[#run_units].to
            local pin_list = {}
            for a, v in pairs(cur_pins or {}) do
                if a >= seg_from and v.to <= seg_to then
                    pin_list[#pin_list + 1] = { from = a, to = v.to, text = v.text }
                end
            end
            if #pin_list == 0 then
                expanded_runs[#expanded_runs + 1] = { is_abbr = true, units = run_units }
                return
            end
            table.sort(pin_list, function(x, y) return x.from < y.from end)
            local cur_slice = {}
            local u_idx = 1
            while u_idx <= #run_units do
                local matched_pin, end_idx
                for _, pn in ipairs(pin_list) do
                    if pn.from == run_units[u_idx].from then
                        for k = u_idx, #run_units do
                            if run_units[k].to == pn.to then matched_pin, end_idx = pn, k; break end
                        end
                        if matched_pin then break end
                    end
                end
                if matched_pin then
                    if #cur_slice > 0 then
                        expanded_runs[#expanded_runs + 1] = { is_abbr = true, units = cur_slice }
                        cur_slice = {}
                    end
                    local sub = {}
                    for k = u_idx, end_idx do sub[#sub + 1] = run_units[k] end
                    expanded_runs[#expanded_runs + 1] = { is_pin = true, pin = matched_pin, units = sub }
                    u_idx = end_idx + 1
                else
                    cur_slice[#cur_slice + 1] = run_units[u_idx]
                    u_idx = u_idx + 1
                end
            end
            if #cur_slice > 0 then
                expanded_runs[#expanded_runs + 1] = { is_abbr = true, units = cur_slice }
            end
        end
        for _, r in ipairs(run_list) do
            if r.is_abbr then split_abbr_by_pins(r.units)
            else expanded_runs[#expanded_runs + 1] = r end
        end

        local gid_state = { next = 0 }
        local seg_opts = {}
        for _, r in ipairs(expanded_runs) do
            local seg_from = r.units[1].from
            local seg_to = r.units[#r.units].to
            if r.is_pin then
                local pn = r.pin
                local ulen = utf8.len(pn.text) or 0
                local blocks
                if ulen == #r.units then
                    gid_state.next = gid_state.next + 1
                    local gids = {}
                    for k = 1, #r.units do gids[k] = gid_state.next end
                    blocks = make_jp_blocks(r.units, pn.text, gids, true)
                else
                    blocks = { {
                        edge = {
                            from = pn.from, to = pn.to, py_len = pn.to - pn.from, z = "--",
                            aux = "", force = true, slash = false, typo = false,
                            pin = pn.text, span_pin = true, chars = { { pn.text, 1000000 } },
                        },
                        text = pn.text,
                    } }
                end
                seg_opts[#seg_opts + 1] = { { text = pn.text, blocks = blocks, score = 0 } }
            elseif not r.is_abbr then
                local sub_raw = raw:sub(seg_from + 1, seg_to)
                local sub_pins = {}
                for a, v in pairs(cur_pins or {}) do
                    if a >= seg_from and v.to <= seg_to then
                        sub_pins[a - seg_from] = { to = v.to - seg_from, text = v.text }
                    end
                end
                local sub_paths, sub_cov = decode.decode(layout, sub_raw, sub_pins, preference, {})
                if sub_cov ~= #sub_raw or not sub_paths or #sub_paths == 0 then return nil end
                local opts = {}
                for idx = 1, math.min(4, #sub_paths) do
                    local sp = sub_paths[idx]
                    local shifted = {}
                    for j, b in ipairs(sp.blocks) do
                        local oe = b.edge
                        local ne = {}
                        for ek, ev in pairs(oe) do ne[ek] = ev end
                        ne.from = oe.from + seg_from
                        ne.to = oe.to + seg_from
                        shifted[j] = { edge = ne, text = b.text }
                    end
                    opts[#opts + 1] = {
                        text = sp.text, blocks = shifted,
                        score = sp.score - sub_paths[1].score,
                    }
                end
                seg_opts[#seg_opts + 1] = opts
            else
                local parts = {}
                for _, u in ipairs(r.units) do parts[#parts + 1] = u.z end
                local hits = jp_query(tr, table.concat(parts), #r.units, 8, false)
                if #hits == 0 then return nil end
                local opts = {}
                for idx, h in ipairs(hits) do
                    local gids = assign_jp_groups(tr, r.units, h.text, gid_state)
                    opts[#opts + 1] = {
                        text = h.text,
                        blocks = make_jp_blocks(r.units, h.text, gids, false),
                        score = -0.3 * (idx - 1),
                    }
                end
                seg_opts[#seg_opts + 1] = opts
            end
        end

        local b_list = { { text = "", blocks = {}, score = 0 } }
        for _, opts in ipairs(seg_opts) do
            local nxt = {}
            for _, base in ipairs(b_list) do
                for _, opt in ipairs(opts) do
                    local blks = {}
                    for _, b in ipairs(base.blocks) do blks[#blks + 1] = b end
                    for _, b in ipairs(opt.blocks) do blks[#blks + 1] = b end
                    nxt[#nxt + 1] = {
                        text = base.text .. opt.text,
                        blocks = blks,
                        score = base.score + opt.score,
                    }
                end
            end
            table.sort(nxt, function(a, b)
                if a.score ~= b.score then return a.score > b.score end
                return a.text < b.text
            end)
            local pruned, seen = {}, {}
            for _, item in ipairs(nxt) do
                if not seen[item.text] then
                    seen[item.text] = true
                    pruned[#pruned + 1] = item
                    if #pruned >= 8 then break end
                end
            end
            b_list = pruned
            if #b_list == 0 then return nil end
        end
        return b_list
    end

    local beam = eval_runs(runs)
    if did_absorb then
        local raw_beam = eval_runs(raw_runs)
        if raw_beam and #raw_beam > 0 then
            local pruned, seen = {}, {}
            local function take(list, quota, penalty)
                local n = 0
                for _, item in ipairs(list or {}) do
                    if not seen[item.text] then
                        seen[item.text] = true
                        pruned[#pruned + 1] = penalty == 0 and item or {
                            text = item.text,
                            blocks = item.blocks,
                            score = item.score - penalty,
                        }
                        n = n + 1
                        if n >= quota or #pruned >= 8 then break end
                    end
                end
            end
            take(beam, 4, 0)
            take(raw_beam, 4, 0.05)
            if #pruned < 8 then take(beam, 8, 0) end
            if #pruned < 8 then take(raw_beam, 8, 0.05) end
            table.sort(pruned, function(a, b)
                if a.score ~= b.score then return a.score > b.score end
                return a.text < b.text
            end)
            beam = pruned
        end
    end
    if not beam or #beam == 0 then return nil end

    local out = {}
    for _, item in ipairs(beam) do
        out[#out + 1] = {
            text = item.text, blocks = item.blocks, tail = "",
            score = item.score, prev = {},
            token = { text = item.text, z = "", raw = raw },
            no_proof = true, is_jp = true,
        }
    end
    return out
end

-- 双拼滑动混合简拼切分（供 sp_mixed 开启时处理 tadcl -> ta+dc+lV、nimfhcm -> ni+mf+hc+mV 等）：
-- 优先切合法 2 键双拼，否则单键作声母 + V；至少含 1 个单声母且不少于 2 单元。
local function sp_slide_units(layout, raw)
    if not layout.initial_map or not layout.sp or #raw < 3 then return nil end
    local units, abbr_count = {}, 0
    local pos, n = 0, #raw
    while pos < n do
        if pos + 2 <= n then
            local pair = raw:sub(pos + 1, pos + 2)
            local py = layout.sp[pair]
            local z = py and layout.codes[py]
            if z then
                units[#units + 1] = { from = pos, to = pos + 2, z = z, is_abbr = false }
                pos = pos + 2
                goto continue_slide
            end
        end
        local ch = raw:sub(pos + 1, pos + 1)
        local zi = sp_initial_code(layout, ch)
        if not zi then return nil end
        units[#units + 1] = { from = pos, to = pos + 1, z = zi .. "V", is_abbr = true }
        abbr_count = abbr_count + 1
        pos = pos + 1
        ::continue_slide::
    end
    if abbr_count == 0 or #units < 2 then return nil end
    return units
end

-- lower 模式下检测 5+ 键多块路径是否仅靠生僻/零频裸小写辅码硬凑出来（如 zggcd -> 增|夰、tadcl -> 他|刂）。
-- 严守 3–4 键单字精确辅码（wopd / nire / wog / wom / zgz）绝不触发。
local function lower_garbage_aux_rescue(p, raw)
    if not p or p.tail ~= "" or #raw < 5 or not p.blocks or #p.blocks < 2 then return false end
    for _, b in ipairs(p.blocks) do
        local e = b.edge
        if e and e.aux ~= "" and not e.force and not e.pin and not e.span_pin then
            local f = decode.word_freq(e.z, b.text)
            if f < 500 then return true end
        end
    end
    return false
end

local function jp_hits_to_paths(tr, unit_ranges, raw, raw_hits, seen, base_score, step)
    local gid_state = { next = 0 }
    local hits = {}
    for _, h in ipairs(raw_hits) do
        if not seen[h.text] then
            seen[h.text] = true
            local gids = assign_jp_groups(tr, unit_ranges, h.text, gid_state)
            hits[#hits + 1] = {
                text = h.text, blocks = make_jp_blocks(unit_ranges, h.text, gids, false), tail = "",
                score = base_score - step * (#hits),
                prev = {}, token = { text = h.text, z = "", raw = raw },
                no_proof = true, is_jp = true,
            }
        end
    end
    return hits
end

-- 只读查 script_translator 的简拼词表（nova_wx_jp）：
-- 1) 全拼长句混打简拼（如 woxiangqubj / zhonggr / wmjtzmq），分段合成完整路径并送 GPT-2 重排；
-- 2) 双拼（explicit 与 lower 双模式零冲突分层）：
--    - 完整双拼（decode.sp_pair_to_zrm ~= nil）与已知英文词（english=true）零打扰；
--    - 隔音符显式简拼（wo'm / h'd / qk'w'm / tadc'l）：双模式均直出首选；
--    - 纯简拼未覆盖（wm / rmb / avwm / wmjtzmq / zgr）：双模式直出首选（首对合法时严限词典整词防句中奇键闪烁）；
--    - lower 5+ 键多块生僻辅码兜底（zggcd -> 中国共产党）及可选 sp_mixed 滑动（tadcl -> 他到了）；
--    - lower 3–6 键合法辅码命中时（bjs / gwy / wopd）：严守辅码首选，真实整词简拼仅作候选列备选。
local function query_jianpin(env, ctx, layout, raw, paths, covered, cur_pins, preference)
    if not layout.jianpin_on or (layout.mode ~= "explicit" and layout.mode ~= "lower") or raw:find("[^a-z']") then
        return paths, covered, false
    end
    if not env.jp_translator and Component and Component.Translator then
        local ok_tr, tr = pcall(Component.Translator, env.engine, "", "script_translator@translator")
        if ok_tr then env.jp_translator = tr end
    end
    local tr = env.jp_translator
    if not tr or not Segment or not Set then return paths, covered, false end

    if layout.is_quanpin then
        if not layout.qp or not layout.qp.code then return paths, covered, false end
        local top_has_typo = false
        if covered == #raw and paths and paths[1] then
            for _, b in ipairs(paths[1].blocks or {}) do
                if b.edge and b.edge.typo then top_has_typo = true; break end
            end
            if not top_has_typo then return paths, covered, false end
        end
        local unit_ranges = qp_jianpin_units(layout.qp.code, raw, layout.typo_on)
        if not unit_ranges or #unit_ranges == 0 then return paths, covered, false end
        local combined = compose_jp_segments(tr, layout, raw, unit_ranges, cur_pins, preference)
        if not combined or #combined == 0 then return paths, covered, false end
        if covered < #raw then
            return combined, #raw, true
        end
        -- decode 靠 typo 边覆盖全串时，把简拼合成路径并入候选列，与 typo 路径一起交由 GPT-2 整句竞争。
        local out, seen = {}, {}
        for _, p in ipairs(paths) do
            if not seen[p.text] then
                seen[p.text] = true
                out[#out + 1] = p
            end
        end
        local anchor_score = paths[1] and paths[1].score or 0
        local added = 0
        for idx, cp in ipairs(combined) do
            if not seen[cp.text] and added < 3 then
                seen[cp.text] = true
                cp.score = anchor_score - 0.5 - 0.3 * (idx - 1)
                if #out < 8 then
                    out[#out + 1] = cp
                else
                    out[8 - added] = cp
                end
                added = added + 1
            end
        end
        return out, covered, false
    end

    -- 双拼（explicit 与 lower）：完整双拼零打扰。
    local is_lower = layout.mode == "lower"
    local has_sep = raw:find("'", 1, true) ~= nil
    if not has_sep then
        if #raw < 2 or #raw > 12 or decode.sp_pair_to_zrm(ctx, raw) ~= nil then
            return paths, covered, false
        end
        if next(cur_pins or {}) ~= nil then return paths, covered, false end
        -- 中英混输开启时，已知英文词（file / test / python / docker / github / iphone）绝不被简拼劫持。
        if ctx and ctx.get_option and ctx:get_option("english")
            and english_mod and english_mod.is_known_en and english_mod.is_known_en(ctx, raw) then
            return paths, covered, false
        end
        local imap = layout.initial_map
        if not imap then return paths, covered, false end
        local parts, unit_ranges, all_pure = {}, {}, true
        for i = 1, #raw do
            local zi = sp_initial_code(layout, raw:sub(i, i))
            if not zi then all_pure = false; break end
            local code = zi .. "V"
            parts[#parts + 1] = code
            unit_ranges[#unit_ranges + 1] = { from = i - 1, to = i, z = code, is_abbr = true }
        end
        local jp_code = all_pure and table.concat(parts) or nil
        local sp_mixed_on = ctx and ((ctx.get_property and ctx:get_property("nova_sp_mixed") == "1")
            or (hotkeys.sp_mixed and hotkeys.sp_mixed(ctx))) or false
        local garbage_rescue = is_lower and covered == #raw and lower_garbage_aux_rescue(paths[1], raw)
        local sp_mixed_rescue = sp_mixed_on and covered == #raw and #raw >= 5 and paths[1] and paths[1].blocks and #paths[1].blocks >= 2
        local seen = {}
        for _, p in ipairs(paths) do if p.tail == "" then seen[p.text] = true end end

        -- 1) 未覆盖（covered < #raw）、lower 5+ 键多块生僻辅码兜底，或显式开启 sp_mixed 的 5+ 键混输：零冲突直出简拼首选。
        if covered < #raw or garbage_rescue or sp_mixed_rescue then
            if all_pure then
                if covered == 0 and #raw >= 5 then
                    local combined = compose_jp_segments(tr, layout, raw, unit_ranges, cur_pins, preference)
                    if combined and #combined > 0 then
                        return combined, #raw, true
                    end
                end
                local head_valid_sp = layout.sp and layout.sp[raw:sub(1, 2)] ~= nil
                local only_words = (covered > 0 or head_valid_sp)
                local raw_hits = jp_query(tr, jp_code, #unit_ranges, 6, only_words)
                local hits = jp_hits_to_paths(tr, unit_ranges, raw, raw_hits, {}, (paths[1] and paths[1].score or 0), 0.3)
                if #hits > 0 then
                    return hits, #raw, true
                end
            end
            -- 可选 sp_mixed 滑动混输（如 tadcl -> 他到了、nimfhcm -> 你们好吗）：仅在显式开启 sp-mixed 插件时触发，
            -- 防止普通用户打长句奇数键（womfj）闪烁。
            if sp_mixed_on and #raw >= 3 then
                local slide = sp_slide_units(layout, raw)
                if slide then
                    if #slide <= 4 then
                        local sparts = {}
                        for _, u in ipairs(slide) do sparts[#sparts + 1] = u.z end
                        local sh = jp_query(tr, table.concat(sparts), #slide, 6, false)
                        local sh_paths = jp_hits_to_paths(tr, slide, raw, sh, {}, 0, 0.3)
                        if #sh_paths > 0 then return sh_paths, #raw, true end
                    else
                        local combined = compose_jp_segments(tr, layout, raw, slide, cur_pins, preference)
                        if combined and #combined > 0 then return combined, #raw, true end
                    end
                end
            end
            return paths, covered, false
        end

        -- 2) 已由音形/小写辅码完整覆盖（covered == #raw，且非完整双拼）：
        --    严守首选不动，仅挂真实词典整词简拼作备选（如 bjs -> 首选「绊」，备选「北京市」；gwy -> 首选「給/褂」，备选「公务员」）。
        if not all_pure or #raw > 6 or (is_lower and #raw < 3) then return paths, covered, false end
        local raw_hits = jp_query(tr, jp_code, #unit_ranges, is_lower and 2 or 3, true)
        local base_s = paths[1] and paths[1].score or 0
        local hits = jp_hits_to_paths(tr, unit_ranges, raw, raw_hits, seen, base_s - 1.2, 0.3)
        if #hits == 0 then return paths, covered, false end
        local out = {}
        for _, p in ipairs(paths) do out[#out + 1] = p end
        for _, h in ipairs(hits) do
            if #out >= 8 then break end
            out[#out + 1] = h
        end
        return out, covered, false
    end

    -- 双拼（explicit 与 lower）含隔音符 '（如 wo'm -> 我们、h'd -> 很多、qk'w'm -> 请我们、tadc'l -> 他到了）；
    -- 若本身已是完整双拼（如 ye'ui）则零打扰。
    if covered == #raw then return paths, covered, false end
    local unit_ranges = sp_sep_units(layout, raw)
    if not unit_ranges then return paths, covered, false end
    -- 短词（<= 4 字且无 pin，如 wo'm）直接整串查简拼词表以保词频排序；长句走分段合成。
    if #unit_ranges <= 4 and next(cur_pins or {}) == nil then
        local parts = {}
        for _, u in ipairs(unit_ranges) do parts[#parts + 1] = u.z end
        local raw_hits = jp_query(tr, table.concat(parts), #unit_ranges, 6, false)
        if #raw_hits > 0 then
            local hits = jp_hits_to_paths(tr, unit_ranges, raw, raw_hits, {}, 0.3, 0.3)
            return hits, #raw, true
        end
    end
    local combined = compose_jp_segments(tr, layout, raw, unit_ranges, cur_pins, preference)
    if not combined or #combined == 0 then return paths, covered, false end
    return combined, #raw, true
end

local function cursor_to_word(words, cursor, before)
    if #words == 0 then return 0 end
    local pos = math.max(cursor - (before and 0 or 1), 0)
    for k, w in ipairs(words) do
        if pos >= w.from and pos < w.to then return k end
    end
    if cursor <= words[1].from then return 1 end
    return #words
end

local function effective_mem_n(ctx)
    local prop = ctx:get_property("nova_ps_mem_n") or ""
    if prop ~= "" then return tonumber(prop) or 0 end
    local style = ctx:get_property("nova_lm_input_style") or ""
    if style == "pick_at_end" then return 0 end
    local fix = tonumber(ctx:get_property("nova_lm_auto_fix")) or 0
    if fix >= 1 and fix <= 8 then return fix end
    return 2
end

local function splice_mem_path(prev_path, shadow_path, aligned, raw)
    if not prev_path or not shadow_path or aligned <= 0
        or aligned > #prev_path.blocks or aligned >= #shadow_path.blocks then
        return nil
    end
    local blocks, texts = {}, {}
    for j = 1, aligned do
        blocks[j] = prev_path.blocks[j]
        texts[j] = blocks[j].text
    end
    for j = aligned + 1, #shadow_path.blocks do
        blocks[j] = shadow_path.blocks[j]
        texts[j] = blocks[j].text
    end
    local full = table.concat(texts)
    return {
        blocks = blocks,
        text = full,
        tail = shadow_path.tail or "",
        score = shadow_path.score or 0,
        prev = {},
        token = { text = full, z = "", raw = raw },
        is_mem = true,
    }
end

local function collect_long_token_spans(p)
    local spans = {}
    local cur = p
    local at = #(p and p.blocks or {})
    while cur and cur.token and cur.token.edges and at > 0 do
        local n = #cur.token.edges
        local first = at - n + 1
        if first >= 1 and n > 4 then
            spans[#spans + 1] = { first = first, last = at }
        end
        at = first - 1
        cur = cur.prev
    end
    return spans
end

local function clear_mem_props(ctx)
    for i = 1, 8 do ctx:set_property("nova_ps_mem_z_" .. i, "") end
    for _, k in ipairs({
        "nova_ps_mem_settled", "nova_ps_mem_bytes", "nova_ps_mem_prefix",
        "nova_ps_mem_readings", "nova_ps_mem_tree", "nova_ps_mem_blocks",
        "nova_ps_mem_shadow", "nova_ps_mem_aligned", "nova_ps_orange_spans",
        "nova_ps_tree_mem", "nova_ps_text_mem", "nova_ps_blocks_mem", "nova_ps_proof_mem",
    }) do
        ctx:set_property(k, "")
    end
end

local function block_readings_for_mem(p)
    if not p or not p.blocks or #p.blocks == 0 then return "" end
    local out = {}
    for i, b in ipairs(p.blocks) do
        local e = b.edge
        out[i] = (e and not e.pin and not e.jp and e.z and e.z:match("^[a-z][a-z]$")) and e.z or "--"
    end
    return table.concat(out)
end

local function path_clean_for_mem(p)
    if not p or p.tail ~= "" or p.is_jp or p.cross_suffix or not p.blocks or #p.blocks == 0 then
        return false
    end
    for _, b in ipairs(p.blocks) do
        local e = b.edge
        if not e or e.typo or e.soft or e.jp then return false end
    end
    return true
end

local function prepare_display_memory(ctx, raw, prev_disp, base, mem_n)
    if mem_n <= 0 or not prev_disp or not prev_disp.path or not base or base.tail ~= "" then return end
    local prev_p = prev_disp.path
    local pb, cb = prev_p.blocks, base.blocks
    if not pb or not cb or #pb < 2 or #cb < 2 then return end
    -- 同长度延长（如全拼展开音节）仍保住未触及的稳定前文，不归零（对齐 Stock std::min(last_top, n-1)）。
    local raw_settled = math.min(#pb, #cb - 1)
    local settled = raw_settled > mem_n and (raw_settled - mem_n) or 0
    if settled <= 0 then return end
    for i = 1, settled do
        local pe, ce = pb[i].edge, cb[i].edge
        if not pe or not ce or pe.from ~= ce.from or pe.to ~= ce.to
            or pe.z ~= ce.z or (pe.aux or "") ~= (ce.aux or "") then
            settled = i - 1
            break
        end
    end
    if settled <= 0 then return end
    local prev_words = prev_disp.words or decode.segment_words(prev_p, prev_disp.raw)
    local cur_words = decode.segment_words(base, raw)
    local prev_long = collect_long_token_spans(prev_p)
    local cur_long = collect_long_token_spans(base)
    local function chars_equal(a, b)
        for k = a, b do
            if pb[k].text ~= cb[k].text then return false end
        end
        return true
    end
    while settled > 0 do
        local nc = settled
        for _, w in ipairs(prev_words) do
            if w.first <= nc and nc < w.last then
                if w.last > #cb or not chars_equal(nc + 1, w.last) then
                    nc = math.min(nc, w.first - 1)
                end
            end
        end
        for _, w in ipairs(cur_words) do
            if w.first <= nc and nc < w.last then
                if not chars_equal(w.first, nc) then
                    nc = math.min(nc, w.first - 1)
                end
            end
        end
        for _, sp in ipairs(prev_long) do
            if sp.first <= nc and nc < sp.last then
                if sp.last > #cb or not chars_equal(nc + 1, sp.last) then
                    nc = math.min(nc, sp.first - 1)
                end
            end
        end
        for _, sp in ipairs(cur_long) do
            if sp.first <= nc and nc < sp.last then
                if not chars_equal(sp.first, nc) then
                    nc = math.min(nc, sp.first - 1)
                end
            end
        end
        if nc == settled then break end
        settled = nc
    end
    if settled <= 0 then return end
    -- 严格对齐到 prev_words 整词词界，确保树行与 block_meta 可逐词无损拼接。
    local cut_words = {}
    local aligned = 0
    for _, w in ipairs(prev_words) do
        if w.last <= settled then
            cut_words[#cut_words + 1] = w
            aligned = w.last
        else
            break
        end
    end
    if aligned <= 0 or #cut_words == 0 then return end
    local prefix_texts, readings_parts, tree_lines, block_lines = {}, {}, {}, {}
    for i = 1, aligned do
        prefix_texts[i] = pb[i].text
        local e = pb[i].edge
        local rz = (e and not e.pin and not e.jp and e.z and e.z:match("^[a-z][a-z]$")) and e.z or "--"
        readings_parts[i] = rz
    end
    for _, w in ipairs(cut_words) do
        local code_parts, cparts, zparts = {}, {}, {}
        local valid_z = true
        for j = w.first, w.last do
            local b = pb[j]
            local e = b.edge
            local craw = raw:sub(e.from + 1, e.to)
            code_parts[#code_parts + 1] = craw
            if not e or e.span_pin or e.jp or not (e.z and e.z:match("^[a-z][a-z]$")) then
                valid_z = false
            else
                cparts[#cparts + 1] = table.concat({ e.z, craw, b.text }, SEP)
                zparts[#zparts + 1] = e.z
            end
        end
        local code_col = #code_parts > 1 and table.concat(code_parts, " ")
            or (#code_parts[1] ~= 2 and (code_parts[1] .. " ") or code_parts[1])
        tree_lines[#tree_lines + 1] = table.concat({ "0a0", w.from, w.to, code_col, w.text .. SEP }, "\t")
        local wz = valid_z and table.concat(zparts) or ""
        block_lines[#block_lines + 1] = table.concat({
            tostring(w.from), tostring(w.to), wz, w.text, "0", table.concat(cparts, REC_SEP),
        }, "\t")
    end
    ctx:set_property("nova_ps_mem_settled", tostring(aligned))
    ctx:set_property("nova_ps_mem_bytes", tostring(pb[aligned].edge.to))
    ctx:set_property("nova_ps_mem_prefix", table.concat(prefix_texts))
    ctx:set_property("nova_ps_mem_readings", table.concat(readings_parts))
    ctx:set_property("nova_ps_mem_tree", table.concat(tree_lines, "\n"))
    ctx:set_property("nova_ps_mem_blocks", table.concat(block_lines, "\n"))
end

-- librime may stop consuming a translation before the last yield. Finish
-- the entire graph-building frame first: a suspended coroutine should keep
-- candidate strings, not every old beam, edge and history snapshot.
local function compose(raw,env)
    local ctx=env.engine.context
    local layout=decode.layout(ctx)
    if not layout then return end
    if store:load(false) then reindex() end
    learned.refresh()
    dicts.sync(ctx)
    if (ctx:get_property("nova_list") or "") ~= "" then
        ctx:set_property("nova_list", "")
    end
    local function preference(z,keys,text)
        keys=keys:gsub("/","")
        local clean_keys=keys:gsub("'","")
        local has_aux
        if layout.is_quanpin then
            has_aux = keys:find("[A-Z`]") ~= nil
                or (layout.lead and layout.lead ~= "" and keys:find(layout.lead, 1, true) ~= nil)
        else
            has_aux = #clean_keys > #z or keys:find("[A-Z`]") ~= nil
        end
        local prefix=table.concat({layout.name,z,keys},"\t")
        local exact=freq[prefix.."\t"..text] or 0
        if has_aux then
            local h=habits[layout.name]
            local style=0
            if h and #z==2 and #keys>=3 and #keys<=4 then
                style=0.35*h[#keys-1]/(16+h[1]+h[2]+h[3])
            end
            return 2*math.log(1+exact)+math.min(0.8,0.25*math.log(1+(cuts[prefix] or 0)))+style
        end
        -- 普通无辅单字绝不在多音节句子里叠加偏好分，避免拆碎词典多字词（如 不+只+为+和 压过 不知为何）。
        if #z==2 then
            if #raw<=#keys and exact>0 then
                return math.min(2.5, math.log(1+exact))
            end
            return 0
        end
        -- 普通多字词给予有界偏好，保证同长偏好词胜出且绝不拆碎更长整词。
        return exact>0 and math.min(3.5, 1.4*math.log(1+exact)) or 0
    end
    local stamp=table.concat({layout.name,layout.mode or "",layout.lead or "",
        layout.english_on and "1" or "0",
        layout.jianpin_on and "1" or "0",
        layout.typo_on and "1" or "0",
        ctx:get_property("nova_fuzzy") or "",
        ctx:get_property("nova_algebra_dirs") or "",
        ctx:get_property("nova_plugins_gen") or "",
        dicts.generation(),learned.generation(),revision},"|")
    local old=ctx:get_property("nova_tree_input")
    if env.ps_stamp~=stamp or old=="" then
        env.ps_history,env.ps_last,env.ps_edit,env.ps_anchor,env.ps_disp={},nil,nil,nil,nil
        env.ps_stamp=stamp
    end
    local history=env.ps_history
    local prev=env.ps_last
    local nav_mem_path,nav_mem_shadow=nil,nil
    local prev_tree=ctx:get_property("nova_tree") or ""
    local prev_pick_str=ctx:get_property("nova_ps_pick") or ""
    local en_replaced=(old~="") and (prev_pick_str=="" or ("\n"..prev_tree):find("\n[01]e")~=nil)
    if en_replaced then
        env.ps_disp=nil
    end
    if prev and prev.raw==old and not en_replaced then
        local winner
        if prev_pick_str=="mem" then
            local sh_id=tonumber(ctx:get_property("nova_ps_mem_shadow")) or 1
            local aligned=tonumber(ctx:get_property("nova_ps_mem_aligned")) or 0
            local sh_path=prev.paths[sh_id]
            winner=splice_mem_path(env.ps_disp and env.ps_disp.path, sh_path, aligned, old) or prev.paths[1]
            if raw==old and winner and winner.is_mem then
                nav_mem_path,nav_mem_shadow=winner,sh_path
            end
        else
            winner=prev.paths[tonumber(prev_pick_str) or 1]
        end
        if winner then
            -- Only the visible blocks are needed for pending initials. Do
            -- not retain old beam chains after a mid-sentence edit.
            local frame={raw=old,path={text=winner.text,tail=winner.tail,blocks=winner.blocks}}
            if not winner.is_mem and prev.ranked and #winner.blocks<=63 and decode.is_pure(winner) then
                frame.options={}
                for i,p in ipairs(prev.paths) do
                    if i>8 then break end
                    if decode.is_pure(p) then frame.options[p.text]=true end
                end
            end
            history[#old]=frame
            if #raw<#old or raw:sub(1,#old)~=old then
                env.ps_disp=nil
            elseif #raw>#old and raw:sub(1,#old)==old and path_clean_for_mem(winner) then
                env.ps_disp={raw=old,path=winner,words=decode.segment_words(winner,old)}
            end
        end
    elseif #raw<#old or raw:sub(1,#old)~=old then
        env.ps_disp=nil
    end
    local mask=ctx:get_property("nova_ps_locks")
    if mask~="" or ctx:get_property("nova_ps_pins")~="" or ctx:get_property("nova_ps_soft_pins")~="" then
        if raw~=old or ctx:get_property("nova_ps_pins")~="" then
            env.ps_disp=nil
        end
    end
    clear_mem_props(ctx)
    -- 在句中插入再删掉一个键，不应永久丢失该位置之后的前缀证据。
    -- 只保留一个编辑起点，不缓存候选或分数。原键和锁区间都恢复时，
    -- 用原历史重新解码；普通追加和末尾退格不额外复制历史。
    local edit=env.ps_edit
    if edit and edit.raw==raw and edit.mask==mask then
        history,env.ps_edit,env.ps_anchor=edit.history,nil,nil
        env.ps_history=history
    elseif not edit and prev and prev.raw==old and raw:sub(1,#old)~=old and old:sub(1,#raw)~=raw then
        env.ps_edit={raw=old,mask=prev.mask,history=history}
        local winner=prev.paths[tonumber(ctx:get_property("nova_ps_pick")) or 1]
        if not env.ps_anchor and winner and winner.tail=="" and #winner.blocks>=2 then
            env.ps_anchor={text=winner.text,blocks=winner.blocks}
        end
        history={}
        for size,frame in pairs(env.ps_edit.history) do history[size]=frame end
        env.ps_history=history
    elseif edit and ctx:get_property("nova_cursor")=="" then
        env.ps_edit=nil
    end
    if #raw<#old or raw:sub(1,#old)~=old then
        for size,frame in pairs(history) do
            if size>#raw or frame.raw~=raw:sub(1,size) then history[size]=nil end
        end
    end
    local prefix=history[#raw-1]
    local previous=prefix and prefix.raw==raw:sub(1,-2) and prefix.path
    local pins_sig=(ctx:get_property("nova_ps_pins") or "").."\0"..(ctx:get_property("nova_ps_soft_pins") or "")
    local cache_stamp=stamp.."|"..mask.."|"..pins_sig
    if env.ps_cache_stamp~=cache_stamp then
        env.ps_cache,env.ps_cache_stamp={},cache_stamp
    end
    local cur_pins = merged_pins(ctx, raw)
    local paths,covered=decode.decode(layout,raw,cur_pins,preference,env.ps_cache,locks(ctx))
    if env.ps_anchor and ctx:get_property("nova_cursor")=="" and #raw>#old
        and raw:sub(1,#old)==old and raw:sub(-1)~="/" and #paths[1].blocks>#env.ps_anchor.blocks then
        env.ps_anchor=nil
    end
    local cross_hit = false
    paths, covered, cross_hit = decode.suffix_locate(layout, raw, paths, covered, history, preference, cur_pins)
    local jp_only = false
    if not cross_hit then
        paths, covered, jp_only = query_jianpin(env, ctx, layout, raw, paths, covered, cur_pins, preference)
    end
    -- Scores before model proposal/term bonuses, both from this graph.
    local preceding=env.ps_cache.beam[#raw-1]
    local held=false
    if not cross_hit and not jp_only then
        held=pending(raw,previous,paths,preference,preceding and preceding[1],layout,history)
    end
    local frame
    if not cross_hit and not jp_only and held~=true and covered==#raw then
        frame=decode.expand(ctx,paths,raw,preference,layout,history,env.ps_anchor)
        if held=="compete" or held=="mixed" then
            local found
            for _,p in ipairs(paths) do
                if p.text==previous.text then found=p;break end
            end
            if not found then
                found={blocks=previous.blocks,text=previous.text,tail=raw:sub(-1),score=paths[1].score}
                paths[math.min(8,#paths+1)]=found
            end
            if held=="compete" then
                found.score=paths[1].score+1.2
            end
        end
    end
    if not cross_hit and not jp_only and held~=true and covered==#raw then
        for _,path in ipairs(paths) do path.score=path.score+decode.term_bonus(path) end
    end
    env.ps_last={raw=raw,paths=paths,mask=mask}
    ctx:set_property("nova_ps_tail_word",(not cross_hit and not jp_only and paths[1].token) and paths[1].token.text or "")
    ctx:set_property("nova_ps_is_jp", jp_only and "1" or "")
    local focus_next=ctx:get_property("nova_ps_focus_next") or ""
    local next_at
    if focus_next~="" then
        ctx:set_property("nova_ps_focus_next","")
        local at_s,typed=focus_next:match("^(%d+):(.*)$")
        if typed==raw then next_at=tonumber(at_s) end
    end
    local focus=tonumber(ctx:get_property("nova_ps_focus")) or 0
    local saved_focus=focus
    local cursor_str=ctx:get_property("nova_cursor") or ""
    local cursor_num=tonumber(cursor_str)
    local same_raw=(raw==old)
    if (focus>0 or (cursor_num and same_raw)) and not next_at then
        local current=ctx:get_property("nova_ps_focus_text")
        if current~="" then
            local matched=false
            for j,p in ipairs(paths) do
                if p.text==current then paths[1],paths[j]=p,paths[1];matched=true;break end
            end
            -- 若当前处于显示记忆恢复句（pick == "mem"）并按下 Tab/方向键，把恢复句置顶并保留 shadow 供备选 #1。
            if not matched and nav_mem_path and nav_mem_path.text==current then
                table.insert(paths,1,nav_mem_path)
                if nav_mem_shadow and nav_mem_shadow.text~=current then
                    local seen_sh=false
                    for j=2,#paths do
                        if paths[j].text==nav_mem_shadow.text then
                            paths[2],paths[j]=paths[j],paths[2]
                            seen_sh=true; break
                        end
                    end
                    if not seen_sh then table.insert(paths,2,nav_mem_shadow) end
                end
                paths[9]=nil
            end
        end
    end
    local words1=decode.segment_words(paths[1], raw)
    local w_cnt=#words1
    local derived_from_cursor=false
    if next_at and w_cnt>0 then
        local target=w_cnt
        for k,w in ipairs(words1) do
            if w.from==next_at then target=k;break end
            if w.from<=next_at and next_at<w.to then target=k;break end
        end
        focus=target
        saved_focus=target
        cursor_num=words1[target].to
        cursor_str=tostring(cursor_num)
        ctx:set_property("nova_cursor",cursor_str)
        ctx:set_property("nova_jump_before","")
    elseif focus>0 then
        if focus>w_cnt then focus=0 end
    elseif cursor_num and w_cnt>0 then
        local before=(ctx:get_property("nova_jump_before") or "")==(raw.."|"..cursor_str)
        focus=cursor_to_word(words1,cursor_num,before)
        saved_focus=focus
        derived_from_cursor=true
    end
    local keep_focus=focus>0 and focus
        or (saved_focus>0 and layout.mode=="explicit" and ctx:get_option("english") and saved_focus or 0)
    -- 导航中（raw 未变且处于聚焦）锁住当前句序不跳变；实际改字（raw ~= old）或无焦点时照常走 GPT-2 整句重排。
    local navigating=same_raw and (focus>0 or keep_focus>0)
    local rank=held~=true and not navigating and covered==#raw
    env.ps_last.ranked=rank and not jp_only and mask=="" and not cross_hit
        and ctx:get_property("nova_ps_pins")=="" and ctx:get_property("nova_ps_soft_pins")==""
    if env.ps_last.ranked then continuation(ctx,raw,paths,frame) end
    if rank and not jp_only and not cross_hit and mask=="" and focus==0 and keep_focus==0
        and cursor_str=="" and ctx:get_property("nova_ps_pins")==""
        and ctx:get_property("nova_ps_soft_pins")=="" and env.ps_disp
        and #raw>=#env.ps_disp.raw and raw:sub(1,#env.ps_disp.raw)==env.ps_disp.raw then
        prepare_display_memory(ctx, raw, env.ps_disp, paths[1], effective_mem_n(ctx))
    end
    ctx:set_property("nova_tree_input",raw)
    ctx:set_property("nova_ps_pick","1")
    ctx:set_property("nova_ps_mode",layout.name)
    ctx:set_property("nova_ps_count",tostring(#paths))
    ctx:set_property("nova_ps_focus",keep_focus>0 and tostring(keep_focus) or "")
    ctx:set_property("nova_alt_label_start",hotkeys.number_one_commits(ctx) and "2" or "")
    local texts={}
    local jump_before=cursor_num and (ctx:get_property("nova_jump_before") or "")==(raw.."|"..cursor_str) or false
    local has_mem_settled = (ctx:get_property("nova_ps_mem_settled") or "") ~= ""
    for i,p in ipairs(paths) do
        texts[i]=p.text
        local pf=focus
        if derived_from_cursor and cursor_num and i>1 then
            pf=cursor_to_word(decode.segment_words(p, raw), cursor_num, jump_before)
        end
        local snapshot=tree(ctx,layout,raw,p,paths,pf)
        ctx:set_property("nova_ps_tree_"..i,snapshot)
        ctx:set_property("nova_ps_text_"..i,p.text)
        ctx:set_property("nova_ps_readings_"..i,rank and i<=8 and not p.cross_suffix and decode.readings(p) or "")
        if has_mem_settled and i<=8 then
            ctx:set_property("nova_ps_mem_z_"..i, block_readings_for_mem(p))
        end
        local delta,supported
        if rank and i>1 and i<=8 and not layout.is_quanpin and #raw==2*#p.blocks and #raw<=32 then
            delta,supported=decode.pair_delta(paths[1],p)
        end
        ctx:set_property("nova_ps_pairs_"..i,supported and tostring(delta) or "")
        ctx:set_property("nova_ps_score_"..i,tostring(p.score-paths[1].score))
        ctx:set_property("nova_ps_proof_"..i,(p.tail=="" and not p.no_proof) and proof(layout,p) or "")
        ctx:set_property("nova_ps_blocks_"..i,p.tail=="" and encode_block_meta(p, raw) or "")
        if i==1 then ctx:set_property("nova_tree",snapshot) end
    end
    return texts,rank
end

function M.translate(raw,seg,env)
    -- 局部编辑移动 librime 光标时会同步请求两次临时前缀。
    -- 它们不是用户退格后的整串，不能用来裁掉后半句的历史。
    if raw~=env.engine.context.input then return end
    local texts,rank=compose(raw,env)
    if not texts then
        yield(Candidate("nova_ps_raw",seg._start,seg._end,raw,"音形词典不可用"))
        return
    end
    for i,text in ipairs(texts) do
        local c=Candidate(rank and i<=8 and "nova_ps" or "nova_ps_local",seg._start,seg._end,text,"")
        c.preedit=raw
        yield(c)
    end
end

function M.seg(segmentation, ctx)
    local raw=segmentation.input
    if segmentation:get_current_start_position()~=0 or not raw:match("^[a-z][%a;'/`%[]*$") then return true end
    -- 空输入引导类符号插件（o 引导如 orq/ofh/obq）与置顶自定义短语直接放行给标准通道。
    if ctx and phrases and raw:match("^[a-z]+$") then
        if (phrases.is_symbol_code and phrases.is_symbol_code(ctx, raw))
            or (phrases.has_top_phrase and phrases.has_top_phrase(ctx, raw)) then
            return true
        end
    end
    local s=Segment(0,#raw)
    s.tags=Set{"nova_ps"}
    segmentation:add_segment(s)
    return false
end

local function displayed(ctx)
    local list={}
    for line in (ctx:get_property("nova_tree") or ""):gmatch("[^\n]+") do
        local flag,a,b,code,body=line:match("^([^\t]+)\t(%d+)\t(%d+)\t([^\t]+)\t(.+)$")
        local head=flag and (flag:match("^([^a]*)") or flag) or ""
        if flag and not head:find("t",1,true) and (#code>=2 or head:find("e",1,true)) then
            local main_text=body:match("^([^\31\t]+)") or ""
            local choices={}
            for entry in body:gmatch("\t([^\t]+)") do
                local text,_,cto,cfrom=entry:match("^([^\31]+)\31([^\31]*)\31(%d+)\31?(%d*)")
                if text then
                    choices[#choices+1]={
                        text=text,
                        from=(cfrom and cfrom~="") and tonumber(cfrom) or tonumber(a),
                        to=tonumber(cto),
                    }
                else
                    local t=entry:match("^([^\31]+)\31")
                    if t then choices[#choices+1]={text=t,from=tonumber(a),to=tonumber(b)} end
                end
            end
            list[#list+1]={flag=flag,head=head,from=tonumber(a),to=tonumber(b),text=main_text,choices=choices}
        end
    end
    return list
end

local function focused_total_pages(ctx)
    for line in (ctx:get_property("nova_tree") or ""):gmatch("[^\n]+") do
        local flags = line:match("^([^\t]+)")
        local head = flags and (flags:match("^([^a]*)") or flags) or ""
        if head:find("f", 1, true) then
            local total = flags:match("p%d+/(%d+)")
            return tonumber(total) or 1
        end
    end
    return 1
end

-- 同步删除目标块在 nova_learned.txt 与 nova_phonoshape_choices.tsv 中的学词记录并即时刷新。
local function delete_word(ctx)
    local raw = ctx.input or ""
    if raw == "" then return false end
    local focus = tonumber(ctx:get_property("nova_ps_focus")) or 0
    local blocks = displayed(ctx)
    if #blocks == 0 then return false end
    local target_idx = (focus > 0 and focus <= #blocks) and focus or #blocks
    local target = blocks[target_idx]
    if not target or target.head:find("e", 1, true) then return false end
    local id = ctx:get_property("nova_ps_pick")
    if id == "" then id = "1" end
    local layout_name = ctx:get_property("nova_ps_mode") or ""
    local meta_list = parse_block_meta(ctx:get_property("nova_ps_blocks_" .. id) or "")
    local target_meta_idx
    for i, m in ipairs(meta_list) do
        if m.from == target.from and m.to == target.to then
            target_meta_idx = i
            break
        end
    end
    if not target_meta_idx and target_idx <= #meta_list then
        target_meta_idx = target_idx
    end
    local tm = target_meta_idx and meta_list[target_meta_idx] or nil
    local target_z = tm and tm.z or ""
    local target_text = (tm and tm.text ~= "" and tm.text) or target.text or ""
    local removed_any = false
    local span_pairs = {}

    if target_meta_idx then
        for a = math.max(1, target_meta_idx - 5), target_meta_idx do
            for b = target_meta_idx, math.min(#meta_list, a + 5) do
                local zs, ts = {}, {}
                local ok_span = true
                for k = a, b do
                    local mk = meta_list[k]
                    if not mk.z or not mk.z:match("^[a-z]+$") then ok_span = false; break end
                    zs[#zs + 1] = mk.z
                    ts[#ts + 1] = mk.text
                end
                if ok_span then
                    local sz = table.concat(zs)
                    local st = table.concat(ts)
                    span_pairs[sz .. "\t" .. st] = true
                    if valid_learn_pair(sz, st) then
                        if learned.remove(sz, st) then removed_any = true end
                    end
                end
            end
        end
    elseif target_z ~= "" and target_text ~= "" then
        span_pairs[target_z .. "\t" .. target_text] = true
        if valid_learn_pair(target_z, target_text) then
            if learned.remove(target_z, target_text) then removed_any = true end
        end
    end

    if layout_name ~= "" and target_text ~= "" then
        store:load(true)
        local char_pairs = {}
        if tm and tm.chars then
            for _, ch in ipairs(tm.chars) do
                char_pairs[ch.z .. "\t" .. ch.text] = ch.raw:gsub("/", "")
            end
        end
        local removed_store = false
        for i = #store.entries, 1, -1 do
            local v = store.entries[i]
            local vn, vz, vr, vt = v.key:match("^([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)$")
            if vn == layout_name then
                local match = false
                if span_pairs[vz .. "\t" .. vt] then
                    match = true
                elseif char_pairs[vz .. "\t" .. vt] ~= nil then
                    local clean_vr = vr:gsub("/", "")
                    local want_raw = char_pairs[vz .. "\t" .. vt]
                    if want_raw == "" or clean_vr == want_raw or clean_vr:sub(1, #want_raw) == want_raw then
                        match = true
                    end
                end
                if match then
                    table.remove(store.entries, i)
                    removed_store = true
                end
            end
        end
        if removed_store then
            store:save()
            reindex()
            removed_any = true
        end
    end

    local cur_pins = pins(ctx)
    local pin_changed = false
    for a, v in pairs(cur_pins) do
        if a < target.to and v.to > target.from then
            cur_pins[a] = nil
            pin_changed = true
        end
    end
    if pin_changed then
        save(ctx, cur_pins)
        removed_any = true
    end
    local cur_soft = soft_pins(ctx, raw)
    local soft_changed = false
    for a, v in pairs(cur_soft) do
        if a < target.to and v.to > target.from then
            cur_soft[a] = nil
            soft_changed = true
        end
    end
    if soft_changed then
        save_soft(ctx, cur_soft, raw)
        removed_any = true
    end

    ctx:set_property("nova_ps_focus_text", "")
    ctx:set_property("nova_ps_page", "")
    if removed_any then
        ctx:refresh_non_confirmed_composition()
    end
    return removed_any
end

local function write_span_pin(target,layout,raw,from,to,word_text,cur_locks)
    local chars={}
    for _,cp in utf8.codes(word_text) do chars[#chars+1]=utf8.char(cp) end
    if #chars==1 then
        target[from]={to=to,text=chars[1]}
    elseif layout then
        local span_raw=raw:sub(from+1,to)
        local sub_locks={}
        for pos,start in pairs(cur_locks or {}) do
            if pos>from and pos<=to and start>=from then sub_locks[pos-from]=start-from end
        end
        local span_paths,cov=decode.decode(layout,span_raw,{},function() return 0 end,{},sub_locks)
        local best=cov==#span_raw and span_paths[1]
        local can_split=best and #best.blocks==#chars
        if can_split then
            for i,b in ipairs(best.blocks) do
                if not b.edge or b.edge.span_pin or decode.word_freq(b.edge.z,chars[i])<=0 then
                    can_split=false
                    break
                end
            end
        end
        if can_split then
            for i,b in ipairs(best.blocks) do
                target[from+b.edge.from]={to=from+b.edge.to,text=chars[i]}
            end
        else
            -- 跨错键软纠错多字词或简拼多字词：整段写入 span pin，由 edges() 直接覆盖该字节区间。
            target[from]={to=to,text=word_text}
        end
    else
        target[from]={to=to,text=word_text}
    end
end

-- 将选中的词块文本拆成逐字硬 pin 写入 nova_ps_pins；
-- 同时把选中词块左侧已稳定显示的未选词块软固定到 nova_ps_soft_pins（保持蓝块、不学词），防止选后文时前文被篡改。
local function apply_word_pin(ctx,layout,raw,from,to,word_text,blocks)
    local p=pins(ctx)
    local sp=soft_pins(ctx,raw)
    local cur_locks=locks(ctx)
    -- 清掉与当前词块重叠的旧硬/软 pin。
    for a,v in pairs(p) do
        if a<to and v.to>from then p[a]=nil end
    end
    for a,v in pairs(sp) do
        if a<to and v.to>from then sp[a]=nil end
    end
    write_span_pin(p,layout,raw,from,to,word_text,cur_locks)
    if blocks then
        for _,b in ipairs(blocks) do
            if b.to<=from and b.from<b.to and b.text~="" and not b.head:find("[et]") then
                local covered=false
                for a,v in pairs(p) do
                    if a<b.to and v.to>b.from then covered=true;break end
                end
                if not covered then
                    for a,v in pairs(sp) do
                        if a<b.to and v.to>b.from then covered=true;break end
                    end
                end
                if not covered then
                    write_span_pin(sp,layout,raw,b.from,b.to,b.text,cur_locks)
                end
            end
        end
    end
    save(ctx,p)
    save_soft(ctx,sp,raw)
end

local function syllable_boundaries(ctx, raw, blocks)
    local set = { [0] = true, [#raw] = true }
    local id = ctx:get_property("nova_ps_pick") or ""
    if id == "" then id = "1" end
    local meta = parse_block_meta(ctx:get_property("nova_ps_blocks_" .. id) or "")
    for _, m in ipairs(meta) do
        set[m.from] = true
        set[m.to] = true
        if m.chars and #m.chars > 1 then
            local pos = m.from
            for _, ch in ipairs(m.chars) do
                pos = pos + #(ch.raw or "")
                if pos > 0 and pos < #raw then set[pos] = true end
            end
        end
    end
    for _, b in ipairs(blocks or {}) do
        set[b.from] = true
        set[b.to] = true
    end
    local list = {}
    for pos in pairs(set) do list[#list + 1] = pos end
    table.sort(list)
    return list
end

local function current_top_text(ctx)
    local pid = ctx:get_property("nova_ps_pick") or ""
    if pid == "" then pid = "1" end
    return ctx:get_property("nova_ps_text_" .. pid) or ""
end

local function exit_focus(ctx)
    ctx:set_property("nova_ps_focus", "")
    ctx:set_property("nova_ps_focus_next", "")
    ctx:set_property("nova_ps_focus_text", "")
    ctx:set_property("nova_ps_page", "")
    ctx:set_property("nova_cursor", "")
    ctx:set_property("nova_jump_before", "")
end

local function pick(ctx,n)
    local seg=ctx.composition:back()
    if not seg or seg.menu:prepare(n+1)<=n then return end
    local top=seg.menu:get_candidate_at(0)
    local cand=seg.menu:get_candidate_at(n)
    -- 中英混输或短语候选排入列表时，避免用错位索引覆写音形树或误写入中文学习表。
    if not cand or (cand.type~="nova_ps" and cand.type~="nova_ps_local")
        or (top and top.type~="nova_ps" and top.type~="nova_ps_local") then
        ctx:set_property("nova_ps_pick","")
        ctx:select(n)
        return
    end
    local total=tonumber(ctx:get_property("nova_ps_count")) or 0
    local id
    for i=1,total do
        if ctx:get_property("nova_ps_text_"..i)==cand.text then id=i;break end
    end
    if not id then
        local winner=tonumber(ctx:get_property("nova_ps_pick"))
        if not winner then return end
        id=n>=winner and n+1 or n
        if id>total then return end
    end
    ctx:set_property("nova_ps_manual","1")
    ctx:set_property("nova_ps_pick",tostring(id))
    ctx:set_property("nova_tree",ctx:get_property("nova_ps_tree_"..id))
    ctx:select(n)
end

function M.keys(key,ctx)
    if key:release() or key:super() or ctx:get_option("ascii_mode") then return 2 end
    if (ctx:get_property("nova_raw_str") or "")~="" then return 2 end
    local k,raw=key.keycode,ctx.input
    if raw~="" and not raw:match("^[a-z][%a;'/`%[]*$") then return 2 end
    if raw=="" and (k<97 or k>122 or key:shift() or key:alt() or key:ctrl()) then return 2 end
    local seg=not ctx.composition:empty() and ctx.composition:back() or nil
    local in_ps_seg=not seg or seg:has_tag("nova_ps")
    local hk_act, hk_step
    if raw~="" then hk_act, hk_step = hotkeys.action(key, ctx) end
    if raw~="" and not in_ps_seg and (k==32 or (k>=49 and k<=57) or k==0xff09 or k==0xfe20
        or k==0xff1b or k==0xff55 or k==0xff56 or k==0x3d or k==0x2d or k==0xffff or hk_act~=nil) then
        return 2
    end
    local focus=tonumber(ctx:get_property("nova_ps_focus")) or 0
    local cursor_str=ctx:get_property("nova_cursor") or ""
    local has_cursor=cursor_str~=""
    local cursor=math.min(#raw,tonumber(cursor_str) or #raw)

    -- 1. 删学词（Shift+Delete / Ctrl+Delete / nova_hotkeys delete_word）
    if raw~="" and (hk_act=="delete_word" or (k==0xffff and (key:shift() or key:ctrl()))) then
        delete_word(ctx)
        return 1
    end

    -- 2. 传统翻页键在词块树内直翻三段融合候选列（=/-、PageDown/PageUp 及 nova_hotkeys page）
    if raw~="" then
        local page_dir
        if hk_act=="page" then
            page_dir=(hk_step or 1)<0 and -1 or 1
        elseif not key:alt() and not key:ctrl() and not key:shift() then
            if k==0xff56 or k==0x3d then page_dir=1
            elseif k==0xff55 or (k==0x2d and focus>0) then page_dir=-1 end
        end
        if page_dir then
            if focus>0 then
                local total=focused_total_pages(ctx)
                local p_idx,p_focus,p_raw=(ctx:get_property("nova_ps_page") or ""):match("^(%d+):(%d+):(.*)$")
                local cur_page=(tonumber(p_focus)==focus and p_raw==raw) and (tonumber(p_idx) or 0) or 0
                if page_dir<0 and cur_page==0 then
                    -- 第 1 页按 -/PageUp 收起回正常无焦点树视图。
                    exit_focus(ctx)
                    ctx:refresh_non_confirmed_composition()
                    return 1
                end
                local next_page=math.min(math.max(0,cur_page+page_dir),math.max(0,total-1))
                if next_page~=cur_page or p_raw~=raw or tonumber(p_focus)~=focus then
                    ctx:set_property("nova_ps_page",next_page..":"..focus..":"..raw)
                    ctx:refresh_non_confirmed_composition()
                end
                return 1
            elseif page_dir>0 then
                -- 无焦点按翻页下：锁定当前活跃块（总览/橙块 → 否则最后一块）进入树内满页 8 条融合分页，绝不跳旧平面列表 nova_list。
                local blocks=displayed(ctx)
                if #blocks==0 then return 2 end
                local target
                for i,b in ipairs(blocks) do
                    if b.head:find("o",1,true) and not b.head:find("e",1,true) then target=i; break end
                end
                if not target then
                    for i,b in ipairs(blocks) do
                        if b.head:find("u",1,true) and not b.head:find("e",1,true) then target=i; break end
                    end
                end
                if not target then
                    for i=#blocks,1,-1 do
                        if not blocks[i].head:find("e",1,true) then target=i; break end
                    end
                end
                if not target then return 2 end
                local page_size = effective_page_size(ctx)
                local ov_total = tonumber(blocks[target].flag:match("p%d+/(%d+)")) or 1
                local prev_shown = #blocks[target].choices
                local start_page = (prev_shown >= page_size and ov_total > 1) and 1 or 0
                ctx:set_property("nova_ps_focus_text",current_top_text(ctx))
                ctx:set_property("nova_ps_focus",tostring(target))
                ctx:set_property("nova_cursor",tostring(blocks[target].to))
                ctx:set_property("nova_jump_before","")
                ctx:set_property("nova_ps_page",start_page..":"..target..":"..raw)
                ctx:refresh_non_confirmed_composition()
                return 1
            else
                return 2
            end
        end
    end

    -- 3. 统一导航与编辑热键（同步 nova_cursor 与 nova_ps_focus，兼容设置快捷键、keymap-emacs、点击词块/字母）
    if raw~="" and hk_act=="commit" then
        ctx:commit()
        return 1
    end
    if raw~="" and (hk_act=="home" or k==0xff50) then
        ctx:set_property("nova_ps_focus_text",current_top_text(ctx))
        ctx:set_property("nova_cursor","0")
        ctx:set_property("nova_ps_focus","")
        ctx:set_property("nova_ps_focus_next","")
        ctx:set_property("nova_ps_page","")
        ctx:set_property("nova_jump_before","")
        ctx:refresh_non_confirmed_composition()
        return 1
    end
    if raw~="" and (hk_act=="end" or k==0xff57) then
        exit_focus(ctx)
        ctx:refresh_non_confirmed_composition()
        return 1
    end
    if raw~="" and hk_act=="cancel" then
        if focus>0 or has_cursor then
            exit_focus(ctx)
            ctx:refresh_non_confirmed_composition()
        else
            ctx:clear()
        end
        return 1
    end
    if raw~="" and hk_act=="kill_line" then
        if cursor<#raw then
            local next_raw=raw:sub(1,cursor)
            local updated={}
            for a,v in pairs(pins(ctx)) do if v.to<=cursor then updated[a]=v end end
            local updated_soft={}
            for a,v in pairs(soft_pins(ctx,raw)) do if v.to<=cursor then updated_soft[a]=v end end
            local shifted={}
            for pos,start in pairs(locks(ctx)) do if pos<=cursor then shifted[pos]=start end end
            save_locks(ctx,shifted)
            save(ctx,updated)
            save_soft(ctx,updated_soft,next_raw)
            exit_focus(ctx)
            if next_raw=="" then
                if (ctx:get_property("nova_pending_prefix") or "")~="" then ctx.input="" else ctx:clear() end
            else
                ctx.caret_pos=#raw
                ctx:pop_input(#raw-cursor)
            end
        end
        return 1
    end
    if raw~="" and (hk_act=="focus" or hk_act=="focus_char" or k==0xff09 or k==0xfe20 or k==0xffd1) then
        local blocks=displayed(ctx)
        if #blocks==0 then return 1 end
        if k==0xffd1 then
            -- 鼠标点击字母（nova_qp_click）或词块（nova_cursor）：按光标同步聚焦对应词块。
            local click=tonumber(ctx:get_property("nova_qp_click") or "")
            ctx:set_property("nova_qp_click","")
            local at=click and math.min(#raw,math.max(0,click)) or cursor
            ctx:set_property("nova_cursor",tostring(at))
            ctx:set_property("nova_ps_focus","")
            ctx:set_property("nova_ps_focus_next","")
            ctx:set_property("nova_ps_page","")
            ctx:set_property("nova_jump_before","")
            ctx:set_property("nova_ps_focus_text",current_top_text(ctx))
            ctx:refresh_non_confirmed_composition()
            return 1
        end
        local backward=(hk_act=="focus" and (hk_step or 1)<0)
            or hk_act=="focus_char" or key:shift() or k==0xfe20
        if backward then
            focus=focus<=1 and #blocks or focus-1
        else
            focus=focus%#blocks+1
        end
        ctx:set_property("nova_ps_page","")
        ctx:set_property("nova_ps_focus_next","")
        ctx:set_property("nova_jump_before","")
        ctx:set_property("nova_ps_focus_text",current_top_text(ctx))
        ctx:set_property("nova_ps_focus",tostring(focus))
        ctx:set_property("nova_cursor",tostring(blocks[focus].to))
        ctx:refresh_non_confirmed_composition()
        return 1
    end
    if raw~="" and hk_act=="syllable" then
        local blocks=displayed(ctx)
        local bounds=syllable_boundaries(ctx,raw,blocks)
        local step=(hk_step or 1)<0 and -1 or 1
        local focused_now=(focus>0 or has_cursor)
        local inside=cursor<#raw
        if step<0 then
            local from_pos=focused_now and cursor or #raw
            local target=0
            for i=#bounds,1,-1 do if bounds[i]<from_pos then target=bounds[i];break end end
            ctx:set_property("nova_ps_focus_text",current_top_text(ctx))
            ctx:set_property("nova_cursor",tostring(target))
            ctx:set_property("nova_ps_focus","")
            ctx:set_property("nova_ps_focus_next","")
            ctx:set_property("nova_ps_page","")
            ctx:set_property("nova_jump_before","")
        else
            if not focused_now then return 1 end
            local target
            for _,b in ipairs(bounds) do if b>cursor then target=b;break end end
            if not target or (target>=#raw and not inside) then
                exit_focus(ctx)
            else
                ctx:set_property("nova_ps_focus_text",current_top_text(ctx))
                ctx:set_property("nova_cursor",tostring(target))
                ctx:set_property("nova_ps_focus","")
                ctx:set_property("nova_ps_focus_next","")
                ctx:set_property("nova_ps_page","")
                ctx:set_property("nova_jump_before","")
            end
        end
        ctx:refresh_non_confirmed_composition()
        return 1
    end
    if raw~="" and (hk_act=="letter" or ((k==0xff51 or k==0xff53) and not key:alt() and not key:ctrl() and not key:shift())) then
        local step=(hk_act=="letter") and ((hk_step or 1)<0 and -1 or 1) or (k==0xff51 and -1 or 1)
        local focused_now=(focus>0 or has_cursor)
        if step<0 then
            local at=math.max(0,(focused_now and cursor or #raw)-1)
            ctx:set_property("nova_ps_focus_text",current_top_text(ctx))
            ctx:set_property("nova_cursor",tostring(at))
            ctx:set_property("nova_ps_focus","")
            ctx:set_property("nova_ps_focus_next","")
            ctx:set_property("nova_ps_page","")
            ctx:set_property("nova_jump_before","")
            ctx:refresh_non_confirmed_composition()
        elseif focused_now then
            local at=cursor+1
            if at>=#raw then
                exit_focus(ctx)
            else
                ctx:set_property("nova_ps_focus_text",current_top_text(ctx))
                ctx:set_property("nova_cursor",tostring(at))
                ctx:set_property("nova_ps_focus","")
                ctx:set_property("nova_ps_focus_next","")
                ctx:set_property("nova_ps_page","")
                ctx:set_property("nova_jump_before","")
            end
            ctx:refresh_non_confirmed_composition()
        end
        return 1
    end

    local custom_num=raw~="" and hk_act=="select_num" and hk_step and hk_step>=1 and hk_step<=9
    local custom_edit=raw~="" and (hk_act=="backspace" or hk_act=="delete_char")
    if (key:alt() or key:ctrl()) and not custom_num and not custom_edit then return 2 end

    if (k>=49 and k<=57) or custom_num then
        local first=ctx:get_property("nova_alt_label_start")=="2" and 50 or 49
        if not custom_num and k<first then ctx:commit();return 1 end
        local n=custom_num and hk_step or (k-first+1)
        local blocks=displayed(ctx)
        if focus>0 then
            local b=blocks[focus]
            local ch=b and b.choices[n]
            if ch then
                local _,p_focus,p_raw=(ctx:get_property("nova_ps_page") or ""):match("^(%d+):(%d+):(.*)$")
                local paged=(tonumber(p_focus)==focus and p_raw==raw)
                ctx:set_property("nova_ps_page","")
                if b.head:find("e",1,true) and ch.from==0 and ch.to==#raw then
                    exit_focus(ctx)
                    ctx:set_property("nova_ps_pick","")
                    local picked=false
                    if seg and seg.menu then
                        local avail=seg.menu:prepare(10)
                        for idx=0,avail-1 do
                            local c=seg.menu:get_candidate_at(idx)
                            if c and c.text==ch.text then ctx:select(idx);picked=true;break end
                        end
                    end
                    if not picked then pick(ctx,n) end
                elseif paged and #blocks==1 and ch.from==0 and ch.to==#raw then
                    -- 树内翻页选中单块整串全覆盖词（含第 2/3 页不在前 8 菜单中的词）：锁定刷新并直接上屏，走标准 commit 记双表学词与 nova_undo。
                    apply_word_pin(ctx,decode.layout(ctx),raw,ch.from,ch.to,ch.text,blocks)
                    ctx:set_property("nova_ps_manual","1")
                    exit_focus(ctx)
                    ctx:refresh_non_confirmed_composition()
                    ctx:commit()
                else
                    apply_word_pin(ctx,decode.layout(ctx),raw,ch.from,ch.to,ch.text,blocks)
                    if ch.to<#raw then
                        -- 聚焦选词后焦点自动右移到下一词块，顺着词块连续改词。
                        ctx:set_property("nova_ps_focus","")
                        ctx:set_property("nova_ps_focus_text","")
                        ctx:set_property("nova_jump_before","")
                        ctx:set_property("nova_ps_focus_next",ch.to..":"..raw)
                        ctx:set_property("nova_cursor",tostring(ch.to))
                    else
                        exit_focus(ctx)
                    end
                    ctx:refresh_non_confirmed_composition()
                end
            end
        else
            -- 优先检查总览列（o）：局部词块备选或不在候选列表中的软纠错多字词走 pin 锁定，其余整句选词上屏。
            local ov
            for _,b in ipairs(blocks) do
                if b.head:find("o",1,true) then ov=b;break end
            end
            local ch=ov and ov.choices[n]
            local menu_idx=nil
            if ch and ch.from==0 and ch.to==#raw and seg and seg.menu then
                local avail=seg.menu:prepare(10)
                for idx=0,avail-1 do
                    local c=seg.menu:get_candidate_at(idx)
                    if c and c.text==ch.text then menu_idx=idx;break end
                end
            end
            if ch and (ch.from>0 or ch.to<#raw) then
                ctx:set_property("nova_ps_page","")
                apply_word_pin(ctx,decode.layout(ctx),raw,ch.from,ch.to,ch.text,blocks)
                ctx:refresh_non_confirmed_composition()
            elseif ch and menu_idx then
                ctx:set_property("nova_ps_page","")
                pick(ctx,menu_idx)
            elseif ch and #blocks==1 and ch.from==0 and ch.to==#raw then
                -- 单块整串全覆盖词不在前 8 候选菜单中（如第 8/9 槽位）：锁定刷新并直接上屏。
                ctx:set_property("nova_ps_page","")
                apply_word_pin(ctx,decode.layout(ctx),raw,ch.from,ch.to,ch.text,blocks)
                ctx:set_property("nova_ps_manual","1")
                ctx:refresh_non_confirmed_composition()
                ctx:commit()
            elseif ch then
                -- 多块软错键等整串备选（不在菜单中）：写入 span pin 锁定并刷新，不提前上屏。
                ctx:set_property("nova_ps_page","")
                apply_word_pin(ctx,decode.layout(ctx),raw,ch.from,ch.to,ch.text,blocks)
                ctx:refresh_non_confirmed_composition()
            elseif not ch and not custom_num and cursor==#raw and raw:match("^[A-Za-z]+$") then
                local layout=decode.layout(ctx)
                if layout and layout.mode=="explicit" and ctx:get_option("english") then
                    local cn_chars=0
                    for _,b in ipairs(blocks) do
                        if not b.head:find("[et]") then
                            cn_chars=cn_chars+(utf8.len(b.text) or 0)
                        end
                    end
                    if cn_chars>=3 then
                        -- 多字中文句后直接跟无编号数字（如 womingtian9dian、zhouliuxiawu3pm、zhegebugzaiWindows11）：先提交前文再放行数字。
                        ctx:commit()
                        ctx:set_property("nova_after_digit","1")
                        return 2
                    else
                        -- 短用户名/英文后跟无编号数字（如 wangmin77@126.com、test123）：切入原样 ASCII 通道。
                        require("nova_raw_keys").enter_raw(ctx, raw..string.char(k))
                        return 1
                    end
                end
                ctx:set_property("nova_ps_page","")
                pick(ctx,n)
            else
                ctx:set_property("nova_ps_page","")
                pick(ctx,n)
            end
        end
        return 1
    end
    if k==0xff1b then
        if focus>0 or has_cursor then
            exit_focus(ctx)
            ctx:refresh_non_confirmed_composition()
        else
            ctx:clear()
        end
        return 1
    end
    if k==32 then ctx:commit();return 1 end
    local ins=k>=32 and k<=126 and string.char(k) or ""
    if key:shift() then ins=ins:upper() end
    local remove,lock=0,nil
    if k==0xff08 or k==0xffff or hk_act=="backspace" or hk_act=="delete_char" then
        if k==0xff08 or hk_act=="backspace" then cursor=cursor-1 end
        if cursor<0 or cursor>=#raw then return 1 end
        ins=""
        remove=1
    elseif ins=="/" then
        local layout=decode.layout(ctx)
        if not layout then return 2 end
        if layout.lead=="/" and layout.mode=="explicit" then
            -- 前置 / 引导模式：直接收入编码串（停用后置 / 锁区间），要求前面有已输入内容。
            if cursor==0 then return 2 end
        else
            local prefix=raw:sub(1,cursor).."/"
            local current=locks(ctx)
            local starts={}
            -- 后置 / 锁区间使用单音节真实边界（而非合并后的多字词块边界），避免把多字词误当单字双辅。
            local pre_paths,pre_cov=decode.decode(layout,raw:sub(1,cursor),merged_pins(ctx,raw),function() return 0 end,{},current)
            local char_blocks=pre_cov==cursor and pre_paths[1] and pre_paths[1].blocks or {}
            for _,b in ipairs(char_blocks) do
                local e=b.edge
                if e.to==cursor and e.to-e.from>=3 then current[cursor+1]=e.from end
                if e.to<=cursor then starts[e.to]=true end
            end
            -- When the displayed tail is pure, prefer a legal interpretation
            -- starting on an existing visible boundary. Double shape wins ties.
            if not current[cursor+1] and starts[cursor-3] and not starts[cursor-4] then
                current[cursor+1]=cursor-3
            end
            local _,n,chosen=decode.decode(layout,prefix,merged_pins(ctx,raw),function() return 0 end,{},current)
            lock=chosen[cursor+1]
            if n~=#prefix then
                -- 不让未匹配的 / 被 speller 吞进编码区，交给原标点处理器。
                ctx:commit()
                return 2
            end
        end
    elseif ins==";" then
        local layout=decode.layout(ctx)
        if not layout then return 2 end
        local as_sp = (not layout.is_quanpin) and layout.sp and layout.sp[raw:sub(cursor,cursor)..";"] ~= nil
        local as_lead = layout.mode=="explicit" and layout.lead==";" and not layout.has_semi and cursor>0
        if not as_sp and not as_lead then return 2 end
    elseif ins=="[" then
        local layout=decode.layout(ctx)
        if not layout or layout.mode~="explicit" or layout.lead~="[" or cursor==0 then return 2 end
    elseif not ins:match("^[%a'`]$") then
        if ins=="." or ins=="@" or ins==":" then
            if ins=="@" or raw=="www" or raw=="http" or raw=="https" or
               raw=="ftp" or raw=="file" or raw=="mailto" then return 2 end
        end
        if cursor==#raw and raw:match("^%a+$") and ctx:get_option("english") then
            if ins=="0" then
                local layout=decode.layout(ctx)
                if layout and layout.mode=="explicit" then
                    local blocks=displayed(ctx)
                    local has_cn_word=false
                    for _,b in ipairs(blocks) do
                        if not b.head:find("[et]") and (utf8.len(b.text) or 0)>=2 then
                            has_cn_word=true; break
                        end
                    end
                    if not has_cn_word then return 2 end
                end
            elseif ins=="_" or ins=="." then
                local top=seg and seg.menu and seg.menu:prepare(1)>0 and seg.menu:get_candidate_at(0)
                if top and top._end==#raw and top.text==raw then return 2 end
            end
        end
        if ins~="" then ctx:commit() end
        return 2
    end
    local next_raw=raw:sub(1,cursor)..ins..raw:sub(cursor+remove+1)
    -- 64 个双辅音节已用满 256 键。每个音节还可以有一个 /；
    -- 分隔标记不应挤掉下一音节，非标记键的预算保持不变。
    if #next_raw>320 or (#next_raw>256 and #next_raw:gsub("/","")>256) then return 1 end
    local function shift_pin_map(src)
        local out={}
        for a,v in pairs(src) do
            if v.to<=cursor then out[a]=v
            elseif a>=cursor+remove then
                local d=#ins-remove
                out[a+d]={to=v.to+d,text=v.text}
            end
        end
        return out
    end
    local updated=shift_pin_map(pins(ctx))
    local updated_soft=shift_pin_map(soft_pins(ctx,raw))
    local shifted={}
    for pos,start in pairs(locks(ctx)) do
        if pos<=cursor then shifted[pos]=start
        elseif start>=cursor+remove then
            local d=#ins-remove
            shifted[pos+d]=start+d
        end
    end
    if lock then shifted[cursor+1]=lock end
    save_locks(ctx,shifted)
    save(ctx,updated)
    save_soft(ctx,updated_soft,next_raw)
    ctx:set_property("nova_ps_focus","")
    ctx:set_property("nova_ps_focus_next","")
    ctx:set_property("nova_ps_focus_text","")
    ctx:set_property("nova_ps_page","")
    ctx:set_property("nova_jump_before","")
    local at=cursor+#ins
    ctx:set_property("nova_cursor",at>=#next_raw and "" or tostring(at))
    if next_raw=="" then
        if (ctx:get_property("nova_pending_prefix") or "")~="" then
            ctx.input=""
        else
            ctx:clear()
        end
    elseif cursor==#raw and remove==0 then ctx:push_input(ins)
    else
        -- 始终保留原始按键；只在编辑位置插入或删除用户指定的一个键。
        ctx.caret_pos=cursor+remove
        if remove>0 then ctx:pop_input(remove) else ctx:push_input(ins) end
        ctx.caret_pos=#next_raw
    end
    return 1
end
M._qp_jianpin_units=qp_jianpin_units
M._sp_sep_units=sp_sep_units
return M
