class_name Balance
extends RefCounted
## 게임 밸런스와 맵 데이터. 기획 수치는 이 파일에서만 바꾼다.
## 수치 출처: "입구막기 로그라이크 — 8라운드 프로토타입 기획서" (모두 초기값)

const CELL_SIZE := 32
const MAX_PLAYERS := 4
const DEFAULT_PORT := 7777

# ---------------------------------------------------------------- 코어와 골드
const CORE_HP := 20
const START_GOLD := 120          # 게임 시작 때 지급 (1라운드 지급과 합쳐 첫 준비 단계에 240)
const ROUND_GOLD_BASE := 100     # 라운드 시작 지급: BASE + 라운드 × PER_ROUND
const ROUND_GOLD_PER_ROUND := 20
const PREP_SEC := 30.0           # 준비 단계

# ---------------------------------------------------------------- 건물
## blocks: 길을 막는지 (막는 건물은 적이 공격해서 부순다)
const TOWERS := {
	"wall": {
		"name": "벽", "key": KEY_1, "cost": 50, "hp": 400, "blocks": true,
		"range": 0.0, "damage": 0.0, "cooldown": 0.0,
		"color": Color(0.55, 0.57, 0.62),
	},
	"turret": {
		"name": "포탑", "key": KEY_2, "cost": 80, "hp": 200, "blocks": true,
		"range": 4.0 * CELL_SIZE, "damage": 5.0, "cooldown": 0.5,   # 초당 피해 10
		"color": Color(0.92, 0.76, 0.3),
	},
	"trap": {
		"name": "함정", "key": KEY_3, "cost": 40, "hp": 0, "blocks": false,
		"range": 0.0, "damage": 0.0, "cooldown": 0.0,
		"slow": 0.4, "slow_sec": 3.0,   # 밟은 적 이속 -40% 3초
		"color": Color(0.45, 0.3, 0.6),
	},
}

## 적이 막는 건물을 지나가는 비용 (칸 1개 = 1). 클수록 벽을 피해 돌아가려 한다.
const BUILDING_PATH_WEIGHT := 40.0

# ---------------------------------------------------------------- 적
## 이동: 빠름 85 / 보통 60 / 느림 40 이하 (px/초)
## attack_range: 0 = 근접 (바로 앞 칸의 벽을 때림), >0 = 원거리 (사거리 안의 건물을 쏨)
## prefers_turrets: 사거리 안에 포탑이 있으면 벽보다 포탑을 먼저 노린다
## splash: 타격 시 주변 1칸 건물에도 (피해 × splash) 만큼 피해
## relocate_at: HP 비율이 이 값 아래로 떨어지면 땅속으로 사라졌다가 옆 입구에서 다시 나온다
## core_damage: -1 = 코어 도달 시 즉시 패배
## mass: 몸 충돌 무게. 일꾼(WORKER.mass)보다 무거우면 몸으로 막고 있는 일꾼을 밀어낸다.
##       가벼운 적도 여럿이 한꺼번에 닿아 밀면 힘이 합쳐진다 (좁은 틈에서는 1~2마리만 닿는다).
const ENEMIES := {
	"runner": {
		"mass": 1.0, "name": "러너", "hp": 40.0, "speed": 85.0, "radius": 7.0,
		"building_damage": 5.0, "attack_interval": 1.0, "core_damage": 1, "gold": 1,
		"color": Color(0.95, 0.35, 0.3),
	},
	"tanker": {
		"mass": 6.0, "name": "탱커", "hp": 250.0, "speed": 40.0, "radius": 11.0,
		"building_damage": 20.0, "attack_interval": 1.0, "core_damage": 1, "gold": 4,
		"color": Color(0.6, 0.15, 0.15),
	},
	"ranged": {
		"mass": 1.2, "name": "원거리", "hp": 60.0, "speed": 60.0, "radius": 8.0,
		"building_damage": 8.0, "attack_interval": 1.0, "core_damage": 1, "gold": 2,
		"attack_range": 3.0 * CELL_SIZE, "prefers_turrets": true,
		"color": Color(1.0, 0.6, 0.2),
	},
	"ladder": {
		"mass": 1.5, "name": "사다리병", "hp": 90.0, "speed": 55.0, "radius": 8.0,
		"building_damage": 3.0, "attack_interval": 1.0, "core_damage": 1, "gold": 3,
		"ladder_setup_sec": 4.0,   # 막힌 벽 앞에서 이 시간 동안 사다리를 세운다 (LADDER 참고)
		"color": Color(0.4, 0.65, 0.3),
	},
	"ram": {
		"mass": 12.0, "name": "파성추", "hp": 1500.0, "speed": 35.0, "radius": 13.0, "boss": true,
		"building_damage": 120.0, "attack_interval": 1.5, "core_damage": 5, "gold": 5,
		"color": Color(0.55, 0.4, 0.25),
	},
	"giant": {
		"mass": 30.0, "name": "거인", "hp": 6000.0, "speed": 30.0, "radius": 16.0, "boss": true,
		"building_damage": 300.0, "attack_interval": 2.0, "core_damage": -1, "gold": 0,
		"splash": 0.5, "relocate_at": 0.5, "relocate_sec": 3.0,
		"color": Color(0.6, 0.3, 0.85),
	},
	"commander": {
		"mass": 15.0, "name": "군단장", "hp": 3500.0, "speed": 60.0, "radius": 14.0, "boss": true,
		"building_damage": 40.0, "attack_interval": 1.0, "core_damage": -1, "gold": 0,
		"summon_type": "runner", "summon_count": 8, "summon_every": 10.0,   # 소환 수도 인원 보정
		"aura_range": 3.0 * CELL_SIZE, "aura_attack_speed": 0.3,          # 주변 적 공속 +30%
		"relocate_at": 0.5, "relocate_sec": 3.0,
		"color": Color(0.85, 0.2, 0.45),
	},
}

