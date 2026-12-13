// Powersoft — MLBB utility dylib (clean-room rebuild, v1)
// Feature surface: collection/showcase wall + collector badge + rank/title spoof,
// account readout, auto-buy/auto-swap assist, local license gate, UIKit menu.
//
// Build: clang++ -arch arm64 -std=c++17 -fobjc-arc -dynamiclib ... (see Makefile)
// Injected into the MLBB process. Gallery code runs in the game's own Lua VM; the
// lua_State is captured by hooking lua_pcall once with Dobby.

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <pthread.h>
#include <cmath>
#include <cstdio>
#include <cstdarg>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

#include "gallery_lua.h"
#include "brand.h"

extern "C" int DobbyHook(void* address, void* replace, void** origin);

static void nl_log(const char* fmt, ...) {
    char b[512]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof(b), fmt, ap); va_end(ap);
    NSLog(@"[Powersoft] %s", b);
}

// ------------------------------------------------------------------ Lua API
typedef void LState;
struct LuaApi {
    LState* (*L_newstate)();
    int   (*L_loadstring)(LState*, const char*);
    int   (*L_loadbuffer)(LState*, const char*, size_t, const char*);
    int   (*L_pcall)(LState*, int, int, int);
    void  (*L_settop)(LState*, int);
    int   (*L_gettop)(LState*);
    void  (*L_pushboolean)(LState*, int);
    void  (*L_pushinteger)(LState*, long long);
    void  (*L_pushnumber)(LState*, double);
    void  (*L_pushstring)(LState*, const char*);
    void  (*L_pushnil)(LState*);
    int   (*L_type)(LState*, int);
    const char* (*L_tolstring)(LState*, int, size_t*);
    void  (*L_createtable)(LState*, int, int);
    void  (*L_setfield)(LState*, int, const char*);
    void  (*L_setglobal)(LState*, const char*);
    void  (*L_getglobal)(LState*, const char*);
    int   (*L_isboolean)(LState*, int);
    int   (*L_tointegerx)(LState*, int, int*);
    bool ok = false;
    void load() {
        #define NL_DL(f,n) f = (decltype(f))dlsym(RTLD_DEFAULT, n)
        NL_DL(L_newstate,"luaL_newstate");
        NL_DL(L_loadstring,"luaL_loadstring");
        NL_DL(L_loadbuffer,"luaL_loadbuffer");
        NL_DL(L_pcall,"lua_pcall");
        NL_DL(L_settop,"lua_settop");
        NL_DL(L_gettop,"lua_gettop");
        NL_DL(L_pushboolean,"lua_pushboolean");
        NL_DL(L_pushinteger,"lua_pushinteger");
        NL_DL(L_pushnumber,"lua_pushnumber");
        NL_DL(L_pushstring,"lua_pushstring");
        NL_DL(L_pushnil,"lua_pushnil");
        NL_DL(L_type,"lua_type");
        NL_DL(L_tolstring,"lua_tolstring");
        NL_DL(L_createtable,"lua_createtable");
        NL_DL(L_setfield,"lua_setfield");
        NL_DL(L_setglobal,"lua_setglobal");
        NL_DL(L_getglobal,"lua_getglobal");
        NL_DL(L_isboolean,"lua_isboolean");
        NL_DL(L_tointegerx,"lua_tointegerx");
        #undef NL_DL
        ok = L_loadstring && L_pcall && L_settop && L_gettop && L_tolstring &&
             L_setfield && L_setglobal && L_createtable && L_pushstring;
    }
};
static LuaApi LUA;
static LState* g_L = nullptr;          // captured game lua_State
static pthread_mutex_t g_luaLock = PTHREAD_MUTEX_INITIALIZER;

typedef int (*lua_pcall_fn)(LState*, int, int, int);
static lua_pcall_fn g_orig_pcall = nullptr;
static int nl_pcall_hook(LState* L, int nargs, int nres, int err) {
    if (!g_L && L) g_L = L;
    return g_orig_pcall ? g_orig_pcall(L, nargs, nres, err) : -1;
}

typedef int (*lua_loadbuffer_fn)(LState*, const char*, size_t, const char*);
static lua_loadbuffer_fn g_orig_lb = nullptr;
static int nl_loadbuffer_hook(LState* L, const char* b, size_t n, const char* name) {
    if (!g_L && L) g_L = L;
    return g_orig_lb ? g_orig_lb(L, b, n, name) : -1;
}

typedef int (*lua_loadstring_fn)(LState*, const char*);
static lua_loadstring_fn g_orig_ls = nullptr;
static int nl_loadstring_hook(LState* L, const char* s) {
    if (!g_L && L) g_L = L;
    return g_orig_ls ? g_orig_ls(L, s) : -1;
}

// Capture lua_State by hooking the first Lua entry point that actually exports a
// symbol. All three share the plain C signature we forward unchanged, so a hook
// here can never corrupt a call. Dobby is the hard dependency.
static void nl_install_lua_hook() {
    if (g_orig_pcall || g_orig_lb || g_orig_ls || g_L) return;
    void* a;
    if ((a = dlsym(RTLD_DEFAULT, "lua_pcall")) && DobbyHook(a, (void*)nl_pcall_hook, (void**)&g_orig_pcall) == 0) {
        nl_log("lua_pcall hooked @%p", a); return;
    }
    if ((a = dlsym(RTLD_DEFAULT, "luaL_loadbuffer")) && DobbyHook(a, (void*)nl_loadbuffer_hook, (void**)&g_orig_lb) == 0) {
        nl_log("luaL_loadbuffer hooked @%p", a); return;
    }
    if ((a = dlsym(RTLD_DEFAULT, "luaL_loadstring")) && DobbyHook(a, (void*)nl_loadstring_hook, (void**)&g_orig_ls) == 0) {
        nl_log("luaL_loadstring hooked @%p", a); return;
    }
    nl_log("no Lua entry point exported; state capture pending");
}

// ------------------------------------------------------------------ config
struct NLConfig {
    bool  gallery = false;
    int   col = 0;        // collector level (0=off, 1..36)
    int   rank = 0;
    int   title = 0;
    std::string sig = "1";
    bool  autoswap = false;
    bool  wintercrown = false;
    bool  retri = false;      // auto retribution
    bool  purify = false;     // auto purify
    bool  combo = false;      // hero combo
    std::string items = "1001,1002,1003";
    std::string license;
    bool  licenseOk = false;
    bool  hidden = false;
    float opacity = 1.0f;
};
static NLConfig CFG;

