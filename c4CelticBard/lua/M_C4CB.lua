-- 凯尔特诗人 v5.1：EEex 事件驱动版
-- 取代 lib/script.tpa 里 6 只观察者鸟（90 个 TriggerOverride 块）+ 2 个 baldur 脚本补丁。
-- 语法约束：必须同时能在 Lua 5.2.4 与 LuaJIT 2.1(5.1) 下运行 —— 不用 goto / 整除 / 位运算 / table.unpack。

-- 没有用 InfinityLoader.exe 启动时 EEex 不活动，直接退出
if EEex_Active == false then return end

-- 调试开关：消息栏打 [C4CB] 面包屑
C4CB_DEBUG = false

local function Dbg(msg)
	if not C4CB_DEBUG then return end
	local line = "[C4CB] " .. tostring(msg)
	if Infinity_DisplayString then pcall(Infinity_DisplayString, line) end
	pcall(print, line)
end

-- ---------------------------------------------------------------------------
-- 常量
-- ---------------------------------------------------------------------------

-- CLAB 1 级写入（lib/add_kits.tpa 的 c4cbVer），兼作 "这是不是凯尔特诗人" 的判定
local KIT_VAR = "c4CelticBardVer"
-- 选择器法术里的老变量：2 = 已升级到 HLA 版（y），其余按低级版（x）处理。
-- 沿用旧名，老存档无需迁移。
local SONG_VAR = {
	{ ["type"] = "a", ["var"] = "c4CelticBard_SpecialSong_a", ["minLevel"] = 1 },
	{ ["type"] = "b", ["var"] = "c4CelticBard_SpecialSong_b", ["minLevel"] = 8 },
	{ ["type"] = "c", ["var"] = "c4CelticBard_SpecialSong_c", ["minLevel"] = 16 },
}
local SPECIAL = "c4CelticBard_Special"   -- 1 = 正在唱心灵颂唱
local WEAK = "c4CelticBard_Weak"         -- 1 = 疲劳中
-- v4.1 的旧效果只清一次。每次读档/换图都清的话，唱完存档再读档就能把排队的
-- 疲劳效果一起清掉，等于免费省掉疲劳（切换地图同理）。
local PURGED = "c4CelticBard_Purged"

-- 戒指档位（opcode 143 写 RING_LEFT = SLOTS.IDS 7）
local RING_LEVELS = { 1, 8, 16, 24, 32 }

-- 正在 Sync 中（Give/Take 会重新进入引擎，防重入）
local busy = false

-- ---------------------------------------------------------------------------
-- 小工具
-- ---------------------------------------------------------------------------

local function GetInt(sp, name)
	return sp:getLocalInt(name) or 0
end

local function SetInt(sp, name, value)
	sp:setLocalInt(name, value)
end

local function IsBard(sp)
	return GetInt(sp, KIT_VAR) > 0
end

-- STATS.IDS: 34 = LEVEL（单职业诗人就是本职等级）
local function GetLevel(sp)
	return sp:getStat(34) or 1
end

local function RingTier(level)
	local tier = 1
	for i = 1, #RING_LEVELS do
		if level >= RING_LEVELS[i] then tier = i end
	end
	return tier
end

-- getKnownInnateSpellsIterator 返回大写 resref（CLAB 里也是 GA_C4CBSAX_），两侧统一归一化
local function HasSpell(sp, res)
	res = res:upper()
	for _, _, known in sp:getKnownInnateSpellsIterator() do
		if known and known:upper() == res then return true end
	end
	return false
end

-- 是否还能点（还有次数）：HaveSpellRES ≠ HaveKnownSpellRES。
-- 心灵颂唱选择器是“用掉一次就从特技栏消失”的先天能力，补发必须看可施放状态。
local function CanCast(sp, res)
	if EEex_Trigger_EvalConditionalStringAsAIBase then
		local ok, found = pcall(EEex_Trigger_EvalConditionalStringAsAIBase,
			'HaveSpellRES("' .. res .. '")', sp)
		if ok then return found and true or false end
	end
	return HasSpell(sp, res)
end

-- 直接给/收 innate 能力（171 / 172）
local function Give(sp, res)
	pcall(EEex_GameObject_ApplyEffect, sp, {
		effectID = 171, targetType = 1, res = res, durationType = 1,
	})
end