## 8라운드 보스는 이 중 랜덤 1종
const BOSS_POOL := ["giant", "commander"]

## 미니보스·보스 HP도 인원에 맞춰 줄일지 (혼자면 1/4). 일반 적 수 보정과 같은 비율.
const SPECIAL_HP_SCALES_WITH_PLAYERS := true

## 라운드별 적 구성 (입구 1개 기준). 실제 수 = ceil(수 × 인원 / 4) — 인원이 적으면 줄어든다.
## special: 랜덤 입구 N곳에만 나오는 미니보스·보스 (준비 단계에 어느 입구인지 공개)
## affixes: 어픽스 개수 (M5에서 구현)
const ROUNDS := [
	{"enemies": {"runner": 15}, "interval": 1.0},
	{"enemies": {"runner": 25}, "interval": 0.8},
	{"enemies": {"runner": 20, "tanker": 3, "ladder": 2}, "interval": 0.8, "affixes": 1},
	{"enemies": {"runner": 15, "ladder": 2}, "interval": 0.9, "affixes": 1,
		"special": {"type": "ram", "entrances": 1}},
	{"enemies": {"runner": 20, "tanker": 4, "ranged": 4, "ladder": 3}, "interval": 0.7, "affixes": 1},
	{"enemies": {"runner": 25, "tanker": 5, "ranged": 6, "ladder": 4}, "interval": 0.6, "affixes": 2},
	{"enemies": {"runner": 30, "tanker": 6, "ranged": 8, "ladder": 5}, "interval": 0.5, "affixes": 2},
	{"enemies": {"runner": 20, "ladder": 3}, "interval": 0.8, "affixes": 1,
		"special": {"type": "boss", "entrances": 1}},
]
## 특수 적은 입구의 일반 적이 이만큼 나온 뒤에 등장한다
const SPECIAL_SPAWN_AFTER := 4

# ---------------------------------------------------------------- 단계 시간과 이벤트
const CLASS_PICK_SEC := 30.0
const REWARD_SEC := 20.0
const VOTE_ROUND := 5                 # 이 라운드 웨이브 후 팀 투표
const VOTE_ENEMY_MULT := 1.5          # 찬성 시 다음 라운드 적 수 배율
const VOTE_EXTRA_PICKS := 1           # 찬성 시 다음 보상에서 추가로 고르는 카드 수
const VOTE_PASS_RATIO := 0.75         # 4명 중 3명 = 75% 이상 찬성
const COLLAPSE_ROUND := 7             # 이 라운드 준비 단계에 랜덤 입구 1곳 폭 +1