static NSString* K(NSString* s) { return [@BRAND_PREFIX stringByAppendingString:s]; }
static void nl_load_config() {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    CFG.gallery     = [d boolForKey:K(@"gallery")];
    CFG.col         = (int)[d integerForKey:K(@"col")];
    CFG.rank        = (int)[d integerForKey:K(@"rank")];
    CFG.title       = (int)[d integerForKey:K(@"title")];
    NSString* sg    = [d stringForKey:K(@"sig")];
    CFG.sig         = sg ? sg.UTF8String : "1";
    CFG.autoswap    = [d boolForKey:K(@"autoswap")];
    CFG.wintercrown = [d boolForKey:K(@"wintercrown")];
    CFG.retri       = [d boolForKey:K(@"retri")];
    CFG.purify      = [d boolForKey:K(@"purify")];
    CFG.combo       = [d boolForKey:K(@"combo")];
    NSString* it    = [d stringForKey:K(@"items")];
    if (it) CFG.items = it.UTF8String;
    NSString* lic   = [d stringForKey:K(@"license")];
    CFG.license     = lic ? lic.UTF8String : "";
    CFG.licenseOk   = [d boolForKey:K(@"license_ok")];
    CFG.hidden      = [d boolForKey:K(@"hidden")];
    CFG.opacity     = [d objectForKey:K(@"opacity")] ? [d floatForKey:K(@"opacity")] : 1.0f;
}
static void nl_save_bool(NSString* key, bool v) {
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:K(key)];
}
static void nl_save_int(NSString* key, long v) {
    [[NSUserDefaults standardUserDefaults] setInteger:v forKey:K(key)];
}
static void nl_save_str(NSString* key, NSString* v) {
    [[NSUserDefaults standardUserDefaults] setObject:v forKey:K(key)];
}

// ------------------------------------------------------------------ exec
static void nl_push_cfg(LState* L) {
    LUA.L_createtable(L, 0, 6);
    LUA.L_pushboolean(L, CFG.gallery); LUA.L_setfield(L, -2, "on");
    LUA.L_pushinteger(L, CFG.col);     LUA.L_setfield(L, -2, "col");
    LUA.L_pushinteger(L, CFG.rank);    LUA.L_setfield(L, -2, "rank");
    LUA.L_pushinteger(L, CFG.title);   LUA.L_setfield(L, -2, "title");
    LUA.L_pushstring(L, CFG.sig.c_str()); LUA.L_setfield(L, -2, "sig");
    LUA.L_pushboolean(L, CFG.autoswap);   LUA.L_setfield(L, -2, "autoswap");
    LUA.L_pushboolean(L, CFG.wintercrown);LUA.L_setfield(L, -2, "wintercrown");
    LUA.L_pushstring(L, CFG.items.c_str()); LUA.L_setfield(L, -2, "items");
    LUA.L_pushboolean(L, CFG.retri);   LUA.L_setfield(L, -2, "retri");
    LUA.L_pushboolean(L, CFG.purify);  LUA.L_setfield(L, -2, "purify");
    LUA.L_pushboolean(L, CFG.combo);   LUA.L_setfield(L, -2, "combo");
    LUA.L_setglobal(L, "CFG");
}

static std::string nl_exec(const char* code, const char* chunkname) {
    if (!LUA.ok || !g_L) return "";
    pthread_mutex_lock(&g_luaLock);
    LState* L = g_L;
    int top = LUA.L_gettop(L);
    std::string out;
    nl_push_cfg(L);
    int rc;
    if (LUA.L_loadbuffer) rc = LUA.L_loadbuffer(L, code, strlen(code), chunkname ? chunkname : "=nl");
    else rc = LUA.L_loadstring(L, code);
    if (rc == 0) {
        rc = LUA.L_pcall(L, 0, 1, 0);
        if (rc == 0) {
            size_t n = 0;
            const char* s = LUA.L_tolstring(L, -1, &n);
            if (s && n) out.assign(s, n);
        } else {
            const char* e = LUA.L_tolstring(L, -1, nullptr);
            nl_log("lua error: %s", e ? e : "?");
        }
    } else {
        const char* e = LUA.L_tolstring(L, -1, nullptr);
        nl_log("lua load error: %s", e ? e : "?");
    }
    LUA.L_settop(L, top);
    pthread_mutex_unlock(&g_luaLock);
    return out;
}

// Run the gallery module (collection wall / badge / rank / title). The module is
// idempotent: it stashes its own wrappers in __nl_sp and, when CFG.on is false,
// restores the originals. So it is always safe to call, including to unwind.
static std::string nl_run_gallery() {
    return nl_exec(kGalleryLua, "=gallery");
}

// ------------------------------------------------------------------ account
struct NLAccount { std::string uid, name, rank, level, country; bool ok=false; };
static NLAccount g_acct;

static void nl_refresh_account() {
    const char* code =
        "local BIM = rawget(_G,'BasicInfoManager')\n"
        "local bd = BIM and rawget(BIM,'m_SelfData') and rawget(rawget(BIM,'m_SelfData'),'BaseData')\n"
        "if type(bd) ~= 'table' then return '' end\n"
        "local function s(v) if v==nil then return '' end return tostring(v) end\n"
        "return table.concat({s(rawget(bd,'ulUid')),s(rawget(bd,'szName') or rawget(bd,'szRoleName')),\n"
        "  s(rawget(bd,'uiRankLevel')),s(rawget(bd,'uiLevel')),s(rawget(bd,'szCountry') or rawget(bd,'szRegion'))},'|')\n";
    std::string r = nl_exec(code, "=acct");
    NLAccount a;
    if (!r.empty()) {
        std::vector<std::string> f; size_t p=0, q;
        while ((q = r.find('|', p)) != std::string::npos) { f.push_back(r.substr(p,q-p)); p=q+1; }
        f.push_back(r.substr(p));
        if (f.size() >= 4) { a.uid=f[0]; a.name=f[1]; a.rank=f[2]; a.level=f[3];
                             if (f.size()>4) a.country=f[4]; a.ok=true; }
    }
    g_acct = a;
}

// ------------------------------------------------------------------ autoswap
// Best-effort battle assist in the game's own Lua. Finds the battle item table at
// runtime (FILL below is the only version-specific binding) and drives a simple
// priority buy + Winter Crown passive. Everything is wrapped so a missing table
// is a clean no-op, never an error spam.
static const char* kAutoSwapLua = R"ASLUA(
local S = rawget(_G, "__nl_as")
if type(S) ~= "table" then
  S = {owns = {}, crownAt = 0}
  rawset(_G, "__nl_as", S)
end
S.cfg = CFG
if not (CFG and CFG.autoswap) then return "off" end
-- FILL: battle item module path for this build. Default MLBB battle bridge name;
-- if it is absent the assist simply does nothing.
local battle = rawget(package.loaded, "mlf/modules/Battle/Battle_Bridge")
if type(battle) ~= "table" then return "no-battle" end
local buy   = rawget(battle, "BuyItem")   or rawget(battle, "ReqBuyItem")
local sell  = rawget(battle, "SellItem")
local use   = rawget(battle, "UpdateSwitchEquip") or rawget(battle, "UseEquip")
if type(buy) ~= "function" then return "no-buy" end

-- priority order: buy the first item in the list we do not already own
local want = {}
for id in string.gmatch(CFG.items or "", "%d+") do want[#want + 1] = tonumber(id) end
for i = 1, #want do
  local id = want[i]
  if not S.owns[id] then
    local ok, r = pcall(buy, id)
    if ok and (r == nil or r == true or r == 0 or r == "ok") then
      S.owns[id] = true
      break
    end
  end
end

-- Winter Crown passive: fire UpdateSwitchEquip on the equipment slot when the
-- crown's cooldown gate has elapsed. Slot index is a FILL too if the build
-- numbers equipment differently; the pcall keeps a miss a clean no-op.
if CFG.wintercrown and type(use) == "function" then
  local now = os.time()
  if now - (S.crownAt or 0) >= 2 then
    S.crownAt = now
    pcall(use, S.crownSlot or 1)
  end
end
return "as"
)ASLUA";

static std::string nl_run_autoswap() { return nl_exec(kAutoSwapLua, "=autoswap"); }