local function Take(sp, res)
	pcall(EEex_GameObject_ApplyEffect, sp, { effectID = 172, targetType = 1, res = res })
end

-- 即时施法（146 Type=2），不打断当前动作
local function Cast(sp, res)
	pcall(EEex_GameObject_ApplyEffect, sp, {
		effectID = 146, targetType = 1, res = res,
		effectAmount = 0, dwFlags = 2, durationType = 0, duration = 0,
	})
end

-- 通用：给 "resource" 型 opcode 用（321 按资源名移除效果）
local function ApplyRes(sp, opcode, res)
	pcall(EEex_GameObject_ApplyEffect, sp, {
		effectID = opcode, targetType = 1, res = res,
		durationType = 0, duration = 0,
	})
end

-- 永久 resource 型效果（313 HLA 前置标记）
local function ApplyPermRes(sp, opcode, res)
	pcall(EEex_GameObject_ApplyEffect, sp, {
		effectID = opcode, targetType = 1, res = res, durationType = 1,
	})
end

-- ---------------------------------------------------------------------------
-- 对账：只在读档 / 换图 / 技能列表变化时跑
-- ---------------------------------------------------------------------------

local function SyncSong(sp, entry)
	local ySel = "c4cbs" .. entry["type"] .. "y_"
	local xSel = "c4cbs" .. entry["type"] .. "x_"
	local yRef = "c4cbs" .. entry["type"] .. "yR"
	local xRef = "c4cbs" .. entry["type"] .. "xR"
	local upgraded = GetInt(sp, entry["var"]) >= 2

	if upgraded then
		if not CanCast(sp, ySel) then
			Dbg("refresh " .. ySel)
			Cast(sp, yRef)
		end
		if HasSpell(sp, xSel) then
			Dbg("take " .. xSel)
			Take(sp, xSel)
		end
	else
		if GetLevel(sp) >= entry["minLevel"] and not CanCast(sp, xSel) then
			Dbg("refresh " .. xSel)
			Cast(sp, xRef)
		end
	end
end

-- 三个阵营 HLA 用引擎的 313 前置标记区分：BG2EE 的 ALIGNMENT_RESTRICT 语义是
-- 「排除该阵营」（原版好/恶召唤使徒用 ALL_EVIL / ALL_GOOD 反着写），且没有中立
-- 字面量，无法精确表达好/中/恶三选一。这里按 Alignment(Myself,1/2/3) 只给角色挂
-- 对应标记，luc4cb.2da 第 7/8/9 行用 PREREQUISITE = AP_<标记> 控制可见性。
-- 标记 resref 不能与 HLA 表里的 ABILITY 同名（去掉 AP_ 前缀后相同会被引擎当成
-- 已获得该 HLA，出现“还没点就显示 1”）。
local ALIGN_MARKS = { "C4CBGMRK", "C4CBNMRK", "C4CBEMRK" }
local OLD_ALIGN_MARKS = { "C4CBGOOD", "C4CBNEUT", "C4CBEVIL" }
local ALIGN_MARK_VAR = "c4CelticBard_AlignMark3"

local function SyncAlignmentMark(sp)
	if not EEex_Trigger_EvalConditionalStringAsAIBase then return end
	local group = nil
	for g = 1, 3 do
		local ok, matched = pcall(EEex_Trigger_EvalConditionalStringAsAIBase, "Alignment(Myself," .. g .. ")", sp)
		if ok and matched then group = g; break end
	end
	if not group then return end

	local marked = GetInt(sp, ALIGN_MARK_VAR)
	if marked == group then return end
	for _, res in ipairs(ALIGN_MARKS) do
		ApplyRes(sp, 321, res)
	end
	-- 清掉旧版与 HLA 同名的标记（它们会被当成已获得对应 HLA）
	for _, res in ipairs(OLD_ALIGN_MARKS) do
		ApplyRes(sp, 321, res)
	end
	ApplyPermRes(sp, 313, ALIGN_MARKS[group])
	SetInt(sp, ALIGN_MARK_VAR, group)
end