# ---------------------------------------------------------------- 어픽스
## 라운드마다 ROUNDS 의 affixes 개수만큼 랜덤으로 붙고, 준비 단계에 공개된다.
const AFFIXES := {
	"rage":    {"name": "분노", "desc": "건물 피해 +50%", "tip": "벽 겹치기, 수리 집중", "building_damage": 1.5},
	"swift":   {"name": "신속", "desc": "이동 속도 +40%", "tip": "함정", "speed": 1.4},
	"split":   {"name": "분열", "desc": "죽으면 HP 30% 작은 적 2마리", "tip": "관통·범위 피해", "split_hp": 0.3, "split_count": 2},
	"armored": {"name": "장갑", "desc": "포탑 피해 -30%", "tip": "벽으로 오래 묶기", "turret_damage": 0.7},
	"leap":    {"name": "도약", "desc": "첫 번째 벽을 1회 뛰어넘음", "tip": "벽을 2줄로"},
	"jam":     {"name": "방해", "desc": "공격받은 벽은 3초간 수리 불가", "tip": "포탑으로 빨리 제거", "jam_sec": 3.0},
	"swarm":   {"name": "떼거리", "desc": "수 +50%, HP -30%", "tip": "범위 피해", "count": 1.5, "hp": 0.7},
	"regen":   {"name": "재생", "desc": "초당 최대 HP 2% 회복", "tip": "피해 집중", "regen": 0.02},
}

# ---------------------------------------------------------------- 클래스
## 판 시작 시 랜덤 2개 중 1개. mods: 수치 보정 (아래 MOD 키 참고), flags: 특수 규칙
## MOD 키: wall_hp(+%) wall_cost(-%) turret_damage(+%) turret_range(+칸) turret_rate(+% 공속)
##         repair(+% 수리 속도) worker_speed(+%) round_gold(+골드)
const CLASSES := {
	"architect": {"name": "건축가", "tag": "wall", "desc": "벽 비용 -20%, 벽 HP +20%",
		"mods": {"wall_cost": 0.2, "wall_hp": 0.2}},
	"mechanic": {"name": "수리공", "tag": "repair", "desc": "수리 속도 2배, 일꾼 이동 속도 +50%",
		"mods": {"repair": 1.0, "worker_speed": 0.5}},
	"artillery": {"name": "포병", "tag": "turret", "desc": "포탑 피해 +30%, 사거리 +1",
		"mods": {"turret_damage": 0.3, "turret_range": 1.0}},
	"support": {"name": "지원가", "tag": "coop", "desc": "라운드 골드 +30, 골드 전송 수수료 없음",
		"mods": {"round_gold": 30.0}, "flags": ["fee_free"]},
}

const TAG_NAMES := {"wall": "벽", "turret": "포탑", "repair": "수리", "coop": "협동"}

# ---------------------------------------------------------------- 카드
const RARITY_NAMES := {"common": "일반", "rare": "희귀", "legendary": "전설"}
const RARITY_COLORS := {"common": Color(0.85, 0.85, 0.85), "rare": Color(0.4, 0.7, 1.0), "legendary": Color(1.0, 0.75, 0.25)}
const RARITY_WEIGHTS := {"common": 70, "rare": 25, "legendary": 5}
const RARE_GUARANTEED_ROUNDS := [4, 7]   # 이 라운드 보상은 희귀 이상만
const CARD_OFFER_COUNT := 3

## 같은 태그 3장을 모으면 켜지는 보너스
const SYNERGY_COUNT := 3
const SYNERGIES := {
	"wall":   {"desc": "모든 벽 HP +25%", "mods": {"wall_hp": 0.25}},
	"turret": {"desc": "포탑 공격 속도 +25%", "mods": {"turret_rate": 0.25}},
	"repair": {"desc": "수리 중인 건물은 받는 피해 -30%", "flags": ["repair_guard"]},
	"coop":   {"desc": "내 카드·클래스 수치 효과가 양옆 팀원 입구에도 절반 적용", "flags": ["share_half"]},
}
const REPAIR_GUARD_DAMAGE := 0.7