// ---------------------------------------------------------------- battle assist
// The crack drives Retribution / Purify / hero combo through the game's own Lua
// battle module, the same way it drives Winter Crown. Method names differ per
// build, so each action tries a candidate list and calls the first function that
// exists, pcall-guarded. Whatever hits is recorded in __nl_bt.hits and reported,
// so the real names land in the log instead of being guessed forever.
static const char* kBattleLua = R"BTLUA(
local S = rawget(_G, "__nl_bt")
if type(S) ~= "table" then
  S = {hits = {}, last = 0, mod = nil}
  rawset(_G, "__nl_bt", S)
end
S.cfg = CFG
if not CFG or not (CFG.retri or CFG.purify or CFG.combo) then return "off" end

local function findbattle()
  for k, v in next, package.loaded do
    if type(k) == "string" and type(v) == "table" then
      local l = k:lower()
      if l:find("battle") and (l:find("bridge") or l:find("ops") or l:find("manager") or l:find("logic")) then
        return k, v
      end
    end
  end
  return nil
end
local name, m = findbattle()
if not m then return "no-battle" end
S.mod = name

local function cast(names, ...)
  for i = 1, #names do
    local f = rawget(m, names[i])
    if type(f) == "function" then
      local ok, r = pcall(f, ...)
      if ok then
        S.hits[names[i]] = (S.hits[names[i]] or 0) + 1
        S.lastHit = names[i]
        return true, names[i]
      end
    end
  end
  return false, nil
end

local out = {}
if CFG.retri then
  local ok, n = cast({"UseRetribution", "CastRetribution", "ReqUseRetribution",
                      "UseBattleSpell", "CastBattleSpell", "UseSpell"}, 2)
  if ok then out[#out+1] = "retri:" .. n end
end
if CFG.purify then
  local ok, n = cast({"UsePurify", "CastPurify", "UseSkillPurify", "UseSpell"}, 3)
  if ok then out[#out+1] = "purify:" .. n end
end
if CFG.combo then
  -- skill order 2 -> 1 -> 3, gated so it does not spam one frame
  local now = os.time()
  if now - (S.last or 0) >= 1 then
    S.last = now
    local slot = (S.slot or 0) % 3 + 1
    local order = ({2, 1, 3})[slot]
    local ok, n = cast({"UseSkill", "CastSkill", "ReqUseSkill", "UseHeroSkill"}, order)
    if ok then
      S.slot = slot
      out[#out+1] = "combo" .. order .. ":" .. n
    end
  end
end
if #out == 0 then return "idle" end
return table.concat(out, ",")
)BTLUA";

static std::string nl_run_battle() { return nl_exec(kBattleLua, "=battle"); }

// One-shot dump of the battle module's own method names, so the candidate lists
// above can be replaced with the real ones after one match.
static bool g_probedBattleMod = false;
static void nl_probe_battle_mod() {
    const char* code =
        "local function findbattle()\n"
        "  for k, v in next, package.loaded do\n"
        "    if type(k) == 'string' and type(v) == 'table' then\n"
        "      local l = k:lower()\n"
        "      if l:find('battle') and (l:find('bridge') or l:find('ops') or l:find('manager') or l:find('logic')) then return k, v end\n"
        "    end\n"
        "  end\n"
        "end\n"
        "local n, m = findbattle()\n"
        "if not m then return 'no-battle' end\n"
        "local out = {n}\n"
        "for k, v in next, m do\n"
        "  if type(v) == 'function' and type(k) == 'string' then out[#out+1] = k end\n"
        "end\n"
        "table.sort(out)\n"
        "return table.concat(out, '\\n')\n";
    std::string r = nl_exec(code, "=battleprobe");
    if (r.empty()) { nl_log("battle probe: nothing"); return; }
    std::string path = std::string(NSTemporaryDirectory().UTF8String) + "battle_probe.txt";
    if (FILE* f = fopen(path.c_str(), "w")) { fwrite(r.data(), 1, r.size(), f); fclose(f); }
    nl_log("battle probe -> %s", path.c_str());
    size_t s = 0;
    for (int i = 0; i < 20 && s < r.size(); ++i) {
        size_t e = r.find('\n', s);
        std::string line = r.substr(s, e == std::string::npos ? std::string::npos : e - s);
        nl_log("bm: %s", line.c_str());
        if (e == std::string::npos) break;
        s = e + 1;
    }
}

// One-shot diagnostic: when auto-swap is enabled but the battle table is missing,
// list every package.loaded key that looks battle/item related. This is how the
// FILL above gets closed from a live session instead of guessed. Output goes to
// NSLog and to <tmp>/powersoft_probe.txt (pull it with Filza on-device).
static bool g_probedBattle = false;

static void nl_probe_battle_once() {
    const char* code =
        "local out = {}\n"
        "if type(package) ~= 'table' or type(package.loaded) ~= 'table' then return 'no-package' end\n"
        "for k, v in next, package.loaded do\n"
        "  if type(k) == 'string' then\n"
        "    local l = k:lower()\n"
        "    if l:find('battle') or l:find('buy') or l:find('item') or l:find('equip') then\n"
        "      out[#out+1] = k .. '  =>  ' .. type(v)\n"
        "    end\n"
        "  end\n"
        "end\n"
        "table.sort(out)\n"
        "return table.concat(out, '\\n')\n";
    std::string r = nl_exec(code, "=probe");
    if (r.empty()) { nl_log("probe: no battle/item module matched package.loaded"); return; }

    std::string path = std::string(NSTemporaryDirectory().UTF8String) + "powersoft_probe.txt";
    if (FILE* f = fopen(path.c_str(), "w")) { fwrite(r.data(), 1, r.size(), f); fclose(f); }
    nl_log("probe: %zu bytes -> %s", r.size(), path.c_str());

    // first 15 candidates straight to the log, so a syslog tail is enough
    size_t start = 0;
    for (int i = 0; i < 15 && start < r.size(); ++i) {
        size_t e = r.find('\n', start);
        std::string line = r.substr(start, e == std::string::npos ? std::string::npos : e - start);
        nl_log("cand: %s", line.c_str());
        if (e == std::string::npos) break;
        start = e + 1;
    }
}

// ------------------------------------------------------------------ menu
static UIColor* nl_col(uint32_t h) {
    return [UIColor colorWithRed:((h>>16)&255)/255.0 green:((h>>8)&255)/255.0 blue:(h&255)/255.0 alpha:1];
}

// Brand mark: decode the embedded PNG once. Nil when the brand block leaves it
// empty, in which case the badge draws the first letter of BRAND_NAME instead.
static UIImage* nl_brand_icon() {
    static UIImage* img = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!kBrandIconPngB64 || !*kBrandIconPngB64) return;
        NSString* b64 = [NSString stringWithUTF8String:kBrandIconPngB64];
        if (b64.length == 0) return;
        NSData* d = [[NSData alloc] initWithBase64EncodedString:b64
                                                        options:NSDataBase64DecodingIgnoreUnknownCharacters];
        if (d) img = [UIImage imageWithData:d];
    });
    return img;
}

static NSString* nl_brand_monogram() {
    NSString* n = @BRAND_NAME;
    return n.length ? [[n substringToIndex:1] uppercaseString] : @"M";
}