-- v4.1 留下的"永久 177 → 187 写变量"效果：每 tick 重写同一个局部变量，
-- 会把新版 Lua 写的值冲掉（例如 SpecialSong_? 一直被打回 1）。
-- 只在第一次读档时清（PURGED 标记），之后不再清。
-- 注意不要动 c4cbwek0：它同时是"疲劳自然结束"的延迟 146 资源名。
local LEGACY_VAR_EFFECTS = {
	"c4cbsax", "c4cbsbx", "c4cbscx",
	"c4cbsay", "c4cbsby", "c4cbscy",
	"c4cbspe0", "c4cbspe1",
	"c4cbaen0", "c4cbaen1",
	"c4cbwek1",
}

-- 同一批旧写入者再按「施放它的法术名」清一遍：321 的 resource 是按 EFF 名还是按
-- 施法来源匹配，IESDP 的措辞两种读法都成立，两套一起发，命中哪套都能清掉。
-- 不含 c4cbwek0（延迟疲劳结束的资源名）与 c4cbwekx/y（清掉会让疲劳不再自然结束）。
-- 按选择器法术名清掉 171 时，后面的 SyncSong 会立刻补发回来。
local LEGACY_VAR_SPELLS = {
	"c4cbsax_", "c4cbsbx_", "c4cbscx_",
	"c4cbsay_", "c4cbsby_", "c4cbscy_",
}

local function PurgeLegacy(sp)
	for _, res in ipairs(LEGACY_VAR_EFFECTS) do
		ApplyRes(sp, 321, res)
	end
	for _, res in ipairs(LEGACY_VAR_SPELLS) do
		ApplyRes(sp, 321, res)
	end
end

local function Sync(sp)
	if busy or not sp or not IsBard(sp) then return end
	busy = true

	local ok, err = pcall(function()
		if GetInt(sp, PURGED) ~= 1 then
			PurgeLegacy(sp)
			SetInt(sp, PURGED, 1)
		end

		-- 戒指：档位由等级决定；用"武器选择器还在不在"判断发过没有（不再看装备位，
		-- 避免把玩家放进左戒位的戒指顶掉）
		local tier = RingTier(GetLevel(sp))
		if not HasSpell(sp, "c4cbcsw" .. tier) then
			Dbg("ring " .. tier)
			Cast(sp, "c4cbrin" .. tier)
		end

		SyncAlignmentMark(sp)

		for _, entry in ipairs(SONG_VAR) do
			SyncSong(sp, entry)
		end
	end)

	busy = false
	if not ok then Dbg(err) end
end

-- ---------------------------------------------------------------------------
-- 402 回调
-- ---------------------------------------------------------------------------

-- 高等凯尔特战歌（HLA 选取时 AP_ 施法）：如果正在唱心灵颂唱 → 立刻终止并疲劳
function C4CBHLS(op402, sprite)
	if not sprite or not IsBard(sprite) then return end
	if GetInt(sprite, SPECIAL) == 1 then
		Dbg("hla overrides special song")
		Cast(sprite, "c4cbwekx")
		SetInt(sprite, SPECIAL, 0)
	end
end

-- 心灵颂唱选择器：标记录歌状态，并立刻补回刚被消耗掉的选择器（旧版观察者鸟的刷新）
function C4CBSPE(op402, sprite)
	if not sprite then return end
	SetInt(sprite, SPECIAL, 1)
	if IsBard(sprite) then
		for _, entry in ipairs(SONG_VAR) do
			SyncSong(sprite, entry)
		end
	end
end

-- 疲劳开始：清颂唱标记、置疲劳标记
function C4CBWEA(op402, sprite)
	if not sprite then return end
	SetInt(sprite, SPECIAL, 0)
	SetInt(sprite, WEAK, 1)
end

-- 疲劳结束（自然结束或休息）：清疲劳标记，按档位补回选择器
function C4CBFAT(op402, sprite)
	if not sprite then return end
	SetInt(sprite, WEAK, 0)
	-- 休息走的就是这条路：歌唱到一半被休息打断，颂唱标记也要一起清
	SetInt(sprite, SPECIAL, 0)
	if IsBard(sprite) then
		for _, entry in ipairs(SONG_VAR) do
			SyncSong(sprite, entry)
		end
	end
end

-- 升到 HLA 版（c4cbs?y 被选取时 AP_ 施法）：记档位，换发选择器
-- parameter1 = 1/2/3 对应 a/b/c（由 lib/skills.tpa 写入 tra_type）
function C4CBUPG(op402, sprite)
	if not sprite or not op402 then return end
	local index = op402.m_effectAmount or 0
	local entry = SONG_VAR[index]
	if not entry then return end
	SetInt(sprite, entry["var"], 2)
	SyncSong(sprite, entry)