const CARDS := {
	"thick_brick": {"name": "두꺼운 벽돌", "tag": "wall", "rarity": "common", "desc": "벽 HP +20%", "mods": {"wall_hp": 0.2}},
	"spike_wall": {"name": "가시 벽", "tag": "wall", "rarity": "common", "desc": "벽을 때린 적에게 타격당 피해 5 반사", "flags": ["thorns"]},
	"regen_wall": {"name": "재생 벽", "tag": "wall", "rarity": "rare", "desc": "벽이 초당 최대 HP의 1% 회복", "flags": ["wall_regen"]},
	"debris": {"name": "폭발 잔해", "tag": "wall", "rarity": "legendary", "desc": "벽이 부서지면 주변 2칸에 피해 150", "flags": ["debris"]},
	"rapid_fire": {"name": "연사", "tag": "turret", "rarity": "common", "desc": "포탑 공격 속도 +20%", "mods": {"turret_rate": 0.2}},
	"pierce": {"name": "관통탄", "tag": "turret", "rarity": "common", "desc": "포탑이 직선상 2마리를 맞힌다", "flags": ["pierce"]},
	"frost": {"name": "냉각탄", "tag": "turret", "rarity": "rare", "desc": "맞은 적 이속·공속 -30% 2초", "flags": ["frost"]},
	"wall_turret": {"name": "벽 위 포대", "tag": "turret", "rarity": "legendary", "desc": "내 벽 위에 포탑을 겹쳐 지을 수 있다", "flags": ["wall_turret"]},
	"quick_hands": {"name": "빠른 손", "tag": "repair", "rarity": "common", "desc": "수리 속도 +30%", "mods": {"repair": 0.3}},
	"emergency": {"name": "응급 보강", "tag": "repair", "rarity": "common", "desc": "HP 25% 이하 건물은 수리 속도 2배", "flags": ["emergency"]},
	"drone": {"name": "수리 드론", "tag": "repair", "rarity": "rare", "desc": "가장 약한 건물을 자동 수리하는 드론 1기", "flags": ["drone"]},
	"undying": {"name": "불굴", "tag": "repair", "rarity": "legendary", "desc": "라운드당 1회, 부서진 벽 1개를 HP 50%로 즉시 복구", "flags": ["undying"]},
	"vault": {"name": "공동 금고", "tag": "coop", "rarity": "common", "desc": "내가 보낸 골드는 수수료 없이 +10% 도착", "flags": ["vault"]},
	"expedition": {"name": "원정 건축", "tag": "coop", "rarity": "common", "desc": "팀원 입구 건설 비용 +50% 페널티 제거", "flags": ["expedition"]},
	"barrage": {"name": "지원 포격", "tag": "coop", "rarity": "rare", "desc": "30초마다 적이 가장 많은 곳에 범위 피해 200", "flags": ["barrage"]},
	"together": {"name": "함께 버티기", "tag": "coop", "rarity": "legendary", "desc": "내 입구가 안 뚫린 라운드마다 팀 전원 골드 +20", "flags": ["together"]},
}

## 카드 효과 수치
const THORNS_DAMAGE := 5.0
const WALL_REGEN_RATIO := 0.01
const DEBRIS_DAMAGE := 150.0
const DEBRIS_RADIUS := 2.0 * CELL_SIZE
const PIERCE_RADIUS := 1.5 * CELL_SIZE
const FROST_SLOW := 0.3
const FROST_SEC := 2.0
const EMERGENCY_HP_RATIO := 0.25
const UNDYING_HP_RATIO := 0.5
const VAULT_BONUS := 0.1
const BARRAGE_EVERY := 30.0
const BARRAGE_DAMAGE := 200.0
const BARRAGE_RADIUS := 2.0 * CELL_SIZE
const TOGETHER_GOLD := 20
const DRONE := {"speed": 90.0, "repair_per_sec": 15.0, "radius": 6.0, "repair_range": 1.2 * CELL_SIZE}