// ================================================================ menu
// NeverLose-style shell: title bar, left icon rail, per-section content with a
// header card, tab strip, Off/On pills, checkboxes and sliders. Laid out in a
// 560x400 design space and scaled to the device, so one layout fits phone and
// tablet. Everything that has a backend is wired; panes without one say so.
static NSArray<NSString*>* gPrefKeys(void) {
    static NSArray* a;
    static dispatch_once_t o;
    dispatch_once(&o, ^{
        a = @[@"TIFFANY_esp_enable", @"TIFFANY_esp_box", @"TIFFANY_esp_name",
              @"TIFFANY_esp_health", @"TIFFANY_esp_distance", @"TIFFANY_esp_lines",
              @"TIFFANY_aim_enable", @"TIFFANY_drone_enable"];
    });
    return a;
}
static BOOL pref_b(NSString* k) { return [[NSUserDefaults standardUserDefaults] boolForKey:k]; }
static void pref_set(NSString* k, BOOL v) { [[NSUserDefaults standardUserDefaults] setBool:v forKey:k]; }

#define UI_W 560.f
#define UI_H 400.f
#define NAV_W 72.f

@interface NLMenu : NSObject
+ (instancetype)shared;
@property (nonatomic,strong) UIWindow* win;
@property (nonatomic,strong) UIView* root;
@property (nonatomic,strong) UIView* panel;
@property (nonatomic,strong) UIButton* fab;
@property (nonatomic,strong) UILabel* status;
@property (nonatomic,strong) UILabel* fps;
@property (nonatomic,strong) UILabel* acct;
@property (nonatomic,strong) UITextField* lic;
@property (nonatomic,strong) UILabel* licStatus;
@property (nonatomic,strong) UIScrollView* content;
@property (nonatomic,strong) NSMutableArray* navItems;
@property (nonatomic,assign) NSInteger section;
@property (nonatomic,assign) BOOL open;
@end

@interface PSWin : UIWindow @end
@implementation PSWin
- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    NLMenu* m = [NLMenu shared];
    if (m.panel && !m.panel.hidden && CGRectContainsPoint(m.panel.frame, point))
        return [super hitTest:point withEvent:event];
    if (m.fab && !m.fab.hidden && CGRectContainsPoint(m.fab.frame, point))
        return [super hitTest:point withEvent:event];
    return nil;
}
@end

@implementation NLMenu
+ (instancetype)shared { static NLMenu* m; static dispatch_once_t o; dispatch_once(&o, ^{ m=[[NLMenu alloc] init]; }); return m; }

- (UIWindowScene*)scene {
    for (UIScene* s in [UIApplication sharedApplication].connectedScenes)
        if ([s isKindOfClass:[UIWindowScene class]] && s.activationState == UISceneActivationStateForegroundActive)
            return (UIWindowScene*)s;
    return nil;
}

- (void)toast:(NSString*)t {    self.status.text = t;
    [UIView animateWithDuration:0.12 animations:^{ self.status.alpha = 1; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.3 animations:^{ self.status.alpha = 0; }];
    });
}

- (void)updateFps:(double)v {
    if (!self.fps) return;
    self.fps.hidden = !pref_b(@"nl_fps");
    if (!self.fps.hidden) self.fps.text = [NSString stringWithFormat:@"%.0f FPS", v];
}

- (void)threeFinger:(UITapGestureRecognizer*)g {
    if (pref_b(@"nl_three")) [self toggleOpen];
}

// ---------------------------------------------------------------- primitives
- (UILabel*)lab:(NSString*)t x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w h:(CGFloat)h s:(CGFloat)s c:(uint32_t)c b:(BOOL)b {
    UILabel* l = [[UILabel alloc] initWithFrame:CGRectMake(x, y, w, h)];
    l.text = t; l.textColor = nl_col(c);
    l.font = b ? [UIFont systemFontOfSize:s weight:UIFontWeightBold] : [UIFont systemFontOfSize:s];
    l.backgroundColor = UIColor.clearColor;
    return l;
}

- (UIView*)card:(CGRect)f {
    UIView* v = [[UIView alloc] initWithFrame:f];
    v.backgroundColor = nl_col(0x0B1524);
    v.layer.cornerRadius = 8; v.layer.borderWidth = 1;
    v.layer.borderColor = nl_col(0x22364F).CGColor;
    return v;
}

// header card: "[Section]" + one-line description
- (void)header:(NSString*)title sub:(NSString*)sub y:(CGFloat)y {
    UIView* c = [self card:CGRectMake(0, y, UI_W - NAV_W - 16, 46)];
    [c addSubview:[self lab:title x:14 y:7 w:c.bounds.size.width-28 h:16 s:10 c:0xDCE7F5 b:YES]];
    [c addSubview:[self lab:sub x:14 y:23 w:c.bounds.size.width-28 h:16 s:9 c:0x8FA3BF b:NO]];
    [self.content addSubview:c];
}