end

-- 新角色创建时（c4cb00.spl 的 402）：给中立角色挂 HLA 前置标记
function C4CBINI(op402, sprite)
	if not sprite then return end
	SyncAlignmentMark(sprite)
end

-- ---------------------------------------------------------------------------
-- 跳过创建角色时的专精法术要求（EEex 汇编钩子）
--
-- KITLIST.UNUSABLE = 0x780（咒法+预言+附魔+幻术专家位）让本 kit 在创建界面被当成专家：
--   step 11 要求学过专精法术；step 12 / 26 要求已记忆专精法术数 >= GetSpecialistBonusSpells。
-- 这里 hook CScreenCreateChar::GetSpecialistBonusSpells，对 mask == 0x780 的角色返回 0，
-- 两个检查就都放行（数量 >= 0 恒成立）。不动 KITLIST：钩子没装上时退回现在的行为，
-- 不会把角色创建卡死。抄卷轴禁抄四系、-15 成功率、法术位 opcode 42 都不受影响。
-- 写法照 bg-eeex-combat-stats 的治疗钩子：关代码保护 → 签名校验 → HookShim → 开保护。
-- ---------------------------------------------------------------------------

local KIT_MASK = 0x780
local HOOK_LOG_PREFIX = "[C4CB] "

local function HookLog(msg)
	pcall(print, HOOK_LOG_PREFIX .. tostring(msg))
end

local function AddrText(v)
	if type(EEex_ToHex) == "function" then
		local ok, h = pcall(EEex_ToHex, v, 8)
		if ok and type(h) == "string" then return h end
	end
	return tostring(v)
end

local GBS_HOOK_SIG = { 0x40, 0x53, 0x48, 0x83, 0xEC, 0x20, 0x48, 0x63, 0xDA }
local MASK_HOOK_SIG = { 0x48, 0x83, 0xEC, 0x28, 0x0F, 0xB7, 0x81, 0x9E, 0x07, 0x00, 0x00 }

-- GetSpecialistBonusSpells / GetKitMask 地址（按 exe 版本）
local GBS_TARGETS = {
	["2.7"] = { name = "BG2EE 2.7.3.0", gbs = 0x1402B5A30, mask = 0x14039CF10 },
	["2.6"] = { name = "BG2EE 2.6.6.0", gbs = 0x1402B53B0, mask = 0x14039C8D0 },
}

-- 用 EEex 自己的伤害钩子 label 地址做版本指纹（与 gsCombatStats 相同）
local GBS_VERSION_LABEL = "Hook-CGameEffectDamage::ApplyEffect()-StartingCalculations"
local GBS_VERSION_FINGERPRINT = {
	[0x1401AD03A] = "2.6",
	[0x1401AD24A] = "2.7",
}

local gbsHookInstalled = false

local function BytesMatch(addr, sig)
	for i = 1, #sig do
		local ok, b = pcall(EEex_ReadU8, addr + i - 1)
		if not ok or b ~= sig[i] then return false end
	end
	return true
end

local function WithCodeProtection(what, fn)
	local hasOff = type(EEex_DisableCodeProtection) == "function"
	local hasOn = type(EEex_EnableCodeProtection) == "function"
	if hasOff then
		local ok, err = pcall(EEex_DisableCodeProtection)
		if not ok then HookLog(what .. "：关代码保护失败：" .. tostring(err)) end
	end
	local ok, err = pcall(fn)
	if hasOn then pcall(EEex_EnableCodeProtection) end
	if not ok then error(err, 0) end
end

local function DetectExeKey()
	if type(EEex_Label) == "function" then
		local ok, v = pcall(EEex_Label, GBS_VERSION_LABEL)
		if ok and type(v) == "number" then
			local key = GBS_VERSION_FINGERPRINT[v]
			if key then return key, "label" end
		end
	end
	return nil, nil
end