# ---------------------------------------------------------------- 일꾼
const WORKER := {
	"name": "일꾼", "radius": 14.0, "speed": 110.0,
	"mass": 4.0,                         # 러너(1)는 막고 탱커(6)·보스에게는 밀린다
	"repair_per_sec": 20.0,              # 수리는 무료
	"repair_range": 1.5 * CELL_SIZE,     # 건물 중심까지 이 거리 안이면 수리
	# 피격: 앞을 막은 일꾼을 적이 때린다 (건물 피해 그대로). 통나무를 들고 있으면 통나무가 대신 맞는다.
	"hp": 100.0,
	"stun_sec": 4.0,                     # HP 0 → 기절: 통나무를 놓치고, 못 움직이고, 적이 몸을 지나간다
	"regen_delay": 3.0,                  # 마지막으로 맞은 뒤 이 시간이 지나면
	"regen_per_sec": 10.0,               # 초당 이만큼 HP가 찬다 (기절에서 깨면 가득)
}
const WORKERS_PER_PLAYER := 1
const BUILD_REACH := 4.0 * CELL_SIZE   # 3인칭 조작: 캐릭터에서 이 거리 안의 칸에만 건설·수리 조준
## 몸 충돌: 적의 충돌 반지름 상한. 거인처럼 큰 적도 한 칸 통로를 지나갈 수 있게 한다 (모습은 원래 크기)
const MAX_BODY_RADIUS := 14.0
## 몸 충돌 레이어
const LAYER_TERRAIN := 1   # 바위, 벽·포탑
const LAYER_WORKER := 2
const LAYER_ENEMY := 4
const LAYER_PROP := 8      # 통나무 등 들 수 있는 물건

# ---------------------------------------------------------------- 통나무 (들 수 있는 물건)
## 일꾼이 E 로 들어 앞에 가로로 들고 다니며 적을 밀어낸다.
## 손(가운데)으로 미는 힘은 일꾼에게 그대로 전해지고, 각도는 HOLD_TORQUE 까지만 붙잡는다.
## 그래서 끝을 밀리면(힘 × 거리 = 회전력이 커서) 통나무가 돌아가며 더 쉽게 밀린다.
## 적은 앞을 막은 통나무에 닿으면 바로 때린다 (HP). 들고 있는 통나무도 맞는다.
## 부서지면 다음 준비 단계에 처음 자리로 돌아온다.
const LOG := {
	"length": 3.0 * CELL_SIZE, "thickness": 16.0, "mass": 3.0,
	"grip_force": 6000.0,      # 손이 통나무를 붙잡는 최대 힘 (= 일꾼 무게 4 × 가속도 1500)
	"hold_torque": 30000.0,    # 각도를 붙잡는 최대 회전력. 러너(힘 1500)가 끝(48px)을 밀면 72000 → 돌아간다
	"hold_dist": 30.0,         # 일꾼 중심에서 통나무 중심까지 (앞쪽)
	"grab_dist": 1.5 * CELL_SIZE,   # 이 거리 안의 통나무를 들 수 있다
	"slip_dist": 1.0 * CELL_SIZE,   # 손에서 이만큼 밀려나면 놓친다
	"ground_damp": 8.0,        # 바닥에 놓인 통나무의 마찰 (클수록 잘 안 밀림)
	"hp": 50.0,                # 벽(400)보다 훨씬 약하다. 적은 앞을 막은 통나무에 닿으면 바로 때린다
	"carry_speed_mult": 0.75,  # 들고 있으면 일꾼 이동 속도 × 이 값
	"carry_turn_speed": 4.0,   # 들고 있을 때 몸을 돌리는 속도 (rad/s). 시점을 확 돌려도 통나무는 천천히 따라 돈다
}
# ---------------------------------------------------------------- 사다리 (사다리병이 들고 와서 세움)
## 사다리병은 막힌 벽 앞(바깥 칸)에서 ladder_setup_sec 동안 사다리를 세운다. 다 세우면 모든 적이
## 그 벽을 부수지 않고 넘어온다 (경로에서 그 벽 칸 비용이 BUILDING_PATH_WEIGHT → path_weight).
## 막는 법: 세우기 전에 사다리병 처치 / 일꾼이 E 로 넘어뜨리기 (안·밖 모두) /
##          포탑이 쏴서 부수기 (포탑은 사다리를 먼저 쏜다) / 든 통나무로 사다리 끝을 밀기
const LADDER := {
	"hp": 60.0,
	"path_weight": 4.0,        # 사다리가 걸린 벽 칸을 지나가는 비용 (빈 칸 1, 벽 40)
	"climb_speed_mult": 0.5,   # 오르내릴 때 이동 속도 배율
	"fall_damage": 15.0,       # 오르다(바깥쪽 절반) 사다리가 넘어가면 바깥으로 떨어지며 받는 피해
	"knock_reach": 1.5 * CELL_SIZE,   # 일꾼이 이 거리 안에서 E (사다리 발 또는 벽 중심까지)
}