// tab strip: text tabs, active gets an accent underline
- (void)tabs:(NSArray*)names index:(NSInteger)idx y:(CGFloat)y tag:(NSInteger)tag {
    CGFloat x = 0;
    for (NSUInteger i = 0; i < names.count; ++i) {
        UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
        CGFloat w = 22 + 7.0 * [(NSString*)names[i] length];
        b.frame = CGRectMake(x, y, w, 24);
        b.tag = 300 + tag * 10 + i;
        [b setTitle:names[i] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
        BOOL on = (NSInteger)i == idx;
        [b setTitleColor:(on ? nl_col(0xE6EFFB) : nl_col(0x6F86A6)) forState:UIControlStateNormal];
        [b addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
        UIView* u = [[UIView alloc] initWithFrame:CGRectMake(6, 23, w - 12, 1.5)];
        u.backgroundColor = nl_col(0x3D7EFF); u.tag = 1; u.hidden = !on;
        [b addSubview:u];
        [self.content addSubview:b];
        x += w + 4;
    }
}

- (void)tabTapped:(UIButton*)b {
    NSInteger local = (b.tag - 300) % 10;
    NSInteger group = (b.tag - 300) / 10;
    NSInteger base = group * 10 + 300;
    for (UIView* v in self.content.subviews)
        if ([v isKindOfClass:[UIButton class]] && v.tag >= base && v.tag < base + 10) {
            BOOL on = (v.tag - 300) % 10 == local;
            [(UIButton*)v setTitleColor:(on ? nl_col(0xE6EFFB) : nl_col(0x6F86A6)) forState:UIControlStateNormal];
            [v viewWithTag:1].hidden = !on;
        }
}

// Off / On pill. tag < 1000 -> index into gPrefKeys(); >=1000 -> CFG flags.
- (UIView*)pill:(BOOL)on y:(CGFloat)y tag:(NSInteger)tag {
    UIView* c = [[UIView alloc] initWithFrame:CGRectMake(UI_W - NAV_W - 16 - 62, y, 62, 22)];
    c.backgroundColor = nl_col(0x0B1524);
    c.layer.cornerRadius = 4; c.layer.borderWidth = 1;
    c.layer.borderColor = nl_col(0x22364F).CGColor;
    NSArray* t = @[@"Off", @"On"];
    for (int i = 0; i < 2; ++i) {
        UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(i * 30, 0, 30, 22);
        b.tag = tag * 2 + i;
        [b setTitle:t[i] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:9 weight:UIFontWeightSemibold];
        [b addTarget:self action:@selector(pillTapped:) forControlEvents:UIControlEventTouchUpInside];
        [c addSubview:b];
    }
    [self paintPill:c on:on];
    return c;
}

- (void)paintPill:(UIView*)c on:(BOOL)on {
    for (UIButton* b in c.subviews) {
        BOOL isOn = ((b.tag % 2) == 1);
        BOOL active = (isOn == on);
        b.backgroundColor = active ? nl_col(0x3D7EFF) : UIColor.clearColor;
        [b setTitleColor:(active ? UIColor.whiteColor : nl_col(0x8FA3BF)) forState:UIControlStateNormal];
    }
}

- (void)pillTapped:(UIButton*)b {
    UIView* c = b.superview;
    NSInteger tag = b.tag / 2;
    BOOL on = (b.tag % 2) == 1;
    [self paintPill:c on:on];
    if (tag < 1000) {
        if (tag < (NSInteger)gPrefKeys().count) pref_set(gPrefKeys()[tag], on);
    } else {
        NSInteger k = tag - 1000;
        if (k == 1) { CFG.gallery = on; nl_save_bool(@"gallery", on); }
        else if (k == 2) { CFG.autoswap = on; nl_save_bool(@"autoswap", on); }
        else if (k == 3) { CFG.wintercrown = on; nl_save_bool(@"wintercrown", on); }
        else if (k == 4) { CFG.retri = on; nl_save_bool(@"retri", on); g_probedBattleMod = false; }
        else if (k == 5) { CFG.purify = on; nl_save_bool(@"purify", on); g_probedBattleMod = false; }
        else if (k == 6) { CFG.combo = on; nl_save_bool(@"combo", on); g_probedBattleMod = false; }
    }
    [self toast:[NSString stringWithFormat:@"%@ %@", on ? @"enabled" : @"disabled", @""]];
}

// labelled row with a control on the right
- (void)row:(NSString*)t y:(CGFloat)y ctrl:(UIView*)ctrl {
    [self.content addSubview:[self lab:t x:10 y:y w:UI_W - NAV_W - 16 - 76 h:22 s:10 c:0xC8D6E8 b:NO]];
    ctrl.frame = CGRectMake(UI_W - NAV_W - 16 - ctrl.frame.size.width, y, ctrl.frame.size.width, ctrl.frame.size.height);
    [self.content addSubview:ctrl];
}

- (void)checkRow:(NSString*)t on:(BOOL)on y:(CGFloat)y tag:(NSInteger)tag {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(8, y, UI_W - NAV_W - 32, 22);
    b.tag = tag;
    UILabel* g = [self lab:(on ? @"◆" : @"◇") x:0 y:0 w:16 h:22 s:11 c:(on ? 0x3D7EFF : 0x5C7292) b:NO];
    g.tag = 41;
    [b addSubview:g];
    [b addSubview:[self lab:t x:18 y:0 w:b.bounds.size.width - 24 h:22 s:10 c:0xC8D6E8 b:NO]];
    [b addTarget:self action:@selector(checkTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self.content addSubview:b];
}

- (void)checkTapped:(UIButton*)b {
    UILabel* g = (UILabel*)[b viewWithTag:41];
    BOOL on = [g.text isEqualToString:@"◇"];      // flip
    g.text = on ? @"◆" : @"◇";
    g.textColor = on ? nl_col(0x3D7EFF) : nl_col(0x5C7292);
    NSInteger tag = b.tag;
    if (tag < 1000) { if (tag < (NSInteger)gPrefKeys().count) pref_set(gPrefKeys()[tag], on); }
    else {
        NSInteger k = tag - 1000;
        if (k == 1) { CFG.gallery = on; nl_save_bool(@"gallery", on); }
        else if (k == 2) { CFG.autoswap = on; nl_save_bool(@"autoswap", on); }
        else if (k == 3) { CFG.wintercrown = on; nl_save_bool(@"wintercrown", on); }
        else if (k == 4) { CFG.retri = on; nl_save_bool(@"retri", on); g_probedBattleMod = false; }
        else if (k == 5) { CFG.purify = on; nl_save_bool(@"purify", on); g_probedBattleMod = false; }
        else if (k == 6) { CFG.combo = on; nl_save_bool(@"combo", on); g_probedBattleMod = false; }
    }
}

- (UISlider*)slider:(NSString*)t value:(float)v min:(float)mn max:(float)mx y:(CGFloat)y tag:(NSInteger)tag {
    [self.content addSubview:[self lab:t x:10 y:y w:140 h:18 s:10 c:0xC8D6E8 b:NO]];
    UISlider* s = [[UISlider alloc] initWithFrame:CGRectMake(10, y + 18, UI_W - NAV_W - 60, 20)];
    s.minimumValue = mn; s.maximumValue = mx; s.value = v;
    s.minimumTrackTintColor = nl_col(0x3D7EFF);
    s.maximumTrackTintColor = nl_col(0x1B2B41);
    s.thumbTintColor = nl_col(0xDCE7F5);
    s.tag = tag;
    [s addTarget:self action:@selector(sliderMoved:) forControlEvents:UIControlEventValueChanged];
    [self.content addSubview:s];
    UILabel* val = [self lab:[NSString stringWithFormat:@"%.1f", v]
                       x:UI_W - NAV_W - 46 y:y w:36 h:18 s:10 c:0xE6EFFB b:YES];
    val.textAlignment = NSTextAlignmentRight; val.tag = 9000 + tag;
    [self.content addSubview:val];
    return s;
}

- (void)sliderMoved:(UISlider*)s {
    UILabel* v = (UILabel*)[self.content viewWithTag:9000 + s.tag];
    v.text = [NSString stringWithFormat:@"%.1f", s.value];
    if (s.tag == 1) { CFG.col = (int)s.value; nl_save_int(@"col", CFG.col); }
    else if (s.tag == 2) { CFG.rank = (int)s.value; nl_save_int(@"rank", CFG.rank); }
    else { nl_save_str([NSString stringWithFormat:@"slider_%ld", (long)s.tag],
                       [NSString stringWithFormat:@"%.2f", s.value]); }
}

- (UIButton*)button:(NSString*)t x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w h:(CGFloat)h sel:(SEL)sel primary:(BOOL)primary {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(x, y, w, h);
    b.backgroundColor = primary ? nl_col(0x2F6BE0) : nl_col(0x132238);
    b.layer.cornerRadius = 5; b.layer.borderWidth = 1;
    b.layer.borderColor = (primary ? nl_col(0x3D7EFF) : nl_col(0x22364F)).CGColor;
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:(primary ? UIColor.whiteColor : nl_col(0xC8D6E8)) forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

// ---------------------------------------------------------------- shell
- (void)build {
    CGFloat sw = [UIScreen mainScreen].bounds.size.width;
    CGFloat sh = [UIScreen mainScreen].bounds.size.height;
    CGFloat k = MIN(1.f, MIN((sw - 16.f) / UI_W, (sh - 16.f) / UI_H));
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, UI_W, UI_H)];
    self.panel.center = CGPointMake(sw / 2, sh / 2);
    self.panel.transform = CGAffineTransformMakeScale(k, k);
    self.panel.backgroundColor = [nl_col(0x081019) colorWithAlphaComponent:0.94];
    self.panel.layer.cornerRadius = 10; self.panel.layer.masksToBounds = YES;
    self.panel.layer.borderWidth = 1; self.panel.layer.borderColor = nl_col(0x24405F).CGColor;
    self.panel.hidden = YES;

    // title bar
    UILabel* title = [self lab:[NSString stringWithFormat:@"%s %s", BRAND_NAME, BRAND_TAG]
                             x:0 y:8 w:UI_W h:20 s:12 c:0xE6EFFB b:YES];
    title.textAlignment = NSTextAlignmentCenter;
    [self.panel addSubview:title];
    UIView* line = [[UIView alloc] initWithFrame:CGRectMake(0, 32, UI_W, 1)];
    line.backgroundColor = nl_col(0x1B2B41);
    [self.panel addSubview:line];

    // left rail
    UIView* rail = [[UIView alloc] initWithFrame:CGRectMake(0, 33, NAV_W, UI_H - 33)];
    rail.backgroundColor = [nl_col(0x0A1522) colorWithAlphaComponent:0.85];
    [self.panel addSubview:rail];
    UIView* rline = [[UIView alloc] initWithFrame:CGRectMake(NAV_W, 33, 1, UI_H - 33)];
    rline.backgroundColor = nl_col(0x1B2B41);
    [self.panel addSubview:rline];

    NSArray* names = @[@"ESP", @"Memory", @"Room", @"Minimap", @"Stream", @"Account", @"Skins", @"Settings"];
    NSArray* syms  = @[@"circle.grid.cross", @"memorychip", @"person.2", @"map", @"dot.radiowaves.left.and.right",
                       @"person.crop.circle", @"paintpalette", @"gearshape"];
    self.navItems = [NSMutableArray array];
    CGFloat ny = 10;
    for (NSUInteger i = 0; i < names.count; ++i) {
        UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(8, ny, NAV_W - 16, 38);
        b.tag = 500 + i;
        b.layer.cornerRadius = 6;
        UIImage* im = nil;
        if (@available(iOS 13.0, *)) im = [UIImage systemImageNamed:syms[i]];
        UIImageView* iv = [[UIImageView alloc] initWithImage:im];
        iv.frame = CGRectMake((NAV_W - 16 - 15) / 2, 4, 15, 15);
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.tintColor = nl_col(0x8FA3BF);
        iv.tag = 2;
        [b addSubview:iv];
        UILabel* l = [self lab:names[i] x:0 y:20 w:NAV_W - 16 h:14 s:8 c:0x8FA3BF b:NO];
        l.textAlignment = NSTextAlignmentCenter; l.tag = 3;
        [b addSubview:l];
        [b addTarget:self action:@selector(navTapped:) forControlEvents:UIControlEventTouchUpInside];
        [rail addSubview:b];
        [self.navItems addObject:b];
        ny += 41;
    }

    // content
    self.content = [[UIScrollView alloc] initWithFrame:CGRectMake(NAV_W + 8, 40, UI_W - NAV_W - 16, UI_H - 66)];
    self.content.showsVerticalScrollIndicator = NO;
    [self.panel addSubview:self.content];

    // status line
    self.status = [self lab:@"" x:NAV_W + 8 y:UI_H - 22 w:UI_W - NAV_W - 40 h:16 s:9 c:0x63D08A b:NO];
    self.status.alpha = 0;
    [self.panel addSubview:self.status];

    // fps counter (Settings toggle drives its visibility)
    self.fps = [self lab:@"-- FPS" x:UI_W - 70 y:8 w:58 h:18 s:9 c:0x63D08A b:YES];
    self.fps.textAlignment = NSTextAlignmentRight;
    self.fps.hidden = !pref_b(@"nl_fps");
    [self.panel addSubview:self.fps];

    self.section = 0;
    [self paintNav];
    [self rebuild];
}

- (void)navTapped:(UIButton*)b {
    self.section = b.tag - 500;
    [self paintNav];
    [self rebuild];
    if (self.section == 5) [self refreshAcct];
}

- (void)paintNav {
    for (UIButton* b in self.navItems) {
        BOOL on = (b.tag - 500) == self.section;
        b.backgroundColor = on ? [nl_col(0x3D7EFF) colorWithAlphaComponent:0.18] : UIColor.clearColor;
        ((UIImageView*)[b viewWithTag:2]).tintColor = on ? nl_col(0x3D7EFF) : nl_col(0x8FA3BF);
        ((UILabel*)[b viewWithTag:3]).textColor = on ? nl_col(0xE6EFFB) : nl_col(0x8FA3BF);
    }
}

- (void)dragPanel:(UIPanGestureRecognizer*)g {
    if (g.state != UIGestureRecognizerStateChanged) return;
    CGPoint d = [g translationInView:self.root];
    self.panel.center = CGPointMake(self.panel.center.x + d.x, self.panel.center.y + d.y);
    [g setTranslation:CGPointZero inView:self.root];
}

// ---------------------------------------------------------------- sections
- (void)rebuild {
    for (UIView* v in [self.content.subviews copy]) [v removeFromSuperview];
    CGFloat W = UI_W - NAV_W - 16;
    CGFloat y = 0;

    switch (self.section) {
        case 0: {   // ESP
            [self header:@"[ESP]" sub:@"Player, monster & alert overlays." y:y]; y += 54;
            [self slider:@"Fov Camera" value:70 min:40 max:120 y:y tag:3]; y += 44;
            [self row:@"Boxes" y:y ctrl:[self pill:pref_b(@"TIFFANY_esp_box") y:y tag:1]]; y += 26;
            [self row:@"Names" y:y ctrl:[self pill:pref_b(@"TIFFANY_esp_name") y:y tag:2]]; y += 26;
            [self row:@"Health" y:y ctrl:[self pill:pref_b(@"TIFFANY_esp_health") y:y tag:3]]; y += 26;
            [self row:@"Distance" y:y ctrl:[self pill:pref_b(@"TIFFANY_esp_distance") y:y tag:4]]; y += 26;
            [self row:@"Snaplines" y:y ctrl:[self pill:pref_b(@"TIFFANY_esp_lines") y:y tag:5]]; y += 30;
            [self row:@"ESP master" y:y ctrl:[self pill:pref_b(@"TIFFANY_esp_enable") y:y tag:0]]; y += 30;
            [self.content addSubview:[self lab:@"Team filter, hero icons and alert rings follow in the next build."
                                            x:10 y:y w:W - 20 h:14 s:8 c:0x5C7292 b:NO]];
            y += 18;
        } break;

        case 1: {   // Memory (battle)
            [self header:@"[Memory]" sub:@"Aimbot, combos, retribution & auto swap." y:y]; y += 54;
            [self tabs:@[@"Aimbot", @"Auto Swap"] index:0 y:y tag:0]; y += 30;
            [self row:@"Aimbot" y:y ctrl:[self pill:pref_b(@"TIFFANY_aim_enable") y:y tag:6]]; y += 26;
            [self row:@"Drone view" y:y ctrl:[self pill:pref_b(@"TIFFANY_drone_enable") y:y tag:7]]; y += 26;
            [self row:@"Auto buy / swap" y:y ctrl:[self pill:CFG.autoswap y:y tag:1002]]; y += 26;
            [self row:@"Winter Crown" y:y ctrl:[self pill:CFG.wintercrown y:y tag:1003]]; y += 26;
            [self checkRow:@"Auto Retribution" on:CFG.retri y:y tag:1004]; y += 22;
            [self checkRow:@"Auto Purify" on:CFG.purify y:y tag:1005]; y += 22;
            [self checkRow:@"Hero combo" on:CFG.combo y:y tag:1006]; y += 24;
            y += 6;
            UITextField* items = [[UITextField alloc] initWithFrame:CGRectMake(8, y, W - 16, 24)];
            items.backgroundColor = nl_col(0x0B1524);
            items.layer.borderWidth = 1; items.layer.borderColor = nl_col(0x22364F).CGColor;
            items.layer.cornerRadius = 4;
            items.textColor = nl_col(0xC8D6E8);
            items.font = [UIFont fontWithName:@"Menlo" size:10] ?: [UIFont systemFontOfSize:10];
            items.text = [NSString stringWithUTF8String:CFG.items.c_str()];
            items.placeholder = @"1001,1002,1003";
            [items addTarget:self action:@selector(itemsChanged:) forControlEvents:UIControlEventEditingDidEnd];
            [self.content addSubview:items];
            y += 30;
        } break;

        case 2: {   // Room
            [self header:@"[Room]" sub:@"Ally & enemy roster for this match." y:y]; y += 54;
            [self tabs:@[@"Allies", @"Enemies", @"Draft"] index:0 y:y tag:0]; y += 30;
            UIView* t = [self card:CGRectMake(0, y, W, 90)];
            NSArray* cols = @[@"Name", @"Status", @"WinRate", @"Rank", @"Hero"];
            CGFloat cx = 8;
            for (NSString* c in cols) {
                [t addSubview:[self lab:c x:cx y:6 w:60 h:14 s:8 c:0x7C92B2 b:YES]];
                cx += 62;
            }
            [t addSubview:[self lab:@"Join a match to populate the roster." x:8 y:34 w:W - 16 h:14 s:9 c:0x5C7292 b:NO]];
            [self.content addSubview:t]; y += 98;
        } break;

        case 3: {   // Minimap
            [self header:@"[Minimap]" sub:@"Custom minimap tracking & overlay." y:y]; y += 54;
            [self row:@"Enabled" y:y ctrl:[self pill:NO y:y tag:1100]]; y += 26;
            [self checkRow:@"Show minimap bounds" on:NO y:y tag:1150]; y += 22;
            [self checkRow:@"Show all creep" on:NO y:y tag:1151]; y += 22;
            [self checkRow:@"Show respawn time" on:NO y:y tag:1152]; y += 22;
            [self slider:@"Icon size" value:36 min:16 max:72 y:y tag:10]; y += 44;
            [self slider:@"HP ring" value:5 min:1 max:12 y:y tag:11]; y += 44;
            [self.content addSubview:[self lab:@"Minimap backend is not wired in this build."
                                            x:10 y:y w:W - 20 h:14 s:8 c:0x5C7292 b:NO]];
            y += 18;
        } break;

        case 4: {   // Stream
            [self header:@"[Stream]" sub:@"Stream live ESP data to another device." y:y]; y += 54;
            [self.content addSubview:[self lab:@"Room: (offline)" x:10 y:y w:W - 20 h:18 s:10 c:0xC8D6E8 b:NO]]; y += 22;
            UIButton* copy = [self button:@"Copy Link" x:8 y:y w:100 h:26 sel:@selector(noop:) primary:NO];
            UIButton* regen = [self button:@"Regenerate" x:114 y:y w:100 h:26 sel:@selector(noop:) primary:NO];
            [self.content addSubview:copy]; [self.content addSubview:regen]; y += 36;
            [self row:@"Start stream" y:y ctrl:[self pill:NO y:y tag:1200]]; y += 32;
            [self.content addSubview:[self lab:@"Relay server is not part of this build."
                                            x:10 y:y w:W - 20 h:14 s:8 c:0x5C7292 b:NO]];
            y += 18;
        } break;

        case 5: {   // Account
            [self header:@"[Account]" sub:@"Back up and restore game accounts." y:y]; y += 54;
            UIView* c = [self card:CGRectMake(0, y, W, 66)];
            c.layer.borderColor = nl_col(0x2E7D5B).CGColor;
            [c addSubview:[self lab:@"Current account" x:10 y:6 w:W - 20 h:16 s:10 c:0x8EE6A8 b:YES]];
            self.acct = [self lab:@"uid —  ·  lv —" x:10 y:24 w:W - 20 h:14 s:9 c:0xC8D6E8 b:NO];
            self.acct.font = [UIFont fontWithName:@"Menlo" size:9] ?: [UIFont systemFontOfSize:9];
            [c addSubview:self.acct];
            [c addSubview:[self lab:@"read from BasicInfoManager" x:10 y:44 w:W - 20 h:12 s:8 c:0x5C7292 b:NO]];
            [self.content addSubview:c]; y += 74;
            [self.content addSubview:[self button:@"Refresh" x:8 y:y w:W - 16 h:28 sel:@selector(refreshAcct) primary:YES]];
            y += 36;
        } break;

        case 6: {   // Skins
            [self header:@"[Skins]" sub:@"Browse and spoof your collection wall." y:y]; y += 54;
            [self row:@"Showcase wall" y:y ctrl:[self pill:CFG.gallery y:y tag:1001]]; y += 30;
            [self slider:@"Collector level" value:CFG.col min:0 max:36 y:y tag:1]; y += 44;
            [self slider:@"Display rank" value:CFG.rank min:0 max:500 y:y tag:2]; y += 46;
            [self.content addSubview:[self button:@"Apply" x:8 y:y w:(W - 20) / 2 h:28 sel:@selector(applyNow) primary:YES]];
            [self.content addSubview:[self button:@"Restore" x:12 + (W - 20) / 2 y:y w:(W - 20) / 2 h:28 sel:@selector(restoreAll) primary:NO]];
            y += 36;
            [self.content addSubview:[self lab:@"Collection wall is the real module; badge and counts follow it."
                                            x:10 y:y w:W - 20 h:14 s:8 c:0x5C7292 b:NO]];
            y += 18;
        } break;

        default: {  // Settings
            [self header:@"[Settings]" sub:@"License, language & app preferences." y:y]; y += 54;
            self.lic = [[UITextField alloc] initWithFrame:CGRectMake(8, y, W - 16, 26)];
            self.lic.backgroundColor = nl_col(0x0B1524);
            self.lic.layer.borderWidth = 1; self.lic.layer.borderColor = nl_col(0x22364F).CGColor;
            self.lic.layer.cornerRadius = 4;
            self.lic.textColor = nl_col(0xC8D6E8); self.lic.tintColor = nl_col(0x3D7EFF);
            self.lic.font = [UIFont fontWithName:@"Menlo" size:10] ?: [UIFont systemFontOfSize:10];
            self.lic.autocapitalizationType = UITextAutocapitalizationTypeNone;
            self.lic.autocorrectionType = UITextAutocorrectionTypeNo;
            self.lic.placeholder = @"license key (8+ chars)";
            if (!CFG.license.empty()) self.lic.text = [NSString stringWithUTF8String:CFG.license.c_str()];
            [self.content addSubview:self.lic]; y += 32;
            [self.content addSubview:[self button:(CFG.licenseOk ? @"Activated" : @"Activate")
                                                x:8 y:y w:W - 16 h:26 sel:@selector(activate) primary:YES]];
            y += 34;
            self.licStatus = [self lab:(CFG.licenseOk ? @"bound to this device" : @"")
                                     x:10 y:y w:W - 20 h:14 s:8 c:0x7C92B2 b:NO];
            [self.content addSubview:self.licStatus]; y += 20;
            [self row:@"Three-finger menu" y:y ctrl:[self pill:NO y:y tag:1300]]; y += 26;
            [self row:@"FPS counter" y:y ctrl:[self pill:pref_b(@"nl_fps") y:y tag:1301]]; y += 30;
            [self.content addSubview:[self lab:@"Local license gate — nothing is sent anywhere."
                                            x:10 y:y w:W - 20 h:14 s:8 c:0x5C7292 b:NO]];
            y += 18;
        } break;
    }

    self.content.contentSize = CGSizeMake(W, y + 8);
}

- (void)noop:(UIButton*)b { [self toast:@"not wired in this build"]; }

- (void)itemsChanged:(UITextField*)f {
    NSString* s = [f.text stringByReplacingOccurrencesOfString:@" " withString:@""];
    if (s.length == 0) return;
    CFG.items = s.UTF8String;
    nl_save_str(@"items", s);
    [self toast:@"item list saved"];
}

// ---------------------------------------------------------------- actions
- (void)applyNow {
    NSString* sig = [NSString stringWithFormat:@"%d.%d.%d.%d", CFG.col, CFG.rank, CFG.title,
                     (int)[[NSDate date] timeIntervalSince1970]];
    CFG.sig = sig.UTF8String;
    nl_save_str(@"sig", sig);
    NSString* r = [NSString stringWithUTF8String:nl_run_gallery().c_str()];
    if (!r || r.length == 0) r = @"applied";
    [self toast:r];
}
- (void)restoreAll {
    CFG.gallery = false; CFG.col = 0; CFG.rank = 0; CFG.title = 0;
    nl_save_bool(@"gallery", false); nl_save_int(@"col", 0); nl_save_int(@"rank", 0); nl_save_int(@"title", 0);
    CFG.sig = [NSString stringWithFormat:@"r%d", (int)[[NSDate date] timeIntervalSince1970]].UTF8String;
    nl_save_str(@"sig", [NSString stringWithUTF8String:CFG.sig.c_str()]);
    nl_run_gallery();
    [self rebuild];
    [self toast:@"restored"];
}
- (void)refreshAcct {
    nl_refresh_account();
    if (g_acct.ok && self.acct) {
        self.acct.text = [NSString stringWithFormat:@"uid %s · lv %s · rank %s",
                          g_acct.uid.c_str(), g_acct.level.c_str(), g_acct.rank.c_str()];
        [self toast:@"account read"];
    } else if (self.acct) {
        self.acct.text = @"not signed in / lua state pending";
    }
}
- (void)activate {
    NSString* k = [self.lic.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (k.length >= 8) {
        CFG.license = k.UTF8String; CFG.licenseOk = true;
        nl_save_str(@"license", k); nl_save_bool(@"license_ok", true);
        self.licStatus.text = @"activated (local)";
        self.licStatus.textColor = nl_col(0x63D08A);
        [self toast:@"license activated"];
    } else {
        self.licStatus.text = @"key too short";
        self.licStatus.textColor = nl_col(0xE07070);
    }
}

- (void)toggleOpen {
    self.open = !self.open;
    self.panel.hidden = !self.open;
    if (self.open) {
        [self.root bringSubviewToFront:self.panel];
        [self.root bringSubviewToFront:self.fab];
        [self rebuild];
    }
}

- (void)start {
    if (self.win) return;
    UIWindowScene* sc = [self scene];
    if (!sc) return;
    self.win = [[PSWin alloc] initWithWindowScene:sc];
    self.win.windowLevel = UIWindowLevelAlert + 1;
    self.win.backgroundColor = UIColor.clearColor;
    self.win.opaque = NO;
    UIViewController* vc = [[UIViewController alloc] init];
    UIView* root = [[UIView alloc] initWithFrame:self.win.bounds];
    root.backgroundColor = UIColor.clearColor;
    vc.view = root;
    self.win.rootViewController = vc;
    self.win.hidden = NO;
    self.root = root;

    [self build];
    [root addSubview:self.panel];

    self.fab = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fab.frame = CGRectMake(10, 84, 40, 40);
    self.fab.layer.cornerRadius = 20;
    self.fab.backgroundColor = [nl_col(0x0B1524) colorWithAlphaComponent:0.92];
    self.fab.layer.borderWidth = 1; self.fab.layer.borderColor = nl_col(0x3D7EFF).CGColor;
    UIImage* ic = nl_brand_icon();
    if (ic) {
        UIImageView* iv = [[UIImageView alloc] initWithImage:ic];
        iv.frame = CGRectMake(4, 4, 32, 32);
        iv.layer.cornerRadius = 16; iv.layer.masksToBounds = YES;
        iv.userInteractionEnabled = NO;
        [self.fab addSubview:iv];
    } else {
        [self.fab setTitle:nl_brand_monogram() forState:UIControlStateNormal];
        [self.fab setTitleColor:nl_col(0x3D7EFF) forState:UIControlStateNormal];
        self.fab.titleLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBlack];
    }
    [self.fab addTarget:self action:@selector(toggleOpen) forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:self.fab];

    UIPanGestureRecognizer* pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragPanel:)];
    [self.panel addGestureRecognizer:pan];

    UITapGestureRecognizer* tap3 = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(threeFinger:)];
    tap3.numberOfTouchesRequired = 3;
    [self.root addGestureRecognizer:tap3];
}