local function InstallSpecialistSkipHook()
	if gbsHookInstalled then return end
	if type(EEex_HookShimFunctionMaintainOriginal) ~= "function"
		or type(EEex_ReadU8) ~= "function"
		or type(EEex_FlattenTable) ~= "function" then
		HookLog("缺少 EEex 钩子 API，跳过专精判定钩子（创建角色仍按原专家规则）")
		return
	end

	local ver, how = DetectExeKey()
	local candidates = {}
	if ver and GBS_TARGETS[ver] then
		candidates[1] = GBS_TARGETS[ver]
	else
		candidates = { GBS_TARGETS["2.7"], GBS_TARGETS["2.6"] }
	end

	local target
	for _, t in ipairs(candidates) do
		if BytesMatch(t.gbs, GBS_HOOK_SIG) and BytesMatch(t.mask, MASK_HOOK_SIG) then
			target = t
			break
		end
	end
	if not target then
		HookLog("GetSpecialistBonusSpells 签名不匹配（2.7.3 / 2.6.6 都不符），跳过专精判定钩子")
		return
	end
	if type(EEex_DefineAssemblyLabel) ~= "function" then
		HookLog("缺少 EEex_DefineAssemblyLabel，跳过专精判定钩子")
		return
	end

	local maskLabel = "c4cb-gbs-GetKitMask"
	local origLabel = "c4cb-GetSpecialistBonusSpells-Original"
	EEex_DefineAssemblyLabel(maskLabel, target.mask)

	local ok, err = pcall(function()
		WithCodeProtection("GetSpecialistBonusSpells", function()
			EEex_HookShimFunctionMaintainOriginal(target.gbs, #GBS_HOOK_SIG, origLabel,
				EEex_FlattenTable({
					{[[
						push rcx
						push rdx
						push r8
						sub rsp, 0x20
						mov rcx, r8
						call #L(c4cb-gbs-GetKitMask)
						cmp eax, 0x780
						je c4cb_gbs_zero
						add rsp, 0x20
						pop r8
						pop rdx
						pop rcx
						jmp #L(c4cb-GetSpecialistBonusSpells-Original)

						c4cb_gbs_zero:
						add rsp, 0x20
						pop r8
						pop rdx
						pop rcx
						xor eax, eax
						ret
					]]},
				}))
		end)
	end)

	if type(EEex_ClearAssemblyLabel) == "function" then
		pcall(EEex_ClearAssemblyLabel, maskLabel)
	end

	if not ok then
		HookLog("专精判定钩子安装失败：" .. tostring(err))
		return
	end
	gbsHookInstalled = true
	HookLog(string.format("专精判定钩子已安装（%s，版本=%s/%s），mask=0x%X 返回 0（@%s）",
		target.name, tostring(ver or "?"), tostring(how or "sig"), KIT_MASK, AddrText(target.gbs)))
end

-- ---------------------------------------------------------------------------
-- 监听器
-- ---------------------------------------------------------------------------

-- 专精判定钩子必须在创建角色界面之前装好：等 UI 主文件加载完成后挂
if type(EEex_Menu_AddAfterMainFileLoadedListener) == "function" then
	pcall(EEex_Menu_AddAfterMainFileLoadedListener, function()
		InstallSpecialistSkipHook()
	end)
end

-- 读档 / 换图：每个精灵效果列表反序列化之后
if EEex_Sprite_AddLoadedListener then
	pcall(EEex_Sprite_AddLoadedListener, function(sprite)
		if IsBard(sprite) then Sync(sprite) end
	end)
end

-- 技能增删不在这里挂：CGameSprite::CheckQuickLists() 内部增删能力有风险，
-- 升级/HLA 路径已由 CLAB（GA_/AP_）与 402 覆盖，漏掉的由读档对账补。

-- 休息（hook 在 CGameSprite::Rest() 之后）：清除疲劳
-- Weak==1：疲劳中；Special==1：歌唱到一半，延迟的疲劳还在排队（醒来才发作）——
-- 这两种情况都要 cast wek0 收尾（它清延迟疲劳 + 解除封印 + 402 补回选择器）。
if EEex_Sprite_AddQuickListCountsResetListener then
	pcall(EEex_Sprite_AddQuickListCountsResetListener, function(sprite)
		for i = 0, 5 do
			local member = EEex_Sprite_GetInPortrait(i)
			if member and IsBard(member)
				and (GetInt(member, WEAK) == 1 or GetInt(member, SPECIAL) == 1) then
				Dbg("rest clears fatigue")
				Cast(member, "c4cbwek0")
			end
		end
	end)
end