## 게임 시작 때 놓이는 통나무: [중심 칸 좌표(소수), 각도(라디안)]
const LOG_SPAWNS := [
	[Vector2(16.0, 11.5), 0.0],
	[Vector2(21.5, 11.5), 0.0],
	[Vector2(18.5, 7.6), 0.0],
]

# ---------------------------------------------------------------- 협동
const SUPPORT_BUILD_COST_MULT := 1.5   # 팀원 구역에 지으면 비용 +50%
const TRANSFER_FEE := 0.2              # 골드 전송 수수료 20% (받는 쪽은 80%)
const TRANSFER_AMOUNT := 50            # 전송 버튼 1회 금액
const DANGER_HP_RATIO := 0.3           # 공격받는 벽이 이 비율 아래면 "위험"
const ATTACKED_WINDOW_SEC := 2.0       # 마지막 피격 후 이 시간 동안 "공격받는 중"
const ALERT_COOLDOWN_SEC := 6.0        # 같은 입구 위험 알림 최소 간격

const PLAYER_COLORS := [
	Color(0.3, 0.6, 1.0),
	Color(1.0, 0.4, 0.4),
	Color(0.4, 0.9, 0.5),
	Color(0.8, 0.5, 1.0),
]

# ---------------------------------------------------------------- 맵
## '#' 바위  '.' 바닥(건설 가능)  'S' 적 스폰(= 입구 하나)  'C' 코어  'E' 입구 칸(바닥, 안팎 경계)
## 지금은 입구 하나(북쪽, 폭 7칸)만 쓴다. 통로는 9칸 폭이다.
## 입구 4개로 되돌리려면 MAP = MAP_FOUR_ENTRANCES 로 바꾼다.
const MAP := MAP_ONE_ENTRANCE

const MAP_ONE_ENTRANCE := [
	"######################################",
	"##############....S....###############",
	"##############.........###############",
	"##############.........###############",
	"##############.........###############",
	"##############.........###############",
	"###############EEEEEEE################",
	"##############..........##############",
	"##############..........##############",
	"##############....CC....##############",
	"##############....CC....##############",
	"##############..........##############",
	"##############..........##############",
	"######################################",
	"######################################",
	"######################################",
	"######################################",
	"######################################",
	"######################################",
	"######################################",
]


## 한국어 조사 선택: 받침이 있으면 a("이"), 없으면 b("가")
static func josa(word: String, a: String, b: String) -> String:
	if word.is_empty():
		return word + b
	var code := word.unicode_at(word.length() - 1)
	var has_batchim := code >= 0xAC00 and code <= 0xD7A3 and (code - 0xAC00) % 28 != 0
	return word + (a if has_batchim else b)

## 원래 맵: 동서남북 통로 4개 (서로 막혀 있어서, 적은 자기 입구를 뚫어야 코어에 간다)
const MAP_FOUR_ENTRANCES := [
	"######################################",
	"################..S..#################",
	"################.....#################",
	"################.....#################",
	"################.....#################",
	"################.....#################",
	"#################EEE##################",
	"#............#..........#............#",
	"#............E..........E............#",
	"#S...........E....CC....E...........S#",
	"#............E....CC....E............#",
	"#............#..........#............#",
	"##############..........##############",
	"#################EEE##################",
	"################.....#################",
	"################.....#################",
	"################.....#################",
	"################.....#################",
	"################..S..#################",
	"######################################",
]