- (void)close { if (self.open) [self toggleOpen]; }
@end

// ------------------------------------------------------------------ driver
static void nl_tick() {
    static double lastGallery = 0, lastAcct = 0, lastAS = 0, lastBT = 0, lastFrame = 0;
    double now = CFAbsoluteTimeGetCurrent();
    if (lastFrame > 0) {
        double dt = now - lastFrame;
        if (dt > 0.0005) [[NLMenu shared] updateFps:1.0 / dt];
    }
    lastFrame = now;
    nl_load_config();
    if (!g_L) return;

    if (now - lastGallery > 0.5) {
        lastGallery = now;
        nl_run_gallery();
    }
    if (CFG.autoswap && now - lastAS > 0.25) {
        lastAS = now;
        if (!g_probedBattle) { g_probedBattle = true; nl_probe_battle_once(); }
        nl_run_autoswap();
    }
    if ((CFG.retri || CFG.purify || CFG.combo) && now - lastBT > 0.2) {
        lastBT = now;
        if (!g_probedBattleMod) { g_probedBattleMod = true; nl_probe_battle_mod(); }
        nl_run_battle();
    }
    if (now - lastAcct > 2.0) {
        lastAcct = now;
        nl_refresh_account();
    }
}

__attribute__((constructor))
static void PowersoftBoot(void) {
    nl_log("Powersoft boot");
    nl_load_config();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LUA.load();
        if (!LUA.ok) { nl_log("lua symbols missing (is this the right process?)"); }
        nl_install_lua_hook();
        // retry the hook a few times while the game initialises its VM
        for (int i = 0; i < 20; ++i)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((1+i)*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!g_L) nl_install_lua_hook();
            });
        [[NLMenu shared] start];
        // The window scene may not be foreground-active yet at boot; retry until
        // the menu has a window, otherwise a cold start would never show a FAB.
        for (int i = 1; i <= 15; ++i)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (![NLMenu shared].win) [[NLMenu shared] start];
            });
        [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer* t){ nl_tick(); }];
    });
}
